import QtQuick
import QtTest
import RuyaShell
import "HubKeys.js" as HubKeys

// The Options menu on game and app cards (02 §1.7, RUY-16): Home's Recent row, the hero's Play and
// Details pills and the Games grid. The Menu key and a long press on Accept open it; Accept acts on
// release on these items (a stray release does nothing); the rows per condition and what each does;
// the anchor keeps its lift without the ring; the hint bar; focus after Back. The component's own
// numbers are in tst_options_menu. Signs in as "Ada" (p2, standard) unless a test says Guest.
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    Component {
        id: appComponent
        Item {
            property string appId: "org.example.Racer"
            property int pid: 0
            objectName: "standInApp"
            Keys.onPressed: event => { event.accepted = true }
        }
    }

    SignalSpy { id: launchSpy; target: Library; signalName: "launchRequested" }
    SignalSpy { id: launchedSpy; target: Session; signalName: "launchFinished" }
    SignalSpy { id: pidSpy; target: Session; signalName: "instanceOfPidFinished" }

    TestCase {
        id: tc
        name: "OptionsShell"
        when: windowShown

        property Shell shell: null

        function find(name) { return findChild(tc.shell, name) }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.reducedMotion = false
            DeviceSettings.language = "en"
            Library.resetMockForTests("")
            Session.mockReset()
            Store.mockReset()
            launchSpy.clear()
            launchedSpy.clear()
            pidSpy.clear()
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }

        function cleanup() {
            host.width = 1280
            host.height = 720
            Display.setUiScale(0)
            DeviceSettings.language = "en"
        }

        // profileSteps: Right presses on the picker (1: Ada, 2: Guest).
        function start(profileSteps, profileId, itemCount) {
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            tryVerify(() => find("profileList").activeFocus, 2000, "picker has focus on start")
            for (let i = 0; i < (profileSteps ?? 1); ++i)
                keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(Profiles, "activeProfile", profileId ?? "p2")
            tryVerify(() => Library.available)
            tryVerify(() => Library.items.length === (itemCount ?? 10))
            tryVerify(() => Store.available)
            tryVerify(() => find("homePlay").activeFocus, 2000, "Play takes focus after sign-in")
            // the Return that signed in has been released
            wait(50)
            launchSpy.clear()
        }

        function menu() { return find("optionsMenu") }
        function rowIds() { return menu().rows.map(r => r.id) }

        function toRecent() {
            keyClick(Qt.Key_Down)
            tryVerify(() => find("homeRow_continue").focused, 2000)
        }

        function openGames() {
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Right)
            compare(find("sectionNav").currentKey, "games")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "games")
            tryVerify(() => find("gamesGrid").activeFocus, 2000)
            wait(50)                                    // the Return that opened it is released
            launchSpy.clear()
        }

        function hintVerbs() {
            const bar = find("hintBar")
            if (!bar.visible)
                return ""
            const parts = []
            for (const b of ["accept", "back", "options", "tabPrev_tabNext"]) {
                const h = findChild(bar, "hint_" + b)
                if (h)
                    parts.push(b + " " + h.verb)
            }
            return parts.join("|")
        }

        function toastTexts() {
            const out = []
            for (let i = 0; i < Notifications.model.count; ++i)
                out.push(Notifications.model.get(i).text)
            return out
        }

        function recordOf(instance) { return Session.running.find(r => r.instance === instance) }

        function launchBare(appId) {
            const n = launchedSpy.count
            Session.launch(appId, "p2")
            tryCompare(launchedSpy, "count", n + 1)
            const instance = launchedSpy.signalArguments[n][3]
            verify(instance !== "")
            tryVerify(() => recordOf(instance) !== undefined && recordOf(instance).state === "running")
            return instance
        }

        function addWindow(props) {
            const n = pidSpy.count
            const app = createTemporaryObject(appComponent, host, props ?? {})
            verify(app)
            tc.shell.addApp(app, "p2")
            if ((app.pid ?? 0) > 0)
                tryCompare(pidSpy, "count", n + 1)
            return app
        }

        function goHome(app) {
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemActions").activeFocus, 2000, "the Hub opens")
            HubKeys.goTo(tc, "home")
            keyClick(Qt.Key_Return)
            tryVerify(() => !tc.shell.appOpen, 2000, "Home is in front")
            tryVerify(() => find("homeRow_continue").focused, 2000)
        }

        // ---- opening ----

        function test_menu_opens_on_a_recent_card_and_back_returns_to_it() {
            start()
            toRecent()
            const row = find("homeRow_continue")
            const card = row.currentItem
            verify(card.focused)
            compare(findChild(card, "cardRing").border.width, Theme.focusRingWidth * tc.shell.u)
            keyClick(Qt.Key_Menu)
            verify(menu().shown, "Menu opens it at once")
            verify(menu().activeFocus)
            compare(menu().title, "Turbo Racer")
            compare(rowIds(), ["play", "details", "gameOptions", "activity", "pin", "hide", "uninstall"])
            compare(menu().current, 0, "on the first row")
            compare(menu().placedSide, "right")
            compare(findChild(menu(), "optionsSheet").color, Theme.panel, "opaque over the captions")
            // the anchor keeps its lift but not its ring: exactly one ring on screen
            verify(card.anchored)
            compare(findChild(card, "cardRing").border.width, 0)
            tryCompare(card, "scale", Theme.focusScale)
            compare(hintVerbs(), "accept Select|back Close")
            keyClick(Qt.Key_Escape)
            verify(!menu().shown)
            verify(row.focused, "the focus is back on the card")
            tryVerify(() => !card.anchored)
            compare(findChild(card, "cardRing").border.width, Theme.focusRingWidth * tc.shell.u)
            compare(launchSpy.count, 0)
        }

        function test_menu_key_closes_it_too() {
            start()
            toRecent()
            keyClick(Qt.Key_Menu)
            verify(menu().shown)
            keyClick(Qt.Key_Menu)
            verify(!menu().shown)
            verify(find("homeRow_continue").focused)
        }

        // A menu with every row of an idle Flatpak game is too high for the room over the pills: it goes beside all the
        // hero draws and covers none of it (04 §5), whichever is wider, the title or the buttons.
        function test_a_full_menu_opens_beside_the_hero_data() {
            return [{ tag: "the title is wider", title: "" }, { tag: "the buttons are wider", title: "Go" },
                    { tag: "from Details", title: "", details: true }]
        }
        function test_a_full_menu_opens_beside_the_hero(data) {
            start()
            const hero = find("heroBlock")
            if (data.title)
                hero.title = data.title
            if (data.details)
                keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Menu)
            compare(menu().rows.length, 7)
            compare(menu().placedSide, "right")
            const right = (item, width) => item.mapToItem(menu(), width, 0).x
            const title = right(find("heroTitle"), find("heroTitle").contentWidth)
            const buttons = right(find("homeDetails"), find("homeDetails").width) + (Theme.focusRingOffset + Theme.focusRingWidth) * tc.shell.u
            compare(title > buttons, !data.title)
            fuzzyCompare(menu().placedX, Math.max(title, buttons) + Theme.spaceM * tc.shell.u, 0.5)
            verify(menu().placedY + findChild(menu(), "optionsSheet").height <= find("hintBar").mapToItem(menu(), 0, 0).y, "above the hint bar")
        }

        // At a large UI size the same menu is higher than the screen: every row is seen when it has the focus (RUY-1882).
        function test_every_row_of_the_heros_menu_is_seen_at_200_percent_data() {
            return [{ tag: "1080p", w: 1920, h: 1080 }, { tag: "720p", w: 1280, h: 720 }]
        }
        function test_every_row_of_the_heros_menu_is_seen_at_200_percent(data) {
            host.width = data.w
            host.height = data.h
            Display.setUiScale(200)
            start()
            keyClick(Qt.Key_Menu)
            const ids = rowIds()
            compare(ids.length, 7)
            for (const id of ids) {
                compare(menu().rows[menu().current].id, id)
                const row = findChild(menu(), "optionsRow_" + id)
                const top = row.mapToItem(tc.shell, 0, 0).y
                verify(top > tc.shell.marginY, id + " at " + top)
                verify(top + row.height <= find("hintBar").mapToItem(tc.shell, 0, 0).y, id + " over the hint bar")
                keyClick(Qt.Key_Down)
            }
        }

        // A short menu (Guest's) stands beside the pills and the title, clear of the top bar (RUY-2112), at rest and when it is opened while
        // Home still comes back from the rows. One pill: a game that Play cannot start. At 125 % it would reach into the bar:
        // the order of any pill applies, which ends right of all the hero draws.
        function test_a_short_menu_stands_beside_the_pills_data() {
            return [{ tag: "1080p", w: 1920, h: 1080, scale: 100 }, { tag: "short title", w: 1920, h: 1080, scale: 100, title: "Go" }, { tag: "720p", w: 1280, h: 720, scale: 100 }, { tag: "125 %", w: 1920, h: 1080, scale: 125, noRoom: true },
                    { tag: "from Details", w: 1920, h: 1080, scale: 100, details: true }, { tag: "one pill", w: 1920, h: 1080, scale: 100, one: true },
                    { tag: "from the rows", w: 1920, h: 1080, scale: 100, rows: true }]
        }
        function test_a_short_menu_stands_beside_the_pills(data) {
            host.width = data.w
            host.height = data.h
            Display.setUiScale(data.scale)
            start(2, "p3")
            if (data.one)
                find("heroBlock").primaryShown = false
            if (data.title)
                find("heroBlock").title = data.title
            if (data.details)
                keyClick(Qt.Key_Right)
            if (data.rows) {
                keyClick(Qt.Key_Down)
                tryVerify(() => find("homeColumn").lift === 1)
                keyClick(Qt.Key_Up)
            }
            keyClick(Qt.Key_Menu)
            verify(menu().shown)
            tryVerify(() => find("homeColumn").lift === 0 && menu().placedSide === "right", 2000, "beside")
            const u = tc.shell.u, sheet = findChild(menu(), "optionsSheet"), last = find("homeDetails")
            const end = () => last.mapToItem(menu(), last.width, last.height)
            if (data.noRoom) {
                verify(end().y - sheet.height < tc.shell.homeTop, "no room under the top bar")
                const drawn = find("heroBlock").drawn
                tryVerify(() => Math.abs(menu().placedX - drawn.mapToItem(menu(), drawn.width, 0).x - 24 * u) < 0.01)
                verify(menu().placedY >= tc.shell.homeTop)
                return
            }
            const title = find("heroTitle"), titleEnd = () => title.mapToItem(menu(), title.contentWidth, 0).x
            compare(titleEnd() > end().x, !data.title, "which one lies further right")
            tryVerify(() => Math.abs(menu().placedX - Math.max(end().x, titleEnd()) - 24 * u) < 0.01)
            tryVerify(() => Math.abs(menu().placedY + sheet.height - end().y) < 0.01, 2000, "its bottom on the pills' bottom")
            verify(menu().placedY >= tc.shell.homeTop, "under the top bar")
            compare(find("homePlay").visible, !data.one)
        }

        // Guest's menu is short enough to go beside them.
        function test_menu_opens_beside_a_hero_pill_and_back_returns_to_it() {
            start(2, "p3")
            const play = find("homePlay")
            keyClick(Qt.Key_Menu)
            verify(menu().shown)
            compare(menu().title, "Turbo Racer", "the hero's item")
            compare(menu().placedSide, "right")
            const sheet = findChild(menu(), "optionsSheet")
            compare(sheet.color, Theme.panel, "opaque over the art")
            const dt = find("homeDetails").mapToItem(menu(), find("homeDetails").width, 0)
            verify(dt.x < menu().placedX, "Details stays visible")
            const place = menu().placedX
            verify(play.anchored)
            tryCompare(findChild(play, "focusRing"), "opacity", 0, 2000, "the pill loses only its ring")
            verify(!find("hintBar").activeFocus)
            verify(menu().activeFocus)
            compare(menu().current, 0, "on the first row")
            keyClick(Qt.Key_Escape)
            verify(play.activeFocus)
            tryCompare(findChild(play, "focusRing"), "opacity", 1)
            // Details: the same menu, the pill keeps its focused fill
            keyClick(Qt.Key_Right)
            const details = find("homeDetails")
            verify(details.activeFocus)
            keyClick(Qt.Key_Menu)
            verify(menu().shown)
            compare(menu().placedSide, "right")
            compare(menu().placedX, place, "the same place from Details")
            verify(details.anchored)
            const face = findChild(details, "buttonFace")
            compare(face.color, Theme.focusFill, "the pill keeps its focused fill")
            verify(face.border.color !== Theme.focusRing, "and loses only the ring")
            compare(face.border.width, Theme.hairlineAt(tc.shell.u))
            keyClick(Qt.Key_Escape)
            verify(details.activeFocus)
        }

        // RUY-694: only Home and Games are over art; the Store and a Settings row keep glassOpaque.
        function test_the_fill_follows_the_surface() {
            start()
            const id = Library.items[0].id
            const anchor = find("homePlay")
            verify(tc.shell.openOptions("store", id, anchor, "card", null))
            compare(findChild(menu(), "optionsSheet").color, Theme.glassOpaque, "Store")
            keyClick(Qt.Key_Escape)
            verify(!menu().shown)
            verify(tc.shell.openOptions("settings", id, anchor, "row", null))
            compare(findChild(menu(), "optionsSheet").color, Theme.glassOpaque, "Settings row")
            keyClick(Qt.Key_Escape)
            verify(!menu().shown)
            verify(tc.shell.openOptions("hero", id, anchor, "pill", null))
            compare(findChild(menu(), "optionsSheet").color, Theme.panel, "Home's hero again")
            keyClick(Qt.Key_Escape)
        }

        function test_menu_opens_on_a_games_card() {
            start()
            openGames()
            const grid = find("gamesGrid")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Menu)
            verify(menu().shown)
            compare(menu().title, "Counter Strike")
            compare(rowIds(), ["details", "activity", "pin", "hide"], "a Steam game: no launch path, no Store record; its page is Details")
            compare(findChild(menu(), "optionsSheet").color, Theme.panel, "opaque over the Games art")
            const card = grid.currentItem
            verify(card.anchored)
            compare(findChild(card, "cardRing").border.width, 0)
            keyClick(Qt.Key_Escape)
            verify(grid.activeFocus)
            compare(tc.shell.currentPage, "games", "Back closed the menu only")
        }

        function test_nothing_happens_where_there_is_no_menu() {
            start()
            keyClick(Qt.Key_Up)                      // the section nav
            keyClick(Qt.Key_Menu)
            verify(!menu().shown)
        }

        // ---- the hold ring, the long press, accept on release ----

        function test_a_tap_plays_on_release_and_shows_no_ring() {
            start()
            toRecent()
            const card = find("homeRow_continue").currentItem
            keyPress(Qt.Key_Return)
            compare(launchSpy.count, 0, "nothing on the press")
            verify(!card.holdShown)
            keyRelease(Qt.Key_Return)
            tryCompare(launchSpy, "count", 1)
            compare(launchSpy.signalArguments[0][0], "flatpak:org.example.Racer")
            verify(!card.holdShown)
            verify(!menu().shown)
        }

        function test_the_hero_play_acts_on_release_too() {
            start()
            keyPress(Qt.Key_Return)
            compare(launchSpy.count, 0)
            keyRelease(Qt.Key_Return)
            tryCompare(launchSpy, "count", 1)
        }

        function test_a_hold_on_a_card_shows_the_ring_then_opens_the_menu() {
            start()
            toRecent()
            const card = find("homeRow_continue").currentItem
            const ring = findChild(card, "cardHoldRing")
            keyPress(Qt.Key_Return)
            tryVerify(() => card.holdShown, 2000, "the ring comes after holdRingDelayMs")
            tryVerify(() => ring.visible, 2000)
            const layers = findChild(card, "cardFocusLayers")            // as large as the art, without the name under it
            const art = layers.mapToItem(null, layers.width / 2, layers.height / 2)
            const at = ring.mapToItem(null, ring.width / 2, ring.height / 2)
            verify(Math.abs(at.x - art.x) < 1 && Math.abs(at.y - art.y) < 1, "centred on the art")
            tryVerify(() => menu().shown, 3000, "the menu opens at longPressMs")
            verify(!card.holdShown, "and the disc goes")
            keyRelease(Qt.Key_Return)
            compare(launchSpy.count, 0, "the release does nothing")
            verify(menu().shown)
        }

        function test_a_hold_on_the_hero_button_replaces_its_label_with_the_ring() {
            start()
            const play = find("homePlay")
            const label = findChild(play, "buttonLabel")
            const ring = findChild(play, "buttonHoldRing")
            verify(label.visible)
            keyPress(Qt.Key_Return)
            tryVerify(() => ring.visible, 2000)
            verify(!label.visible, "the label is hidden while the ring shows")
            const centre = play.mapToItem(null, play.width / 2, play.height / 2)
            const at = ring.mapToItem(null, ring.width / 2, ring.height / 2)
            verify(Math.abs(at.x - centre.x) < 1 && Math.abs(at.y - centre.y) < 1, "centred on the pill")
            keyRelease(Qt.Key_Return)                 // before the menu: a tap, the ring is cut
            verify(!ring.visible)
            verify(label.visible, "the label is back on release")
            tryCompare(launchSpy, "count", 1)
        }

        function test_a_full_hold_on_the_hero_opens_the_menu_and_brings_the_label_back() {
            start()
            const play = find("homePlay")
            keyPress(Qt.Key_Return)
            tryVerify(() => menu().shown, 3000)
            verify(findChild(play, "buttonLabel").visible, "the label is back when the menu opens")
            keyRelease(Qt.Key_Return)
            compare(launchSpy.count, 0)
            verify(menu().shown)
            keyClick(Qt.Key_Escape)
            verify(play.activeFocus)
        }

        // The press that opened Games is released on the grid: it must not play the first card.
        function test_a_stray_release_on_games_does_nothing() {
            start()
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Right)
            compare(find("sectionNav").currentKey, "games")
            keyPress(Qt.Key_Return)                  // opens Games on the press
            tryCompare(tc.shell, "currentPage", "games")
            tryVerify(() => find("gamesGrid").activeFocus, 2000)
            keyRelease(Qt.Key_Return)
            wait(Theme.longPressMs + 200)
            compare(launchSpy.count, 0, "the release did not play the first game")
            verify(!menu().shown, "and started no hold")
            verify(!find("gamesGrid").currentItem.holdShown)
        }

        // The press that moved the focus onto the hero (Home on the nav) is released there.
        function test_a_stray_release_on_the_hero_does_nothing() {
            start()
            keyClick(Qt.Key_Up)
            compare(find("sectionNav").currentKey, "home")
            keyPress(Qt.Key_Return)
            tryVerify(() => find("homePlay").activeFocus, 2000)
            keyRelease(Qt.Key_Return)
            wait(Theme.longPressMs + 200)
            compare(launchSpy.count, 0)
            verify(!menu().shown)
            verify(!findChild(find("homePlay"), "buttonHoldRing").visible)
        }

        // A press that began on one card does not act on another after the focus moved along the row.
        function test_moving_the_focus_during_a_press_cancels_it() {
            start()
            toRecent()
            keyPress(Qt.Key_Return)
            keyClick(Qt.Key_Right)
            keyRelease(Qt.Key_Return)
            wait(100)
            compare(launchSpy.count, 0)
        }

        function test_games_tap_plays_on_release() {
            start()
            openGames()
            keyPress(Qt.Key_Return)
            compare(launchSpy.count, 0)
            keyRelease(Qt.Key_Return)
            tryCompare(launchSpy, "count", 1)
            compare(launchSpy.signalArguments[0][0], "flatpak:org.example.Racer")
        }

        function test_games_hold_opens_the_menu() {
            start()
            openGames()
            keyPress(Qt.Key_Return)
            tryVerify(() => find("gamesGrid").currentItem.holdShown, 2000)
            tryVerify(() => menu().shown, 3000)
            keyRelease(Qt.Key_Return)
            compare(launchSpy.count, 0)
            compare(menu().title, "Turbo Racer")
        }

        // ---- rows per condition ----

        function test_a_game_that_runs_has_resume_and_close_and_no_play() {
            start()
            const racer = launchBare("org.example.Racer")
            const app = addWindow({ pid: Session.mockPidOf(racer) })
            tryVerify(() => app.activeFocus, 2000)
            goHome(app)
            keyClick(Qt.Key_Menu)
            verify(menu().shown)
            compare(rowIds(), ["resume", "close", "details", "gameOptions", "activity", "pin", "hide"])
            compare(menu().rows[1].label, "Close app")
            keyClick(Qt.Key_Return)                  // Resume: the window comes back
            tryVerify(() => app.activeFocus, 2000)
            compare(launchedSpy.count, 1, "no second launch")
        }

        function test_a_running_game_without_a_window_has_details_first() {
            start()
            launchBare("org.example.Racer")
            toRecent()
            keyClick(Qt.Key_Menu)
            verify(menu().shown)
            compare(rowIds(), ["details", "close", "gameOptions", "activity", "pin", "hide"], "Close is never first")
            compare(menu().rows[menu().current].id, "details", "a second Accept does not close the game")
        }

        function test_close_game_runs_the_hubs_closing_screen() {
            start()
            const racer = launchBare("org.example.Racer")
            const app = addWindow({ pid: Session.mockPidOf(racer) })
            tryVerify(() => app.activeFocus, 2000)
            goHome(app)
            Session.mockStopDelay(400)
            keyClick(Qt.Key_Menu)
            keyClick(Qt.Key_Down)
            compare(menu().rows[menu().current].id, "close")
            keyClick(Qt.Key_Return)
            tryVerify(() => tc.shell.closingScreen, 2000, "the closing screen is up")
            verify(tc.shell.closeState.instance === racer)
            verify(Session.mockCalls().some(c => c.startsWith("stop")), "Session.stop was asked")
            tryVerify(() => !tc.shell.closingScreen, 5000, "it ends when the game has ended")
            tryVerify(() => find("homeRow_continue").focused, 2000, "the focus is where Close left it: the card")
        }

        // RUY-736: the Options menu's way in gets the same stuck state and Force quit as the Hub's.
        function test_close_game_from_the_options_menu_offers_force_quit() {
            start()
            const racer = launchBare("org.example.Racer")
            const app = addWindow({ pid: Session.mockPidOf(racer) })
            tryVerify(() => app.activeFocus, 2000)
            goHome(app)
            tc.shell.forceQuitAfterMs = 300
            Session.mockIgnoreStop(true)
            keyClick(Qt.Key_Menu)
            keyClick(Qt.Key_Down)
            compare(menu().rows[menu().current].id, "close")
            keyClick(Qt.Key_Return)
            tryVerify(() => tc.shell.closingScreen, 2000, "the closing screen is up")
            tryVerify(() => find("launchForceQuit").activeFocus, 3000, "stuck: Force quit has the focus")
            compare(find("launchStatus").text, "Turbo Racer is not responding")
            keyClick(Qt.Key_Return)
            tryVerify(() => Session.mockCalls().includes("kill " + racer), 2000, "Session.kill was asked")
            tryVerify(() => !tc.shell.closingScreen, 3000, "AppExited ends it")
            tryVerify(() => find("homeRow_continue").focused, 2000, "the focus is where Close left it: the card")
            tryVerify(() => Session.running.length === 0, 2000)
        }

        function test_close_app_for_an_app() {
            start()
            const player = launchBare("org.example.Player")
            verify(player !== "")
            toRecent()
            const row = find("homeRow_continue")
            for (let i = 0; i < 8 && row.currentIndex > 0; ++i)   // it runs, so it is the first card
                keyClick(Qt.Key_Left)
            compare(row.currentItem.itemId, "flatpak:org.example.Player")
            keyClick(Qt.Key_Menu)
            compare(menu().rows.slice(0, 2).map(r => r.label), ["Details", "Close app"])
        }

        // RUY-524: Details is on every card, so a Guest's Steam game has a menu (no empty one on a card).
        function test_guest_has_no_activity_and_a_steam_game_still_has_details() {
            start(2, "p3")
            verify(tc.shell.signedIn)
            toRecent()
            keyClick(Qt.Key_Menu)
            compare(rowIds(), ["play", "details", "gameOptions", "uninstall"], "no Your activity for Guest, and no change of the Home")
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Right)                   // Counter Strike
            compare(find("homeRow_continue").currentItem.itemId, "steam:730")
            compare(hintVerbs(), "accept Open|options Options|tabPrev_tabNext Sections", "a Guest's Steam card has Details: the Options hint")
            keyClick(Qt.Key_Menu)
            verify(menu().shown)
            compare(rowIds(), ["details"])
            verify(!findChild(menu(), "optionsEmpty").visible, "no empty menu on a card")
            keyClick(Qt.Key_Escape)
            verify(find("homeRow_continue").focused)
        }

        function test_a_steam_game_has_details_and_activity_for_a_profile() {
            start()
            toRecent()
            keyClick(Qt.Key_Right)
            compare(find("homeRow_continue").currentItem.itemId, "steam:730")
            compare(hintVerbs(), "accept Open|options Options|tabPrev_tabNext Sections")
            keyClick(Qt.Key_Menu)
            compare(rowIds(), ["details", "activity", "pin", "hide"])
        }

        function test_the_options_hint_on_home_and_games() {
            start()
            compare(hintVerbs(), "accept Select|options Options|tabPrev_tabNext Sections")
            keyClick(Qt.Key_Up)
            compare(hintVerbs(), "accept Select|tabPrev_tabNext Sections", "none on the nav")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "games")
            tryVerify(() => find("gamesGrid").activeFocus, 2000)
            compare(hintVerbs(), "accept Open|back Back|options Options|tabPrev_tabNext Sections")
            keyClick(Qt.Key_Right)
            compare(hintVerbs(), "accept Open|back Back|options Options|tabPrev_tabNext Sections", "a Steam game's activity row is a menu")
        }

        // RUY-1337: A on a Recent card starts the item like a card grid (Open) and resumes it while it runs; on the
        // hero's pills (Play, Details) it stays Select.
        function test_home_recent_card_says_open_then_resume() {
            start()
            compare(hintVerbs(), "accept Select|options Options|tabPrev_tabNext Sections", "the hero's pills choose")
            keyClick(Qt.Key_Down)
            tryVerify(() => find("homeRow_continue").focused, 2000)
            compare(find("homeRow_continue").currentItem.itemId, "flatpak:org.example.Racer")
            compare(hintVerbs(), "accept Open|options Options|tabPrev_tabNext Sections")
            launchBare("org.example.Racer")
            tryVerify(() => tc.shell.heroRunning, 2000)
            tryVerify(() => hintVerbs() === "accept Resume|options Options|tabPrev_tabNext Sections", 2000)
        }

        // RUY-524: a Guest's Steam card has Details, so it keeps the Options hint too (it was an empty menu).
        function test_games_hints_keep_options_for_a_guests_steam_card() {
            start(2, "p3")
            openGames()
            compare(hintVerbs(), "accept Open|back Back|options Options|tabPrev_tabNext Sections")
            keyClick(Qt.Key_Right)                   // Counter Strike: only Details for Guest
            compare(find("gamesGrid").currentItem.itemId, "steam:730")
            compare(hintVerbs(), "accept Open|back Back|options Options|tabPrev_tabNext Sections")
        }

        function test_the_store_down_leaves_out_the_store_rows_and_shows_the_note() {
            start()
            toRecent()
            Store.mockServiceLost()
            tryVerify(() => !Store.available)
            keyClick(Qt.Key_Menu)
            compare(rowIds(), ["play", "details", "gameOptions", "activity", "pin", "hide"], "RUY-524: Details is no Store row any more")
            const note = findChild(menu(), "optionsNote")
            verify(note.visible)
            compare(note.text, "Store options are unavailable right now.")
            // it answers again while the menu is open: Details comes back in place
            Store.mockServiceRegained()
            tryVerify(() => Store.available)
            tryVerify(() => menu().rows.length === 7)
            compare(rowIds(), ["play", "details", "gameOptions", "activity", "pin", "hide", "uninstall"])
            verify(!note.visible)
        }

        // A Flatpak app with a Session1 id that the Store does not know: Play, Details (its page shows the Library's
        // data, RUY-524) and Your activity, no Uninstall….
        function test_no_store_record_still_has_details() {
            Library.resetMockForTests("unlisted")
            start(1, "p2", 11)
            toRecent()
            const row = find("homeRow_continue")
            for (let i = 0; i < 8 && row.currentItem.itemId !== "flatpak:org.example.Unlisted"; ++i)
                keyClick(Qt.Key_Right)
            compare(row.currentItem.itemId, "flatpak:org.example.Unlisted")
            verify(Store.app("org.example.Unlisted").id === undefined, "the Store has no record")
            keyClick(Qt.Key_Menu)
            verify(menu().shown)
            compare(rowIds(), ["play", "details", "activity", "pin", "hide"])
            compare(findChild(menu(), "optionsNote").visible, false, "the Store answers: no note")
        }

        // The record is there: Details is.
        function test_a_store_record_gives_the_details_row() {
            start()
            toRecent()
            keyClick(Qt.Key_Menu)
            verify(Store.app("org.example.Racer").id !== undefined)
            verify(rowIds().indexOf("details") >= 0)
        }

        function test_rows_follow_the_game_while_the_menu_is_open() {
            start()
            toRecent()
            keyClick(Qt.Key_Menu)
            keyClick(Qt.Key_Down)
            compare(menu().rows[menu().current].id, "details")
            launchBare("org.example.Racer")              // no window yet: one would come to the front and close the menu
            tryVerify(() => rowIds().indexOf("close") >= 0, 2000, "the rows are rebuilt in place")
            compare(rowIds(), ["details", "close", "gameOptions", "activity", "pin", "hide"])
            compare(menu().rows[menu().current].id, "details", "the focus stays on the same action")
        }

        function test_the_menu_closes_when_its_item_goes_away() {
            start()
            toRecent()
            keyClick(Qt.Key_Menu)
            verify(menu().shown)
            Library.resetMockForTests("empty")
            tryVerify(() => !menu().shown, 2000)
        }

        function test_guide_closes_the_menu_and_opens_the_hub() {
            start()
            toRecent()
            keyClick(Qt.Key_Menu)
            verify(menu().shown)
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemPanel").open, 2000)
            verify(!menu().shown)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("systemPanel").open, 2000)
            tryVerify(() => find("homeRow_continue").focused, 2000, "Home gives the focus back to the card")
        }

        // ---- the rows' actions ----

        function test_play_row_launches() {
            start()
            toRecent()
            keyClick(Qt.Key_Menu)
            keyClick(Qt.Key_Return)
            tryCompare(launchSpy, "count", 1)
            compare(launchSpy.signalArguments[0][0], "flatpak:org.example.Racer")
        }

        function test_details_row_opens_the_app_page() {
            start()
            toRecent()
            keyClick(Qt.Key_Menu)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "appDetail")
            compare(tc.shell.currentParams.id, "flatpak:org.example.Racer", "a card opens its Library item")
        }

        function test_activity_row_opens_the_activity_page() {
            start()
            toRecent()
            keyClick(Qt.Key_Menu)
            for (let i = 0; i < 3; ++i)                  // Details, App options, Your activity
                keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "activityGame")
            compare(tc.shell.currentParams.appId, "org.example.Racer")
        }

        function test_games_page_rows_open_pages_over_games() {
            start()
            openGames()
            keyClick(Qt.Key_Menu)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "appDetail")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "games")
            tryVerify(() => find("gamesGrid").activeFocus, 2000)
        }

        // ---- placement on the real screens ----

        // How far the sheet is from the place right of `card` (a top-level function: qmllint goes blind on a local
        // inside a block-bodied arrow, T-189).
        function besideCardError(card) {
            const gap = (Theme.focusRingOffset + Theme.focusRingWidth + Theme.spaceM) * tc.shell.u + (Theme.focusScale - 1) / 2 * card.width
            const right = card.mapToItem(menu(), card.width / 2, 0).x + card.width / 2
            return Math.abs(menu().placedX - (right + gap))
        }

        // The card the focus has just moved to may not be laid out when Menu is pressed.
        function test_the_menu_sits_beside_the_second_recent_card() {
            start()
            toRecent()
            keyClick(Qt.Key_Right)
            const card = find("homeRow_continue").currentItem
            keyClick(Qt.Key_Menu)
            verify(menu().shown)
            tryVerify(() => besideCardError(card) < 1, 2000, "right of the card it opened on")
            compare(menu().placedSide, "right")
            keyClick(Qt.Key_Escape)
        }

        function test_last_games_column_flips_the_menu_to_the_left() {
            start()
            openGames()
            const grid = find("gamesGrid")
            keyClick(Qt.Key_Menu)
            compare(menu().placedSide, "right", "column 1")
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Right)
            compare(grid.currentIndex, 3)
            keyClick(Qt.Key_Menu)
            compare(menu().placedSide, "left", "column 4")
            keyClick(Qt.Key_Escape)
        }

        function test_at_ui_size_200_the_menu_goes_to_the_screen_edge() {
            start()
            Display.setUiScale(200)
            tryCompare(Theme, "uiScale", 2)
            tryVerify(() => find("homePlay").activeFocus, 2000)
            toRecent()
            for (let i = 0; i < 3; ++i)
                keyClick(Qt.Key_Right)                  // the covers are 90 u wide here (04 §5.7): the fourth is in the middle
            keyClick(Qt.Key_Menu)
            verify(menu().shown)
            tryCompare(menu(), "placedSide", "edge", 2000, "no room for the menu on either side of the fourth card")
            keyClick(Qt.Key_Escape)
        }
        // ---- screenshots (dev.ps1 shots; English and Turkish) ----

        function settle() { wait(900) }

        function test_zz_screenshots_games() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            for (const lang of ["en", "tr"]) {
                DeviceSettings.language = lang
                start()
                openGames()
                keyClick(Qt.Key_Menu)                       // a card in column 1: the menu beside it
                tryVerify(() => menu().opacity >= 1, 2000)
                settle()
                grabImage(tc.shell).save(shotsDir + "/" + "60-options-games-card-" + lang + ".png")
                keyClick(Qt.Key_Escape)
                keyClick(Qt.Key_Right)
                keyClick(Qt.Key_Right)
                keyClick(Qt.Key_Right)                      // the last column: the menu flips to the card's left
                keyClick(Qt.Key_Menu)
                tryVerify(() => menu().opacity >= 1, 2000)
                compare(menu().placedSide, "left")
                settle()
                grabImage(tc.shell).save(shotsDir + "/" + "61-options-games-flipped-" + lang + ".png")
                keyClick(Qt.Key_Escape)
                keyClick(Qt.Key_Left)
                keyClick(Qt.Key_Left)
                keyClick(Qt.Key_Left)
                keyPress(Qt.Key_Return)                     // the Hold ring on a Games card, half way
                tryVerify(() => find("gamesGrid").currentItem.holdShown, 2000)
                wait(150)
                grabImage(tc.shell).save(shotsDir + "/" + "62-hold-ring-card-" + lang + ".png")
                keyClick(Qt.Key_Right)                      // cancels the hold; the release is stray
                keyRelease(Qt.Key_Return)
                tc.shell.destroy()
                wait(100)
            }
        }

        function test_zz_screenshots_home() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            for (const lang of ["en", "tr"]) {
                DeviceSettings.language = lang
                start()
                // the hero's Play pill
                keyClick(Qt.Key_Menu)
                tryVerify(() => menu().opacity >= 1, 2000)
                settle()
                grabImage(tc.shell).save(shotsDir + "/" + "63-options-hero-" + lang + ".png")
                keyClick(Qt.Key_Escape)
                // the Hold ring on the hero's Play pill, half way
                keyPress(Qt.Key_Return)
                tryVerify(() => findChild(find("homePlay"), "buttonHoldRing").visible, 2000)
                wait(150)
                grabImage(tc.shell).save(shotsDir + "/" + "64-hold-ring-hero-" + lang + ".png")
                keyClick(Qt.Key_Right)                      // cancels the hold; the release is stray
                keyRelease(Qt.Key_Return)
                keyClick(Qt.Key_Left)
                // a Recent card: the Hold ring on the art
                toRecent()
                keyPress(Qt.Key_Return)
                tryVerify(() => find("homeRow_continue").currentItem.holdShown, 2000)
                wait(150)
                grabImage(tc.shell).save(shotsDir + "/" + "65-hold-ring-recent-" + lang + ".png")
                keyClick(Qt.Key_Right)
                keyRelease(Qt.Key_Return)
                // an empty menu (Guest, a Steam game) and a long title
                tc.shell.destroy()
                wait(100)
            }
        }

        // RUY-2112: a short menu beside the hero's pills, in both languages, dark and Daylight.
        function test_zz_screenshots_short_hero_menu() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            host.width = 1920
            host.height = 1080
            for (const theme of ["dreamglass", "daylight"]) {
                DeviceSettings.theme = theme
                for (const lang of ["en", "tr"]) {
                    DeviceSettings.language = lang
                    start(2, "p3")
                    keyClick(Qt.Key_Menu)
                    tryVerify(() => menu().opacity >= 1, 2000)
                    settle()
                    grabImage(tc.shell).save(shotsDir + "/63-options-hero-short-" + theme + "-" + lang + ".png")
                    tc.shell.destroy()
                    wait(100)
                }
            }
            DeviceSettings.theme = "dreamglass"
        }

        // RUY-694: the opaque fill and the placement at a pill in the light theme and at 1080p (04 section 8).
        function test_zz_screenshots_variants() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const variants = [["daylight", 1280, 720, "daylight-720p"], ["dreamglass", 1920, 1080, "1080p"], ["daylight", 1920, 1080, "daylight-1080p"]]
            for (const v of variants) {
                DeviceSettings.theme = v[0]
                host.width = v[1]
                host.height = v[2]
                for (const lang of ["en", "tr"]) {
                    DeviceSettings.language = lang
                    const tag = v[3] + "-" + lang
                    start()
                    keyClick(Qt.Key_Menu)                   // the hero's Play pill: a full menu, right of all it draws
                    tryVerify(() => menu().opacity >= 1, 2000)
                    compare(menu().placedSide, "right")
                    settle()
                    grabImage(tc.shell).save(shotsDir + "/" + "63-options-hero-" + tag + ".png")
                    keyClick(Qt.Key_Escape)
                    toRecent()
                    keyClick(Qt.Key_Menu)                   // a Recent card
                    tryVerify(() => menu().opacity >= 1, 2000)
                    settle()
                    grabImage(tc.shell).save(shotsDir + "/" + "70-options-recent-" + tag + ".png")
                    keyClick(Qt.Key_Escape)
                    tc.shell.destroy()
                    wait(100)
                    start()
                    openGames()
                    keyClick(Qt.Key_Menu)                   // a Games card
                    tryVerify(() => menu().opacity >= 1, 2000)
                    settle()
                    grabImage(tc.shell).save(shotsDir + "/" + "60-options-games-card-" + tag + ".png")
                    keyClick(Qt.Key_Escape)
                    tc.shell.destroy()
                    wait(100)
                }
            }
            DeviceSettings.theme = "dreamglass"
            DeviceSettings.language = "en"
            host.width = 1280
            host.height = 720
        }

        function test_zz_screenshots_running() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            for (const lang of ["en", "tr"]) {
                DeviceSettings.language = lang
                start()
                const racer = launchBare("org.example.Racer")
                const app = addWindow({ pid: Session.mockPidOf(racer) })
                tryVerify(() => app.activeFocus, 2000)
                goHome(app)
                keyClick(Qt.Key_Menu)                       // Home's running card: Resume, Close app, Details, Your activity
                tryVerify(() => menu().opacity >= 1, 2000)
                settle()
                grabImage(tc.shell).save(shotsDir + "/" + "66-options-running-" + lang + ".png")
                keyClick(Qt.Key_Escape)
                tc.shell.removeApp(app)
                tc.shell.destroy()
                Session.mockReset()
                wait(100)
            }
        }

        function test_zz_screenshots_empty_error_long() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            for (const lang of ["en", "tr"]) {
                DeviceSettings.language = lang
                start(2, "p3")
                toRecent()
                keyClick(Qt.Key_Right)                      // Counter Strike: only Details for Guest
                keyClick(Qt.Key_Menu)
                tryVerify(() => menu().opacity >= 1, 2000)
                settle()
                grabImage(tc.shell).save(shotsDir + "/" + "67-options-empty-" + lang + ".png")
                keyClick(Qt.Key_Escape)
                keyClick(Qt.Key_Left)                       // Turbo Racer with the Store down: the note
                Store.mockServiceLost()
                tryVerify(() => !Store.available)
                keyClick(Qt.Key_Menu)
                tryVerify(() => menu().opacity >= 1, 2000)
                settle()
                grabImage(tc.shell).save(shotsDir + "/" + "68-options-error-" + lang + ".png")
                menu().title = "The Extraordinarily Long Title of a Game That Does Not Fit"
                settle()
                grabImage(tc.shell).save(shotsDir + "/" + "69-options-long-title-" + lang + ".png")
                keyClick(Qt.Key_Escape)
                Store.mockServiceRegained()
                tc.shell.destroy()
                wait(100)
            }
        }
    }
}
