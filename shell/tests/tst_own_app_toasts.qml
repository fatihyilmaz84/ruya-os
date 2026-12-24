import QtQuick
import QtTest
import RuyaShell

// RUY-1877: toasts over what is in front (02 §5.1). "Don't interrupt games" is about games and apps: over the console's own
// app (the ROM Manager: kind "app" of the image's installation, Library.consoleApps) a toast shows as over the shell. Mock
// services, the Library's "firstparty" scenario; signs in as Ada (p2).
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    // A window of an app: takes every key.
    Component {
        id: appComponent
        Rectangle {
            property string appId: ""
            property int pid: 0
            property alias picture: image.source
            color: Theme.background
            Image { id: image; anchors.fill: parent }
            Keys.onPressed: event => event.accepted = true
        }
    }

    TestCase {
        id: tc
        name: "OwnAppToasts"
        when: windowShown

        readonly property string manager: "org.ruyaos.RomManager"
        readonly property string racer: "org.example.Racer"          // a game of the Library
        readonly property string player: "org.example.Player"        // an app of the system installation
        property Shell shell: null

        function find(name) { return findChild(tc.shell, name) }
        function clearToasts() {
            Notifications.pending = []
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
        }
        function shownTexts() {
            const out = []
            for (let i = 0; i < Notifications.model.count; ++i)
                out.push(Notifications.model.get(i).text)
            return out
        }
        function waitingTexts() { return Notifications.pending.map(t => t.text) }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.reducedMotion = false
            Session.mockReset()
            NotificationCentre.mockReset()
            tryCompare(NotificationCentre, "dontInterruptGames", true)
            Notifications.durationMs = 60000
            Library.resetMockForTests("firstparty")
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
            tryVerify(() => find("homePlay").activeFocus, 2000, "Play takes focus after sign-in")
            tryVerify(() => Library.consoleApps.length === 1)
            compare(Library.consoleApps, ["flatpak:" + tc.manager])
            tryCompare(NotificationCentre, "loaded", true)
            clearToasts()
        }

        function cleanup() {
            NotificationCentre.mockReset()
            Session.mockStopDelay(0)
            Session.mockReset()
            Notifications.durationMs = Theme.toastMs
            Library.resetMockForTests("")
            tryVerify(() => Library.items.length === 10)
            Display.setUiScale(0)
            DeviceSettings.language = "en"
            host.width = 1280
            host.height = 720
            clearToasts()
        }

        // Starts `appId` as Ada and puts a window of its instance in front.
        function frontApp(appId, props) {
            if (!Session.running.some(r => r.appId === appId))
                Session.launch(appId, "p2")
            tryVerify(() => Session.running.some(r => r.appId === appId && r.state === "running"), 2000, appId + " runs")
            const instance = Session.running.find(r => r.appId === appId).instance
            const app = createTemporaryObject(appComponent, host, Object.assign({ appId: appId, pid: Session.mockPidOf(instance) }, props ?? {}))
            verify(app)
            tc.shell.addApp(app, "p2")
            tryVerify(() => app.activeFocus, 2000, "the app takes the focus")
            tryVerify(() => tc.shell.recordOf(app).instance === instance, 2000, "Session1 named its instance")
            return app
        }

        // ---- the console's own app ----

        function test_every_toast_shows_over_the_consoles_own_app() {
            frontApp(tc.manager)
            verify(NotificationCentre.dontInterruptGames, "the default")
            Notifications.show("12 games added", "info", "", "", "2 problems")
            Notifications.showSticky("state", "Restarting in 2 minutes", "warning")
            compare(shownTexts(), ["12 games added", "Restarting in 2 minutes"])
            compare(Notifications.pendingCount, 0)
            verify(!find("toastLayer").compact, "the whole card, with its detail line")
            Notifications.remove("state")
        }

        // The other way round, and both ways in one go: over a game the toast goes back to the queue, and it comes back.
        function test_a_toast_waits_again_when_a_game_comes_in_front() {
            const app = frontApp(tc.manager)
            Notifications.show("12 games added", "info")
            compare(shownTexts(), ["12 games added"])
            const game = frontApp(tc.racer)
            compare(shownTexts(), [], "a game is not interrupted")
            compare(waitingTexts(), ["12 games added"])
            Notifications.show("Could not add 2 games", "warning")
            compare(shownTexts(), [])
            verify(find("toastLayer").compact)
            tc.shell.focusApp(app)
            compare(shownTexts(), ["12 games added", "Could not add 2 games"], "in the ROM Manager again")
            tc.shell.focusApp(game)
            compare(waitingTexts(), ["12 games added", "Could not add 2 games"])
        }

        // From UI size 150 % on a second full card would lie on the app's first row: one at a time, the rest in the chip. A
        // critical one goes first; with the shell in front there is room for the others again, and none of them was lost.
        function test_one_card_at_a_time_over_the_own_app_from_150_data() {
            return [{ tag: "125", size: 125, cards: 3 }, { tag: "150", size: 150, cards: 1 }, { tag: "200", size: 200, cards: 1 }]
        }
        function test_one_card_at_a_time_over_the_own_app_from_150(data) {
            host.width = 1920
            host.height = 1080
            Display.setUiScale(data.size)
            const layer = find("toastLayer")
            frontApp(tc.manager)
            for (const title of ["First", "Second", "Third"])
                Notifications.show(title, "info", "", "", "Its detail")
            tryCompare(layer, "visibleCount", data.cards)
            verify(!layer.compact)
            const chip = find("toastOverflow")
            compare(chip.visible, data.cards < 3)
            if (data.cards === 3)
                return
            compare(chip.count, 2)
            compare(shownTexts(), ["First"])
            Notifications.show("Controller battery low", "warning", "", "", "Pad", { urgency: "critical" })
            tryVerify(() => shownTexts()[0] === "Controller battery low" && layer.visibleCount === 1)
            compare(chip.count, 3)
            Notifications.dismiss(Notifications.model.get(0).toastId)
            tryCompare(layer, "visibleCount", 1)
            compare(shownTexts(), ["First"])
            compare(waitingTexts(), ["Second", "Third"])
        }

        // Coming into the own app with a stack on screen: the first stays, the others wait again, in their order.
        function test_a_stack_becomes_one_card_and_a_stack_again() {
            host.width = 1920
            host.height = 1080
            Display.setUiScale(150)
            for (const title of ["First", "Second"])
                Notifications.show(title, "info")
            Notifications.showSticky("state", "Restarting in 2 minutes", "warning", "", "", "", "", { urgency: "critical" })
            compare(Notifications.model.count, 3)
            const app = frontApp(tc.manager)
            tryCompare(find("toastLayer"), "visibleCount", 1)
            tryVerify(() => shownTexts()[0] === "Restarting in 2 minutes", 2000, "the restart notice goes first")
            compare(waitingTexts(), ["First", "Second"])
            Notifications.remove("state")
            tryVerify(() => shownTexts().length === 1 && shownTexts()[0] === "First")
            tc.shell.removeApp(app)
            tryVerify(() => shownTexts().length === 2, 2000, "the shell has room for both")
            compare(shownTexts(), ["First", "Second"])
        }

        // A critical card on screen is not taken off and shown again when the own app leaves room for one: only the others wait.
        function test_a_critical_card_stays_when_the_own_app_comes_in_front() {
            host.width = 1920
            host.height = 1080
            Display.setUiScale(150)
            Notifications.show("First", "info")
            Notifications.show("Controller battery low", "warning", "", "", "Pad", { urgency: "critical" })
            Notifications.show("Another critical one", "error", "", "", "", { urgency: "critical" })
            const ids = [1, 2].map(i => Notifications.model.get(i).toastId)
            frontApp(tc.manager)
            tryCompare(find("toastLayer"), "visibleCount", 1)
            compare(shownTexts(), ["Controller battery low", "Another critical one"])
            compare([0, 1].map(i => Notifications.model.get(i).toastId), ids, "the same cards")
            compare(waitingTexts(), ["First"])
        }

        function test_over_every_other_app_a_toast_waits() {
            frontApp(tc.player)
            Notifications.show("Sound moved to TV", "info")
            compare(shownTexts(), [])
            compare(waitingTexts(), ["Sound moved to TV"])
        }

        // The installation decides, never a name: the manager's id outside the image's installation, a window that only says
        // it is the manager, and a game the image has, are not the console's own app.
        function test_no_name_makes_an_app_the_consoles_own() {
            const game = frontApp(tc.racer, { appId: tc.manager })
            compare(game.appId, tc.manager)
            verify(Notifications.appInFront, "a game's window that calls itself the ROM Manager")
            Library.mockSetImageApps([tc.manager, tc.racer])
            wait(50)
            compare(Library.consoleApps, ["flatpak:" + tc.manager], "a game is none")
            verify(Notifications.appInFront)
            frontApp(tc.manager)
            verify(!Notifications.appInFront)
            Library.mockSetImageApps([])
            tryCompare(Library, "consoleApps", [])
            verify(Notifications.appInFront, "that id from another installation")
        }

        // ---- the splash counts as what it launches ----

        function test_a_toast_stays_through_the_launch_and_the_close_of_the_own_app() {
            Session.mockStopDelay(300)
            Notifications.show("Drive inserted", "info")
            compare(shownTexts(), ["Drive inserted"])
            const id = Notifications.model.get(0).toastId
            tc.shell.launchApp(tc.manager, "ROM Manager", "")
            verify(tc.shell.launching, "the splash")
            compare(shownTexts(), ["Drive inserted"])
            tryVerify(() => Session.running.some(r => r.appId === tc.manager && r.state === "running"), 2000, "the launch started it")
            const app = frontApp(tc.manager)        // its window ends the splash
            tryVerify(() => !tc.shell.launching, 2000)
            verify(app.activeFocus)
            tc.shell.closeFrontGame()
            verify(tc.shell.closingScreen, "the closing screen")
            compare(shownTexts(), ["Drive inserted"])
            tryVerify(() => !tc.shell.closingScreen, 4000)
            compare(Notifications.model.get(0).toastId, id, "it was never taken off and shown again")
        }

        function test_over_a_games_splash_a_toast_waits() {
            Notifications.show("Drive inserted", "info")
            tc.shell.launchApp(tc.racer, "Turbo Racer", "")
            verify(tc.shell.launching)
            compare(shownTexts(), [])
            compare(waitingTexts(), ["Drive inserted"])
        }

        // ---- the Hub, the setting, quiet mode and the sources ----

        function test_the_hub_over_the_own_app_and_over_a_game() {
            frontApp(tc.manager)
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemPanel").open)
            Notifications.show("12 games added", "info")
            compare(shownTexts(), ["12 games added"])
            keyClick(Qt.Key_HomePage)
            tryVerify(() => !find("systemPanel").open)
            clearToasts()
            frontApp(tc.racer)
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemPanel").open)
            Notifications.show("12 games added", "info")
            Notifications.show("Could not switch the audio output", "warning")
            compare(shownTexts(), ["Could not switch the audio output"], "over a game as before")
        }

        function test_the_setting_off_changes_nothing_over_the_own_app() {
            NotificationCentre.setDontInterruptGames(false)
            tryCompare(NotificationCentre, "dontInterruptGames", false)
            frontApp(tc.manager)
            Notifications.show("12 games added", "info")
            compare(shownTexts(), ["12 games added"])
            clearToasts()
            frontApp(tc.racer)
            Notifications.show("12 games added", "info")
            Notifications.show("Could not switch the audio output", "warning")
            compare(shownTexts(), ["Could not switch the audio output"])
        }

        function test_quiet_mode_and_a_source_turned_off_keep_their_meaning() {
            frontApp(tc.manager)
            NotificationCentre.setSetting("SourcesEnabled", { devices: false })
            tryVerify(() => !Notifications.sourceOn("devices"))
            Notifications.show("Drive inserted", "info", "", "", "", { source: "devices" })
            compare(shownTexts(), [])
            NotificationCentre.setQuiet(true)
            tryCompare(NotificationCentre, "quiet", true)
            Notifications.show("12 games added", "info")
            compare(shownTexts(), [])
            compare(Notifications.pendingCount, 0, "quiet mode: in the centre only")
        }

        // ---- pictures (dev.ps1 shots): over the ROM Manager's own pictures of its Import tab and of a list as wide as the
        // page, when its shots were taken before (dev.ps1 shots -App rom-manager tst_rommanager_import tst_rommanager_needs,
        // the same folder), else over a plain window ----

        function test_zz_shot_toast_over_rom_manager_data() {
            const rows = []
            for (const lang of ["en", "tr"]) {
                rows.push({ tag: lang + "-1080", lang: lang, size: 0, over: "import-copy-" + lang + "-1080" })
                rows.push({ tag: lang + "-1080-150", lang: lang, size: 150, over: "import-copy-" + lang + "-1080-150" })
            }
            rows.push({ tag: "list-en-1080-150", lang: "en", size: 150, over: "needs-list-en-ui150-1080", more: 2 })
            rows.push({ tag: "list-tr-1080-150", lang: "tr", size: 150, over: "needs-list-tr-ui150-1080", more: 2 })
            return rows
        }
        function test_zz_shot_toast_over_rom_manager(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            host.width = 1920
            host.height = 1080
            Display.setUiScale(data.size)
            DeviceSettings.language = data.lang
            const app = frontApp(tc.manager, { picture: "file:///" + shotsDir.replace(/\\/g, "/") + "/rommanager-" + data.over + ".png" })
            verify(app)
            Notifications.showNamed(NamedToasts.importingFrom, "SANDISK", "info", "", "usb", "")
            for (let i = 0; i < (data.more ?? 0); ++i)
                Notifications.show("Another " + i, "info")
            wait(1000)
            grabImage(tc.shell).save(shotsDir + "/own-app-toast-" + data.tag + ".png")
        }
    }
}
