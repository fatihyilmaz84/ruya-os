#pragma once

#include "RequestSequence.h"

#include <QObject>
#include <QString>
#include <QVariantList>
#include <QVariantMap>

// Transport behind the Input QML singleton (RUY-409): org.ruyaos.Input1 of ruya-inputd over D-Bus,
// or an in-memory mock: the routing (SetRoute, 06 §5.1-5.2, RUY-409), the devices, their
// capabilities and the button test (RUY-39 / T-368), the controller profiles (RUY-42 / T-369), the
// players' seats (RUY-121, ADR-017), who drives the UI (SetNavigator, ForeignInput: RUY-38, 06
// §11.3); ownership modes follow with their task (T-371).
class InputBackend : public QObject
{
    Q_OBJECT

public:
    using QObject::QObject;

    virtual bool isMock() const = 0;
    // Whether org.ruyaos.Input1 has an owner now (RUY-410): the emergency pad reader starts when it
    // has had none for 3 s (06 section 8). True until the first answer, so a slow bus start-up
    // does not read as a dead service.
    bool serviceOwned() const { return m_serviceOwned; }
    // Input1.SetRoute(route, instance, app_id, profile, pads); the answer arrives as routeFinished.
    virtual void setRoute(const QString &route, const QString &instance, const QString &appId, const QString &item,
                          const QString &profile, const QString &pads) = 0;
    // Input1.PreparePads(app_id, profile, pads) (RUY-837): the pads of a game about to start; the answer
    // arrives as preparePadsFinished with the same call number (the service answers once
    // the pads are ready; LaunchPads.qml bounds the wait).
    virtual void preparePads(int call, const QString &appId, const QString &item, const QString &profile, const QString &pads) = 0;
    // Input1.ListDevices; the answer arrives as devicesListed (the newest request only).
    virtual void refreshDevices() = 0;
    // Input1.GetCapabilities(device_id); the answer arrives as capabilitiesFinished.
    virtual void getCapabilities(const QString &deviceId) = 0;
    // Input1.StartTest / StopTest; StartTest's answer arrives as testStartFinished.
    virtual void startTest(const QString &deviceId, bool holdLeftStick) = 0;
    virtual void stopTest(const QString &deviceId) = 0;
    // A controller profile member (InputProfileCalls.h; RUY-42) with its in-arguments by the XML's
    // names. The answer arrives as profileReply with the same token and the out-arguments by name
    // (status "failed", the others empty, when the call itself failed).
    virtual void callProfile(quint64 token, const QString &method, const QVariantMap &args) = 0;
    // Reads the ConfirmButton property (06 section 11.2: the active controller's mode for the
    // signed-in profile, RUY-603); the answer arrives as confirmButtonRead.
    virtual void readConfirmButton() = 0;
    // Input1.GetConfirmButtons(profile) (RUY-603: the profile's choice per controller); the answer
    // arrives as confirmButtonsRead (the newest request only).
    virtual void readConfirmButtons(const QString &profile) = 0;
    // Input1.JoinPlayer(device_id, profile) (RUY-121); the answer arrives as joinFinished (status
    // "failed" and slot 0 when the call itself failed).
    virtual void joinPlayer(const QString &deviceId, const QString &profile) = 0;
    // Input1.LeavePlayer(slot); the answer arrives as leaveFinished.
    virtual void leavePlayer(uint slot) = 0;
    // Input1.ListPlayers; the answer arrives as playersListed (the newest outcome only: a
    // PlayersChanged that arrived meanwhile wins over an older answer).
    virtual void refreshPlayers() = 0;
    // Input1.SetNavigator(device_id) (RUY-38): only that pad navigates the shell until "" clears it;
    // the answer arrives as navigatorFinished ("failed" when the call itself failed).
    virtual void setNavigator(const QString &deviceId) = 0;

signals:
    // The newest SetRoute's answer: a status string of api/dbus/org.ruyaos.Input1.xml, or "failed"
    // when the call itself failed (no service, a D-Bus error). Older answers are dropped.
    void routeFinished(const QString &status);
    // PreparePads answered: a status of the XML, or "failed" when the call itself failed.
    void preparePadsFinished(int call, const QString &status);
    // org.ruyaos.Input1 has a (new) owner: a restarted service starts in the route "shell", so the
    // shell sends its route again.
    void serviceAppeared();
    // The name gained or lost its owner.
    void serviceOwnedChanged(bool owned);
    // ListDevices answered (ok) or failed: the device records as maps with the contract's keys
    // (id, instance, name, family, connection, battery, charging, slot, profile, routed).
    void devicesListed(bool ok, const QVariantList &devices);
    // DeviceAdded, DeviceChanged or DeviceRemoved: the list is out of date.
    void devicesChanged();
    // GetCapabilities: maps { name, hardware, driver, available, output }, in descriptor order;
    // status "failed" when the call itself failed.
    void capabilitiesFinished(const QString &deviceId, const QString &status, const QVariantList &capabilities);
    void testStartFinished(const QString &deviceId, const QString &status);
    void testInput(const QString &deviceId, const QString &input, int value, const QString &source);
    void testEnded(const QString &deviceId, const QString &reason);
    void profileReply(quint64 token, const QString &method, const QVariantMap &args, const QVariantMap &reply);
    // The ConfirmButton property answered: mode "family" | "south" | "east", ok false when the call
    // failed (no service).
    void confirmButtonRead(bool ok, const QString &mode);
    // The property changed (a profile switch, another active pad or SetConfirmButton): read it again.
    void confirmButtonChanged();
    // GetConfirmButtons answered: status "ok" (buttons: device id -> "south" | "east"), else a
    // status of the XML or "failed" (buttons empty).
    void confirmButtonsRead(const QString &profile, const QString &status, const QVariantMap &buttons);
    // ActiveInputChanged(device_id, family): the last press came from that device.
    void activeInputChanged(const QString &deviceId, const QString &family);
    // UserActive: a pad is being played in the app in front (RUY-588; at most every 30 s, no content).
    void userActive();
    // ProfilesChanged: the controller profiles of that console profile changed.
    void profilesChanged(const QString &profile);
    // The answers of JoinPlayer and LeavePlayer: a status of the XML, or "failed" when the call
    // itself failed; slot is the seat taken (0 unless "ok").
    void joinFinished(const QString &deviceId, const QString &profile, const QString &status, uint slot);
    void leaveFinished(uint slot, const QString &status);
    // ListPlayers answered (ok) or failed, or PlayersChanged carried the list (ok): player records as
    // maps with the XML's keys (slot, profile, device_id, held, held_secs), by slot.
    void playersListed(bool ok, const QVariantList &players);
    // SetNavigator answered: a status of the XML ("ok", "not-allowed", "unknown-device") or "failed".
    void navigatorFinished(const QString &deviceId, const QString &status);
    // ForeignInput(device_id, kind): a pad that does not navigate asked for something while a
    // profile is signed in: "press", "guide" or "player-guide" (06 §11.3).
    void foreignInput(const QString &deviceId, const QString &kind);

protected:
    void setServiceOwned(bool owned)
    {
        if (owned == m_serviceOwned)
            return;
        m_serviceOwned = owned;
        emit serviceOwnedChanged(owned);
    }

    // Replies can arrive out of order: number each SetRoute when it is sent, report only the newest
    // outcome so far (RequestSequence.h, T-181; a failure counts, T-191).
    quint64 beginRoute() { return m_seq.begin(); }
    void deliverRoute(quint64 request, const QString &status)
    {
        if (m_seq.accept(request))
            emit routeFinished(status);
    }
    quint64 beginDevicesRequest() { return m_devicesSeq.begin(); }
    void deliverDevices(quint64 request, bool ok, const QVariantList &devices)
    {
        if (m_devicesSeq.accept(request))
            emit devicesListed(ok, devices);
    }

    quint64 beginConfirmsRequest() { return m_confirmsSeq.begin(); }
    void deliverConfirms(quint64 request, const QString &profile, const QString &status, const QVariantMap &buttons)
    {
        if (m_confirmsSeq.accept(request))
            emit confirmButtonsRead(profile, status, buttons);
    }

    quint64 beginPlayersRequest() { return m_playersSeq.begin(); }
    void deliverPlayers(quint64 request, bool ok, const QVariantList &players)
    {
        if (m_playersSeq.accept(request))
            emit playersListed(ok, players);
    }
    // PlayersChanged carries the whole list and is newer than every ListPlayers answer still on its
    // way, so it takes a number of its own.
    void deliverPlayersSignal(const QVariantList &players) { deliverPlayers(m_playersSeq.begin(), true, players); }

private:
    RequestSequence m_seq;
    RequestSequence m_playersSeq;
    RequestSequence m_devicesSeq;
    RequestSequence m_confirmsSeq;
    bool m_serviceOwned = true;
};
