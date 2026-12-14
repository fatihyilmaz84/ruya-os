#include "DBusGameDataBackend.h"

#include "DBusValues.h"
#include "GameDataFilter.h"

#include <QDBusArgument>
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

void DBusGameDataBackend::listEntries(quint64 call, const QVariantMap &filter, quint32 offset, quint32 limit)
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("ListEntries"));
    msg.setArguments(gameDataListArguments(filter, offset, limit));
    auto *watcher = new QDBusPendingCallWatcher(m_bus.asyncCall(msg), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, call](QDBusPendingCallWatcher *w) {
        w->deleteLater();
        const QDBusMessage reply = w->reply();
        const QString status = ruya::dbus::statusOf(reply, 2);
        QList<QVariantMap> records;
        if (status == QLatin1String("ok"))
            records = ruya::dbus::parseDicts(reply.arguments().at(1).value<QDBusArgument>());
        emit entriesFinished(call, status, records);
    });
}

void DBusGameDataBackend::listSystems(quint64 call)
{
    const auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("ManageSystems"));
    auto *watcher = new QDBusPendingCallWatcher(m_bus.asyncCall(msg), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, call](QDBusPendingCallWatcher *w) {
        w->deleteLater();
        const QDBusMessage reply = w->reply();
        const QString status = ruya::dbus::statusOf(reply, 2);
        QList<QVariantMap> systems;
        if (status == QLatin1String("ok")) {
            // a(ssut): (id, display name, entries, bytes)
            const auto arg = reply.arguments().at(1).value<QDBusArgument>();
            arg.beginArray();
            while (!arg.atEnd()) {
                QString id;
                QString name;
                quint32 entries = 0;
                quint64 bytes = 0;
                arg.beginStructure();
                arg >> id >> name >> entries >> bytes;
                arg.endStructure();
                systems.append({{QStringLiteral("id"), id},
                                {QStringLiteral("name"), name},
                                {QStringLiteral("entries"), entries},
                                {QStringLiteral("bytes"), bytes}});
            }
            arg.endArray();
        }
        emit systemsFinished(call, status, systems);
    });
}
