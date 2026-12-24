#pragma once

#include "JobBook.h"

#include <QHash>
#include <QList>
#include <QString>
#include <QVariantList>

// Every job a service has queued, running or paused, by its id: what the Store and Play show as `queue` (one shape for
// both). It takes the service's records as they come, whoever started the job; a finished record takes its job out.
class JobQueue
{
public:
    // JobChanged's record.
    void changed(const StoreJob &record);
    // ListJobs' table replaces what was there.
    void listed(const QList<StoreJob> &jobs);
    // The service lost its jobs. False when there were none.
    bool clear();

    // StoreJob::toVariant of each: the running one first, then the queued ones by position, then the paused ones.
    QVariantList toVariant() const;

private:
    QHash<QString, StoreJob> m_jobs;
};
