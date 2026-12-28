#include "MockStorageBackend.h"

#include <QDateTime>
#include <QRegularExpression>

#include <algorithm>
#include <utility>

namespace {
const QString StickId = QStringLiteral("vol-stick");
constexpr const char *BlankDrive = "drive-blank";
constexpr const char *CardDrive = "drive-card"; // an SD card in the console's own reader
constexpr qint64 GB = 1000LL * 1000 * 1000;

SystemUsage usageOf(qint64 total, qint64 free, qint64 apps, qint64 data)
{
    SystemUsage u;
    u.totalBytes = total;
    u.freeBytes = free;
    u.appsBytes = apps;
    u.dataBytes = data;
    // As the service computes it: without the profile data (unknown today) the rest is everything
    // used that is not apps.
    const bool known = total >= 0 && free >= 0 && apps >= 0;
    u.systemBytes = known ? std::max<qint64>(0, total - free - apps - std::max<qint64>(0, data)) : -1;
    return u;
}
}

MockStorageBackend::MockStorageBackend(QObject *parent)
    : StorageBackend(parent)
{
    m_plugTimer.setSingleShot(true);
    m_plugTimer.setInterval(qEnvironmentVariable("RUYA_MOCK_FAST") == QLatin1String("1") ? 30 : 3000);
    connect(&m_plugTimer, &QTimer::timeout, this, &MockStorageBackend::plugStick);
    initState();
    // The tests set RUYA_MOCK_NO_STICK=1: a stick appearing by itself would toast in every test.
    if (qEnvironmentVariable("RUYA_MOCK_NO_STICK") != QLatin1String("1"))
        m_plugTimer.start();
}

void MockStorageBackend::readVolumes(const std::function<void()> &ended)
{
    if (!m_failListReads)
        publish(m_delay, ended);
    else if (ended)
        QTimer::singleShot(m_delay, this, ended);
}

void MockStorageBackend::refreshUsage()
{
    ++m_usageCalls;
    publishUsage(m_delay);
}

void MockStorageBackend::setUsage(qint64 total, qint64 free, qint64 apps, qint64 data)
{
    m_usage = usageOf(total, free, apps, data);
    publishUsage();
}

void MockStorageBackend::lowSpace(bool low)
{
    if (low)
        setUsage(464 * GB, 28 * GB, 188 * GB, -1);
    else
        setUsage(464 * GB, 450 * GB, 6 * GB + GB / 2, -1);
}

void MockStorageBackend::eject(const QString &id)
{
    ++m_ejectCalls;
    if (m_holdEject) {
        m_heldEjects.append(id);
        return;
    }
    doEject(id);
}

// Why a call for this volume cannot go on, or "".
QString MockStorageBackend::unavailable(const QString &id) const
{
    const int at = indexOf(id);
    if (id.isEmpty())
        return QStringLiteral("invalid");
    if (at < 0 || !m_entries.at(at).present)
        return QStringLiteral("unknown-volume");
    return formatting(id) ? QStringLiteral("busy") : QString();
}

// The same for one that works with its files.
QString MockStorageBackend::unusable(const QString &id) const
{
    const QString no = unavailable(id);
    if (!no.isEmpty())
        return no;
    const StorageVolume &vol = m_entries.at(indexOf(id)).vol;
    return vol.removable && vol.mounted ? QString() : QStringLiteral("unsupported");
}

void MockStorageBackend::saveReport(const QString &id, const QMap<QString, QString> &files)
{
    ++m_saveCalls;
    const int at = indexOf(id);
    QString status = QStringLiteral("ok");
    if (files.isEmpty()) {
        status = QStringLiteral("invalid");
    } else if (const QString no = unusable(id); !no.isEmpty()) {
        status = no;
    } else if (m_entries.at(at).vol.readOnly) {
        status = QStringLiteral("read-only");
    } else if (!m_saveStatus.isEmpty()) {
        status = m_saveStatus;
    }
    if (status == QLatin1String("ok")) {
        m_saved = files;
        const qint64 now = QDateTime::currentSecsSinceEpoch();
        for (auto it = files.cbegin(); it != files.cend(); ++it)
            m_files[id].insert(it.key(), MockFile{it.value(), now});
    }
    answer(QStringLiteral("saveReport"), id, status);
}

namespace {
// The rules of services/ruya-devices/src/volume_files.rs.
bool validSuffix(const QString &suffix)
{
    static const QRegularExpression re(QRegularExpression::anchoredPattern(QStringLiteral("\\.[a-z0-9]{1,8}")));
    return re.match(suffix).hasMatch();
}

bool validFileName(const QString &name)
{
    if (name.isEmpty() || name.toUtf8().size() > 255 || name.startsWith(QLatin1Char('.')))
        return false;
    for (const QChar c : name) {
        if (c == QLatin1Char('/') || c == QLatin1Char('\\') || c.category() == QChar::Other_Control)
            return false;
    }
    return true;
}
} // namespace

void MockStorageBackend::listFiles(const QString &id, const QString &suffix)
{
    QString status = QStringLiteral("ok");
    QVariantList rows;
    if (!validSuffix(suffix)) {
        status = QStringLiteral("invalid");
    } else if (const QString no = unusable(id); !no.isEmpty()) {
        status = no;
    } else {
        struct Row
        {
            QString name;
            MockFile file;
        };
        QList<Row> found;
        const auto files = m_files.value(id);
        for (auto it = files.cbegin(); it != files.cend(); ++it) {
            const QString &name = it.key();
            if (validFileName(name) && name.size() > suffix.size() && name.toLower().endsWith(suffix))
                found.append({name, it.value()});
        }
        std::sort(found.begin(), found.end(), [](const Row &a, const Row &b) {
            return a.file.modified != b.file.modified ? a.file.modified > b.file.modified : a.name < b.name;
        });
        for (const Row &r : found) {
            rows.append(QVariantMap{
                {QStringLiteral("name"), r.name},
                {QStringLiteral("sizeBytes"), qint64(r.file.text.toUtf8().size())},
                {QStringLiteral("modified"), r.file.modified},
            });
        }
    }
    QTimer::singleShot(0, this, [this, id, suffix, status, rows] { emit filesListed(id, suffix, status, rows); });
}

void MockStorageBackend::readFile(const QString &id, const QString &name, quint32 maxBytes)
{
    m_readCalls.append(id + QLatin1Char('/') + name);
    QString status = QStringLiteral("ok");
    QString text;
    if (!validFileName(name) || maxBytes == 0 || maxBytes > (1u << 20)) {
        status = QStringLiteral("invalid");
    } else if (const QString no = unusable(id); !no.isEmpty()) {
        status = no;
    } else if (!m_files.value(id).contains(name)) {
        status = QStringLiteral("not-found");
    } else if (quint32(m_files.value(id).value(name).text.toUtf8().size()) > maxBytes) {
        status = QStringLiteral("too-large");
    } else if (!m_readStatus.isEmpty()) {
        status = m_readStatus;
    } else {
        text = m_files.value(id).value(name).text;
    }
    QTimer::singleShot(0, this, [this, id, name, status, text] { emit fileRead(id, name, status, text); });
}

void MockStorageBackend::setFile(const QString &id, const QString &name, const QString &text, qint64 modified)
{
    m_files[id].insert(name, MockFile{text, modified});
}

void MockStorageBackend::holdEject(bool hold)
{
    m_holdEject = hold;
    if (hold)
        return;
    const QStringList held = std::exchange(m_heldEjects, {});
    for (const QString &id : held)
        doEject(id);
}

bool MockStorageBackend::formatting(const QString &id) const
{
    const int at = indexOf(id);
    return m_format.state == QLatin1String("working") && at >= 0 && m_entries.at(at).vol.drive == m_format.drive;
}

QList<FormatDrive> MockStorageBackend::formatDrives() const
{
    const bool working = m_format.state == QLatin1String("working");
    QList<FormatDrive> out;
    for (const Entry &e : m_entries) {
        if (!e.present || !e.vol.removable)
            continue;
        auto d = std::find_if(out.begin(), out.end(), [&e](const FormatDrive &f) { return f.drive == e.vol.drive; });
        if (d == out.end()) {
            FormatDrive drive;
            drive.drive = e.vol.drive;
            drive.name = e.vol.label;
            out.append(drive);
            d = out.end() - 1;
        }
        d->sizeBytes += e.vol.sizeBytes;
        d->volumes.append(e.vol.id);
        d->token += e.vol.id + QLatin1Char('=') + e.vol.fsUuid + QLatin1Char(';');
    }
    if (m_blank) {
        FormatDrive blank;
        blank.drive = QString::fromLatin1(BlankDrive);
        blank.name = QStringLiteral("Blank Stick");
        blank.sizeBytes = 32 * GB;
        blank.token = QStringLiteral("blank");
        out.append(blank);
    }
    for (FormatDrive &d : out) {
        d.filesystems = QStringList{QStringLiteral("exfat")};
        d.recommended = QStringLiteral("exfat");
        d.maxLabel = 11;
        if (working) {
            d.refused = QStringLiteral("busy");
            d.token.clear();
        }
    }
    return out;
}

void MockStorageBackend::refreshFormatDrives()
{
    refreshFormatDrivesDelayed(m_delay);
}

void MockStorageBackend::refreshFormatDrivesDelayed(int ms)
{
    const quint64 request = beginFormatDrivesRequest();
    const QList<FormatDrive> drives = formatDrives();
    if (ms > 0)
        ++m_pending;
    QTimer::singleShot(ms, this, [this, request, drives, ms] {
        if (ms > 0)
            --m_pending;
        deliverFormatDrives(request, drives);
    });
}

void MockStorageBackend::refreshFormat()
{
    const quint64 request = beginFormatRequest();
    QTimer::singleShot(0, this, [this, request, state = m_format] { deliverFormat(request, state); });
}

void MockStorageBackend::setFormatState(const FormatState &state)
{
    m_format = state;
    refreshFormat();
}

void MockStorageBackend::format(const QString &token, const QString &filesystem, const QString &label, const QString &adminId,
                                const QString &adminPin)
{
    const QList<FormatDrive> drives = formatDrives();
    const auto drive = std::find_if(drives.cbegin(), drives.cend(),
                                    [&token](const FormatDrive &d) { return d.token == token; });
    const bool badLabel = label.trimmed().isEmpty() || label.size() > 11 || label == QLatin1String(".") || label == QLatin1String("..")
        || std::any_of(label.cbegin(), label.cend(), [](QChar c) {
               return c == QLatin1Char('/') || c == QLatin1Char('\\') || c.category() == QChar::Other_Control
                   || c.category() == QChar::Other_Format;
           });
    QString status = QStringLiteral("ok");
    int left = 0;
    if (token.isEmpty() || filesystem.isEmpty() || badLabel) {
        status = QStringLiteral("invalid");
    } else if (filesystem != QLatin1String("exfat")) {
        status = QStringLiteral("unsupported");
    } else if (adminId != QLatin1String("p1")) {
        status = QStringLiteral("forbidden");
    } else if (m_format.state == QLatin1String("working")) {
        status = QStringLiteral("busy");
    } else if (drive == drives.cend()) {
        status = QStringLiteral("changed");
    } else if (adminPin.isEmpty()) {
        status = QStringLiteral("pin-required");
    } else if (adminPin != QLatin1String("1234")) {
        m_pinTries = std::max(0, m_pinTries - 1);
        left = m_pinTries;
        status = QStringLiteral("wrong-pin");
    } else {
        m_pinTries = 5;
        m_formatLabel = label;
        FormatState working;
        working.state = QStringLiteral("working");
        working.drive = drive->drive;
        setFormatState(working);
        if (!m_holdFormat)
            QTimer::singleShot(0, this, &MockStorageBackend::finishFormat);
    }
    QTimer::singleShot(0, this, [this, token, status, left] { emit formatAnswered(token, status, left, 0); });
}

void MockStorageBackend::holdFormat(bool hold)
{
    m_holdFormat = hold;
    if (!hold)
        finishFormat();
}

void MockStorageBackend::failFormat(const QString &reason, bool erased)
{
    m_formatFailure.reason = reason;
    m_formatFailure.erased = erased;
}

// The end of the running format: the drive's volumes give way to one new volume (or to none).
void MockStorageBackend::finishFormat()
{
    if (m_format.state != QLatin1String("working"))
        return;
    FormatState end = std::exchange(m_formatFailure, {});
    end.drive = m_format.drive;
    end.state = QStringLiteral("failed");
    const bool ok = end.reason.isEmpty();
    if (ok || end.erased) {
        qint64 size = end.drive == QLatin1String(BlankDrive) ? 32 * GB : 0;
        for (Entry &e : m_entries) {
            if (e.vol.drive != end.drive || !e.present)
                continue;
            size += e.vol.sizeBytes;
            e.present = false;
        }
        dropScans(end.drive);
        if (ok) {
            Entry made;
            made.vol.id = QStringLiteral("vol-new-%1").arg(++m_formats);
            made.vol.drive = end.drive;
            made.vol.fsUuid = QStringLiteral("uuid-") + made.vol.id;
            made.vol.label = m_formatLabel;
            made.vol.filesystem = QStringLiteral("exfat");
            made.vol.sizeBytes = size;
            made.vol.freeBytes = size;
            made.vol.removable = true;
            made.vol.mounted = true;
            made.vol.mountPoint = QStringLiteral("/run/media/mock/") + m_formatLabel;
            m_entries.append(made);
            m_blank = m_blank && end.drive != QLatin1String(BlankDrive);
            end.state = QStringLiteral("ok");
            end.erased = true;
            end.volume = made.vol.id;
            plug({made.vol.id}); // announced, and in the list
        } else {
            publish();
        }
    }
    setFormatState(end);
}

void MockStorageBackend::republish()
{
    publish();
}

void MockStorageBackend::doEject(const QString &id)
{
    const int at = indexOf(id);
    QString status = QStringLiteral("ok");
    if (const QString no = unavailable(id); !no.isEmpty()) {
        status = no;
    } else if (!m_entries.at(at).vol.removable) {
        status = QStringLiteral("failed");
    } else if (!m_entries.at(at).vol.mounted) {
        status = QStringLiteral("unsupported");
    } else if (m_entries.at(at).busy) {
        status = QStringLiteral("busy");
    } else {
        // As the service: the drive is listed unmounted, then powered off.
        const QString drive = m_entries.at(at).vol.drive;
        for (Entry &e : m_entries) {
            if (e.vol.drive != drive)
                continue;
            e.beforeEject = e.vol;
            e.vol.mounted = false;
            e.vol.mountPoint.clear();
            e.vol.freeBytes = 0;
        }
        dropScans(drive);
        publish(m_delay);
        if (m_holdPowerOff) {
            m_heldPowerOffs.append(id);
            return;
        }
        status = powerOff(id);
    }
    answer(QStringLiteral("eject"), id, status);
}

// All the drive's partitions go. A card's reader has no power to cut: it stays, unmounted.
QString MockStorageBackend::powerOff(const QString &id)
{
    const Entry &target = m_entries.at(indexOf(id));
    const bool pulled = !target.present; // while the power-off was held: the service's fails then
    if (!pulled && m_failPowerOff)
        return QStringLiteral("failed");
    const QString drive = target.vol.drive;
    if (pulled || drive != QLatin1String(CardDrive)) {
        for (Entry &e : m_entries) {
            if (e.vol.drive != drive)
                continue;
            e.present = false;
            e.vol = e.beforeEject; // plugged in again it is mounted again
        }
        if (!pulled)
            publish(m_delay);
    }
    return pulled ? QStringLiteral("failed") : QStringLiteral("ok");
}

void MockStorageBackend::holdPowerOff(bool hold)
{
    m_holdPowerOff = hold;
    if (hold)
        return;
    const QStringList held = std::exchange(m_heldPowerOffs, {});
    for (const QString &id : held) {
        const QString status = powerOff(id);
        if (!m_ejectExpired)
            answer(QStringLiteral("eject"), id, status);
    }
    m_ejectExpired = false;
}

void MockStorageBackend::expireEjects()
{
    m_ejectExpired = true;
    for (const QString &id : std::as_const(m_heldPowerOffs))
        answer(QStringLiteral("eject"), id, QStringLiteral("failed"));
}

void MockStorageBackend::plugStick()
{
    m_plugTimer.stop();
    plug({StickId});
}

void MockStorageBackend::plug(const QStringList &ids)
{
    QStringList added;
    for (const QString &id : ids) {
        const int at = indexOf(id);
        if (at < 0 || m_entries.at(at).present)
            continue;
        m_entries[at].present = true;
        m_entries[at].busy = false;
        added.append(id);
    }
    if (added.isEmpty())
        return;
    // Announced before the list that holds them, like the D-Bus signals.
    QTimer::singleShot(0, this, [this, added] {
        for (const QString &id : added)
            emit volumeAdded(id);
    });
    publish();
}

void MockStorageBackend::unplug(const QString &id)
{
    const int at = indexOf(id);
    if (at < 0)
        return;
    m_entries[at].present = false;
    publish();
}

void MockStorageBackend::setBusy(const QString &id, bool busy)
{
    const int at = indexOf(id);
    if (at >= 0)
        m_entries[at].busy = busy;
}

void MockStorageBackend::setLabel(const QString &id, const QString &label)
{
    const int at = indexOf(id);
    if (at < 0)
        return;
    m_entries[at].vol.label = label;
    publish();
}

void MockStorageBackend::swapVolume(const QString &id, const QString &label)
{
    const int at = indexOf(id);
    if (at < 0)
        return;
    StorageVolume &vol = m_entries[at].vol;
    vol.label = label;
    vol.drive = QStringLiteral("drive-") + label;
    vol.fsUuid = QStringLiteral("uuid-") + label;
    publish();
}

void MockStorageBackend::setFree(const QString &id, qint64 freeBytes)
{
    const int at = indexOf(id);
    if (at < 0)
        return;
    m_entries[at].vol.freeBytes = freeBytes;
    m_scans.remove(id); // the service drops a scan of a volume that changed
    if (m_scanning == id)
        m_scanning.clear();
    publish();
}

void MockStorageBackend::reset(bool plugStick)
{
    initState();
    publish();
    publishUsage();
    refreshFormat();
    if (plugStick)
        m_plugTimer.start();
}

// No publishing here: the constructor runs before anybody listens. The stick is absent.
void MockStorageBackend::initState()
{
    m_holdEject = false;
    m_failPowerOff = false;
    m_heldEjects.clear();
    m_holdPowerOff = false;
    m_ejectExpired = false;
    m_heldPowerOffs.clear();
    m_delay = 0;
    m_failListReads = false;
    m_ejectCalls = 0;
    m_saved.clear();
    m_saveCalls = 0;
    m_saveStatus.clear();
    m_files.clear();
    m_readStatus.clear();
    m_readCalls.clear();
    m_blank = false;
    m_holdFormat = false;
    m_format = {};
    m_formatFailure = {};
    m_pinTries = 5;
    m_scans.clear();
    m_scanning.clear();
    m_holdScan = false;
    m_scanPartial = false;
    m_scanFailed = false;
    m_scanCalls.clear();
    m_cancelCalls.clear();
    m_rescanCalls.clear();
    m_plugTimer.stop();
    m_usage = usageOf(464 * GB, 450 * GB, 6 * GB + GB / 2, -1);
    auto entry = [](const char *id, const char *drive, const char *label, const char *fs, qint64 size, qint64 free,
                    bool removable, bool mounted, const char *mountPoint, bool present) {
        Entry e;
        e.vol.id = QString::fromLatin1(id);
        e.vol.drive = QString::fromLatin1(drive);
        e.vol.fsUuid = QStringLiteral("uuid-") + e.vol.id;
        e.vol.label = QString::fromLatin1(label);
        e.vol.filesystem = QString::fromLatin1(fs);
        e.vol.sizeBytes = size;
        e.vol.freeBytes = free;
        e.vol.removable = removable;
        e.vol.mounted = mounted;
        e.vol.mountPoint = QString::fromLatin1(mountPoint);
        e.present = present;
        return e;
    };
    m_entries = {
        entry("vol-internal", "drive-internal", "Games disk", "ext4", 512 * GB, 318 * GB, false, true, "/var/mnt/games", true),
        entry("vol-old", "drive-old", "Old Drive", "unknown", 64 * GB, 0, true, false, "", true),
        entry("vol-stick", "drive-stick", "Ruya Stick", "exfat", 64 * GB, 44 * GB + GB / 2, true, true, "/run/media/mock/Ruya Stick", false),
        entry("vol-stick-2", "drive-stick", "Ruya Photos", "exfat", 16 * GB, 9 * GB, true, true, "/run/media/mock/Ruya Photos", false),
        entry("vol-stick-raw", "drive-stick", "Ruya Raw", "unknown", 8 * GB, 0, true, false, "", false),
        entry("vol-card", CardDrive, "Camera Card", "vfat", 64 * GB, 40 * GB, true, true, "/run/media/mock/Camera Card", false),
        entry("vol-odd", "drive-odd", "Odd Drive", "unknown", 4 * GB, 0, true, false, "", false),
    };
}

int MockStorageBackend::indexOf(const QString &id) const
{
    for (int i = 0; i < m_entries.size(); ++i) {
        if (m_entries.at(i).vol.id == id)
            return i;
    }
    return -1;
}

// Asynchronous like the real service; the internal disk comes first, the rest in a stable order.
void MockStorageBackend::publish(int delayMs, const std::function<void()> &ended)
{
    QList<StorageVolume> list;
    for (const Entry &e : std::as_const(m_entries)) {
        if (e.present)
            list.append(e.vol);
    }
    const quint64 request = beginRequest();
    if (delayMs > 0)
        ++m_pending;
    QTimer::singleShot(delayMs, this, [this, request, list, delayMs, ended] {
        if (delayMs > 0)
            --m_pending;
        deliver(request, list);
        if (ended)
            ended();
    });
}

void MockStorageBackend::scanVolume(const QString &id, bool force)
{
    m_scanCalls.append(id);
    if (force)
        m_rescanCalls.append(id);
    QString status = QStringLiteral("ok");
    if (const QString no = unusable(id); !no.isEmpty()) {
        status = no;
    } else if (!m_scanning.isEmpty() && m_scanning != id) {
        status = QStringLiteral("busy");
    }
    if (status != QLatin1String("ok")) {
        QTimer::singleShot(0, this, [this, id, status] { emit scanStatus(id, status); });
        return;
    }
    const QString state = m_scans.value(id).state;
    // A fresh result (or the scan that already runs) is not walked again, unless forced; a
    // cancelled one is. A refused call (busy, above) dropped nothing.
    if (state != QLatin1String("running") && (state != QLatin1String("done") || force)) {
        VolumeScan running;
        running.state = QStringLiteral("running");
        m_scans.insert(id, running);
        m_scanning = id;
        if (!m_holdScan)
            QTimer::singleShot(0, this, [this, id] { finishScan(id); });
    }
    publishScan(id, m_delay);
}

void MockStorageBackend::cancelScan(const QString &id)
{
    m_cancelCalls.append(id);
    // Like the service: only a running scan is cancelled; a finished result stays. Either way the
    // current state is published, as the client would re-read it, so a test sees a result lost here.
    if (m_scans.value(id).state == QLatin1String("running")) {
        VolumeScan cancelled;
        cancelled.state = QStringLiteral("cancelled");
        cancelled.partial = true;
        m_scans.insert(id, cancelled);
        m_scanning.clear();
    }
    publishScan(id);
}

void MockStorageBackend::holdScan(bool hold)
{
    m_holdScan = hold;
    if (!hold && !m_scanning.isEmpty())
        finishScan(QString(m_scanning)); // a copy: finishing clears m_scanning
}

void MockStorageBackend::finishScan(const QString &id)
{
    if (m_scans.value(id).state != QLatin1String("running"))
        return; // cancelled, or the drive left, meanwhile
    if (m_holdScan)
        return;
    m_scans.insert(id, contentFor(id));
    if (m_scanning == id)
        m_scanning.clear();
    publishScan(id);
}

void MockStorageBackend::dropScans(const QString &drive)
{
    for (const Entry &e : std::as_const(m_entries)) {
        if (e.vol.drive != drive)
            continue;
        m_scans.remove(e.vol.id);
        if (m_scanning == e.vol.id)
            m_scanning.clear();
    }
}

void MockStorageBackend::refreshScanDelayed(const QString &id, int ms)
{
    publishScan(id, ms);
}

VolumeScan MockStorageBackend::contentFor(const QString &id) const
{
    VolumeScan scan;
    scan.state = m_scanFailed ? QStringLiteral("failed") : QStringLiteral("done");
    if (m_scanFailed)
        return scan;
    scan.partial = m_scanPartial;
    auto add = [&scan](const char *key, qint64 bytes, qint64 files) {
        scan.categories.append({QString::fromLatin1(key), bytes, files});
        scan.usedBytes += bytes;
    };
    if (id == QLatin1String("vol-stick")) {
        add("games", 12 * GB, 38);
        add("backups", 2 * GB, 3);
        add("captures", GB + GB / 2, 41);
        add("pictures", 3 * GB / 10, 12);
        scan.otherBytes = 3 * GB + 7 * GB / 10;
    } else if (id == QLatin1String("vol-stick-2")) {
        add("pictures", 4 * GB + GB / 5, 900);
        scan.otherBytes = 300 * 1000 * 1000;
    } else if (id == QLatin1String("vol-card")) {
        scan.otherBytes = 24 * GB;     // photos and videos: nothing RuyaOS knows
    } else {
        scan.otherBytes = GB;
    }
    scan.usedBytes += scan.otherBytes;
    return scan;
}

// A snapshot of the scan as it is now, delivered like a D-Bus reply (a request number, maybe late).
void MockStorageBackend::publishScan(const QString &id, int delayMs)
{
    const quint64 request = beginScanRequest(id);
    const VolumeScan scan = m_scans.value(id);
    if (delayMs > 0)
        ++m_pending;
    QTimer::singleShot(delayMs, this, [this, id, request, scan, delayMs] {
        if (delayMs > 0)
            --m_pending;
        deliverScan(id, request, scan);
    });
}

void MockStorageBackend::publishUsage(int delayMs)
{
    const quint64 request = beginUsageRequest();
    const SystemUsage usage = m_usage;
    if (delayMs > 0)
        ++m_pending;
    QTimer::singleShot(delayMs, this, [this, request, usage, delayMs] {
        if (delayMs > 0)
            --m_pending;
        deliverUsage(request, usage);
    });
}

void MockStorageBackend::answer(const QString &op, const QString &id, const QString &status)
{
    QTimer::singleShot(0, this, [this, op, id, status] {
        if (op == QLatin1String("eject"))
            answerEject(id, status);
        else
            emit finished(op, id, status);
    });
}
