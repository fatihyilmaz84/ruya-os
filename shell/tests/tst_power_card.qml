import QtQuick
import QtTest
import RuyaShell
import "HubKeys.js" as HubKeys

// The power card (RUY-2117, 02 §1.4b, 04 §5.14): what a held Guide opens. Its rows and focus, how it closes, what each row
// does, everything it opens over and what it does not. The press, the ring and the time are tst_guide_hold's.
// Player 1's Xbox pad signs in Ada (p2); keys stand for what ruya-inputd sends for it.
Item {
    id: host
    width: 1280
    height: 720

    readonly property string dualSense: "bluetooth-054c-0ce6-3f2a9c41d0b7"
    readonly property string xbox: "usb-045e-0b12-8e01c2d4a9f3"

    Component { id: shellComponent; Shell { anchors.fill: parent; version: "test"; focus: true } }
    Component { id: cardComponent; PowerCard {} }
    // A window of a game that writes down every key.
    Component {
        id: appComponent
        Item {
            property string appId: "org.example.Racer"
            property string log: ""
            Keys.onPressed: event => { log += "+" + event.key + " "; event.accepted = true }
            Keys.onReleased: event => { log += "-" + event.key + " "; event.accepted = true }
            Rectangle { anchors.fill: parent; color: "steelblue" }
            Rectangle { anchors { left: parent.left; right: parent.right; bottom: parent.bottom } height: parent.height / 3; color: "darkgreen" }
            Rectangle { y: parent.height * 0.2; width: parent.width * 0.25; height: width; radius: width / 2; color: "white" }
        }
    }
    Component { id: dialogComponent; PowerConfirm { anchors.fill: parent; action: "custom"; customTitle: "Uninstall Racer?"; detail: "Your saves are kept."; customConfirmName: "Uninstall" } }
    Component { id: keyboardComponent; TextEntry { anchors.fill: parent } }

    SignalSpy { id: launchedSpy; target: Session; signalName: "launchFinished" }
    SignalSpy { id: chosenSpy; signalName: "chosen" }

    TestCase {
        id: tc
        name: "PowerCard"
        when: windowShown

        property Shell shell: null
        property bool guideIsDown: false

        function find(name) { return findChild(tc.shell, name) }
        function card() { return find("powerCard") }
        function hub() { return find("systemPanel") }
        function question() { return find("overlayPowerConfirm") }
        function prompt() { return find("whosPlaying") }
        function ready() { return card().shown && card().activeFocus }
        function hubReady() { return hub().open && find("systemActions").activeFocus }
        function ids() { return card().rows.map(r => r.id) }
        function hints() { return find("hintBar").hints.map(h => h.action + " " + h.text).join("|") }
        function focusItem() { return tc.shell.Window.activeFocusItem }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.reducedMotion = false
            DeviceSettings.pauseGamesInHub = true
            Library.resetMockForTests("")
            Session.mockReset()
            Store.mockReset()
            Power.mockReset()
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
            DeviceSettings.language = "en"
            DeviceSettings.theme = "dreamglass"
            DeviceSettings.reducedMotion = false
            DeviceSettings.setPerformanceOverlay("p2", false)
            Thermal.mockReset()
            Power.mockReset()
            Session.mockWake()
            Input.mockResetDevices()
        }

        function guideDown() { guideIsDown = true; keyPress(Qt.Key_HomePage) }
        function guideUp() { guideIsDown = false; keyRelease(Qt.Key_HomePage) }
        function holdGuide() {
            guideDown()
            tryVerify(() => ready(), 3000, "the card opens and has the focus")
            guideUp()
        }

        // A download that does not end: with it Sleep, Restart and Turn off all ask (RUY-2118; tst_power_asks: when they do not).
        function downloads() {
            Store.install("org.example.Racer")
            tryVerify(() => Store.queue.some(j => j.state === "running"), 3000, "a download runs")
            Store.mockPauseJobs(true)
        }

        function startAtPicker() {
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            tryVerify(() => find("profileList").activeFocus, 2000, "the picker has the focus")
            tryVerify(() => Input.devices.length === 3, 2000, "the mock's three pads are listed")
        }
        function start() {
            startAtPicker()
            for (let i = 0; i < 3; ++i)
                Input.mockPadButton(host.xbox, "dpad_left")
            Input.mockPadButton(host.xbox, "dpad_right")
            Input.mockPadButton(host.xbox, "south")             // Ada has no PIN
            tryCompare(Profiles, "activeProfile", "p2")
            tryVerify(() => Input.players.length === 1 && Input.players[0].device_id === host.xbox, 2000, "player 1's pad")
            tryVerify(() => Library.available)
            tryVerify(() => find("homePlay").activeFocus, 2000, "Play takes the focus")
        }
        function recordOf(instance) { return Session.running.find(r => r.instance === instance) }
        function frozen(run) { return recordOf(run.instance).frozen === true }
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
        function openHub() {
            keyClick(Qt.Key_HomePage)
            tryVerify(() => hubReady(), 2000, "the Hub")
        }

        // ---- the rows and the focus ---------------------------------------------------------------------------

        function test_the_rows_start_on_sleep_and_stop_at_the_ends() {
            start()
            holdGuide()
            compare(ids(), ["suspend", "restart", "poweroff", "switch"])
            compare(card().currentId, "suspend")
            keyClick(Qt.Key_Up)
            compare(card().currentId, "suspend", "Up stops at the first row")
            for (const id of ["restart", "poweroff", "switch", "switch"]) {
                keyClick(Qt.Key_Down)
                compare(card().currentId, id)
            }
            for (const row of card().rows) {
                const item = find("powerCard_" + row.id)
                verify(findChild(item, "menuRowIcon").known, row.icon + " is in the font's table")
                compare(findChild(item, "menuRowLabel").text, row.label)
                compare(item.focused, row.id === "switch")
            }
            compare(card().rows.map(r => r.divider), [false, false, false, true])
            verify(find("powerCardDivider").visible)
        }

        function test_what_the_console_cannot_do_is_left_out_data() {
            return [{ tag: "no Sleep", can: ["no", "yes", "yes"], rows: "restart poweroff switch", focus: "poweroff" },
                    { tag: "no Sleep, no Turn off", can: ["no", "yes", "no"], rows: "restart switch", focus: "switch" },
                    { tag: "nothing", can: ["no", "no", "no"], rows: "switch", focus: "switch" }]
        }
        function test_what_the_console_cannot_do_is_left_out(data) {
            start()
            Power.mockSetCapabilities(data.can[0], data.can[1], data.can[2])
            tryVerify(() => ids().join(" ") === data.rows)
            holdGuide()
            compare(card().currentId, data.focus, "never on Restart")
            compare(find("powerCardDivider").visible, card().rows.length > 1, "a divider needs a row above it")
        }

        // Nobody signed in and nothing allowed: no row, so no ring and no card.
        function test_no_card_without_a_row() {
            startAtPicker()
            Power.mockSetCapabilities("no", "no", "no")
            tryVerify(() => ids().length === 0)
            guideDown()
            wait(Theme.guideHoldMs + 100)
            verify(!card().shown && !hub().open)
            verify(find("profileList").activeFocus)
        }

        function test_the_focus_stays_on_its_action_when_the_rows_change() {
            start()
            holdGuide()
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            Power.mockSetCapabilities("no", "yes", "yes")
            tryVerify(() => ids().length === 3)
            compare(card().currentId, "poweroff")
            compare(card().current, 1)
            Power.mockSetCapabilities("no", "yes", "no")
            tryVerify(() => ids().length === 2)
            compare(card().currentId, "switch", "its row went: the one now at that place")
            verify(find("powerCard_switch").focused)
        }
        function test_a_row_that_goes_never_hands_the_focus_to_restart() {
            start()
            holdGuide()
            Power.mockSetCapabilities("no", "yes", "yes")
            tryVerify(() => ids().length === 3)
            compare(card().currentId, "poweroff")
        }

        function test_the_card_closes_when_nothing_is_left() {
            startAtPicker()
            const on = focusItem()
            holdGuide()
            Power.mockSetCapabilities("no", "no", "no")
            tryVerify(() => !card().shown && focusItem() === on, 2000, "not " + focusItem())
        }

        // logind did not answer at the start; the press of Guide asks again. At the picker there was no row at all until then.
        function test_the_press_asks_again_what_is_allowed_data() { return [{ tag: "picker" }, { tag: "Home" }] }
        function test_the_press_asks_again_what_is_allowed(data) {
            if (data.tag === "Home")
                start()
            else
                startAtPicker()
            Power.mockFailOnce()
            tryVerify(() => ids().join(" ") === (data.tag === "Home" ? "switch" : ""))
            holdGuide()
            compare(ids().slice(0, 3), ["suspend", "restart", "poweroff"])
            compare(card().currentId, "suspend")
        }
        // An older question to logind that fails late does not take away what a newer one was answered.
        function test_a_late_failure_does_not_take_the_rows() {
            startAtPicker()
            Power.mockFailOnce(300)
            Power.refresh()
            wait(100)
            holdGuide()
            wait(300)
            compare(ids(), ["suspend", "restart", "poweroff"])
            verify(ready())
        }
        // Rows that come after the card opened leave the focus on its row.
        function test_rows_that_come_late_leave_the_focus() {
            start()
            Power.mockSetCapabilities("no", "no", "yes")
            tryVerify(() => ids().length === 2)
            holdGuide()
            compare(card().currentId, "poweroff")
            Power.mockSetCapabilities("yes", "yes", "yes")
            tryVerify(() => ids().length === 4)
            compare(card().currentId, "poweroff")
            compare(card().current, 2)
        }

        // Every profile sees every row: Sam has the guest role, Ada is standard.
        function test_a_guest_profile_sees_every_row() {
            startAtPicker()
            Profiles.switchTo("p3", "")
            tryCompare(Profiles, "activeProfile", "p3")
            tryVerify(() => find("homePlay").activeFocus, 2000)
            verify(Profiles.activeIsGuest, "a guest")
            holdGuide()
            compare(ids(), ["suspend", "restart", "poweroff", "switch"])
        }

        // ---- the numbers of 04 §5.14 ----------------------------------------------------------------------------

        function test_the_sheets_numbers_data() {
            return [{ tag: "four rows", can: "yes", canSwitch: true, height: 369, y: 356 },
                    { tag: "without Switch profile", can: "yes", canSwitch: false, height: 276, y: 402 },
                    { tag: "without Sleep", can: "no", canSwitch: true, height: 285, y: 398 }]
        }
        function test_the_sheets_numbers(data) {
            Power.mockSetCapabilities(data.can, "yes", "yes")
            tryCompare(Power, "canSuspend", data.can === "yes")
            const c = createTemporaryObject(cardComponent, host, { width: 1920, height: 1080, marginX: 96, canSwitch: data.canSwitch })
            c.open()
            tryCompare(c, "grown", 1)
            const sheet = findChild(c, "powerCardSheet")
            compare(sheet.x, 96)
            fuzzyCompare(sheet.y, data.y, 0.5)
            compare(sheet.width, 560)
            compare(sheet.height, data.height)
            compare(sheet.radius, Theme.radiusL)
            verify(Qt.colorEqual(sheet.color, Theme.panel))
            const row = findChild(c, "powerCard_poweroff")
            compare(row.width, 528)
            compare(row.height, 76)
            compare(findChild(row, "menuRowIcon").x, Theme.spaceL)
            tryCompare(findChild(c, "powerCardGlide"), "width", 528)
        }

        // The Hold ring stands where the focused row's left end is, and the sheet and its rows grow out of it.
        function test_the_card_grows_out_of_the_ring_data() {
            return [{ tag: "on Sleep", can: "yes", row: "suspend" }, { tag: "on Turn off", can: "no", row: "poweroff" }]
        }
        function test_the_card_grows_out_of_the_ring(data) {
            Theme.motionFactor = 1.0          // the subject is the motion
            start()
            Power.mockSetCapabilities(data.can, "yes", "yes")
            tryCompare(Power, "canSuspend", data.can === "yes")
            guideDown()
            tryVerify(() => find("guideHoldRing").visible, 2000)
            const ring = find("guideHoldRing")
            const at = Qt.point(ring.x, ring.y)
            const sheet = find("powerCardSheet")
            const row = find("powerCard_" + data.row)
            const glyph = find("powerCardRingGlyph")
            let first = null                  // the card in the moment it opens
            card().shownChanged.connect(() => {
                if (first === null)
                    first = { grown: card().grown, width: sheet.width, at: row.mapToItem(tc.shell, 0, 0),
                              sheet: sheet.mapToItem(tc.shell, 0, 0), glyph: glyph.mapToItem(tc.shell, 0, 0) }
            })
            tryVerify(() => card().shown, 2000)
            compare(card().opacity, 1, "it is there at once")
            compare(first.grown, 0)
            fuzzyCompare(first.width, ring.width, 0.01, "as small as the ring")
            compare(first.at, at, "the focused row's left end is the ring")
            compare(first.sheet, at)
            fuzzyCompare(first.glyph.x - at.x, first.glyph.y - at.y, 0.01, "its glyph is in the ring's middle")
            verify(first.glyph.y > at.y && first.glyph.y < at.y + ring.height / 2)
            verify(find("powerCard_" + data.row).focused)
            tryVerify(() => find("powerCardGlide").active)
            tryCompare(sheet, "width", card().sheetWidth)
            compare(row.mapToItem(tc.shell, 0, 0), at)
            fuzzyCompare(find("powerCardGlide").width, row.width, 0.01, "the highlight kept to its row")
            tryVerify(() => !find("powerCardRingGlyph").visible)
        }
        function test_reduced_motion_cuts() {
            DeviceSettings.reducedMotion = true
            const c = createTemporaryObject(cardComponent, host, { width: 1280, height: 720, canSwitch: true })
            c.open()
            tryCompare(c, "grown", 1, 50)
            c.close()
            tryVerify(() => !c.visible, 50)
        }

        // ---- closing --------------------------------------------------------------------------------------------

        function test_back_and_a_short_guide_resume_the_game_data() {
            return [{ tag: "B", key: Qt.Key_Escape }, { tag: "Guide", key: Qt.Key_HomePage }, { tag: "Backspace", key: Qt.Key_Backspace }]
        }
        function test_back_and_a_short_guide_resume_the_game(data) {
            start()
            const run = playRacer()
            holdGuide()
            tryVerify(() => frozen(run))
            tryCompare(Input, "route", "overlay", 2000, "the card has the pads")
            compare(hints(), "accept Select|back Resume")
            compare(tc.shell.foregroundInstance, "", "no play time under the card")
            keyClick(data.key)
            tryVerify(() => !card().shown && run.app.activeFocus, 2000, "the game has the focus")
            tryVerify(() => !frozen(run))
            verify(!hub().open)
            compare(Session.mockCalls(), ["freeze " + run.instance, "thaw " + run.instance], "one Freeze, one Thaw")
            tryCompare(tc.shell, "lastPausingOverlay", "")
            tryVerify(() => !card().visible && !find("guideHoldDim").visible, 2000, "nothing is left on the screen")
            verify(!run.app.log.includes("+"), "the game saw no press: " + run.app.log)
        }

        function test_a_hold_over_the_card_does_nothing() {
            start()
            holdGuide()
            keyClick(Qt.Key_Down)
            guideDown()
            wait(Theme.holdRingDelayMs + 50)
            verify(!find("guideHoldRing").visible, "no ring: it leads nowhere")
            wait(Theme.guideHoldMs)
            guideUp()
            verify(ready())
            compare(card().currentId, "restart", "the same card on the same row")
        }

        // What had the focus gets it back.
        function test_back_gives_the_focus_back_data() { return [{ tag: "Home" }, { tag: "a card on Home" }, { tag: "page" }, { tag: "menu" }] }
        function test_back_gives_the_focus_back(data) {
            start()
            if (data.tag === "page") {
                tc.shell.openPage("power")
                tryVerify(() => find("powerSuspend").activeFocus, 2000)
                keyClick(Qt.Key_Down)
            } else if (data.tag !== "Home") {
                keyClick(Qt.Key_Down)
                tryVerify(() => find("homeRow_continue").focused, 2000)
            }
            const on = focusItem()
            if (data.tag === "menu") {
                keyClick(Qt.Key_Menu)
                tryVerify(() => find("optionsMenu").shown, 2000)
            }
            holdGuide()
            verify(!find("optionsMenu").shown, "an open Options menu closes")
            compare(hints(), "accept Select|back Back")
            verify(!find("hintBar").dark, "over the console's own screens the theme's hints")
            keyClick(Qt.Key_Escape)
            tryVerify(() => focusItem() === on, 2000, "back on " + on + ", not " + focusItem())
            compare(tc.shell.focusRepairs, 0)
        }

        // An A that was down before the card came repeats; it is no press on Sleep.
        function test_an_a_held_before_the_card_chooses_nothing_data() {
            return [{ tag: "before Guide", before: true }, { tag: "during the hold", before: false }]
        }
        function test_an_a_held_before_the_card_chooses_nothing(data) {
            start()
            playRacer()
            const w = tc.shell.Window.window
            if (data.before)
                keySender.press(w, Qt.Key_Return)
            guideDown()
            if (!data.before)
                keySender.press(w, Qt.Key_Return)
            tryVerify(() => ready(), 3000)
            for (let i = 0; i < 3; ++i)
                keySender.press(w, Qt.Key_Return, true)
            keySender.release(w, Qt.Key_Return)
            wait(50)
            verify(!question().shown && ready() && Power.actionCount === 0, "Sleep is not chosen")
            keyClick(Qt.Key_Return)
            tryCompare(Power, "actionCount", 1, 2000, "a new press is")
        }

        // ---- choosing --------------------------------------------------------------------------------------------

        function choose(id) {
            for (let i = 0; i < 3 && card().currentId !== id; ++i)
                keyClick(Qt.Key_Down)
            compare(card().currentId, id)
            keyClick(Qt.Key_Return)
        }

        function test_the_question_and_cancel_data() { return [{ tag: "suspend" }, { tag: "restart" }, { tag: "poweroff" }] }
        function test_the_question_and_cancel(data) {
            start()
            const run = playRacer()
            downloads()
            holdGuide()
            choose(data.tag)
            tryVerify(() => question().shown && find("powerCancel").activeFocus, 2000, "it asks, on Cancel")
            compare(question().action, data.tag)
            tryVerify(() => !card().visible && !find("guideHoldDim").visible, 2000, "the card and the dim give way to its scrim")
            compare(hints(), "accept Select|back Cancel")
            keyClick(Qt.Key_HomePage)
            verify(question().shown, "a short Guide does nothing here")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !question().shown && ready(), 2000, "back on the card")
            compare(card().currentId, data.tag, "on the same row")
            tryCompare(card(), "opacity", 1)
            compare(Power.actionCount, 0)
            verify(frozen(run))
            compare(Session.mockCalls(), ["freeze " + run.instance])
            keyClick(Qt.Key_Escape)
            tryVerify(() => run.app.activeFocus, 2000)
        }

        function confirm() {
            tryVerify(() => find("powerCancel").activeFocus, 2000)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
        }
        // ADR-051: the game sleeps frozen, and the console wakes under the Hub.
        function test_sleep_over_a_game_ends_under_the_hub_data() { return [{ tag: "pause on", pause: true }, { tag: "pause off", pause: false }] }
        function test_sleep_over_a_game_ends_under_the_hub(data) {
            start()
            DeviceSettings.pauseGamesInHub = data.pause
            const run = playRacer()
            downloads()
            holdGuide()
            choose("suspend")
            confirm()
            tryCompare(Power, "lastAction", "suspend")
            tryVerify(() => hubReady() && !card().shown, 2000, "the Hub")
            compare(Session.mockCalls(), data.pause ? ["freeze " + run.instance] : [], "nothing thawed it")
            Session.mockSleep()
            tryVerify(() => frozen(run))
            Session.mockWake()
            wait(100)
            verify(hubReady() && HubKeys.onFront(tc), "it wakes on Resume")
            compare(Session.mockCalls(), ["freeze " + run.instance], "with no Thaw")
        }
        function test_sleep_elsewhere_gives_the_focus_back_data() { return [{ tag: "Home" }, { tag: "picker" }] }
        function test_sleep_elsewhere_gives_the_focus_back(data) {
            if (data.tag === "Home")
                start()
            else
                startAtPicker()
            downloads()
            const on = focusItem()
            holdGuide()
            choose("suspend")
            confirm()
            tryCompare(Power, "lastAction", "suspend")
            tryVerify(() => !card().shown && focusItem() === on, 2000, "not " + focusItem())
            verify(!hub().open)
        }
        function test_switch_profile_never_asks_and_thaws_first() {
            start()
            const run = playRacer()
            holdGuide()
            choose("switch")
            tryCompare(Profiles, "activeProfile", "")
            verify(!question().shown && !card().shown)
            tryVerify(() => find("profileList").activeFocus, 2000, "the picker")
            compare(Session.mockCalls().slice(0, 2), ["freeze " + run.instance, "thaw " + run.instance])
        }

        // ---- a hold over a power question ------------------------------------------------------------------------

        function test_a_hold_over_a_power_question_cancels_it_data() { return [{ tag: "card" }, { tag: "hub" }, { tag: "page" }] }
        function test_a_hold_over_a_power_question_cancels_it(data) {
            start()
            downloads()
            let asks = question()
            if (data.tag === "card") {
                holdGuide()
                choose("poweroff")
            } else if (data.tag === "hub") {
                openHub()
                hub().powerRequested("poweroff")
            } else {
                tc.shell.openPage("power")
                tryVerify(() => find("powerSuspend").activeFocus, 2000)
                keyClick(Qt.Key_Return)
                asks = find("powerConfirmDialog")
            }
            tryVerify(() => asks.shown && find("powerCancel") !== null && asks.activeFocus, 2000, "it asks")
            guideDown()
            tryVerify(() => find("guideHoldRing").visible, 2000, "the ring shows over the question")
            verify(!ready())
            tryVerify(() => ready(), 3000, "the card")
            guideUp()
            verify(!asks.shown && !question().shown && !hub().open, "and nothing else")
            compare(Power.actionCount, 0)
            keyClick(Qt.Key_Escape)
            tryVerify(() => (data.tag === "page" ? find("powerSuspend") : find("homePlay")).activeFocus, 2000, "not " + focusItem())
        }

        // ---- where it opens --------------------------------------------------------------------------------------

        // The Hub's panel leaves the ring its place; its scrim stays. A release closes the Hub, a hold replaces it.
        function test_over_the_open_hub_data() { return [{ tag: "let go early", early: true }, { tag: "held", early: false }] }
        function test_over_the_open_hub(data) {
            start()
            const run = playRacer()
            openHub()
            tryVerify(() => frozen(run))
            const panel = find("guidePanel")
            tryVerify(() => panel.mapToItem(tc.shell, 0, 0).x > 0, 2000)
            guideDown()
            tryVerify(() => find("guideHoldRing").visible, 2000)
            tryVerify(() => panel.mapToItem(tc.shell, panel.width, 0).x <= 0.5, Theme.guideHoldMs, "the panel slides out")
            verify(hub().open && hub().opacity === 1, "the scrim stays")
            verify(!find("guideHoldDim").visible, "and there is no second dim")
            if (data.early) {
                guideUp()
                tryVerify(() => !hub().open && run.app.activeFocus && !frozen(run), 2000, "the game runs")
                verify(!card().shown)
            } else {
                tryVerify(() => ready(), 3000)
                guideUp()
                verify(!hub().open)
                compare(hints(), "accept Select|back Resume")
                compare(Session.mockCalls(), ["freeze " + run.instance], "no thaw between")
                keyClick(Qt.Key_Escape)
                tryVerify(() => run.app.activeFocus && !frozen(run), 2000)
            }
            compare(Session.mockCalls(), ["freeze " + run.instance, "thaw " + run.instance])
        }
        // A hold that ends with nothing opened puts the panel back.
        function test_the_hubs_panel_comes_back_after_a_cancelled_hold() {
            start()
            openHub()
            guideDown()
            tryVerify(() => find("guideHoldRing").visible, 2000)
            find("guideHold").cancel()
            const panel = find("guidePanel")
            tryVerify(() => panel.mapToItem(tc.shell, 0, 0).x > 0, 2000)
            verify(hubReady())
        }
        function test_over_the_notifications_of_the_hub() {
            start()
            openHub()
            Notifications.show("One", "info")
            tryVerify(() => NotificationCentre.count === 1, 2000)
            keyClick(Qt.Key_PageDown)
            compare(hub().currentTab, "notifications")
            keyClick(Qt.Key_Menu)
            tryVerify(() => find("optionsMenu").shown, 2000)
            holdGuide()
            verify(!hub().open && !find("optionsMenu").shown, "an item's menu goes with the Hub")
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("homePlay").activeFocus, 2000)
        }

        function test_over_a_dialog_data() { return [{ tag: "Home", game: false }, { tag: "game", game: true }] }
        function test_over_a_dialog(data) {
            start()
            if (data.game)
                playRacer()
            const dialog = createTemporaryObject(dialogComponent, find("modalLayer"))
            dialog.open("custom")
            keyClick(Qt.Key_Right)
            const on = findChild(dialog, "powerConfirm")
            tryVerify(() => on.activeFocus, 2000)
            keyClick(Qt.Key_HomePage)
            wait(50)
            verify(!hub().open && !card().shown && on.activeFocus, "a short press does nothing")
            tryVerify(() => !find("guideHoldDim").visible, 2000, "and its dim goes again")
            holdGuide()
            verify(dialog.shown, "the dialog waits under it")
            compare(hints(), "accept Select|back Back")
            keyClick(Qt.Key_Escape)
            tryVerify(() => on.activeFocus, 2000, "on the same button, not " + focusItem())
            verify(dialog.shown && !card().shown)
        }

        function test_over_the_keyboard() {
            start()
            const keyboard = createTemporaryObject(keyboardComponent, find("modalLayer"), { u: tc.shell.u })
            keyboard.open("Name", "Ruya", {})
            tryVerify(() => keyboard.activeFocus, 2000)
            const on = focusItem()
            holdGuide()
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Escape)
            tryVerify(() => focusItem() === on, 2000)
            compare(keyboard.text, "Ruya", "unchanged")
        }

        function test_over_the_picker_and_its_pin_pad() {
            startAtPicker()
            const list = focusItem()
            keyClick(Qt.Key_HomePage)
            wait(50)
            verify(!hub().open && !card().shown && focusItem() === list, "a short press does nothing here")
            holdGuide()
            compare(ids(), ["suspend", "restart", "poweroff"], "nobody to switch from")
            verify(!find("powerCardDivider").visible)
            compare(hints(), "accept Select|back Back")
            keyClick(Qt.Key_Escape)
            tryVerify(() => focusItem() === list, 2000)

            find("pinPad").open(Profiles.profiles.find(p => p.hasPin))
            tryVerify(() => find("pinPad").shown && find("pinPad").activeFocus, 2000)
            keyClick(Qt.Key_1)
            keyClick(Qt.Key_2)
            const key = focusItem()
            holdGuide()
            keyClick(Qt.Key_3)
            keyClick(Qt.Key_Escape)
            tryVerify(() => focusItem() === key, 2000, "on the same key")
            compare(find("pinPad").entered, "12", "with what was typed")
        }

        // ---- what lies under the card takes the focus by itself ----------------------------------------------------

        // The keys are still the card's, and Back goes to `back()`.
        function verifyTheCardKeeps(back) {
            wait(50)
            verify(ready(), "the card has the focus, not " + focusItem())
            const on = card().current
            keyClick(Qt.Key_Down)
            compare(card().current, on + 1, "Down moves on the card")
            keyClick(Qt.Key_Escape)
            verify(!card().shown)
            tryVerify(() => back(), 2000, "not " + focusItem())
        }
        // The screen saver closes the PIN pad.
        function test_the_saver_closes_the_pin_pad_under_the_card() {
            startAtPicker()
            find("pinPad").open(Profiles.profiles.find(p => p.hasPin))
            tryVerify(() => find("pinPad").activeFocus, 2000)
            holdGuide()
            IdleClock.saverStarted()
            tryVerify(() => !find("pinPad").shown)
            verifyTheCardKeeps(() => find("profileList").activeFocus)
        }
        function test_a_dialog_closes_under_the_card_data() { return [{ tag: "card", asks: false }, { tag: "its question", asks: true }] }
        function test_a_dialog_closes_under_the_card(data) {
            start()
            const dialog = createTemporaryObject(dialogComponent, find("modalLayer"))
            dialog.open("custom")
            downloads()
            holdGuide()
            if (data.asks) {
                choose("restart")
                tryVerify(() => findChild(question(), "powerCancel").activeFocus, 2000)
            }
            dialog.close()
            wait(50)
            if (data.asks) {
                verify(question().activeFocus, "the question keeps the keys, not " + focusItem())
                keyClick(Qt.Key_Escape)
                tryVerify(() => ready(), 2000, "after the question, not " + focusItem())
            }
            verifyTheCardKeeps(() => find("homePlay").activeFocus)
        }
        // A window that comes or goes behind a dialog does not change where Back goes: the dialog is still on top.
        function test_a_window_changes_under_a_dialog_and_the_card() {
            start()
            playRacer()
            const dialog = createTemporaryObject(dialogComponent, find("modalLayer"))
            dialog.open("custom")
            const on = focusItem()
            holdGuide()
            const second = createTemporaryObject(appComponent, host, { appId: "org.example.Racer" })
            tc.shell.addApp(second, "p2")
            second.forceActiveFocus()           // as a window that takes the focus by itself
            wait(50)
            verify(ready(), "not " + focusItem())
            tc.shell.removeApp(second)
            wait(50)
            verify(ready(), "not " + focusItem())
            keyClick(Qt.Key_Escape)
            tryVerify(() => focusItem() === on, 2000, "back on the dialog, not " + focusItem())
        }
        // What had the focus is gone and nobody is signed in: the picker has the keys.
        function test_back_goes_to_the_picker_when_its_place_is_gone() {
            startAtPicker()
            find("pinPad").open(Profiles.profiles.find(p => p.hasPin))
            tryVerify(() => find("pinPad").activeFocus, 2000)
            holdGuide()
            find("pinPad").shown = false
            tryVerify(() => !find("pinPad").visible, 2000)
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("profileList").activeFocus, 2000, "not " + focusItem())
        }

        // A repeat of Guide, or a tap that closes the card, does not make it forget the ROM door card under it.
        function test_a_guide_repeat_keeps_the_hint_over_a_rom_door_card() {
            start()
            playRacer()
            tc.shell.guideOverRomDoor = true
            card().open()
            guideDown()
            keySender.press(tc.shell.Window.window, Qt.Key_HomePage, true)
            verify(tc.shell.guideOverRomDoor)
            compare(hints(), "accept Select|back Back")
            guideUp()
        }

        function test_the_performance_readout_goes_under_the_card() {
            start()
            playRacer()
            DeviceSettings.setPerformanceOverlay("p2", true)
            tryVerify(() => find("perfOverlay").shown, 2000)
            holdGuide()
            verify(!find("perfOverlay").shown)
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("perfOverlay").shown, 2000)
        }

        // The game goes on starting under the card and is paused as its window comes.
        function test_over_a_launch() {
            start()
            const instance = launch("org.example.Racer")
            verify(tc.shell.launching)
            holdGuide()
            compare(hints(), "accept Select|back Back")
            verify(find("hintBar").dark, "the splash is the game's picture")
            compare(Session.mockCalls(), [])
            const run = windowOf(instance, "org.example.Racer")
            tryVerify(() => frozen(run), 2000)
            verify(ready() && !tc.shell.launching)
            compare(hints(), "accept Select|back Resume")
            keyClick(Qt.Key_Escape)
            tryVerify(() => run.app.activeFocus && !frozen(run), 2000)
        }

        function test_nothing_opens_over_data() { return [{ tag: "resolution" }, { tag: "heat" }, { tag: "who" }] }
        function test_nothing_opens_over(data) {
            start()
            playRacer()
            const up = data.tag === "heat" ? find("thermalNotice") : data.tag === "who" ? prompt() : find("modeConfirm")
            if (data.tag === "heat")
                Thermal.mockSet("mock:cpu", "cpu", 96, "critical")
            else if (data.tag === "who")
                Input.mockPadButton(host.dualSense, "south")
            else
                up.shown = true
            tryVerify(() => up.shown, 2000)
            guideDown()
            verify(!find("guideHold").active)
            wait(Theme.guideHoldMs + 100)
            verify(!card().shown && !hub().open)
        }

        // The heat notice comes over the open card and hands the keys back to it, or to its question.
        function test_the_heat_notice_over_the_card_data() { return [{ tag: "card", asks: false }, { tag: "question", asks: true }] }
        function test_the_heat_notice_over_the_card(data) {
            start()
            downloads()
            holdGuide()
            if (data.asks) {
                choose("restart")
                tryVerify(() => find("powerCancel").activeFocus, 2000)
            }
            Thermal.mockSet("mock:cpu", "cpu", 96, "critical")
            tryVerify(() => find("thermalNoticeOk").activeFocus, 2000)
            keyClick(Qt.Key_Return)
            tryVerify(() => data.asks ? question().activeFocus : ready(), 2000, "not " + focusItem())
        }

        // Everything that closes the card, under everything that can lie over it, wherever it was opened: the card and its
        // question go together, a notice keeps the keys, and when that closes they are where the player is.
        function test_the_card_closes_under_what_is_on_top_data() {
            const rows = []
            for (const top of ["card", "question", "heat", "question, heat", "resolution", "question, resolution", "question, resolution, heat"]) {
                rows.push({ tag: "picker, nothing left: " + top, ground: "picker", closer: "empty", top: top })
                for (const ground of ["Home", "game"]) {
                    rows.push({ tag: ground + ", pad: " + top, ground: ground, closer: "pad", top: top })
                    rows.push({ tag: ground + ", sign-out: " + top, ground: ground, closer: "sign-out", top: top })
                }
            }
            for (const top of ["question", "question, heat"])
                rows.push({ tag: "the Hub's choices, sign-out: " + top, ground: "Hub", closer: "sign-out", top: top })
            return rows
        }
        function test_the_card_closes_under_what_is_on_top(data) {
            const has = what => data.top.split(", ").includes(what)
            if (data.ground === "picker")
                startAtPicker()
            else
                start()
            const run = data.ground === "game" ? playRacer() : null
            Session.mockIgnoreStop(true)                // the heat notice stops the game; it is still there
            if (has("question"))
                downloads()
            if (data.ground === "Hub") {
                openHub()
                tc.shell.choosePower("poweroff")        // as the row of its power choices
            } else {
                holdGuide()
                if (has("question"))
                    choose("poweroff")
            }
            if (has("question"))
                tryVerify(() => question().activeFocus, 2000)
            if (has("resolution"))
                find("modeConfirm").shown = true
            if (has("heat"))
                Thermal.mockSet("mock:cpu", "cpu", 96, "critical")
            const notice = has("heat") ? find("thermalNotice") : has("resolution") ? find("modeConfirm") : null
            if (notice)
                tryVerify(() => notice.activeFocus, 2000, "the notice has the keys, not " + focusItem())

            if (data.closer === "empty")
                Power.mockSetCapabilities("na", "na", "na")
            else if (data.closer === "pad")
                Input.mockRemoveDevice(host.xbox)
            else
                Profiles.lock()
            tryVerify(() => !card().shown && !question().shown, 2000, "card " + card().shown + ", question " + question().shown)
            wait(50)
            if (notice) {
                verify(notice.shown && notice.activeFocus, "the notice keeps the keys, not " + focusItem())
                if (has("heat"))
                    keyClick(Qt.Key_Return)
                if (has("resolution")) {
                    if (has("heat"))
                        tryVerify(() => find("modeConfirm").activeFocus, 2000, "the notice under it, not " + focusItem())
                    find("modeConfirm").shown = false
                }
            }
            tryVerify(() => {
                if (data.closer !== "pad")
                    return find("profileList").activeFocus
                if (!run)
                    return find("homePlay").activeFocus
                return has("heat") ? run.app.activeFocus : hubReady()       // no Hub over a game the heat is closing
            }, 2000, "not " + focusItem())
        }

        // ---- the pads --------------------------------------------------------------------------------------------

        function test_player_1s_pad_goes_away_data() {
            return [{ tag: "game", game: true, asks: false }, { tag: "game, question", game: true, asks: true }, { tag: "Home", game: false, asks: false }]
        }
        function test_player_1s_pad_goes_away(data) {
            start()
            const run = data.game ? playRacer() : null
            holdGuide()
            if (data.asks) {
                choose("poweroff")
                tryVerify(() => question().shown, 2000)
            }
            Input.mockRemoveDevice(host.xbox)
            tryVerify(() => !card().shown && !question().shown, 2000, "the card closes")
            if (data.game) {
                tryVerify(() => hubReady(), 2000, "the Hub over the paused game")
                verify(frozen(run))
                compare(Session.mockCalls(), ["freeze " + run.instance])
            } else {
                tryVerify(() => find("homePlay").activeFocus, 2000)
                verify(!hub().open)
            }
        }

        function test_whos_playing_waits_for_the_card() {
            start()
            playRacer()
            holdGuide()
            Input.mockPadButton(host.dualSense, "south")
            wait(100)
            verify(!prompt().shown && ready())
            keyClick(Qt.Key_Escape)
            tryVerify(() => prompt().shown, 2000, "then it asks")
        }

        function test_a_sign_out_closes_the_card() {
            start()
            holdGuide()
            Profiles.lock()
            tryVerify(() => !card().shown && find("profileList").activeFocus, 2000)
        }

        // ---- hints over a game (04 §5.14) ------------------------------------------------------------------------

        function test_the_hints_over_a_game_are_dark_on_every_theme_data() {
            return ["dreamglass", "midnight", "aurora", "ember", "daylight"].map(t => ({ tag: t }))
        }
        function test_the_hints_over_a_game_are_dark_on_every_theme(data) {
            DeviceSettings.theme = data.tag
            start()
            tryVerify(() => Qt.colorEqual(Theme.background, Themes.byKey(data.tag).background), 5000)
            playRacer()
            holdGuide()
            const bar = find("hintBar")
            const shade = find("hintShade")
            const glyph = findChild(bar, "hint_accept").children[0]
            verify(bar.dark && shade.dark)
            verify(Qt.colorEqual(glyph.color, Theme.inkLight))
            verify(Qt.colorEqual(shade.gradient.stops[3].color, Themes.byKey("dreamglass").background))
            verify(Qt.colorEqual(find("versionTag").color, Theme.inkLight), "the version tag lies on the shade too")
            choose("restart")
            tryVerify(() => question().shown, 2000)
            verify(!bar.dark, "under the question the theme's own")
            verify(Qt.colorEqual(shade.gradient.stops[3].color, Theme.background))
        }

        // ---- screenshots -----------------------------------------------------------------------------------------

        function test_zz_screenshots_data() {
            const out = []
            const add = (scene, theme, lang, h) => out.push({ tag: scene + "-" + theme + "-" + lang + "-" + h, scene: scene, theme: theme, lang: lang, h: h })
            for (const scene of ["game", "home", "ask"])
                for (const theme of ["dreamglass", "daylight"])
                    for (const lang of ["en", "tr"])
                        for (const h of [1080, 720])
                            add(scene, theme, lang, h)
            for (const scene of ["who", "dialog", "nosleep"])
                for (const lang of ["en", "tr"])
                    add(scene, "dreamglass", lang, 1080)
            for (const h of [1080, 720])
                add("launch", "daylight", "en", h)
            add("launch", "dreamglass", "en", 1080)
            add("game", "midnight", "en", 1080)
            add("hub-hold", "dreamglass", "en", 1080)
            return out
        }
        function test_zz_screenshots(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            host.width = data.h * 16 / 9
            host.height = data.h
            DeviceSettings.theme = data.theme
            DeviceSettings.language = data.lang
            if (data.scene === "who")
                startAtPicker()
            else
                start()
            if (["game", "ask", "nosleep", "hub-hold"].includes(data.scene))
                playRacer()
            else if (data.scene === "launch")
                launch("org.example.Racer")
            else if (data.scene === "dialog")
                createTemporaryObject(dialogComponent, find("modalLayer"), { u: tc.shell.u }).open("custom")
            if (data.scene === "nosleep") {
                Power.mockSetCapabilities("no", "yes", "yes")
                tryVerify(() => !Power.canSuspend)
            }
            wait(1200)
            if (data.scene === "hub-hold") {
                openHub()
                wait(500)
                guideDown()
                tryVerify(() => find("guideHold").clock.heldMs >= 650, 2000)
            } else {
                holdGuide()
                if (data.scene === "ask")
                    choose("poweroff")
                wait(700)
            }
            grabImage(tc.shell).save(shotsDir + "/power-card-" + data.tag + ".png")
        }
    }
}
