#pragma once

#include "GameDataBackend.h"

#include <QHash>
#include <QMap>
#include <QVariantList>

#include <functional>

// In-memory GameData1 as the service answers Delete, CountEntries, ListEntries and ManageSystems: a
// collection of entries (the service's Entry records, ordered by system, title, id), an id no entry
// has left out of `removed`, 1 to 500 ids to delete, the filter keys `system`, `sha1s` and `ids`
// checked as the service checks them (a key, a type or a value outside the grammar is
// "invalid-argument"; an empty list takes nothing), an answer on the next event loop turn like D-Bus.
//
// The default collection has 42 entries of five systems: three that older tests name (ids ...01 to
// ...03 with 4, 700 and 32 MiB), a 3-disc set, an incomplete set (one disc missing), an
// unidentified file (no region) and generated ones. The records carry `identified` and `missing`
// too: the service's Entry record does not serve them yet (see gameDataEntry()), the mock does so
// the picker's states can be built and tested.
class MockGameDataBackend final : public GameDataBackend
{
    Q_OBJECT

public:
    explicit MockGameDataBackend(QObject *parent = nullptr);

    bool isMock() const override { return true; }
    void deleteEntries(quint64 call, const QStringList &ids) override;
    void countEntries(quint64 call, const QVariantMap &filter) override;
    void listEntries(quint64 call, const QVariantMap &filter, quint32 offset, quint32 limit) override;
    void listManagedEntries(quint64 call, const QVariantMap &filter, quint32 offset, quint32 limit) override;
    void systemCounts(quint64 call) override;
    void previewScan(quint64 call, const QString &volume) override;
    void previewResult(quint64 call, const QString &scan) override;
    void cancelPreview(quint64 call, const QString &scan) override;
    void importVolume(quint64 call, const QString &volume, const QString &owner, const QString &scan,
                      const QStringList &systems) override;
    void listJobs(quint64 call) override;
    void jobProblems(quint64 call, const QString &job) override;
    void cancelJob(quint64 call, const QString &job, const QString &profile, bool admin) override;
    void importAvailable(quint64 call) override;
    void listLocations(quint64 call) override;
    void locationDrives(quint64 call) override;
    void addLocation(quint64 call, const QString &volume, const QString &owner) override;
    void removeLocation(quint64 call, const QString &location) override;
    void countMove(quint64 call, const QVariantMap &filter, const QString &location) override;
    void move(quint64 call, const QVariantMap &filter, const QString &location, const QString &owner) override;

    // Tests only. Every call after this answers `status` and changes nothing ("busy", "failed",
    // "invalid-argument", "unavailable"); "" is the service answering normally again.
    void setFault(const QString &status) { m_fault = status; }
    // Replies arrive after `ms` (0: next turn); the number still on their way.
    void setReplyDelay(int ms) { m_delay = ms; }
    int pendingReplies() const { return m_pending; }
    // The collection as entry id -> bytes (all members); setting it replaces the collection with one
    // single-file entry of the "snes" system per id.
    void setEntries(const QMap<QString, quint64> &entries);
    // Adds one entry that needs a system (system "") for each id: only the managed list holds them.
    void addNeedsSystem(const QStringList &ids);
    // Adds the entry `id`, which needs a system and has the files of the entry `of` in another order and by other names
    // (`dropped`: without its last one); nothing when there is no entry `of`.
    void addCopy(const QString &id, const QString &of, bool dropped);
    QMap<QString, quint64> entries() const;
    // The calls that reached the service, in order: {op: "delete", ids}, {op: "count", filter},
    // {op: "list", filter, offset, limit}, {op: "systems"}, {op: "scan", volume},
    // {op: "scanResult", scan}, {op: "cancelScan", scan}, {op: "import", volume, owner, args},
    // {op: "listJobs"}, {op: "jobProblems", job}, {op: "cancelJob", job, profile, admin}, {op: "importAvailable"},
    // {op: "locations"}, {op: "locationDrives"}, {op: "addLocation", volume, owner}, {op: "removeLocation", location},
    // {op: "countMove", filter, location} or {op: "move", filter, location, owner}.
    QVariantList calls() const { return m_calls; }
    void reset();

    // What the next scans find: { result, systems, incomplete, problems } with the XML's keys. `result` is
    // laid over a finished "ok" Scan record with every count 0, except `games` and `bytes`, which
    // are the sums of `systems` unless given. An empty map is the default drive (three groups, a
    // duplicate, an incomplete set).
    void setScan(const QVariantMap &scan);
    // While held, a scan stays "running" until finishScan(); otherwise it finishes at once and its
    // ScanFinished is sent before the Scan reply (the race the shell must survive).
    void holdScan(bool hold) { m_holdScan = hold; }
    void finishScan();
    // The volume leaves: Scan and Import of it answer "not-found"; its held scan is dropped (a
    // running one sends ScanFinished first, a finished one goes silently, as the service does).
    void unplug(const QString &volume);
    // The drives that are plugged in, volume id -> what the drive is: "free", "read-only", "unsupported" or "twin"
    // (LocationDrives' states, which AddLocation answers too), "no-space" or "failed" (a free drive whose AddLocation
    // answers that). A location's drive keeps its volume id here; one that is not named is away. The games of a location
    // that is removed stay on its drive: AddLocation of it again starts a check that files them.
    void setDrives(const QVariantMap &drives);
    // Another drive has the volume id `volume` now: a location on it, its facts and what was left on that drive go away with
    // the first one.
    void swapDrive(const QString &volume);
    // What ListLocations says of a location on `volume`, each only when given: `name` (default "Mock drive"), `entries`
    // and `bytes` in place of what the collection holds there, `free` (also for a move to it), `size` (default 1 TiB).
    void setDriveFacts(const QString &volume, const QVariantMap &facts) { m_driveFacts.insert(volume, facts); }
    // The next checks also find this, on any location's drive, and so there is one for a drive with nothing left on it:
    // `problems` (JobProblems' records), `total` (how many there are, when more than those), `duplicates`, and `added`
    // and `bytes` for games the collection does not hold. An empty map ends it.
    void setCheck(const QVariantMap &check) { m_check = check; }
    // The next moves also could not move this, whether they end "ok" or fail: `problems` (JobProblems' records) and `total` (how
    // many there are, when more than those). `moved`: how many games are at the target when one fails, 0 if not given. An empty
    // map ends it.
    void setMove(const QVariantMap &move) { m_move = move; }
    // The entries that are open in an app: Move of one of them is "in-use".
    void setOpen(const QStringList &ids) { m_open = ids; }
    // Something else fills the target of the next moves once they run: only `bytes` are left for their games; 0 ends it.
    void fillDuringMove(quint64 bytes) { m_leftDuringMove = bytes; }
    // The free bytes of "internal" that ListLocations reports, and that a move to it has.
    void setFree(quint64 bytes) { m_free = bytes; }
    void setImportAvailable(bool available);
    // The next jobs end "failed" with `reason` ("" : they end "ok"), an import after the scan phase, a move or a
    // check before its first game. Both end "drive-gone" by themselves when the location's drive is taken away (setDrives), with the
    // games of its first batch at the target when it got that far; the games that do not fit are its problems. An "ok" import
    // did what its scan said: it added the games of the chosen groups, and counts and names the scan's
    // duplicates, files that are not games and problems; "bad-archive" names that archive; any other
    // ending counts nothing.
    void setJobFailure(const QString &reason) { m_jobFailure = reason; }
    // While held, a job stays at its current step until stepJob(); otherwise its steps follow one
    // per event loop turn.
    void holdJob(bool hold) { m_holdJob = hold; }
    void stepJob();
    // The job's first JobChanged is sent before the Import reply.
    void setJobOvertakes(bool overtakes) { m_jobOvertakes = overtakes; }
    // The service restarts as ruya-gamedata does: its scan is dropped and a running job ends
    // "failed", reason "interrupted", both without a signal; then serviceLost and serviceStarted.
    void restart();
    // The first half of it, at once: serviceLost only.
    void loseService();

private:
    struct HeldScan
    {
        QString id;
        QString volume;
        bool running = true;
        QVariantMap result;
        QList<QVariantMap> systems;
        QList<QVariantMap> incomplete;
        QList<QVariantMap> problems;
    };

    // A location on a drive: its id and its drive's volume id.
    struct DriveLocation
    {
        QString id;
        QString volume;
    };

    // One JobChanged still to come: the job's record then, and the entries that are at the location of the move or the
    // check by it.
    struct JobStep
    {
        QVariantMap record;
        QStringList placed;
    };

    // What a Move of some entries to a location would move (CountMove's values), and those records.
    struct MoveTally
    {
        quint32 entries = 0;
        quint64 bytes = 0;
        quint64 need = 0;
        quint32 away = 0;
        quint32 readOnly = 0;
        QString from;
        QList<QVariantMap> going;
        QList<QPair<QVariantMap, QString>> staying; // an entry on a drive that is not there or read-only, and the problem's code
    };

    template<typename F> void later(F &&reply);
    // Where the entry `id` is: "internal", or a location's id.
    QString placeOf(const QString &id) const { return m_places.value(id, QStringLiteral("internal")); }
    // What Move and CountMove say of the target: "ok", "invalid-argument", "not-found", "unavailable" or "read-only".
    QString targetStatus(const QString &location) const;
    // What Move answers for entries that the filter takes; `tally` is of them.
    QString moveStatus(const MoveTally &tally, const QString &location) const;
    MoveTally tallyOf(const QList<QVariantMap> &taken, const QString &location) const;
    // The bytes that are free at a location.
    quint64 freeAt(const QString &location) const;
    // The job `first` of `owner` runs, with `m_steps` to come; `reply` is the call's answer.
    void startJob(const QString &owner, const QVariantMap &first, const std::function<void()> &reply);
    // The location whose drive is `volume`, or null.
    const DriveLocation *locationOn(const QString &volume) const;
    // A check of the games that are left on the location's drive is the running job; it answers the AddLocation `call`.
    void startCheck(quint64 call, const DriveLocation &location, const QString &owner);
    // The entry `id` is in the collection again when a removed location left it on its drive.
    void fileLeft(const QString &id);
    // What AddLocation answers, "ok" also for a drive that is a location already.
    QString addStatus(const QString &volume, const QString &owner) const;
    void announceLocations();
    void announceEntries(const QStringList &removed = {}, const QStringList &changed = {});
    // A location's name: its drive's label.
    QString nameOf(const DriveLocation &location) const;
    // What the old owner of the name leaves behind: no scan, and its running job interrupted.
    void endOwner();
    // The running job of `m_stepJob` ends as it is; a move and a check keep what they did.
    void endJob(GameDataJob &job, const QString &status, const QString &reason);
    // Does `filter` hold for every key it gives (false when the service would refuse the filter)?
    // `taken` gets the records it takes.
    // `managed` (ManageList's filter): the key `location` too, and the entries that need a system (system "") are taken too, as ManageList does; the plain calls never take them.
    bool takes(const QVariantMap &filter, QList<QVariantMap> *taken, bool managed = false) const;
    void list(quint64 call, const QVariantMap &filter, quint32 offset, quint32 limit, bool managed);
    // The held scan ends: its result is the scan set by setScan; ScanFinished follows.
    void endScan();
    // Drops the held scan; a running one sends ScanFinished first.
    void dropScan();
    // The status Import answers for these arguments (the service's checks), "ok" or a refusal.
    QString importStatus(const QString &volume, const QString &owner, const QVariantMap &args) const;
    bool jobRunning() const;
    // Whether the drive the running move moves to, or the running check reads, is away.
    bool targetIsLost() const;
    // Sends the running job's next step (its record changes in the table, then JobChanged).
    void nextStep();

    QList<QVariantMap> m_records; // the service's Entry records (plus identified, missing)
    QVariantList m_calls;
    QString m_fault;
    int m_delay = 0;
    int m_pending = 0;

    QVariantMap m_scanSpec;
    bool m_holdScan = false;
    bool m_hasScan = false;
    HeldScan m_scan;
    int m_scans = 0;
    QStringList m_unplugged;
    quint64 m_free = 0;
    quint64 m_leftDuringMove = 0;   // 0: nothing fills the target
    QStringList m_open;
    QVariantMap m_drives;
    QHash<QString, QVariantMap> m_driveFacts;
    QVariantMap m_check;
    QVariantMap m_move;
    QList<DriveLocation> m_locations;
    int m_locationCount = 0;
    bool m_available = false;
    QString m_jobFailure;
    bool m_holdJob = false;
    bool m_jobOvertakes = false;
    QList<GameDataJob> m_jobs;     // the job table, oldest first
    QList<JobStep> m_steps;        // the running job's steps still to come
    QString m_stepJob;             // its id
    QString m_jobTarget;           // the location a running move moves to or a check is of; "" for an import
    QStringList m_placed;          // the entries the running move or check has put there
    QHash<QString, QList<QVariantMap>> m_left; // volume -> the entries a removed location left on that drive
    QHash<QString, QString> m_places; // entry id -> location, of those that are not in "internal"
    int m_jobCount = 0;
    QHash<QString, QList<QVariantMap>> m_jobProblems; // what each job refused, by its id
};
