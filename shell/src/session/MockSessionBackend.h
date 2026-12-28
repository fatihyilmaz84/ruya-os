#pragma once

#include "LibraryBackend.h"
#include "SessionBackend.h"

#include <QDeadlineTimer>
#include <QHash>
#include <QStringList>

#include <functional>
#include <optional>

// In-memory sessions. An app id "org.example.*" is installed; "crashy" is too and exits with
// reason "crashed" shortly after it runs; "nolaunch" is installed but never runs (AppExited
// "launch-failed", exit code -1). Launch goes starting -> running after about 300 ms
// (10 ms with RUYA_MOCK_FAST=1); Stop exits with reason "quit" after about a third of that.
// One app id runs once per profile. The profile check is injected (the Session facade passes
// the mock Profiles list); without one every profile is known.
//
// Freeze/Thaw (T-457) follow ruya-session: only a running app of the signed-in profile (the injected
// ActiveProfile; without one there is no check), a second freeze is "ok" and changes nothing, a stop
// thaws a frozen app first. setFailFreeze / setFailThaw make Freeze / Thaw answer "failed". Every freeze, thaw and stop
// that reaches an app is logged in calls().
//
// A profile that leaves (T-165) has its apps frozen, as ruya-session does on Profiles1's ActiveProfile: the
// facade calls activeProfileChanged() on every change of Profiles.activeProfile, and every running app of the
// profile that was signed in before is frozen (logged "freeze <instance>", FrozenChanged follows; no
// freezeFinished, nobody called Freeze). An app frozen already is not asked again; with setFailFreeze the
// freeze fails and the app keeps running. Nothing is thawed at a sign-in: the shell's HubPause sweep does that.
// Every record carries `frozenBy` as ruya-session's `frozen_by` (ADR-051): "pause" (Freeze), "profile" (a
// profile that left) or "sleep" (sleep()), "" while not frozen; FrozenChanged carries it too.
//
// Stop (T-458): the app exits after a third of the start time unless setStopDelay says otherwise;
// setStubbornStop makes it report AppExited "killed" after that delay while the record stays listed.
// setIgnoreStop (RUY-736) is a game that does not close: Stop leaves it running ("stopping") until Kill or
// the backstop (BackstopMs after the Stop, as ruya-session's STOP_GRACE) ends it with AppExited "killed".
// Kill (RUY-736) follows ruya-session: "unknown-instance" for an unknown or empty name, "not-allowed" for
// another profile's app (the injected ActiveProfile), else "ok" and AppExited "killed" at once (with
// setStubbornStop the record stays listed); a frozen app is not thawed first. setKillAnswer makes it
// answer a status and do nothing.
//
// InstanceOfPid (T-459): every launched instance has a made-up process id (pidOf, 4001 up), and
// only those name an instance; any other pid is "not-found", 0 or less "invalid".
//
// Items and children (ADR-041, RUY-1051): every launched record has item "flatpak:<appId>" and parent "".
// LaunchItem follows ruya-session: "flatpak:<id>" is Launch(id), anything but "steam:<digits>" or
// "rom:<entry-id>" "invalid".
// startChild is the seam for a Steam game's scope: a running child record under a running instance (item
// "steam:<appid>", parent that instance, the parent's app id and profile), announced with AppStarted;
// endChild ends it with AppExited "quit". Stop and Kill on a parent end its children first ("stop <child>"
// / "kill <child>" logged before the parent's; a frozen child is thawed first, "thaw <child>"). Freeze and Thaw of a parent reach its running children
// first, as the service does (ADR-041 point 7, RUY-1054): "freeze <child>" / "thaw <child>" are logged
// before the parent's.
//
// LaunchItem of "steam:<digits>" (RUY-1067) mirrors ruya-session: a child of that item and profile in any
// state is "already-running" with its instance; else com.valvesoftware.Steam (installed here) is launched
// as Launch would, or, when it runs or starts, handed the game ("forward steam:<appid>" logged), and the
// answer names a new child that is "starting" until startChild(parent, item) gives it its scope (then
// "running", AppStarted). Without that it ends with AppExited "launch-failed" (-1) after the child launch
// wait (ChildLaunchWaitMs, setChildLaunchWait). Stop or Kill of a starting child logs nothing and ends it
// with "quit" / "killed" (-1); Stop or Kill of its parent ends it with "launch-failed".
//
// LaunchItem of "rom:<entry-id>" (RUY-1414, ADR-048 A13.3) follows ruya-session's rom_play: it asks the injected
// RomResolver, Library1 PlayWith(profile, item) (the facade passes the mock Library's answer, RUY-1683), and
// launches only a choice the player stored (origin "item_all", "item", "system_all" or "system"). Library1's
// "no_app", the single installed candidate ("only") and an empty origin are "no-app" with nothing granted or
// started; its "unknown" or "invalid" is "invalid"; "failed", any other status or origin, or no resolver is
// "failed". With a choice the app is launched as Launch would (its statuses: "already-running" when it runs for
// the profile, whatever it plays), the record's item is the ROM, and "grant <entry-id> <appId> <instance>" is
// logged once the record exists (the launch record of Platform1's GrantLaunch, which ruya-session sends after it
// identified the run's scope, RUY-1455). A malformed ROM id or an empty profile is "invalid" without asking.
//
// AppStopping (RUY-1235) follows ruya-session: every record that becomes "stopping" (Stop, Kill, stopAll,
// a parent's Stop or Kill, a starting child ended) announces it once, children before their parent, and
// a stop sends every AppStopping before the FrozenChanged(false) of its thaws; every AppExited comes after.
// stopAll replays the system going down: a Stop of every run in one go.
class MockSessionBackend final : public SessionBackend
{
    Q_OBJECT

public:
    using ProfileCheck = std::function<bool(const QString &)>;
    using ActiveProfile = std::function<std::optional<QString>()>;
    // Library1 PlayWith(profile, item) as ruya-session asks it; nullopt: no answer.
    using RomResolver = std::function<std::optional<PlayWithAnswer>(const QString &profile, const QString &item)>;
    explicit MockSessionBackend(ProfileCheck knownProfile = {}, ActiveProfile activeProfile = {},
                                RomResolver romResolver = {}, QObject *parent = nullptr);

    bool isMock() const override { return true; }
    void refresh() override;
    void launch(const QString &appId, const QString &profile) override;
    void launchItem(const QString &item, const QString &profile) override;
    void stop(const QString &instance) override;
    void kill(const QString &instance) override;
    void freeze(const QString &instance) override;
    void thaw(const QString &instance) override;
    void instanceOfPid(int pid) override;

    void reset();
    // The system goes down (ruya-session's StopAll): every run is stopped as Stop would, in one go.
    void stopAll();
    // A ListRunning reply of the list as it is now, delivered after `ms` (a reply that crosses a later stop).
    void listRunningLate(int ms);
    // refresh() fails after `ms` instead of being answered (negative: it is answered).
    void setListTimeout(int ms) { m_listTimeoutMs = ms; }
    // ruya-session's name goes (the apps run on) and comes back (the list is read again).
    void loseService() { loseListing(); }
    void regainService() { refresh(); }
    // The signed-in profile changed (T-165): the apps of the one before are frozen.
    void activeProfileChanged();
    // logind's PrepareForSleep(true) / (false) as ruya-session follows them (ADR-051): sleep() freezes every
    // running record not frozen yet, children before their parent ("freeze <instance>", frozenBy "sleep";
    // setFailFreeze leaves them running), and until wake() Thaw, Launch and LaunchItem answer "sleeping"
    // and do nothing. wake() thaws nothing.
    void sleep();
    void wake();
    void setFailFreeze(bool fail) { m_failFreeze = fail; }
    void setFailThaw(bool fail) { m_failThaw = fail; }
    // InstanceOfPid answers after `ms` instead of at once (T-459); negative: held until the next call here, which gives the held ones.
    void setPidAnswerDelay(int ms);
    // Stop takes `ms` to end the app (negative: the default, a third of the start time), T-458.
    void setStopDelay(int ms) { m_stopDelayMs = ms; }
    // A stopped app is reported "killed" but stays in the running list (T-458).
    void setStubbornStop(bool stubborn) { m_stubbornStop = stubborn; }
    // Stop does not end the app; only Kill or the backstop does (RUY-736).
    void setIgnoreStop(bool ignore) { m_ignoreStop = ignore; }
    // Kill answers `status` and changes nothing ("": the normal answer), RUY-736.
    void setKillAnswer(const QString &status) { m_killAnswer = status; }
    // Stop answers `status` and changes nothing ("": the normal answer), RUY-1238.
    void setStopAnswer(const QString &status) { m_stopAnswer = status; }
    // ruya-session's STOP_GRACE: an ignored Stop is killed this long after it (RUY-736).
    static constexpr int BackstopMs = 30000;
    // ruya-session's CHILD_LAUNCH_WAIT: a Steam game without its scope this long is "launch-failed" (RUY-1067).
    static constexpr int ChildLaunchWaitMs = 120000;
    // ruya-session's LAUNCH_WAIT: a launch of an app whose stop has not ended waits this long for the end.
    static constexpr int LaunchWaitMs = 8000;
    // The wait of the Steam games LaunchItem starts from now on (ChildLaunchWaitMs again after reset).
    void setChildLaunchWait(int ms) { m_childWaitMs = ms; }
    QStringList calls() const { return m_calls; }
    // The pid of a launched instance's process (from 4001 up), 0 for an unknown instance.
    int pidOf(const QString &instance) const;
    // A Steam game `item` starts under the running instance `parentInstance`; its instance, or "" (ADR-041).
    QString startChild(const QString &parentInstance, const QString &item);
    // A child ends by itself (AppExited "quit"); nothing for any other instance.
    void endChild(const QString &instance);
    // A run (not a child) is killed from outside, frozen or not (ADR-052): its children end "quit", then the
    // run AppExited "killed" (137); no FrozenChanged comes before it and no call is logged.
    void endFromOutside(const QString &instance);
    // A .play's launcher could not start its game (ADR-060): LaunchFailed with `code`, then AppExited
    // "launch-failed" (-1) of the same instance, back to back; nothing for an instance that is not listed.
    void launchFailedWith(const QString &instance, const QString &code);

private:
    int indexOf(const QString &instance) const;
    // Launch's checks and start: the status, and the new instance on "ok". The record's item is `item`, or
    // the app's own "flatpak:<appId>" when it is empty; `granted` (a ROM entry id) is logged as the launch
    // record's GrantLaunch once the record exists.
    QString start(const QString &appId, const QString &profile, QString *instance, const QString &item = {},
                  const QString &granted = {});
    // Gives `answer` what `attempt` (a launch's checks and start) says, in a later turn; an attempt that found the
    // app's run stopping is made again until that run has ended or LaunchWaitMs have passed.
    using Attempt = std::function<QString(QString *instance)>;
    using Answer = std::function<void(const QString &status, const QString &instance)>;
    void launchWhenStopped(const Attempt &attempt, const Answer &answer, const QDeadlineTimer &until, int resets);
    // LaunchItem of a ROM (RUY-1414): the status, and the new instance on "ok".
    QString launchRom(const QString &item, const QString &profile, QString *instance);
    // LaunchItem of a Steam game: the status, and the child's instance on "ok" or "already-running".
    QString launchSteamGame(const QString &item, const QString &profile, QString *instance);
    // A Steam game `item` in the run of the record at `parentIndex` (its app id and profile), in `state`
    // ("starting": LaunchItem asked for it; "running": its scope is there). Returns its instance.
    QString addChild(int parentIndex, const QString &item, const QString &state);
    // Is the record at `index` a Steam game that waits for its scope (LaunchItem, RUY-1067)?
    bool awaitsScope(int index) const;
    // Stop or Kill of such a game: ended with `reason` and exit code -1, no call logged.
    void endStartingChild(int index, const QString &reason);
    // The instances of the children of `instance`, in the order they started (ADR-041).
    QStringList childrenOf(const QString &instance) const;
    // The record at `index` is "stopping" from now on; AppStopping follows when it was not before (RUY-1235).
    void enterStopping(int index);
    // Stop of each of `instances` and its children, signalled in ruya-session's order (RUY-1235).
    void stopRuns(const QStringList &instances);
    void setRunning(const QString &instance);
    void exitApp(const QString &instance, int code, const QString &reason);
    // The status of a freeze or thaw of `instance` before anything is done.
    QString freezable(const QString &instance) const;
    // Sets the record's `frozen`, and its `frozenBy` to `by` ("pause" | "profile" | "sleep"; "" when thawed),
    // with FrozenChanged; a record frozen already keeps its reason.
    void setFrozen(int index, bool frozen, const QString &by);
    // The Steam client itself, which runs on while its games are frozen (`freeze = never`, ADR-042).
    bool neverFrozen(int index) const;
    // Freezes (for "pause") or thaws the running children of `parentInstance`, each that changes logged
    // ("freeze <child>").
    void setChildrenFrozen(const QString &parentInstance, bool frozen);

    ProfileCheck m_knownProfile;
    ActiveProfile m_activeProfile;
    // The signed-in profile at the last activeProfileChanged() (or reset), "" when locked.
    QString m_lastActive;
    QStringList m_calls;
    bool m_failFreeze = false;
    bool m_failThaw = false;
    // Between sleep() and wake() (ADR-051).
    bool m_sleeping = false;
    QList<RunningApp> m_running;
    int m_next = 1;
    int m_startMs = 300;
    // Set by start() when the run that makes it "already-running" is stopping; reset() ends the waits.
    bool m_foundStopping = false;
    int m_resets = 0;
    int m_pidDelayMs = 0;
    struct PidAnswer { int pid; QString status; QString instance; };
    QList<PidAnswer> m_heldPidAnswers;
    int m_stopDelayMs = -1;
    int m_listTimeoutMs = -1;
    bool m_stubbornStop = false;
    bool m_ignoreStop = false;
    QString m_killAnswer;
    QString m_stopAnswer;
    int m_childWaitMs = ChildLaunchWaitMs;
    // The Steam games ended before their scope came, and the reason their AppExited will carry.
    QHash<QString, QString> m_endingAs;
    RomResolver m_romResolver;
};
