#pragma once

#include "JobQueue.h"
#include "StoreBackend.h"

#include <QHash>
#include <QObject>
#include <QQmlEngine>
#include <QSet>
#include <QVariantList>
#include <QVariantMap>

#include <memory>

// QML face of org.ruyaos.Store1: the catalogue, the installed apps and the running jobs.
// Backend: RUYA_SERVICES picks it (ServicesChoice.h).
//
// App records are plain objects: { id, name, summary, description, developer, source,
// controller, ageRating, permissions, permissionsKnown, newPermissions, installedSize, downloadSize, version, releaseDate,
// releaseNotes, installedVersion, license, categories, screenshots, icon, tile, hero, installed,
// updateAvailable, compatible }. permissions and newPermissions (what the available update adds) are complete
// only after loadApp() of that app has answered.
class Store : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON

    // The whole catalogue (search("")), with the installed flags kept current.
    Q_PROPERTY(QVariantList catalogue READ catalogue NOTIFY catalogueChanged)
    // False until the first read of the whole catalogue has ended (answered, or failed: the catalogue stays empty then),
    // true from then on, the service's later loss included (RUY-1706: the view by system shows "Loading…" until then,
    // not "No apps for <system> yet.").
    Q_PROPERTY(bool catalogueRead READ isCatalogueRead NOTIFY catalogueReadChanged)
    // "any" (default) or "gamepad": which apps search() asks the service for (controller "full" or
    // "partial" only). The catalogue stays whole; changing the filter repeats the last search.
    Q_PROPERTY(QString controllerFilter READ controllerFilter WRITE setControllerFilter NOTIFY controllerFilterChanged)
    Q_PROPERTY(QVariantList installed READ installed NOTIFY installedChanged)
    // Result of the last search(); search("") also fills the catalogue.
    Q_PROPERTY(QVariantList results READ results NOTIFY resultsChanged)
    // App id -> the record of its running job (StoreJob::toVariant: percent, phase, bytesDone, bytesTotal,
    // rateBps, etaS, ...). A queued or paused job is not in it (`queue` has every job).
    // When the service loses its bus name (crash, restart) the jobs are dropped and every job it
    // ran or queued ends with jobFinished(id, "failed"); resuming is not attempted. When the
    // service is back, its job table (ListJobs) replaces this map and corrects the apps whose job
    // ended differently than "failed": a job Flatpak completed after all ends with jobFinished(id,
    // "ok"). The same read happens when the shell starts, so a job running then is shown at once.
    Q_PROPERTY(QVariantMap jobs READ jobs NOTIFY jobsChanged)
    // Every job the service has queued, running or paused (job record v2, StoreJob::toVariant), whoever
    // started it: the running one first, then the queued ones by position, then the paused ones (RUY-28).
    // Replaced by the job table when the service is (re)connected; emptied when it is lost.
    Q_PROPERTY(QVariantList queue READ queue NOTIFY queueChanged)
    // True once the service has answered a list, false again when it is lost (until it answers once
    // more); the mock answers at start.
    Q_PROPERTY(bool available READ isAvailable NOTIFY availableChanged)
    // Whether `jobs` and `queue` are what the service says: true when the newest read of its job table was answered;
    // false before the first answer, while a read is open, after a failed one and when the service is lost.
    // (`available` follows the installed list.)
    Q_PROPERTY(bool known READ isKnown NOTIFY knownChanged)
    Q_PROPERTY(bool mock READ isMock CONSTANT)

public:
    explicit Store(std::unique_ptr<StoreBackend> backend, QObject *parent = nullptr);
    ~Store() override;

    static Store *create(QQmlEngine *qmlEngine, QJSEngine *jsEngine);

    QVariantList catalogue() const
    {
        ++m_catalogueReads;
        return m_catalogue;
    }
    bool isCatalogueRead() const { return m_catalogueRead; }
    QVariantList installed() const { return m_installed; }
    QVariantList results() const { return m_results; }
    QVariantMap jobs() const { return m_jobs; }
    QVariantList queue() const { return m_queue.toVariant(); }
    bool isAvailable() const { return m_available; }
    bool isKnown() const { return m_backend->jobsKnown(); }
    bool isMock() const { return m_backend->isMock(); }
    QString controllerFilter() const { return m_gamepadOnly ? QStringLiteral("gamepad") : QStringLiteral("any"); }
    void setControllerFilter(const QString &filter);

    // Results arrive with searchFinished / results.
    Q_INVOKABLE void search(const QString &query);
    // Results arrive with jobFinished. A refused request (unknown id, busy, ...) finishes with
    // its status and no progress.
    // adminId, adminPin: the admin's approval an app with a high-risk permission needs from a Standard
    // profile (03 §4.4); without it the service answers "forbidden" or "permissions-unknown". seen: the permissions
    // the player was shown (an update's: what it adds). An approval, an admin's own too, covers no others: a version
    // that asks for another high-risk one ends "forbidden".
    Q_INVOKABLE void install(const QString &appId, const QString &adminId = {}, const QString &adminPin = {},
                              const QStringList &seen = {});
    Q_INVOKABLE void uninstall(const QString &appId, bool deleteData);
    Q_INVOKABLE void update(const QString &appId, const QString &adminId = {}, const QString &adminPin = {},
                              const QStringList &seen = {});
    // Reads one app's permissions (and what its update adds) from the service and merges them into
    // the records held; answers with appLoaded or appLoadFailed. The app page calls it when it opens.
    Q_INVOKABLE void loadApp(const QString &appId);
    // Why the app's last job ended as it did, in the job record's words (Store1 `reason`: "interrupted", "override-full"),
    // "" for most; known when jobFinished arrives.
    Q_INVOKABLE QString endReason(const QString &appId) const { return m_endReasons.value(appId); }
    // The record of an app from the catalogue, or an empty object. A hash lookup, cheap enough for
    // every card of a page (T-377).
    Q_INVOKABLE QVariantMap app(const QString &appId) const;
    // The ids of the Store page's rows, in one pass over the results without handing every record
    // to QML (T-377): "all" (the results), "featured" (source official), "games" (controller full),
    // "apps" (the others) and "installed" (the installed list). With gamepadOnly the results are
    // cut to controller "full" or "partial" first, the rule of Search's "gamepad" filter: the page
    // calls it while the results are still those of the other filter.
    Q_INVOKABLE QVariantMap rowIds(bool gamepadOnly) const;
    // The ids of the apps that play `system` (their record's `systems` names it), in catalogue order: the
    // Store's "Apps that play <system>" (RUY-1685). A pass over the catalogue the shell holds, no service
    // call; the controller filter does not apply (an emulator need not name its controller support), the
    // API level does (an incompatible app is not listed, as in rowIds).
    Q_INVOKABLE QStringList idsForSystem(const QString &system) const;

    // Reads the job table again (ListJobs); `known` says when it is answered.
    Q_INVOKABLE void refreshJobs();

    // ---- Job actions (RUY-28), by the service's job id (`queue[i].id`) ----
    // Each ends with jobActionDone(action, jobId, status): action "pause" | "resume" | "cancel" | "move",
    // status "ok", "unknown-job", "wrong-state", "unsupported", "invalid" or "failed". What happens to the
    // job arrives through `queue`, `jobs` and jobFinished.
    Q_INVOKABLE void pauseJob(const QString &jobId);
    Q_INVOKABLE void resumeJob(const QString &jobId);
    Q_INVOKABLE void cancelJob(const QString &jobId);
    Q_INVOKABLE void moveJob(const QString &jobId, int position);
    // The download stats of the last `days` (1..90) days; answers with downloadStatsLoaded.
    Q_INVOKABLE void loadDownloadStats(int days);

    // Reads the installed list from the service again (ListInstalled). The service lists an app installed behind
    // the Store's back (a .play app, `flatpak install`) when it is asked; installedChanged follows if it differs.
    Q_INVOKABLE void refreshInstalled();

    // ---- Permissions of an installed app (RUY-744, GetPermissions and the three changes) ----
    // Reads them from the service; answers with permissionsLoaded(appId), then permissions(appId) holds them.
    Q_INVOKABLE void loadPermissions(const QString &appId);
    // { status, effective, withdrawn, withdrawable, console } as last read ({} before the first answer): the keys
    // of the App record's permissions (console: what the sandbox floor takes, RUY-1504); status "ok" or the
    // service's refusal ("unknown-app", "failed", ...).
    Q_INVOKABLE QVariantMap permissions(const QString &appId) const;
    // How many permissions the console withdraws from each installed app (GetWithdrawnCounts, one call for all,
    // RUY-1190: the Privacy pane's rows). Answers with withdrawnCountsChanged when the counts differ.
    Q_INVOKABLE void loadWithdrawnCounts();
    // The count of the last answer about the app, from the batch or from its own loadPermissions (an app's
    // answer corrects its entry); 0 for an app with none withdrawn, one not asked about yet, and after a failure.
    Q_INVOKABLE int withdrawnCount(const QString &appId) const;
    // Admin only (the service refuses anyone else with "forbidden"). Each ends with permissionChanged(appId,
    // key, status) (key "" for the reset) and reads the permissions again, so permissionsLoaded follows.
    Q_INVOKABLE void withdrawPermission(const QString &appId, const QString &key);
    Q_INVOKABLE void restorePermission(const QString &appId, const QString &key);
    Q_INVOKABLE void resetPermissions(const QString &appId);

    // Tests only, and only with the mock backend (otherwise false / no-op).
    Q_INVOKABLE bool mockDataDeleted(const QString &appId) const;
    Q_INVOKABLE void mockReset();
    // An App record of the contract (snake_case keys, plain lists) read as the D-Bus client reads it, as QML
    // sees the result: the client's key names, testable off Linux.
    Q_INVOKABLE QVariantMap mockParseRecord(const QVariantMap &record) const;
    Q_INVOKABLE void mockServiceLost();
    // The service is back: the backend reads the lists and the job table again. finishedApps: apps
    // whose running install or remove Flatpak completed while the service was away.
    Q_INVOKABLE void mockServiceRegained(const QStringList &finishedApps = {});
    // The service ended its running jobs without the shell hearing of it (nothing is emitted).
    Q_INVOKABLE void mockForgetJobs();
    // Running jobs stand still until resumed (no progress, no end).
    Q_INVOKABLE void mockPauseJobs(bool paused);
    // The same, but the shell tracks the jobs (it started them): the job table says how they ended.
    Q_INVOKABLE void mockEndJobsUnheard(const QString &status);
    // The job table has one more finished job of an app, run by another client (after the others).
    // `heard`: the shell hears how it ends, and never heard of its start.
    Q_INVOKABLE void mockRecordFinishedJob(const QString &appId, const QString &kind, const QString &status, bool heard = false);
    // A call whose reply comes after so many records of the job it names, and after its end unless status is "".
    Q_INVOKABLE void mockAnswerLate(const QString &appId, int records, const QString &status = QString());
    // A job-table read whose reply arrives after ms, and how many such replies are still due.
    Q_INVOKABLE void mockListJobsDelayed(int ms);
    // A job-table read (the table as it is now) whose reply arrives as the next job ends: after its last record, before its
    // JobFinished.
    Q_INVOKABLE void mockListJobsAsAJobEnds();
    Q_INVOKABLE int mockPendingJobLists() const;
    // A job-table read whose call fails.
    Q_INVOKABLE void mockListJobsFailing();
    // A read of the installed list / of the whole catalogue whose reply (a snapshot of now) arrives
    // after ms, and how many such replies are still due.
    Q_INVOKABLE void mockInstalledDelayed(int ms);
    Q_INVOKABLE void mockCatalogueDelayed(int ms);
    // The shell as it starts, before the service answered the first read of the catalogue (`catalogueRead` false until
    // a read ends; the records already held stay), and: every later read of the whole catalogue fails, until mockReset
    // (RUY-1706).
    Q_INVOKABLE void mockCatalogueUnread();
    Q_INVOKABLE void mockCatalogueFails(bool fails);
    Q_INVOKABLE int mockPendingReplies() const;
    Q_INVOKABLE int mockSearchCount() const;
    Q_INVOKABLE void mockCatalogChanged();
    Q_INVOKABLE void mockSetAppText(const QString &appId, const QString &name, const QString &summary,
                                    const QString &developer, const QStringList &permissions = {});   // any text, as AppStream could carry it
    // The catalogue's apps get a tile picture from <dir> (<dir>/<colour>.png, cycling red, blue, green,
    // white, dark, redblue) and the catalogue is announced as changed; mockReset takes them away (T-281).
    Q_INVOKABLE void mockArtDir(const QString &dir);
    // `count` more apps in the mock's catalogue (a real remote's size), announced as changed; mockReset
    // takes them away again (T-377).
    Q_INVOKABLE void mockAddApps(int count);
    // An app installed behind the Store's back, as the service reports it once asked (RUY-854): it is in the
    // installed list from the next refreshInstalled(), with `permissions` (keys of the App record's) and no
    // catalogue record of its own; mockReset takes it away. Announces nothing, as the real service does not.
    Q_INVOKABLE void mockInstallOutside(const QString &appId, const QString &name, const QStringList &permissions);
    // A catalogue app that is not installed, until mockReset (RUY-1244: a removed .play app the local remote still offers).
    Q_INVOKABLE void mockOffer(const QString &appId, const QString &name);
    // The mock console's API level (0 until mockReset); org.example.Future needs 1 (RUY-636).
    Q_INVOKABLE void mockSetApiLevel(int level);
    // The level one app asks for, until mockReset (RUY-1181: an installed app whose update is incompatible).
    Q_INVOKABLE void mockSetMinApiLevel(const QString &appId, int level);
    // An update the Store's record reports for an installed app, until mockReset (RUY-1244).
    Q_INVOKABLE void mockSetUpdateAvailable(const QString &appId, bool available);
    // An install or an update of this app ends "refused", until mockReset (RUY-2227).
    Q_INVOKABLE void mockSetRefused(const QString &appId, const QString &reason = QString());
    // Every later search answers after ms, until mockReset (T-377: the Store page before the
    // service's answer to its filter).
    Q_INVOKABLE void mockSearchReplyDelay(int ms);
    // How often `catalogue` was read (the whole list, converted for QML each time): the Store page
    // reads it never, its cards look their records up with app() (T-377).
    Q_INVOKABLE int mockCatalogueReads() const { return m_catalogueReads; }
    // Whether the caller is an admin (true until mockReset): otherwise the mock refuses the permission
    // changes, and an install or update that needs an admin's PIN and comes without, as the service does.
    Q_INVOKABLE void mockPermissionsCallerAdmin(bool admin);
    // Whether the apps' source can say what they ask for (true until mockReset). true again is told as the
    // service tells it: the catalogue changed, with the same apps.
    Q_INVOKABLE void mockPermissionsReadable(bool readable);
    // A newer version of an app that is not installed asks for these, until mockReset; nobody is told.
    Q_INVOKABLE void mockSetPermissions(const QString &appId, const QStringList &permissions);
    // The next permission read answers after ms with what it read when asked, and how many are still due.
    Q_INVOKABLE void mockPermissionsDelayed(int ms);
    Q_INVOKABLE int mockPendingPermissionReplies() const;
    // How many GetPermissions the shell asked since mockReset (RUY-854: a hidden pane asks none).
    Q_INVOKABLE int mockPermissionReads() const;
    // The same for the batch read (loadWithdrawnCounts): the next one answers after ms with what it read when
    // asked; how many are still due; how many the shell asked since mockReset (RUY-1190: one per visit).
    Q_INVOKABLE void mockWithdrawnCountsDelayed(int ms);
    Q_INVOKABLE int mockPendingWithdrawnCountReplies() const;
    Q_INVOKABLE int mockWithdrawnCountReads() const;

signals:
    void catalogueChanged();
    void catalogueReadChanged();
    // The service read its catalogue again (Store1 CatalogChanged): what loadApp() gave before may be old.
    void catalogueReread();
    void installedChanged();
    void resultsChanged();
    void jobsChanged();
    void queueChanged();
    void knownChanged();
    void jobActionDone(const QString &action, const QString &jobId, const QString &status);
    // days: [{ day "YYYY-MM-DD", bytes, jobs, failed }], newest first, empty unless status is "ok".
    void downloadStatsLoaded(const QString &status, const QVariantList &days);
    void availableChanged();
    void controllerFilterChanged();
    void searchFinished(const QString &query, const QVariantList &apps);
    // status: see api/dbus/org.ruyaos.Store1.xml (JobFinished statuses, plus request statuses).
    void jobFinished(const QString &appId, const QString &status);
    void appLoaded(const QString &appId);
    void appLoadFailed(const QString &appId);
    // The service's job table was applied (after a start or a restart of the service).
    void jobsReconciled();
    void permissionsLoaded(const QString &appId);
    // withdrawnCount() of some app changed.
    void withdrawnCountsChanged();
    // status: see api/dbus/org.ruyaos.Store1.xml ("ok", "forbidden", "not-withdrawable", "console-withdrawn", ...).
    void permissionChanged(const QString &appId, const QString &key, const QString &status);

private:
    void setAvailable(bool available);
    void setCatalogueRead(bool read);
    QVariantList toList(const QList<AppInfo> &apps) const;
    // Puts the permissions of app into the record of the same id in list; whether it changed.
    bool mergeDetails(QVariantList &list, const AppInfo &app) const;
    // Copies the installed/updateAvailable flags of m_installed into the apps of list.
    bool patchFlags(QVariantList &list) const;
    // Rebuilds m_catalogueIndex after m_catalogue was replaced.
    void indexCatalogue();

    std::unique_ptr<StoreBackend> m_backend;
    QVariantList m_catalogue;
    mutable int m_catalogueReads = 0;
    QHash<QString, int> m_catalogueIndex; // app id -> its position in m_catalogue (app(), once per Store card: T-377)
    QVariantList m_installed;
    QVariantList m_results;
    QVariantMap m_jobs;
    JobQueue m_queue; // every job not finished (`queue`)
    // Apps whose job was given up as failed when the service was lost -> the service's name for
    // that job ("" if unknown). An app leaves it once a later job of it is reported.
    QHash<QString, QString> m_lost;
    QHash<QString, QString> m_endReasons; // app id -> the reason its last job ended with, when it has one
    QHash<QString, QStringList> m_added; // app id -> what its update adds, from loadApp
    QHash<QString, QVariantMap> m_getOnly; // app id -> screenshots and releaseNotes, from loadApp (lists carry none)
    QHash<QString, QVariantMap> m_permissions; // app id -> the last GetPermissions answer (permissions())
    QHash<QString, int> m_withdrawnCounts; // app id -> withdrawn keys, only the apps that have any (withdrawnCount())
    QString m_lastQuery;
    bool m_gamepadOnly = false;
    bool m_available = false;
    bool m_catalogueRead = false;
};
