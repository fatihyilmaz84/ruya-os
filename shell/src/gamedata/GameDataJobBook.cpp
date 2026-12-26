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
        {QStringLiteral("from"), d.value(QStringLiteral("from")).toString()},
        {QStringLiteral("location"), d.value(QStringLiteral("location")).toString()},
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
        {QStringLiteral("added"), d.value(QStringLiteral("added")).toUInt()},
        {QStringLiteral("bytesAdded"), d.value(QStringLiteral("bytes_added")).toULongLong()},
        {QStringLiteral("duplicates"), d.value(QStringLiteral("duplicates")).toUInt()},
        {QStringLiteral("notGames"), d.value(QStringLiteral("not_games")).toUInt()},
        {QStringLiteral("problems"), d.value(QStringLiteral("problems")).toUInt()},
        {QStringLiteral("moved"), d.value(QStringLiteral("moved")).toUInt()},
        {QStringLiteral("bytesMoved"), d.value(QStringLiteral("bytes_moved")).toULongLong()},
        {QStringLiteral("mine"), !profile.isEmpty() && job.owner == profile},
    };
}

quint64 GameDataJobBook::listSent()
{
    return m_list.listSent();
}

void GameDataJobBook::listFailed(quint64 request)
{
    m_list.listFailed(request);
}

bool GameDataJobBook::listAnswered(quint64 request, const QList<GameDataJob> &jobs)
{
    QList<GameDataJob> newer;
    if (!m_list.listAnswered(request, &newer))
        return false;
    m_jobs = jobs;
    // The signals that reached the shell after the request was sent are newer than the snapshot.
    for (const GameDataJob &job : std::as_const(newer))
        apply(job);
    return true;
}

void GameDataJobBook::lose()
{
    m_list.lose();
    for (GameDataJob &job : m_jobs) {
        if (job.record.value(QStringLiteral("state")).toString() == QLatin1String("finished"))
            continue;
        job.record.insert(QStringLiteral("state"), QStringLiteral("finished"));
        job.record.insert(QStringLiteral("status"), QStringLiteral("failed"));
        job.record.insert(QStringLiteral("reason"), QStringLiteral("interrupted"));
    }
}

void GameDataJobBook::changed(const GameDataJob &job)
{
    m_list.signalled(job);
    apply(job);
}

const GameDataJob *GameDataJobBook::find(const QString &id) const
{
    return findJob(m_jobs, id);
}

void GameDataJobBook::clear()
{
    m_jobs.clear();
}

void GameDataJobBook::apply(const GameDataJob &job)
{
    if (!job.id().isEmpty())
        putJob(m_jobs, job);
}
