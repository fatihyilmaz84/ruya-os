import QtQuick
import QtTest
import RuyaShell
import "support"

// The Guide button's press, release and hold (RUY-2116, 02 §1.4b): the press pauses the game and opens nothing, the
// release opens or closes the Hub, Theme.guideHoldMs opens the power card (tst_power_card), and no other key reaches the game or the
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
    Component { id: otherWindowComponent; Window { transientParent: null; width: 200; height: 100; visible: true } }
    Component { id: probeComponent; PointerProbe {} }
    // A game's picture, light and dark, for the screenshots.
    Component {
        id: pictureComponent
        Rectangle {
            property string appId: "org.example.Racer"
            anchors.fill: parent
            color: "steelblue"
            Rectangle { anchors { left: parent.left; right: parent.right; bottom: parent.bottom } height: parent.height / 3; color: "darkgreen" }
            Rectangle { x: 0; y: parent.height * 0.2; width: parent.width * 0.25; height: width; radius: width / 2; color: "white" }
        }
    }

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
        function card() { return find("powerCard") }
        function cardReady() { return card().shown && card().activeFocus }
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
            host.width = 1280
            host.height = 720
            Display.setUiScale(0)
            DeviceSettings.language = "en"
            Session.mockFailFreeze(false)
            Session.mockIgnoreStop(false)
            DeviceSettings.pauseGamesInHub = true
            DeviceSettings.reducedMotion = false
            Thermal.mockReset()
            Input.mockResetDevices()
            Power.mockReset()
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
            wait(Theme.guideHoldMs + 100)
            verify(!card().shown && hub().open, "let go in time: no power card later")
            compare(Session.mockCalls(), ["freeze " + run.instance], "one Freeze and no Thaw between")
            compare(run.app.log, "", "the game never saw the Guide key")
        }

        function test_a_hold_opens_the_power_card_and_its_release_does_nothing() {
            start()
            const run = playRacer()
            keySender.press(tc.shell.Window.window, Qt.Key_HomePage)
            tryVerify(() => hold().ringShown, 2000, "the ring's time comes")
            verify(!hub().open)
            keySender.press(tc.shell.Window.window, Qt.Key_HomePage, true)      // a held key repeats
            const before = hold().clock.heldMs
            verify(before >= Theme.holdRingDelayMs, "a repeat starts nothing again")
            tryVerify(() => cardReady(), 2000, "the power card")
            verify(!hub().open && !hold().active)
            keySender.press(tc.shell.Window.window, Qt.Key_HomePage, true)
            keySender.release(tc.shell.Window.window, Qt.Key_HomePage)
            wait(50)
            verify(cardReady(), "the release does nothing")
            compare(openSpy.count, 0, "the Hub never opened")
            compare(Session.mockCalls(), ["freeze " + run.instance])
        }

        // The release got lost (the pad went without one): the hold ends by itself and the next press is a new one.
        function test_a_release_that_never_comes_leaves_the_next_press_whole() {
            start()
            const run = playRacer()
            guideDown()
            tryVerify(() => cardReady(), 2000)
            verify(!hold().active)
            guideDown()
            verify(hold().active && card().shown)
            guideUp()
            tryVerify(() => !card().shown && run.app.activeFocus, 2000, "a tap closes the card")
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

        function test_a_hold_over_the_hub_shows_the_power_card_with_no_thaw_between() {
            start()
            const run = playRacer()
            keyClick(Qt.Key_HomePage)
            tryVerify(() => hubReady() && frozen(run), 2000)
            openSpy.clear()
            guideDown()
            tryVerify(() => cardReady(), 2000)
            guideUp()
            wait(50)
            verify(cardReady() && !hub().open, "the card stands in place of the Hub")
            compare(openSpy.count, 1, "which closed once")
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
            verify(!hold().active && !ring().visible, "no ring left")
            wait(Theme.guideHoldMs)
            verify(hub().open && !card().shown, "and it stays, without the power card")
            if (run)
                verify(frozen(run), "over the paused game")
        }

        function test_what_cancels_a_hold_data() {
            return [{ tag: "heat" }, { tag: "lock" }, { tag: "saver" }, { tag: "resolution" }, { tag: "window" }]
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
            else if (data.tag === "resolution")
                find("modeConfirm").shown = true
            else if (data.tag === "window")
                createTemporaryObject(otherWindowComponent, host).requestActivate()
            else
                IdleClock.enter("saver")
            tryVerify(() => !hold().active, 500, "the hold ends before its time")
            verify(!ring().visible)
            tryVerify(() => gone(), 2000, "no dim left")
            if (data.tag === "heat")
                tryVerify(() => find("thermalNoticeOk").activeFocus, 2000, "the notice has the keys")
            else if (data.tag === "lock")
                tryVerify(() => find("profileList").activeFocus, 2000, "the picker has the keys")
            else if (data.tag === "window")
                verify(!tc.shell.Window.active, "another window has the keyboard")
            else if (data.tag === "resolution")
                verify(find("modeConfirm").visible)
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
            verify(!card().shown && frozen(run))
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
            verify(!hold().active && gone())
            wait(Theme.guideHoldMs + 100)
            guideUp()
            wait(50)
            verify(!hub().open && run.app.activeFocus)
            compare(Session.mockCalls(), [])
        }

        // ---- what is seen (RUY-2171, 04 §5.14) ------------------------------------------------------------------

        function dim() { return find("guideHoldDim") }
        function ring() { return find("guideHoldRing") }
        function gone() { return !dim().visible && !ring().visible }

        function test_a_press_dims_and_a_tap_shows_no_ring() {
            start()
            playRacer()
            verify(gone())
            guideDown()
            tryCompare(dim(), "opacity", 1)
            verify(Qt.colorEqual(dim().color, Theme.menuDim))
            compare(dim().width, tc.shell.width)
            compare(dim().height, tc.shell.height)
            guideUp()
            verify(!ring().visible)
            tryVerify(() => gone() && hubReady(), 2000, "the Hub's own scrim takes over")
            wait(Theme.holdRingDelayMs + 50)
            verify(!ring().visible, "the ring does not come after the release")
        }

        function test_the_ring_fills_where_the_focused_row_will_be() {
            start()
            const u = tc.shell.height / 1080
            verify(find("hintBar").hints.length > 0)
            guideDown()
            tryVerify(() => ring().opacity === 1 && ring().progress > 0.1, 2000)
            compare(ring().progress, hold().ringProgress)
            // What is drawn, not what was asked for.
            compare(findChild(ring(), "holdRingGlyph").name, "power_settings_new")
            verify(findChild(ring(), "holdRingGlyph").known)
            verify(Qt.colorEqual(findChild(ring(), "holdRingDisc").color, Theme.panel))
            fuzzyCompare(ring().x, 112 * u, 1)
            fuzzyCompare(ring().y, 372 * u, 1)
            compare(find("hintBar").hints.length, 0, "the page's hints are hidden meanwhile")
            guideUp()
            verify(!ring().visible, "a release cuts it")
            tryVerify(() => hubReady() && find("hintBar").hints.length > 0, 2000)
        }

        // Without Sleep the card is a row shorter (04 §5.14 "Height": y 398) and the focus is on its second row, Turn off.
        function test_the_ring_follows_the_number_of_rows() {
            host.width = 1920
            host.height = 1080
            start()
            compare(ring().x, 112)
            compare(ring().y, 372)
            Power.mockSetCapabilities("no", "yes", "yes")
            tryVerify(() => !Power.canSuspend)
            compare(ring().y, 398 + 16 + 76 + 8)
        }

        function test_there_is_never_a_second_dim_data() {
            return [{ tag: "Hub", ring: true }, { tag: "options menu", ring: true }, { tag: "closing screen", ring: false },
                    { tag: "Hub's power choices", ring: true }, { tag: "card", ring: false }]
        }
        function test_there_is_never_a_second_dim(data) {
            start()
            if (data.tag === "options menu") {
                keyClick(Qt.Key_Down)
                tryVerify(() => find("homeRow_continue").focused, 2000)
                keyClick(Qt.Key_Menu)
                tryVerify(() => find("optionsMenu").shown, 2000)
            } else {
                playRacer()
                keyClick(Qt.Key_HomePage)
                tryVerify(() => hubReady() && gone(), 2000)
            }
            if (data.tag === "Hub's power choices") {
                hub().activate("panel:power")
                tryVerify(() => hubReady() && hub().powerMode, 2000)
            }
            if (data.tag === "card") {
                guideDown()
                tryVerify(() => cardReady(), 2000)
                guideUp()
                tryCompare(dim(), "opacity", 1)
            }
            if (data.tag === "closing screen") {
                Session.mockIgnoreStop(true)
                hub().closeGameRequested()
                tryVerify(() => tc.shell.closingScreen && !hub().visible, 2000)
            }
            guideDown()
            holdFor(400)
            compare(dim().visible, data.tag === "card", "one dim, the card's own")
            compare(ring().visible, data.ring)
            guideUp()
            verify(!ring().visible)
        }

        // An Accept held before Guide: let go under the dim, or held on, it acts on nothing.
        function test_an_accept_held_before_guide_does_nothing_data() {
            return [{ tag: "let go", letGo: true }, { tag: "held on", letGo: false }]
        }
        function test_an_accept_held_before_guide_does_nothing(data) {
            start()
            keyClick(Qt.Key_Down)
            tryVerify(() => find("homeRow_continue").focused, 2000)
            keyPress(Qt.Key_Return)
            guideDown()
            if (data.letGo)
                keyRelease(Qt.Key_Return)
            holdFor(Theme.longPressMs + 100)
            verify(!find("optionsMenu").shown, "its long press does not come")
            guideUp()
            if (!data.letGo)
                keyRelease(Qt.Key_Return)
            tryVerify(() => hubReady(), 2000)
            compare(launchedSpy.count, 0)
            verify(!tc.shell.launching, "and its release starts nothing")
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("homeRow_continue").focused, 2000)
            keyClick(Qt.Key_Return)
            tryCompare(launchedSpy, "count", 1, 2000, "the next press is whole")
        }

        function test_a_click_or_touch_during_the_hold_reaches_nothing_below_data() { return [{ tag: "game" }, { tag: "page" }] }
        function test_a_click_or_touch_during_the_hold_reaches_nothing_below(data) {
            start()
            if (data.tag === "page") {
                tc.shell.openPage("games")
                tryVerify(() => find("page_games") && find("page_games").activeFocus, 2000)
            }
            const under = data.tag === "page" ? find("page_games") : playRacer().app
            const probe = createTemporaryObject(probeComponent, under)
            tryVerify(() => { mouseClick(tc.shell, 900, 300); return probe.clicks > 0 }, 2000, "in reach")
            compare(probe.poke(tc, tc.shell), "1 moves 2", "a click, the mouse's motion and two fingers reach it")
            guideDown()
            compare(probe.poke(tc, tc.shell), "0 still 0")
            hold().cancel()
            compare(probe.poke(tc, tc.shell), "1 moves 2", "and do again after the hold")
        }

        // The catcher comes or goes in the middle of a press: what saw the press sees its end, and nothing else does.
        function test_no_press_or_finger_sticks_when_the_catcher_comes_or_goes() {
            start()
            const probe = createTemporaryObject(probeComponent, playRacer().app)
            tryVerify(() => { mouseClick(tc.shell, 900, 300); return probe.clicks > 0 }, 2000, "in reach")
            const touch = touchEvent(tc.shell)
            const press = () => {
                mousePress(tc.shell, 900, 300)
                touch.press(0, tc.shell, 1000, 300).commit()
            }
            const release = () => {
                mouseRelease(tc.shell, 920, 320)
                touch.release(0, tc.shell, 1000, 300).commit()
            }

            press()                             // down before Guide
            verify(probe.pressed)
            compare(probe.down, 1)
            guideDown()
            release()
            verify(!probe.pressed, "the button comes up under the catcher")
            compare(probe.down, 0, "and so does the finger")

            probe.clicks = 0
            press()                             // down on the catcher, which goes before the release
            verify(!probe.pressed)
            compare(probe.down, 0)
            hold().cancel()
            release()
            verify(!probe.pressed)
            compare(probe.down, 0)
            compare(probe.clicks, 0)
            compare(probe.poke(tc, tc.shell), "1 moves 2", "and the next press is a whole one")
            compare(probe.down, 0)
        }

        function test_zz_screenshots_data() {
            const out = []
            for (const under of ["home", "page", "game", "hub"])
                for (const lang of ["en", "tr"])
                    for (const h of [1080, 720])
                        for (const scale of [100, 125])
                            out.push({ tag: under + "-" + lang + "-" + h + "-" + scale, under: under, lang: lang, h: h, scale: scale })
            return out
        }
        function test_zz_screenshots(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            host.width = data.h * 16 / 9
            host.height = data.h
            DeviceSettings.language = data.lang
            Display.setUiScale(data.scale)
            start()
            if (data.under === "page")
                tc.shell.openPage("games")
            else if (data.under !== "home")
                tc.shell.addApp(createTemporaryObject(pictureComponent, host), "p2")
            wait(900)
            if (data.under === "hub") {
                keyClick(Qt.Key_HomePage)
                tryVerify(() => hubReady(), 2000)
                wait(600)
            }
            guideDown()
            holdFor((Theme.holdRingDelayMs + Theme.guideHoldMs) / 2)
            grabImage(tc.shell).save(shotsDir + "/guide-hold-" + data.tag + ".png")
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

        // The Hub opens over the closing screen; the power card does not (02 §1.4b).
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
            verify(!card().shown)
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
