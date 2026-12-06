#pragma once

#include "DoorBackend.h"

#include <QDBusConnection>
#include <QDBusMessage>

// Client of one interface of org.ruyaos.Platform1 (api/dbus/org.ruyaos.Platform1.xml) on the system bus,
// the bus an app's sandbox talks to (its one permission, --system-talk-name=org.ruyaos.Platform1). A
// developer's session-bus mock is reached with DBUS_SYSTEM_BUS_ADDRESS=$DBUS_SESSION_BUS_ADDRESS
// (docs/developers/testing-and-debugging.md). Every call and signal is marshalled by the member table
// (Platform1Members.h): this class knows no member by name.
class DBusDoorBackend final : public DoorBackend
{
    Q_OBJECT

public:
    explicit DBusDoorBackend(const char *interface, QObject *parent = nullptr);

    bool isMock() const override { return false; }
    void call(int call, const ruya::platform1::Member &member, const QVariantList &args) override;

private slots:
    void onSignal(const QDBusMessage &message);

private:
    const char *m_interface;
    QDBusConnection m_bus;
};
