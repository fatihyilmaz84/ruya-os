#pragma once

#include "GameDataJobBook.h"

#include <QList>
#include <QObject>
#include <QString>
#include <QStringList>
#include <QVariantMap>

// Transport behind the GameData QML singleton: org.ruyaos.GameData1 over D-Bus
// (api/dbus/org.ruyaos.GameData1.xml), or an in-memory mock. Results arrive asynchronously through
// signals, so QML code behaves the same with either. Status strings: see the XML ("ok",
// "invalid-argument", "not-found", "not-allowed", "busy", "unavailable", "failed"; a call that fails
// on the bus is "failed").
//
// Each call carries a number the facade chose, and its result signal repeats it: a caller knows
// which of its calls an answer is (the same facade serves the manager requests and the import
// sheet). The members the shell calls: Delete, CountEntries, ListEntries (the cards of the ROM door,
// ADR-048 A11.3) and ManageSystems (the systems with their counts); the import (RUY-1492, ADR-048
// A16): the preview Scan, ScanResult and CancelScan with ScanFinished, Import, ListJobs,
// JobProblems and CancelJob with JobChanged, ImportAvailable with ImportAvailableChanged, and ListLocations. The
// preview methods are named apart from Storage's own drive scan (previewScan, previewResult,
// cancelPreview).
class GameDataBackend : public QObject
{
    Q_OBJECT

public:
    using QObject::QObject;

    virtual bool isMock() const = 0;
    // Deletes the entries `ids` (1 to 500; the player confirmed). The result lists the ids removed.
    virtual void deleteEntries(quint64 call, const QStringList &ids) = 0;
    // How many entries `filter` takes and how many bytes they hold (ListEntries' filter).
    virtual void countEntries(quint64 call, const QVariantMap &filter) = 0;
    // One page of the entries `filter` takes (ListEntries: ordered by system, title, id; `limit` is
    // capped at 500 by the service). The result carries the service's Entry records, their nested
    // values plain (ruya::dbus::plainValue).
    virtual void listEntries(quint64 call, const QVariantMap &filter, quint32 offset, quint32 limit) = 0;
    // As listEntries, the manager's read (ManageList): the entries that need a system are listed too, with
    // system "". The same filter keys (system, ids), the same records, answered by entriesFinished.
    virtual void listManagedEntries(quint64 call, const QVariantMap &filter, quint32 offset, quint32 limit) = 0;
    // Every system with its entry count and bytes (ManageSystems), in systems.toml's order: one
    // call for what a count per system would take a call each.
    virtual void systemCounts(quint64 call) = 0;

    // Scan: starts the preview of the removable volume `volume`; answered with "scan-<n>".
    virtual void previewScan(quint64 call, const QString &volume) = 0;
    // ScanResult: the Scan record (a{sv}), its ScanSystem, ScanIncomplete and ScanProblem records.
    virtual void previewResult(quint64 call, const QString &scan) = 0;
    // CancelScan: stops and drops the scan.
    virtual void cancelPreview(quint64 call, const QString &scan) = 0;
    // Import(volume, owner, {scan, systems}): the args as gameDataImportArgs (GameDataImport.h) builds
    // them, in both backends.
    virtual void importVolume(quint64 call, const QString &volume, const QString &owner, const QString &scan,
                              const QStringList &systems) = 0;
    // ListJobs: every job, oldest first, each with its owner.
    virtual void listJobs(quint64 call) = 0;
    // JobProblems: the ScanProblem records of the files the job refused, at most 16.
    virtual void jobProblems(quint64 call, const QString &job) = 0;
    // CancelJob(job, profile, admin).
    virtual void cancelJob(quint64 call, const QString &job, const QString &profile, bool admin) = 0;
    // ImportAvailable.
    virtual void importAvailable(quint64 call) = 0;
    // ListLocations: the Location records (`free` is already net of the import's 2 GiB reserve).
    virtual void listLocations(quint64 call) = 0;
    // LocationDrives: the LocationDrive records of the drives that are plugged in and can be one.
    virtual void locationDrives(quint64 call) = 0;
    // AddLocation(volume, owner, {}): the volume becomes a location (`owner`: the active profile's id).
    virtual void addLocation(quint64 call, const QString &volume, const QString &owner) = 0;
    // RemoveLocation(location, {}): no file is deleted.
    virtual void removeLocation(quint64 call, const QString &location) = 0;
    // CountMove(filter, location): what a Move of the same would move, nothing is changed.
    virtual void countMove(quint64 call, const QVariantMap &filter, const QString &location) = 0;
    // Move(filter, location, owner, {}): the entries of ManageList's `filter` go to the location, as a job.
    virtual void move(quint64 call, const QVariantMap &filter, const QString &location, const QString &owner) = 0;

public:
    // EntriesChanged as it came: the one rule of which signals follow it, for the bus and the mock.
    void heardEntriesChanged(const QStringList &added, const QStringList &removed, const QStringList &changed,
                             const QStringList &behind)
    {
        const bool all = added.isEmpty() && removed.isEmpty() && changed.isEmpty() && behind.isEmpty();
        // Only the pictures behind some games changed: no list and no count is another.
        if (added.isEmpty() && removed.isEmpty() && changed.isEmpty() && !behind.isEmpty())
            return;
        emit entriesChanged();
        if (all || !removed.isEmpty())
            emit entriesMayBeGone();
    }

signals:
    void deleteFinished(quint64 call, const QString &status, const QStringList &removed);
    void countFinished(quint64 call, const QString &status, quint64 entries, quint64 bytes);
    void entriesFinished(quint64 call, const QString &status, const QList<QVariantMap> &records);
    // `systems`: { id, name, entries, bytes } each.
    void systemCountsFinished(quint64 call, const QString &status, const QList<QVariantMap> &systems);

    void previewScanFinished(quint64 call, const QString &status, const QString &scan);
    // The records with the XML's keys (nested values plain); empty unless "ok".
    void previewResultFinished(quint64 call, const QString &status, const QVariantMap &result,
                               const QList<QVariantMap> &systems, const QList<QVariantMap> &incomplete,
                               const QList<QVariantMap> &problems);
    void cancelPreviewFinished(quint64 call, const QString &status);
    void importFinished(quint64 call, const QString &status, const QString &job);
    void jobsListed(quint64 call, const QString &status, const QList<GameDataJob> &jobs);
    // `problems`: the records with the XML's keys; empty unless "ok".
    void jobProblemsFinished(quint64 call, const QString &status, const QList<QVariantMap> &problems);
    void cancelJobFinished(quint64 call, const QString &status);
    void importAvailableFinished(quint64 call, const QString &status, bool available);
    void locationsFinished(quint64 call, const QString &status, const QList<QVariantMap> &locations);
    void locationDrivesFinished(quint64 call, const QString &status, const QList<QVariantMap> &drives);
    // `location`: the location's id, also of one that was there; `job`: the check of the games that are on the drive
    // already, empty when there are none. Both empty unless "ok".
    void addLocationFinished(quint64 call, const QString &status, const QString &location, const QString &job);
    void removeLocationFinished(quint64 call, const QString &status);
    // `count`: { entries, bytes, need, away, readonly, from }, CountMove's values; 0 and "" unless "ok".
    void countMoveFinished(quint64 call, const QString &status, const QVariantMap &count);
    // `job`: empty when every entry is there already, and unless "ok".
    void moveFinished(quint64 call, const QString &status, const QString &job);

    // The service's signals: ScanFinished, JobChanged (owner and record), ImportAvailableChanged,
    // LocationsChanged, and EntriesChanged without its ids (nothing in the shell reads them: the lists are read again).
    // entriesMayBeGone follows it when entries left the index, or all four arrays were empty ("list again"): what
    // looks for removed games then asks (RUY-2455).
    void scanFinished(const QString &scan);
    void jobChanged(const GameDataJob &job);
    void importAvailableChanged(bool available);
    void locationsChanged();
    void entriesChanged();
    void entriesMayBeGone();
    // The service's bus name lost its owner (it stopped or restarted): its scan is gone without a
    // ScanFinished, and a job that was running becomes "failed", reason "interrupted", at its next
    // start without a JobChanged.
    void serviceLost();
    // The bus name has an owner again (or for the first time): ListJobs and ImportAvailable are
    // read again.
    void serviceStarted();
};
