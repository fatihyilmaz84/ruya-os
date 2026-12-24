#include "JobBook.h"

#include <QSet>

#include <utility>

void JobBook::callAnswered(const QString &job, const QString &app)
{
    m_apps.insert(job, app); // progress and the result arrive as signals
    replay(job, app);
    endCall();
}

void JobBook::callEnded()
{
    endCall();
}

void JobBook::endCall()
{
    if (--m_calls == 0)
        m_early.clear();
}

void JobBook::replay(const QString &job, const QString &app)
{
    const QList<Signal> early = m_early.take(job);
    for (const Signal &e : early) {
        if (e.finished) {
            m_apps.remove(job);
            emit jobFinished(app, e.status);
        } else {
            StoreJob record = e.record;
            record.appId = app;
            emit jobChanged(app, record);
        }
    }
}

QHash<QString, QString> JobBook::lose()
{
    const QHash<QString, QString> tracked = std::exchange(m_apps, {});
    m_early.clear();
    m_list.lose();
    announceKnown();
    return tracked;
}

void JobBook::forgetAll()
{
    m_apps.clear();
    m_early.clear();
}

void JobBook::onChanged(const StoreJob &record)
{
    const Signal s{record.id, false, record, QString()};
    m_list.signalled(s);
    emit recordChanged(record);
    if (record.state == QLatin1String("finished"))
        return; // its JobFinished follows
    const auto it = m_apps.constFind(record.id);
    if (it != m_apps.cend()) {
        StoreJob mapped = record;
        mapped.appId = it.value();
        emit jobChanged(it.value(), mapped);
    } else if (m_calls > 0) {
        m_early[record.id].append(s);
    }
}

void JobBook::onFinished(const QString &job, const QString &status)
{
    const Signal s{job, true, StoreJob(), status};
    m_list.signalled(s);
    const QString app = m_apps.take(job);
    if (!app.isEmpty())
        emit jobFinished(app, status);
    else if (m_calls > 0)
        m_early[job].append(s);
}

quint64 JobBook::listSent()
{
    const quint64 request = m_list.listSent();
    announceKnown();
    return request;
}

void JobBook::listFailed(quint64 request)
{
    m_list.listFailed(request);
    announceKnown();
}

void JobBook::announceKnown()
{
    if (m_list.takeKnownChange())
        emit knownChanged();
}

void JobBook::listAnswered(quint64 request, QList<StoreJob> jobs)
{
    QList<Signal> newer;
    if (!m_list.listAnswered(request, &newer))
        return;
    // The table is a snapshot: bring it up to date with what the signals said since the request.
    QSet<QString> ending; // the last record came, its JobFinished is on its way
    for (const Signal &s : std::as_const(newer)) {
        StoreJob *listed = findJob(jobs, s.job);
        if (s.finished) {
            ending.remove(s.job);
            if (listed) {
                listed->state = QStringLiteral("finished");
                listed->status = s.status;
                listed->phase.clear();
                if (s.status == QLatin1String("ok"))
                    listed->percent = 100;
            }
        } else if (!listed || listed->state != QLatin1String("finished")) {
            StoreJob record = s.record;
            // The key the job has here stays (Play: an install's path).
            record.appId = listed ? listed->appId : m_apps.value(s.job, record.appId);
            putJob(jobs, record);
            if (record.state == QLatin1String("finished"))
                ending.insert(s.job);
        }
    }

    // Jobs that go on are tracked from now on, and those whose JobFinished ends them in a moment. A
    // tracked job that has ended without its JobFinished reaching the shell is reported now; one that
    // was never tracked has nothing to correct.
    QList<std::pair<QString, QString>> ended; // app, status
    for (const StoreJob &j : std::as_const(jobs)) {
        if (j.state != QLatin1String("finished") || ending.contains(j.id)) {
            m_apps.insert(j.id, j.appId);
        } else if (m_apps.remove(j.id) > 0) {
            ended.append({j.appId, j.status});
        }
    }
    emit jobsListed(jobs);
    for (const auto &e : std::as_const(ended))
        emit jobFinished(e.first, e.second);
    announceKnown();
}
