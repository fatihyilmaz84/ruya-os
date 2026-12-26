#pragma once

#include "ListLog.h"

#include <QHash>
#include <QList>
#include <QObject>
#include <QString>
#include <QVariantMap>

#include <optional>

// One job record v2 of ListJobs and JobChanged (api/dbus/org.ruyaos.Store1.xml, "Job record";
// Play1 has the same record with source "play"). Unknown numbers are 0.
struct StoreJob
{
    QString id;     // the service's name for the job
    QString appId;  // Store: the app id; Play: the facade's key (an install's package path)
    QString kind;   // "install" | "remove" | "update" | "rollback" (Play: "install" | "verify" | "remove")
    QString state;  // "queued" | "running" | "paused" | "finished"
    QString status; // "" unless finished: "ok", "failed", "cancelled", ...
    QString reason; // "" | "interrupted" | "playing" | "restarted" | "override-full"
    uint percent = 0;
    QString phase;
    QString title;  // the app's name ("" = not known)
    QString source; // "store" | "play"
    qulonglong bytesDone = 0;
    qulonglong bytesTotal = 0; // 0 = unknown
    qulonglong rateBps = 0;    // 0 = unknown
    uint etaS = 0;             // 0 = unknown
    uint position = 0;         // 1-based among the queued jobs, 0 otherwise
    bool resumable = false;    // PauseJob is offered
    qint64 started = 0;
    qint64 finished = 0;

    // The record as QML sees it (camelCase keys).
    QVariantMap toVariant() const
    {
        return {
            {QStringLiteral("id"), id},
            {QStringLiteral("appId"), appId},
            {QStringLiteral("kind"), kind},
            {QStringLiteral("state"), state},
            {QStringLiteral("status"), status},
            {QStringLiteral("reason"), reason},
            {QStringLiteral("percent"), int(percent)},
            {QStringLiteral("phase"), phase},
            {QStringLiteral("title"), title},
            {QStringLiteral("source"), source},
            {QStringLiteral("bytesDone"), bytesDone},
            {QStringLiteral("bytesTotal"), bytesTotal},
            {QStringLiteral("rateBps"), rateBps},
            {QStringLiteral("etaS"), etaS},
            {QStringLiteral("position"), position},
            {QStringLiteral("resumable"), resumable},
            {QStringLiteral("started"), started},
            {QStringLiteral("finished"), finished},
        };
    }

    // A record from the service's a{sv} (the keys of the XML); `key` is what appId becomes.
    static StoreJob fromDict(const QVariantMap &d, const QString &key)
    {
        StoreJob j;
        j.id = d.value(QStringLiteral("id")).toString();
        j.appId = key;
        j.kind = d.value(QStringLiteral("kind")).toString();
        j.state = d.value(QStringLiteral("state")).toString();
        j.status = d.value(QStringLiteral("status")).toString();
        j.reason = d.value(QStringLiteral("reason")).toString();
        j.percent = d.value(QStringLiteral("percent")).toUInt();
        j.phase = d.value(QStringLiteral("phase")).toString();
        j.title = d.value(QStringLiteral("title")).toString();
        j.source = d.value(QStringLiteral("source")).toString();
        j.bytesDone = d.value(QStringLiteral("bytes_done")).toULongLong();
        j.bytesTotal = d.value(QStringLiteral("bytes_total")).toULongLong();
        j.rateBps = d.value(QStringLiteral("rate_bps")).toULongLong();
        j.etaS = d.value(QStringLiteral("eta_s")).toUInt();
        j.position = d.value(QStringLiteral("position")).toUInt();
        j.resumable = d.value(QStringLiteral("resumable")).toBool();
        j.started = d.value(QStringLiteral("started")).toLongLong();
        j.finished = d.value(QStringLiteral("finished")).toLongLong();
        return j;
    }
};

// The shell's bookkeeping of the service's jobs, shared by the D-Bus client and the mock so that a
// test with the mock runs the same logic (T-191). The service names its jobs; this maps them to
// app ids for the facade and keeps three kinds of race apart:
//  - A JobChanged/JobFinished can overtake the reply of the Install/Uninstall/Update call that
//    names its job: while such a call is unanswered, the newest record of each unknown job and its
//    end are kept, and replayed once the reply maps the id.
//  - A ListJobs reply is a snapshot from before some signals that reached the shell first: while a
//    list is pending every signal is logged, and the reply is brought up to date with the ones
//    that arrived after the request was sent (a job that finished meanwhile is not "running", one
//    that started meanwhile is in it).
//  - A job the table lists as running becomes tracked (its later signals map to its app); a
//    tracked job the table lists as finished, whose JobFinished never reached the shell, is
//    reported finished instead of being forgotten silently.
// Replies of ListJobs can arrive out of order or fail: only the newest outcome so far is applied.
class JobBook : public QObject
{
    Q_OBJECT

public:
    using QObject::QObject;

    // Install, Uninstall or Update was sent / its reply named the job / it was refused or failed.
    void callSent() { ++m_calls; }
    void callAnswered(const QString &job, const QString &app);
    void callEnded();

    // A job the shell knows without a call: the mock starts its jobs this way.
    void track(const QString &job, const QString &app) { m_apps.insert(job, app); }
    // The service's name of the tracked job of this app/key, or "" (Play: cancel by key).
    QString jobFor(const QString &app) const { return m_apps.key(app); }
    // The service lost its jobs: forget all of them. Returns what was tracked (job -> app).
    QHash<QString, QString> lose();
    // Forget all jobs without saying anything (test hook).
    void forgetAll();

    // JobChanged / JobFinished of the service. A finished record changes nothing by itself: its
    // JobFinished ends the job.
    void onChanged(const StoreJob &record);
    void onFinished(const QString &job, const QString &status);

    // ListJobs: sent / failed / answered. Only the newest outcome so far is applied (jobsListed).
    quint64 listSent();
    void listFailed(quint64 request);
    void listAnswered(quint64 request, QList<StoreJob> jobs);
    // Whether the newest ListJobs was answered: false before the first answer, while one is open, after a failure and
    // after lose().
    bool known() const { return m_list.known(); }

signals:
    // A tracked job that is not finished changed (queued, running, paused; its numbers moved).
    void jobChanged(const QString &appId, const StoreJob &record);
    // Every record the service sends, tracked or not (a Downloads view shows other clients' jobs too).
    void recordChanged(const StoreJob &record);
    void jobFinished(const QString &appId, const QString &status);
    void jobsListed(const QList<StoreJob> &jobs);
    // known() changed; after a list, once its jobs are announced.
    void knownChanged();

private:
    struct Signal
    {
        QString job;
        bool finished = false;
        StoreJob record; // JobChanged
        QString status;  // JobFinished
    };
    // What the signals of a job nobody asked for (yet) come to.
    struct Early
    {
        std::optional<StoreJob> record; // the newest
        std::optional<QString> ended;   // the status
    };

    void replay(const QString &job, const QString &app);
    void endCall();
    void announceKnown();

    QHash<QString, QString> m_apps;             // tracked job id -> app id
    QHash<QString, Early> m_early;              // unknown jobs heard of while a call is unanswered
    int m_calls = 0;
    ListLog<Signal> m_list;                     // ListJobs outcomes and the signals since each request
};
