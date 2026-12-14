#pragma once

#include "RequestSequence.h"

#include <QHash>
#include <QList>
#include <QString>
#include <QVariantMap>

// One import job of GameData1 as ListJobs and JobChanged carry it: the owner (the profile Import
// was given, kept beside the record and never in it) and the Job record (a{sv}, the XML's keys,
// nested values plain).
struct GameDataJob
{
    QString owner;
    QVariantMap record;

    QString id() const { return record.value(QStringLiteral("id")).toString(); }
};

// The record as QML sees it: the XML's keys in the camelCase of the Store's and Play's job records
// (StoreJob::toVariant, so a merged view later reads one shape), `service` "gamedata" (the
// discriminator: job ids are "job-<n>" in Store1, Play1 and GameData1 alike, so a view of several
// services keys a job by (service, id), RUY-30), and `mine`: the job was started for `profile`.
// The owner itself stays out, as on the manager door (ADR-048 A12.2 point 1).
QVariantMap gameDataJobRecord(const GameDataJob &job, const QString &profile);

// GameData's own bookkeeping of the import jobs (ADR-048 A12.2; the shape of the Store's JobBook,
// store/JobBook.h, for one service whose jobs carry no app): every job the service reports, keyed by
// its id within GameData1, oldest first. Every record is kept whether a call of this shell started
// it or not, so a JobChanged that overtakes the reply of the Import that names its job is already
// in the book when the reply arrives (the caller reads it there). A ListJobs reply is a snapshot
// from before the signals that reached the shell after the request was sent: while a list is
// pending every JobChanged is logged, and the snapshot is brought up to date with those that came
// after its request. Replies of ListJobs can arrive out of order or fail: only the newest outcome
// so far is applied (RequestSequence).
class GameDataJobBook
{
public:
    // ListJobs: sent (returns its request number) / failed / answered. listAnswered returns false
    // for a stale reply (nothing changed).
    quint64 listSent();
    void listFailed(quint64 request);
    bool listAnswered(quint64 request, const QList<GameDataJob> &jobs);

    // JobChanged: the job's latest record (its final one when `state` is "finished").
    void changed(const GameDataJob &job);

    // Every job, oldest first.
    const QList<GameDataJob> &jobs() const { return m_jobs; }
    // The job of that id, or nullptr.
    const GameDataJob *find(const QString &id) const;
    void clear();

private:
    struct Logged
    {
        GameDataJob job;
        quint64 n = 0; // the order in which signals arrived
    };

    void apply(const GameDataJob &job);
    void endList(quint64 request);

    QList<GameDataJob> m_jobs;
    RequestSequence m_seq;
    int m_lists = 0;                 // ListJobs requests without an outcome yet
    QHash<quint64, quint64> m_since; // request -> number of the last signal before it was sent
    QList<Logged> m_log;             // signals that arrived while a list was pending
    quint64 m_signals = 0;
};
