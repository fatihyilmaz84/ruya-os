#include "DBusPlatformBackend.h"

#include "DBusValues.h"

#include <QDBusArgument>
#include <QDBusMessage>
#include <QDBusPendingCallWatcher>

namespace {
const QString Service = QStringLiteral("org.ruyaos.Platform1");
const QString Path = QStringLiteral("/org/ruyaos/Platform1");
const QString Interface = QStringLiteral("org.ruyaos.Platform1.Manage");

QDBusConnection chooseBus()
{
    return qEnvironmentVariable("RUYA_DBUS") == QLatin1String("session") ? QDBusConnection::sessionBus()
                                                                          : QDBusConnection::systemBus();
}

using ruya::dbus::statusOf;

// a(ssb): (key, default, admin only)
QList<CapabilityInfo> parseCapabilities(const QDBusArgument &arg)
{
    QList<CapabilityInfo> out;
    arg.beginArray();
    while (!arg.atEnd()) {
        CapabilityInfo c;
        arg.beginStructure();
        arg >> c.key >> c.defaultState >> c.adminOnly;
        arg.endStructure();
        out.append(c);
    }
    arg.endArray();
    return out;
}

// a(ssb)
QList<PermissionInfo> parsePermissions(const QDBusArgument &arg)
{
    QList<PermissionInfo> out;
    arg.beginArray();
    while (!arg.atEnd()) {
        PermissionInfo p;
        arg.beginStructure();
        arg >> p.appId >> p.capability >> p.allowed;
        arg.endStructure();
        out.append(p);
    }
    arg.endArray();
    return out;
}

// a(sssas): (profile, app id, instance, entry ids)
QList<HeldOpenInfo> parseHeldOpen(const QDBusArgument &arg)
{
    QList<HeldOpenInfo> out;
    arg.beginArray();
    while (!arg.atEnd()) {
        HeldOpenInfo h;
        arg.beginStructure();
        arg >> h.profile >> h.app >> h.instance >> h.ids;
        arg.endStructure();
        out.append(h);
    }
    arg.endArray();
    return out;
}

} // namespace

DBusPlatformBackend::DBusPlatformBackend(QObject *parent)
    : PlatformBackend(parent)
    , m_bus(chooseBus())
{
    m_bus.connect(Service, Path, Interface, QStringLiteral("ManageRequested"), this,
                  SLOT(onManageRequested(QString, QString, QString, QString, QVariantMap)));
    m_bus.connect(Service, Path, Interface, QStringLiteral("ManageClosed"), QStringLiteral("ss"), this,
                  manageClosedSignal());
    m_bus.connect(Service, Path, Interface, QStringLiteral("AccessRequested"), this,
                  SLOT(onAccessRequested(QString, QString, QString, QString, QVariantMap)));
    m_bus.connect(Service, Path, Interface, QStringLiteral("AccessClosed"), QStringLiteral("ss"), this,
                  accessClosedSignal());
}

void DBusPlatformBackend::listCapabilities()
{
    const auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("ListCapabilities"));
    const quint64 request = beginCapabilitiesRequest();
    auto *watcher = new QDBusPendingCallWatcher(m_bus.asyncCall(msg), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, request](QDBusPendingCallWatcher *w) {
        w->deleteLater();
        const QDBusMessage reply = w->reply();
        const QString status = statusOf(reply, 2);
        if (status != QLatin1String("ok")) {
            deliverCapabilities(request, status, {});
            return;
        }
        deliverCapabilities(request, status, parseCapabilities(reply.arguments().at(1).value<QDBusArgument>()));
    });
}

void DBusPlatformBackend::listPermissions(const QString &profileId)
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("ListPermissions"));
    msg << profileId;
    const quint64 request = beginPermissionsRequest();
    auto *watcher = new QDBusPendingCallWatcher(m_bus.asyncCall(msg), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this,
            [this, request, profileId](QDBusPendingCallWatcher *w) {
        w->deleteLater();
        const QDBusMessage reply = w->reply();
        const QString status = statusOf(reply, 2);
        if (status != QLatin1String("ok")) {
            deliverPermissions(request, profileId, status, {});
            return;
        }
        deliverPermissions(request, profileId, status,
                           parsePermissions(reply.arguments().at(1).value<QDBusArgument>()));
    });
}

void DBusPlatformBackend::setPermission(const QString &profileId, const QString &appId, const QString &capability,
                                        bool allowed)
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("SetPermission"));
    msg << profileId << appId << capability << allowed;
    auto *watcher = new QDBusPendingCallWatcher(m_bus.asyncCall(msg), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this,
            [this, profileId, appId, capability](QDBusPendingCallWatcher *w) {
        w->deleteLater();
        emit permissionSet(profileId, appId, capability, statusOf(w->reply(), 1));
    });
}

void DBusPlatformBackend::clearPermission(const QString &profileId, const QString &appId, const QString &capability)
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("ClearPermission"));
    msg << profileId << appId << capability;
    auto *watcher = new QDBusPendingCallWatcher(m_bus.asyncCall(msg), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this,
            [this, profileId, appId, capability](QDBusPendingCallWatcher *w) {
        w->deleteLater();
        emit permissionCleared(profileId, appId, capability, statusOf(w->reply(), 1));
    });
}

void DBusPlatformBackend::listAccessRequests()
{
    const auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("ListAccessRequests"));
    auto *watcher = new QDBusPendingCallWatcher(m_bus.asyncCall(msg), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this](QDBusPendingCallWatcher *w) {
        w->deleteLater();
        const QDBusMessage reply = w->reply();
        const QString status = statusOf(reply, 2);
        QList<QVariantMap> records;
        if (status == QLatin1String("ok"))
            records = ruya::dbus::parseDicts(reply.arguments().at(1).value<QDBusArgument>());
        emit accessRequestsListed(status, records);
    });
}

void DBusPlatformBackend::answerManage(const QString &request, const QString &status, const QString &job)
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("AnswerManage"));
    msg << request << status << job;
    auto *watcher = new QDBusPendingCallWatcher(m_bus.asyncCall(msg), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, request](QDBusPendingCallWatcher *w) {
        w->deleteLater();
        emit manageAnswered(request, statusOf(w->reply(), 1));
    });
}

void DBusPlatformBackend::answerAccess(const QString &request, const QString &choice, const QStringList &ids)
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("AnswerAccess"));
    msg.setArguments(accessAnswerArguments(request, choice, ids));
    auto *watcher = new QDBusPendingCallWatcher(m_bus.asyncCall(msg), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, request](QDBusPendingCallWatcher *w) {
        w->deleteLater();
        emit accessAnswered(request, statusOf(w->reply(), 1));
    });
}

void DBusPlatformBackend::heldOpen()
{
    const auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("HeldOpen"));
    const quint64 request = beginHeldOpenRequest();
    auto *watcher = new QDBusPendingCallWatcher(m_bus.asyncCall(msg), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, request](QDBusPendingCallWatcher *w) {
        w->deleteLater();
        const QDBusMessage reply = w->reply();
        const QString status = statusOf(reply, 2);
        deliverHeldOpen(request, status,
                        status == QLatin1String("ok") ? parseHeldOpen(reply.arguments().at(1).value<QDBusArgument>())
                                                      : QList<HeldOpenInfo>());
    });
}

void DBusPlatformBackend::onAccessRequested(const QString &request, const QString &profile, const QString &app,
                                            const QString &scope, const QVariantMap &args)
{
    emit accessRequested({request, profile, app, scope, ruya::dbus::plainDict(args)});
}

void DBusPlatformBackend::onManageRequested(const QString &request, const QString &profile, const QString &app,
                                            const QString &action, const QVariantMap &args)
{
    emit manageRequested({request, profile, app, action, ruya::dbus::plainDict(args)});
}
