import QtQuick
import QtTest
import RuyaShell

// Play of a ROM through the one launch path (RUY-1683, PW-3b-1): Library.launch of a "rom:" item asks
// Library1 PlayWith for the app (the splash is up meanwhile), prepares the player's pads for it, then calls
// Session1.LaunchItem, and every answer ends as Session1.xml says. The mock Session asks the mock Library's
// PlayWith as ruya-session does, so a choice stored with Library.setPlayWith is what LaunchItem starts.
// Signs in as Ada (p2) over the "playwith" scenario: Ashen Odyssey (psx: DuckStation, Mednafen) and Cosmic
// Kart (snes: Mednafen only). Its own file: the stored choices and the added emulators leak.
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    // A window of the emulator: takes every key, like a game.
    Component {
        id: appComponent
        Item {
            objectName: "standInApp"
            property string appId: "org.example.Mednafen"
            Keys.onPressed: event => event.accepted = true
        }
    }

    SignalSpy { id: launchedSpy; target: Session; signalName: "launchFinished" }
    SignalSpy { id: itemSpy; target: Session; signalName: "launchItemFinished" }
    SignalSpy { id: preparedSpy; target: Input; signalName: "padsPrepared" }
    SignalSpy { id: answeredSpy; target: Library; signalName: "playWithAnswered" }
    SignalSpy { id: setSpy; target: Library; signalName: "playWithSet" }

    // What held when LaunchItem answered: how many PreparePads had ended, and whether the pads were there.
    property int preparedAtItem: -1
    property bool padsAtItem: false
    Connections {
        target: Session
        function onLaunchItemFinished() {
            host.preparedAtItem = preparedSpy.count
            host.padsAtItem = Input.mockPads()
        }
    }

    TestCase {
        id: tc
        name: "RomPlay"
        when: windowShown

        readonly property string rom: "rom:0123456789abcdef0123456789abcdef"      // Ashen Odyssey, psx
        readonly property string kart: "rom:fedcba9876543210fedcba9876543210"     // Cosmic Kart, snes
        readonly property string emu: "org.example.Mednafen"
        readonly property string otherGameToast: "Mednafen is playing another game."
        property Shell shell: null

        function find(name) { return findChild(tc.shell, name) }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            Library.resetMockForTests("playwith")
            Session.mockReset()
            Input.mockFail(false)
            Input.mockPrepareDelayMs(0)
            launchedSpy.clear()
            itemSpy.clear()
            preparedSpy.clear()
            answeredSpy.clear()
            setSpy.clear()
            host.preparedAtItem = -1
            host.padsAtItem = false
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }

        function cleanup() {
            DeviceSettings.language = "en"
            host.width = 1280
            host.height = 720
            Input.mockPrepareDelayMs(0)
            Session.mockReset()
            Library.resetMockForTests("")
        }

        // The shell, signed in as Ada (p2), Home in front with the focus.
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
            tryCompare(Library, "profile", "p2")
            tryVerify(() => Library.item(tc.rom).id === tc.rom)
            tryVerify(() => host.Window.activeFocusItem !== null && !find("profileList").activeFocus
                      && !tc.shell.launching, 2000, "Home has the focus")
        }

        // Ada's Play with choice for one game (Library1 SetPlayWith).
        function choose(item, app) {
            const n = setSpy.count
            Library.setPlayWith("item:" + item, app, false)
            tryCompare(setSpy, "count", n + 1)
            compare(setSpy.signalArguments[n][3], "ok")
        }

        // The PlayWith answers for `item` so far.
        function answersFor(item) {
            let n = 0
            for (let i = 0; i < answeredSpy.count; ++i)
                n += answeredSpy.signalArguments[i][0] === item ? 1 : 0
            return n
        }

        function toastTexts() {
            const out = []
            for (let i = 0; i < Notifications.model.count; ++i)
                out.push(Notifications.model.get(i).text)
            return out
        }

        // The ROM started with its window in front: returns the window, focused.
        function playToWindow(item) {
            Library.launch(item)
            tryCompare(itemSpy, "count", 1)
            compare(itemSpy.signalArguments[0][2], "ok")
            const instance = itemSpy.signalArguments[0][3]
            tryVerify(() => Session.running.some(r => r.instance === instance && r.state === "running"))
            const app = createTemporaryObject(appComponent, host)
            verify(app)
            tc.shell.addApp(app, "p2")
            tryVerify(() => app.activeFocus, 2000, "the window takes the focus")
            return app
        }

        // Guide, then the Hub's Home row: the app keeps running behind Home. Returns the item with the focus.
        function sendHome(app) {
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemActions").activeFocus, 2000, "the Hub opens")
            const menu = find("systemPanel")
            const list = find("systemActions")
            for (let i = 0; i < 30 && menu.currentKey !== "home"; ++i)
                keyClick(menu.itemKeys.indexOf(menu.rowKeyOf("home")) > list.currentIndex ? Qt.Key_Down
                         : menu.itemKeys.indexOf(menu.rowKeyOf("home")) < list.currentIndex ? Qt.Key_Up
                         : menu.columnOf("home") > menu.currentColumn ? Qt.Key_Right : Qt.Key_Left)
            compare(menu.currentKey, "home")
            keyClick(Qt.Key_Return)
            tryVerify(() => !app.activeFocus && tc.shell.focusedApp === null && !menu.open, 2000, "Home in front")
            return host.Window.activeFocusItem
        }

        // A launch that ended with the focus back where Play was, the splash gone.
        function expectEndedAt(was, why) {
            tryVerify(() => !tc.shell.launching, 2000, why + ": the splash ends")
            tryVerify(() => !find("launchSplash").shown)
            tryVerify(() => was.activeFocus, 2000, why + ": the focus is back where Play was")
        }

        // A stored choice: PlayWith names the app, its pads are prepared, then LaunchItem of the ROM
        // (never Launch); the splash names the game until the app's window arrives.
        function test_a_stored_choice_prepares_the_pads_then_launch_item() {
            start()
            choose(tc.rom, tc.emu)
            Library.launch(tc.rom)
            verify(tc.shell.launching, "the splash is up at once, through the PlayWith step")
            compare(tc.shell.launchState.appId, "", "no app before PlayWith answered")
            const splash = find("launchSplash")
            tryVerify(() => splash.shown)
            compare(splash.title, "Ashen Odyssey", "the splash names the game")
            compare(splash.appId, "", "never the emulator's art")
            tryVerify(() => splash.activeFocus, 2000, "the splash holds the focus")

            tryCompare(itemSpy, "count", 1)
            const answer = itemSpy.signalArguments[0]
            compare([answer[0], answer[1], answer[2]], [tc.rom, "p2", "ok"])
            compare(preparedSpy.count, 1)
            compare(preparedSpy.signalArguments[0][0], tc.emu, "the pads of the app PlayWith named")
            compare(preparedSpy.signalArguments[0][1], "p2")
            compare(host.preparedAtItem, 1, "the pads were prepared before LaunchItem answered")
            verify(host.padsAtItem, "the pads were there")
            compare(launchedSpy.count, 0, "LaunchItem, not Launch")
            const instance = itemSpy.signalArguments[0][3]
            tryVerify(() => Session.running.some(r => r.instance === instance && r.item === tc.rom && r.appId === tc.emu))
            compare(tc.shell.launchState.appId, tc.emu, "the record's app")
            verify(splash.shown, "still up until the window")

            const app = createTemporaryObject(appComponent, host)
            tc.shell.addApp(app, "p2")
            tryVerify(() => !tc.shell.launching)
            tryVerify(() => app.activeFocus, 2000, "the app's window ends the splash and takes the focus")
            compare(toastTexts(), [])
        }

        // A window that arrives while PlayWith is still asked is not the ROM's (no app yet): the splash stays.
        function test_a_window_during_the_playwith_step_does_not_end_the_splash() {
            start()
            choose(tc.rom, tc.emu)
            Input.mockPrepareDelayMs(500)
            Library.launch(tc.rom)
            verify(tc.shell.launching)
            const stray = createTemporaryObject(appComponent, host, { appId: "" })
            tc.shell.addApp(stray, "p2")
            verify(tc.shell.launching, "a window with no app id does not end a launch whose app is unknown")
            tc.shell.removeApp(stray)
            tryCompare(itemSpy, "count", 1)
        }

        // Nothing chosen with two candidates: PlayWith says no_app, the launch ends quietly with no LaunchItem.
        // The single candidate (Cosmic Kart: Mednafen) is no choice either: LaunchItem says no-app and the
        // shell asks PlayWith again, so the game page can show the answer.
        function test_no_app_ends_quietly_and_asks_again() {
            start()
            const was = host.Window.activeFocusItem
            Library.launch(tc.rom)
            expectEndedAt(was, "no_app")
            compare(itemSpy.count, 0, "nothing to launch")
            compare(preparedSpy.count, 0, "no pads for no app")
            compare(answersFor(tc.rom), 1, "PlayWith asked once")

            Library.launch(tc.kart)
            tryCompare(itemSpy, "count", 1)
            compare(itemSpy.signalArguments[0][2], "no-app")
            expectEndedAt(was, "no-app")
            tryVerify(() => answersFor(tc.kart) === 2, 2000, "PlayWith asked again after LaunchItem's no-app")
            compare(toastTexts(), [], "no toast: the game page asks the player")
            compare(Session.running.length, 0)
        }

        // unknown-app (the chosen app is gone) and invalid (the ROM left the collection): the generic toast,
        // the focus back; unknown-app asks PlayWith again.
        function test_unknown_app_and_invalid_say_it_could_not_start() {
            start()
            const was = host.Window.activeFocusItem
            Library.mockAddEmulator("org.nope.Missing", "Missing", ["psx"])
            choose(tc.rom, "org.nope.Missing")
            Library.launch(tc.rom)
            tryCompare(itemSpy, "count", 1)
            compare(itemSpy.signalArguments[0][2], "unknown-app")
            expectEndedAt(was, "unknown-app")
            tryVerify(() => toastTexts().includes("Ashen Odyssey could not start"), 2000, toastTexts().join("|"))
            tryVerify(() => answersFor(tc.rom) === 2, 2000, "PlayWith asked again after unknown-app")

            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            choose(tc.rom, tc.emu)
            Library.launch(tc.rom)
            Library.mockRemoveItem(tc.rom)      // after PlayWith answered, before LaunchItem: not in the collection
            tryCompare(itemSpy, "count", 2)
            compare(itemSpy.signalArguments[1][2], "invalid")
            expectEndedAt(was, "invalid")
            tryVerify(() => toastTexts().includes("Ashen Odyssey could not start"), 2000, toastTexts().join("|"))
            compare(answersFor(tc.rom), 3, "invalid does not ask again")
        }

        // PlayWith that fails (Library1 not answering) ends the launch with the generic toast, before any pads.
        function test_a_failed_playwith_says_it_could_not_start() {
            start()
            const was = host.Window.activeFocusItem
            choose(tc.rom, tc.emu)
            Library.mockFailRunnerCalls(["playwith"])
            Library.launch(tc.rom)
            expectEndedAt(was, "PlayWith failed")
            tryVerify(() => toastTexts().includes("Ashen Odyssey could not start"), 2000, toastTexts().join("|"))
            compare(preparedSpy.count, 0)
            compare(itemSpy.count, 0)
        }

        // already-running with this ROM: its window comes back (Resume); with another ROM: the app is busy.
        function test_already_running_resumes_the_same_rom_or_says_the_app_is_busy() {
            start()
            choose(tc.rom, tc.emu)
            choose(tc.kart, tc.emu)
            const app = playToWindow(tc.rom)
            const home = sendHome(app)

            Library.launch(tc.kart)
            tryCompare(itemSpy, "count", 2)
            compare(itemSpy.signalArguments[1][2], "already-running")
            compare(itemSpy.signalArguments[1][3], "", "a ROM's already-running names no instance")
            expectEndedAt(home, "another ROM")
            tryVerify(() => toastTexts().includes(tc.otherGameToast), 2000, toastTexts().join("|"))
            compare(Notifications.model.get(toastTexts().indexOf(tc.otherGameToast)).detail, "Close it first to play this one.")
            verify(!app.activeFocus, "the app playing another game is not raised")

            Library.launch(tc.rom)
            tryCompare(itemSpy, "count", 3)
            compare(itemSpy.signalArguments[2][2], "already-running")
            tryVerify(() => app.activeFocus, 2000, "the window of this ROM comes back")
            verify(!tc.shell.launching)
            compare(toastTexts().filter(t => t.indexOf("already running") >= 0), [])
        }

        // The app PlayWith names is still closing (T-458): nothing starts, the toast names the app.
        function test_an_app_still_closing_starts_nothing() {
            start()
            choose(tc.rom, tc.emu)
            choose(tc.kart, tc.emu)
            const app = playToWindow(tc.rom)
            sendHome(app)
            const run = Session.running.find(r => r.item === tc.rom)
            Session.mockStopDelay(60000)
            tc.shell.startClose(run.instance, tc.emu, "Mednafen", "")   // a card's Close: stopping until the delay ends
            tryVerify(() => tc.shell.closingAppIds.includes(tc.emu), 2000, "the emulator is closing")
            tc.shell.endClose()                     // Wait at Home: the card says Closing
            tryVerify(() => !find("launchSplash").shown)
            const prepared = preparedSpy.count
            Library.launch(tc.kart)
            tryVerify(() => toastTexts().includes("Mednafen is still closing."), 2000, toastTexts().join("|"))
            verify(!tc.shell.launching)
            compare(preparedSpy.count, prepared, "no pads for an app that is closing")
            compare(itemSpy.count, 1, "no LaunchItem")
        }

        // ADR-051: while the system goes to sleep Session1 answers "sleeping"; the launch ends with no toast,
        // a ROM's LaunchItem and a game's Launch alike.
        function test_sleeping_ends_the_launch_quietly() {
            start()
            const was = host.Window.activeFocusItem
            choose(tc.rom, tc.emu)
            Session.mockSleep()
            Library.launch(tc.rom)
            tryCompare(itemSpy, "count", 1)
            compare(itemSpy.signalArguments[0][2], "sleeping")
            expectEndedAt(was, "LaunchItem sleeping")
            Library.launch("flatpak:org.example.Racer")
            tryCompare(launchedSpy, "count", 1)
            compare(launchedSpy.signalArguments[0][2], "sleeping")
            expectEndedAt(was, "Launch sleeping")
            compare(toastTexts(), [], "a toast comes in the turn the splash ends (launchAnswered)")
        }

        // LaunchItem "ok", then AppExited "launch-failed" (a grant refused, an app that never ran): the
        // splash ends with the generic toast.
        function test_launch_failed_after_ok_ends_the_splash() {
            start()
            const was = host.Window.activeFocusItem
            Library.mockAddEmulator("nolaunch", "No Launch", ["psx"])
            choose(tc.rom, "nolaunch")
            Library.launch(tc.rom)
            tryCompare(itemSpy, "count", 1)
            compare(itemSpy.signalArguments[0][2], "ok")
            expectEndedAt(was, "launch-failed")
            tryVerify(() => toastTexts().includes("Ashen Odyssey could not start"), 2000, toastTexts().join("|"))
        }

        // One launch at a time: a second Play while PlayWith is asked starts nothing more.
        function test_a_second_play_while_resolving_is_ignored() {
            start()
            choose(tc.rom, tc.emu)
            Library.launch(tc.rom)
            verify(tc.shell.launching)
            Library.launch(tc.rom)
            Library.launch(tc.kart)
            tryCompare(itemSpy, "count", 1)
            compare(itemSpy.signalArguments[0][0], tc.rom)
            // A second PlayWith would have been asked at once and answered before the pads were prepared.
            compare(answeredSpy.count, 1, "one PlayWith")
            compare(preparedSpy.count, 1, "one PreparePads")
            compare(itemSpy.count, 1, "one LaunchItem")
        }

        // ---- Screenshots (dev.ps1 shots): the new toast, EN and TR ----

        function test_zz_screenshots_data() {
            return [{ tag: "en-1080", lang: "en", w: 1920, h: 1080 }, { tag: "tr-720", lang: "tr", w: 1280, h: 720 }]
        }
        function test_zz_screenshots(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            host.width = data.w
            host.height = data.h
            DeviceSettings.language = data.lang
            start()
            choose(tc.rom, tc.emu)
            choose(tc.kart, tc.emu)
            const app = playToWindow(tc.rom)
            sendHome(app)
            Library.launch(tc.kart)
            tryCompare(itemSpy, "count", 2)
            tryVerify(() => !tc.shell.launching && Notifications.model.count > 0, 2000)
            wait(700)                           // the toast's entrance and the splash's fade, as the other shots settle
            grabImage(tc.shell).save(shotsDir + "/romplay-other-game-" + data.tag + ".png")
        }
    }
}
