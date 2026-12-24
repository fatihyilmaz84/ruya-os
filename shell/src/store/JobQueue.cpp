#include "JobQueue.h"

#include <algorithm>
#include <utility>

void JobQueue::changed(const StoreJob &record)
{
    if (record.state == QLatin1String("finished"))
        m_jobs.remove(record.id);
    else
        m_jobs.insert(record.id, record);
}

void JobQueue::listed(const QList<StoreJob> &jobs)
{
    m_jobs.clear();
    for (const StoreJob &j : jobs)
        changed(j);
}

bool JobQueue::clear()
{
    return !std::exchange(m_jobs, {}).isEmpty();
}

QVariantList JobQueue::toVariant() const
{
    QList<StoreJob> jobs = m_jobs.values();
    // The job id keeps the order stable.
    const auto rank = [](const StoreJob &j) {
        return j.state == QLatin1String("running") ? 0 : j.state == QLatin1String("queued") ? 1 : 2;
    };
    std::sort(jobs.begin(), jobs.end(), [&rank](const StoreJob &a, const StoreJob &b) {
        if (rank(a) != rank(b))
            return rank(a) < rank(b);
        if (a.position != b.position)
            return a.position < b.position;
        return a.id < b.id;
    });
    QVariantList out;
    for (const StoreJob &j : std::as_const(jobs))
        out.append(j.toVariant());
    return out;
}
