import QtQuick
import QtTest
import RuyaShell
import "support"
import "HubKeys.js" as HubKeys

// The Ruya Hub's Apps tab (02 §1.6, 04 §5.11, RUY-2034): a row for each running app, its Options menu and the Home button. One test
// or more per rule of 02 §1.6 "Focus and Back" (rule_1 ... rule_7), then the order, the texts, the scrolling and the pictures. The
// frame round it is tst_hub_frame's, the freezing tst_hub_pause's. Signs in as "Ada" (p2).
Item {
    id: host
    width: 1920
    height: 1080

    readonly property string racer: "app:org.example.Racer"
    readonly property string puzzle: "app:org.example.Puzzle"
    readonly property string hopper: "app:org.example.Platformer"

    Component {
        id: shellComponent
        Shell { version: "test"; focus: true }
    }
    Component {
        id: appComponent
        Rectangle {
            property string appId: "org.example.Racer"
            property int pid: 0
            property int keysSeen: 0
            color: "steelblue"
            Keys.onPressed: event => { ++keysSeen; event.accepted = true }
            Rectangle { anchors { left: parent.left; right: parent.right; bottom: parent.bottom } height: parent.height / 3; color: "darkgreen" }
            Rectangle { x: parent.width * 0.55; y: parent.height * 0.2; width: parent.width * 0.2; height: width; radius: width / 2; color: "gold" }
        }
    }
    SignalSpy { id: launchedSpy; target: Session; signalName: "launchFinished" }

    TestCase {
        id: tc
        name: "HubApps"
        when: windowShown

        property Shell shell: null

        function find(name) { return findChild(tc.shell, name) }
        function hub() { return find("systemPanel") }
        function bar() { return find("hubTabBar") }
        function menu() { return find("optionsMenu") }
        function rowIds() { return menu().rows.map(r => r.id) }
        function rowFocused(key) { return find("quickMenuItem_" + key)?.focused === true }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            Library.resetMockForTests("")
            Usage.mockReset()
            DeviceSettings.pauseGamesInHub = true
            Session.mockReset()
            Network.mockReset()
            Audio.mockReset()
            Power.mockReset()
            Input.mockResetDevices()
            NotificationCentre.mockReset()
            Profiles.resetMockForTests("seeded")
            launchedSpy.clear()
            clearToasts()
        }
        function cleanup() {
            Usage.mockReset()
            Session.mockFailFreeze(false)
            Session.mockStopDelay(0)
            Theme.motionFactor = 1.0
            DeviceSettings.reducedMotion = false
            DeviceSettings.language = "en"
            DeviceSettings.theme = "dreamglass"
            DeviceSettings.overscan = 0.05
            Display.setUiScale(0)
            Session.mockDelayPidAnswers(0)
            Power.mockReset()
            Audio.mockReset()
            NotificationCentre.mockReset()
            clearToasts()
        }
        function clearToasts() {
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }

        function start(width, height) {
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(shellComponent, host, { width: width ?? 1920, height: height ?? 1080 })
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            tryVerify(() => find("profileList").activeFocus, 2000, "picker has focus on start")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(Profiles, "activeProfile", "p2")
            tryVerify(() => Library.available && find("homePlay") !== null && find("homePlay").activeFocus, 3000, "Play takes focus after sign-in")
            tryVerify(() => Input.players.length === 1, 2000, "player 1 is seated")
        }
        function play(appId) {
            const n = launchedSpy.count
            Session.launch(appId, "p2")
            tryCompare(launchedSpy, "count", n + 1)
            tryVerify(() => Session.running.some(r => r.appId === appId && r.state === "running"))
            const app = createTemporaryObject(appComponent, host, { appId: appId })
            tc.shell.addApp(app, "p2")
            tryVerify(() => app.activeFocus, 2000, appId + " is in front")
            return app
        }
        function openHub() {
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemActions").activeFocus, 2000, "the Hub opens")
            tryCompare(hub(), "settled", true)
        }
        function setSize(percent, overscan) {
            DeviceSettings.overscan = overscan
            Display.setUiScale(percent)
            tryCompare(Theme, "uiScale", percent / 100)
        }
        function hints() { return find("hintBar").hints.map(h => (h.action ?? h.actions.join("_")) + " " + h.text) }
        function place(item) {
            const at = item.mapToItem(tc.shell, 0, 0)
            return [at.x, at.y, item.width, item.height].map(v => Math.round(v * 100) / 100)
        }

        function run(key) { return Session.running.find(r => "app:" + r.appId === key && (r.parent ?? "") === "") }
        function rowText(key, part) { return findChild(HubKeys.rowOf(tc, key), part).text }
        // Turbo Racer, Block Puzzle, then Pixel Hopper in front.
        function threeGames() {
            const games = { racer: play("org.example.Racer"), puzzle: play("org.example.Puzzle"), hopper: play("org.example.Platformer") }
            return games
        }
        function goHome() {
            openHub()
            HubKeys.goTo(tc, "home")
            keyClick(Qt.Key_Return)
            tryVerify(() => !tc.shell.appOpen && !hub().visible, 2000, "Home")
        }
        function startedAgo(key, seconds) { hub().apps = tc.shell.hubApps.map(a => a.key === key ? Object.assign({}, a, { started: Date.now() / 1000 - seconds }) : a) }

        // ---- rule 1: where it opens, and A ------------------------------------------------------------------------------

        function test_rule_1_it_opens_on_the_app_in_front_and_a_resumes_or_switches() {
            start()
            const games = threeGames()
            openHub()
            compare(hub().itemKeys, [host.hopper, host.puzzle, host.racer, "home"], "the app in front, then the last used first")
            compare(hub().currentKey, host.hopper)
            verify(HubKeys.onFront(tc))
            compare(host.Window.activeFocusItem.objectName, "quickMenuItem_" + host.hopper, "the VM's app check counts these in the compositor's log")
            compare(hints(), ["accept Resume", "options Options", "tabPrev_tabNext Tabs"], "B says nothing A does not say")
            keyClick(Qt.Key_Return)
            tryVerify(() => games.hopper.activeFocus && !hub().open, 2000, "A resumes")
            openHub()
            HubKeys.goTo(tc, host.racer)
            compare(hints(), ["accept Switch", "options Options", "back Resume", "tabPrev_tabNext Tabs"])
            keyClick(Qt.Key_Return)
            tryVerify(() => games.racer.activeFocus && !hub().open, 2000, "A switches")
            openHub()
            compare(hub().itemKeys, [host.racer, host.hopper, host.puzzle, "home"], "the one used last is the second now")
        }
        function test_rule_1_with_no_app_in_front_it_opens_on_the_first_row() {
            start()
            threeGames()
            goHome()
            openHub()
            compare(hub().itemKeys, [host.hopper, host.puzzle, host.racer], "the last used first, and no Home over Home")
            compare(hub().currentKey, host.hopper)
            compare(hints(), ["accept Switch", "options Options", "back Close", "tabPrev_tabNext Tabs"])
        }
        // A tap on A right after Guide: it acts on the release, and no menu opens.
        function test_a_tap_right_after_guide_resumes_and_opens_no_menu() {
            start()
            const app = play("org.example.Racer")
            keyClick(Qt.Key_HomePage)
            keyPress(Qt.Key_Return)
            verify(hub().open, "the press alone does nothing")
            keyRelease(Qt.Key_Return)
            verify(!hub().open)
            tryVerify(() => app.activeFocus, 2000)
            wait(Theme.longPressMs + 100)
            verify(!menu().shown)
        }

        // ---- rule 2: the Options menu -----------------------------------------------------------------------------------

        function test_rule_2_menu_opens_the_options_and_b_or_menu_closes_them_data() { return [{ tag: "B", key: Qt.Key_Escape }, { tag: "Menu", key: Qt.Key_Menu }] }
        function test_rule_2_menu_opens_the_options_and_b_or_menu_closes_them(data) {
            start()
            threeGames()
            openHub()
            HubKeys.openOptions(tc, host.puzzle)
            compare(menu().title, "Block Puzzle")
            compare(menu().rows.map(r => r.label + " " + r.icon), ["Switch to play_arrow", "Close app close", "Details info"])
            compare(hints(), ["accept Select", "back Close"])
            const row = HubKeys.rowOf(tc, host.puzzle)
            verify(row.anchored && !row.ringed, "the row stays marked, the ring is the menu's")
            keyClick(data.key)
            verify(!menu().shown && hub().open)
            tryVerify(() => row.ringed && !row.anchored, 2000, "back on the row")
            compare(hub().currentKey, host.puzzle)
            HubKeys.openOptions(tc, host.hopper)
            compare(menu().rows[0].label, "Resume", "the app in front")
        }
        function test_rule_2_holding_a_opens_the_options_and_its_release_does_nothing() {
            start()
            play("org.example.Racer")
            openHub()
            const row = HubKeys.rowOf(tc, host.racer), ring = findChild(row, "hubHoldRing"), mark = findChild(row, "hubOptionsMark")
            verify(mark.shown && !ring.shown, "the mark says that there is a menu")
            keyPress(Qt.Key_Return)
            tryVerify(() => ring.shown && !mark.shown, 2000, "the ring takes the mark's place")
            tryVerify(() => menu().shown, 2000)
            keyRelease(Qt.Key_Return)
            verify(menu().shown && hub().open, "the release chooses nothing")
            keyClick(Qt.Key_Return)
            tryVerify(() => !hub().open, 2000, "Resume, its first row")
        }
        // The hold belongs to one row.
        function test_a_hold_ends_when_the_focus_moves_data() { return [{ tag: "to the next row", key: Qt.Key_Down }, { tag: "to the bar", key: Qt.Key_Up }] }
        function test_a_hold_ends_when_the_focus_moves(data) {
            start()
            threeGames()
            openHub()
            keyPress(Qt.Key_Return)
            keyClick(data.key)
            wait(Theme.longPressMs + 100)
            keyRelease(Qt.Key_Return)
            verify(!menu().shown && hub().open)
            if (data.key === Qt.Key_Up)
                verify(bar().activeFocus)
            else
                compare(hub().currentKey, host.puzzle)
        }
        // The sheet stands right of the panel with its top on the row's, or as low as the hint bar lets it; the dim leaves the row.
        function test_the_options_stand_beside_the_panel() {
            start()
            threeGames()
            openHub()
            const panel = find("guidePanel")
            for (const key of [host.hopper, host.racer]) {
                HubKeys.openOptions(tc, key)
                const row = HubKeys.rowOf(tc, key), at = row.mapToItem(tc.shell, 0, 0)
                compare(menu().placedSide, "right")
                fuzzyCompare(menu().placedX, panel.mapToItem(tc.shell, panel.width, 0).x + Theme.spaceM, 0.5)
                fuzzyCompare(menu().placedX, 880, 1)
                fuzzyCompare(menu().placedY, Math.min(at.y, menu().bottomLimit - Theme.spaceS - menu().sheetHeight), 0.5)
                tryVerify(() => Math.abs(menu().hole.y - at.y) < 0.5 && Math.abs(menu().hole.height - row.height) < 0.5, 2000)
                compare(menu().holeRadius, Theme.radiusL)
                verify(find("modalLayer").z > hub().z && find("modalLayer").z > find("statusTray").z, "over the panel and the tray")
                keyClick(Qt.Key_Escape)
            }
        }
        function test_guide_closes_the_hub_with_its_options_open() {
            start()
            const app = play("org.example.Racer")
            openHub()
            HubKeys.openOptions(tc)
            keyClick(Qt.Key_HomePage)
            verify(!menu().shown && !hub().open)
            tryVerify(() => app.activeFocus, 2000)
        }

        // ---- rule 3: Close app ------------------------------------------------------------------------------------------

        function test_rule_3_closing_the_app_in_front_goes_home_under_the_closing_screen() {
            start()
            threeGames()
            Session.mockStopDelay(300)
            openHub()
            const instance = run(host.hopper).instance
            HubKeys.toClose(tc)
            keyClick(Qt.Key_Return)
            verify(tc.shell.closingScreen && !hub().open)
            verify(Session.mockCalls().includes("stop " + instance))
            tryVerify(() => !tc.shell.closingScreen && !tc.shell.appOpen, 3000, "Home")
        }
        function test_rule_3_closing_another_app_leaves_the_hub_open_data() {
            return [{ tag: "the row now at its place", close: host.puzzle, next: host.racer }, { tag: "the last row, never Home", close: host.racer, next: host.puzzle }]
        }
        function test_rule_3_closing_another_app_leaves_the_hub_open(data) {
            start()
            threeGames()
            Session.mockStopDelay(300)
            openHub()
            const instance = run(data.close).instance
            HubKeys.openOptions(tc, data.close, "close")
            keyClick(Qt.Key_Return)
            verify(!hub().itemKeys.includes(data.close), "the row goes at once")
            compare(hub().currentKey, data.next)
            tryVerify(() => HubKeys.rowOf(tc, data.next).focused, 2000)
            verify(hub().open && !tc.shell.closingScreen)
            verify(Session.mockCalls().includes("stop " + instance))
            tryVerify(() => run(data.close) === undefined, 3000)
            compare(hub().currentKey, data.next)
            verify(HubKeys.rowOf(tc, data.next).focused && hub().open)
        }
        function test_rule_3_closing_the_only_app_goes_to_the_bar() {
            start()
            play("org.example.Racer")
            goHome()
            openHub()
            HubKeys.openOptions(tc, host.racer, "close")
            keyClick(Qt.Key_Return)
            compare(hub().itemKeys, [])
            tryVerify(() => bar().activeFocus, 2000)
            verify(hub().open && find("hubAppsEmpty").visible)
        }

        // ---- rule 4: Details and App options -----------------------------------------------------------------------------

        function test_rule_4_details_and_app_options_open_over_home_and_the_app_stays_frozen_data() {
            return [{ tag: "Details", id: "details", page: "appDetail" }, { tag: "App options", id: "gameOptions", page: "gameOptions" }]
        }
        function test_rule_4_details_and_app_options_open_over_home_and_the_app_stays_frozen(data) {
            Library.resetMockForTests("installations")
            start()
            const item = Library.items.find(i => GameOptions.has(i) && Library.sessionAppId(i.id) !== "")
            const appId = Library.sessionAppId(item.id)
            play(appId)
            const key = "app:" + appId
            openHub()
            tryVerify(() => run(key).frozen === true, 2000)
            HubKeys.openOptions(tc, key)
            compare(rowIds(), ["resume", "close", "details", "gameOptions"])
            compare(menu().rows[3].label, "App options")
            keyClick(Qt.Key_Escape)
            HubKeys.openOptions(tc, key, data.id)
            keyClick(Qt.Key_Return)
            tryVerify(() => !hub().open && tc.shell.currentPage === data.page, 2000)
            compare(tc.shell.currentParams.id, item.id)
            tryVerify(() => tc.shell.slots[0].settled, 3000)
            verify(run(key).frozen, "the app stays frozen")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !tc.shell.pageOpen && !tc.shell.appOpen, 2000, "Back is Home")
            verify(run(key).frozen)
        }

        // ---- rule 5: Home -----------------------------------------------------------------------------------------------

        function test_rule_5_home_is_under_the_last_row_and_up_goes_back_to_it() {
            start()
            threeGames()
            openHub()
            for (const key of [host.puzzle, host.racer, "home", "home"]) {
                keyClick(Qt.Key_Down)
                compare(hub().currentKey, key)
            }
            const home = HubKeys.rowOf(tc, "home")
            tryVerify(() => home.focused, 2000)
            compare(hints(), ["accept Home", "back Resume", "tabPrev_tabNext Tabs"])
            verify(!findChild(home, "hubOptionsMark").shown && findChild(home, "hubActionIcon").visible)
            compare(home.Accessible.name, "Home")
            verify(home.activeFocus, "what a screen reader reads is Home, not the last row")
            keyClick(Qt.Key_Menu)
            verify(!menu().shown, "it has no options")
            keyClick(Qt.Key_Up)
            compare(hub().currentKey, host.racer, "Up is the last row")
            verify(HubKeys.rowOf(tc, host.racer).focused && !home.focused)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            tryVerify(() => !tc.shell.appOpen && !hub().visible, 2000, "the apps are behind Home")
            compare(Session.running.length, 3)
        }
        // A page under the Hub: Home closes it.
        function test_rule_5_home_over_a_page() {
            start()
            play("org.example.Racer")
            goHome()
            tc.shell.openPage("settings", {})
            tryVerify(() => tc.shell.slots.length === 1 && tc.shell.slots[0].settled, 3000)
            openHub()
            compare(hub().itemKeys, [host.racer, "home"])
            HubKeys.goTo(tc, "home")
            keyClick(Qt.Key_Return)
            tryVerify(() => !tc.shell.pageOpen && !hub().open, 2000)
        }

        // ---- rule 6: an app that ends by itself --------------------------------------------------------------------------

        function test_rule_6_an_app_that_ends_hands_its_place_on_and_its_menu_closes_data() {
            return [{ tag: "on its row", options: false, end: host.puzzle, next: host.racer },
                    { tag: "in its menu", options: true, end: host.puzzle, next: host.racer },
                    { tag: "the last row, in its menu", options: true, end: host.racer, next: host.puzzle }]
        }
        function test_rule_6_an_app_that_ends_hands_its_place_on_and_its_menu_closes(data) {
            start()
            const games = threeGames()
            openHub()
            HubKeys.goTo(tc, data.end)
            if (data.options)
                HubKeys.openOptions(tc, data.end)
            Session.mockEndFromOutside(run(data.end).instance)
            games[data.end === host.puzzle ? "puzzle" : "racer"].destroy()
            tryVerify(() => !hub().itemKeys.includes(data.end), 2000)
            verify(!menu().shown)
            compare(hub().currentKey, data.next)
            tryVerify(() => HubKeys.rowOf(tc, data.next).focused, 2000)
        }
        function test_rule_6_the_only_app_ends_in_its_menu() {
            start()
            const app = play("org.example.Racer")
            goHome()
            openHub()
            HubKeys.openOptions(tc, host.racer)
            Session.mockEndFromOutside(run(host.racer).instance)
            app.destroy()
            tryVerify(() => hub().itemKeys.length === 0, 2000)
            verify(!menu().shown)
            tryVerify(() => bar().activeFocus, 2000, "the bar has the focus")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !hub().open, 2000)
        }
        // Another app's end leaves an open menu alone.
        function test_an_open_menu_stays_when_another_app_ends() {
            start()
            const games = threeGames()
            openHub()
            HubKeys.openOptions(tc, host.racer, "close")
            Session.mockEndFromOutside(run(host.puzzle).instance)
            games.puzzle.destroy()
            tryVerify(() => !hub().itemKeys.includes(host.puzzle), 2000)
            verify(menu().shown && menu().activeFocus)
            compare(menu().currentId, "close")
            compare(hub().currentRow, host.racer)
        }

        // ---- rule 7: B --------------------------------------------------------------------------------------------------

        function test_rule_7_b_closes_the_hub_from_every_row_and_from_home() {
            start()
            const games = threeGames()
            for (const key of [host.hopper, host.puzzle, host.racer, "home"]) {
                openHub()
                HubKeys.goTo(tc, key)
                keyClick(Qt.Key_Escape)
                tryVerify(() => games.hopper.activeFocus && !hub().visible, 2000, key + ": B resumes")
            }
        }

        // ---- the order --------------------------------------------------------------------------------------------------

        // A game that starts under the open Hub comes last; its window makes it the one in front, and no row moves.
        function test_the_order_stays_while_the_hub_is_open() {
            start()
            play("org.example.Racer")
            play("org.example.Puzzle")
            openHub()
            HubKeys.goTo(tc, host.racer)
            const n = launchedSpy.count
            Session.launch("org.example.Platformer", "p2")
            tryCompare(launchedSpy, "count", n + 1)
            const keys = [host.puzzle, host.racer, host.hopper, "home"]
            tryVerify(() => JSON.stringify(hub().itemKeys) === JSON.stringify(keys), 2000, JSON.stringify(hub().itemKeys))
            const app = createTemporaryObject(appComponent, host, { appId: "org.example.Platformer" })
            tc.shell.addApp(app, "p2")
            tryVerify(() => tc.shell.quickMenuApp?.appId === "org.example.Platformer", 2000, "it is in front")
            compare(hub().itemKeys, keys)
            compare(hub().currentKey, host.racer)
            HubKeys.goTo(tc, host.hopper)
            compare(hints()[0], "accept Resume")
            HubKeys.openTab(tc, "audio")
            HubKeys.openTab(tc, "apps")
            compare(hub().itemKeys, keys, "nor with a change of tab")
            keyClick(Qt.Key_Escape)
            tryVerify(() => app.activeFocus && !hub().visible, 2000)
            openHub()
            compare(hub().itemKeys, [host.hopper, host.puzzle, host.racer, "home"], "the next open sorts them")
        }
        // Steam and its running game are one row, paused when the game is.
        function test_steam_and_its_game_are_one_row() {
            start()
            const steamId = "com.valvesoftware.Steam"
            const app = play(steamId)
            const game = Session.mockStartChild(run("app:" + steamId).instance, "steam:70")
            tryVerify(() => Session.running.some(r => r.instance === game && r.state === "running"), 2000)
            openHub()
            compare(hub().itemKeys, ["app:" + steamId, "home"])
            tryVerify(() => HubKeys.frontState(tc) === "Paused", 2000)
            verify(app)
        }

        // ---- the texts --------------------------------------------------------------------------------------------------

        function test_the_state_is_paused_only_when_session1_says_so() {
            start()
            threeGames()
            openHub()
            tryVerify(() => run(host.hopper).frozen === true, 2000)
            compare(rowText(host.hopper, "hubAppState"), "Paused")
            compare(rowText(host.racer, "hubAppState"), "Running", "a game nothing froze runs on behind")
        }
        function test_a_freeze_that_failed_leaves_it_running() {
            start()
            play("org.example.Racer")
            Session.mockFailFreeze(true)
            openHub()
            wait(200)
            compare(HubKeys.frontState(tc), "Running")
        }
        function test_the_time_line_data() {
            return [{ tag: "with a total", ago: 12 * 60, total: 3 * 3600, en: "Open for 12 min · 3 h total", tr: "12 dk süredir açık · toplam 3 sa" },
                    { tag: "without one", ago: 12 * 60, total: 0, en: "Open for 12 min", tr: "12 dk süredir açık" },
                    { tag: "under a minute", ago: 20, total: 3 * 3600, en: "Just started", tr: "Yeni başladı" }]
        }
        function test_the_time_line(data) {
            if (data.total > 0)
                Usage.mockSetData("p2", [{ appId: "org.example.Racer", start: 1000, seconds: data.total, day: "2026-12-01" }], "2026-12-25")
            else
                Usage.mockSetData("p2", [], "2026-12-25")
            start()
            play("org.example.Racer")
            openHub()
            tryVerify(() => Usage.ready, 2000)
            startedAgo(host.racer, data.ago)
            compare(rowText(host.racer, "hubAppTime"), data.en)
            compare(HubKeys.rowOf(tc, host.racer).Accessible.name, "Turbo Racer, " + rowText(host.racer, "hubAppState") + ", " + data.en, "read aloud: name, state, time")
            DeviceSettings.language = "tr"
            tryVerify(() => rowText(host.racer, "hubAppTime") === data.tr, 2000, rowText(host.racer, "hubAppTime"))
        }
        // The ledger counts the session that runs; the row adds nothing to it, so the total does not fall when the app ends.
        function test_the_total_is_the_ledgers_and_nothing_is_added() {
            Usage.mockSetData("p2", [{ appId: "org.example.Racer", start: 1000, seconds: 7200, day: "2026-12-01" },
                                     { appId: "org.example.Racer", start: 90000, seconds: 3600, day: "2026-12-25", open: true }], "2026-12-25")
            start()
            play("org.example.Racer")
            openHub()
            tryVerify(() => Usage.ready, 2000)
            startedAgo(host.racer, 3600)
            compare(rowText(host.racer, "hubAppTime"), "Open for 1 h · 3 h total")
        }
        // One read of the ledger for all rows of an open, whatever their number, and none while the Hub is closed.
        function test_an_open_reads_the_ledger_once() {
            start()
            threeGames()
            const reads = Usage.mockReadCount()
            openHub()
            compare(Usage.mockReadCount(), reads + 1)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !hub().visible, 2000)
            Usage.mockTouch("p2")
            compare(Usage.mockReadCount(), reads + 1)
        }
        function test_a_row_shows_the_cover_or_the_tint_and_the_initial_data() { return [{ tag: "art", art: true }, { tag: "none", art: false }] }
        function test_a_row_shows_the_cover_or_the_tint_and_the_initial(data) {
            if (data.art)
                Library.resetMockForTests("art:" + artFixtures)
            start()
            play("org.example.Racer")
            openHub()
            const cover = findChild(HubKeys.frontRow(tc), "hubAppCover")
            const item = Library.items.find(i => Library.sessionAppId(i.id) === "org.example.Racer")
            compare([cover.width, cover.height, cover.radius], [80, 120, Theme.radiusM])
            compare(cover.picture, CoverArt.pictureOf(item.art, true))
            compare(cover.picture !== "", data.art)
            if (data.art) {
                tryCompare(cover, "imageStatus", Image.Ready)
            } else {
                tryVerify(() => findChild(cover, "artMonogram").visible, 2000)
                compare(findChild(cover, "artMonogram").text, "T")
            }
        }

        // ---- the layout --------------------------------------------------------------------------------------------------

        // Five apps, one of them with a long name: three rows and the top of a fourth, Home stands still while they scroll.
        function fiveApps() {
            for (const id of ["Chess", "Player", "Puzzle", "Platformer", "Racer"])
                play("org.example." + id)
        }
        function test_five_apps_scroll_with_home_fixed() {
            start()
            fiveApps()
            openHub()
            const rows = find("hubRows"), home = HubKeys.rowOf(tc, "home"), at = place(home)
            compare(rows.count, 5)
            fuzzyCompare(rows.height, 546, 0.5)
            compare([at[2], at[3]], [688, 76])
            fuzzyCompare(at[1] + at[3], place(find("hubRegion"))[1] + find("hubRegion").height, 0.5)
            const first = place(rows.itemAtIndex(0)), second = place(rows.itemAtIndex(1))
            compare([first[2], first[3], second[1] - first[1]], [688, 152, 168])
            verify(find("hubMoreBelow").needed)
            for (let i = 1; i <= 5; ++i) {
                keyClick(Qt.Key_Down)
                tryVerify(() => i === 5 || (place(rows.currentItem)[1] >= place(rows)[1] - 0.5
                                            && place(rows.currentItem)[1] + 152 <= place(rows)[1] + rows.height + 0.5), 2000, "row " + i + " is whole")
                compare(place(home), at, "Home stands still")
            }
            compare(hub().currentKey, "home")
            verify(find("hubMoreAbove").needed && !find("hubMoreBelow").needed, "the list stays on its end")
        }
        // The large sizes have no room for a row and a fixed Home: it is the last row then, and whole with the focus on it.
        function test_home_scrolls_with_the_rows_at_the_largest_size() {
            setSize(200, 0.1)
            start()
            threeGames()
            openHub()
            const rows = find("hubRows")
            verify(!hub().tab.list.footFixed)
            compare(rows.count, 4)
            HubKeys.goTo(tc, "home")
            const home = HubKeys.rowOf(tc, "home")
            tryVerify(() => place(home)[1] >= place(rows)[1] - 0.5 && place(home)[1] + home.height <= place(rows)[1] + rows.height + 0.5, 2000)
            keyClick(Qt.Key_Up)
            compare(hub().currentKey, host.racer)
            // A smaller size while it is open keeps the row.
            HubKeys.goTo(tc, "home")
            setSize(100, 0.1)
            verify(hub().tab.list.footFixed)
            compare(hub().currentKey, "home")
            tryVerify(() => HubKeys.rowOf(tc, "home").focused, 2000)
        }
        // The hint shade ends where the panel does: nothing greys its last row.
        function test_the_hint_shade_ends_at_the_panel_data() {
            return [{ tag: "100 %", percent: 100, overscan: 0.05 }, { tag: "200 %, edge 10 %", percent: 200, overscan: 0.1 }]
        }
        function test_the_hint_shade_ends_at_the_panel(data) {
            setSize(data.percent, data.overscan)
            start()
            play("org.example.Racer")
            const shade = find("hintShade")
            openHub()
            tryVerify(() => shade.y >= place(find("guidePanel"))[1] + find("guidePanel").height - 0.5, 2000, "under the panel")
            keyClick(Qt.Key_Escape)
            tryVerify(() => Math.abs(shade.height - tc.shell.marginY - Theme.hintBand(tc.shell.u) - Theme.spaceXxl * tc.shell.u) < 0.5, 2000, "its own height again")
        }
        function test_a_long_name_ends_before_the_mark() {
            start()
            play("org.example.Racer")
            openHub()
            hub().apps = tc.shell.hubApps.map(a => Object.assign({}, a, { title: "Turbo Racer Championship Edition: The Long Road Home" }))
            const row = HubKeys.frontRow(tc), name = findChild(row, "hubAppName"), mark = findChild(row, "hubOptionsMark")
            verify(name.truncated)
            compare(name.lineCount, 1)
            verify(place(name)[0] + name.width <= place(mark)[0])
            fuzzyCompare(place(mark)[0] + mark.width, place(row)[0] + row.width - 26, 0.5)
        }

        // ---- Screenshots (dev.ps1 shots) ---------------------------------------------------------------------------------

        function shot(path) {
            wait(500)
            grabImage(tc.shell).save(path + ".png")
        }
        function again(lang, percent, overscan, width, height) {
            if (tc.shell)
                tc.shell.destroy()
            wait(50)
            init()
            Library.resetMockForTests("art:" + artFixtures)
            Usage.mockSetData("p2", [{ appId: "org.example.Racer", start: 1000, seconds: 3 * 3600, day: "2026-12-01" },
                                     { appId: "org.example.Puzzle", start: 1000, seconds: 26 * 3600, day: "2026-12-01" }], "2026-12-25")
            DeviceSettings.language = lang
            setSize(percent, overscan)
            start(width, height)
        }
        // The rows' ages and one long name: the records are the shell's, but for these.
        function ages() {
            const ago = [12 * 60, 95 * 60, 20, 4 * 3600, 33 * 60]
            hub().apps = tc.shell.hubApps.map((a, i) => Object.assign({}, a, { started: Date.now() / 1000 - ago[i] },
                                                                      i === 3 ? { title: "The Quite Long Chronicle of Every Little Town" } : {}))
        }
        function boards(to, tag) {
            play("org.example.Puzzle")
            play("org.example.Racer")
            openHub()
            tryVerify(() => HubKeys.frontState(tc) !== "" && run(host.racer).frozen, 2000)
            ages()
            shot(to + "apps" + tag)
            HubKeys.goTo(tc, host.puzzle)
            shot(to + "second" + tag)
            HubKeys.openOptions(tc, host.puzzle)
            shot(to + "options-other" + tag)
            keyClick(Qt.Key_Escape)
            HubKeys.openOptions(tc, host.racer)
            shot(to + "options" + tag)
            keyClick(Qt.Key_Escape)
            HubKeys.goTo(tc, "home")
            shot(to + "home-button" + tag)
            keyClick(Qt.Key_Return)
            tryVerify(() => !tc.shell.appOpen && !hub().visible, 2000)
            openHub()
            ages()
            shot(to + "behind" + tag)
        }
        function test_zz_screenshots_boards() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const to = shotsDir + "/hub-apps-"
            for (const lang of ["en", "tr"]) {
                for (const size of [[1920, 1080], [1280, 720]]) {
                    const tag = "-" + lang + "-" + size[1]
                    again(lang, 100, 0.05, size[0], size[1])
                    boards(to, tag)
                    again(lang, 100, 0.05, size[0], size[1])
                    fiveApps()
                    openHub()
                    ages()
                    shot(to + "many" + tag)
                    HubKeys.goTo(tc, hub().itemKeys[3])
                    shot(to + "many-long-name" + tag)
                    HubKeys.goTo(tc, "home")
                    shot(to + "many-home" + tag)
                    again(lang, 100, 0.05, size[0], size[1])
                    play("org.example.Player")
                    openHub()
                    ages()
                    shot(to + "app" + tag)
                }
            }
        }
        function test_zz_screenshots_large_sizes() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const to = shotsDir + "/hub-apps-"
            for (const lang of ["en", "tr"]) {
                for (const size of [[150, 0.05], [200, 0.1]]) {
                    again(lang, size[0], size[1])
                    boards(to, "-" + lang + "-" + size[0] + "-edge-" + size[1] * 100)
                }
            }
        }
    }
}
