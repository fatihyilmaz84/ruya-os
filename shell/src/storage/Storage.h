#pragma once

#include "StorageBackend.h"

#include <QObject>
#include <QQmlEngine>
#include <QSet>
#include <QTimer>
#include <QVariantList>
#include <QVariantMap>

#include <memory>

// QML face of org.ruyaos.Devices1.Storage: the volume list, eject, and the "drive inserted"
// signal (one per drive, however many partitions it has). Backend: RUYA_SERVICES picks it (ServicesChoice.h).
class Storage : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON

    // An `id` is a place, see volumeGone. [{ id, drive, label, filesystem, sizeBytes, freeBytes, removable, mounted, mountPoint, readOnly }]
    Q_PROPERTY(QVariantList volumes READ volumes NOTIFY volumesChanged)
    // The console's own storage (the filesystem that holds /var): { valid, totalBytes, freeBytes,
    // appsBytes, dataBytes, systemBytes }. `valid` is false until the first reply; a part that is
    // not known is -1 (the apps size is measured in the background and is -1 for a moment after
    // the service starts). dataBytes is -1 today (the profile homes are 0700 and owned by the
    // profile users); systemBytes is then everything used that is not apps.
    Q_PROPERTY(QVariantMap internal READ internal NOTIFY internalChanged)
    // What RuyaOS found on each mounted removable volume (T-331), by volume id:
    // { valid, state, partial, usedBytes, otherBytes, categories: [{ key, bytes, files }], status }.
    // A volume has an entry once its first reply arrived (`valid` is then true; `state` "running"
    // until the scan ended, then "done", "cancelled" or "failed"); `status` is "" or the refusal of
    // the last scan() ("busy", "unsupported", ...), in which case the entry is otherwise empty. The
    // entry of a volume that left or changed (free space, mount) is removed: ask again. `partial`
    // means the numbers are "at least". Names and sizes only; nothing on the drive is opened.
    Q_PROPERTY(QVariantMap scans READ scans NOTIFY scansChanged)
    // The removable drives a format can take (RUY-56), whole drives, also a blank one: the answer to the last
    // refreshFormatDrives(), [{ drive, token, name, sizeBytes, volumes, otherPartitions, filesystems, recommended, maxLabel,
    // refused }]. Ask again when it is shown and after volumesChanged: a token is of the drive as it was.
    Q_PROPERTY(QVariantList formatDrives READ formatDrives NOTIFY formatDrivesChanged)
    // The format that runs, or how the last one ended: { state, drive, reason, erased, volume } (GetFormat in the XML).
    Q_PROPERTY(QVariantMap formatState READ formatState NOTIFY formatStateChanged)
    Q_PROPERTY(bool mock READ isMock CONSTANT)
    // How long the volumes of one drive are waited for (tests wait this long to see "no second toast").
    Q_PROPERTY(int groupWindowMs READ groupWindowMs CONSTANT)

public:
    // How long after the first announced volume the others of the same drive are waited for.
    static constexpr int GroupWindowMs = 400;

    explicit Storage(std::unique_ptr<StorageBackend> backend, QObject *parent = nullptr);
    ~Storage() override;

    static Storage *create(QQmlEngine *qmlEngine, QJSEngine *jsEngine);

    QVariantList volumes() const { return m_volumes; }
    QVariantMap internal() const { return m_internal; }
    QVariantMap scans() const { return m_scans; }
    QVariantList formatDrives() const { return m_formatDrives; }
    QVariantMap formatState() const { return m_formatState; }
    bool isMock() const { return m_backend->isMock(); }
    int groupWindowMs() const { return GroupWindowMs; }

    // Sizes as the player reads them: "1.5 GB" in the UI language (decimal sign, unit names), SI
    // units (1 GB = 10^9 bytes) like disk makers and TVs. RuyaKit's Format::bytes (RUY-1568), the
    // one formatter, under the name shell QML has always called.
    Q_INVOKABLE static QString formatBytes(qint64 bytes);
    // A volume's `filesystem` as the player reads it ("exfat" is "exFAT", "vfat" "FAT32"); an id
    // without a name of its own is shown as it is. The Storage pane and the import sheet use it.
    Q_INVOKABLE static QString filesystemName(const QString &filesystem);

    // The volumes that go with `id`'s when it is ejected: every one of its drive, itself too; none for an unknown id.
    Q_INVOKABLE QStringList volumesOfDrive(const QString &id) const;
    Q_INVOKABLE void eject(const QString &id);
    // Saves plain report files (a map of file name -> text; names `RuyaOS-...txt|json`, see the
    // XML) onto a mounted, writable, removable volume. The answer is `finished("saveReport", id,
    // status)`. The shell composes the text, so what it left out (addresses) never leaves the shell.
    Q_INVOKABLE void saveReport(const QString &id, const QVariantMap &files);
    // Reads the internal storage numbers again (free space changes without a signal: ask when
    // showing it).
    Q_INVOKABLE void refreshInternal();
    // Starts (or joins, or reads from the cache) the scan of a mounted removable volume; the
    // answer is the volume's entry in `scans`. One scan runs at a time ("busy" status otherwise).
    Q_INVOKABLE void scan(const QString &id);
    // The Rescan row: ScanVolume with force, one call (a finished result is dropped and walked again).
    Q_INVOKABLE void rescan(const QString &id);
    // Stops the scan of a volume; its entry then says "cancelled".
    Q_INVOKABLE void cancelScan(const QString &id);
    // The regular files at the top of a mounted removable volume whose name ends in `suffix`
    // (".json"; case does not matter), newest first (RUY-42). The answer is filesListed.
    Q_INVOKABLE void listFiles(const QString &id, const QString &suffix);
    // One plain text file there, refused unread ("too-large") when it is larger than maxBytes
    // (at most 1 MiB). The answer is fileRead. The caller checks the content; nothing is run.
    Q_INVOKABLE void readFile(const QString &id, const QString &name, int maxBytes);
    Q_INVOKABLE void refreshFormatDrives();
    // Erases the WHOLE drive `token` names and makes one empty filesystem on it. The answer is formatAnswered; "ok" says it
    // has started, and `formatState` how it ends. The caller refuses while a job or a game uses the drive: the service
    // does not know about them.
    Q_INVOKABLE void format(const QString &token, const QString &filesystem, const QString &label, const QString &adminId,
                            const QString &adminPin);

    // Tests only, and only with the mock backend (otherwise no-ops). mockReset puts the volumes
    // back with the USB stick not plugged in (plugStick starts the delayed insert, as a fresh
    // start does); mockPlugStick inserts it now; mockSetBusy makes ejecting a volume answer "busy".
    Q_INVOKABLE void mockReset(bool plugStick = false);
    Q_INVOKABLE void mockPlugStick();
    // Plugs in these mock volumes together (ids: vol-stick, vol-stick-2, vol-stick-raw, vol-card,
    // vol-odd), announced in the order given, one list for all.
    Q_INVOKABLE void mockPlug(const QStringList &ids);
    Q_INVOKABLE void mockUnplug(const QString &id);                           // pulled out, without an eject
    Q_INVOKABLE void mockSetBusy(const QString &id, bool busy);
    // While true, eject() unmounts the drive and answers "failed", as the service does when the power-off fails.
    Q_INVOKABLE void mockFailPowerOff(bool fail);
    Q_INVOKABLE void mockSetLabel(const QString &id, const QString &label);   // any text, as a drive could carry it
    // Another drive, `label`, has the id `id` from now on: in place of the one that is plugged in, within one list.
    Q_INVOKABLE void mockSwapVolume(const QString &id, const QString &label);
    Q_INVOKABLE void mockSetFree(const QString &id, double freeBytes);        // the free space of a volume, in bytes
    // mockHoldEject: eject() stays unanswered until released (false); mockEjectCalls counts the
    // eject() calls since the last reset; mockRepublish publishes the unchanged list again.
    Q_INVOKABLE void mockHoldEject(bool hold);
    Q_INVOKABLE int mockEjectCalls() const;
    // While held, eject() stops between the unmount and the power-off; mockExpireEjects answers it "failed" meanwhile, as the
    // shell's deadline does.
    Q_INVOKABLE void mockHoldPowerOff(bool hold);
    Q_INVOKABLE void mockExpireEjects();
    // saveReport() with the mock: the files of the last accepted call (name -> text), the number of
    // calls, and a status that later calls answer instead of "ok" ("" = "ok"). Reset by mockReset.
    Q_INVOKABLE QVariantMap mockSavedFiles() const;
    Q_INVOKABLE int mockSaveCalls() const;
    Q_INVOKABLE void mockSetSaveStatus(const QString &status);
    Q_INVOKABLE void mockRepublish();
    // Asks the backend for the list; its reply arrives after `ms` and shows the list as it is now.
    // mockPendingReplies: how many replies are still on their way.
    Q_INVOKABLE void mockRefreshDelayed(int ms);
    Q_INVOKABLE int mockPendingReplies() const;
    // Until reset: the list's replies take `ms`, or (mockFailListReads) report nothing.
    Q_INVOKABLE void mockSetReplyDelay(int ms);
    Q_INVOKABLE void mockFailListReads(bool fail);
    // Replaces the internal storage numbers (bytes; system is worked out as the service does) and
    // publishes them. mockLowSpace(true): a 464 GB disk with 6 % free; false: 450 GB free.
    Q_INVOKABLE void mockSetInternal(double total, double free, double apps, double data);
    Q_INVOKABLE void mockLowSpace(bool low);
    // How many times the internal storage numbers were asked for since the start.
    Q_INVOKABLE int mockUsageCalls() const;
    // Asks for the internal storage numbers; the reply arrives after `ms` showing them as they are
    // now (counted in mockPendingReplies).
    Q_INVOKABLE void mockRefreshInternalDelayed(int ms);
    // scan() with the mock: mockHoldScan keeps the scan running until released (false);
    // mockScanCalls / mockCancelCalls: the volume ids of the scan() and cancelScan() calls since the
    // last reset; mockSetScanPartial makes later results "at least" numbers; mockRefreshScanDelayed
    // asks for a volume's scan state and the snapshot arrives after `ms` (counted in mockPendingReplies).
    Q_INVOKABLE void mockHoldScan(bool hold);
    Q_INVOKABLE QStringList mockScanCalls() const;
    Q_INVOKABLE QStringList mockRescanCalls() const;   // the ids of the forced scan calls (rescan()), also in mockScanCalls
    Q_INVOKABLE QStringList mockCancelCalls() const;
    Q_INVOKABLE void mockSetScanPartial(bool partial);
    Q_INVOKABLE void mockSetScanFailed(bool failed);   // later scans end "failed" (the drive cannot be read)
    Q_INVOKABLE void mockRefreshScanDelayed(const QString &id, int ms);
    // Another client scans volume `id` ("" ends it): scan() of any other volume answers "busy".
    Q_INVOKABLE void mockScanElsewhere(const QString &id);
    // Files on a mock volume (RUY-42; reset by mockReset): put one at the top of it (`modified` in
    // seconds since 1970; what saveReport() wrote is there too), make later readFile() calls answer
    // `status` ("" = as the service would), and the "<id>/<name>" of every readFile() call.
    Q_INVOKABLE void mockSetFile(const QString &id, const QString &name, const QString &text, double modified);
    Q_INVOKABLE void mockSetReadStatus(const QString &status);
    Q_INVOKABLE QStringList mockReadCalls() const;
    // Formatting with the mock (reset by mockReset). A blank drive ("drive-blank") is there or not; while held a format stays
    // "working"; the next one ends "failed" with `reason` and `erased`. mockRefreshFormatDrivesDelayed: as mockRefreshDelayed.
    Q_INVOKABLE void mockPlugBlank(bool present);
    Q_INVOKABLE void mockHoldFormat(bool hold);
    Q_INVOKABLE void mockFailFormat(const QString &reason, bool erased);
    Q_INVOKABLE void mockRefreshFormatDrivesDelayed(int ms);

signals:
    // The drive that had the id `id` in `volumes` is not there any more, also when another one has that id by now (an id is
    // a place, not a drive): who kept the id forgets it here. Sent when `volumes` is the new list, before volumesChanged.
    // `ejected`: it went by an eject() of its drive, before or after the answer to that, or it was not mounted when it went;
    // false for a drive that was pulled.
    void volumeGone(const QString &id, bool ejected);
    void volumesChanged();
    void internalChanged();
    void scansChanged();
    // A drive was plugged in and its volumes are in the list; once per drive and insert. `label`
    // names the first volume with a supported filesystem, `volumeCount` counts those volumes
    // (partitions with a filesystem we do not mount stay listed but are not counted; a drive that
    // has none of the supported kind gives no signal). Volumes announced within
    // `groupWindowMs` of the first one are grouped by their drive; a volume that left the list
    // again before the window ended is not counted.
    void driveAdded(const QString &drive, const QString &label, int volumeCount);
    // op: "eject" | "saveReport"; status: see api/dbus/org.ruyaos.Devices1.xml
    void finished(const QString &op, const QString &id, const QString &status);
    // listFiles answered: files are [{ name, sizeBytes, modified }]; status a string of the XML, or
    // "failed" when the call failed.
    void filesListed(const QString &id, const QString &suffix, const QString &status, const QVariantList &files);
    // readFile answered: text is "" unless status is "ok".
    void fileRead(const QString &id, const QString &name, const QString &status, const QString &text);
    void formatDrivesChanged();
    void formatStateChanged();
    // format() answered: "ok" (it has started) or why not (Format in the XML); for "wrong-pin" the tries left, for "locked-out"
    // the seconds to wait.
    void formatAnswered(const QString &token, const QString &status, int attemptsLeft, int retryAfterSecs);

private:
    // A volume that is in the list and was announced: held back for the group window so that
    // the other partitions of its drive can join it.
    struct Arrival
    {
        QString drive;
        QList<StorageVolume> volumes;
    };
    void flushArrivals();
    static QVariantMap unknownInternal();
    static QVariantMap formatMap(const FormatState &state);
    QVariantList fingerprintOf(const QString &id) const; // see m_scanned; empty for an unknown volume

    std::unique_ptr<StorageBackend> m_backend;
    QVariantList m_volumes;
    QList<StorageVolume> m_listed; // the list `m_volumes` is made of
    QVariantMap m_internal;
    QVariantList m_formatDrives;
    QVariantMap m_formatState;
    QVariantMap m_scans;
    QHash<QString, QVariantList> m_scanned; // per volume: [mountPoint, sizeBytes, freeBytes, readOnly] when scanned
    QSet<QString> m_pendingAdded; // announced, waiting for the list that holds them
    QSet<QString> m_ejected;      // from the send of their drive's eject until they go, it fails or they are plugged in again
    QList<Arrival> m_arrivals;    // by drive, in the order they came
    QTimer m_groupTimer;
};
