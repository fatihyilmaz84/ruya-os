#include "DBusProfilesBackend.h"

#include "DBusValues.h"

#include <QDBusArgument>
#include <QDBusMessage>
#include <QDBusPendingCallWatcher>
#include <QDBusPendingReply>
#include <QDBusVariant>

namespace {
const QString Service = QStringLiteral("org.ruyaos.Profiles1");
const QString Path = QStringLiteral("/org/ruyaos/Profiles1");
const QString Interface = QStringLiteral("org.ruyaos.Profiles1");
const QString PropertiesInterface = QStringLiteral("org.freedesktop.DBus.Properties");

QDBusConnection chooseBus()
{
    return qEnvironmentVariable("RUYA_DBUS") == QLatin1String("session") ? QDBusConnection::sessionBus()
                                                                          : QDBusConnection::systemBus();
}

// The Profile records of ListProfiles. One without an id or a role is left out (the contract's rule for
// every reader); without has_pin a PIN is asked for.
QList<ProfileInfo> parseProfiles(const QDBusArgument &arg)
{
    QList<ProfileInfo> out;
    const QList<QVariantMap> records = ruya::dbus::parseDicts(arg);
    for (const QVariantMap &r : records) {
        const auto text = [&r](const char *key) { return r.value(QLatin1String(key)).toString(); };
        const ProfileInfo p{text("id"),    text("name"), text("player_name"),
                            text("avatar"), text("color"), text("role"),
                            r.value(QStringLiteral("has_pin"), true).toBool()};
        if (p.id.isEmpty() || p.role.isEmpty()) {
            qWarning("ruya-shell: Profiles1.ListProfiles: a record without an id or a role is left out");
            continue;
        }
        out.append(p);
    }
    return out;
}

QList<GuestInfo> parseGuests(const QDBusArgument &arg)
{
    QList<GuestInfo> out;
    arg.beginArray();
    while (!arg.atEnd()) {
        GuestInfo g;
        uint number = 0;
        arg.beginStructure();
        arg >> g.id >> g.avatar >> number;
        arg.endStructure();
        g.number = int(number);
        out.append(g);
    }
    arg.endArray();
    return out;
}
} // namespace

DBusProfilesBackend::DBusProfilesBackend(QObject *parent)
    : ProfilesBackend(parent)
    , m_bus(chooseBus())
{
    m_bus.connect(Service, Path, Interface, QStringLiteral("ProfilesChanged"), this, SLOT(onProfilesChanged()));
    m_bus.connect(Service, Path, PropertiesInterface, QStringLiteral("PropertiesChanged"), this,
                  SLOT(onPropertiesChanged(QString, QVariantMap, QStringList)));
}

void DBusProfilesBackend::refresh()
{
    const quint64 request = beginListRequest();
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("ListProfiles"));
    auto *watcher = new QDBusPendingCallWatcher(m_bus.asyncCall(msg), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, request](QDBusPendingCallWatcher *w) {
        w->deleteLater();
        const QDBusMessage reply = w->reply();
        if (reply.type() != QDBusMessage::ReplyMessage || reply.arguments().isEmpty()) {
            qWarning("ruya-shell: Profiles1.ListProfiles failed: %s", qPrintable(reply.errorMessage()));
            // A failure is an outcome too: an older reply arriving after it must not undo it.
            if (acceptList(request))
                emit availabilityChanged(false);
            return;
        }
        if (!acceptList(request))
            return;
        emit availabilityChanged(true);
        emit listed(parseProfiles(reply.arguments().constFirst().value<QDBusArgument>()));
        fetchActive();
    });
    fetchGuests();
}

void DBusProfilesBackend::fetchGuests()
{
    const quint64 request = beginGuestsRequest();
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("ListGuests"));
    auto *watcher = new QDBusPendingCallWatcher(m_bus.asyncCall(msg), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, request](QDBusPendingCallWatcher *w) {
        w->deleteLater();
        const QDBusMessage reply = w->reply();
        if (reply.type() != QDBusMessage::ReplyMessage || reply.arguments().isEmpty()) {
            qWarning("ruya-shell: Profiles1.ListGuests failed: %s", qPrintable(reply.errorMessage()));
            acceptGuests(request); // an older success arriving later must not undo this outcome
            return;
        }
        if (acceptGuests(request))
            emit guestsListed(parseGuests(reply.arguments().constFirst().value<QDBusArgument>()));
    });
}

void DBusProfilesBackend::fetchActive()
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, PropertiesInterface, QStringLiteral("Get"));
    msg << Interface << QStringLiteral("ActiveProfile");
    auto *watcher = new QDBusPendingCallWatcher(m_bus.asyncCall(msg), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this](QDBusPendingCallWatcher *w) {
        w->deleteLater();
        QDBusPendingReply<QDBusVariant> reply = *w;
        if (reply.isValid())
            emit activeChanged(reply.value().variant().toString());
    });
}

void DBusProfilesBackend::switchTo(const QString &id, const QString &pin)
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("SwitchTo"));
    msg << id << pin;
    auto *watcher = new QDBusPendingCallWatcher(m_bus.asyncCall(msg), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, id](QDBusPendingCallWatcher *w) {
        w->deleteLater();
        QDBusPendingReply<QString, uint, uint> reply = *w;
        if (!reply.isValid()) {
            emit switchFinished(id, QStringLiteral("failed"), 0, 0);
            return;
        }
        // ActiveProfile change arrives via PropertiesChanged.
        emit switchFinished(id, reply.argumentAt<0>(), int(reply.argumentAt<1>()), int(reply.argumentAt<2>()));
    });
}

void DBusProfilesBackend::lock()
{
    m_bus.asyncCall(QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("Lock")));
}

void DBusProfilesBackend::createProfile(const QString &adminId, const QString &adminPin,
                                        const QVariantMap &profile, const QString &pin)
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("CreateProfile"));
    msg << adminId << adminPin << profile << pin;
    auto *watcher = new QDBusPendingCallWatcher(m_bus.asyncCall(msg), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this](QDBusPendingCallWatcher *w) {
        w->deleteLater();
        QDBusPendingReply<QString, QString, uint, uint> reply = *w;   // status, id, attempts_left, retry_after_secs
        if (!reply.isValid()) {
            emit createFinished(QStringLiteral("failed"), {}, 0, 0);
            return;
        }
        // The list refreshes via ProfilesChanged.
        emit createFinished(reply.argumentAt<0>(), reply.argumentAt<1>(), int(reply.argumentAt<2>()),
                            int(reply.argumentAt<3>()));
    });
}

void DBusProfilesBackend::setPin(const QString &id, const QString &oldPin, const QString &newPin)
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("SetPin"));
    msg << id << oldPin << newPin;
    auto *watcher = new QDBusPendingCallWatcher(m_bus.asyncCall(msg), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, id](QDBusPendingCallWatcher *w) {
        w->deleteLater();
        QDBusPendingReply<QString, uint, uint> reply = *w;   // status, attempts_left, retry_after_secs
        if (!reply.isValid()) {
            emit setPinFinished(id, QStringLiteral("failed"), 0, 0);
            return;
        }
        const QString status = reply.argumentAt<0>();
        emit setPinFinished(id, status, int(reply.argumentAt<1>()), int(reply.argumentAt<2>()));
        if (status == QLatin1String("ok"))
            refresh();                                        // hasPin changed
    });
}

void DBusProfilesBackend::updateProfile(const QString &id, const QVariantMap &changes)
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("UpdateProfile"));
    msg << id << changes;
    auto *watcher = new QDBusPendingCallWatcher(m_bus.asyncCall(msg), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, id](QDBusPendingCallWatcher *w) {
        w->deleteLater();
        // The list refreshes via ProfilesChanged.
        emit updateFinished(id, ruya::dbus::statusOf(w->reply(), 1));
    });
}

void DBusProfilesBackend::deleteProfile(const QString &adminId, const QString &adminPin, const QString &id)
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("DeleteProfile"));
    msg << adminId << adminPin << id;
    auto *watcher = new QDBusPendingCallWatcher(m_bus.asyncCall(msg), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, id](QDBusPendingCallWatcher *w) {
        w->deleteLater();
        QDBusPendingReply<QString, uint, uint> reply = *w;   // status, attempts_left, retry_after_secs
        if (!reply.isValid()) {
            emit deleteFinished(id, QStringLiteral("failed"), 0, 0);
            return;
        }
        emit deleteFinished(id, reply.argumentAt<0>(), int(reply.argumentAt<1>()), int(reply.argumentAt<2>()));
    });
}

void DBusProfilesBackend::verifyAdmin(int tryId, const QString &adminId, const QString &adminPin)
{
    callVerifyAdmin(tryId, adminId, adminPin);
}

void DBusProfilesBackend::askAdminLockout(const QString &adminId)
{
    callVerifyAdmin(0, adminId, QString());
}

void DBusProfilesBackend::callVerifyAdmin(int tryId, const QString &adminId, const QString &adminPin)
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("VerifyAdmin"));
    msg << adminId << adminPin;
    auto *watcher = new QDBusPendingCallWatcher(m_bus.asyncCall(msg), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, tryId, adminId](QDBusPendingCallWatcher *w) {
        w->deleteLater();
        QDBusPendingReply<QString, uint, uint> reply = *w;   // status, attempts_left, retry_after_secs
        if (tryId == 0) {
            if (reply.isValid())
                emit adminLockout(adminId, reply.argumentAt<0>() == QLatin1String("locked-out") ? int(reply.argumentAt<2>()) : 0);
            return;
        }
        if (!reply.isValid()) {
            emit verifyAdminFinished(adminId, QStringLiteral("failed"), 0, 0, tryId);
            return;
        }
        emit verifyAdminFinished(adminId, reply.argumentAt<0>(), int(reply.argumentAt<1>()), int(reply.argumentAt<2>()), tryId);
    });
}

void DBusProfilesBackend::verifyPin(int tryId, const QString &id, const QString &pin)
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("VerifyPin"));
    msg << id << pin;
    auto *watcher = new QDBusPendingCallWatcher(m_bus.asyncCall(msg), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, tryId, id](QDBusPendingCallWatcher *w) {
        w->deleteLater();
        QDBusPendingReply<QString, uint, uint> reply = *w;   // status, attempts_left, retry_after_secs
        if (!reply.isValid()) {
            emit pinVerified(id, QStringLiteral("failed"), 0, 0, tryId);
            return;
        }
        emit pinVerified(id, reply.argumentAt<0>(), int(reply.argumentAt<1>()), int(reply.argumentAt<2>()), tryId);
    });
}

void DBusProfilesBackend::createGuest()
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("CreateGuest"));
    auto *watcher = new QDBusPendingCallWatcher(m_bus.asyncCall(msg), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this](QDBusPendingCallWatcher *w) {
        w->deleteLater();
        QDBusPendingReply<QString, QString, uint> reply = *w;   // status, id, number
        if (!reply.isValid()) {
            emit guestCreated(QStringLiteral("failed"), {}, 0);
            return;
        }
        // The guest list refreshes via ProfilesChanged.
        emit guestCreated(reply.argumentAt<0>(), reply.argumentAt<1>(), int(reply.argumentAt<2>()));
    });
}

void DBusProfilesBackend::removeGuest(const QString &id)
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("RemoveGuest"));
    msg << id;
    auto *watcher = new QDBusPendingCallWatcher(m_bus.asyncCall(msg), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, id](QDBusPendingCallWatcher *w) {
        w->deleteLater();
        QDBusPendingReply<QString> reply = *w;   // status
        emit guestRemoved(id, reply.isValid() ? reply.argumentAt<0>() : QStringLiteral("failed"));
    });
}

void DBusProfilesBackend::onProfilesChanged()
{
    refresh();
}

void DBusProfilesBackend::onPropertiesChanged(const QString &interface, const QVariantMap &changed,
                                              const QStringList &invalidated)
{
    if (interface != Interface)
        return;
    if (changed.contains(QStringLiteral("ActiveProfile")))
        emit activeChanged(changed.value(QStringLiteral("ActiveProfile")).toString());
    else if (invalidated.contains(QStringLiteral("ActiveProfile")))
        fetchActive();
}
