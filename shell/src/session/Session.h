#pragma once

#include "SessionBackend.h"

#include <QObject>
#include <QQmlEngine>
#include <QVariantList>
#include <QVariantMap>

#include <memory>

// QML face of org.ruyaos.Session1: launch an installed app as a profile, stop it, and the list
// of what runs. Backend: RUYA_SERVICES picks it (ServicesChoice.h).
//
// Running records are plain objects: { instance, appId, item, parent, profile, started, state, frozen,
// frozenBy }. `frozen` and `frozenBy` ("pause" | "profile" | "sleep", "" while not frozen; ADR-051) follow
// FrozenChanged together and `state` becomes "stopping" on AppStopping, all in place. A ListRunning reply
// replaces the whole list, but not what those two signals said after it was asked for (SessionBackend.h).
// `item` is the Library1 item id ("flatpak:<appId>", or "steam:<appid>" for a Steam game) and `parent`
// the instance of the Steam instance a game runs under ("" for every other record), ADR-041.
class Session : public SessionSignals
{
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON

    Q_PROPERTY(QVariantList running READ running NOTIFY runningChanged)
    // Whether `running` is what the service says: true when the newest read of the list was answered; false before the
    // first answer, while a read is open, after a failed one and when the service is lost (`running` keeps its records).
    Q_PROPERTY(bool known READ isKnown NOTIFY knownChanged)
    // `known` is false only because the shell reads a known list again after an app started or exited: the answer is on
    // its way, and a surface need not say that it does not know. False again when that read ends: with its answer, or with
    // its failure, also when another one was sent meanwhile (a service that hangs: the D-Bus call's own timeout, 25 s), and
    // from a refresh() on.
    Q_PROPERTY(bool catchingUp READ isCatchingUp NOTIFY knownChanged)
    Q_PROPERTY(bool mock READ isMock CONSTANT)

public:
    explicit Session(std::unique_ptr<SessionBackend> backend, QObject *parent = nullptr);
    ~Session() override;

    static Session *create(QQmlEngine *qmlEngine, QJSEngine *jsEngine);

    QVariantList running() const { return m_running; }
    bool isKnown() const { return m_known; }
    bool isCatchingUp() const { return m_catchingUp; }
    bool isMock() const { return m_backend->isMock(); }

    // Reads the running list again (ListRunning); `known` says when it is answered.
    Q_INVOKABLE void refresh();

    // Results arrive with launchFinished / stopFinished; the app itself with appStarted.
    Q_INVOKABLE void launch(const QString &appId, const QString &profile);
    // A Library1 item (ADR-041): "flatpak:<id>" is launch(id); the answer comes with launchItemFinished.
    // The mock answers a "rom:" item from the mock Library's PlayWith (Library.setPlayWith is the choice, RUY-1683).
    Q_INVOKABLE void launchItem(const QString &item, const QString &profile);
    Q_INVOKABLE void stop(const QString &instance);
    // Force quit (RUY-736, the closing screen): ends the whole run at once. The answer comes with
    // killFinished, the end with appExited (reason "killed").
    Q_INVOKABLE void kill(const QString &instance);
    // The Ruya Hub pauses the game (T-457): results with freezeFinished / thawFinished, the record's
    // `frozen` follows frozenChanged.
    Q_INVOKABLE void freeze(const QString &instance);
    Q_INVOKABLE void thaw(const QString &instance);
    // The running instance the process `pid` belongs to (T-459, the client of a window): the answer
    // comes with instanceOfPidFinished.
    Q_INVOKABLE void instanceOfPid(int pid);
    // The running record of an app for a profile, or an empty object.
    Q_INVOKABLE QVariantMap instanceOf(const QString &appId, const QString &profile) const;

    // Tests only, and only with the mock backend (otherwise a no-op).
    Q_INVOKABLE void mockReset();
    // Freeze answers "failed" from now on (T-457).
    Q_INVOKABLE void mockFailFreeze(bool fail);
    // Thaw answers "failed" from now on and changes nothing (T-457).
    Q_INVOKABLE void mockFailThaw(bool fail);
    // InstanceOfPid answers after `ms` from now on (0 again after mockReset), T-459. Negative: it answers when this is called
    // again, for a test that does something before the answer.
    Q_INVOKABLE void mockDelayPidAnswers(int ms);
    // Stop ends the app after `ms` from now on (a negative number: the default, 0 again after mockReset), T-458.
    Q_INVOKABLE void mockStopDelay(int ms);
    // Stop reports AppExited "killed" but leaves the record listed, from now on (T-458); so does Kill.
    Q_INVOKABLE void mockStubbornStop(bool stubborn);
    // A game that does not close (RUY-736): Stop never ends it by itself, only Kill or the service's
    // backstop (30 s after the Stop, AppExited "killed"), from now on (false again after mockReset).
    Q_INVOKABLE void mockIgnoreStop(bool ignore);
    // Kill answers `status` and does nothing (RUY-736); "" is the normal answer again (and after mockReset).
    Q_INVOKABLE void mockKillAnswer(const QString &status);
    // Stop answers `status` and does nothing (a refused Stop, RUY-1238); "" is the normal answer again (and
    // after mockReset).
    Q_INVOKABLE void mockStopAnswer(const QString &status);
    // The process id the mock gives a launched instance's window client (0 when unknown), T-459.
    Q_INVOKABLE int mockPidOf(const QString &instance) const;
    // A Steam game starts under the running instance `parentInstance` (ADR-041, for B6's tests): a child
    // record with `item` and `parent`, and AppStarted with the parent's app id. Returns the child's instance,
    // "" when the parent is not running or `item` is not "steam:<digits>".
    Q_INVOKABLE QString mockStartChild(const QString &parentInstance, const QString &item);
    // The game ends by itself: AppExited "quit" for the child, with the parent's app id.
    Q_INVOKABLE void mockEndChild(const QString &instance);
    // A running app (a frozen one too) is killed from outside, a SIGKILL or the OOM killer (ADR-052): its
    // children end "quit", then AppExited "killed" (137), with no FrozenChanged before it.
    Q_INVOKABLE void mockEndFromOutside(const QString &instance);
    // A .play's launcher could not start its game (ADR-060): LaunchFailed(instance, its app id, code), then
    // AppExited "launch-failed" (-1), as ruya-session sends them back to back. Any code is passed on as given
    // (an unknown one included, which the shell treats as none); an instance that is not listed gets nothing.
    Q_INVOKABLE void mockLaunchFailed(const QString &instance, const QString &code);
    // A Steam game LaunchItem starts from now on is "launch-failed" after `ms` without its scope
    // (ruya-session's 120 s, again after mockReset), RUY-1067.
    Q_INVOKABLE void mockChildLaunchWait(int ms);
    // The system goes down (ruya-session's StopAll, RUY-888), replayed in the service's order (RUY-1235):
    // AppStopping for every run (children first), then the FrozenChanged(false) of each frozen one's thaw;
    // each run ends later with AppExited, as a Stop of it would (mockStopDelay, mockIgnoreStop).
    Q_INVOKABLE void mockStopAll();
    // A ListRunning reply computed now reaches this client after `ms` (RUY-1238): the race of a reply that
    // crosses a stop or a freeze.
    Q_INVOKABLE void mockListRunningLate(int ms);
    // Every ListRunning from now on fails after `ms` (a service that hangs, or refuses at once with 0); a negative number:
    // it answers again (also after mockReset).
    Q_INVOKABLE void mockListRunningTimesOut(int ms);
    // The service's name goes (its apps run on) and comes back.
    Q_INVOKABLE void mockServiceLost();
    Q_INVOKABLE void mockServiceRegained();
    // logind's PrepareForSleep(true) as ruya-session follows it (ADR-051): every running app is frozen
    // ("freeze <instance>", FrozenChanged(instance, true, "sleep")); Thaw, Launch and LaunchItem answer
    // "sleeping" until mockWake (PrepareForSleep(false)), which thaws nothing. mockReset wakes it too.
    Q_INVOKABLE void mockSleep();
    Q_INVOKABLE void mockWake();
    // "freeze <instance>", "thaw <instance>", "stop <instance>", "kill <instance>", "forward steam:<appid>"
    // (a Steam game handed to the running Steam) and "grant <entry-id> <appId> <instance>" (the launch
    // record's GrantLaunch once a ROM's app runs, RUY-1455) in the order they were asked.
    Q_INVOKABLE QStringList mockCalls() const;

signals:
    // The Session1 signals (launchFinished ... appExited) are SessionSignals', declared once for the backend
    // and this facade (RUY-1242).
    void runningChanged();
    // `known` or `catchingUp` changed.
    void knownChanged();

private:
    // Sets `values` (key: value) of the running record of `instance` in place, all at once (one
    // runningChanged when any changed).
    void setRecordValues(const QString &instance, const QVariantMap &values);

    // Reads the list again after an app started or exited (`catchingUp`).
    void catchUp();
    void syncKnown();

    std::unique_ptr<SessionBackend> m_backend;
    QVariantList m_running;
    bool m_known = false;
    bool m_catchingUp = false;
    bool m_followUp = false; // the open read is a catchUp() after a known list
};
