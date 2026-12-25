import QtQuick
import QtTest
import RuyaShell

// Games page against the mock library (8 games: 5 Steam, 3 Flatpak; plus 2 apps). Controller keys
// only. Signs in as "Ada" (p2, no PIN).
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    SignalSpy { id: launchSpy; target: Library; signalName: "launchRequested" }
    SignalSpy { id: pulseSpy; signalName: "runningChanged" }
    SignalSpy { id: sessionSpy; target: Session; signalName: "launchFinished" }

    TestCase {
        id: tc
        name: "Games"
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
                tryVerify(() => Library.items.length === (scenario === "manygames" ? 18 : 10))
            keyClick(Qt.Key_Up)                          // the section nav
            keyClick(Qt.Key_Right)
            compare(find("sectionNav").currentKey, "games")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "games")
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

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            launchSpy.clear()
            sessionSpy.clear()
            Session.mockReset()
            // Toasts of earlier tests would fill the three places and queue the new ones.
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }

        function row(name) { return find("filterSheetRow_" + name) }
        function filterButton() { return findChild(find("gamesBar"), "filterButton_0") }
        // From the grid's top row into the Filter sheet: its first row (Steam, in the default library) has the focus.
        function openFilter() {
            keyClick(Qt.Key_Up)
            tryVerify(() => filterButton().activeFocus, 2000, "Up from the first row reaches Filter")
            keyClick(Qt.Key_Return)
            tryVerify(() => row("source_steam").activeFocus, 2000, "the sheet opens on its first row")
        }

        function test_grid_and_filter() {
            start("")
            const grid = find("gamesGrid")
            tryVerify(() => grid.activeFocus, 2000, "the grid has focus")
            compare(grid.count, 8)
            tryVerify(() => find("gameCard_steam:620"), 2000, "a Steam game is shown")
            verify(!find("gameCard_flatpak:org.example.Player"), "an app is not")
            openFilter()
            keyClick(Qt.Key_Return)                      // Steam on
            compare(grid.count, 5, "behind the sheet, at once")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)                      // and the Store
            compare(grid.count, 8, "one of the two")
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Return)                      // Steam off
            compare(grid.count, 3)
            verify(row("source_steam").activeFocus, "the focus stays in the sheet")
            keyClick(Qt.Key_Escape)
            verify(filterButton().activeFocus)
            keyClick(Qt.Key_Down)
            verify(grid.activeFocus, "Down returns to the grid")
        }

        // The player changes the filter: the list starts at its top, on its first game, wherever the cursor was.
        function test_a_new_filter_starts_at_the_first_game() {
            start("manygames")
            const grid = find("gamesGrid")
            tryVerify(() => grid.activeFocus && grid.count === 16, 2000)
            grid.currentIndex = 15
            verify(grid.rowsAbove() > 0, "scrolled")
            find("gamesBar").forceActiveFocus()
            tryVerify(() => filterButton().activeFocus)
            keyClick(Qt.Key_Return)
            tryVerify(() => row("source_steam").activeFocus)
            for (const [key, count] of [[Qt.Key_Return, 5], [Qt.Key_Down, 5], [Qt.Key_Return, 16], [Qt.Key_Up, 16], [Qt.Key_Return, 11]]) {
                keyClick(key)
                compare(grid.count, count)
                if (key !== Qt.Key_Return)
                    continue
                compare(grid.currentIndex, 0)
                compare(grid.currentItem.itemId, grid.ids[0])
                compare(grid.rowsAbove(), 0, "from the top")
                grid.currentIndex = grid.count - 1
            }
        }

        // The last game goes while the page is open and nobody uninstalled it here: the Store button has the focus.
        function test_the_last_game_that_goes_hands_the_focus_to_the_store() {
            start("")
            tryVerify(() => find("gamesGrid").activeFocus, 2000)
            for (const g of Library.games.slice())
                Library.mockRemoveItem(g.id)
            tryVerify(() => find("gamesOpenStore").activeFocus, 2000)
        }

        function hintVerbs(buttons) {
            return buttons.map(b => findChild(find("hintBar"), "hint_" + b)).map((h, i) => h ? buttons[i] + " " + h.verb : "").join("|")
        }

        // The bar's items say what A does (04 §5.8 "Hints"); its sheet says its own.
        function test_the_bars_hints_say_what_a_does() {
            start("")
            const grid = find("gamesGrid")
            tryVerify(() => grid.activeFocus, 2000)
            const verbs = () => hintVerbs(["accept", "options", "left_right", "back", "tabPrev_tabNext"])
            compare(verbs(), "accept Open|options Options||back Back|tabPrev_tabNext Sections", "on the grid A opens the game")
            openFilter()
            tryVerify(() => verbs() === "accept Select|||back Close|", 2000, "a row of the sheet")
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Escape)
            tryVerify(() => verbs() === "accept Open|||back Back|tabPrev_tabNext Sections", 2000, "a button")
            keyClick(Qt.Key_Left)
            verify(find("filterChip_source_steam").activeFocus)
            tryVerify(() => verbs() === "accept Remove|||back Back|tabPrev_tabNext Sections", 2000, "a chip")
        }

        // RUY-1337: a card grid says Open for a game, as the Apps page does for an app, and Resume while it runs;
        // an empty library has the Store button to select.
        function test_hint_says_open_then_resume_and_select_when_empty() {
            start("")
            const grid = find("gamesGrid")
            tryVerify(() => grid.activeFocus, 2000)
            tryCompare(findChild(find("hintBar"), "hint_accept"), "verb", "Open")
            Session.launch("org.example.Racer", "p2")
            tryVerify(() => grid.currentRunning, 2000)
            tryCompare(findChild(find("hintBar"), "hint_accept"), "verb", "Resume")
        }

        // ADR-065: while Library1 is still reading, a library with no game yet is not called empty.
        function test_a_library_that_is_read_is_not_empty_data() {
            return [{ tag: "it ends in games", scenario: "steamonly", focus: "gamesGrid" },
                    { tag: "it ends in none", scenario: "empty", focus: "gamesOpenStore" }]
        }
        function test_a_library_that_is_read_is_not_empty(data) {
            Library.resetMockForTests(data.scenario)
            Library.mockHoldFirstRead("p2", true)
            signIn()
            keyClick(Qt.Key_PageDown)
            tryCompare(tc.shell, "currentPage", "games")
            tryVerify(() => find("gamesLoading").visible && find("gamesLoading").activeFocus)
            verify(!find("gamesEmpty").visible)
            compare(hintVerbs(["accept", "back"]), "|back Back")
            keyClick(Qt.Key_Return)
            compare(tc.shell.currentPage, "games", "nothing to open yet")
            keyClick(Qt.Key_Up)
            verify(find("sectionNav").activeFocus, "the way out")
            keyClick(Qt.Key_Down)
            verify(find("gamesLoading").activeFocus)
            Library.mockHoldFirstRead("p2", false)
            tryCompare(Library, "itemsLoaded", true)
            tryVerify(() => find(data.focus).activeFocus, 2000)
            verify(!find("gamesLoading").visible)
            compare(find("gamesEmpty").visible, data.scenario === "empty")
            Profiles.lock()
        }

        // The list call fails while "Loading…" has the focus: `itemsLoaded` is all that changes.
        function test_a_list_that_fails_ends_the_loading() {
            Library.resetMockForTests("empty")
            Library.mockHoldFirstRead("p2", true)
            signIn()
            keyClick(Qt.Key_PageDown)
            tryCompare(tc.shell, "currentPage", "games")
            tryVerify(() => find("gamesLoading").activeFocus)
            tryVerify(() => Library.mockPendingReplies() === 0)
            Library.mockFailList(true)
            Library.mockListDelayed(0)
            tryCompare(Library, "itemsLoaded", true)
            tryVerify(() => find("gamesOpenStore").activeFocus, 2000)
            verify(!find("gamesLoading").visible)
        }

        function test_empty_library_hint_says_select() {
            start("empty")
            tryVerify(() => find("gamesOpenStore").activeFocus, 2000)
            tryCompare(findChild(find("hintBar"), "hint_accept"), "verb", "Select")
        }

        function test_launch_request() {
            start("")
            tryVerify(() => find("gamesGrid").activeFocus, 2000)
            keyClick(Qt.Key_Return)
            tryCompare(launchSpy, "count", 1)
            compare(launchSpy.signalArguments[0][0], "flatpak:org.example.Racer")
            compare(launchSpy.signalArguments[0][1], "flatpak:org.example.Racer")
        }

        // T-386: Play reaches Session1.Launch with the app id and the signed-in profile.
        function test_play_starts_the_game() {
            start("")
            const grid = find("gamesGrid")
            tryVerify(() => grid.activeFocus, 2000)
            openFilter()
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)                      // the Store
            keyClick(Qt.Key_Escape)
            compare(grid.count, 3)
            keyClick(Qt.Key_Down)
            verify(grid.activeFocus)
            const shown = Notifications.shownCount
            keyClick(Qt.Key_Return)
            tryCompare(sessionSpy, "count", 1)
            compare(sessionSpy.signalArguments[0][0], "org.example.Racer")
            compare(sessionSpy.signalArguments[0][1], "p2")
            compare(sessionSpy.signalArguments[0][2], "ok")
            tryVerify(() => Session.instanceOf("org.example.Racer", "p2").appId === "org.example.Racer")
            tryVerify(() => find("launchSplash").shown, 2000, "the launch splash is the feedback")
            wait(50)
            compare(Notifications.shownCount, shown, "no toast: not Starting, not an error")
        }

        // Which library items Session1 can start: Flatpak ids, not Steam (T-147).
        function test_session_app_ids() {
            compare(Library.sessionAppId("flatpak:org.example.Racer"), "org.example.Racer")
            compare(Library.sessionAppId("steam:620"), "")
            compare(Library.sessionAppId("nope"), "")
        }

        // A Steam game has no Session1 launch path: Accept opens its details, with no launch and no
        // error toast per press (T-147).
        function test_a_steam_card_opens_details_and_launches_nothing() {
            start("")
            tryVerify(() => find("gamesGrid").activeFocus, 2000)
            const shown = Notifications.shownCount
            keyClick(Qt.Key_Right)                           // Counter Strike (Turbo Racer is first)
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "appDetail")
            wait(50)
            compare(sessionSpy.count, 0)
            compare(launchSpy.count, 0)
            compare(Notifications.shownCount, shown)
            compare(Session.running.length, 0)
        }

        // The service refuses (an id it does not know): the error toast names the game, not the spec.
        function test_refused_launch_shows_an_error_toast() {
            start("")
            tryVerify(() => find("gamesGrid").activeFocus, 2000)
            const shown = Notifications.shownCount
            tc.shell.launchApp("org.nope.Missing", "Portal 2", "")
            tryCompare(sessionSpy, "count", 1)
            compare(sessionSpy.signalArguments[0][0], "org.nope.Missing")
            compare(sessionSpy.signalArguments[0][1], "p2")
            compare(sessionSpy.signalArguments[0][2], "unknown-app")
            tryCompare(Notifications, "shownCount", shown + 1)
            const toast = Notifications.model.get(Notifications.model.count - 1)
            compare(toast.text, "Portal 2 could not start")
            compare(toast.kind, "error")
            compare(Session.running.length, 0)
        }

        function test_accept_pulses_the_card() {
            start("")
            tryVerify(() => find("gamesGrid").activeFocus, 2000)
            const card = find("gamesGrid").currentItem
            verify(card)
            const pulse = findChild(card, "pulseAnimation")
            verify(pulse, "the card has a pulse animation")
            pulseSpy.target = pulse
            pulseSpy.clear()
            keyClick(Qt.Key_Return)
            tryCompare(launchSpy, "count", 1)
            tryVerify(() => pulseSpy.count > 0, 2000, "Accept pulses the game card")
        }

        function test_recent() {
            start("")
            const r = Library.recent
            compare(r.length, 8)
            for (let i = 1; i < r.length; ++i)
                verify(r[i - 1].lastPlayed >= r[i].lastPlayed, "newest first")
            verify(r.every(i => i.lastPlayed > 0))
        }

        // RUY-1880: `added` (when the library first saw the item) reaches the items: the mock has some within
        // the last 14 days, some older and some unknown (0).
        function test_added_reaches_the_items() {
            start("")
            const items = Library.items
            verify(items.every(i => typeof i.added === "number"), "every item has `added`")
            const now = Date.now() / 1000
            const week = 14 * 24 * 60 * 60
            verify(items.some(i => i.added > now - week), "a recent one")
            verify(items.some(i => i.added > 0 && i.added < now - week), "an old one")
            verify(items.some(i => i.added === 0), "an unknown one")
        }

        function test_empty_state() {
            start("empty")
            verify(find("gamesEmpty").visible)
            tryVerify(() => find("gamesOpenStore").activeFocus, 2000, "the button has focus")
            verify(!find("gamesBar").visible, "no filter bar")
            compare(find("gamesOpenStore").kind, "action", "RUY-513")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "store")
        }

        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start("")
            tryVerify(() => find("gamesGrid").activeFocus, 2000)
            keyClick(Qt.Key_Right)
            wait(800)
            grabImage(tc.shell).save(shotsDir + "/21-games-grid.png")
        }

        // RUY-2091: no game is known yet, and the library is still read.
        function test_zz_screenshots_loading() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            Library.resetMockForTests("steamonly")
            Library.mockHoldFirstRead("p2", true)
            signIn()
            keyClick(Qt.Key_PageDown)
            tryVerify(() => find("gamesLoading")?.activeFocus ?? false)
            wait(800)
            grabImage(tc.shell).save(shotsDir + "/21c-games-loading.png")
        }

        // T-386: Play on a game the service refuses.
        function test_zz_screenshots_launch_failed() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start("")
            tryVerify(() => find("gamesGrid").activeFocus, 2000)
            tc.shell.launchApp("org.nope.Missing", "Portal 2", "")
            tryCompare(sessionSpy, "count", 1)
            tryVerify(() => Notifications.model.count >= 1, 2000, "the error toast is up")
            wait(800)
            grabImage(tc.shell).save(shotsDir + "/21b-games-launch-failed.png")
        }
    }
}
