import QtQuick
import QtTest
import RuyaShell

// The Guide button's press, release and hold (RUY-2116, 02 §1.4b): the press pauses the game and opens nothing, the
// release opens or closes the Hub, Theme.guideHoldMs opens its power choices, and no other key reaches the game or the
// page meanwhile. Real keys: a press and its release go through the window, KeyRouter and the item with the focus.
// Player 1's Xbox pad signs in Ada (p2); keys stand for what ruya-inputd sends for it.
Item {
    id: host
    width: 1280
    height: 720

    readonly property string dualSense: "bluetooth-054c-0ce6-3f2a9c41d0b7"
    readonly property string xbox: "usb-045e-0b12-8e01c2d4a9f3"

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    // A window of a game that takes every key and writes it down.
    Component {
        id: appComponent
        Item {
            objectName: "standInApp"
            property string appId: "org.example.Racer"
            property string log: ""
            Keys.onPressed: event => { log += "+" + event.key + " "; event.accepted = true }
            Keys.onReleased: event => { log += "-" + event.key + " "; event.accepted = true }
        }
    }

    Component { id: holdComponent; GuideHold {} }

    SignalSpy { id: launchedSpy; target: Session; signalName: "launchFinished" }
    SignalSpy { id: openSpy; signalName: "openChanged" }
    SignalSpy { id: tappedSpy; signalName: "tapped" }
    SignalSpy { id: heldSpy; signalName: "held" }

    TestCase {
        id: tc
        name: "GuideHold"
        when: windowShown

        property Shell shell: null
        property bool guideIsDown: false

        function find(name) { return findChild(tc.shell, name) }
        function hub() { return find("systemPanel") }
        function hold() { return find("guideHold") }
        function hubReady() { return hub().open && find("systemActions").activeFocus }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.reducedMotion = false
            DeviceSettings.pauseGamesInHub = true
            Library.resetMockForTests("")
            Session.mockReset()
            Input.mockFail(false)
            Input.mockResetDevices()
            launchedSpy.clear()
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }

        function cleanup() {
            if (guideIsDown)
                guideUp()
            Session.mockFailFreeze(false)
            Session.mockIgnoreStop(false)
            DeviceSettings.pauseGamesInHub = true
            DeviceSettings.reducedMotion = false
            Thermal.mockReset()
            Input.mockResetDevices()
        }

        function guideDown() { guideIsDown = true; keyPress(Qt.Key_HomePage) }
        function guideUp() { guideIsDown = false; keyRelease(Qt.Key_HomePage) }

        function start() {
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            tryVerify(() => find("profileList").activeFocus, 2000, "the picker has the focus")
            tryVerify(() => Input.devices.length === 3, 2000, "the mock's three pads are listed")
            for (let i = 0; i < 3; ++i)
                Input.mockPadButton(host.xbox, "dpad_left")
            Input.mockPadButton(host.xbox, "dpad_right")
            Input.mockPadButton(host.xbox, "south")             // Ada has no PIN
            tryCompare(Profiles, "activeProfile", "p2")
            tryVerify(() => Input.players.length === 1 && Input.players[0].device_id === host.xbox, 2000, "player 1's pad")
            tryVerify(() => Library.available)
            tryVerify(() => find("homePlay").activeFocus, 2000, "Play takes the focus")
            openSpy.target = hub()
            openSpy.clear()
        }

        function recordOf(instance) { return Session.running.find(r => r.instance === instance) }
        function frozen(run) { return recordOf(run.instance).frozen === true }

        // Launches `appId` through Play's path; returns its instance once it runs, its window not yet there.
        function launch(appId) {
            const n = launchedSpy.count
            tc.shell.launchApp(appId, appId, "")
            tryCompare(launchedSpy, "count", n + 1)
            const instance = launchedSpy.signalArguments[n][3]
            tryVerify(() => recordOf(instance) !== undefined && recordOf(instance).state === "running")
            return instance
        }
        function windowOf(instance, appId) {
            const app = createTemporaryObject(appComponent, host, { appId: appId })
            tc.shell.addApp(app, "p2")
            return { app: app, instance: instance }
        }
        function playRacer() {
            const run = windowOf(launch("org.example.Racer"), "org.example.Racer")
            tryVerify(() => run.app.activeFocus, 2000, "the game takes the focus")
            return run
        }
        // Waits until the hold is `ms` old.
        function holdFor(ms) { tryVerify(() => hold().clock.heldMs >= ms, 2000, "held for " + ms) }

        // ---- over a game --------------------------------------------------------------------------------------

        function test_a_tap_over_a_game_opens_the_hub_on_the_release_with_one_freeze() {
            start()
            const run = playRacer()
            guideDown()
            tryVerify(() => frozen(run), 2000, "the press pauses the game")
            verify(!hub().open, "and opens nothing")
            verify(run.app.activeFocus, "the focus stays in the game")
            tryCompare(Input, "route", "overlay", 2000, "the pads are held")
            verify(!hold().ringShown, "no ring on a tap")
            guideUp()
            verify(hub().open, "the release opens the Hub")
            tryVerify(() => hubReady(), 2000)
            compare(hub().powerMode, false)
            wait(Theme.guideHoldMs + 100)
            compare(hub().powerMode, false, "let go in time: no power choices later")
            compare(Session.mockCalls(), ["freeze " + run.instance], "one Freeze and no Thaw between")
            compare(run.app.log, "", "the game never saw the Guide key")
        }

        function test_a_hold_opens_the_power_choices_and_its_release_does_nothing() {
            start()
            const run = playRacer()
            keySender.press(tc.shell.Window.window, Qt.Key_HomePage)
            tryVerify(() => hold().ringShown, 2000, "the ring's time comes")
            verify(!hub().open)
            keySender.press(tc.shell.Window.window, Qt.Key_HomePage, true)      // a held key repeats
            const before = hold().clock.heldMs
            verify(before >= Theme.holdRingDelayMs, "a repeat starts nothing again")
            tryCompare(hub(), "powerMode", true, 2000, "the power choices")
            verify(hub().open && !hold().active)
            keySender.press(tc.shell.Window.window, Qt.Key_HomePage, true)
            keySender.release(tc.shell.Window.window, Qt.Key_HomePage)
            wait(50)
            verify(hub().open && hub().powerMode, "the release does nothing")
            compare(openSpy.count, 1)
            compare(Session.mockCalls(), ["freeze " + run.instance])
        }

        // The release got lost (the pad went without one): the hold ends by itself and the next press is a new one.
        function test_a_release_that_never_comes_leaves_the_next_press_whole() {
            start()
            const run = playRacer()
            guideDown()
            tryCompare(hub(), "powerMode", true, 2000)
            verify(!hold().active)
            guideDown()
            verify(hold().active && hub().open)
            guideUp()
            tryVerify(() => !hub().open && run.app.activeFocus, 2000, "a tap closes the Hub")
            compare(Session.mockCalls(), ["freeze " + run.instance, "thaw " + run.instance])
        }

        function test_other_keys_during_the_hold_reach_nobody() {
            start()
            const run = playRacer()
            keyPress(Qt.Key_Left)                    // down before Guide
            compare(run.app.log, "+" + Qt.Key_Left + " ")
            run.app.log = ""
            guideDown()
            keyClick(Qt.Key_Down)
            keyPress(Qt.Key_Return)                  // let go only after the hold
            compare(run.app.log, "", "the game gets no key")
            keyRelease(Qt.Key_Left)
            compare(run.app.log, "-" + Qt.Key_Left + " ", "but the end of a press it saw")
            guideUp()
            tryVerify(() => hubReady(), 2000)
            keySender.press(tc.shell.Window.window, Qt.Key_Return, true)
            keyRelease(Qt.Key_Return)
            wait(50)
            verify(hub().open, "the A of the hold is not the Hub's either: no Resume")
            keyClick(Qt.Key_Escape)
            tryVerify(() => run.app.activeFocus, 2000, "back in the game")
            verify(!run.app.log.includes("+"), "and no press was queued for it: " + run.app.log)
            keyClick(Qt.Key_Down)
            verify(run.app.log.endsWith("+" + Qt.Key_Down + " -" + Qt.Key_Down + " "), "a new press is its own: " + run.app.log)
        }

        function test_a_page_gets_no_key_during_the_hold() {
            start()
            guideDown()
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            verify(find("homePlay").activeFocus, "the focus did not move")
            compare(launchedSpy.count, 0)
            guideUp()
            tryVerify(() => hubReady(), 2000, "over Home too the release opens the Hub")
            verify(!tc.shell.launching, "and nothing started")
        }

        // The pad's Guide and a keyboard's Super are two keys.
        function test_only_the_key_that_started_the_hold_ends_it() {
            start()
            guideDown()
            keyPress(Qt.Key_Super_L)
            keyRelease(Qt.Key_Super_L)
            verify(hold().active && !hub().open, "Super is not its release")
            guideUp()
            verify(hub().open)
        }

        function test_a_refused_freeze_opens_the_hub_and_sends_no_thaw() {
            start()
            const run = playRacer()
            Session.mockFailFreeze(true)
            keyClick(Qt.Key_HomePage)
            tryVerify(() => hubReady(), 2000)
            tryVerify(() => find("hubPause").asked.length === 0, 2000, "the refusal arrived")
            keyClick(Qt.Key_HomePage)
            tryVerify(() => run.app.activeFocus, 2000)
            verify(!Session.mockCalls().some(c => c.startsWith("thaw")), String(Session.mockCalls()))
        }

        function test_with_the_pause_setting_off_nothing_is_frozen() {
            start()
            DeviceSettings.pauseGamesInHub = false
            const run = playRacer()
            keyClick(Qt.Key_HomePage)
            tryVerify(() => hubReady(), 2000)
            keyClick(Qt.Key_HomePage)
            tryVerify(() => run.app.activeFocus, 2000)
            compare(Session.mockCalls(), [])
        }

        // ---- over the open Hub --------------------------------------------------------------------------------

        function test_a_press_over_the_hub_closes_it_on_the_release_with_one_thaw() {
            start()
            const run = playRacer()
            keyClick(Qt.Key_HomePage)
            tryVerify(() => hubReady() && frozen(run), 2000)
            guideDown()
            holdFor(400)
            verify(hub().open, "the press alone closes nothing")
            compare(Session.mockCalls(), ["freeze " + run.instance])
            guideUp()
            tryVerify(() => !hub().open && run.app.activeFocus, 2000, "back in the game")
            tryVerify(() => !frozen(run), 2000)
            compare(Session.mockCalls(), ["freeze " + run.instance, "thaw " + run.instance])
        }

        function test_a_hold_over_the_hub_shows_the_power_choices_with_no_thaw_between() {
            start()
            const run = playRacer()
            keyClick(Qt.Key_HomePage)
            tryVerify(() => hubReady() && frozen(run), 2000)
            openSpy.clear()
            guideDown()
            tryCompare(hub(), "powerMode", true, 2000)
            guideUp()
            wait(50)
            verify(hubReady() && hub().powerMode)
            compare(openSpy.count, 0, "the Hub stayed open")
            compare(Session.mockCalls(), ["freeze " + run.instance])
        }

        // The Resume of a tap on Guide is timed like B's (HubProbe, RUY-405).
        function test_the_hub_closed_by_guide_still_times_the_resume() {
            start()
            playRacer()
            keyClick(Qt.Key_HomePage)
            tryVerify(() => hubReady(), 2000)
            compare(tc.shell.lastPausingOverlay, "hub")
            guideDown()
            hub().open = false
            wait(20)                                 // it is forgotten once the event is over
            compare(tc.shell.lastPausingOverlay, "hub", "not forgotten while Guide still pauses the game")
            hold().cancel()
            tryCompare(tc.shell, "lastPausingOverlay", "")
        }

        // ---- what ends a hold --------------------------------------------------------------------------------

        // Player 1's pad goes with Guide down. Input sends the release over one way and the players over another.
        function test_the_pad_is_lost_during_the_hold_data() {
            return [
                { tag: "game, release first", game: true, hub: false, releaseFirst: true },
                { tag: "game, players first", game: true, hub: false, releaseFirst: false },
                { tag: "home, release first", game: false, hub: false, releaseFirst: true },
                { tag: "home, players first", game: false, hub: false, releaseFirst: false },
                { tag: "Hub over a game, release first", game: true, hub: true, releaseFirst: true },
                { tag: "Hub over a game, players first", game: true, hub: true, releaseFirst: false },
            ]
        }
        function test_the_pad_is_lost_during_the_hold(data) {
            start()
            const run = data.game ? playRacer() : null
            if (data.hub) {
                keyClick(Qt.Key_HomePage)
                tryVerify(() => hubReady() && frozen(run), 2000)
            }
            guideDown()
            holdFor(Theme.holdRingDelayMs)
            if (data.releaseFirst)
                guideUp()
            Input.mockRemoveDevice(host.xbox)
            tryVerify(() => Input.players.length === 1 && Input.players[0].held === true, 2000, "seat 1 is held")
            tryVerify(() => hubReady(), 2000, "the Hub is open")
            if (!data.releaseFirst)
                guideUp()
            verify(!hold().active && !hold().ringShown, "no ring left")
            wait(Theme.guideHoldMs)
            verify(hub().open && !hub().powerMode, "and it stays, without the power choices")
            if (run)
                verify(frozen(run), "over the paused game")
        }

        function test_what_cancels_a_hold_data() {
            return [{ tag: "heat" }, { tag: "lock" }, { tag: "saver" }]
        }
        function test_what_cancels_a_hold(data) {
            start()
            const run = playRacer()
            guideDown()
            holdFor(300)
            verify(hold().ringShown)
            if (data.tag === "heat")
                Thermal.mockSet("mock:cpu", "cpu", 96, "critical")
            else if (data.tag === "lock")
                Profiles.lock()
            else
                IdleClock.enter("saver")
            tryVerify(() => !hold().active, 2000, "the hold ends")
            verify(!hold().ringShown)
            if (data.tag === "heat")
                tryVerify(() => find("thermalNoticeOk").activeFocus, 2000, "the notice has the keys")
            else if (data.tag === "lock")
                tryVerify(() => find("profileList").activeFocus, 2000, "the picker has the keys")
            guideUp()
            wait(Theme.guideHoldMs)
            verify(!hub().open, "nothing opens")
            if (data.tag === "saver") {
                IdleClock.wake("test")
                verify(run.app.activeFocus, "the game kept the focus")
                tryVerify(() => !frozen(run), 2000, "and goes on")
            }
        }

        function test_a_sleep_during_the_hold_wakes_to_the_hub() {
            start()
            const run = playRacer()
            guideDown()
            tryVerify(() => frozen(run), 2000)
            Session.mockSleep()
            IdleClock.resumed()
            verify(hub().open && !hold().active)
            Session.mockWake()
            wait(Theme.guideHoldMs)
            verify(!hub().powerMode && frozen(run))
            compare(Session.mockCalls(), ["freeze " + run.instance])
        }

        // Another pad asks during the hold: "Who's playing?" waits until it is over.
        function test_whos_playing_waits_for_the_end_of_the_hold() {
            start()
            playRacer()
            guideDown()
            Input.mockPadButton(host.dualSense, "south")
            wait(100)
            verify(!find("whosPlaying").shown && hold().active)
            guideUp()
            tryVerify(() => find("whosPlaying").shown, 2000, "then it asks")
        }

        // The press that wakes the screen only wakes it, however long it is held.
        function test_a_press_that_wakes_the_console_starts_no_hold() {
            start()
            const run = playRacer()
            IdleClock.enter("saver")
            guideDown()
            compare(IdleClock.stage, "active", "the press wakes")
            keySender.press(tc.shell.Window.window, Qt.Key_HomePage, true)
            verify(!hold().active)
            wait(Theme.guideHoldMs + 100)
            guideUp()
            wait(50)
            verify(!hub().open && run.app.activeFocus)
            compare(Session.mockCalls(), [])
        }

        // ---- a game that is starting -------------------------------------------------------------------------

        // (Under the open Hub: tst_hub_pause.)
        function test_a_window_that_arrives_during_the_hold_is_frozen() {
            start()
            const instance = launch("org.example.Racer")
            guideDown()
            compare(Session.mockCalls(), [], "no app in front yet")
            const run = windowOf(instance, "org.example.Racer")
            tryVerify(() => frozen(run), 2000, "it is paused as it comes")
            guideUp()
            tryVerify(() => hubReady(), 2000)
            keyClick(Qt.Key_Escape)
            tryVerify(() => run.app.activeFocus && !frozen(run), 2000, "and goes on with the Hub closed")
            compare(Session.mockCalls(), ["freeze " + instance, "thaw " + instance])
        }

        // The Hub opens over the closing screen; the power choices do not (02 §1.4b).
        function test_a_hold_over_the_closing_screen_opens_only_the_hub() {
            start()
            playRacer()
            Session.mockIgnoreStop(true)
            keyClick(Qt.Key_HomePage)
            tryVerify(() => hubReady(), 2000)
            hub().closeGameRequested()
            tryVerify(() => tc.shell.closingScreen && !hub().open, 2000, "the closing screen")
            guideDown()
            tryVerify(() => hub().open, 2000)
            verify(tc.shell.closingScreen)
            compare(hub().powerMode, false)
        }

        // ---- the time ----------------------------------------------------------------------------------------

        // The Hub's open time starts at the release, not at the press.
        function test_the_hubs_open_time_starts_at_the_release() {
            start()
            const probe = find("pageProbe")
            guideDown()
            holdFor(300)
            compare(probe.pendingKey, "")
            guideUp()
            compare(probe.pendingKey, "hub")
        }

        function test_the_ring_follows_the_time_under_reduced_motion() {
            const hold = createTemporaryObject(holdComponent, host)
            DeviceSettings.reducedMotion = true
            compare(Theme.motionScale, 0)
            hold.press(Qt.Key_HomePage, false)
            verify(!hold.ringShown)
            tryVerify(() => hold.ringShown && hold.ringProgress > 0.2 && hold.ringProgress < 0.8, 2000, "on its way")
            hold.cancel()
        }

        // A busy shell reads the release after the time is over: the events that wait come first.
        function test_a_release_that_waited_is_a_tap() {
            const hold = createTemporaryObject(holdComponent, host)
            tappedSpy.target = hold
            heldSpy.target = hold
            tappedSpy.clear()
            heldSpy.clear()
            hold.clock.closingChanged.connect(() => {                       // in the clock's last turn
                if (hold.clock.closing)
                    hold.release(Qt.Key_HomePage, false)
            })
            hold.press(Qt.Key_HomePage, false)
            tryCompare(tappedSpy, "count", 1, 2000)
            wait(100)
            compare(heldSpy.count, 0)
            verify(!hold.active)
        }
    }
}
