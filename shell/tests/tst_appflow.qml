import QtQuick
import QtTest
import RuyaShell
import "HubKeys.js" as HubKeys

// Full-screen apps (T-147): Play -> launch splash -> the app's window gets the focus; Guide opens the
// quick menu over the app; Home leaves the app running behind (a Running pill, Accept resumes);
// Close app stops it; a launch that fails, crashes or hangs; toasts wait while an app is in front.
// The mock Session answers the launch; the app window is a stand-in item the test hands to
// Shell.addApp, as the compositor does on Linux. Controller keys only. Signs in as "Ada" (p2), whose
// newest library item is the Flatpak game Turbo Racer (the mock Steam games have no Session1 path).
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    // A window of an app: records the keys it receives and takes them all, like a game.
    Component {
        id: appComponent
        Item {
            objectName: "standInApp"
            property string appId: "org.example.Racer"
            property int pid: 0
            property var keys: []
            Keys.onPressed: event => {
                keys = keys.concat([event.key])
                event.accepted = true
            }
        }
    }

    // A "game" with something to look at behind the quick menu (screenshots).
    Component {
        id: pictureAppComponent
        Rectangle {
            objectName: "standInApp"
            property string appId: "org.example.Racer"
            color: "steelblue"
            Rectangle { anchors { left: parent.left; right: parent.right; bottom: parent.bottom } height: parent.height / 3; color: "darkgreen" }
            Rectangle { x: parent.width * 0.55; y: parent.height * 0.2; width: parent.width * 0.2; height: width; radius: width / 2; color: "gold" }
        }
    }

    SignalSpy { id: launchedSpy; target: Session; signalName: "launchFinished" }
    SignalSpy { id: stoppedSpy; target: Session; signalName: "stopFinished" }
    SignalSpy { id: exitedSpy; target: Session; signalName: "appExited" }
    SignalSpy { id: killedSpy; target: Session; signalName: "killFinished" }
    SignalSpy { id: offerSpy; signalName: "offersForceQuitChanged" }     // target: the splash, per test

    TestCase {
        id: tc
        name: "AppFlow"
        when: windowShown

        property Shell shell: null
        readonly property string racerCard: "homeCard_continue_flatpak:org.example.Racer"

        function find(name) { return findChild(tc.shell, name) }

        function start() {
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
            tryVerify(() => Library.available)
            tryVerify(() => Library.items.length === 10)
            tryVerify(() => find("homePlay").activeFocus, 2000, "Play takes focus after sign-in")
            compare(find("heroTitle").text, "Turbo Racer")
        }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.reducedMotion = false
            Library.resetMockForTests("")
            Session.mockReset()
            launchedSpy.clear()
            stoppedSpy.clear()
            exitedSpy.clear()
            killedSpy.clear()
            offerSpy.target = null
            offerSpy.clear()
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }

        function cleanup() {
            DeviceSettings.reducedMotion = false
            DeviceSettings.pauseGamesInHub = true
        }

        // Play on the hero, the answer, and the app's window: the app item is returned focused.
        function playRacer(appId) {
            keyClick(Qt.Key_Return)
            tryCompare(launchedSpy, "count", 1)
            compare(launchedSpy.signalArguments[0][2], "ok")
            tryVerify(() => Session.running.length === 1)
            const app = createTemporaryObject(appComponent, host, { appId: appId ?? "org.example.Racer" })
            verify(app)
            tc.shell.addApp(app, "p2")
            tryVerify(() => app.activeFocus, 2000, "the app takes the focus")
            return app
        }

        function toastTexts() {
            const out = []
            for (let i = 0; i < Notifications.model.count; ++i)
                out.push(Notifications.model.get(i).text)
            return out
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

        // What the hint bar is given: "<action> <verb>|..." in order.
        function hintBarHints() {
            return find("hintBar").hints.map(h => (h.action ?? h.actions.join("_")) + " " + h.text).join("|")
        }

        // ---- launch ----------------------------------------------------------------------------

        function test_play_runs_the_splash_until_the_window_then_focus_goes_to_the_app() {
            start()
            keyClick(Qt.Key_Return)                         // Play on Turbo Racer
            const splash = find("launchSplash")
            tryVerify(() => splash.shown, 2000, "the splash comes up at once")
            tryVerify(() => splash.activeFocus, 2000, "it holds the focus")
            compare(find("launchTitle").text, "Turbo Racer")
            tryCompare(launchedSpy, "count", 1)
            compare(launchedSpy.signalArguments[0][0], "org.example.Racer")
            compare(launchedSpy.signalArguments[0][1], "p2")
            compare(launchedSpy.signalArguments[0][2], "ok")
            tryCompare(find("launchStatus"), "text", "Starting…")
            compare(hintVerbs(), "", "nothing to press while it starts")

            // Input to the shell is locked: Down and Accept reach nothing, and no second launch starts.
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            Library.launch("flatpak:org.example.Racer")      // a second Play while one is pending
            wait(60)
            verify(splash.shown && splash.activeFocus)
            verify(!find("homeRow_continue").focused && !find("homePlay").activeFocus)
            compare(launchedSpy.count, 1, "a second Play while a launch is pending is ignored")
            compare(Notifications.model.count, 0, "no Starting toast: the splash is the feedback")

            const app = createTemporaryObject(appComponent, host)
            tc.shell.addApp(app, "p2")
            tryVerify(() => app.activeFocus, 2000, "the app's first window gets the focus")
            tryCompare(splash, "shown", false)
            verify(tc.shell.appOpen)
            verify(!tc.shell.launching)

            keyClick(Qt.Key_Left)
            keyClick(Qt.Key_Return)
            compare(app.keys, [Qt.Key_Left, Qt.Key_Return], "arrows and Accept reach the app")
        }

        function test_guide_opens_the_quick_menu_with_resume_first_and_back_returns() {
            start()
            // The Hub freezes the game and the mock answers a tick later: the card line turns from "Just
            // started" to "Paused" at a moment the test does not control (RUY-421). Pausing is tst_hub_pause's.
            DeviceSettings.pauseGamesInHub = false
            const app = playRacer()
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemActions").activeFocus, 2000, "the quick menu opens over the app")
            verify(!app.activeFocus)
            compare(find("hubRows").currentIndex, 0)
            verify(HubKeys.onFront(tc), "Resume has the focus")
            compare(HubKeys.frontName(tc), "Turbo Racer")
            compare(HubKeys.frontState(tc), "Running")
            compare(hintVerbs(), "accept Resume")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_X)
            compare(app.keys.length, 0, "no key reached the app")
            keyClick(Qt.Key_Escape)
            tryVerify(() => app.activeFocus, 2000, "Back returns the focus to the app")
            verify(!find("systemPanel").open)
            compare(app.keys.length, 0)

            keyClick(Qt.Key_HomePage)
            tryVerify(() => HubKeys.onFront(tc))
            keyClick(Qt.Key_Return)                          // Resume
            tryVerify(() => app.activeFocus && !find("systemPanel").open)
        }

        function test_the_quick_menu_without_an_app_has_no_app_part() {
            start()
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemActions").activeFocus)
            compare(find("systemPanel").hasApp, false)
            verify(!HubKeys.frontRow(tc), "no app has a row")
            verify(!find("quickMenuItem_home"))
            verify(!find("quickMenuItem_volume"), "no volume row (RUY-2032)")
            // Nothing runs: the tab has no row, the focus is on the tab bar.
            verify(find("hubTabBar").activeFocus, "the tab bar has the focus")
            compare(hintVerbs(), "back Close")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("systemPanel").open)
            tryVerify(() => find("homePlay").activeFocus, 2000, "Back returns to Play")
        }

        // The menu has no volume row (RUY-2032): Left/Right on its rows never touch the volume, the volume keys do.
        function test_the_open_menu_leaves_the_volume_to_the_volume_keys() {
            start()
            Audio.mockReset()
            tryVerify(() => Audio.volume >= 0)
            Audio.setVolume(40)
            tryCompare(Audio, "volume", 40)
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemActions").activeFocus)
            tryCompare(find("volumeOsd"), "shown", false, 5000)
            keyClick(Qt.Key_Right)
            compare(find("systemPanel").currentTab, "notifications")
            keyClick(Qt.Key_Left)
            keyClick(Qt.Key_Left)
            verify(find("systemPanel").open, "Left/Right never close the menu")
            keyClick(Qt.Key_VolumeDown)
            tryCompare(Audio, "volume", 35, 2000, "one step, from the key alone")
            tryCompare(find("volumeOsd"), "opacity", 1, 2000, "the OSD shows it over the menu")
            verify(find("systemPanel").open)
            keyClick(Qt.Key_Escape)
        }

        // ---- Home and Close ---------------------------------------------------------------------

        // ---- Coming back from a game (02 §1.10, RUY-2100): Home is as the player left it ----

        function leaveByHubsHome() {
            keyClick(Qt.Key_HomePage)
            tryVerify(() => HubKeys.onFront(tc))
            HubKeys.goTo(tc, "home")
            keyClick(Qt.Key_Return)
            tryVerify(() => !tc.shell.appOpen, 2000)
        }
        // The game in front ends by itself, or the player leaves it by the Hub's Home or its Close app.
        function leave(how, app) {
            if (how === "home") {
                leaveByHubsHome()
            } else if (how === "close") {
                Session.mockStopDelay(100)
                closeGameFromHub()
                tc.shell.removeApp(app)
                tryVerify(() => Session.running.length === 0 && !tc.shell.closingScreen, 3000)
            } else {
                Session.mockEndFromOutside(Session.running[0].instance)
                tc.shell.removeApp(app)
                tryVerify(() => Session.running.length === 0)
            }
        }
        function onCard(row, id) {
            const column = find("homeColumn")
            tryVerify(() => column.activeFocus, 2000, "the focus is in the rows")
            compare([column.currentRowId, column.currentId], [row, id])
            tryVerify(() => column.lift === 1, 2000, "the rows are up")
        }
        function atRest(button) {
            tryVerify(() => find(button).activeFocus, 2000, "the focus is on " + button)
            tryVerify(() => find("homeColumn").lift === 0, 2000, "Home is at rest")
        }
        function downTo(row) {
            keyClick(Qt.Key_Down)
            for (let i = 0; i < 3 && find("homeColumn").currentRowId !== row; ++i)
                keyClick(Qt.Key_Down)
            compare(find("homeColumn").currentRowId, row)
        }

        function test_home_comes_back_as_it_was_left_data() {
            const out = []
            for (const how of ["itself", "home", "close"]) {
                for (const from of ["play", "details", "continue", "pinned"])
                    out.push({ tag: from + ", " + how, how: how, from: from })
            }
            return out
        }
        function test_home_comes_back_as_it_was_left(data) {
            // The mock Store has Turbo Racer as not installed, so its game page has no Play: there it is Block Puzzle.
            const appId = data.from === "details" ? "org.example.Puzzle" : "org.example.Racer"
            const game = "flatpak:" + appId
            start()
            compare(find("homeColumn").lift, 0, "a sign-in starts at rest")
            Library.pinItem(game)
            tryVerify(() => find("homeColumn").rows.some(r => r.id === "pinned" && r.ids.includes(game)))
            if (data.from === "details") {
                downTo("continue")
                for (let i = 0; i < 8 && find("homeColumn").currentId !== game; ++i)
                    keyClick(Qt.Key_Right)
                keyClick(Qt.Key_Up)
                keyClick(Qt.Key_Up)
                atRest("homePlay")
                compare(find("heroTitle").text, "Block Puzzle")
                keyClick(Qt.Key_Right)
                keyClick(Qt.Key_Return)
                tryCompare(tc.shell, "currentPage", "appDetail")
                tryVerify(() => find("detailPrimary").activeFocus && find("detailPrimary").text === "Play", 5000,
                          "the Store has said that it is installed")
            } else if (data.from !== "play") {
                downTo(data.from)
                compare(find("homeColumn").currentId, game)
            }
            const app = playRacer(appId)
            leave(data.how, app)
            if (data.from === "details" && data.how === "itself") {
                tryVerify(() => find("detailPrimary").activeFocus, 2000, "the game page is what was left")
                keyClick(Qt.Key_Escape)
            }
            if (data.from === "play" || data.from === "details") {
                atRest(data.from === "play" ? "homePlay" : "homeDetails")
                tryVerify(() => find("homeColumn").currentId === game, 2000, "the hero still shows the game")
                compare(find("homePlay").text, data.how === "home" ? "Resume" : "Play")
            } else {
                onCard(data.from, game)
            }
            compare(tc.shell.gameReturn, null, "used once")
        }

        // The Hub opened and closed over the splash does not touch the place.
        function test_the_hub_over_the_splash_keeps_the_place() {
            start()
            downTo("continue")
            const id = find("homeColumn").currentId
            keyClick(Qt.Key_Return)
            tryVerify(() => find("launchSplash").activeFocus, 2000)
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemPanel").open)
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("launchSplash").activeFocus, 2000)
            tryVerify(() => Session.running.length === 1)
            const app = createTemporaryObject(appComponent, host)
            tc.shell.addApp(app, "p2")
            tryVerify(() => app.activeFocus, 2000)
            leave("itself", app)
            onCard("continue", id)
        }

        // A launch that failed has no game to come back from: a window that comes later is not its.
        function test_a_failed_launch_leaves_no_place_behind() {
            start()
            downTo("continue")
            keyClick(Qt.Key_Return)
            tryVerify(() => tc.shell.launching)
            tc.shell.endLaunch(true)
            tryVerify(() => find("homeColumn").activeFocus)
            compare(tc.shell.gameReturn, null)
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Up)
            tryVerify(() => find("homePlay").activeFocus)
            const app = createTemporaryObject(appComponent, host)
            tc.shell.addApp(app, "p2")
            tryVerify(() => app.activeFocus, 2000)
            tc.shell.removeApp(app)
            atRest("homePlay")
        }

        // It fails under the Hub: closing the Hub gives the card back.
        function test_a_launch_that_fails_under_the_hub_gives_the_card_back() {
            start()
            downTo("continue")
            const id = find("homeColumn").currentId
            keyClick(Qt.Key_Return)
            tryVerify(() => find("launchSplash").activeFocus, 2000)
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemPanel").open)
            tc.shell.endLaunch(true)
            keyClick(Qt.Key_Escape)
            onCard("continue", id)
            compare(tc.shell.gameReturn, null)
        }

        // Another game than the one started from Home is in front: its card (02 §1.6), whatever the place was.
        function test_home_from_a_game_chosen_in_the_hub_shows_its_card() {
            start()
            playRacer()                                      // from Play
            const puzzle = createTemporaryObject(appComponent, host, { appId: "org.example.Puzzle" })
            tc.shell.addApp(puzzle, "p2")
            tryVerify(() => puzzle.activeFocus, 2000)
            leaveByHubsHome()
            tryVerify(() => find("homeColumn").activeFocus, 2000)
            compare(Library.item(find("homeColumn").currentId).title, "Block Puzzle")
        }

        // The game started from Home ends behind another one, which then ends too: nothing of it is left.
        function test_a_place_ends_with_its_game() {
            start()
            downTo("continue")
            const racer = playRacer()
            const puzzle = createTemporaryObject(appComponent, host, { appId: "org.example.Puzzle" })
            tc.shell.addApp(puzzle, "p2")
            tryVerify(() => puzzle.activeFocus, 2000)
            verify(tc.shell.gameReturn)
            // With the first list that is without it: later ones say the same and must not be needed.
            const atEnd = []
            const note = () => noteEnd(atEnd)
            Session.runningChanged.connect(note)
            Session.mockEndFromOutside(Session.running[0].instance)
            tc.shell.removeApp(racer)
            tryVerify(() => Session.running.length === 0)
            Session.runningChanged.disconnect(note)
            verify(puzzle.activeFocus)
            compare(atEnd[0], null)
            compare(tc.shell.gameReturn, null)
        }
        // For `Session.runningChanged`: the place at each list that is empty.
        function noteEnd(out) {
            if (Session.running.length === 0)
                out.push(tc.shell.gameReturn)
        }

        // It ends while the splash of another app is up: the place is gone once that app is in front.
        function test_a_place_ends_with_its_game_under_a_splash() {
            start()
            downTo("continue")
            const racer = playRacer()
            tc.shell.goToAppOfNotification({ appId: "org.example.Puzzle" }, "")
            verify(tc.shell.launching)
            tryVerify(() => Session.running.length === 2)
            Session.mockEndFromOutside(Session.running.find(r => r.appId === "org.example.Racer").instance)
            tc.shell.removeApp(racer)
            tryVerify(() => Session.running.length === 1)
            verify(tc.shell.gameReturn, "which app will be in front is not known yet")
            const puzzle = createTemporaryObject(appComponent, host, { appId: "org.example.Puzzle" })
            tc.shell.addApp(puzzle, "p2")
            tryVerify(() => puzzle.activeFocus, 2000)
            compare(tc.shell.gameReturn, null)
        }

        // It ends behind a window that Session1 has not named yet and that calls itself like the game.
        function test_a_place_ends_when_the_front_window_is_named_late() {
            start()
            downTo("continue")
            const racer = playRacer()
            const game = Session.running[0].instance
            Session.launch("org.example.Puzzle", "p2")
            tryVerify(() => Session.running.length === 2)
            const other = Session.running.find(r => r.appId === "org.example.Puzzle").instance
            Session.mockDelayPidAnswers(-1)
            const front = createTemporaryObject(appComponent, host, { pid: Session.mockPidOf(other) })
            tc.shell.addApp(front, "p2")
            tryVerify(() => front.activeFocus, 2000)
            Session.mockEndFromOutside(game)
            tc.shell.removeApp(racer)
            tryVerify(() => Session.running.length === 1)
            verify(tc.shell.frontLookupPending)
            verify(tc.shell.gameReturn, "it may be the game's own next window")
            Session.mockDelayPidAnswers(0)
            tryCompare(tc.shell, "frontLookupPending", false)
            compare(tc.shell.gameReturn, null)
        }

        // The splash has ended for a window with a name of its own, and Session does not list the run yet: it has not ended.
        function test_a_place_waits_for_the_run_to_be_listed() {
            start()
            downTo("continue")
            keyClick(Qt.Key_Return)
            verify(tc.shell.launching)
            const app = createTemporaryObject(appComponent, host, { appId: "racer.x86_64" })
            tc.shell.addApp(app, "p2")
            tc.shell.endLaunch(false)
            compare(Session.running.length, 0)
            tryVerify(() => app.activeFocus, 2000)
            verify(tc.shell.gameReturn)
        }

        // Its record leaves before its window, which has a name of its own: the game is still what is in front.
        function test_a_place_lasts_while_the_games_own_window_is_in_front() {
            start()
            downTo("continue")
            const id = find("homeColumn").currentId
            keyClick(Qt.Key_Return)
            tryVerify(() => Session.running.length === 1)
            const app = createTemporaryObject(appComponent, host, { appId: "racer.x86_64", pid: Session.mockPidOf(Session.running[0].instance) })
            tc.shell.addApp(app, "p2")
            tryCompare(tc.shell, "frontLookupPending", false)
            tryVerify(() => app.activeFocus, 2000)
            Session.mockEndFromOutside(Session.running[0].instance)
            tryVerify(() => Session.running.length === 0)
            verify(tc.shell.gameReturn)
            tc.shell.removeApp(app)
            onCard("continue", id)
            compare(tc.shell.gameReturn, null)
        }

        // One window of the game goes and its next one comes (an installer, then the game): still the same game.
        function test_the_place_lasts_over_the_windows_of_a_game() {
            start()
            downTo("continue")
            const id = find("homeColumn").currentId
            const first = playRacer()
            tc.shell.removeApp(first)
            verify(tc.shell.gapInstance !== "")
            onCard("continue", id)
            const second = createTemporaryObject(appComponent, host)
            tc.shell.addApp(second, "p2")
            tryVerify(() => second.activeFocus, 2000)
            verify(tc.shell.gameReturn)
            leave("itself", second)
            onCard("continue", id)
            tryCompare(tc.shell, "gameReturn", null)
        }

        // Between two windows of the game the player goes on from its card: Back from a page is where that page was opened,
        // and the game's end moves nothing.
        function test_a_page_opened_between_two_windows_ends_the_place() {
            start()
            tc.shell.windowGapMs = 600000
            downTo("continue")
            const id = find("homeColumn").currentId
            const app = playRacer()
            tc.shell.removeApp(app)
            onCard("continue", id)
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Up)
            atRest("homePlay")
            keyClick(Qt.Key_Right)
            tryVerify(() => find("homeDetails").activeFocus)
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "appDetail")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "")
            verify(tc.shell.gapInstance !== "", "still between two windows")
            atRest("homeDetails")
            Session.mockEndFromOutside(Session.running[0].instance)
            tryVerify(() => Session.running.length === 0)
            tryCompare(tc.shell, "gapInstance", "")
            atRest("homeDetails")
        }

        // An app started over the game (a notification's) that ends, or never starts: the game's place is as it was.
        function test_an_app_started_over_the_game_leaves_its_place_data() {
            return [{ tag: "it ends", fails: false }, { tag: "it fails", fails: true }]
        }
        function test_an_app_started_over_the_game_leaves_its_place(data) {
            start()
            downTo("continue")
            const id = find("homeColumn").currentId
            const racer = playRacer()
            tc.shell.goToAppOfNotification({ appId: "org.example.Puzzle" }, "")
            verify(tc.shell.launching)
            if (data.fails) {
                tc.shell.endLaunch(true)
            } else {
                tryVerify(() => Session.running.length === 2)
                const puzzle = createTemporaryObject(appComponent, host, { appId: "org.example.Puzzle" })
                tc.shell.addApp(puzzle, "p2")
                tryVerify(() => puzzle.activeFocus, 2000)
                Session.mockEndFromOutside(Session.running.find(r => r.appId === "org.example.Puzzle").instance)
                tc.shell.removeApp(puzzle)
                tryVerify(() => Session.running.length === 1)
            }
            tryVerify(() => racer.activeFocus, 2000, "the game is in front again")
            leave("itself", racer)
            onCard("continue", id)
            compare(tc.shell.gameReturn, null)
        }

        function test_home_leaves_the_game_running_with_its_card_focused_and_accept_resumes() {
            start()
            keyClick(Qt.Key_Down)                            // from its card
            const app = playRacer()
            keyClick(Qt.Key_HomePage)
            tryVerify(() => HubKeys.onFront(tc))
            keyClick(Qt.Key_Down)
            verify(find("quickMenuItem_home").focused)
            keyClick(Qt.Key_Return)                          // Home
            tryVerify(() => !tc.shell.appOpen, 2000)
            tryVerify(() => find("homeRow_continue").focused, 2000, "the focus is on the Recent row")
            tryVerify(() => find("homeColumn").lift === 1, 2000, "so the rows are up")
            const card = find(tc.racerCard)
            verify(card, "the game's card is there")
            verify(card.focused, "and focused")
            verify(card.running, "with its Running pill")
            compare(card.stateText, "Running")
            verify(!app.activeFocus, "the app lost the focus")
            compare(Session.running.length, 1, "it keeps running")
            compare(tc.shell.apps.length, 1)
            verify(tc.shell.appRunning)
            keyClick(Qt.Key_Left)                            // some keys on Home: the update service hears them
            keyClick(Qt.Key_Left)
            compare(Update.mockLastActivityAppRunning(), true, "the update service is told a game runs behind Home")
            compare(app.keys.length, 0, "Home's keys did not reach the app")

            // Accept on the Running card resumes the same window, with no second launch.
            keyClick(Qt.Key_Return)
            tryVerify(() => app.activeFocus, 2000, "Accept on the Running card resumes the app")
            verify(tc.shell.appOpen)
            compare(launchedSpy.count, 1, "no new launch")
            compare(Session.running.length, 1)
        }

        function test_a_window_that_names_its_app_late_resumes_from_its_card() {
            // T-435, ACBR (Electron) on the Dell: the compositor hands the window over before the
            // client sets its app_id. Accept on the Running card launched again ("ACBR is already
            // running") instead of bringing the window back.
            start()
            keyClick(Qt.Key_Down)                            // from its card
            keyClick(Qt.Key_Return)                          // Play on Turbo Racer
            tryCompare(launchedSpy, "count", 1)
            tryVerify(() => Session.running.length === 1)
            const app = createTemporaryObject(appComponent, host, { appId: "" })
            verify(app)
            tc.shell.addApp(app, "p2")
            tryVerify(() => app.activeFocus, 2000, "the window without an id ends the splash and takes the focus")
            app.appId = "org.example.Racer"                  // the client names its app now
            tryVerify(() => tc.shell.windowOf("org.example.Racer") !== undefined, 2000, "the record takes the id")
            compare(tc.shell.windowOf("org.example.Racer").item, app)
            keyClick(Qt.Key_HomePage)
            tryVerify(() => HubKeys.onFront(tc))
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)                          // Home
            tryVerify(() => find("homeRow_continue").focused, 2000)
            const card = find(tc.racerCard)
            verify(card && card.focused && card.running, "the Running card has the focus")
            keyClick(Qt.Key_Return)
            tryVerify(() => app.activeFocus, 2000, "Accept on the Running card resumes the window")
            compare(launchedSpy.count, 1, "no new launch")
            compare(toastTexts().length, 0, "no 'is running' toast")
            // The quick menu over it closes that instance.
            const instance = Session.running[0].instance
            keyClick(Qt.Key_HomePage)
            tryVerify(() => HubKeys.onFront(tc))
            HubKeys.toClose(tc)
            keyClick(Qt.Key_Return)
            tryCompare(stoppedSpy, "count", 1)
            compare(stoppedSpy.signalArguments[0][0], instance)
        }

        function test_hero_play_says_resume_while_the_game_runs_behind_home() {
            start()
            const app = playRacer()
            keyClick(Qt.Key_HomePage)
            tryVerify(() => HubKeys.onFront(tc))
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("homePlay").activeFocus)
            compare(find("heroBlock").primaryText, "Resume")
            keyClick(Qt.Key_Return)
            tryVerify(() => app.activeFocus, 2000)
        }

        function test_close_game_stops_the_game_and_the_pill_goes_when_it_has_exited() {
            start()
            keyClick(Qt.Key_Down)                            // from its card
            const app = playRacer()
            const instance = Session.running[0].instance
            keyClick(Qt.Key_HomePage)
            tryVerify(() => HubKeys.onFront(tc))
            HubKeys.toClose(tc)
            keyClick(Qt.Key_Return)
            tryCompare(stoppedSpy, "count", 1)
            compare(stoppedSpy.signalArguments[0][0], instance)
            compare(stoppedSpy.signalArguments[0][1], "ok")
            tryVerify(() => !tc.shell.appOpen, 2000, "Home is in front")
            tryCompare(exitedSpy, "count", 1)
            compare(exitedSpy.signalArguments[0][3], "quit")
            tryVerify(() => !find(tc.racerCard).running, 2000, "the pill is gone after AppExited")
            tryVerify(() => Session.running.length === 0, 2000)     // the list follows AppExited with its own answer
            compare(Notifications.model.count, 0, "a normal quit is silent")
            tc.shell.removeApp(app)                          // the compositor drops the window
            wait(100)
            verify(find("homeRow_continue").focused, "an app behind Home going away leaves the focus where it was")
            verify(!tc.shell.appOpen)
            verify(!tc.shell.appRunning)
        }

        // ---- the closing screen (T-458) ---------------------------------------------------------

        // Guide, the app's Options menu, Close app: the game is asked to stop and the closing screen comes up.
        function closeGameFromHub() {
            keyClick(Qt.Key_HomePage)
            tryVerify(() => HubKeys.onFront(tc))
            HubKeys.toClose(tc)
            keyClick(Qt.Key_Return)
        }

        function test_close_game_shows_the_closing_screen_until_the_game_has_exited() {
            start()
            keyClick(Qt.Key_Down)                            // from its card
            const app = playRacer()
            Session.mockStopDelay(700)
            closeGameFromHub()
            const splash = find("launchSplash")
            tryVerify(() => tc.shell.closingScreen, 2000)
            tryCompare(splash, "opacity", 1, 2000)
            verify(splash.closing)
            compare(find("launchStatus").text, "Closing Turbo Racer…")
            compare(find("launchTitle").text, "Turbo Racer")
            verify(splash.activeFocus, "the closing screen holds the focus")
            verify(!find("launchClose").visible, "nothing to press")
            compare(hintVerbs(), "")
            verify(find("launchDots").visible)
            compare(find(tc.racerCard).stateText, "Closing", "the card never says Running while it closes")
            // Back and the other keys cannot leave it; Guide still opens the Hub and Back returns to the screen.
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Down)
            verify(splash.activeFocus && splash.shown, "Back, Accept and Down are taken")
            compare(app.keys.length, 0, "no key reaches the game")
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemActions").activeFocus, 2000, "Guide opens the Hub over the closing screen")
            keyClick(Qt.Key_Escape)
            tryVerify(() => splash.activeFocus, 2000, "Back from the Hub returns to the closing screen")
            // It ends on AppExited: Home in front, the focus on the game's card.
            tryCompare(exitedSpy, "count", 1)
            tryVerify(() => !tc.shell.closingScreen, 2000)
            tryCompare(splash, "shown", false)
            tryVerify(() => find("homeRow_continue").focused, 2000, "the focus is where Close left it")
            tryVerify(() => find(tc.racerCard).stateText === "", 2000, "no pill after AppExited")
            compare(Session.running.length, 0)
            compare(Notifications.model.count, 0)
        }

        // RUY-736: no longer after a fixed 5 s; Wait at Home (B on the stuck screen) brings Home back.
        function test_a_slow_exit_brings_home_back_with_a_closing_pill_and_play_only_toasts() {
            start()
            keyClick(Qt.Key_Down)                            // from its card
            const app = playRacer()
            tc.shell.forceQuitAfterMs = 250
            Session.mockStopDelay(3000)
            closeGameFromHub()
            tryVerify(() => tc.shell.closingScreen, 2000)
            tryVerify(() => find("launchForceQuit").activeFocus, 2000, "stuck: Force quit has the focus")
            keyClick(Qt.Key_Escape)                          // B: Wait at Home
            tryVerify(() => !tc.shell.closingScreen, 2000, "Home comes back")
            tryVerify(() => find("homeRow_continue").focused, 2000, "the focus is where Close left it: the card")
            compare(Session.mockCalls().filter(c => c.startsWith("kill")).length, 0, "Wait at Home kills nothing")
            const card = find(tc.racerCard)
            verify(card.focused)
            compare(card.stateText, "Closing")
            verify(!card.running, "not Running")
            compare(Session.running.length, 1, "the game is still listed")
            // Accept on the card: only a toast, no resume and no launch.
            keyClick(Qt.Key_Return)
            tryVerify(() => toastTexts().includes("Turbo Racer is closing"), 2000)
            verify(!app.activeFocus, "the window was not brought back")
            verify(!tc.shell.appOpen)
            compare(launchedSpy.count, 1, "no new launch")
            // The hero's Play does the same.
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Up)
            tryVerify(() => find("homePlay").activeFocus)
            compare(find("heroBlock").primaryText, "Closing…")
            verify(find("homePlay").dimmed, "Closing… looks unavailable (dimmed), yet keeps the focus")
            // The hint bar follows the dimmed pill through the one resolver (ADR-054): Options and Sections stay, no A.
            tryVerify(() => hintBarHints() === "options Options|tabPrev_tabNext Sections", 2000, "the hero's Options and Sections, no accept")
            compare(findChild(find("hintBar"), "hint_accept"), null, "a dimmed Closing… names no A")
            verify(findChild(find("hintBar"), "hint_options"), "Options is drawn")
            keyClick(Qt.Key_Return)
            tryVerify(() => toastTexts().includes("Turbo Racer is closing"), 2000)
            verify(!tc.shell.appOpen)
            compare(launchedSpy.count, 1)
            // AppExited: the pill becomes nothing.
            tryCompare(exitedSpy, "count", 1, 5000)
            tryVerify(() => find(tc.racerCard).stateText === "", 2000, "no pill after AppExited")
            compare(find("heroBlock").primaryText, "Play")
            verify(!find("homePlay").dimmed, "Play is not dimmed once the game has exited")
        }

        function test_a_game_still_listed_after_the_kill_gets_a_warning_and_is_running_again() {
            start()
            const app = playRacer()
            tc.shell.killCheckMs = 200
            Session.mockStubbornStop(true)
            Session.mockStopDelay(100)
            closeGameFromHub()
            tryCompare(exitedSpy, "count", 1, 3000)
            compare(exitedSpy.signalArguments[0][3], "killed")
            tryVerify(() => toastTexts().includes("Turbo Racer did not close"), 3000)
            compare(Notifications.model.get(0).kind, "warning")
            compare(Notifications.model.get(0).detail, "Restart the console if it keeps running.", "the next step is the detail line")
            tryVerify(() => find(tc.racerCard).stateText === "Running", 2000, "it is listed, so the card says Running again")
            verify(!tc.shell.closingScreen)
            verify(app)
        }

        // ---- Force quit on the closing screen (RUY-736) ------------------------------------------

        function test_a_game_that_does_not_close_is_offered_force_quit_which_ends_it() {
            start()
            keyClick(Qt.Key_Down)                            // from its card
            playRacer()
            tc.shell.forceQuitAfterMs = 800
            Session.mockIgnoreStop(true)
            const splash = find("launchSplash")
            offerSpy.target = splash
            closeGameFromHub()
            tryVerify(() => tc.shell.closingScreen, 2000)
            tryCompare(splash, "opacity", 1, 2000)
            const instance = tc.shell.closeState.instance
            // Before forceQuitAfterMs nothing is offered, as before RUY-736.
            verify(!find("launchForceQuit").visible, "nothing to press yet")
            compare(hintVerbs(), "")
            verify(!find("launchDetail").visible)
            compare(find("launchStatus").text, "Closing Turbo Racer…")
            verify(splash.activeFocus, "the screen holds the focus")
            // Then the stuck line, the detail line and the hints; Force quit has the focus.
            tryVerify(() => splash.offersForceQuit, 3000)
            compare(find("launchStatus").text, "Turbo Racer is not responding")
            verify(find("launchDetail").visible)
            compare(find("launchDetail").text, "Force quit loses unsaved progress.")
            compare(hintVerbs(), "accept Force quit|back Wait at Home")
            compare(splash.Accessible.name, "Turbo Racer is not responding")
            tryVerify(() => find("launchForceQuit").activeFocus, 2000, "Force quit has the focus")
            verify(!find("launchDots").visible, "a screen that waits: no dots")
            compare(splash.animating, false, "the stuck line is still")
            compare(Session.running.length, 1, "it has not ended")
            // A: the kill; the screen ends on AppExited (that it waits for it: the test below, where
            // the kill brings no end).
            keyClick(Qt.Key_Return)
            tryCompare(killedSpy, "count", 1)
            compare(killedSpy.signalArguments[0][0], instance)
            compare(killedSpy.signalArguments[0][1], "ok")
            verify(Session.mockCalls().includes("kill " + instance))
            tryCompare(exitedSpy, "count", 1)
            compare(exitedSpy.signalArguments[0][3], "killed")
            tryVerify(() => !tc.shell.closingScreen, 2000, "AppExited ends the screen")
            tryVerify(() => find("homeRow_continue").focused, 2000, "the focus is where Close left it: the card")
            verify(find(tc.racerCard).focused)
            tryVerify(() => find(tc.racerCard).stateText === "", 2000, "no pill after AppExited")
            compare(Session.running.length, 0)
            compare(Notifications.model.count, 0, "a Force quit needs no message")
        }

        function test_a_game_that_ends_by_itself_at_3s_never_shows_force_quit() {
            start()
            keyClick(Qt.Key_Down)                            // from its card
            playRacer()
            compare(tc.shell.forceQuitAfterMs, 5000, "the one constant (RUY-736)")
            Session.mockStopDelay(3000)
            const splash = find("launchSplash")
            offerSpy.target = splash
            closeGameFromHub()
            tryVerify(() => tc.shell.closingScreen, 2000)
            tryCompare(exitedSpy, "count", 1, 5000)
            compare(exitedSpy.signalArguments[0][3], "quit")
            tryVerify(() => !tc.shell.closingScreen, 2000)
            compare(offerSpy.count, 0, "Force quit was never offered")
            tryVerify(() => find("homeRow_continue").focused, 2000)
            wait(2500)                                       // past the 5 s since the Close: still nothing
            compare(offerSpy.count, 0)
            verify(!tc.shell.closingScreen)
        }

        function test_a_refused_force_quit_toasts_and_brings_home_back() {
            start()
            keyClick(Qt.Key_Down)                            // from its card
            playRacer()
            tc.shell.forceQuitAfterMs = 250
            Session.mockIgnoreStop(true)
            Session.mockKillAnswer("not-allowed")
            closeGameFromHub()
            tryVerify(() => find("launchForceQuit").activeFocus, 3000)
            keyClick(Qt.Key_Return)
            tryCompare(killedSpy, "count", 1)
            compare(killedSpy.signalArguments[0][1], "not-allowed")
            tryVerify(() => toastTexts().includes("Could not stop Turbo Racer"), 2000)
            compare(Notifications.model.get(0).kind, "error")
            tryVerify(() => !tc.shell.closingScreen, 2000, "Home")
            tryVerify(() => find("homeRow_continue").focused, 2000, "the focus is where Close left it")
            compare(find(tc.racerCard).stateText, "Closing", "the stop still runs: the card says Closing")
            compare(Session.mockCalls().filter(c => c.startsWith("kill")).length, 0, "nothing was killed")
        }

        function test_the_hub_over_a_stuck_close_keeps_the_timer_and_back_returns_to_force_quit() {
            start()
            keyClick(Qt.Key_Down)                            // from its card
            playRacer()
            tc.shell.forceQuitAfterMs = 600
            Session.mockIgnoreStop(true)
            closeGameFromHub()
            const splash = find("launchSplash")
            tryVerify(() => tc.shell.closingScreen, 2000)
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemActions").activeFocus, 2000, "Guide opens the Hub over the closing screen")
            tryVerify(() => splash.offersForceQuit, 3000, "the timer runs on while the Hub is open")
            verify(find("systemActions").activeFocus, "the Hub keeps the focus")
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("launchForceQuit").activeFocus, 2000, "Back lands on Force quit")
            compare(hintVerbs(), "accept Force quit|back Wait at Home")
            keyClick(Qt.Key_Escape)                          // B: Wait at Home
            tryVerify(() => !tc.shell.closingScreen, 2000)
            tryVerify(() => find("homeRow_continue").focused, 2000)
            compare(find(tc.racerCard).stateText, "Closing")
        }

        function test_a_force_quit_with_no_end_offers_it_again() {
            start()
            playRacer()
            tc.shell.forceQuitAfterMs = 300
            Session.mockIgnoreStop(true)
            Session.mockKillAnswer("ok")                     // answers ok, and nothing ends
            closeGameFromHub()
            tryVerify(() => find("launchForceQuit").activeFocus, 3000)
            keyClick(Qt.Key_Return)
            tryCompare(killedSpy, "count", 1)
            verify(!find("launchSplash").offersForceQuit, "asked: nothing more to press while it waits")
            verify(!find("launchForceQuit").visible)
            verify(tc.shell.closingScreen, "the screen waits for the end")
            compare(find("launchStatus").text, "Force quitting Turbo Racer…", "the A press is acknowledged")
            compare(find("launchSplash").Accessible.name, "Force quitting Turbo Racer")
            verify(!find("launchDetail").visible)
            compare(hintVerbs(), "", "nothing to press while it waits")
            verify(find("launchSplash").activeFocus, "the screen keeps the focus")
            verify(!find("launchForceQuit").activeFocus, "not the hidden button")
            tryVerify(() => find("launchSplash").offersForceQuit, 3000, "no end: Force quit again, never stranded")
            verify(find("launchForceQuit").visible)
            tryVerify(() => find("launchForceQuit").activeFocus, 2000, "with the focus")
            verify(tc.shell.closingScreen)
        }

        function test_the_closing_screen_has_no_motion_under_reduced_motion() {
            start()
            DeviceSettings.reducedMotion = true
            playRacer()
            Session.mockStopDelay(500)
            closeGameFromHub()
            const splash = find("launchSplash")
            tryVerify(() => tc.shell.closingScreen, 2000)
            tryCompare(splash, "opacity", 1, 2000)
            compare(splash.animating, false, "the dots stand still, nothing slides or scales")
            compare(splash.zoom, 1.04, "the art is at its final scale")
            compare(find("launchStatus").text, "Closing Turbo Racer…")
            tryVerify(() => !tc.shell.closingScreen, 3000)
        }

        function test_switch_to_another_running_app() {
            start()
            const racer = playRacer()
            const puzzle = createTemporaryObject(appComponent, host, { appId: "org.example.Puzzle" })
            tc.shell.addApp(puzzle, "p2")
            tryVerify(() => puzzle.activeFocus, 2000, "the newest window is in front")
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemActions").activeFocus)
            compare(HubKeys.frontName(tc), "Block Puzzle")
            // The rows after the first are made with the next frame, not with the key.
            tryVerify(() => find("quickMenuItem_app:org.example.Racer"), 2000, "the other running app is listed")
            const item = find("quickMenuItem_app:org.example.Racer")
            compare(item.label, "Turbo Racer")
            keyClick(Qt.Key_Down)
            verify(item.focused)
            keyClick(Qt.Key_Return)
            tryVerify(() => racer.activeFocus, 2000, "Turbo Racer is in front")
            verify(racer.z > puzzle.z)
            verify(!find("systemPanel").open)
        }

        // ---- failures --------------------------------------------------------------------------

        function test_a_crashing_app_with_no_window_shows_an_error_and_the_focus_goes_back() {
            start()
            tc.shell.launchApp("crashy", "Crashy", "")
            const splash = find("launchSplash")
            tryVerify(() => splash.shown)
            tryCompare(exitedSpy, "count", 1, 3000)
            compare(exitedSpy.signalArguments[0][3], "crashed")
            tryCompare(splash, "shown", false)
            tryCompare(Notifications.model, "count", 1)
            const toast = Notifications.model.get(0)
            compare(toast.text, "Crashy crashed")
            compare(toast.kind, "error")
            tryVerify(() => find("homePlay").activeFocus, 2000, "focus is back on Play")
            verify(!tc.shell.appOpen)
        }

        function test_a_crash_after_the_window_comes_back_to_home() {
            start()
            tc.shell.launchApp("crashy", "Crashy", "")
            // Session1 starts it once Input has answered PreparePads (RUY-837); its window comes after that.
            tryVerify(() => tc.shell.launchState && tc.shell.launchState.started, 2000, "the launch has started")
            const app = createTemporaryObject(appComponent, host, { appId: "crashy" })
            tc.shell.addApp(app, "p2")
            tryVerify(() => app.activeFocus, 2000)
            tryCompare(exitedSpy, "count", 1, 3000)
            tryCompare(Notifications.model, "count", 1)
            // The launch is over, so the name is the app's own: the library or the store do not know "crashy".
            compare(Notifications.model.get(0).text, "crashy crashed")
            compare(Notifications.model.get(0).kind, "error")
            verify(tc.shell.appOpen, "an error toast over the app does not take it away")
            tc.shell.removeApp(app)                          // the compositor drops the dead window
            tryVerify(() => !tc.shell.appOpen)
            tryVerify(() => find("homePlay").activeFocus, 2000, "focus is back on Home")
        }

        function test_an_app_that_cannot_start_ends_the_splash_with_an_error() {
            start()
            tc.shell.launchApp("nolaunch", "No Launch", "")
            tryVerify(() => find("launchSplash").shown)
            tryCompare(exitedSpy, "count", 1, 3000)
            compare(exitedSpy.signalArguments[0][3], "launch-failed")
            tryCompare(find("launchSplash"), "shown", false)
            tryCompare(Notifications.model, "count", 1)
            compare(Notifications.model.get(0).text, "No Launch could not start")
            tryVerify(() => find("homePlay").activeFocus)
        }

        // ---- a .play whose launcher could not start its game (ADR-060) --------------------------

        // Play on the hero and Session's "ok": the instance, the splash still up (no window yet).
        function launchRacer() {
            keyClick(Qt.Key_Return)
            tryCompare(launchedSpy, "count", 1)
            compare(launchedSpy.signalArguments[0][2], "ok")
            tryVerify(() => find("launchSplash").shown)
            return launchedSpy.signalArguments[0][3]
        }

        function test_a_launchers_code_says_why_the_game_could_not_start_data() {
            return [
                { tag: "setup failed", code: "launch.setup_failed", detail: "Its setup did not finish. Try again." },
                { tag: "no runner", code: "launch.no_runner", detail: "This console has no runner for this game." },
                { tag: "damaged", code: "launch.damaged", detail: "This game's files are damaged. Reinstall it." },
                { tag: "no space", code: "launch.no_space", detail: "There is not enough free space for its files." },
                { tag: "cancelled", code: "launch.rom_cancelled", detail: "No copy of the game was given to it." },
                { tag: "not allowed", code: "launch.rom_not_allowed", detail: "Only the profile that is playing can give it your copy." },
                { tag: "unavailable", code: "launch.rom_unavailable", detail: "Your copy was deleted, or its drive is not connected." },
                { tag: "failed", code: "launch.rom_failed", detail: "The console could not give it your copy. Try again." },
                { tag: "bus", code: "launch.rom_bus", detail: "The console could not reach your copies. Try again." },
                { tag: "mismatch", code: "launch.rom_mismatch", detail: "The copy it was given is not one it can use." },
                // An unknown code is no code: today's toast.
                { tag: "unknown", code: "launch.rom_other", detail: "Try again." }
            ]
        }

        // Session1 LaunchFailed, then AppExited "launch-failed" of the same instance: the splash ends, the
        // error toast names the game and its detail line says why, the focus is back on Play.
        function test_a_launchers_code_says_why_the_game_could_not_start(data) {
            start()
            const instance = launchRacer()
            Session.mockLaunchFailed(instance, data.code)
            tryCompare(exitedSpy, "count", 1)
            compare(exitedSpy.signalArguments[0][0], instance)
            compare(exitedSpy.signalArguments[0][3], "launch-failed")
            tryCompare(find("launchSplash"), "shown", false)
            tryCompare(Notifications.model, "count", 1)
            const toast = Notifications.model.get(0)
            compare(toast.text, "Turbo Racer could not start")
            compare(toast.kind, "error")
            compare(toast.detail, data.detail)
            compare(tc.shell.launchFailure, null, "the code is taken by its AppExited")
            tryVerify(() => find("homePlay").activeFocus, 2000, "focus is back on Play")
        }

        // An AppExited "launch-failed" without a LaunchFailed has today's toast; a LaunchFailed of another
        // instance does not lend it its sentence, and is gone after that AppExited.
        function test_a_launch_failed_without_its_own_code_says_try_again() {
            start()
            Session.launchFailed("ruya-app-ruya-p2-play.other.service", "play.other", "launch.rom_cancelled")
            tc.shell.launchApp("nolaunch", "No Launch", "")
            tryCompare(exitedSpy, "count", 1, 3000)
            compare(exitedSpy.signalArguments[0][3], "launch-failed")
            tryCompare(Notifications.model, "count", 1)
            compare(Notifications.model.get(0).text, "No Launch could not start")
            compare(Notifications.model.get(0).detail, "Try again.")
            compare(tc.shell.launchFailure, null)
            tryVerify(() => find("homePlay").activeFocus, 2000)
        }

        function test_a_refused_launch_names_the_request_and_caps_the_name() {
            start()
            const title = "A very long game title that goes on and on"
            tc.shell.launchApp("org.nope.Missing", title, "")
            tryVerify(() => find("launchSplash").shown)
            tryCompare(launchedSpy, "count", 1)
            compare(launchedSpy.signalArguments[0][2], "unknown-app")
            tryCompare(find("launchSplash"), "shown", false)
            tryCompare(Notifications.model, "count", 1)
            const toast = Notifications.model.get(0)
            const capped = title.slice(0, 29) + "…"
            compare(toast.text, capped + " could not start")
            compare(toast.kind, "error")
            verify(capped.length <= 30)
            verify(!toast.text.includes("org.nope"), "never the raw spec")
            tryVerify(() => find("homePlay").activeFocus)
            compare(Session.running.length, 0)
        }

        function test_already_running_without_a_window_says_so() {
            start()
            Session.launch("org.example.Racer", "p2")        // running, but no window has come
            tryCompare(launchedSpy, "count", 1)
            tryVerify(() => Session.running.length === 1)
            const prepares = Input.mockPrepareCalls().length
            keyClick(Qt.Key_Return)                          // Play on Turbo Racer
            tryCompare(Notifications.model, "count", 1)
            compare(Notifications.model.get(0).text, "Turbo Racer is running")
            tryCompare(find("launchSplash"), "shown", false)
            tryVerify(() => find("homePlay").activeFocus)
            wait(50)
            compare([launchedSpy.count, Input.mockPrepareCalls().length], [1, prepares],
                    "the shell knows it runs: no pads, no second Launch (RUY-2352)")
        }

        // The shell's list does not have the run yet: Session1 is asked and says so itself.
        function test_already_running_that_the_list_does_not_have_yet_is_session1s_answer() {
            start()
            Session.mockListRunningTimesOut(60000)           // the reads after the launch answer too late
            Session.launch("org.example.Racer", "p2")
            tryCompare(launchedSpy, "count", 1)
            compare(Session.running.length, 0)
            const prepares = Input.mockPrepareCalls().length
            keyClick(Qt.Key_Return)
            tryCompare(launchedSpy, "count", 2)
            compare(launchedSpy.signalArguments[1][2], "already-running")
            compare(Input.mockPrepareCalls().length, prepares + 1)
            tryCompare(find("launchSplash"), "shown", false)
            tryCompare(Notifications.model, "count", 1)
            compare(Notifications.model.get(0).text, "Turbo Racer is running")
            tryVerify(() => find("homePlay").activeFocus)
        }

        // A game that hangs before its window, closed on the splash, and Play again while it is still "stopping": nothing
        // is asked of Session1 or Input1, and the player hears that it is closing, not that it runs (RUY-2352).
        function test_play_after_the_splashs_close_of_a_hanging_game_says_it_is_closing() {
            start()
            Session.mockIgnoreStop(true)
            tc.shell.launchStillMs = 100
            keyClick(Qt.Key_Return)
            tryCompare(launchedSpy, "count", 1)
            tryVerify(() => find("launchClose").activeFocus, 2000, "Close has the focus")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "launching", false)
            tryVerify(() => Session.running.length === 1 && Session.running[0].state === "stopping")
            tryCompare(find("homePlay"), "activeFocus", true)
            compare(tc.shell.itemRunState("flatpak:org.example.Racer"), "closing")
            const prepares = Input.mockPrepareCalls().length
            keyClick(Qt.Key_Return)
            tryCompare(Notifications.model, "count", 1)
            compare(Notifications.model.get(0).text, "Turbo Racer is closing")
            wait(50)
            compare([tc.shell.launching, launchedSpy.count, Input.mockPrepareCalls().length], [false, 1, prepares])
            verify(find("homePlay").activeFocus)
        }

        function test_already_running_with_a_window_brings_it_to_the_front() {
            start()
            keyClick(Qt.Key_Down)                            // from its card
            const app = playRacer()
            keyClick(Qt.Key_HomePage)
            tryVerify(() => HubKeys.onFront(tc))
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)                          // Home
            tryVerify(() => find("homeRow_continue").focused)
            Library.launch("flatpak:org.example.Racer")      // Play again on the running game
            tryVerify(() => app.activeFocus, 2000)
            compare(launchedSpy.count, 1, "the window is there: nothing is launched again")
        }

        function test_a_launch_that_never_gets_a_window_says_still_starting_and_close_ends_it() {
            start()
            tc.shell.launchStillMs = 150
            keyClick(Qt.Key_Return)
            const splash = find("launchSplash")
            tryCompare(launchedSpy, "count", 1)
            tryVerify(() => splash.slow, 3000, "20 s (shortened here) without a window")
            compare(find("launchStatus").text, "Still starting…")
            tryVerify(() => find("launchClose").activeFocus, 2000, "Close has the focus")
            compare(hintVerbs(), "accept Close|back Close")
            const instance = Session.running[0].instance
            keyClick(Qt.Key_Return)
            tryCompare(stoppedSpy, "count", 1)
            compare(stoppedSpy.signalArguments[0][0], instance)
            tryCompare(splash, "shown", false)
            tryVerify(() => find("homePlay").activeFocus, 2000, "focus is back on Play")
            tryCompare(Session.running, "length", 0)
            compare(Notifications.model.count, 0, "closing it is not an error")
        }

        // Once "Still starting" shows, Back closes it as well (the hint bar says so).
        function test_back_closes_a_launch_that_is_still_starting() {
            start()
            tc.shell.launchStillMs = 150
            keyClick(Qt.Key_Return)
            const splash = find("launchSplash")
            tryCompare(launchedSpy, "count", 1)
            tryVerify(() => splash.slow, 3000)
            keyClick(Qt.Key_Escape)
            tryCompare(stoppedSpy, "count", 1)
            tryCompare(splash, "shown", false)
            tryVerify(() => find("homePlay").activeFocus, 2000, "focus is back on Play")
            compare(Notifications.model.count, 0)
        }

        // ---- Play only where Session1 can start it ------------------------------------------------

        function test_a_game_with_no_launch_path_has_no_play_button() {
            start()
            keyClick(Qt.Key_Down)
            tryVerify(() => find("homeRow_continue").focused)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Right)
            compare(find("heroTitle").text, "Portal 2")
            verify(!find("homePlay").visible, "no Play for a Steam game")
            verify(find("homeDetails").visible)
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Up)
            tryVerify(() => find("homeDetails").activeFocus, 2000, "Details takes the focus")
            keyClick(Qt.Key_Left)
            verify(find("homeDetails").activeFocus, "there is no Play to go to")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)                          // Accept on the card opens Details
            tryCompare(tc.shell, "currentPage", "appDetail")
            compare(launchedSpy.count, 0, "nothing was launched")
            compare(Notifications.model.count, 0, "and no error toast")
            // And asking the library for it anyway does nothing visible.
            Library.launch("steam:620")
            wait(60)
            compare(launchedSpy.count, 0)
            verify(!tc.shell.launching)
            compare(Notifications.model.count, 0)
        }

        // ---- toasts ------------------------------------------------------------------------------

        function test_toasts_wait_while_an_app_has_the_screen() {
            start()
            Notifications.show("On Home", "info")
            tryCompare(Notifications.model, "count", 1)
            const app = playRacer()
            tryCompare(Notifications.model, "count", 0, 2000, "an info toast on screen goes back to the queue")
            compare(Notifications.pendingCount, 1)
            // "Don't interrupt games" is on (the default, RUY-413): over the game only critical items are drawn.
            Notifications.show("Sound moved", "success")
            Notifications.show("Careful", "warning")
            Notifications.show("Broken", "error")
            compare(Notifications.model.count, 0, "warnings and errors wait while the game has the screen")
            Notifications.show("Restarting soon", "warning", "", "", "", { urgency: "critical" })
            tryCompare(Notifications.model, "count", 1)
            compare(toastTexts(), ["Restarting soon"], "a critical item is drawn")
            compare(Notifications.pendingCount, 4, "On Home, Sound moved, Careful and Broken wait")

            // The Hub over the game: the player looks at the shell, so warnings and errors are drawn too.
            keyClick(Qt.Key_HomePage)
            tryVerify(() => HubKeys.onFront(tc))
            tryVerify(() => toastTexts().includes("Careful") && toastTexts().includes("Broken"), 2000,
                      "warnings and errors show over the Hub")
            compare(Notifications.pendingCount, 2, "the quick menu over the app keeps the info toasts waiting")
            Notifications.dismiss(Notifications.model.get(0).toastId)      // the critical one has been read: room for one more
            compare(Notifications.pendingCount, 2, "an info toast still waits under the Hub")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)                          // Home
            tryVerify(() => !tc.shell.appOpen)
            tryVerify(() => toastTexts().includes("On Home"), 3000, "back in the shell the queue is shown, oldest first")
            verify(app)
        }

        // ---- reduced motion ---------------------------------------------------------------------

        function test_reduced_motion_makes_the_launch_a_cut() {
            Theme.motionFactor = 1.0           // real time: the subject is the 400 ms launch token (T-463)
            start()
            compare(Theme.launchMs, 400)
            DeviceSettings.reducedMotion = true
            compare(Theme.launchMs, 0, "launchMs is 0 under reduced motion")
            keyClick(Qt.Key_Return)
            const splash = find("launchSplash")
            tryVerify(() => splash.shown)
            tryCompare(launchedSpy, "count", 1)
            tryCompare(splash, "opacity", 1, 2000)
            compare(splash.zoom, 1.04, "the art is at its final scale")
            compare(splash.animating, false, "no animation runs during the launch")
            const app = createTemporaryObject(appComponent, host)
            tc.shell.addApp(app, "p2")
            tryVerify(() => app.activeFocus, 2000)
            tryCompare(splash, "opacity", 0, 2000)
            compare(splash.animating, false)
        }

        // ---- screenshots (dev.ps1 shots) ---------------------------------------------------------

        function test_zz_screenshots_splash() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start()
            keyClick(Qt.Key_Return)
            tryCompare(launchedSpy, "count", 1)
            tryCompare(find("launchStatus"), "text", "Starting…")
            wait(900)
            grabImage(tc.shell).save(shotsDir + "/appflow-1-launch-splash.png")
            tc.shell.launchState = Object.assign({}, tc.shell.launchState, { slow: true })
            tryVerify(() => find("launchClose").visible)
            find("launchSplash").focusClose()
            wait(300)
            grabImage(tc.shell).save(shotsDir + "/appflow-2-launch-still-starting.png")
        }

        function test_zz_screenshots_quick_menu_over_the_app() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start()
            keyClick(Qt.Key_Return)
            tryCompare(launchedSpy, "count", 1)
            tryVerify(() => Session.running.length === 1)
            const app = createTemporaryObject(pictureAppComponent, host)
            tc.shell.addApp(app, "p2")
            const second = createTemporaryObject(pictureAppComponent, host, { appId: "org.example.Puzzle" })
            tc.shell.addApp(second, "p2")
            tc.shell.focusApp(app)
            tryVerify(() => app.activeFocus, 2000)
            keyClick(Qt.Key_HomePage)
            tryVerify(() => HubKeys.onFront(tc), 2000)
            wait(800)
            grabImage(tc.shell).save(shotsDir + "/appflow-3-quick-menu-over-app.png")
            keyClick(Qt.Key_VolumeDown)
            wait(300)
            grabImage(tc.shell).save(shotsDir + "/appflow-4-quick-menu-volume-osd.png")
        }

        function test_zz_screenshots_quick_menu_without_an_app() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start()
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("hubTabBar").activeFocus, 2000)
            wait(800)
            grabImage(tc.shell).save(shotsDir + "/appflow-5-quick-menu-no-app.png")
        }

        function test_zz_screenshots_home_with_the_running_card() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start()
            const app = playRacer()
            keyClick(Qt.Key_HomePage)
            tryVerify(() => HubKeys.onFront(tc))
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("homePlay").activeFocus, 2000)     // Home as the player left it (RUY-2100)
            wait(900)
            grabImage(tc.shell).save(shotsDir + "/appflow-6-home-running-card.png")
            verify(app)
        }

        // RUY-736: the stuck closing screen (Force quit, Wait at Home), English and Turkish, 720p and 1080p.
        function test_zz_screenshots_closing_stuck() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            for (const v of [[1280, 720, "720p"], [1920, 1080, "1080p"]]) {
                host.width = v[0]
                host.height = v[1]
                for (const lang of ["en", "tr"]) {
                    DeviceSettings.language = lang
                    Session.mockReset()
                    launchedSpy.clear()
                    exitedSpy.clear()
                    start()
                    playRacer()
                    tc.shell.forceQuitAfterMs = 300
                    Session.mockIgnoreStop(true)
                    closeGameFromHub()
                    tryVerify(() => find("launchForceQuit").activeFocus, 4000)
                    wait(900)
                    grabImage(tc.shell).save(shotsDir + "/appflow-9-closing-stuck-" + v[2] + "-" + lang + ".png")
                    tc.shell.destroy()
                    wait(100)
                }
            }
            DeviceSettings.language = "en"
            host.width = 1280
            host.height = 720
        }

        // ADR-060: the toast of a .play whose launcher got no copy of the game, English and Turkish.
        function test_zz_screenshots_launch_failed_toast() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            // The four reasons that are no ROM's, and one of the ROM's (RUY-2074).
            const shots = [["setup_failed", "setup"], ["no_runner", "runner"], ["damaged", "damaged"],
                           ["no_space", "space"], ["rom_cancelled", "rom"]]
            for (let i = 0; i < shots.length * 2; ++i) {
                const [code, name] = shots[Math.floor(i / 2)]
                const lang = i % 2 ? "tr" : "en"
                DeviceSettings.language = lang
                Session.mockReset()
                launchedSpy.clear()
                exitedSpy.clear()
                while (Notifications.model.count > 0)
                    Notifications.dismiss(Notifications.model.get(0).toastId)
                Notifications.pending = []
                start()
                const instance = launchRacer()
                Session.mockLaunchFailed(instance, "launch." + code)
                tryCompare(Notifications.model, "count", 1)
                tryVerify(() => find("homePlay").activeFocus, 2000)
                wait(900)
                grabImage(tc.shell).save(shotsDir + "/appflow-11-launch-failed-" + name + "-" + lang + ".png")
                tc.shell.destroy()
                wait(100)
            }
            DeviceSettings.language = "en"
        }

        // RUY-736: after A on Force quit, before the end ("Force quitting <title>…").
        function test_zz_screenshots_closing_force_quitting() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start()
            playRacer()
            tc.shell.forceQuitAfterMs = 300
            Session.mockIgnoreStop(true)
            Session.mockKillAnswer("ok")                     // no end: the screen stays in this state
            closeGameFromHub()
            tryVerify(() => find("launchForceQuit").activeFocus, 4000)
            tc.shell.forceQuitAfterMs = 60000                // no new offer before the grab
            keyClick(Qt.Key_Return)
            tryCompare(find("launchStatus"), "text", "Force quitting Turbo Racer…")
            wait(900)
            grabImage(tc.shell).save(shotsDir + "/appflow-10-closing-force-quitting.png")
        }

        function test_zz_screenshots_closing() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start()
            playRacer()
            tc.shell.forceQuitAfterMs = 2500
            Session.mockStopDelay(60000)
            closeGameFromHub()
            tryVerify(() => tc.shell.closingScreen, 2000)
            wait(900)
            grabImage(tc.shell).save(shotsDir + "/appflow-7-closing-screen.png")
            tryVerify(() => find("launchForceQuit").activeFocus, 4000)
            keyClick(Qt.Key_Escape)                          // Wait at Home (RUY-736)
            tryVerify(() => !tc.shell.closingScreen, 4000)
            tryVerify(() => find("homePlay").activeFocus, 2000)     // Home as the player left it (RUY-2100)
            wait(500)
            grabImage(tc.shell).save(shotsDir + "/appflow-8-home-closing-pill.png")
        }

        function test_the_splash_animates_with_full_motion() {
            start()
            keyClick(Qt.Key_Return)
            tryVerify(() => find("launchSplash").animating, 2000, "the dots (and the fade) run")
            tryCompare(find("launchSplash"), "opacity", 1, 3000)
            keyClick(Qt.Key_HomePage)                        // Guide still works during a launch
            tryVerify(() => find("systemActions").activeFocus, 2000)
            compare(find("systemPanel").hasApp, false, "no app part before there is a window")
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("launchSplash").activeFocus, 2000, "Back returns to the splash")
        }
    }
}
