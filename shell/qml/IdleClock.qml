pragma Singleton
import QtQuick
import RuyaShell

// The console's one idle clock and the power-saving timeline (T-202, 01 §2.2, 02 "Power saving").
//
// The shell is the compositor, so every key, button and pointer event of every app passes it
// (`KeyRouter.activity` -> `noteInput()`). From that one stamp come
//   - `idleSeconds`: time since the last input. What the update service's report, the controller
//     idle rule and the play ledger are based on.
//   - `quietSeconds`: the same, but time during which something holds the console awake (an
//     `IdleInhibit` reason: an app's Wayland idle-inhibitor, a job of the Store,
//     of a `.play` package or of a ROM import, an update being fetched, audio playing) counts as
//     activity. The countdown of the stages below runs on this one, so "nothing idles while
//     something is going on" is a single rule. One exception (RUY-562): audio holds "screen off" and
//     "sleep" but not the saver, which runs on its own countdown (`lastSaverBusyMs`) that every
//     holder but audio keeps at zero.
//   - `stage`: "active" -> "saver" -> "off" -> "sleep", entered when `quietSeconds` reaches the
//     times of DeviceSettings (Off/never = 0 skips a stage). A stage is only ever left by input
//     (`noteInput()`), or by the machine having been asleep (a resume).
//
// Time is read from a monotonic clock (`MonotonicClock`, T-293), never from the wall clock: NTP, a
// time zone or a date set by hand moves nothing here. A resume from suspend is told by the time the
// machine has slept (`slept()`), because the monotonic clock stops while it sleeps.
//
// Every time is derived in one place (`secs()`), divided by `IdleInhibit.timeDivisor`
// (RUYA_IDLE_DIVISOR, for the VM and the Dell). Tests replace `now` with a fake clock and call
// `evaluate()`; nothing in here sleeps or polls faster than it must: one timer, set to the next
// deadline, stopped while the console is held awake and while the screen is off.
QtObject {
    id: clock

    // ---- test hooks and inputs ----
    // The clock in ms: monotonic, not the wall clock. Replaced in tests.
    property var now: () => MonotonicClock.ms()
    // Total ms the machine has been suspended since boot (a resume makes it jump). Replaced in tests.
    property var slept: () => MonotonicClock.sleptMs()
    // Whether `slept()` can be told here (Linux): then only its jump is a sleep for `resumed()`, and a
    // gap without it (a stalled shell) is not. Replaced in tests.
    property var sleptKnown: () => MonotonicClock.sleptKnown()
    // The time of day in ms since the epoch, for the screen saver's clock only. Replaced in tests.
    property var wallNow: () => Date.now()
    // Where the saver's two journal lines go (RUY-563); tests replace it to read them.
    property var log: text => console.info(text)
    // Input within this long after the screen came back from off only wakes: the TV is still
    // re-syncing and a press then is as likely a bounce as a command. To be tuned on the Dell.
    readonly property int wakeGapMs: 1000
    // An app has the screen (set by Shell): the idle-controller rule never switches pads off then,
    // because the shell does not see every button a game uses.
    property bool appOpen: false

    // ---- the timeline, in seconds (0 = this step is off) ----
    function secs(minutes) {
        return minutes > 0 ? Math.max(1, Math.round(minutes * 60 / IdleInhibit.timeDivisor)) : 0
    }
    readonly property int saverAfter: secs(DeviceSettings.saverMinutes)
    readonly property int offAfter: secs(DeviceSettings.screenOffMinutes)
    // Only offered where suspend works (Power.sleepAllowed); otherwise the step does not exist.
    readonly property int sleepAfter: Power.sleepAllowed ? secs(DeviceSettings.sleepMinutes) : 0
    readonly property int padAfter: secs(DeviceSettings.padIdleMinutes)
    // The timer never sleeps longer than this (a minute; shorter with the debug divisor), so that
    // two looks at the clock further apart than `gapMs` mean the machine was asleep. The limit is
    // not below 5 s however short the divisor makes the minute: a slow VM must not read lag as sleep.
    readonly property int heartbeatMs: Math.min(60000, Math.max(1000, Math.round(60000 / IdleInhibit.timeDivisor)))
    readonly property int gapMs: Math.max(5000, Math.round(90000 / IdleInhibit.timeDivisor))

    // ---- state ----
    property double lastInputMs: now()
    property double lastBusyMs: lastInputMs
    // The same, for the holders that also hold the saver (everything but audio, RUY-562).
    property double lastSaverBusyMs: lastInputMs
    property double lastEvalMs: lastInputMs
    property double lastSleptMs: slept()
    // Until when (`now()` ms) input is swallowed after waking from the dark screen or from sleep.
    property double wakeGuardUntilMs: 0
    property bool wakeGuard: false
    property double lastPadReportMs: 0
    property bool padReported: false
    property int idleSeconds: 0
    property int quietSeconds: 0
    property string stage: "active"        // "active" | "saver" | "off" | "sleep"
    readonly property bool covered: stage !== "active"
    // What KeyRouter eats: the saver and the dark screen (the first input only wakes), and the
    // `wakeGapMs` after the screen came back.
    readonly property bool swallowInput: covered || wakeGuard
    readonly property bool held: IdleInhibit.held
    // Held by something that also stops the saver. Audio holds only screen-off and sleep (RUY-562:
    // the saver may start over music; the TV is the speaker, so the display stays on and the
    // console awake). Every other reason holds all three steps.
    readonly property bool saverHeld: IdleInhibit.reasons.some(r => r !== "audio")
    // Why the console is held awake right now, for the Power saving pane ("" when it is not).
    readonly property string heldBy: IdleInhibit.reasons.join(", ")

    // The saver (or a deeper stage) just began; input ended it; the console is about to suspend.
    signal saverStarted()
    signal displayOffStarted()
    signal sleepRequested()
    signal woke()
    // The machine was asleep and runs again (the resume below, whichever stage it slept in; also a
    // sleep from the Guide menu, which leaves the stage "active" and so emits no `woke()`). Only a real
    // sleep: the jump of `slept()`; a clock gap alone counts only where `slept()` cannot be told, so a
    // stalled shell never opens a modal over a game (lead, RUY-707 round 2). Not the saver or the dark
    // screen ending. The Shell opens "Who's playing?" in wake mode on it (RUY-707).
    signal resumed()
    // Every input, for the receivers that act on it themselves (the update report, toasts, the
    // presence report); they no longer keep a clock of their own.
    signal inputNoted()

    function rank(name) {
        return name === "sleep" ? 3 : name === "off" ? 2 : name === "saver" ? 1 : 0
    }

    // `quiet`: seconds without input or any holder; `saverQuiet`: the same for the holders that
    // hold the saver (all but audio).
    function stageFor(quiet, saverQuiet) {
        if (sleepAfter > 0 && quiet >= sleepAfter)
            return "sleep"
        if (offAfter > 0 && quiet >= offAfter)
            return "off"
        if (saverAfter > 0 && saverQuiet >= saverAfter)
            return "saver"
        return "active"
    }

    // Input of any kind (a key, a button, the pointer, the Guide button). The first one after the
    // saver or the dark screen only wakes: KeyRouter has already eaten it (`swallowInput`).
    function noteInput(reason) {
        lastInputMs = now()
        lastEvalMs = lastInputMs
        if (padReported) {
            padReported = false
            Bluetooth.reportIdle(0, padAfter, false)
        }
        if (stage !== "active")
            wake(typeof reason === "string" ? reason : "input")
        idleSeconds = 0
        quietSeconds = 0
        inputNoted()
        schedule()
    }

    function wake(reason) {
        const was = stage
        stage = "active"
        log("ruya-shell: screen saver off (" + reason + ", was " + was + ")")
        if (was === "off" || was === "sleep") {
            ScreenPower.setOn(true)
            wakeGuardUntilMs = now() + wakeGapMs
            wakeGuard = true
            guardTimer.interval = wakeGapMs + 50     // a timer may fire a hair early; evaluate() compares times
            guardTimer.restart()
        }
        woke()
    }

    // The time since the last input or the last time something held the console awake, now.
    // (UsagePresence asks this every few seconds.)
    function sample() {
        evaluate()
        return quietSeconds
    }

    function evaluate() {
        const t = now()
        // The machine was suspended (by this clock's sleep step, or from the Guide menu) and
        // something woke it that was not a key the shell saw (the power button). Waking up is
        // activity, in every stage: without this the first look after a long sleep would read the
        // time asleep as idle time, go straight to the dark screen and suspend again. The
        // monotonic clock stops while suspended, so the sleeping is read from `slept()`; a clock
        // that does count the sleep shows as a gap above `gapMs` (the timer never waits longer
        // than `heartbeatMs`). The wall clock is not consulted: changing it is not a resume.
        const sleptNow = slept()
        const resumed = sleptNow - lastSleptMs > 1000
        lastSleptMs = sleptNow
        if (resumed || t - lastEvalMs > gapMs) {
            noteInput("resume")
            // After the wake: the stage is "active" again, nothing covers the UI.
            if (resumed || !sleptKnown())
                clock.resumed()
            return
        }
        if (wakeGuard && t >= wakeGuardUntilMs)
            wakeGuard = false
        lastEvalMs = t
        if (held)
            lastBusyMs = t
        if (saverHeld)
            lastSaverBusyMs = t
        idleSeconds = Math.max(0, Math.floor((t - lastInputMs) / 1000))
        quietSeconds = Math.max(0, Math.floor((t - Math.max(lastInputMs, lastBusyMs)) / 1000))
        const saverQuiet = Math.max(0, Math.floor((t - Math.max(lastInputMs, lastSaverBusyMs)) / 1000))

        const target = stageFor(quietSeconds, saverQuiet)
        if (rank(target) > rank(stage))
            enter(target)

        // The idle controllers: the service decides, it needs to hear from us while the console is
        // idle (every minute) and when it stops being idle (noteInput).
        if (padAfter > 0 && idleSeconds >= padAfter
                && t - lastPadReportMs >= Math.max(1000, 60000 / IdleInhibit.timeDivisor)) {
            lastPadReportMs = t
            padReported = true
            Bluetooth.reportIdle(idleSeconds, padAfter, appOpen || held)
        }
        schedule()
    }

    function enter(target) {
        if (stage === "active") {
            saverStarted()          // the first step away from active, whichever stage it lands on
            log("ruya-shell: screen saver on (idle " + idleSeconds + " s, stage " + target + ")")
        }
        const from = stage
        stage = target
        if (target === "off" || target === "sleep") {
            if (rank(from) < 2) {
                ScreenPower.setOn(false)
                displayOffStarted()
            }
        }
        if (target === "sleep") {
            sleepRequested()
            Power.suspend()
        }
    }

    // Tests only: back to "just had input" at the current time.
    function reset() {
        IdleInhibit.releaseAll()
        stage = "active"
        lastInputMs = now()
        lastBusyMs = lastInputMs
        lastSaverBusyMs = lastInputMs
        lastEvalMs = lastInputMs
        lastSleptMs = slept()
        wakeGuard = false
        guardTimer.stop()
        lastPadReportMs = 0
        padReported = false
        idleSeconds = 0
        quietSeconds = 0
        ScreenPower.setOn(true)
        evaluate()
    }

    // One timer, aimed at the next thing that can happen (and never further than a heartbeat).
    function schedule() {
        let next = -1
        const consider = ms => { if (next < 0 || ms < next) next = ms }
        const t = now()
        if (stage === "sleep") {
            consider(heartbeatMs)               // the resume check
        } else {
            if (!held) {
                const quiet = (t - Math.max(lastInputMs, lastBusyMs)) / 1000
                for (const at of [offAfter, sleepAfter]) {
                    if (at > 0 && at > quiet)
                        consider((at - quiet) * 1000)
                }
            }
            if (!saverHeld) {
                const saverQuiet = (t - Math.max(lastInputMs, lastSaverBusyMs)) / 1000
                if (saverAfter > 0 && saverAfter > saverQuiet)
                    consider((saverAfter - saverQuiet) * 1000)
            }
        }
        if (padAfter > 0 && stage !== "sleep") {
            const idle = (t - lastInputMs) / 1000
            if (idle < padAfter)
                consider((padAfter - idle) * 1000)
            else
                consider(Math.max(1000, 60000 / IdleInhibit.timeDivisor))
        }
        // Always one more look within a heartbeat, even while nothing is due or the console is held
        // awake: that look is what notices a sleep.
        if (next < 0 || next > heartbeatMs)
            next = heartbeatMs
        tick.interval = Math.min(heartbeatMs, Math.max(200, Math.ceil(next) + 50))
        tick.restart()
    }

    onHeldChanged: {
        // The countdown starts again from the moment the last holder lets go.
        lastBusyMs = now()
        evaluate()
    }
    onSaverHeldChanged: {
        lastSaverBusyMs = now()
        evaluate()
    }
    onSaverAfterChanged: evaluate()
    onOffAfterChanged: evaluate()
    onSleepAfterChanged: evaluate()
    onPadAfterChanged: {
        // Never (or a new time): the service forgets what it knew.
        if (padAfter === 0 && padReported) {
            padReported = false
            Bluetooth.reportIdle(0, 0, false)
        }
        evaluate()
    }

    // ---- what holds the console awake (other than apps' idle-inhibitors, which the compositor adds) ----
    function syncHolds() {
        IdleInhibit.setHeld("job", RunningWork.jobs.some(j => j.service !== "update"))
        IdleInhibit.setHeld("update", Update.state === "checking" || Update.state === "downloading")
        IdleInhibit.setHeld("audio", Audio.playing)
    }

    readonly property Connections workWatch: Connections {
        target: RunningWork
        function onJobsChanged() { clock.syncHolds() }
    }
    readonly property Connections updateWatch: Connections {
        target: Update
        function onStatusChanged() { clock.syncHolds() }
    }
    readonly property Connections audioWatch: Connections {
        target: Audio
        function onPlayingChanged() { clock.syncHolds() }
    }

    // A pad that connects (a button press on a bonded pad wakes it and connects it) is input.
    readonly property Connections padWatch: Connections {
        target: Bluetooth
        function onGamepadConnected() { clock.noteInput() }
    }

    // Pad input to the app in front (Input1.UserActive, RUY-588): in the `app` route it goes to the
    // game's virtual pad and KeyRouter sees none of it. It counts as input like a key, except while
    // the saver or the dark screen is up: then a pad press wakes through the navigation keys the
    // overlay route sends (KeyRouter eats the first), and a UserActive that arrived ahead of that key
    // would wake the screen and let the key through to the page under it.
    readonly property Connections userWatch: Connections {
        target: Input
        function onUserActive() { if (!clock.covered) clock.noteInput("pad") }
    }

    // A newly started app is activity (RUY-1013): a launch with no input (a script, the Companion, a
    // game another app starts, an auto-relaunch) must show the game, not run hidden under the saver.
    readonly property Connections sessionWatch: Connections {
        target: Session
        function onAppStarted() { clock.noteInput("app-started") }
    }

    // Ends the wake guard on time even when nothing else looks at the clock.
    readonly property Timer guardTimer: Timer {
        objectName: "idleWakeGuard"
        repeat: false
        onTriggered: clock.evaluate()
    }

    readonly property Timer tick: Timer {
        objectName: "idleTick"
        repeat: false
        onTriggered: clock.evaluate()
    }

    Component.onCompleted: {
        syncHolds()
        evaluate()
    }
}
