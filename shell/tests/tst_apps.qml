import QtQuick
import QtTest
import RuyaShell

// The Apps section (RUY-1150, 04 §5.6) against the mock library: the nav's order and LB/RB, the kind split between
// Games and Apps, the order (running first), the icon on a picture-less card, the focus and keys, the Options menu of
// a running app, the empty page. Controller keys only. Signs in as "Ada" (p2, no PIN).
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    SignalSpy { id: launchSpy; target: Library; signalName: "launchRequested" }

    TestCase {
        id: tc
        name: "Apps"
        when: windowShown

        property Shell shell: null

        function find(name) { return findChild(tc.shell, name) }

        function start(scenario) {
            Library.resetMockForTests(scenario)
            signIn()
            tryVerify(() => find("homePlay").activeFocus, 2000, "Play takes focus after sign-in")
            tryVerify(() => Library.available)
            if (scenario === "empty")
                tryVerify(() => Library.items.length === 0)
            else
                tryVerify(() => Library.items.length === (scenario.startsWith("apps") ? 19 : scenario === "firstparty" ? 11 : 10))
        }

        // Ada, from the picker of a new shell.
        function signIn() {
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            tryVerify(() => find("profileList").activeFocus, 2000, "picker has focus on start")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(Profiles, "activeProfile", "p2")
        }

        // LB from Home is Games, once more Apps: the page opens with the focus on its first card.
        function openApps() {
            keyClick(Qt.Key_PageDown)
            tryCompare(tc.shell, "currentPage", "games")
            keyClick(Qt.Key_PageDown)
            tryCompare(tc.shell, "currentPage", "apps")
        }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            launchSpy.clear()
            Session.mockReset()
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }

        function menu() { return find("optionsMenu") }

        function hintVerbs() {
            const bar = find("hintBar")
            const parts = []
            for (const b of ["accept", "back", "options", "tabPrev_tabNext"]) {
                const h = findChild(bar, "hint_" + b)
                if (h)
                    parts.push(b + " " + h.verb)
            }
            return parts.join("|")
        }

        function cardIds(grid) { return grid.ids.slice() }

        // The card's image (`artIcon` or `artImage`) has decoded: its own status, looked up on every poll. The decode
        // runs on a loader thread, so under load it is the wait that varies; a card the grid rebuilt meanwhile would
        // leave an item captured once destroyed.
        function imageReady(cardName, imageName) {
            const card = find(cardName)
            const image = card ? findChild(card, imageName) : null
            return image !== null && image.status === Image.Ready
        }

        function test_the_nav_has_apps_between_games_and_media() {
            start("")
            compare(find("sectionNav").keys, ["home", "games", "apps", "media", "store", "settings", "notifications"])
            compare(find("sectionNav").label("apps"), "Apps")
            verify(findChild(find("sectionNav"), "navLabel_apps"), "a text pill like Games")
            compare(findChild(find("sectionNav"), "navIcon_apps").visible, false)
        }

        function test_lb_rb_step_games_apps_media() {
            start("")
            openApps()
            keyClick(Qt.Key_PageDown)
            tryCompare(tc.shell, "currentPage", "media")
            compare(find("sectionNav").currentKey, "media")
            keyClick(Qt.Key_PageUp)
            tryCompare(tc.shell, "currentPage", "apps")
            compare(find("sectionNav").currentKey, "apps")
            keyClick(Qt.Key_PageUp)
            tryCompare(tc.shell, "currentPage", "games")
        }

        // ADR-065: while Library1 is still reading, a library with no app yet is not called empty.
        function test_a_library_that_is_read_is_not_empty() {
            Library.resetMockForTests("empty")
            Library.mockHoldFirstRead("p2", true)
            signIn()
            openApps()
            tryVerify(() => find("appsLoading").visible && find("appsLoading").activeFocus)
            verify(!find("appsEmpty").visible)
            compare(hintVerbs(), "back Back|tabPrev_tabNext Sections")
            keyClick(Qt.Key_Return)
            compare(tc.shell.currentPage, "apps", "nothing to open yet")
            keyClick(Qt.Key_Up)
            verify(find("sectionNav").activeFocus, "the way out")
            keyClick(Qt.Key_Down)
            verify(find("appsLoading").activeFocus)
            Library.mockHoldFirstRead("p2", false)
            tryVerify(() => find("appsOpenStore").activeFocus, 2000)
            compare([find("appsLoading").visible, find("appsEmpty").visible], [false, true])
        }

        // The list call fails while "Loading…" has the focus: `itemsLoaded` is all that changes.
        function test_a_list_that_fails_ends_the_loading() {
            Library.resetMockForTests("empty")
            Library.mockHoldFirstRead("p2", true)
            signIn()
            openApps()
            tryVerify(() => find("appsLoading").activeFocus)
            tryVerify(() => Library.mockPendingReplies() === 0)
            Library.mockFailList(true)
            Library.mockListDelayed(0)
            tryCompare(Library, "itemsLoaded", true)
            tryVerify(() => find("appsOpenStore").activeFocus, 2000)
            verify(!find("appsLoading").visible)
        }

        function test_lb_lands_on_the_first_card() {
            start("")
            openApps()
            const grid = find("appsGrid")
            tryVerify(() => grid.activeFocus, 2000, "the grid has focus")
            compare(grid.currentIndex, 0)
            compare(grid.currentItem.itemId, "flatpak:org.example.Player", "the most recently used app is first")
        }

        function test_a_game_is_never_in_apps_and_an_app_never_in_games() {
            start("")
            verify(Library.apps.length > 0 && Library.games.length > 0)
            verify(Library.apps.every(i => i.kind === "app"))
            verify(Library.games.every(i => i.kind === "game"))
            compare(Library.apps.length + Library.games.length, Library.items.length)
            openApps()
            const grid = find("appsGrid")
            tryVerify(() => grid.count === 2, 2000)
            compare(cardIds(grid), ["flatpak:org.example.Player", "flatpak:org.example.Browser"])
            verify(findChild(grid, "appCard_flatpak:org.example.Player"))
            verify(!findChild(grid, "gameCard_flatpak:org.example.Racer"), "no game on the Apps page")
            keyClick(Qt.Key_PageUp)
            tryCompare(tc.shell, "currentPage", "games")
            const games = find("gamesGrid")
            tryVerify(() => games.count === 8, 2000)
            verify(!cardIds(games).some(id => Library.apps.some(a => a.id === id)), "no app on the Games page")
            verify(!findChild(games, "gameCard_flatpak:org.example.Player"))
        }

        function test_order_is_running_first_then_last_used_then_title() {
            start("apps")
            openApps()
            const grid = find("appsGrid")
            tryVerify(() => grid.count === 11, 2000)
            compare(cardIds(grid), [
                "flatpak:org.example.MediaHub", "flatpak:org.example.Files", "flatpak:org.example.Weather",
                "flatpak:org.example.Music", "flatpak:org.example.Player",
                "flatpak:org.example.Calculator", "flatpak:org.example.Clock", "flatpak:org.example.Notes",
                "flatpak:org.example.Photos", "flatpak:org.example.Terminal", "flatpak:org.example.Browser"],
                "last used first, then by title (the never used ones)")
            Session.launch("org.example.Terminal", "p2")
            tryVerify(() => Session.running.some(r => r.appId === "org.example.Terminal"), 2000)
            tryVerify(() => grid.ids[0] === "flatpak:org.example.Terminal", 2000, "a running app comes first")
            compare(grid.ids[1], "flatpak:org.example.MediaHub")
            compare(grid.ids.length, 11, "nobody is listed twice")
            const pill = findChild(find("appCard_flatpak:org.example.Terminal"), "artCardPill")
            verify(pill.visible)
            compare(pill.text, "Running")
            verify(!findChild(find("appCard_flatpak:org.example.Files"), "artCardPill").visible)
        }

        function test_a_card_without_a_picture_draws_the_apps_icon() {
            start("apps")
            openApps()
            const grid = find("appsGrid")
            tryVerify(() => grid.count === 11, 2000)
            const u = grid.u
            tryVerify(() => imageReady("appCard_flatpak:org.example.Files", "artIcon"), 30000, "the icon has loaded (Image.Ready)")
            const withIcon = find("appCard_flatpak:org.example.Files")
            const icon = findChild(withIcon, "artIcon")
            verify(icon.visible, "a loaded icon is drawn")
            compare(icon.width, Math.round(0.6 * 264 * u), "large, on whole pixels (04 §5.13)")
            compare(icon.height, icon.width)
            fuzzyCompare(icon.x, (withIcon.width - icon.width) / 2, 0.5)
            fuzzyCompare(icon.y, (396 * u - icon.height) / 2, 0.5, "in the middle of the art")
            verify(!findChild(withIcon, "artMonogram").visible, "the icon replaces the letter")
            const wide = find("appCard_flatpak:org.example.MediaHub")
            verify(wide.facts.art.tile, "Media Hub has a wide picture and no icon")
            compare(wide.picture, "", "it is not cropped into the card")
            verify(findChild(wide, "artMonogram").visible, "so the card shows the letter")
            const bare = find("appCard_flatpak:org.example.Notes")
            verify(!findChild(bare, "artIcon").visible)
            verify(findChild(bare, "artMonogram").visible, "an app with no art keeps the letter")
        }

        function test_up_goes_to_the_bar_then_the_nav_and_down_returns_to_the_card() {
            start("apps")
            openApps()
            const grid = find("appsGrid")
            tryVerify(() => grid.activeFocus, 2000)
            keyClick(Qt.Key_Right)
            compare(grid.currentIndex, 1)
            keyClick(Qt.Key_Up)
            const sortButton = findChild(find("appsBar"), "filterButton_1")
            tryVerify(() => sortButton.activeFocus, 2000, "Up from the top row goes to the bar: one source, so no Filter")
            keyClick(Qt.Key_Up)
            verify(find("sectionNav").activeFocus, "Up from the bar goes to the nav")
            compare(find("sectionNav").currentKey, "apps", "on the Apps pill")
            keyClick(Qt.Key_Down)
            tryVerify(() => sortButton.activeFocus, 2000, "Down returns to the bar")
            keyClick(Qt.Key_Down)
            tryVerify(() => grid.activeFocus, 2000, "Down returns to the grid")
            compare(grid.currentIndex, 1, "to the card it left")
        }

        function test_the_grid_stops_at_its_edges_and_goes_down_by_rows() {
            start("apps")
            openApps()
            const grid = find("appsGrid")
            tryVerify(() => grid.activeFocus && grid.count === 11, 2000)
            keyClick(Qt.Key_Left)
            compare(grid.currentIndex, 0, "stops at the left edge")
            keyClick(Qt.Key_Down)
            compare(grid.currentIndex, grid.columns)
            keyClick(Qt.Key_Up)
            compare(grid.currentIndex, 0)
            keyClick(Qt.Key_Up)
            verify(find("appsBar").activeFocus)
        }

        function test_accept_opens_an_app() {
            start("")
            openApps()
            tryVerify(() => find("appsGrid").activeFocus, 2000)
            wait(50)                                    // the Return that may have opened it is released
            launchSpy.clear()
            keyClick(Qt.Key_Return)
            tryCompare(launchSpy, "count", 1)
            compare(launchSpy.signalArguments[0][0], "flatpak:org.example.Player")
        }

        // RUY-1855: the image's own first-party app (Library1 lists it from the installation `ruyaos`) is a card in Apps,
        // titled "ROM Manager", and A launches it with its own id (Session1.Launch takes the same id).
        function test_the_first_party_rom_manager_is_in_apps_and_a_opens_it() {
            start("firstparty")
            openApps()
            const grid = find("appsGrid")
            tryVerify(() => grid.activeFocus && grid.count === 3, 2000)
            compare(cardIds(grid), ["flatpak:org.example.Player", "flatpak:org.ruyaos.RomManager", "flatpak:org.example.Browser"])
            compare(find("appCard_flatpak:org.ruyaos.RomManager").title, "ROM Manager")
            keyClick(Qt.Key_Right)
            tryCompare(grid, "currentIndex", 1)
            compare(grid.currentItem.itemId, "flatpak:org.ruyaos.RomManager")
            wait(50)                                    // the Return that may have opened it is released
            launchSpy.clear()
            keyClick(Qt.Key_Return)
            tryCompare(launchSpy, "count", 1)
            compare(launchSpy.signalArguments[0][0], "flatpak:org.ruyaos.RomManager")
        }

        function test_back_goes_home() {
            start("")
            openApps()
            tryVerify(() => find("appsGrid").activeFocus, 2000)
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "")
            tryVerify(() => find("homePlay").activeFocus, 2000)
        }

        function test_hints_say_open_then_resume() {
            start("")
            openApps()
            const grid = find("appsGrid")
            tryVerify(() => grid.activeFocus, 2000)
            compare(hintVerbs(), "accept Open|back Back|options Options|tabPrev_tabNext Sections")
            Session.launch("org.example.Player", "p2")
            tryVerify(() => grid.currentRunning, 2000)
            tryVerify(() => hintVerbs() === "accept Resume|back Back|options Options|tabPrev_tabNext Sections", 2000)
        }

        function test_the_menu_of_a_running_app_without_a_window_closes_it() {
            start("")
            openApps()
            const grid = find("appsGrid")
            tryVerify(() => grid.activeFocus, 2000)
            Session.launch("org.example.Player", "p2")
            tryVerify(() => grid.currentRunning, 2000)
            tryVerify(() => find("appCard_flatpak:org.example.Player").running, 2000)
            keyClick(Qt.Key_Menu)
            verify(menu().shown, "Menu opens the card's menu")
            compare(menu().title, "Open Player")
            const ids = menu().rows.map(r => r.id)
            compare(ids.slice(0, 2), ["details", "close"], "Close app is offered while it runs, never as the first row")
            compare(menu().current, 0)
            verify(!ids.includes("play"), "no Open while it runs")
            compare(menu().rows.find(r => r.id === "close").label, "Close app")
            verify(grid.currentItem.anchored, "the card keeps its lift")
            compare(findChild(menu(), "optionsSheet").color, Theme.panel, "opaque over the Apps art, as over the Games art")
            keyClick(Qt.Key_Escape)
            verify(grid.activeFocus)
            compare(tc.shell.currentPage, "apps", "Back closed the menu only")
        }

        function test_empty_page_offers_the_store() {
            start("empty")
            openApps()
            tryVerify(() => find("appsOpenStore").activeFocus, 2000, "the Open Store button has the focus")
            verify(find("appsEmpty").visible)
            verify(!find("appsGrid").visible)
            verify(!find("appsBar").visible, "no filter bar")
            compare(find("appsEmptyText").text, "No apps yet. Apps you install from the Store show up here.")
            compare(find("appsOpenStore").text, "Open Store")
            compare(hintVerbs(), "accept Select|back Back|tabPrev_tabNext Sections")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "store")
        }

        function test_empty_page_up_goes_to_the_nav() {
            start("empty")
            openApps()
            tryVerify(() => find("appsOpenStore").activeFocus, 2000)
            keyClick(Qt.Key_Up)
            verify(find("sectionNav").activeFocus)
            compare(find("sectionNav").currentKey, "apps")
        }

        function test_a_row_beyond_the_whole_ones_is_a_peek() {
            start("apps")
            openApps()
            const grid = find("appsGrid")
            tryVerify(() => grid.activeFocus && grid.count === 11, 2000)
            const first = find("appCard_flatpak:org.example.MediaHub")
            tryVerify(() => first.opacity === 1, 2000, "a whole row is drawn whole")
            tryVerify(() => find("appCard_flatpak:org.example.Browser").opacity === Theme.peekOpacity, 2000,
                      "the last row is cut by the clip, so it is the peek row")
            for (let i = 0; i < grid.columns * 2; ++i)
                keyClick(Qt.Key_Down)
            tryVerify(() => grid.currentItem.opacity === 1, 2000, "the focused card is never the peek")
        }

        // ---- screenshots (dev.ps1 shots) ----

        function settle() { wait(900) }

        function size(w, h) {
            host.width = w
            host.height = h
        }

        function cleanup() {
            size(1280, 720)
            DeviceSettings.theme = "dreamglass"
            DeviceSettings.language = "en"
        }

        function test_zz_screenshots_default_and_many() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            size(1920, 1080)
            start("apps:" + artFixtures)
            openApps()
            tryVerify(() => find("appsGrid").activeFocus && find("appsGrid").count === 11, 2000)
            settle()
            grabImage(tc.shell).save(shotsDir + "/apps-default-1080.png")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            wait(1500)                                  // the cards scrolled into view decode their pictures
            settle()
            grabImage(tc.shell).save(shotsDir + "/apps-many-peek-1080.png")
        }

        function test_zz_screenshots_running_menu() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            size(1920, 1080)
            start("apps:" + artFixtures)
            Session.launch("org.example.Terminal", "p2")
            tryVerify(() => Session.running.some(r => r.appId === "org.example.Terminal"), 2000)
            openApps()
            const grid = find("appsGrid")
            tryVerify(() => grid.activeFocus && grid.ids[0] === "flatpak:org.example.Terminal", 2000)
            settle()
            grabImage(tc.shell).save(shotsDir + "/apps-running-1080.png")
            keyClick(Qt.Key_Menu)
            tryVerify(() => menu().opacity >= 1, 2000)
            settle()
            grabImage(tc.shell).save(shotsDir + "/apps-running-menu-1080.png")
        }

        function test_zz_screenshots_first_party() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            size(1920, 1080)
            start("firstparty")
            openApps()
            tryVerify(() => find("appsGrid").activeFocus && find("appsGrid").count === 3, 2000)
            keyClick(Qt.Key_Right)
            tryCompare(find("appsGrid"), "currentIndex", 1)
            settle()
            grabImage(tc.shell).save(shotsDir + "/apps-first-party-1080.png")
            size(1280, 720)
            settle()
            grabImage(tc.shell).save(shotsDir + "/apps-first-party-720.png")
        }

        function test_zz_screenshots_empty() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            size(1920, 1080)
            start("empty")
            openApps()
            tryVerify(() => find("appsOpenStore").activeFocus, 2000)
            settle()
            grabImage(tc.shell).save(shotsDir + "/apps-empty-1080.png")
        }

        function test_zz_screenshots_daylight_and_720() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            DeviceSettings.theme = "daylight"
            start("apps:" + artFixtures)
            openApps()
            tryVerify(() => find("appsGrid").activeFocus && find("appsGrid").count === 11, 2000)
            settle()
            grabImage(tc.shell).save(shotsDir + "/apps-daylight-720.png")
        }

        function test_zz_screenshots_turkish_with_three_pads() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            DeviceSettings.language = "tr"
            Batteries.mockClear()
            const pads = ["Wireless Controller", "Pro Controller", "Xbox Controller"]
            for (let i = 0; i < pads.length; ++i)
                Batteries.mockSet("pad" + i, 60 + i * 10, "discharging", "controller", pads[i])
            start("apps:" + artFixtures)
            openApps()
            tryVerify(() => find("appsGrid").activeFocus && find("appsGrid").count === 11, 2000)
            settle()
            grabImage(tc.shell).save(shotsDir + "/apps-tr-720.png")
            Session.launch("org.example.Terminal", "p2")
            tryVerify(() => find("appsGrid").ids[0] === "flatpak:org.example.Terminal", 2000, "the running app is first")
            keyClick(Qt.Key_Left)                       // the cursor stayed on its app, now the second
            tryVerify(() => find("appsGrid").currentItem.running, 2000)
            keyClick(Qt.Key_Menu)
            tryVerify(() => menu().opacity >= 1, 2000)
            settle()
            grabImage(tc.shell).save(shotsDir + "/apps-tr-menu-720.png")
            Batteries.mockClear()
        }
    }
}
