#include "GameDataJobBook.h"

#include <utility>

QVariantMap gameDataJobRecord(const GameDataJob &job, const QString &profile)
{
    const QVariantMap &d = job.record;
    return {
        {QStringLiteral("id"), d.value(QStringLiteral("id")).toString()},
        {QStringLiteral("service"), QStringLiteral("gamedata")},
        {QStringLiteral("kind"), d.value(QStringLiteral("kind")).toString()},
        {QStringLiteral("title"), d.value(QStringLiteral("title")).toString()},
        {QStringLiteral("state"), d.value(QStringLiteral("state")).toString()},
        {QStringLiteral("status"), d.value(QStringLiteral("status")).toString()},
        {QStringLiteral("reason"), d.value(QStringLiteral("reason")).toString()},
        {QStringLiteral("phase"), d.value(QStringLiteral("phase")).toString()},
        {QStringLiteral("percent"), int(d.value(QStringLiteral("percent")).toUInt())},
        {QStringLiteral("bytesDone"), d.value(QStringLiteral("bytes_done")).toULongLong()},
        {QStringLiteral("bytesTotal"), d.value(QStringLiteral("bytes_total")).toULongLong()},
        {QStringLiteral("rateBps"), d.value(QStringLiteral("rate_bps")).toULongLong()},
        {QStringLiteral("etaS"), d.value(QStringLiteral("eta_s")).toUInt()},
        {QStringLiteral("started"), d.value(QStringLiteral("started")).toLongLong()},
        {QStringLiteral("finished"), d.value(QStringLiteral("finished")).toLongLong()},
        {QStringLiteral("mine"), !profile.isEmpty() && job.owner == profile},
    };
}

quint64 GameDataJobBook::listSent()
{
    const quint64 request = m_seq.begin();
    m_since.insert(request, m_signals);
    ++m_lists;
    return request;
}

void GameDataJobBook::listFailed(quint64 request)
{
    m_seq.accept(request); // a failure is an outcome: an older reply after it is stale
    endList(request);
}

bool GameDataJobBook::listAnswered(quint64 request, const QList<GameDataJob> &jobs)
{
    if (!m_seq.accept(request)) {
        endList(request);
        return false;
    }
    m_jobs = jobs;
    // The signals that reached the shell after the request was sent are newer than the snapshot.
    const quint64 since = m_since.value(request);
    for (const Logged &logged : std::as_const(m_log)) {
        if (logged.n > since)
            apply(logged.job);
    }
    endList(request);
    return true;
}

void GameDataJobBook::changed(const GameDataJob &job)
{
    ++m_signals;
    if (m_lists > 0)
        m_log.append({job, m_signals});
    apply(job);
}

const GameDataJob *GameDataJobBook::find(const QString &id) const
{
    for (const GameDataJob &job : m_jobs) {
        if (job.id() == id)
            return &job;
    }
    return nullptr;
}

void GameDataJobBook::clear()
{
    m_jobs.clear();
}

void GameDataJobBook::apply(const GameDataJob &job)
{
    const QString id = job.id();
    if (id.isEmpty())
        return;
    for (GameDataJob &known : m_jobs) {
        if (known.id() == id) {
            known = job;
            return;
        }
    }
    m_jobs.append(job); // a new job is the newest
}

void GameDataJobBook::endList(quint64 request)
{
    m_since.remove(request);
    if (--m_lists <= 0) {
        m_lists = 0;
        m_log.clear();
    }
}
