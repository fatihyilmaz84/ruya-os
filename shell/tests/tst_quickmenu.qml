import QtQuick
import QtTest
import RuyaShell
import "support"
import "LiveRows.js" as LiveRows
import "HubKeys.js" as HubKeys

// The Quick Hub (T-448, T-471, 02 §1.6): what Guide opens. One screen, no scroll, at most four focus stops:
// the status row (not focusable), the game card (Resume, focus first), Home | Close game, the running strip
// (art tiles of the other running apps) and the panel icons (Audio, Controllers, Performance, Notifications, Power).
// Without a game: the strip and the icons. No Volume row (RUY-2032). Controller keys only. Signs in as "Ada" (p2).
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

    // The Hub alone, at the size Shell gives it in this window (u = height / 1080), over a paused game
    // with a title that takes two lines.
    Component {
        id: menuComponent
        QuickMenu {
            anchors.fill: parent
            u: height / 1080
            marginX: 40
            marginY: 40
            open: true
            app: ({ appId: "org.example.Racer", title: "Turbo Racer Championship Edition: The Long Road Home",
                    picture: "", started: Date.now() / 1000 - 12 * 60, instance: "x", frozen: true })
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

        // How far the name under the strip is from the centre of the focused tile (0 when it is under it).
        function nameOffsetFrom(appId) {
            const strip = find("hubRunningStrip")
            const tile = find("quickMenuItem_to:" + appId)
            const name = find("hubRunningName")
            return Math.abs(name.mapToItem(strip, name.width / 2, 0).x - tile.mapToItem(strip, tile.width / 2, 0).x)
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

        function test_quick_hub_order() {
            start()
            const games = threeGames()
            openHub()
            verify(!games.hopper.activeFocus)
            const menu = find("systemPanel")
            compare(menu.itemKeys, ["resume", "leave", "running", "panels"],
                    "the game card, Home | Close game, the strip, the icons: four focus stops")
            compare(find("systemActions").count, 4)
            compare(focusedKey(), "resume")
            verify(find("quickMenuItem_resume").focused, "the game card has the focus on every open")
            compare(find("hubGameCard").title, "Pixel Hopper", "the game in front")
            // Down reaches every row in that order, one key press each, each on its first control.
            for (const key of ["home", "to:org.example.Racer", "panel:audio"]) {
                keyClick(Qt.Key_Down)
                compare(focusedKey(), key)
                verify(find("quickMenuItem_" + key).focused, key + " has the focus ring")
                verify(find("systemActions").activeFocus)
                if (key === "to:org.example.Racer") {
                    verify(find("hubRunningName").visible)
                    verify(nameOffsetFrom("org.example.Racer") < 2, "on the first focus the name is under the tile: " + nameOffsetFrom("org.example.Racer"))
                }
            }
            keyClick(Qt.Key_Down)
            compare(focusedKey(), "panel:audio", "the last row stays")
            // Back closes the Hub and gives the game its focus.
            keyClick(Qt.Key_Escape)
            tryVerify(() => games.hopper.activeFocus && !menu.open, 2000, "Back leaves the Hub")
            // The next open starts at the game card again.
            openHub()
            compare(focusedKey(), "resume")
            verify(find("quickMenuItem_resume").focused)
            keyClick(Qt.Key_Escape)
            tryVerify(() => games.hopper.activeFocus, 2000)
        }

        function test_guide_then_a_resumes_and_b_resumes() {
            start()
            const app = playRacer()
            keyClick(Qt.Key_HomePage)
            keyClick(Qt.Key_Return)                          // Guide then A, as fast as a player presses them
            tryVerify(() => app.activeFocus && !find("systemPanel").open, 2000, "A on the game card resumes")
            openHub()
            compare(focusedKey(), "resume")
            compare(hintVerbs(), "accept Resume")
            keyClick(Qt.Key_Escape)
            tryVerify(() => app.activeFocus && !find("systemPanel").open, 2000, "B resumes")
        }

        function test_left_and_right_move_inside_a_row_and_stop_at_the_ends() {
            start()
            const games = threeGames()
            openHub()
            HubKeys.goTo(tc, "home")
            keyClick(Qt.Key_Left)
            compare(focusedKey(), "home", "Left at the start stays")
            keyClick(Qt.Key_Right)
            compare(focusedKey(), "closeGame")
            verify(find("quickMenuItem_closeGame").focused && !find("quickMenuItem_home").focused)
            keyClick(Qt.Key_Right)
            compare(focusedKey(), "closeGame", "Right at the end stays")
            verify(find("systemPanel").open, "Left/Right never close the Hub")
            // The strip: Racer, then Puzzle, and it stops there.
            keyClick(Qt.Key_Down)
            compare(focusedKey(), "to:org.example.Racer")
            keyClick(Qt.Key_Right)
            compare(focusedKey(), "to:org.example.Puzzle")
            verify(find("quickMenuItem_to:org.example.Puzzle").focused && !find("quickMenuItem_to:org.example.Racer").focused)
            keyClick(Qt.Key_Right)
            compare(focusedKey(), "to:org.example.Puzzle", "the strip stops at its end")
            // The icons: Audio, Controllers, Performance, Notifications, Power, and it stops there.
            keyClick(Qt.Key_Down)
            for (const key of ["panel:controllers", "panel:performance", "panel:notifications", "panel:power", "panel:power"]) {
                keyClick(Qt.Key_Right)
                compare(focusedKey(), key)
                verify(find("quickMenuItem_" + key).focused)
            }
            // Up and Down again: each row kept its column while the Hub is open.
            keyClick(Qt.Key_Up)
            compare(focusedKey(), "to:org.example.Puzzle")
            keyClick(Qt.Key_Up)
            compare(focusedKey(), "closeGame")
            // A new open starts every row on its first control.
            keyClick(Qt.Key_Escape)
            tryVerify(() => games.hopper.activeFocus, 2000)
            openHub()
            keyClick(Qt.Key_Down)
            compare(focusedKey(), "home")
            keyClick(Qt.Key_Down)
            compare(focusedKey(), "to:org.example.Racer")
            keyClick(Qt.Key_Down)
            compare(focusedKey(), "panel:audio")
            keyClick(Qt.Key_Escape)
        }

        // At most four focus stops and no scrolling, at the sizes a TV is driven at (layout A, owner 2026-11-12).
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
            const list = find("systemActions")
            const panel = find("guidePanel")
            compare(list.count, 4, "the full Hub (a game, two others) is measured")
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
            HubKeys.goTo(tc, "panel:notifications")
            keyClick(Qt.Key_Return)
            tryCompare(menu, "panelId", "notifications")
            tryCompare(menu, "swap", 1)
            tryCompare(menu, "settled", true)
            const list = find("systemActions")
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
            keyClick(Qt.Key_Escape)
            Notifications.remove("fit-pinned")
            NotificationCentre.mockReset()
        }

        function test_the_hub_without_an_app_is_the_same_minus_the_app_part() {
            start()
            openHub()
            const menu = find("systemPanel")
            compare(menu.hasApp, false)
            compare(menu.itemKeys, ["panels"], "nothing runs: the icons")
            verify(!find("quickMenuItem_resume") && !find("hubGameCard"), "no game card")
            verify(!find("quickMenuItem_home") && !find("quickMenuItem_closeGame"), "no Home | Close game")
            verify(!find("quickMenuItem_running"), "no strip")
            tryVerify(() => find("hubStatus").visible, 2000, "the status row is there")
            compare(focusedKey(), "panel:audio", "the focus starts on the first row there is")
            verify(find("quickMenuItem_panel:audio").focused)
            compare(hintVerbs(), "accept Open|back Close")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !menu.open)
            tryVerify(() => find("homePlay").activeFocus, 2000, "Back returns to Play")
        }

        function test_a_game_behind_home_puts_the_strip_first() {
            start()
            const app = playRacer()
            openHub()
            HubKeys.goTo(tc, "home")
            keyClick(Qt.Key_Return)
            tryVerify(() => !tc.shell.appOpen && !find("systemPanel").open, 2000, "Home")
            openHub()
            compare(find("systemPanel").itemKeys, ["running", "panels"])
            compare(focusedKey(), "to:org.example.Racer", "the focus starts on the strip")
            verify(find("quickMenuItem_to:org.example.Racer").focused)
            verify(nameOffsetFrom("org.example.Racer") < 2, "the name is under the tile on the first open: " + nameOffsetFrom("org.example.Racer"))
            // No picture in this library: the tile is the tint and the initial, as every AppArt without one.
            const tile = find("quickMenuItem_to:org.example.Racer")
            compare(findChild(tile, "hubRunningArt").picture, "")
            tryVerify(() => findChild(tile, "artMonogram").visible, 2000, "the initial is drawn (once the Hub has started to fade in)")
            compare(findChild(tile, "artMonogram").text, "T")
            keyClick(Qt.Key_Return)
            tryVerify(() => app.activeFocus && !find("systemPanel").open, 2000, "A switches to it")
        }

        // ---- the running strip --------------------------------------------------------------------------

        function test_running_apps_show_their_art_and_a_switches() {
            Library.resetMockForTests("art:" + artFixtures)
            start()
            const games = threeGames()
            openHub()
            tryVerify(() => find("hubRunningStrip") !== null, 2000, "the strip is there with two other apps")
            const strip = find("hubRunningStrip")
            for (const id of ["org.example.Racer", "org.example.Puzzle"]) {
                const item = Library.items.find(i => Library.sessionAppId(i.id) === id)
                const art = findChild(find("quickMenuItem_to:" + id), "hubRunningArt")
                verify(art, id + " has a tile")
                verify(item.art.tile.length > 0)
                compare(art.picture, item.art.tile, id + "'s tile shows its Library card art")
                tryCompare(art, "imageStatus", Image.Ready)
            }
            verify(!find("hubRunningName").visible, "no name while the strip has no focus")
            HubKeys.goTo(tc, "to:org.example.Racer")
            const name = find("hubRunningName")
            verify(name.visible, "the focused tile's name is under it")
            compare(name.text, "Turbo Racer")
            compare(find("quickMenuItem_to:org.example.Racer").Accessible.name, "Switch to Turbo Racer")
            compare(hintVerbs(), "accept Switch|back Resume")
            // The focused tile's scale and ring stay inside the strip's view (its clip would cut them off).
            const view = findChild(strip, "hubRunningView")
            const card = findChild(find("quickMenuItem_to:org.example.Racer"), "hubRunningTile")
            tryCompare(card, "scale", Theme.focusScale)
            const ring = findChild(find("quickMenuItem_to:org.example.Racer"), "hubRunningRing")
            verify(ring.visible)
            const topLeft = ring.mapToItem(view, 0, 0)
            const bottomRight = ring.mapToItem(view, ring.width, ring.height)
            verify(topLeft.x >= -0.5 && topLeft.y >= -0.5, "the ring starts inside the strip: " + topLeft.x + ", " + topLeft.y)
            verify(bottomRight.x <= view.width + 0.5 && bottomRight.y <= view.height + 0.5,
                   "and ends inside it: " + bottomRight.x + ", " + bottomRight.y + " of " + view.width + " x " + view.height)
            keyClick(Qt.Key_Right)
            compare(name.text, "Block Puzzle", "the name follows the focus")
            const tile = find("quickMenuItem_to:org.example.Puzzle")
            const centre = tile.mapToItem(strip, tile.width / 2, 0).x
            tryVerify(() => Math.abs(name.mapToItem(strip, name.width / 2, 0).x - centre) < 2, 2000, "the name is under that tile")
            keyClick(Qt.Key_Return)
            tryVerify(() => games.puzzle.activeFocus && !find("systemPanel").open, 2000, "A switches to Block Puzzle")
        }

        function test_the_strip_is_absent_with_one_app() {
            start()
            playRacer()
            openHub()
            compare(find("systemPanel").itemKeys, ["resume", "leave", "panels"])
            verify(!find("quickMenuItem_running") && !find("hubRunningStrip"), "no strip when nothing else runs")
            keyClick(Qt.Key_Escape)
        }

        // ---- the panel icons ------------------------------------------------------------------------------

        function test_the_panel_icons_open_their_panels_and_back_returns_to_the_icon_data() {
            return [{ tag: "audio", title: "Audio", icon: "volume_up" },
                    { tag: "controllers", title: "Controllers", icon: "sports_esports" },
                    { tag: "performance", title: "Performance", icon: "monitoring" },
                    { tag: "power", title: "Power", icon: "power_settings_new" }]
        }
        function test_the_panel_icons_open_their_panels_and_back_returns_to_the_icon(data) {
            start()
            const app = playRacer()
            openHub()
            const menu = find("systemPanel")
            const key = "panel:" + data.tag
            HubKeys.goTo(tc, key)
            const icon = find("quickMenuItem_" + key)
            compare(icon.Accessible.name, data.title)
            compare(findChild(icon, "hubIconGlyph").name, data.icon)
            verify(findChild(icon, "hubIconGlyph").known, "the glyph is in the icon table")
            const name = find("hubIconName")
            verify(name.visible)
            compare(name.text, data.title, "the focused icon's name is under it")
            compare(hintVerbs(), "accept Open|back Resume")
            keyClick(Qt.Key_Return)
            if (data.tag === "power")
                tryCompare(menu, "powerMode", true)
            else
                tryCompare(menu, "panelId", data.tag)
            compare(find("hubPanelTitle").text, data.title)
            verify(find("hubPanelTitle").visible)
            verify(find("systemActions").activeFocus)
            compare(find("systemActions").currentIndex, 0, "the panel's first row")
            keyClick(Qt.Key_Escape)
            tryVerify(() => menu.panelId === "" && !menu.powerMode, 2000, "Back leaves the panel")
            verify(menu.open, "and only the panel")
            compare(focusedKey(), key, "the focus is back on the icon")
            verify(find("quickMenuItem_" + key).focused)
            verify(find("systemActions").activeFocus)
            keyClick(Qt.Key_Escape)
            tryVerify(() => app.activeFocus && !menu.open, 2000)
        }

        function test_power_still_opens_the_choices_and_back_returns_to_the_hub() {
            start()
            openHub()
            HubKeys.goTo(tc, "panel:power")
            keyClick(Qt.Key_Return)
            const menu = find("systemPanel")
            tryCompare(menu, "powerMode", true)
            verify(find("systemActions").activeFocus)
            compare(menu.itemKeys.slice(-2), ["switch", "back"], "Switch profile is the last choice, before Back")
            HubKeys.goTo(tc, "back")
            keyClick(Qt.Key_Return)                          // the Back row
            tryCompare(menu, "powerMode", false)
            compare(focusedKey(), "panel:power", "the focus is on the icon that was opened")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !menu.open)
        }

        // A held A acts once (RUY-2033): it opens the power choices and does not go on to press the first of them.
        function test_a_held_a_opens_the_power_choices_and_presses_none() {
            start()
            openHub()
            const actions = Power.actionCount
            HubKeys.goTo(tc, "panel:power")
            keySender.hold(host.Window.window, Qt.Key_Return, 4)
            compare(find("systemPanel").powerMode, true)
            verify(!find("overlayPowerConfirm").shown)
            compare(Power.actionCount, actions, "nothing was chosen")
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Escape)
        }

        function test_switch_profile_is_in_the_power_panel() {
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
            const controls = []
            for (const row of menu.itemKeys)
                controls.push(...menu.controlsOf(row))
            compare(controls, ["resume", "home", "closeGame", "to:org.example.Racer", "to:org.example.Puzzle",
                               "panel:audio", "panel:controllers", "panel:performance", "panel:notifications", "panel:power"],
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

        // ---- the status row ----------------------------------------------------------------------------------

        function test_the_status_row_shows_the_clock_and_the_network() {
            start()
            openHub()
            const row = find("hubStatus")
            tryVerify(() => row.visible, 2000, "the status row is drawn")
            compare(find("hubClock").text, TimeZone.clockText)
            verify(find("hubClock").text !== "")
            compare(find("hubNetworkName").text, "Wired", "the mock is on a cable")
            Network.mockSetCable(false)
            tryCompare(find("hubNetworkName"), "text", "Not connected")
            verify(!row.activeFocus, "the status row never takes focus")
            for (let i = 0; i < 6; ++i)
                keyClick(Qt.Key_Up)
            verify(find("systemActions").activeFocus)
            keyClick(Qt.Key_Escape)
        }

        function test_the_status_row_lists_the_device_batteries() {
            start()
            Batteries.mockPopulate()
            tryVerify(() => Batteries.chips.length > 0)
            openHub()
            tryVerify(() => find("hubBatteries").visible, 2000, "chips show once a device reports a battery")
            verify(find("hubBatteries").width > 0)
            const first = Batteries.chips[0].id
            verify(findChild(find("hubBatteries"), "hubBattery_" + first), "the lowest device has its chip")
            keyClick(Qt.Key_Escape)
        }

        // The chip delegates the Hub's status row shows now: LiveRows.js reads the Row's live children, because
        // find() also returns a chip that a rebuild removed and that waits for its deferred delete.
        function hubChips(id) {
            return LiveRows.children(find("hubBatteries"), "hubBattery_" + id)
        }

        function hubChipPercent(id) {
            return findChild(hubChips(id)[0], "batteryPercent").text
        }

        function test_a_battery_level_change_keeps_the_hub_chips() {
            start()
            Batteries.mockClear()
            Batteries.mockSet("pad-a", 30, "discharging", "controller", "Pad A")
            Batteries.mockSet("pad-b", 50, "discharging", "controller", "Pad B")
            tryVerify(() => Batteries.chips.length === 2)
            openHub()
            tryVerify(() => hubChips("pad-a").length === 1 && hubChips("pad-b").length === 1)
            const chipA = LiveRows.track(hubChips("pad-a")[0])
            const chipB = LiveRows.track(hubChips("pad-b")[0])
            compare(hubChipPercent("pad-a"), "30%")
            Batteries.mockSet("pad-a", 28)
            tryCompare(findChild(chipA.item, "batteryPercent"), "text", "28%")
            LiveRows.verifySame(tc, chipA, "only its level changed")
            LiveRows.verifySame(tc, chipB, "the other pad's level did not change")
            compare(hubChipPercent("pad-b"), "50%")
            keyClick(Qt.Key_Escape)
        }

        // The ids of the chips the status row shows now, left to right (LiveRows' view: no chip a rebuild removed).
        function hubChipIds() {
            const row = find("hubBatteries")
            return row.children.filter(c => c.objectName.startsWith("hubBattery_") && c.objectName !== "hubBatteryMore")
                               .map(c => c.objectName.substring("hubBattery_".length))
        }

        // A third device that sorts first (the lowest level) takes the first of the two slots (`chipIds` is the first
        // two of Batteries.chips): the chips are exactly its id and the one that moved over, in that order, one live
        // chip each (no old and a rebuilt one side by side), the one that fell out is gone and "+1" names it. What the
        // code does now: the ids are a new array, so the Repeater rebuilds the chip that stays too (pad-a below is
        // not the object it was); this test does not pin that, only that the shown chips are right and not doubled.
        function test_the_hub_chips_follow_the_ordered_ids() {
            start()
            Batteries.mockClear()
            Batteries.mockSet("pad-a", 30, "discharging", "controller", "Pad A")
            Batteries.mockSet("pad-b", 50, "discharging", "controller", "Pad B")
            tryVerify(() => Batteries.chips.length === 2)
            openHub()
            tryVerify(() => hubChipIds().length === 2)
            compare(hubChipIds(), ["pad-a", "pad-b"], "the lowest level first")
            verify(!find("hubBatteryMore").visible, "no device is left out")
            Batteries.mockSet("pad-c", 20, "discharging", "controller", "Pad C")
            tryCompare(find("hubBatteryMore"), "text", "+1")
            tryVerify(() => hubChipIds().length === 2 && hubChipIds()[0] === "pad-c", 2000, "the new device takes the first slot")
            compare(hubChipIds(), ["pad-c", "pad-a"], "the one that moved over is next, the last one fell out")
            compare(hubChips("pad-a").length, 1, "one live chip for the pad that stays")
            compare(hubChips("pad-b").length, 0, "the pad that fell out has no chip")
            compare(hubChipPercent("pad-c"), "20%")
            compare(hubChipPercent("pad-a"), "30%")
            keyClick(Qt.Key_Escape)
        }

        function test_the_a_hint_says_what_the_row_does() {
            start()
            threeGames()
            openHub()
            compare(hintVerbs(), "accept Resume")
            HubKeys.goTo(tc, "home")
            compare(hintVerbs(), "accept Home|back Resume", "the hint names the button")
            HubKeys.goTo(tc, "closeGame")
            compare(hintVerbs(), "accept Close game|back Resume")
            HubKeys.goTo(tc, "to:org.example.Racer")
            compare(hintVerbs(), "accept Switch|back Resume")
            HubKeys.goTo(tc, "panel:controllers")
            compare(hintVerbs(), "accept Open|back Resume")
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

        // RUY-1864: the leave pill, its accessible name and the A hint say "Close game" over a game and "Close app"
        // over an app; the row key stays `closeGame`.
        function test_the_leave_pill_says_game_over_a_game() {
            start()
            playRacer()
            verify(tc.shell.frontIsGame)
            openHub()
            HubKeys.goTo(tc, "closeGame")
            compare(find("quickMenuItem_closeGame").label, "Close game")
            compare(find("quickMenuItem_closeGame").Accessible.name, "Close game")
            compare(hintVerbs(), "accept Close game|back Resume")
            keyClick(Qt.Key_Escape)
        }

        // "Uygulamayı kapat" is longer than half the row: it takes room from "Ana ekran" and is read whole.
        // At every size: a label's width does not scale exactly with the unit.
        function test_a_long_leave_label_is_read_whole_data() {
            return [{ tag: "720 100", h: 720, scale: 100 }, { tag: "720 125", h: 720, scale: 125 },
                    { tag: "1080 100", h: 1080, scale: 100 }, { tag: "1080 125", h: 1080, scale: 125 }]
        }
        function test_a_long_leave_label_is_read_whole(data) {
            host.width = data.h * 16 / 9
            host.height = data.h
            Display.setUiScale(data.scale)
            DeviceSettings.language = "tr"
            start()
            Session.launch("org.example.Player", "p2")
            tryVerify(() => Session.running.some(r => r.appId === "org.example.Player"), 2000)
            const app = createTemporaryObject(appComponent, host, { appId: "org.example.Player" })
            tc.shell.addApp(app, "p2")
            tryVerify(() => app.activeFocus, 2000, "the app takes the focus")
            openHub()
            tryVerify(() => find("hubLeaveLabel_closeGame") !== null)
            const close = find("hubLeaveLabel_closeGame")
            compare(close.text, "Uygulamayı kapat")
            const home = find("quickMenuItem_home")
            const pill = find("quickMenuItem_closeGame")
            verify(!close.truncated)
            verify(!find("hubLeaveLabel_home").truncated)
            verify(pill.width > home.width)
            fuzzyCompare(home.width + pill.width + Theme.spaceS * tc.shell.u, find("hubLeaveRow").width, 1)
            keyClick(Qt.Key_Escape)
        }

        // Neither label fits its half: neither pill takes from the other, and both elide.
        function test_two_leave_labels_too_long_keep_their_halves() {
            DeviceSettings.language = "tr"
            start()
            playRacer()
            openHub()
            tryVerify(() => find("hubLeaveLabel_closeGame") !== null)
            const row = find("hubLeaveRow")
            row.width = 260 * tc.shell.u
            const half = (row.width - row.spacing) / 2
            fuzzyCompare(find("quickMenuItem_home").width, half, 0.5)
            fuzzyCompare(find("quickMenuItem_closeGame").width, half, 0.5)
            verify(find("hubLeaveLabel_home").truncated)
            verify(find("hubLeaveLabel_closeGame").truncated)
            keyClick(Qt.Key_Escape)
        }

        function test_the_leave_pill_says_app_over_an_app() {
            start()
            Session.launch("org.example.Player", "p2")                   // a Library item of kind "app"
            tryVerify(() => Session.running.some(r => r.appId === "org.example.Player"), 2000)
            const app = createTemporaryObject(appComponent, host, { appId: "org.example.Player" })
            tc.shell.addApp(app, "p2")
            tryVerify(() => app.activeFocus, 2000, "the app takes the focus")
            verify(!tc.shell.frontIsGame)
            openHub()
            HubKeys.goTo(tc, "closeGame")
            compare(find("quickMenuItem_closeGame").label, "Close app")
            compare(find("quickMenuItem_closeGame").Accessible.name, "Close app")
            compare(hintVerbs(), "accept Close app|back Resume")
            keyClick(Qt.Key_Escape)
        }

        // ---- Screenshots (dev.ps1 shots) ------------------------------------------------------------------

        // ---- the layout at large UI sizes, alone in its frame (RUY-401; from tst_hub_pause, RUY-2033) ------------------

        // RUY-401: the Hub never scrolls at 100, 125 and 150 % UI size (u = the 1080p unit x the size): the game
        // card's art and the strip's tiles shrink, the rows lie inside the list, with the focus on any row.
        // Without the Volume row (RUY-2032) the art shrinks from 150 % with two other apps on. At 200 % that Hub is more
        // than a 1080p screen holds at the UI size's text (the text and the pills keep their size): the art is at its
        // smallest there and the list scrolls (the next test).
        function test_fits_at_every_ui_size_data() {
            return [{ tag: "100 %", scale: 1, others: 2, shrinks: false }, { tag: "125 %", scale: 1.25, others: 2, shrinks: false },
                    { tag: "150 %, a game alone", scale: 1.5, others: 0, shrinks: false },
                    { tag: "150 %", scale: 1.5, others: 2, shrinks: true }]
        }
        function hubAt(scale, others) {
            const u = scale                                   // 1080p: the unit is 1 at 100 %
            const list = [{ appId: "org.example.A", title: "Alpha", picture: "", hasWindow: true },
                          { appId: "org.example.B", title: "Beta", picture: "", hasWindow: true }]
            const menu = createTemporaryObject(menuComponent, bigHost, {
                u: u, marginX: 54, marginY: 54, bottomReserve: (Theme.glyphSize + Theme.spaceM) * u,
                app: ({ appId: "org.example.Racer", title: "Turbo Racer", picture: "", started: Date.now() / 1000 - 12 * 60,
                        instance: "x", frozen: true }),
                others: list.slice(0, others) })
            verify(menu)
            menu.present()
            tryCompare(menu, "settled", true)
            return menu
        }
        function test_fits_at_every_ui_size(data) {
            const menu = hubAt(data.scale, data.others)
            const list = findChild(menu, "systemActions")
            const more = findChild(menu, "hubMoreBelow")
            tryCompare(list, "count", data.others > 0 ? 4 : 3)
            for (let step = 0; step < list.count; ++step) {     // the focus on every row: the name line is open in two of them
                tryVerify(() => list.contentHeight <= list.height + 0.5, 3000,
                          "the rows fit at row " + step + ": " + list.contentHeight + " in " + list.height)
                verify(!more.needed, "no scroll cue at row " + step)
                for (let i = 0; i < list.count; ++i) {
                    // (the list builds its rows as it grows: until then `contentHeight` is an estimate)
                    tryVerify(() => list.itemAtIndex(i) !== null, 2000, "row " + i + " is built")
                    const row = list.itemAtIndex(i)
                    // (the name line opens over focusMs: the row and the list settle together)
                    tryVerify(() => row.mapToItem(list, 0, 0).y >= -0.5 && row.mapToItem(list, 0, 0).y + row.height <= list.height + 0.5,
                              2000, menu.itemKeys[i] + " lies inside the list at row " + step)
                }
                keyClick(Qt.Key_Down)
            }
            if (data.shrinks) {
                verify(menu.artFit < 1 && menu.artFit > menu.artFitMin, "the art shrank at " + data.tag + ": " + menu.artFit)
                // No more than it had to: with the focus on the icons (their name line open) the rows take the whole room.
                const room = findChild(menu, "hubListBox").room
                tryVerify(() => Math.abs(room - list.contentHeight) < 2, 2000, "the rows take " + list.contentHeight + " of " + room)
            } else {
                compare(menu.artFit, 1, "nothing shrinks at " + data.tag)
            }
            verify(findChild(menu, "hubCardArt").width <= 256 * data.scale + 0.5)
        }

        // RUY-401: where even the smallest art does not make the rows fit, the art is at its smallest and the
        // list scrolls as before: the focused row is reachable (the game with two other apps at 200 %).
        function currentRowInView(list) {
            const r = list.itemAtIndex(list.currentIndex)
            return r && r.mapToItem(list, 0, 0).y + r.height <= list.height + 0.5
        }
        function test_the_art_is_at_its_smallest_where_the_rows_do_not_fit() {
            const menu = hubAt(2, 2)
            const list = findChild(menu, "systemActions")
            tryCompare(menu, "artFit", menu.artFitMin)
            for (let step = 0; step < 4; ++step)
                keyClick(Qt.Key_Down)
            compare(menu.currentRow, "panels")
            tryVerify(() => currentRowInView(list), 3000, "the icon row is in view")
        }

        // RUY-401: the line for the focused item's name takes no height while neither row has the focus.
        function test_the_name_line_is_closed_until_a_row_has_focus() {
            const menu = createTemporaryObject(menuComponent, host, {
                others: [{ appId: "org.example.A", title: "Alpha", picture: "", hasWindow: true },
                         { appId: "org.example.B", title: "Beta", picture: "", hasWindow: true }] })
            verify(menu)
            menu.present()
            tryCompare(menu, "settled", true)
            tryVerify(() => findChild(menu, "hubIconRow") !== null && findChild(menu, "hubRunningStrip") !== null, 2000)
            const strip = findChild(menu, "hubRunningStrip")
            const icons = findChild(menu, "hubIconRow")
            compare(menu.currentKey, "resume", "the game card has the focus")
            compare(strip.nameLine, 0)
            compare(icons.nameLine, 0)
            compare(strip.height, strip.view.height, "no gap under the tiles")
            compare(icons.height, icons.button, "no gap under the icons")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            compare(menu.currentRow, "running")
            tryVerify(() => strip.nameLine > 0 && strip.nameLine === strip.nameFull, 2000, "the strip shows the name")
            verify(findChild(menu, "hubRunningName").visible)
            compare(icons.nameLine, 0)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            compare(menu.currentRow, "panels")
            tryCompare(icons, "nameLine", icons.nameFull, 2000)
            tryCompare(strip, "nameLine", 0, 2000)
            verify(findChild(menu, "hubIconName").visible)
            keyClick(Qt.Key_Escape)
        }

        // RUY-401: Up from the strip into Home | Close game lands on the nearest column, not the remembered one:
        // the leftmost tile on Home, the rightmost (of two or three) on Close game; with one app, Home. With
        // two apps the rightmost tile is the middle slot of the three-slot grid (a tie of the half width).
        function test_up_from_the_strip_lands_on_the_nearest_column_data() {
            const rows = []
            for (const scale of [0.667, 1, 1.5])
                for (const n of [1, 2, 3])
                    rows.push({ tag: n + " apps at u " + scale, scale: scale, n: n })
            return rows
        }
        function test_up_from_the_strip_lands_on_the_nearest_column(data) {
            const all = [{ appId: "org.example.A", title: "Alpha", picture: "", hasWindow: true },
                         { appId: "org.example.B", title: "Beta", picture: "", hasWindow: true },
                         { appId: "org.example.C", title: "Gamma", picture: "", hasWindow: true }]
            const menu = createTemporaryObject(menuComponent, bigHost, {
                u: data.scale, marginX: 54, marginY: 54, bottomReserve: (Theme.glyphSize + Theme.spaceM) * data.scale,
                others: all.slice(0, data.n) })
            verify(menu)
            menu.present()
            tryCompare(menu, "settled", true)
            tryVerify(() => findChild(menu, "hubRunningStrip") !== null, 2000)
            const last = "to:org.example." + "ABC"[data.n - 1]
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Right)                          // Close game is the remembered column
            compare(menu.currentKey, "closeGame")
            keyClick(Qt.Key_Down)
            compare(menu.currentRow, "running")
            compare(menu.currentKey, "to:org.example.A")
            keyClick(Qt.Key_Up)
            compare(menu.currentKey, "home", "the leftmost tile goes up to Home")
            keyClick(Qt.Key_Down)
            for (let i = 1; i < data.n; ++i)
                keyClick(Qt.Key_Right)
            compare(menu.currentKey, last)                  // the rightmost tile
            keyClick(Qt.Key_Up)
            compare(menu.currentKey, data.n === 1 ? "home" : "closeGame",
                    data.n === 1 ? "the only tile is the leftmost" : "the rightmost tile goes up to Close game")
            keyClick(Qt.Key_Escape)
        }

        // RUY-401: B still resumes, but the hint bar over the game card names Resume once.
        function test_the_game_card_hint_lists_resume_once() {
            const menu = createTemporaryObject(menuComponent, host)
            verify(menu)
            menu.present()
            compare(menu.currentKey, "resume")
            compare(menu.hints.map(h => (h.action ?? h.actions.join("_")) + " " + h.text), ["accept Resume"])
            let closed = 0
            menu.closeRequested.connect(() => ++closed)
            keyClick(Qt.Key_Escape)
            compare(closed, 1, "B still resumes")
        }

        // A two-line title over "Paused · 12 min" is taller than the art: the game card grows (T-471), so its text
        // never runs into the next row (Home | Close game).
        function test_a_long_title_and_paused_fit_in_the_header() {
            const menu = createTemporaryObject(menuComponent, host)
            verify(menu)
            menu.present()
            const card = findChild(menu, "hubGameCard")
            verify(card, "the game card is the first row")
            const info = findChild(menu, "hubCardInfo")
            const title = findChild(menu, "hubCardTitle")
            const state = findChild(menu, "hubCardState")
            const art = findChild(menu, "hubCardArt")
            tryVerify(() => title.lineCount === 2, 2000, "the title takes two lines")
            compare(state.text, "Paused · 12 min")
            tryVerify(() => info.height >= title.height + state.height, 2000, "the text is laid out")   // the Column lays out on the next polish
            verify(card.height >= info.height + 2 * card.pad, "the card holds all of its text")
            verify(card.height >= art.height + 2 * card.pad, "and its art")
            verify(art.width > 200 * menu.u, "the art is larger than the old header's (200 u)")
            tryVerify(() => findChild(menu, "quickMenuItem_leave") !== null, 2000, "the list has built its next row")
            const next = findChild(menu, "quickMenuItem_leave")
            // The panel centres itself again as its rows are built: compare both positions at the same moment.
            tryVerify(() => menu.settled && next.mapToItem(menu, 0, 0).y >= state.mapToItem(menu, 0, state.height).y, 2000,
                      "the state ends above Home | Close game")
            verify(next.mapToItem(menu, 0, 0).y >= state.mapToItem(menu, 0, state.height).y,
                   "the state ends above Home | Close game (" + state.mapToItem(menu, 0, state.height).y + " > " + next.mapToItem(menu, 0, 0).y + ")")
        }

        function test_zz_screenshots_hub_over_the_app() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            Library.resetMockForTests("art:" + artFixtures)
            start()
            threeGames(pictureAppComponent)
            Batteries.mockPopulate()
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("quickMenuItem_resume").focused, 2000)
            wait(800)
            grabImage(tc.shell).save(shotsDir + "/hub-1-over-game.png")
            HubKeys.goTo(tc, "to:org.example.Puzzle")
            wait(400)
            grabImage(tc.shell).save(shotsDir + "/hub-2-strip.png")
            HubKeys.goTo(tc, "panel:performance")
            wait(400)
            grabImage(tc.shell).save(shotsDir + "/hub-4-icons.png")
            HubKeys.openPower(tc)
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/hub-5-power-panel.png")
        }

        // The largest UI size, in Turkish, over an app: "Uygulamayı kapat" beside "Ana ekran".
        function test_zz_screenshots_hub_200_tr() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            host.width = 1920
            host.height = 1080
            Display.setUiScale(200)
            DeviceSettings.language = "tr"
            start()
            Session.launch("org.example.Player", "p2")
            tryVerify(() => Session.running.some(r => r.appId === "org.example.Player"), 2000)
            const app = createTemporaryObject(pictureAppComponent, host, { appId: "org.example.Player" })
            tc.shell.addApp(app, "p2")
            tryVerify(() => app.activeFocus, 2000, "the app takes the focus")
            openHub()
            tryCompare(find("systemPanel"), "settled", true)
            wait(800)
            grabImage(tc.shell).save(shotsDir + "/hub-8-200-tr-app.png")
        }

        // A game behind Home, no pictures in the library: the strip's tile is the tint and the initial.
        // RUY-401: the Hub at 100 and 150 % (a game with two others, the strip's name open; at 150 % a game alone too).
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
                    keyClick(Qt.Key_Down)                     // the strip: its name line is open
                }
                wait(500)
                grabImage(host).save(shotsDir + "/hub-6-ui-" + size.name + ".png")
                menu.destroy()
            }
            bigHost.scale = 1
        }

        function test_zz_screenshots_hub_strip_without_art() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start()
            playRacer(pictureAppComponent)
            openHub()
            HubKeys.goTo(tc, "home")
            keyClick(Qt.Key_Return)
            tryVerify(() => !tc.shell.appOpen && !find("systemPanel").open, 2000)
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("quickMenuItem_to:org.example.Racer").focused, 2000)
            wait(800)
            grabImage(tc.shell).save(shotsDir + "/hub-7-strip-no-art.png")
        }

        function test_zz_screenshots_hub_without_an_app() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start()
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("quickMenuItem_panel:audio").focused, 2000)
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
                    tryVerify(() => find("quickMenuItem_panel:audio").focused, 2000)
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
