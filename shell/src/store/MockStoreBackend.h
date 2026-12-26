#pragma once

#include "StoreBackend.h"

#include <QHash>
#include <QMap>
#include <QSet>
#include <QTimer>

#include <functional>

// In-memory store: a catalogue of 12 apps (all sources and controller levels), three installed
// from the start, two of them with an update: Open Chess adds "all-devices" (reported by getApp
// only, as the service does), Text Editor adds nothing. An install runs download (0-49) then install
// (50-100) in 20 steps of about 100 ms (10 ms with RUYA_MOCK_FAST=1), then reports
// InstalledChanged and ok. "org.example.Broken" always fails part-way. Like the service it keeps a
// job table (listJobs): the jobs queued or running and a record of each finished one. Losing the
// service ends its jobs as "failed, interrupted"; regainService() plays the new service owner:
// it reads the lists and the job table again. Its job signals go through the same JobBook as the
// D-Bus client's (T-191), under job names of its own, so the races of the job table can be tested.
class MockStoreBackend final : public StoreBackend
{
    Q_OBJECT

public:
    explicit MockStoreBackend(QObject *parent = nullptr);

    bool isMock() const override { return true; }
    void refresh() override;
    void search(const QString &query, bool gamepadOnly, uint limit) override;
    void install(const QString &id, const QString &adminId, const QString &adminPin, const QStringList &seen) override;
    void uninstall(const QString &id, bool deleteData) override;
    void update(const QString &id, const QString &adminId, const QString &adminPin, const QStringList &seen) override;
    void getApp(const QString &id) override;
    void listJobs() override;

    // Tests only: whether an uninstall of this app asked for its data to be deleted.
    bool dataDeleted(const QString &id) const { return m_dataDeleted.contains(id); }
    void reset();
    // Tests only: the service went away mid-job; running jobs vanish without a JobFinished.
    void loseService();
    // Tests only: the service is back (a restart). finishedApps: apps whose running install or
    // remove Flatpak completed while the service was away; the new service finds them done. Then
    // the shell's side of a new owner: read the installed list, the catalogue and the job table.
    void regainService(const QStringList &finishedApps);
    // Tests only: the service ended its running jobs and the shell heard nothing of it (a lost
    // signal) and does not track them (it never knew them): they are in the job table as failed,
    // with no JobFinished.
    void forgetJobs();
    // Tests only: running jobs stand still (no progress, no end) until resumed.
    void pauseJobs(bool paused);
    // Tests only: the same, but the shell tracks the jobs (it started them) and the job table says
    // how they ended: status. The app records stay as they are.
    void endJobsUnheard(const QString &status);
    // Tests only: the job table has one more finished job (another client ran it), after the others.
    void recordFinishedJob(const QString &appId, const QString &kind, const QString &status, bool heard);
    // Tests only: a call whose reply comes after so many records of the job it names, and after its end unless status is "".
    void answerLate(const QString &appId, int records, const QString &status);
    // Tests only: ask for the job table, but deliver the reply after ms (a slow service).
    void listJobsDelayed(int ms);
    // One answered (the table as it is now) between the next ending job's last record and its JobFinished.
    void listJobsAsAJobEnds();
    // Tests only: ask for the job table, and the call fails.
    void listJobsFailing();
    // Tests only: ask for the installed list / the whole catalogue, but deliver the reply (a
    // snapshot of now) after ms.
    void refreshDelayed(int ms);
    void searchDelayed(int ms);
    // Tests only: every later search() answers after ms (0, the default: on the next turn of the
    // event loop) until reset() (T-377).
    void setSearchReplyMs(int ms) { m_searchReplyMs = ms; }
    // Tests only: every later read of the whole catalogue (query "", no filter) fails until reset() (RUY-1706).
    void setCatalogueFails(bool fails) { m_catalogueFails = fails; }
    int pendingJobLists() const { return m_pendingJobLists; }
    int pendingReplies() const { return m_pendingReplies; }
    int searchCount() const { return m_searchCount; }
    void announceCatalogChanged() { emit catalogChanged(); }
    // Tests only: an app's text as AppStream could carry it (any text), and, when given, its permission ids
    // (also the ones an update adds); then CatalogChanged.
    void setAppText(const QString &id, const QString &name, const QString &summary, const QString &developer,
                    const QStringList &permissions = {});
    // Tests only: a tile picture for every app (see mockArtPath), then CatalogChanged.
    void setArtDir(const QString &dir);
    // Tests only: `count` more community apps (org.example.Many0...), one in five with full controller
    // support and one in five partial, the size of a real remote's catalogue; then CatalogChanged (T-377).
    void addApps(int count);
    // Installed with no signal (RUY-854): the list shows it from the next refresh().
    void installOutside(const QString &id, const QString &name, const QStringList &permissions);
    // Tests only: an app of the catalogue that is not installed (RUY-1244: a removed .play app, which the local remote
    // still offers), until reset(); then CatalogChanged.
    void offer(const QString &id, const QString &name);
    // Tests only: the console's API level (0 at start and after reset, like RUYA_API_LEVEL). An app is
    // compatible when its minimum level is at or below it. Then InstalledChanged and CatalogChanged (RUY-636).
    void setApiLevel(int level);
    // Tests only: the API level one app asks for (so an installed app with an update can be incompatible),
    // until reset(); then InstalledChanged and CatalogChanged (RUY-1181).
    void setMinApiLevel(const QString &id, int level);
    // Tests only: an update the Store's record reports for an installed app (RUY-1244: a .play app is never offered
    // it), until reset(); then InstalledChanged and CatalogChanged.
    void setUpdateAvailable(const QString &id, bool available);
    // Tests only: an install or an update of this app ends "refused", as for one that asks for folders the console
    // does not give, until reset(); a refused update is then no longer offered, as the service does (RUY-2227).
    // `reason`: the job record's ("override-full", or "" for the folders).
    void setRefused(const QString &id, const QString &reason) { m_refused.insert(id, reason); }

    // The console's override, as the service keeps it (RUY-744): network, home-files, host-files and
    // all-devices can be withdrawn from an installed app that asks for them, all-devices keeping the
    // controllers (gamepad); audio, session-bus and gamepad cannot. Text Editor starts with home-files
    // withdrawn. An uninstall drops the app's withdrawals.
    void getPermissions(const QString &id) override;
    // The count per installed app that has a withdrawn key, from the same list getPermissions reports.
    void getWithdrawnCounts() override;
    void withdrawPermission(const QString &id, const QString &key) override;
    void restorePermission(const QString &id, const QString &key) override;
    void resetPermissions(const QString &id) override;

    // The job actions (RUY-28), as the service: a running or queued install or update pauses (a remove is
    // "unsupported") and keeps what it fetched, the next job runs; Resume queues it right after the running one;
    // Cancel ends a queued, paused or running job "cancelled"; Move reorders the queued jobs. Each answers on the
    // next turn of the event loop. The download stats count each finished job's bytes on today's date.
    void pauseJob(const QString &job) override;
    void resumeJob(const QString &job) override;
    void cancelJob(const QString &job) override;
    void moveJob(const QString &job, uint position) override;
    void getDownloadStats(uint days) override;

    // Tests only: whether the caller is an admin (true until reset()); otherwise the permission changes
    // answer "forbidden", and install and update pass needsAdmin, as the service does for a Standard profile.
    void setPermissionsCallerAdmin(bool admin) { m_permissionsAdmin = admin; }
    // Tests only: whether the apps' remote can say what they ask for (true until reset()).
    void setPermissionsReadable(bool readable);
    void setPermissions(const QString &id, const QStringList &permissions);
    // Tests only: the next getPermissions answers after ms with what it reads now (a slow service).
    void permissionsDelayed(int ms) { m_permissionsDelayMs = ms; }
    int pendingPermissionReplies() const { return m_pendingPermissions; }
    int permissionReads() const { return m_permissionReads; }
    // Tests only, the same for getWithdrawnCounts.
    void withdrawnCountsDelayed(int ms) { m_withdrawnCountsDelayMs = ms; }
    int pendingWithdrawnCountReplies() const { return m_pendingWithdrawnCounts; }
    int withdrawnCountReads() const { return m_withdrawnCountReads; }

private:
    struct Job
    {
        QString id; // the app; the mock's job names are in jobId
        enum Kind { Install, Update, Uninstall } kind = Install;
        int percent = 0;
        QString jobId;
        QString title;
        qulonglong bytes = 0; // fetched so far (the download is 0-49 %)
        qulonglong total = 0; // the app's download size; 0 for a remove
        qint64 started = 0;
        QStringList approved; // the permissions an admin approved, as the service keeps them
    };
    struct DayStat
    {
        qulonglong bytes = 0;
        uint jobs = 0;
        uint failed = 0;
    };

    void initState();
    void applyLevel();
    int indexOf(const QString &id) const;
    void startJob(const QString &id, Job::Kind kind, const QStringList &approved = {});
    void step();
    // `installedChanged`: the job changed the installed set (sent between its last record and JobFinished).
    void finish(const Job &job, const QString &status, const QString &reason = QString(), bool installedChanged = false);
    // The job's record v2 in a state; position: its place among the queued jobs.
    StoreJob recordOf(const Job &job, const QString &state, uint position) const;
    // JobChanged of every queued job (their positions after a change of the queue).
    void announceQueue();
    void replyJobAction(const QString &action, const QString &job, const QString &status);
    bool finishedJob(const QString &jobId) const;
    static int jobIndex(const QList<Job> &jobs, const QString &jobId);
    static QString phaseOf(const Job &job);
    void refreshAfter(int ms);
    void searchAfter(const QString &query, bool gamepadOnly, uint limit, int ms);
    void reject(const QString &id, const QString &status);
    void changePermission(const QString &id, const QString &key, bool withdraw);
    // The keys of the app's permissions the console's override takes away.
    QStringList withdrawnKeys(const AppInfo &app) const;
    QList<AppInfo> installedApps() const;
    QList<StoreJob> jobTable() const;
    static QString kindName(Job::Kind kind);
    AppInfo listed(AppInfo a) const;
    // The record with the permissions as far as they can be read now.
    AppInfo served(AppInfo a) const;
    // Why the service would not start this install or update: "" when it would.
    // An admin asks, or an admin's PIN came along.
    bool approves(const QString &adminId, const QString &adminPin) const;
    // Why an install or update nobody approved is refused, "" when it is not.
    QString needsAdmin(const AppInfo &a) const;

    QList<AppInfo> m_apps;
    QList<Job> m_jobs; // one transaction queue: only the first runs
    QList<Job> m_pausedJobs; // paused: in the table, not in the queue
    QMap<QString, DayStat> m_stats; // "YYYY-MM-DD" -> that day's download stats
    QList<StoreJob> m_finishedJobs; // the service's record of jobs that ended
    std::function<void()> m_answerAsAJobEnds;
    int m_jobCounter = 0;
    int m_pendingJobLists = 0;
    int m_pendingReplies = 0; // installed list and search replies not delivered yet
    QSet<QString> m_dataDeleted;
    QHash<QString, QString> m_refused; // app id -> the record's reason
    QTimer m_timer;
    int m_stepMs = 100;
    int m_searchCount = 0;
    int m_searchReplyMs = 0;
    bool m_catalogueFails = false;
    bool m_paused = false;
    int m_level = 0;
    QHash<QString, QStringList> m_withdrawn; // app id -> keys withdrawn by the console's override
    bool m_permissionsAdmin = true;
    bool m_permissionsReadable = true;
    int m_permissionsDelayMs = 0;
    int m_pendingPermissions = 0;
    int m_permissionReads = 0; // GetPermissions asked since the last reset
    int m_withdrawnCountsDelayMs = 0;
    int m_pendingWithdrawnCounts = 0;
    int m_withdrawnCountReads = 0; // GetWithdrawnCounts asked since the last reset
};
