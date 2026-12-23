#pragma once

#include <QObject>
#include <QPointer>
#include <QQmlEngine>
#include <QStringList>
#include <QVariantList>
#include <QVariantMap>

class GameData;
class Profiles;
class Storage;

// The import sheet's state (ADR-048 A16; RUY-1492), so the sheet (RUY-1740) is UI only: one
// preview scan of one volume at a time, its result, the groups the player chose, the free space
// they need, and the Import that consumes the scan. It talks to the service through the GameData
// singleton (its own call numbers; another caller's answers are not its) and follows Storage's
// volumes and the active profile.
//
// `state`:
//   idle           nothing held (before start(), after cancel(), after an Import was answered "ok")
//   scanning       the Scan was sent, or the scan is still "running"
//   ready          the scan ended "ok" with games to import
//   empty          it ended "ok" with no game and no duplicate
//   allDuplicates  it ended "ok" with no new game, every one already in the library
//   unreadable     it ended "failed", reason "drive-unreadable"; or Scan answered "not-found" for a
//                  drive Storage still lists as mounted: the service refuses it (RUY-2203)
//   gone           the drive was unplugged: Storage stopped listing the volume, or does not list it
//                  when Scan, ScanResult or Import answers "not-found" or the scan ended "cancelled"
//   failed         anything else: `reason` holds the service's word (a call's status: "busy",
//                  "failed", "not-allowed", "invalid-argument", or "not-found" of ScanResult or
//                  Import while the drive is still listed, a scan the service no longer holds; or
//                  the scan's reason or "cancelled"), or "restarted" (GameData1 stopped or
//                  restarted and took its scan with it)
//
// The rules of A16 points 1, 7 and 8: a scan is not a job. ScanFinished and ScanResult of any
// scan but the current one are ignored. ScanFinished can arrive before the Scan reply, so after
// an "ok" reply ScanResult is asked once; a "running" answer waits for ScanFinished. Import
// consumes the scan (a retry is a new start()).
//
// Cost of one start(): Scan, ListLocations and ScanResult (one more ScanResult if the first found
// the scan still running): three or four calls, whatever the drive holds.
class ImportSession : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON

    Q_PROPERTY(QString state READ state NOTIFY changed)
    Q_PROPERTY(QString volume READ volume NOTIFY changed)
    Q_PROPERTY(QString scanId READ scanId NOTIFY changed)
    // Why the state is `failed` or `unreadable`: a status or the scan's reason; "" otherwise.
    Q_PROPERTY(QString reason READ reason NOTIFY changed)
    // The Scan record with the XML's keys (state, status, reason, files, folders, games, bytes,
    // duplicates, not_games, incomplete, problems); empty until the scan finished.
    Q_PROPERTY(QVariantMap result READ result NOTIFY changed)
    // The ScanSystem records ({ system, games, multi_disc, bytes, unchecked, duplicates, room }; systems.toml's order,
    // "" last; `unchecked`: those of the games only the import can check, ADR-048 A25),
    // the ScanIncomplete records ({ title, missing }) and the ScanProblem records ({ file, member,
    // reason, code }; the first 16, `result.problems` counts them all; ADR-048 A16 point 12).
    Q_PROPERTY(QVariantList systems READ systems NOTIFY changed)
    Q_PROPERTY(QVariantList incomplete READ incomplete NOTIFY changed)
    Q_PROPERTY(QVariantList problems READ problems NOTIFY changed)
    // The free bytes of "internal" (ListLocations: already net of the import's reserve); -1 while
    // unknown.
    Q_PROPERTY(qint64 free READ free NOTIFY changed)
    // The groups to import (system ids, "" for the entries that need a system), in `systems`'
    // order: all of them when the scan is read.
    Q_PROPERTY(QStringList selected READ selected NOTIFY changed)
    Q_PROPERTY(qint64 toCopyBytes READ toCopyBytes NOTIFY changed)
    Q_PROPERTY(int toCopyGames READ toCopyGames NOTIFY changed)
    // What the import of the chosen groups needs free while it runs (their `room`: also the entries
    // that are in the collection already, which are copied to compare them).
    Q_PROPERTY(qint64 neededBytes READ neededBytes NOTIFY changed)
    // How many of those are in the collection already (`neededBytes` is then more than the games to copy).
    Q_PROPERTY(int knownGames READ knownGames NOTIFY changed)
    // `neededBytes` fit in `free` (true while `free` is unknown: the job's no-space rule decides).
    Q_PROPERTY(bool enoughSpace READ enoughSpace NOTIFY changed)
    // The job the last "ok" Import started, as GameData.jobs shows it (kept current); empty before.
    Q_PROPERTY(QVariantMap job READ job NOTIFY jobChanged)

public:
    ImportSession(GameData *gameData, Storage *storage, Profiles *profiles, QObject *parent = nullptr);

    static ImportSession *create(QQmlEngine *qmlEngine, QJSEngine *jsEngine);

    QString state() const { return m_state; }
    QString volume() const { return m_volume; }
    QString scanId() const { return m_scanId; }
    QString reason() const { return m_reason; }
    QVariantMap result() const { return m_result; }
    QVariantList systems() const { return m_systems; }
    QVariantList incomplete() const { return m_incomplete; }
    QVariantList problems() const { return m_problems; }
    qint64 free() const { return m_free; }
    QStringList selected() const { return m_selected; }
    qint64 toCopyBytes() const;
    int toCopyGames() const;
    qint64 neededBytes() const;
    int knownGames() const;
    bool enoughSpace() const;
    QVariantMap job() const;

    // Scans `volume` (a Devices1 volume id): a new scan replaces the one held.
    Q_INVOKABLE void start(const QString &volume);
    // Drops the held scan (CancelScan) and goes idle. An Import already sent still answers:
    // finished() repeats it, the state is left alone (start() too).
    Q_INVOKABLE void cancel();
    // Chooses or leaves out a group of `systems` (state ready only).
    Q_INVOKABLE void toggle(const QString &system);
    // Imports the chosen groups for `owner`, the active profile (state ready, a group chosen, no
    // Import on its way). Returns false and sends nothing otherwise, and for an empty owner, one that
    // is not the active profile, or a guest (A12.3: the shell gates guests). Answered by finished().
    Q_INVOKABLE bool importNow(const QString &owner);

signals:
    void changed();
    void jobChanged();
    // Import's answer: its status and the job id ("" unless "ok"). The state follows it: "ok" idle
    // (the job runs on its own: `job`), "not-found" gone when the drive left, anything else failed.
    void finished(const QString &status, const QString &job);

private:
    void onScanReply(quint64 call, const QString &status, const QString &scan);
    void onResult(quint64 call, const QString &status, const QVariantMap &result, const QVariantList &systems,
                  const QVariantList &incomplete, const QVariantList &problems);
    void onScanFinished(const QString &scan);
    void onLocations(quint64 call, const QString &status, const QVariantList &locations);
    void onImported(quint64 call, const QString &status, const QString &job);
    void onVolumes();
    void onServiceLost();
    // An Import still on its way belongs to the scan before: its answer only emits finished().
    void detachImport();
    bool volumePresent() const;
    // The sum of `key` over the chosen groups' records.
    qint64 sumOfChosen(const QString &key) const;
    // Leaves the scan behind: `state` with `reason`; the service holds no scan of ours any more.
    void end(const QString &state, const QString &reason = QString());
    // The same for an answer that says the service holds no such drive or scan: "gone" when the
    // drive left, `listedState` with `reason` while Storage still lists it.
    void endNotHeld(const QString &listedState, const QString &reason);
    void askResult();

    QPointer<GameData> m_gameData;
    QPointer<Storage> m_storage;
    QPointer<Profiles> m_profiles;

    QString m_state = QStringLiteral("idle");
    QString m_volume;
    QString m_scanId;
    QString m_reason;
    QVariantMap m_result;
    QVariantList m_systems;
    QVariantList m_incomplete;
    QVariantList m_problems;
    qint64 m_free = -1;
    QStringList m_selected;
    QString m_jobId;
    bool m_volumeSeen = false; // Storage listed the volume since start(): its leaving is an unplug

    quint64 m_scanCall = 0;
    quint64 m_resultCall = 0;
    quint64 m_locationsCall = 0;
    quint64 m_importCall = 0;
    QList<quint64> m_detachedImports; // Imports of a scan the session has left (start, cancel)
};
