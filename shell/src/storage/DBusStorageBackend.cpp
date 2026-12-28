#include "DBusStorageBackend.h"

#include "../common/DBusRead.h"
#include "DBusValues.h"

#include <QDBusArgument>
#include <QDBusMessage>
#include <QDBusVariant>

namespace {
const QString Service = QStringLiteral("org.ruyaos.Devices1");
const QString Path = QStringLiteral("/org/ruyaos/Devices1");
const QString Interface = QStringLiteral("org.ruyaos.Devices1.Storage");

QDBusConnection chooseBus()
{
    return qEnvironmentVariable("RUYA_DBUS") == QLatin1String("session") ? QDBusConnection::sessionBus()
                                                                          : QDBusConnection::systemBus();
}

// a{sv}
QVariantMap parseDict(const QDBusArgument &arg)
{
    QVariantMap out;
    arg.beginMap();
    while (!arg.atEnd()) {
        QString key;
        QDBusVariant value;
        arg.beginMapEntry();
        arg >> key >> value;
        arg.endMapEntry();
        out.insert(key, value.variant());
    }
    arg.endMap();
    return out;
}

// aa{sv}
QList<StorageVolume> parseVolumes(const QDBusArgument &arg)
{
    QList<StorageVolume> out;
    arg.beginArray();
    while (!arg.atEnd()) {
        const QVariantMap d = parseDict(arg);
        StorageVolume v;
        v.id = d.value(QStringLiteral("id")).toString();
        v.drive = d.value(QStringLiteral("drive")).toString();
        v.fsUuid = d.value(QStringLiteral("fs_uuid")).toString();
        v.label = d.value(QStringLiteral("label")).toString();
        v.filesystem = d.value(QStringLiteral("filesystem"), v.filesystem).toString();
        v.sizeBytes = d.value(QStringLiteral("size_bytes")).toLongLong();
        v.freeBytes = d.value(QStringLiteral("free_bytes")).toLongLong();
        v.removable = d.value(QStringLiteral("removable")).toBool();
        v.mounted = d.value(QStringLiteral("mounted")).toBool();
        v.mountPoint = d.value(QStringLiteral("mount_point")).toString();
        v.readOnly = d.value(QStringLiteral("read_only")).toBool();
        out.append(v);
    }
    arg.endArray();
    return out;
}

// The dictionary of GetVolumeScan; `categories` is an aa{sv} inside the variant.
VolumeScan parseScan(const QVariantMap &d)
{
    VolumeScan scan;
    scan.state = d.value(QStringLiteral("state"), scan.state).toString();
    scan.partial = d.value(QStringLiteral("partial")).toBool();
    scan.usedBytes = d.value(QStringLiteral("used_bytes")).toLongLong();
    scan.otherBytes = d.value(QStringLiteral("other_bytes")).toLongLong();
    const QVariant categories = d.value(QStringLiteral("categories"));
    if (categories.canConvert<QDBusArgument>()) {
        const QDBusArgument arg = categories.value<QDBusArgument>();
        arg.beginArray();
        while (!arg.atEnd()) {
            const QVariantMap c = parseDict(arg);
            DriveCategory category;
            category.key = c.value(QStringLiteral("key")).toString();
            category.bytes = c.value(QStringLiteral("bytes")).toLongLong();
            category.files = c.value(QStringLiteral("files")).toLongLong();
            scan.categories.append(category);
        }
        arg.endArray();
    }
    return scan;
}

qint64 number(const QVariantMap &d, const char *key)
{
    const QVariant v = d.value(QString::fromLatin1(key));
    return v.isValid() ? v.toLongLong() : -1;
}
} // namespace

DBusStorageBackend::DBusStorageBackend(QObject *parent)
    : StorageBackend(parent)
    , m_bus(chooseBus())
    , m_watcher(Service, m_bus, QDBusServiceWatcher::WatchForRegistration, this)
{
    connect(&m_watcher, &QDBusServiceWatcher::serviceRegistered, this, [this] {
        refresh();
        refreshUsage();
        refreshFormat();
    });
    m_bus.connect(Service, Path, Interface, QStringLiteral("VolumesChanged"), this, SLOT(onVolumesChanged()));
    m_bus.connect(Service, Path, Interface, QStringLiteral("VolumeAdded"), this, SLOT(onVolumeAdded(QString)));
    m_bus.connect(Service, Path, Interface, QStringLiteral("SystemUsageChanged"), this, SLOT(onUsageChanged()));
    m_bus.connect(Service, Path, Interface, QStringLiteral("VolumeScanChanged"), this, SLOT(onScanChanged(QString)));
    m_bus.connect(Service, Path, Interface, QStringLiteral("FormatChanged"), this, SLOT(onFormatChanged()));
}

void DBusStorageBackend::call(const char *method, const QVariantList &arguments, const Done &done, int timeoutMs)
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QString::fromLatin1(method));
    msg.setArguments(arguments);
    ruya::callService(this, m_bus, msg, done, 1, timeoutMs);
}

void DBusStorageBackend::readVolumes(const std::function<void()> &ended)
{
    call("ListVolumes", {}, [this, request = beginRequest(), ended](const QDBusMessage &reply) {
        if (!reply.arguments().isEmpty())
            deliver(request, parseVolumes(reply.arguments().constFirst().value<QDBusArgument>()));
        if (ended)
            ended();
    });
}

void DBusStorageBackend::refreshUsage()
{
    call("GetSystemUsage", {}, [this, request = beginUsageRequest()](const QDBusMessage &reply) {
        if (reply.arguments().isEmpty()) {
            acceptUsage(request); // an outcome too: an older reply must not land after it
            return;
        }
        const QVariantMap d = parseDict(reply.arguments().constFirst().value<QDBusArgument>());
        SystemUsage usage;
        usage.totalBytes = number(d, "total_bytes");
        usage.freeBytes = number(d, "free_bytes");
        usage.appsBytes = number(d, "apps_bytes");
        usage.dataBytes = number(d, "data_bytes");
        usage.systemBytes = number(d, "system_bytes");
        deliverUsage(request, usage);
    });
}

void DBusStorageBackend::scanVolume(const QString &id, bool force)
{
    call("ScanVolume", {id, force}, [this, id](const QDBusMessage &reply) {
        const QString status = ruya::dbus::statusOf(reply, 1);
        if (status == QLatin1String("ok"))
            readScan(id); // running, or a cached result
        else
            emit scanStatus(id, status);
    });
}

void DBusStorageBackend::cancelScan(const QString &id)
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("CancelScan"));
    msg << id;
    m_bus.asyncCall(msg); // nothing to wait for: VolumeScanChanged tells when it stopped
}

void DBusStorageBackend::readScan(const QString &id)
{
    call("GetVolumeScan", {id}, [this, id, request = beginScanRequest(id)](const QDBusMessage &reply) {
        if (reply.arguments().isEmpty())
            acceptScan(id, request); // an outcome too: an older reply must not land after it
        else
            deliverScan(id, request, parseScan(parseDict(reply.arguments().constFirst().value<QDBusArgument>())));
    });
}

void DBusStorageBackend::eject(const QString &id)
{
    const auto done = [this, id](const QDBusMessage &reply) {
        answerEject(id, ruya::dbus::statusOf(reply, 1));
    };
    call("Eject", {id}, done, ruya::dbus::DriveFlushMs); // unmounting flushes the drive
}

void DBusStorageBackend::saveReport(const QString &id, const QMap<QString, QString> &files)
{
    // a{ss}
    QDBusArgument map;
    map.beginMap(QMetaType::fromType<QString>(), QMetaType::fromType<QString>());
    for (auto it = files.cbegin(); it != files.cend(); ++it) {
        map.beginMapEntry();
        map << it.key() << it.value();
        map.endMapEntry();
    }
    map.endMap();
    call("SaveReport", {id, QVariant::fromValue(map)}, [this, id](const QDBusMessage &reply) {
        emit finished(QStringLiteral("saveReport"), id, ruya::dbus::statusOf(reply, 2)); // status, path
    });
}

void DBusStorageBackend::listFiles(const QString &id, const QString &suffix)
{
    call("ListFiles", {id, suffix}, [this, id, suffix](const QDBusMessage &reply) {
        const QString status = ruya::dbus::statusOf(reply, 2);
        if (status == QLatin1String("failed")) {
            emit filesListed(id, suffix, status, {});
            return;
        }
        // aa{sv}: { name s, size_bytes x, modified x }
        QVariantList rows;
        const QDBusArgument arg = reply.arguments().at(1).value<QDBusArgument>();
        arg.beginArray();
        while (!arg.atEnd()) {
            QVariantMap d;
            arg.beginMap();
            while (!arg.atEnd()) {
                QString key;
                QDBusVariant value;
                arg.beginMapEntry();
                arg >> key >> value;
                arg.endMapEntry();
                d.insert(key, value.variant());
            }
            arg.endMap();
            rows.append(QVariantMap{
                {QStringLiteral("name"), d.value(QStringLiteral("name")).toString()},
                {QStringLiteral("sizeBytes"), d.value(QStringLiteral("size_bytes")).toLongLong()},
                {QStringLiteral("modified"), d.value(QStringLiteral("modified")).toLongLong()},
            });
        }
        arg.endArray();
        emit filesListed(id, suffix, status, rows);
    });
}

void DBusStorageBackend::readFile(const QString &id, const QString &name, quint32 maxBytes)
{
    call("ReadFile", {id, name, maxBytes}, [this, id, name](const QDBusMessage &reply) {
        emit fileRead(id, name, ruya::dbus::statusOf(reply, 2), reply.arguments().value(1).toString());
    });
}

void DBusStorageBackend::refreshFormatDrives()
{
    call("ListFormatDrives", {}, [this, request = beginFormatDrivesRequest()](const QDBusMessage &reply) {
        QList<FormatDrive> drives; // none after a failure: a token of an older answer must not stay on the screen
        const auto rows = reply.arguments().isEmpty()
            ? QList<QVariantMap>()
            : ruya::dbus::parseDicts(reply.arguments().constFirst().value<QDBusArgument>());
        for (const QVariantMap &row : rows) {
            FormatDrive d;
            d.drive = row.value(QStringLiteral("drive")).toString();
            d.token = row.value(QStringLiteral("token")).toString();
            d.name = row.value(QStringLiteral("name")).toString();
            d.sizeBytes = row.value(QStringLiteral("size_bytes")).toLongLong();
            d.volumes = row.value(QStringLiteral("volumes")).toStringList();
            d.otherPartitions = row.value(QStringLiteral("other_partitions")).toInt();
            d.filesystems = row.value(QStringLiteral("filesystems")).toStringList();
            d.recommended = row.value(QStringLiteral("recommended")).toString();
            d.maxLabel = row.value(QStringLiteral("max_label")).toInt();
            d.refused = row.value(QStringLiteral("refused"), QStringLiteral("failed")).toString();
            drives.append(d);
        }
        deliverFormatDrives(request, drives);
    });
}

void DBusStorageBackend::refreshFormat()
{
    call("GetFormat", {}, [this, request = beginFormatRequest()](const QDBusMessage &reply) {
        if (reply.arguments().isEmpty()) {
            acceptFormat(request); // an outcome too: an older reply must not land after it
            return;
        }
        const QVariantMap d = parseDict(reply.arguments().constFirst().value<QDBusArgument>());
        FormatState state;
        state.state = d.value(QStringLiteral("state"), state.state).toString();
        state.drive = d.value(QStringLiteral("drive")).toString();
        state.reason = d.value(QStringLiteral("reason")).toString();
        state.erased = d.value(QStringLiteral("erased")).toBool();
        state.volume = d.value(QStringLiteral("volume")).toString();
        deliverFormat(request, state);
    });
}

void DBusStorageBackend::format(const QString &token, const QString &filesystem, const QString &label, const QString &adminId,
                                const QString &adminPin)
{
    const auto done = [this, token](const QDBusMessage &reply) {
        const QVariantList answer = reply.arguments();
        emit formatAnswered(token, ruya::dbus::statusOf(reply, 3), answer.value(1).toInt(), answer.value(2).toInt());
    };
    // The start waits for a refresh or an eject that runs, which flushes a drive.
    call("Format", {token, filesystem, label, adminId, adminPin, QVariantMap()}, done, ruya::dbus::DriveFlushMs);
}

void DBusStorageBackend::onFormatChanged()
{
    refreshFormat();
}

void DBusStorageBackend::onVolumesChanged()
{
    refresh();
}

void DBusStorageBackend::onUsageChanged()
{
    refreshUsage();
}

void DBusStorageBackend::onScanChanged(const QString &id)
{
    readScan(id);
}

void DBusStorageBackend::onVolumeAdded(const QString &id)
{
    emit volumeAdded(id); // the service sends VolumeAdded before VolumesChanged
}
