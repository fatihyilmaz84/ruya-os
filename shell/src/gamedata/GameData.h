#pragma once

#include "GameDataBackend.h"
#include "GameDataJobBook.h"

#include <QObject>
#include <QPointer>
#include <QQmlEngine>
#include <QStringList>
#include <QVariantList>
#include <QVariantMap>

#include <memory>

class Profiles;

// QML face of org.ruyaos.GameData1's shell-only calls (ADR-048 A10-A12, A16): the shell deletes,
// counts and lists the ROM collection's entries (what the ROM door's card and picker show, A11.3),
// reads the systems with their counts, and imports from a drive: the preview scan, Import, the
// import jobs, ImportAvailable and the locations' free space (RUY-1492; the import sheet's state
// is ImportSession's); and it adds and removes the locations on drives (RUY-2235, A42.1)
// and moves entries between the locations (RUY-2277, A42.8). Backend: RUYA_SERVICES picks it (ServicesChoice.h).
//
// Every call returns its number and its result signal repeats it, so a caller finds its own answer
// (the manager requests and the import sheet share this singleton). A status is the XML's: "ok",
// "invalid-argument", "not-found", "not-allowed", "busy", "unavailable" (an entry's drive is absent),
// addLocation's "unsupported", "read-only", "twin", "no-space" and "limit-reached", or "failed" (a
// call that fails on the bus is "failed").
class GameData : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON

    Q_PROPERTY(bool mock READ isMock CONSTANT)
    // The import, move and check jobs (ListJobs read once when the singleton is made, then JobChanged), oldest
    // first, each gameDataJobRecord(): the Job record in camelCase with `service` "gamedata" and
    // `mine` (started for the active profile; recomputed when it changes). A move's games go from `from`, one location
    // or "" for several, to `location`.
    Q_PROPERTY(QVariantList jobs READ jobs NOTIFY jobsChanged)
    // Whether `jobs` is what the service says: true when the newest read of its job table was answered; false before the
    // first answer, while a read is open, after a failed one and when the service is lost (a job that ran is then
    // "failed", "interrupted" in `jobs`).
    Q_PROPERTY(bool known READ isKnown NOTIFY knownChanged)
    // ImportAvailable (read once when the singleton is made, then ImportAvailableChanged): a
    // removable volume Import would take is mounted. False until the first answer.
    Q_PROPERTY(bool importAvailable READ importAvailable NOTIFY importAvailableChanged)

public:
    explicit GameData(std::unique_ptr<GameDataBackend> backend, QObject *parent = nullptr);
    ~GameData() override;

    static GameData *create(QQmlEngine *qmlEngine, QJSEngine *jsEngine);

    bool isMock() const { return m_backend->isMock(); }
    QVariantList jobs() const { return m_jobsView; }
    bool isKnown() const { return m_book.known(); }
    bool importAvailable() const { return m_importAvailable; }

    // Deletes the entries `ids` (the player confirmed). Answered by deleteFinished.
    Q_INVOKABLE quint64 deleteEntries(const QStringList &ids);
    // How many entries `filter` takes and their bytes (ListEntries' filter: `system`, `sha1s`,
    // `ids`; empty is the whole collection). Answered by countFinished.
    Q_INVOKABLE quint64 countEntries(const QVariantMap &filter);
    // One page of the entries `filter` takes, as gameDataEntry() shapes them: ordered by system,
    // title, id (the service's order; the shell sorts and searches what it holds). `filter` as
    // countEntries; `limit` is capped at 500 by the service. A "hash" request's matches are
    // { system, sha1s } (none, one or several entries: one per distinct primary sha1 it holds).
    // Answered by entriesFinished.
    Q_INVOKABLE quint64 listEntries(const QVariantMap &filter, int offset, int limit);
    // As listEntries, the manager's read (ManageList, RUY-1907): the entries that need a system are listed too, with
    // system "". The ROM door's delete card uses it, since the manager's Remove all asks to delete exactly those.
    // Answered by entriesFinished.
    Q_INVOKABLE quint64 listManagedEntries(const QVariantMap &filter, int offset, int limit);
    // Every system of systems.toml with its entry count and bytes (ManageSystems): the card's systems
    // line for "all" in one call. Answered by systemCountsFinished.
    Q_INVOKABLE quint64 systemCounts();

    // The import preview (Scan, ScanResult, CancelScan; ADR-048 A16). ImportSession drives them;
    // answered by previewScanFinished, previewResultFinished and cancelPreviewFinished, and
    // ScanFinished arrives as scanFinished(scan).
    Q_INVOKABLE quint64 previewScan(const QString &volume);
    Q_INVOKABLE quint64 previewResult(const QString &scan);
    Q_INVOKABLE quint64 cancelPreview(const QString &scan);
    // Import(volume, owner, {scan, systems}) (gameDataImportArgs: `systems` only with a scan, as
    // `as`). `owner` is the active profile's id. Answered by importFinished.
    Q_INVOKABLE quint64 importVolume(const QString &volume, const QString &owner, const QString &scan,
                                     const QStringList &systems);
    // ListJobs again (the book is replaced by the snapshot, brought up to date with the
    // JobChanged that came after it was asked). Answered by refreshJobsFinished, after `jobs` and `known` have changed.
    Q_INVOKABLE quint64 refreshJobs();
    // The files the job refused (JobProblems), at most 16; its `problems` and `duplicates` count them
    // all. Empty while it runs. Answered by jobProblemsFinished.
    Q_INVOKABLE quint64 jobProblems(const QString &job);
    // CancelJob for the active profile (an admin may cancel any job). Answered by cancelJobFinished.
    Q_INVOKABLE quint64 cancelJob(const QString &job);
    // ListLocations: the Location records (`free` is already net of the import's reserve; `size` is the total size of
    // a location's drive, also while it is away, 0 when it is not known and for the console).
    // Answered by locationsFinished.
    Q_INVOKABLE quint64 listLocations();
    // LocationDrives: { volume, location, state } for each drive that is plugged in: `state` "free", "added",
    // "read-only", "unsupported" or "twin". No drive is opened. Answered by locationDrivesFinished.
    Q_INVOKABLE quint64 locationDrives();
    // AddLocation for the active profile: the volume becomes a location of the collection, a folder RuyaOS/ROMs of its
    // own; nothing on the drive is deleted or overwritten. The games that are in that folder already are read and added
    // under their old ids, as a job of kind "rom-check". Answered by addLocationFinished.
    Q_INVOKABLE quint64 addLocation(const QString &volume);
    // RemoveLocation: the console forgets the location and its games; no file is deleted, and it works while the drive
    // is away. Answered by removeLocationFinished.
    Q_INVOKABLE quint64 removeLocation(const QString &location);
    // CountMove: what move() of the same would move, for the card that asks the player: `count` is { entries, bytes, need,
    // away, readonly, from }. `need`, never `bytes`, is what a location's `free` is compared with; `away` and `readonly`
    // are entries that stay where they are; `from` is the one location the entries are at, "" for several. From the
    // service's index alone: no drive is asked. Answered by countMoveFinished.
    Q_INVOKABLE quint64 countMove(const QVariantMap &filter, const QString &location);
    // Move for the active profile (the player confirmed): the entries `filter` takes (listManagedEntries' filter, and
    // `location`, `state`) go to `location`, "internal" or a drive's, as a job of kind "rom-move". Those that are there
    // already are left out; none left: "ok" with no job. While one is open, or not all have room there, none moves:
    // "in-use", "no-space". A game a job cannot move stays where it is (jobProblems).
    // Answered by moveFinished.
    Q_INVOKABLE quint64 move(const QVariantMap &filter, const QString &location);
    // The job `id` as `jobs` shows it, or an empty map.
    Q_INVOKABLE QVariantMap job(const QString &id) const;

    // Tests only, and only with the mock backend (otherwise no-ops).
    Q_INVOKABLE void mockReset();
    // Every call after this is answered `status` and changes nothing; "" ends it.
    Q_INVOKABLE void mockFault(const QString &status);
    // Replies arrive after `ms`; mockPendingReplies() counts those still on their way.
    Q_INVOKABLE void mockReplyDelay(int ms);
    Q_INVOKABLE int mockPendingReplies() const;
    // The collection: { id: bytes }.
    Q_INVOKABLE void mockSetEntries(const QVariantMap &entries);
    // One entry that needs a system for each id (only listManagedEntries holds them).
    Q_INVOKABLE void mockAddNeedsSystem(const QStringList &ids);
    // The entry `id`, which needs a system and has the files of the entry `of` (`dropped`: all but its last).
    Q_INVOKABLE void mockAddCopy(const QString &id, const QString &of, bool dropped = false);
    Q_INVOKABLE QVariantMap mockEntries() const;
    // The calls that reached the service, in order: { op: "delete", ids }, { op: "count", filter },
    // { op: "list", filter, offset, limit }, { op: "systems" }, { op: "scan", volume },
    // { op: "scanResult", scan }, { op: "cancelScan", scan }, { op: "import", volume, owner, args },
    // { op: "listJobs" }, { op: "jobProblems", job }, { op: "cancelJob", job, profile, admin }, { op: "importAvailable" },
    // { op: "locations" }, { op: "locationDrives" }, { op: "addLocation", volume, owner },
    // { op: "removeLocation", location }, { op: "countMove", filter, location } or { op: "move", filter, location, owner }.
    Q_INVOKABLE QVariantList mockCalls() const;
    // What the next scans find: { result, systems, incomplete, problems } (MockGameDataBackend::setScan).
    Q_INVOKABLE void mockSetScan(const QVariantMap &scan);
    // A held scan stays "running" until mockFinishScan(); unheld, it finishes before its reply.
    Q_INVOKABLE void mockHoldScan(bool hold);
    Q_INVOKABLE void mockFinishScan();
    // The service's ScanFinished for `scan`, now (a late one of a scan that is not the current one).
    Q_INVOKABLE void mockSignalScanFinished(const QString &scan);
    // The volume leaves (a running scan: ScanFinished, then not-found; a finished one: dropped silently).
    Q_INVOKABLE void mockUnplug(const QString &volume);
    // The drives that are plugged in: volume id -> what the drive is ("free", "read-only", "unsupported", "twin",
    // "no-space", "failed": MockGameDataBackend::setDrives). A location's drive that is not among them is away.
    Q_INVOKABLE void mockSetDrives(const QVariantMap &drives);
    // Another drive, with nothing on it, has the volume id `volume` now; the location that was on it is away.
    Q_INVOKABLE void mockSwapDrive(const QString &volume);
    // What a location on `volume` is: { name, entries, bytes, free, size }, each only when given (MockGameDataBackend::setDriveFacts).
    Q_INVOKABLE void mockSetDriveFacts(const QString &volume, const QVariantMap &facts);
    // What the next checks find beside the games: { added, bytes, duplicates, problems } (MockGameDataBackend::setCheck).
    Q_INVOKABLE void mockSetCheck(const QVariantMap &check);
    // What the next moves can't move beside the games they take: { problems, total } (MockGameDataBackend::setMove).
    Q_INVOKABLE void mockSetMove(const QVariantMap &move);
    // The free bytes of "internal" in ListLocations; a move to it that needs more is "no-space".
    Q_INVOKABLE void mockSetFree(double bytes);
    // The entries `ids` are open in an app: a move of one of them is "in-use".
    Q_INVOKABLE void mockSetOpen(const QStringList &ids);
    // Something else fills the target while the next moves run: the games past `bytes` stay ("no-space" problems); 0 ends it.
    Q_INVOKABLE void mockFillDuringMove(double bytes);
    Q_INVOKABLE void mockSetImportAvailable(bool available);
    // Tests only, mock only: the service's EntriesChanged with these arrays.
    Q_INVOKABLE void mockEntriesChanged(const QStringList &added, const QStringList &removed, const QStringList &changed,
                                        const QStringList &behind);
    // The next jobs end "failed" with `reason` ("" : "ok"); a held job waits for mockStepJob(); an
    // overtaking job's first JobChanged comes before the Import reply.
    Q_INVOKABLE void mockJobFailure(const QString &reason);
    Q_INVOKABLE void mockHoldJob(bool hold);
    Q_INVOKABLE void mockStepJob();
    Q_INVOKABLE void mockJobOvertakes(bool overtakes);
    // The service restarts (MockGameDataBackend::restart): no ScanFinished, no JobChanged.
    Q_INVOKABLE void mockRestart();
    // The two halves of it: the service's name goes, and comes back.
    Q_INVOKABLE void mockServiceLost();
    Q_INVOKABLE void mockServiceRegained();

signals:
    void deleteFinished(quint64 call, const QString &status, const QStringList &removed);
    void countFinished(quint64 call, const QString &status, quint64 entries, quint64 bytes);
    // `entries`: gameDataEntry() maps, in the service's order.
    void entriesFinished(quint64 call, const QString &status, const QVariantList &entries);
    // `systems`: { id, name, entries, bytes } each, in systems.toml's order.
    void systemCountsFinished(quint64 call, const QString &status, const QVariantList &systems);

    void previewScanFinished(quint64 call, const QString &status, const QString &scan);
    // The Scan record, the ScanSystem, ScanIncomplete and ScanProblem records with the XML's keys.
    void previewResultFinished(quint64 call, const QString &status, const QVariantMap &result,
                               const QVariantList &systems, const QVariantList &incomplete,
                               const QVariantList &problems);
    void cancelPreviewFinished(quint64 call, const QString &status);
    void scanFinished(const QString &scan);
    void importFinished(quint64 call, const QString &status, const QString &job);
    void refreshJobsFinished(quint64 call, const QString &status);
    // The ScanProblem records { file, member, reason, code }: the problems, then the duplicates.
    void jobProblemsFinished(quint64 call, const QString &status, const QVariantList &problems);
    void cancelJobFinished(quint64 call, const QString &status);
    void locationsFinished(quint64 call, const QString &status, const QVariantList &locations);
    void locationDrivesFinished(quint64 call, const QString &status, const QVariantList &drives);
    // `location`: the new location's id, or the one the drive already was; `job`: the id of the check of the games that
    // are on the drive, "" when there are none the console does not know. Both "" unless "ok".
    void addLocationFinished(quint64 call, const QString &status, const QString &location, const QString &job);
    void removeLocationFinished(quint64 call, const QString &status);
    void countMoveFinished(quint64 call, const QString &status, const QVariantMap &count);
    // `job`: the job's id; "" when every entry is there already, and unless "ok".
    void moveFinished(quint64 call, const QString &status, const QString &job);
    // A drive's location was added or removed, its drive came or went, or the service started again: read listLocations
    // again, and what lists entries with their `available`.
    void locationsChanged();
    // The collection changed (EntriesChanged): what counts entries reads them again (listLocations' numbers).
    void entriesChanged();
    // Entries left the collection, or it is to be listed again (also when the service starts): a removed
    // game may be among what the console still has choices for (RUY-2455).
    void entriesMayBeGone();
    void jobsChanged();
    void knownChanged();
    void importAvailableChanged();
    // GameData1 stopped or restarted: its scan is gone without a ScanFinished (ImportSession ends
    // it). The jobs and ImportAvailable are read again when it has an owner again.
    void serviceLost();

private:
    Profiles *profiles() const;
    QString activeProfile() const;
    // `jobs` from the book and the active profile.
    void rebuildJobs();
    void announceKnown();
    void onJobsListed(quint64 call, const QString &status, const QList<GameDataJob> &jobs);
    void setImportAvailable(bool available);
    void readImportAvailable();

    std::unique_ptr<GameDataBackend> m_backend;
    quint64 m_calls = 0;
    QPointer<QQmlEngine> m_engine;
    GameDataJobBook m_book;
    QHash<quint64, quint64> m_listRequests; // ListJobs call -> its book request
    QVariantList m_jobsView;
    bool m_importAvailable = false;
    quint64 m_availableCall = 0;
};
