#include "DBusGameDataBackend.h"

#include "DBusValues.h"
#include "GameDataFilter.h"

#include <QDBusMessage>
#include <QDBusPendingCallWatcher>

namespace {
const QString Service = QStringLiteral("org.ruyaos.GameData1");
const QString Path = QStringLiteral("/org/ruyaos/GameData1");
const QString Interface = QStringLiteral("org.ruyaos.GameData1");

QDBusConnection chooseBus()
{
    return qEnvironmentVariable("RUYA_DBUS") == QLatin1String("session") ? QDBusConnection::sessionBus()
                                                                          : QDBusConnection::systemBus();
}
} // namespace

DBusGameDataBackend::DBusGameDataBackend(QObject *parent)
    : GameDataBackend(parent)
    , m_bus(chooseBus())
{
}

void DBusGameDataBackend::deleteEntries(quint64 call, const QStringList &ids)
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("Delete"));
    msg << ids;
    auto *watcher = new QDBusPendingCallWatcher(m_bus.asyncCall(msg), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, call](QDBusPendingCallWatcher *w) {
        w->deleteLater();
        const QDBusMessage reply = w->reply();
        const QString status = ruya::dbus::statusOf(reply, 2);
        QStringList removed;
        if (status == QLatin1String("ok"))
            removed = reply.arguments().at(1).toStringList();
        emit deleteFinished(call, status, removed);
    });
}

void DBusGameDataBackend::countEntries(quint64 call, const QVariantMap &filter)
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("CountEntries"));
    msg << gameDataWireFilter(filter);
    auto *watcher = new QDBusPendingCallWatcher(m_bus.asyncCall(msg), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, call](QDBusPendingCallWatcher *w) {
        w->deleteLater();
        const QDBusMessage reply = w->reply();
        const QString status = ruya::dbus::statusOf(reply, 3);
        if (status != QLatin1String("ok")) {
            emit countFinished(call, status, 0, 0);
            return;
        }
        emit countFinished(call, status, reply.arguments().at(1).toULongLong(), reply.arguments().at(2).toULongLong());
    });
}
