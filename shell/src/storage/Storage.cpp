#include "Storage.h"
#include "Format.h"
#include "ServicesChoice.h"

#include "DBusStorageBackend.h"
#include "MockStorageBackend.h"

#include <algorithm>
#include <utility>

namespace {
// The same drive at the same place; what one of the two does not say does not tell them apart.
bool sameVolume(const StorageVolume &a, const StorageVolume &b)
{
    const auto differ = [](const QString &x, const QString &y) { return !x.isEmpty() && !y.isEmpty() && x != y; };
    return a.id == b.id && !differ(a.drive, b.drive) && !differ(a.fsUuid, b.fsUuid);
}
} // namespace

Storage::Storage(std::unique_ptr<StorageBackend> backend, QObject *parent)
    : QObject(parent)
    , m_backend(std::move(backend))
{
    m_groupTimer.setSingleShot(true);
    m_groupTimer.setInterval(GroupWindowMs);
    connect(&m_groupTimer, &QTimer::timeout, this, &Storage::flushArrivals);
    connect(m_backend.get(), &StorageBackend::filesListed, this, &Storage::filesListed);
    connect(m_backend.get(), &StorageBackend::fileRead, this, &Storage::fileRead);
    connect(m_backend.get(), &StorageBackend::formatAnswered, this, &Storage::formatAnswered);
    connect(m_backend.get(), &StorageBackend::formatDrivesListed, this, [this](const QList<FormatDrive> &drives) {
        m_formatDrives.clear();
        for (const FormatDrive &d : drives) {
            m_formatDrives.append(QVariantMap{
                {QStringLiteral("drive"), d.drive},
                {QStringLiteral("token"), d.token},
                {QStringLiteral("name"), d.name},
                {QStringLiteral("sizeBytes"), d.sizeBytes},
                {QStringLiteral("volumes"), d.volumes},
                {QStringLiteral("otherPartitions"), d.otherPartitions},
                {QStringLiteral("filesystems"), d.filesystems},
                {QStringLiteral("recommended"), d.recommended},
                {QStringLiteral("maxLabel"), d.maxLabel},
                {QStringLiteral("refused"), d.refused},
            });
        }
        emit formatDrivesChanged();
    });
    m_formatState = formatMap(FormatState());
    connect(m_backend.get(), &StorageBackend::formatListed, this, [this](const FormatState &state) {
        const QVariantMap now = formatMap(state);
        if (now == m_formatState)
            return;
        m_formatState = now;
        emit formatStateChanged();
    });
    connect(m_backend.get(), &StorageBackend::volumeAdded, this, [this](const QString &id) { m_pendingAdded.insert(id); });
    connect(m_backend.get(), &StorageBackend::volumesListed, this, [this](const QList<StorageVolume> &list) {
        // An id is a place (udisks' path of the partition): the next drive can get it, also within one list.
        QList<StorageVolume> gone;
        for (const StorageVolume &before : std::as_const(m_listed)) {
            const bool stays = std::any_of(list.cbegin(), list.cend(), [&](const StorageVolume &v) { return sameVolume(before, v); });
            if (!stays)
                gone.append(before);
        }
        m_listed = list;
        QVariantList out;
        for (const StorageVolume &v : list) {
            out.append(QVariantMap{
                {QStringLiteral("id"), v.id},
                {QStringLiteral("drive"), v.drive},
                {QStringLiteral("label"), v.label},
                {QStringLiteral("filesystem"), v.filesystem},
                {QStringLiteral("sizeBytes"), v.sizeBytes},
                {QStringLiteral("freeBytes"), v.freeBytes},
                {QStringLiteral("removable"), v.removable},
                {QStringLiteral("mounted"), v.mounted},
                {QStringLiteral("mountPoint"), v.mountPoint},
                {QStringLiteral("readOnly"), v.readOnly},
            });
        }
        const auto left = [&](const QString &id) {
            return std::any_of(gone.cbegin(), gone.cend(), [&](const StorageVolume &v) { return v.id == id; });
        };
        // A scan is of the volume as it was: gone with the volume, and with anything that changes it
        // (free space, mount point), as the service drops it too.
        bool scansDropped = false;
        for (auto it = m_scans.begin(); it != m_scans.end();) {
            const auto now = std::find_if(list.cbegin(), list.cend(), [&](const StorageVolume &v) { return v.id == it.key(); });
            const bool same = now != list.cend() && !left(it.key())
                && m_scanned.value(it.key()) == QVariantList{now->mountPoint, now->sizeBytes, now->freeBytes, now->readOnly};
            if (same) {
                ++it;
            } else {
                m_scanned.remove(it.key());
                it = m_scans.erase(it);
                scansDropped = true;
            }
        }
        m_volumes = out;
        // Before the list's own signal: nobody takes the next drive for this one. The mark alone does not tell an eject: Eject
        // can fail after the unmount (no power-off) or outlast its answer's deadline, and a restarted shell has no marks.
        for (const StorageVolume &v : std::as_const(gone)) {
            const bool marked = m_ejected.remove(v.id);
            emit volumeGone(v.id, marked || !v.mounted);
        }
        emit volumesChanged();
        if (scansDropped)
            emit scansChanged(); // after the list: a client has the new rows by then
        for (const StorageVolume &v : list) {
            if (!m_pendingAdded.remove(v.id))
                continue;
            m_ejected.remove(v.id); // plugged in again: that eject is over
            // A drive without an id (an old service) is its own group.
            const QString drive = v.drive.isEmpty() ? v.id : v.drive;
            auto it = std::find_if(m_arrivals.begin(), m_arrivals.end(), [&](const Arrival &a) { return a.drive == drive; });
            if (it == m_arrivals.end()) {
                m_arrivals.append({drive, {}});
                it = m_arrivals.end() - 1;
            }
            it->volumes.append(v);
            if (!m_groupTimer.isActive())
                m_groupTimer.start();
        }
    });
    connect(m_backend.get(), &StorageBackend::usageListed, this, [this](const SystemUsage &u) {
        m_internal = QVariantMap{
            {QStringLiteral("valid"), true},
            {QStringLiteral("totalBytes"), u.totalBytes},
            {QStringLiteral("freeBytes"), u.freeBytes},
            {QStringLiteral("appsBytes"), u.appsBytes},
            {QStringLiteral("dataBytes"), u.dataBytes},
            {QStringLiteral("systemBytes"), u.systemBytes},
        };
        emit internalChanged();
    });
    connect(m_backend.get(), &StorageBackend::scanListed, this, [this](const QString &id, const VolumeScan &scan) {
        // The volume as it is now, to tell later whether the scan still describes it.
        const QVariantList fingerprint = fingerprintOf(id);
        if (fingerprint.isEmpty())
            return; // the volume left before the reply came
        m_scanned.insert(id, fingerprint);
        QVariantList categories;
        for (const DriveCategory &c : scan.categories) {
            categories.append(QVariantMap{
                {QStringLiteral("key"), c.key},
                {QStringLiteral("bytes"), c.bytes},
                {QStringLiteral("files"), c.files},
            });
        }
        m_scans.insert(id, QVariantMap{
            {QStringLiteral("valid"), true},
            {QStringLiteral("state"), scan.state},
            {QStringLiteral("partial"), scan.partial},
            {QStringLiteral("usedBytes"), scan.usedBytes},
            {QStringLiteral("otherBytes"), scan.otherBytes},
            {QStringLiteral("categories"), categories},
            {QStringLiteral("status"), QString()},
        });
        emit scansChanged();
    });
    connect(m_backend.get(), &StorageBackend::scanStatus, this, [this](const QString &id, const QString &status) {
        const QVariantList fingerprint = fingerprintOf(id);
        if (fingerprint.isEmpty())
            return;
        m_scanned.insert(id, fingerprint);
        m_scans.insert(id, QVariantMap{
            {QStringLiteral("valid"), true},
            {QStringLiteral("state"), QStringLiteral("idle")},
            {QStringLiteral("partial"), false},
            {QStringLiteral("usedBytes"), qint64(0)},
            {QStringLiteral("otherBytes"), qint64(0)},
            {QStringLiteral("categories"), QVariantList()},
            {QStringLiteral("status"), status},
        });
        emit scansChanged();
    });
    connect(m_backend.get(), &StorageBackend::finished, this, [this](const QString &op, const QString &id, const QString &status) {
        if (op == QLatin1String("eject") && status != QLatin1String("ok")) {
            const QStringList stayed = volumesOfDrive(id);
            for (const QString &volume : stayed)
                m_ejected.remove(volume);
        }
        emit finished(op, id, status);
    });
    m_internal = unknownInternal();
    m_backend->refresh();
    m_backend->refreshUsage();
}

Storage::~Storage() = default;

QVariantMap Storage::unknownInternal()
{
    return QVariantMap{
        {QStringLiteral("valid"), false},
        {QStringLiteral("totalBytes"), qint64(-1)},
        {QStringLiteral("freeBytes"), qint64(-1)},
        {QStringLiteral("appsBytes"), qint64(-1)},
        {QStringLiteral("dataBytes"), qint64(-1)},
        {QStringLiteral("systemBytes"), qint64(-1)},
    };
}

void Storage::refreshInternal()
{
    m_backend->refreshUsage();
}

QVariantList Storage::fingerprintOf(const QString &id) const
{
    for (const QVariant &v : m_volumes) {
        const QVariantMap m = v.toMap();
        if (m.value(QStringLiteral("id")).toString() == id) {
            return {m.value(QStringLiteral("mountPoint")), m.value(QStringLiteral("sizeBytes")),
                    m.value(QStringLiteral("freeBytes")), m.value(QStringLiteral("readOnly"))};
        }
    }
    return {};
}

void Storage::scan(const QString &id)
{
    m_backend->scanVolume(id, false);
}

void Storage::rescan(const QString &id)
{
    m_backend->scanVolume(id, true);
}

void Storage::cancelScan(const QString &id)
{
    m_backend->cancelScan(id);
}

void Storage::flushArrivals()
{
    const QList<Arrival> arrivals = std::exchange(m_arrivals, {});
    QSet<QString> listed; // what is in the list now: a stick pulled within the window is not announced
    for (const QVariant &v : std::as_const(m_volumes))
        listed.insert(v.toMap().value(QStringLiteral("id")).toString());
    for (const Arrival &a : arrivals) {
        // Partitions we do not mount (filesystem "unknown") stay in the list but do not announce
        // the drive.
        QList<StorageVolume> usable;
        QSet<QString> counted; // a volume plugged in twice within the window counts once
        for (const StorageVolume &v : a.volumes) {
            if (v.filesystem != QLatin1String("unknown") && listed.contains(v.id) && !counted.contains(v.id)) {
                counted.insert(v.id);
                usable.append(v);
            }
        }
        if (!usable.isEmpty())
            emit driveAdded(a.drive, usable.constFirst().label, int(usable.size()));
    }
}

Storage *Storage::create(QQmlEngine *, QJSEngine *)
{
    std::unique_ptr<StorageBackend> backend;
    const bool mock = ruya::useMockServices();
    if (mock)
        backend = std::make_unique<MockStorageBackend>();
    else
        backend = std::make_unique<DBusStorageBackend>();
    return new Storage(std::move(backend));
}

QString Storage::formatBytes(qint64 bytes)
{
    return Format::bytes(bytes);   // RuyaKit's one size formatter (RUY-1568)
}

QString Storage::filesystemName(const QString &filesystem)
{
    if (filesystem == QLatin1String("exfat"))
        return QStringLiteral("exFAT");
    if (filesystem == QLatin1String("vfat"))
        return QStringLiteral("FAT32");
    if (filesystem == QLatin1String("ntfs"))
        return QStringLiteral("NTFS");
    if (filesystem == QLatin1String("btrfs"))
        return QStringLiteral("Btrfs");
    return filesystem;
}

QStringList Storage::volumesOfDrive(const QString &id) const
{
    const auto it = std::find_if(m_listed.cbegin(), m_listed.cend(), [&](const StorageVolume &v) { return v.id == id; });
    QStringList out;
    if (it == m_listed.cend())
        return out;
    for (const StorageVolume &v : m_listed) {
        if (v.id == id || (!it->drive.isEmpty() && v.drive == it->drive))
            out.append(v.id);
    }
    return out;
}

void Storage::eject(const QString &id)
{
    const QStringList leaving = volumesOfDrive(id);
    for (const QString &volume : leaving)
        m_ejected.insert(volume);
    m_backend->eject(id);
}

void Storage::saveReport(const QString &id, const QVariantMap &files)
{
    QMap<QString, QString> texts;
    for (auto it = files.cbegin(); it != files.cend(); ++it)
        texts.insert(it.key(), it.value().toString());
    m_backend->saveReport(id, texts);
}

void Storage::listFiles(const QString &id, const QString &suffix)
{
    m_backend->listFiles(id, suffix);
}

void Storage::readFile(const QString &id, const QString &name, int maxBytes)
{
    m_backend->readFile(id, name, maxBytes < 0 ? 0u : quint32(maxBytes));
}

QVariantMap Storage::formatMap(const FormatState &state)
{
    return {
        {QStringLiteral("state"), state.state},
        {QStringLiteral("drive"), state.drive},
        {QStringLiteral("reason"), state.reason},
        {QStringLiteral("erased"), state.erased},
        {QStringLiteral("volume"), state.volume},
    };
}

void Storage::refreshFormatDrives()
{
    m_backend->refreshFormatDrives();
}

void Storage::format(const QString &token, const QString &filesystem, const QString &label, const QString &adminId,
                     const QString &adminPin)
{
    m_backend->format(token, filesystem, label, adminId, adminPin);
}

void Storage::mockPlugBlank(bool present)
{
    if (auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get()))
        mock->plugBlank(present);
}

void Storage::mockHoldFormat(bool hold)
{
    if (auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get()))
        mock->holdFormat(hold);
}

void Storage::mockFailFormat(const QString &reason, bool erased)
{
    if (auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get()))
        mock->failFormat(reason, erased);
}

void Storage::mockRefreshFormatDrivesDelayed(int ms)
{
    if (auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get()))
        mock->refreshFormatDrivesDelayed(ms);
}

void Storage::mockSetFile(const QString &id, const QString &name, const QString &text, double modified)
{
    if (auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get()))
        mock->setFile(id, name, text, qint64(modified));
}

void Storage::mockSetReadStatus(const QString &status)
{
    if (auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get()))
        mock->setReadStatus(status);
}

QStringList Storage::mockReadCalls() const
{
    auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get());
    return mock ? mock->readCalls() : QStringList();
}

QVariantMap Storage::mockSavedFiles() const
{
    QVariantMap out;
    if (auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get())) {
        const auto saved = mock->savedFiles();
        for (auto it = saved.cbegin(); it != saved.cend(); ++it)
            out.insert(it.key(), it.value());
    }
    return out;
}

int Storage::mockSaveCalls() const
{
    auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get());
    return mock ? mock->saveCalls() : 0;
}

void Storage::mockSetSaveStatus(const QString &status)
{
    if (auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get()))
        mock->setSaveStatus(status);
}

void Storage::mockPlug(const QStringList &ids)
{
    if (auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get()))
        mock->plug(ids);
}

void Storage::mockUnplug(const QString &id)
{
    if (auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get()))
        mock->unplug(id);
}

void Storage::mockReset(bool plugStick)
{
    m_arrivals.clear();
    m_groupTimer.stop();
    m_pendingAdded.clear();
    m_ejected.clear();
    if (!m_scans.isEmpty()) {
        m_scans.clear();
        m_scanned.clear();
        emit scansChanged();
    }
    if (auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get()))
        mock->reset(plugStick);
}

void Storage::mockPlugStick()
{
    if (auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get()))
        mock->plugStick();
}

void Storage::mockHoldEject(bool hold)
{
    if (auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get()))
        mock->holdEject(hold);
}

void Storage::mockHoldPowerOff(bool hold)
{
    if (auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get()))
        mock->holdPowerOff(hold);
}

void Storage::mockExpireEjects()
{
    if (auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get()))
        mock->expireEjects();
}

int Storage::mockEjectCalls() const
{
    if (auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get()))
        return mock->ejectCalls();
    return 0;
}

void Storage::mockRepublish()
{
    if (auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get()))
        mock->republish();
}

void Storage::mockRefreshDelayed(int ms)
{
    if (auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get())) {
        mock->setReplyDelay(ms);
        mock->refresh();
        mock->setReplyDelay(0);
    }
}

void Storage::mockSetReplyDelay(int ms)
{
    if (auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get()))
        mock->setReplyDelay(ms);
}

void Storage::mockFailListReads(bool fail)
{
    if (auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get()))
        mock->failListReads(fail);
}

int Storage::mockPendingReplies() const
{
    auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get());
    return mock ? mock->pendingReplies() : 0;
}

void Storage::mockSetInternal(double total, double free, double apps, double data)
{
    if (auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get()))
        mock->setUsage(qint64(total), qint64(free), qint64(apps), qint64(data));
}

int Storage::mockUsageCalls() const
{
    auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get());
    return mock ? mock->usageCalls() : 0;
}

void Storage::mockLowSpace(bool low)
{
    if (auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get()))
        mock->lowSpace(low);
}

void Storage::mockRefreshInternalDelayed(int ms)
{
    if (auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get())) {
        mock->setReplyDelay(ms);
        mock->refreshUsage();
        mock->setReplyDelay(0);
    }
}

void Storage::mockHoldScan(bool hold)
{
    if (auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get()))
        mock->holdScan(hold);
}

QStringList Storage::mockScanCalls() const
{
    auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get());
    return mock ? mock->scanCalls() : QStringList();
}

QStringList Storage::mockRescanCalls() const
{
    auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get());
    return mock ? mock->rescanCalls() : QStringList();
}

QStringList Storage::mockCancelCalls() const
{
    auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get());
    return mock ? mock->cancelCalls() : QStringList();
}

void Storage::mockSetScanPartial(bool partial)
{
    if (auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get()))
        mock->setScanPartial(partial);
}

void Storage::mockSetScanFailed(bool failed)
{
    if (auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get()))
        mock->setScanFailed(failed);
}

void Storage::mockRefreshScanDelayed(const QString &id, int ms)
{
    if (auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get()))
        mock->refreshScanDelayed(id, ms);
}

void Storage::mockScanElsewhere(const QString &id)
{
    if (auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get()))
        mock->scanElsewhere(id);
}

void Storage::mockSetLabel(const QString &id, const QString &label)
{
    if (auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get()))
        mock->setLabel(id, label);
}

void Storage::mockSwapVolume(const QString &id, const QString &label)
{
    if (auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get()))
        mock->swapVolume(id, label);
}

void Storage::mockFailPowerOff(bool fail)
{
    if (auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get()))
        mock->failPowerOff(fail);
}

void Storage::mockSetFree(const QString &id, double freeBytes)
{
    if (auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get()))
        mock->setFree(id, qint64(freeBytes));
}

void Storage::mockSetBusy(const QString &id, bool busy)
{
    if (auto *mock = qobject_cast<MockStorageBackend *>(m_backend.get()))
        mock->setBusy(id, busy);
}
