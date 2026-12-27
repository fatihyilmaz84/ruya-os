#include "DBusSystemDetailsBackend.h"

#include "../common/DBusRead.h"

#include <QDBusArgument>
#include <QDBusMessage>
#include <QDBusVariant>

namespace {
const QString Service = QStringLiteral("org.ruyaos.Devices1");
const QString Path = QStringLiteral("/org/ruyaos/Devices1");
const QString Interface = QStringLiteral("org.ruyaos.Devices1.System");

QDBusConnection chooseBus()
{
    return qEnvironmentVariable("RUYA_DBUS") == QLatin1String("session") ? QDBusConnection::sessionBus()
                                                                          : QDBusConnection::systemBus();
}

QVariantMap parseDict(const QDBusArgument &arg);

// A value of the dictionary: a plain value, or a table (aa{sv}) as a list of dictionaries.
QVariant plain(const QVariant &value)
{
    if (!value.canConvert<QDBusArgument>())
        return value;
    const QDBusArgument arg = value.value<QDBusArgument>();
    if (arg.currentType() == QDBusArgument::ArrayType) {
        QVariantList rows;
        arg.beginArray();
        while (!arg.atEnd())
            rows.append(parseDict(arg));
        arg.endArray();
        return rows;
    }
    if (arg.currentType() == QDBusArgument::MapType)
        return parseDict(arg);
    return {};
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
        const QVariant v = plain(value.variant());
        if (v.isValid())
            out.insert(key, v);
    }
    arg.endMap();
    return out;
}
} // namespace

DBusSystemDetailsBackend::DBusSystemDetailsBackend(QObject *parent)
    : SystemDetailsBackend(parent)
    , m_bus(chooseBus())
    , m_watcher(Service, m_bus, QDBusServiceWatcher::WatchForRegistration, this)
{
    connect(&m_watcher, &QDBusServiceWatcher::serviceRegistered, this, [this] { refresh(); });
    m_bus.connect(Service, Path, Interface, QStringLiteral("SystemInfoChanged"), this, SLOT(onChanged()));
}

void DBusSystemDetailsBackend::refresh()
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("GetInfo"));
    const quint64 request = beginRequest();
    ruya::readArgument(this, m_bus, msg, 0, [this, request](const QDBusArgument &info) { deliver(request, parseDict(info)); },
                       [this, request] { acceptFailure(request); });
}
