#pragma once

#include "RequestSequence.h"

#include <QHash>
#include <QList>
#include <QMap>
#include <QObject>
#include <QString>
#include <QStringList>
#include <QVariantList>

#include <functional>

struct StorageVolume
{
    QString id;
    QString drive; // the drive it lives on; partitions of one stick share it (may be empty)
    QString fsUuid; // the filesystem's own id, "" when unknown; anyone can set it: it tells drives apart, never who one is
    QString label;
    QString filesystem = QStringLiteral("unknown"); // "ext4" | "btrfs" | "exfat" | "vfat" | "ntfs" | "unknown"
    qint64 sizeBytes = 0;
    qint64 freeBytes = 0;
    bool removable = false;
    bool mounted = false;
    QString mountPoint;
    bool readOnly = false;
};

// How full the console's own storage is (Devices1.Storage.GetSystemUsage): the filesystem that
// holds /var and what the apps, the profile data and the system take of it. -1: not known (yet).
struct SystemUsage
{
    qint64 totalBytes = -1;
    qint64 freeBytes = -1;
    qint64 appsBytes = -1;
    qint64 dataBytes = -1;
    qint64 systemBytes = -1;
};

// What RuyaOS recognises on one removable volume (Devices1.Storage.GetVolumeScan, T-331): sizes per
// category (key as the service names it: games, backups, ...) and the rest as otherBytes.
struct DriveCategory
{
    QString key;
    qint64 bytes = 0;
    qint64 files = 0;
};

struct VolumeScan
{
    QString state = QStringLiteral("idle"); // "idle" | "running" | "done" | "cancelled" | "failed"
    bool partial = false;                  // the numbers are "at least"
    qint64 usedBytes = 0;
    QList<DriveCategory> categories;       // largest first
    qint64 otherBytes = 0;
};

// A removable drive as Devices1.Storage.Format sees it (ListFormatDrives, RUY-56): the whole drive, also one without
// any volume.
struct FormatDrive
{
    QString drive;
    QString token; // names the drive as it is now, for format(); "" when `refused` is not ""
    QString name;
    qint64 sizeBytes = 0;
    QStringList volumes;       // the ids of its volumes in ListVolumes
    int otherPartitions = 0;   // what else a format erases
    QStringList filesystems;
    QString recommended;
    int maxLabel = 0;          // in UTF-16 units
    QString refused;           // "", or why it cannot be formatted (a status of Format)
};

// The format that runs, or how the last one ended (GetFormat).
struct FormatState
{
    QString state = QStringLiteral("idle"); // "idle" | "working" | "ok" | "failed"
    QString drive;
    QString reason; // for "failed" a status of Format
    bool erased = false;
    QString volume; // for "ok" the new volume's id
};

// Transport behind the Storage QML singleton: org.ruyaos.Devices1.Storage over D-Bus
// (api/dbus/org.ruyaos.Devices1.xml), or an in-memory mock. Results arrive asynchronously
// through signals. Nothing here ever runs content from a volume.
class StorageBackend : public QObject
{
    Q_OBJECT

public:
    using QObject::QObject;

    virtual bool isMock() const = 0;
    void refresh() { readVolumes({}); } // reports the volumes
    // The same; `ended` runs once when this read is over: reported, failed, or overtaken by a newer one.
    virtual void readVolumes(const std::function<void()> &ended) = 0;
    // Reports finished() with op "eject" through answerEject().
    virtual void eject(const QString &id) = 0;
    // Plain report files (name -> text) onto a mounted removable volume; reports finished() with op
    // "saveReport". See Storage.SaveReport in the XML for the names and limits.
    virtual void saveReport(const QString &id, const QMap<QString, QString> &files) = 0;
    virtual void refreshUsage() = 0; // reports the internal storage numbers
    // Starts a scan of a mounted removable volume and reports its state (scanListed) once the service
    // has taken it; a refusal ("unknown-volume", "unsupported", "busy", ...) is scanStatus. The
    // end of the scan is announced by the service and reported with scanListed again.
    virtual void scanVolume(const QString &id, bool force) = 0; // force: drop a finished result, walk again
    virtual void cancelScan(const QString &id) = 0;
    // Storage.ListFiles (RUY-42): the regular files at the top of a mounted removable volume whose
    // name ends in `suffix` (".json"), newest first; reports filesListed.
    virtual void listFiles(const QString &id, const QString &suffix) = 0;
    // Storage.ReadFile (RUY-42): one plain text file there, refused unread when it is larger than
    // maxBytes; reports fileRead. Nothing is ever run.
    virtual void readFile(const QString &id, const QString &name, quint32 maxBytes) = 0;
    virtual void refreshFormatDrives() = 0; // reports formatDrivesListed
    virtual void refreshFormat() = 0;       // reports formatListed; also reported when a format starts or ends
    // Storage.Format: erases the whole drive `token` names. Reports formatAnswered ("ok": it has started); the end
    // is a formatListed. The PIN goes into this one call and is kept nowhere.
    virtual void format(const QString &token, const QString &filesystem, const QString &label, const QString &adminId,
                        const QString &adminPin) = 0;

signals:
    void volumesListed(const QList<StorageVolume> &volumes);
    void usageListed(const SystemUsage &usage);
    // The scan of one volume as it is now (state "running" until it ended).
    void scanListed(const QString &id, const VolumeScan &scan);
    // ScanVolume was refused: the status string of the XML (never "ok").
    void scanStatus(const QString &id, const QString &status);
    // A volume was plugged in; sent before the list that contains it.
    void volumeAdded(const QString &id);
    // op: "eject" | "saveReport"; status: see the XML ("ok", "busy", "read-only", ...).
    void finished(const QString &op, const QString &id, const QString &status);
    // ListFiles answered: files are { name, sizeBytes, modified (seconds since 1970) }; status
    // "failed" when the call itself failed.
    void filesListed(const QString &id, const QString &suffix, const QString &status, const QVariantList &files);
    // ReadFile answered: text is "" unless status is "ok".
    void fileRead(const QString &id, const QString &name, const QString &status, const QString &text);
    void formatDrivesListed(const QList<FormatDrive> &drives);
    void formatListed(const FormatState &state);
    // Format answered (see the XML); "failed" when the call itself failed.
    void formatAnswered(const QString &token, const QString &status, int attemptsLeft, int retryAfterSecs);

protected:
    // The service's answer to an eject. Its signal about the list precedes the answer but the read it starts may not have
    // ended: the list is read first, so it is current when finished() arrives (unless that read failed).
    void answerEject(const QString &id, const QString &status)
    {
        readVolumes([this, id, status] { emit finished(QStringLiteral("eject"), id, status); });
    }

    // Replies can arrive out of order: number each request when it is sent and report a reply only
    // if no newer one has been reported already. RequestSequence.h.
    quint64 beginRequest() { return m_listSeq.begin(); }
    void deliver(quint64 request, const QList<StorageVolume> &volumes)
    {
        if (m_listSeq.accept(request))
            emit volumesListed(volumes);
    }

    // The same for the internal storage numbers. A request that failed is an outcome too: call
    // acceptUsage for it, so an older reply landing after the failure is dropped.
    quint64 beginUsageRequest() { return m_usageSeq.begin(); }
    bool acceptUsage(quint64 request) { return m_usageSeq.accept(request); }
    void deliverUsage(quint64 request, const SystemUsage &usage)
    {
        if (m_usageSeq.accept(request))
            emit usageListed(usage);
    }

    // The same for the scan of one volume (one sequence per volume).
    quint64 beginScanRequest(const QString &id) { return m_scanSeq[id].begin(); }
    void deliverScan(const QString &id, quint64 request, const VolumeScan &scan)
    {
        if (m_scanSeq[id].accept(request))
            emit scanListed(id, scan);
    }
    // The same for the drives a format can take, and for the state of the format.
    quint64 beginFormatDrivesRequest() { return m_formatDrivesSeq.begin(); }
    void deliverFormatDrives(quint64 request, const QList<FormatDrive> &drives)
    {
        if (m_formatDrivesSeq.accept(request))
            emit formatDrivesListed(drives);
    }
    quint64 beginFormatRequest() { return m_formatSeq.begin(); }
    bool acceptFormat(quint64 request) { return m_formatSeq.accept(request); }
    void deliverFormat(quint64 request, const FormatState &state)
    {
        if (m_formatSeq.accept(request))
            emit formatListed(state);
    }
    bool acceptScan(const QString &id, quint64 request) { return m_scanSeq[id].accept(request); }

private:
    QHash<QString, RequestSequence> m_scanSeq;
    RequestSequence m_listSeq;
    RequestSequence m_usageSeq;
    RequestSequence m_formatDrivesSeq;
    RequestSequence m_formatSeq;
};
