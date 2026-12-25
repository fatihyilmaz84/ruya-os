import QtQuick
import QtTest
import RuyaShell
import "support"
import "HubKeys.js" as HubKeys

// The Ruya Hub over an app and over Home (02 §1.6): what Guide opens, how it fits, and its Settings & power tab. The frame,
// its tabs and their keys are tst_hub_frame's, the rows of the Apps tab tst_hub_apps'. Controller keys only. Signs in as "Ada" (p2).
Item {
    id: host
    width: 1280
    height: 720

    // A 1080p screen inside the 720p test window (the fit test): the shell sizes itself from its parent.
    Item {
        id: bigHost
        width: 1920
        height: 1080
    }

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    Component { id: probeComponent; PointerProbe {} }

    // A window of an app that takes every key, like a game.
    Component {
        id: appComponent
        Item {
            objectName: "standInApp"
            property string appId: "org.example.Racer"
            Keys.onPressed: event => event.accepted = true
        }
    }

    // A "game" with something to look at behind the Hub (screenshots).
    Component {
        id: pictureAppComponent
        Rectangle {
            objectName: "standInApp"
            property string appId: "org.example.Racer"
            color: "steelblue"
            Keys.onPressed: event => event.accepted = true
            Rectangle { anchors { left: parent.left; right: parent.right; bottom: parent.bottom } height: parent.height / 3; color: "darkgreen" }
            Rectangle { x: parent.width * 0.55; y: parent.height * 0.2; width: parent.width * 0.2; height: width; radius: width / 2; color: "gold" }
        }
    }

    // The Hub alone, at the size Shell gives it in this window (u = height / 1080), over a paused game.
    Component {
        id: menuComponent
        QuickMenu {
            anchors.fill: parent
            u: height / 1080
            marginX: 40
            marginY: 40
            open: true
            hasApp: true
            homeOffered: true
            apps: [HubKeys.appRecord("org.example.Racer", "Turbo Racer", { front: true, frozen: true })]
        }
    }

    SignalSpy { id: launchedSpy; target: Session; signalName: "launchFinished" }

    TestCase {
        id: tc
        name: "QuickHub"
        when: windowShown

        property Shell shell: null

        function find(name) { return findChild(tc.shell, name) }

        function start(parentItem) {
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(shellComponent, parentItem ?? host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            tryVerify(() => find("profileList").activeFocus, 2000, "picker has focus on start")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(Profiles, "activeProfile", "p2")
            tryVerify(() => Library.available)
            tryVerify(() => Library.items.length === 10)
            tryVerify(() => find("homePlay").activeFocus, 2000, "Play takes focus after sign-in")
        }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.reducedMotion = false
            Library.resetMockForTests("")
            Session.mockReset()
            Network.mockReset()
            Bluetooth.mockReset()
            Audio.mockReset()
            Power.mockReset()
            launchedSpy.clear()
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }

        function cleanup() {
            DeviceSettings.reducedMotion = false
            DeviceSettings.language = "en"
            host.width = 1280
            host.height = 720
            Display.setUiScale(0)
            Power.mockReset()
            Batteries.mockReset()   // a battery test's devices must not toast low into the next test's centre
        }

        // Play on the hero (Turbo Racer), the answer, and the app's window: the app item is returned focused.
        function playRacer(component) {
            keyClick(Qt.Key_Return)
            tryCompare(launchedSpy, "count", 1)
            tryVerify(() => Session.running.length === 1)
            const app = createTemporaryObject(component ?? appComponent, host)
            verify(app)
            tc.shell.addApp(app, "p2")
            tryVerify(() => app.activeFocus, 2000, "the app takes the focus")
            return app
        }

        // Another game started for Ada, with its window: the newest window is in front.
        function launchOther(appId, component) {
            const n = launchedSpy.count
            Session.launch(appId, "p2")
            tryCompare(launchedSpy, "count", n + 1)
            tryVerify(() => Session.running.some(r => r.appId === appId && r.state === "running"))
            const app = createTemporaryObject(component ?? appComponent, host, { appId: appId })
            verify(app)
            tc.shell.addApp(app, "p2")
            tryVerify(() => app.activeFocus, 2000, appId + " is in front")
            return app
        }

        // Turbo Racer, Block Puzzle, then Pixel Hopper in front: two other apps run behind it.
        function threeGames(component) {
            const racer = playRacer(component)
            const puzzle = launchOther("org.example.Puzzle", component)
            const hopper = launchOther("org.example.Platformer", component)
            return { racer: racer, puzzle: puzzle, hopper: hopper }
        }

        function openHub() {
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemActions").activeFocus, 2000, "the Hub opens")
        }

        function focusedKey() {
            return find("systemPanel").currentKey
        }

        function hintVerbs() {
            const bar = find("hintBar")
            const parts = []
            for (const b of ["accept", "back"]) {
                const h = findChild(bar, "hint_" + b)
                if (h)
                    parts.push(b + " " + h.verb)
            }
            return parts.join("|")
        }

        // ---- the rows, focus and Back --------------------------------------------------------------------

        function test_guide_then_a_resumes_and_b_resumes() {
            start()
            const app = playRacer()
            keyClick(Qt.Key_HomePage)
            keyClick(Qt.Key_Return)                          // Guide then A, as fast as a player presses them
            tryVerify(() => app.activeFocus && !find("systemPanel").open, 2000, "A on its row resumes")
            openHub()
            compare(focusedKey(), "app:org.example.Racer")
            compare(hintVerbs(), "accept Resume")
            keyClick(Qt.Key_Escape)
            tryVerify(() => app.activeFocus && !find("systemPanel").open, 2000, "B resumes")
        }

        // The Apps tab does not scroll at the sizes a TV is driven at (100 % UI size).
        // Until its last row exists a ListView's `contentHeight` is an estimate from the rows it has.
        function allRowsBuilt(list) {
            tryVerify(() => list.itemAtIndex(list.count - 1) !== null, 2000, "the last of " + list.count + " rows is built")
        }
        function test_the_hub_fits_on_one_screen_data() {
            return [{ tag: "720p", parentItem: host }, { tag: "1080p", parentItem: bigHost }]
        }
        function test_the_hub_fits_on_one_screen(data) {
            start(data.parentItem)
            threeGames()
            openHub()
            compare(tc.shell.height, data.parentItem.height)
            const menu = find("systemPanel")
            const list = find("hubRows")
            const panel = find("guidePanel")
            compare(list.count, 3, "a game and two others")
            verify(menu.tab.list.footFixed && find("quickMenuItem_home"), "with Home under them")
            tryCompare(menu, "settled", true)
            allRowsBuilt(list)
            verify(list.contentHeight <= list.height + 0.5, "the rows fit: " + list.contentHeight + " in " + list.height)
            verify(!find("hubMoreBelow").needed && !find("hubMoreAbove").needed, "no scroll cue")
            const top = panel.mapToItem(tc.shell, 0, 0).y
            verify(top >= menu.marginY - 0.5, "the panel starts inside the safe area: " + top)
            verify(top + panel.height <= menu.height - menu.marginY - menu.bottomReserve + 0.5,
                   "and ends above the hint bar: " + (top + panel.height))
            // Every row is drawn inside the list.
            for (let i = 0; i < list.count; ++i) {
                const row = list.itemAtIndex(i)
                verify(row, "row " + i + " is built")
                const y = row.mapToItem(list, 0, 0).y
                verify(y >= -0.5 && y + row.height <= list.height + 0.5, menu.itemKeys[i] + " lies inside the list")
            }
            keyClick(Qt.Key_Escape)
        }

        // The Notifications panel (RUY-414) at its fullest: Quiet mode, four items (one pinned, long words), Clear all
        // and See all, seven rows, never a scroll at 100 % UI size.
        function test_the_notifications_panel_fits_data() {
            return [{ tag: "720p", parentItem: host }, { tag: "1080p", parentItem: bigHost }]
        }
        function test_the_notifications_panel_fits(data) {
            start(data.parentItem)
            const words = "A rather long notification title that has to be cut off at the end of the row"
            for (let i = 0; i < 5; ++i)
                Notifications.show(words + " " + i, "info", "", "", "And a detail that is long as well, to be cut", { source: "devices" })
            Notifications.showSticky("fit-pinned", words, "warning", "", "Pinned", "", "", { source: "updates", pinned: true })
            tryVerify(() => NotificationCentre.count === 6, 2000)
            openHub()
            const menu = find("systemPanel")
            HubKeys.goTo(tc, "notifications:quiet")
            tryCompare(menu, "settled", true)
            const list = find("hubRows")
            compare(menu.itemKeys.length, 7, "Quiet mode, four items, Clear all, See all")
            compare(list.count, 7)
            allRowsBuilt(list)
            verify(list.contentHeight <= list.height + 0.5, "the rows fit: " + list.contentHeight + " in " + list.height)
            verify(!find("hubMoreBelow").needed && !find("hubMoreAbove").needed, "no scroll cue")
            const panel = find("guidePanel")
            const top = panel.mapToItem(tc.shell, 0, 0).y
            verify(top >= menu.marginY - 0.5, "the panel starts inside the safe area: " + top)
            verify(top + panel.height <= menu.height - menu.marginY - menu.bottomReserve + 0.5,
                   "and ends above the hint bar: " + (top + panel.height))
            for (let i = 0; i < list.count; ++i) {
                const row = list.itemAtIndex(i)
                verify(row, "row " + i + " is built")
                const y = row.mapToItem(list, 0, 0).y
                verify(y >= -0.5 && y + row.height <= list.height + 0.5, menu.itemKeys[i] + " lies inside the list")
            }
            keyClick(Qt.Key_Escape)
            Notifications.remove("fit-pinned")
            NotificationCentre.mockReset()
        }

        function test_the_hub_without_an_app_is_the_same_minus_the_app_part() {
            start()
            openHub()
            const menu = find("systemPanel")
            compare(menu.hasApp, false)
            compare(menu.itemKeys, [], "nothing runs: no rows")
            verify(find("hubAppsEmpty").visible, "the tab says so")
            verify(!find("quickMenuItem_home"), "no Home")
            tryVerify(() => find("statusTray").visible, 2000, "the status tray is there")
            verify(find("hubTabBar").activeFocus, "the focus is on the tab bar")
            compare(hintVerbs(), "back Close")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !menu.open)
            tryVerify(() => find("homePlay").activeFocus, 2000, "Back returns to Play")
        }

        // ---- the Settings & power tab -----------------------------------------------------------------------

        // Settings first and Switch profile second, so that a stray A never puts the console to sleep (RUY-2033).
        function test_the_power_tab_starts_with_settings() {
            start()
            openHub()
            HubKeys.goTo(tc, "settings")
            const menu = find("systemPanel")
            compare(menu.itemKeys, ["settings", "switch", "suspend", "restart", "poweroff"])
            compare(find("hubPanelTitle").text, "Settings & power")
            compare(hintVerbs(), "accept Open|back Close")
            keyClick(Qt.Key_Return)
            tryVerify(() => !menu.open && find("page_settings") !== null, 2000, "A opens Settings and leaves the Hub")
            compare(tc.shell.currentPage, "settings")
        }

        // A power question lies over the Hub: LB/RB do not reach the tabs, B returns to the row, and a B held on from there does
        // not go on to close the Hub.
        function test_back_from_a_power_question_returns_to_its_row() {
            start()
            openHub()
            Power.mockSetCapabilities("yes", "yes", "yes")
            HubKeys.goTo(tc, "restart")
            find("overlayPowerConfirm").open("restart")
            tryVerify(() => find("overlayPowerConfirm").activeFocus, 2000)
            keyClick(Qt.Key_PageUp)
            keyClick(Qt.Key_PageDown)
            compare(find("systemPanel").currentTab, "power", "the tab stays")
            keySender.hold(host.Window.window, Qt.Key_Escape, 4)
            tryVerify(() => !find("overlayPowerConfirm").shown, 2000)
            verify(find("systemPanel").open, "the Hub stays open")
            compare(focusedKey(), "restart")
            tryVerify(() => find("systemActions").activeFocus && find("quickMenuItem_restart").focused, 2000)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("systemPanel").open)
        }

        // logind withdraws choices while the Hub shows them: the focus never lands on Restart, which the next A would do.
        function test_a_power_row_that_goes_never_hands_the_focus_to_restart_data() {
            return [{ tag: "Sleep goes", from: "suspend", can: ["no", "yes", "yes"], to: "poweroff" },
                    { tag: "Sleep goes, only Restart left", from: "suspend", can: ["no", "yes", "no"], to: "switch" },
                    { tag: "Turn off goes", from: "poweroff", can: ["yes", "yes", "no"], to: "suspend" },
                    { tag: "another goes", from: "restart", can: ["no", "yes", "yes"], to: "restart" },
                    { tag: "all go, from Sleep", from: "suspend", can: ["no", "no", "no"], to: "switch" },
                    { tag: "all go, from Turn off", from: "poweroff", can: ["no", "no", "no"], to: "switch" }]
        }
        function test_a_power_row_that_goes_never_hands_the_focus_to_restart(data) {
            start()
            openHub()
            HubKeys.openPower(tc)
            HubKeys.goTo(tc, data.from)
            const menu = find("systemPanel"), rows = menu.itemKeys.length
            Power.mockSetCapabilities(data.can[0], data.can[1], data.can[2])
            tryVerify(() => menu.itemKeys.length < rows)
            compare(focusedKey(), data.to)
            verify(find("systemActions").activeFocus)
            tryVerify(() => find("quickMenuItem_" + data.to)?.focused === true, 2000, "it has the focus ring")
        }
        function test_a_after_sleep_was_withdrawn_does_not_restart() {
            start()
            openHub()
            HubKeys.openPower(tc)
            const menu = find("systemPanel"), guard = find("hubAcceptGuard")
            compare(focusedKey(), "suspend")
            guard.interval = 60000                  // the moment after the row went lasts until the test ends it
            const before = Power.lastAction
            Power.mockSetCapabilities("no", "yes", "yes")
            tryVerify(() => !menu.itemKeys.includes("suspend"))
            keyClick(Qt.Key_Return)
            wait(50)
            compare(Power.lastAction, before, "an A meant for Sleep turns nothing off")
            guard.stop()
            keyClick(Qt.Key_Return)
            tryCompare(Power, "lastAction", "poweroff")
        }

        function test_switch_profile_is_in_the_power_tab() {
            start()
            openHub()
            HubKeys.goTo(tc, "switch")
            compare(find("quickMenuItem_switch").label, "Switch profile")
            keyClick(Qt.Key_Return)
            tryCompare(Profiles, "activeProfile", "")
            tryVerify(() => find("profileList").activeFocus, 2000, "the picker")
        }

        // ---- what left the Hub (owner, 2026-11-12) ---------------------------------------------------------

        function test_recent_tiles_display_and_switch_profile_are_gone_from_the_hub() {
            start()
            const games = threeGames()
            openHub()
            const menu = find("systemPanel")
            compare(menu.itemKeys, ["app:org.example.Platformer", "app:org.example.Puzzle", "app:org.example.Racer", "home"],
                    "nothing else: no Recent, no tiles, no Display, no Switch profile, no Volume")
            for (const gone of ["quickTile_wifi", "quickTile_bluetooth", "quickTile_mute", "quickTile_mic",
                                "quickMenuItem_panel:display", "quickMenuItem_switch", "quickMenuItem_close",
                                "quickMenuItem_recent:flatpak:org.example.Player", "quickMenuSystem", "quickMenuItem_volume"])
                compare(find(gone), null, gone + " is gone")
            keyClick(Qt.Key_Escape)
            tryVerify(() => games.hopper.activeFocus, 2000)
        }

        // The Hub has no Volume row (owner, 2026-12-21, RUY-2032): the volume keys work over it, and the OSD shows it.
        function test_the_volume_keys_work_over_the_open_hub_data() {
            return [{ tag: "over a game", game: true }, { tag: "over Home", game: false }]
        }
        function test_the_volume_keys_work_over_the_open_hub(data) {
            start()
            if (data.game)
                playRacer()
            openHub()
            const osd = find("volumeOsd")
            tryCompare(osd, "opacity", 0)
            tryCompare(Audio, "volume", 50)
            const key = focusedKey()
            keyClick(Qt.Key_VolumeUp)
            tryCompare(Audio, "volume", 55)
            tryCompare(osd, "opacity", 1, 2000, "the OSD shows over the Hub")
            compare(findChild(osd, "volumeValue").text, "55")
            verify(osd.visible && osd.z > find("systemPanel").z, "above the Hub")
            keyClick(Qt.Key_VolumeMute)
            tryCompare(Audio, "muted", true)
            verify(findChild(osd, "volumeLabel").visible, "Muted, in words")
            verify(find("systemPanel").open && find("systemActions").activeFocus, "the Hub stays")
            compare(focusedKey(), key, "and the focus")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("systemPanel").open, 2000)
        }

        function test_the_a_hint_says_what_the_row_does() {
            start()
            threeGames()
            openHub()
            compare(hintVerbs(), "accept Resume")
            HubKeys.goTo(tc, "home")
            compare(hintVerbs(), "accept Home|back Resume", "the hint names the button")
            HubKeys.goTo(tc, "app:org.example.Racer")
            compare(hintVerbs(), "accept Switch|back Resume")
            keyClick(Qt.Key_Escape)
        }

        function test_the_open_hub_keeps_the_mouse_and_touch_from_the_game() {
            start()
            const probe = createTemporaryObject(probeComponent, playRacer())
            tryVerify(() => { mouseClick(tc.shell, 900, 300); return probe.clicks > 0 }, 2000, "in reach")
            compare(probe.poke(tc, tc.shell), "1 moves 2")
            openHub()
            tryCompare(find("systemPanel"), "settled", true)
            compare(probe.poke(tc, tc.shell), "0 still 0")
            keyClick(Qt.Key_Escape)
            tryCompare(find("systemPanel"), "visible", false)
            compare(probe.poke(tc, tc.shell), "1 moves 2", "and do again once it is closed")
        }

        // The menu takes the pointer from the open itself, not from the first frame of its fade.
        function test_input_right_after_the_open_reaches_nothing() {
            start()
            const probe = createTemporaryObject(probeComponent, playRacer())
            tryVerify(() => { mouseClick(tc.shell, 900, 300); return probe.clicks > 0 }, 2000, "in reach")
            find("systemPanel").open = true
            compare(find("systemPanel").opacity, 0, "nothing of it is drawn yet")
            compare(probe.poke(tc, tc.shell), "0 still 0")
            keyClick(Qt.Key_Escape)
        }

        // ---- the layout at large UI sizes, alone in its frame (RUY-401; from tst_hub_pause, RUY-2033) ------------------

        // The frame stays and the region scrolls (RUY-2033): at every UI size (u = the 1080p unit x the size) each row is seen whole
        // with the focus on it, and nothing in it shrinks.
        function test_each_row_is_seen_whole_at_every_ui_size_data() {
            return [{ tag: "100 %", scale: 1 }, { tag: "125 %", scale: 1.25 }, { tag: "150 %", scale: 1.5 }, { tag: "200 %", scale: 2 }]
        }
        // Over a paused game, with `others` running behind it.
        function hubAt(scale, others) {
            const u = scale                                   // 1080p: the unit is 1 at 100 %
            const menu = createTemporaryObject(menuComponent, bigHost, {
                u: u, marginX: 54, marginY: 54, bottomReserve: (Theme.glyphSize + Theme.spaceM) * u,
                apps: [HubKeys.appRecord("org.example.Racer", "Turbo Racer", { front: true, frozen: true })]
                      .concat(["Alpha", "Beta"].slice(0, others).map(n => HubKeys.appRecord("org.example." + n, n, {}))) })
            verify(menu)
            menu.present()
            tryCompare(menu, "settled", true)
            return menu
        }
        function wholeIn(list) {
            const y = list.currentItem.mapToItem(list, 0, 0).y
            return y >= -0.5 && y + list.currentItem.height <= list.height + 0.5
        }
        function test_each_row_is_seen_whole_at_every_ui_size(data) {
            const menu = hubAt(data.scale, 2)
            const list = findChild(menu, "hubRows")
            tryCompare(list, "count", menu.tab.list.footFixed ? 3 : 4)
            const down = [Qt.Key_Down, Qt.Key_Down, Qt.Key_Down], up = [Qt.Key_Up, Qt.Key_Up, Qt.Key_Up]
            for (const key of [...down, ...up]) {
                tryVerify(() => wholeIn(list), 3000, menu.currentRow + " lies inside the region")
                keyClick(key)
            }
            compare(menu.currentRow, "app:org.example.Racer")
            tryVerify(() => wholeIn(list), 3000, "the first row again")
            compare(findChild(menu, "hubAppCover").width, 80 * data.scale, "the cover keeps its size")
            tryCompare(findChild(menu, "hubMoreBelow"), "needed", data.scale > 1, 2000, "what has no room scrolls")
        }

        // RUY-401: B still resumes, but the hint bar on the row of the app in front names Resume once.
        function test_the_front_apps_hint_lists_resume_once() {
            const menu = createTemporaryObject(menuComponent, host)
            verify(menu)
            menu.present()
            compare(menu.currentKey, "app:org.example.Racer")
            compare(menu.hints.map(h => (h.action ?? h.actions.join("_")) + " " + h.text), ["accept Resume", "options Options", "tabPrev_tabNext Tabs"])
            let closed = 0
            menu.closeRequested.connect(() => ++closed)
            keyClick(Qt.Key_Escape)
            compare(closed, 1, "B still resumes")
        }

        // ---- Screenshots (dev.ps1 shots) ------------------------------------------------------------------

        function test_zz_screenshots_hub_over_the_app() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            Library.resetMockForTests("art:" + artFixtures)
            start()
            threeGames(pictureAppComponent)
            Batteries.mockPopulate()
            keyClick(Qt.Key_HomePage)
            tryVerify(() => HubKeys.onFront(tc), 2000)
            wait(800)
            grabImage(tc.shell).save(shotsDir + "/hub-1-over-game.png")
            HubKeys.goTo(tc, "app:org.example.Puzzle")
            wait(400)
            grabImage(tc.shell).save(shotsDir + "/hub-2-another-app.png")
            HubKeys.goTo(tc, "performance:overlay")
            wait(400)
            grabImage(tc.shell).save(shotsDir + "/hub-4-performance.png")
            HubKeys.openPower(tc)
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/hub-5-power-tab.png")
        }

        // RUY-401: the Hub at 100 and 150 % (a game with two others, the focus on the last; at 150 % a game alone too).
        function test_zz_screenshots_hub_at_ui_sizes() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            bigHost.transformOrigin = Item.TopLeft
            bigHost.scale = host.height / bigHost.height          // the 1080p screen, shown whole in the 720p window
            const sizes = [{ name: "100", scale: 1, others: 2 }, { name: "125", scale: 1.25, others: 2 }, { name: "150", scale: 1.5, others: 0 },
                           { name: "150-others", scale: 1.5, others: 2 }]
            for (const size of sizes) {
                const menu = hubAt(size.scale, size.others)
                if (size.others > 0) {
                    keyClick(Qt.Key_Down)
                    keyClick(Qt.Key_Down)
                }
                wait(500)
                grabImage(host).save(shotsDir + "/hub-6-ui-" + size.name + ".png")
                menu.destroy()
            }
            bigHost.scale = 1
        }

        function test_zz_screenshots_hub_without_an_app() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start()
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("hubTabBar").activeFocus, 2000)
            wait(800)
            grabImage(tc.shell).save(shotsDir + "/hub-3-no-app.png")
        }

        // RUY-2032: the Quick Hub without its Volume row, over a game with two others and over Home, and the volume OSD
        // over it, EN and TR, 720p and 1080p.
        function test_zz_screenshots_hub_no_volume() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            for (const height of [720, 1080]) {
                host.width = height * 16 / 9
                host.height = height
                for (const lang of ["en", "tr"]) {
                    const tag = height + "-" + lang
                    DeviceSettings.language = lang
                    Library.resetMockForTests("art:" + artFixtures)
                    Session.mockReset()
                    Audio.mockReset()
                    launchedSpy.clear()
                    start()
                    keyClick(Qt.Key_HomePage)
                    tryVerify(() => find("hubTabBar").activeFocus, 2000)
                    wait(800)
                    grabImage(tc.shell).save(shotsDir + "/hub-novolume-empty-" + tag + ".png")
                    keyClick(Qt.Key_Escape)
                    tryVerify(() => find("homePlay").activeFocus, 2000)
                    threeGames(pictureAppComponent)
                    openHub()
                    wait(800)
                    grabImage(tc.shell).save(shotsDir + "/hub-novolume-game-" + tag + ".png")
                    keyClick(Qt.Key_VolumeUp)
                    tryCompare(find("volumeOsd"), "opacity", 1)
                    grabImage(tc.shell).save(shotsDir + "/hub-novolume-osd-" + tag + ".png")
                    tc.shell.destroy()
                    wait(100)
                }
            }
        }
    }
}
