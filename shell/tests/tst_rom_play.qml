import QtQuick
import QtTest
import RuyaShell
import "HubKeys.js" as HubKeys

// Play of a ROM through the one launch path (RUY-1683, PW-3b-1): Library.launch of a "rom:" item asks
// Library1 PlayWith for the app (the splash is up meanwhile), prepares the player's pads for it, then calls
// Session1.LaunchItem, and every answer ends as Session1.xml says. The mock Session asks the mock Library's
// PlayWith as ruya-session does, so a choice stored with Library.setPlayWith is what LaunchItem starts.
// Signs in as Ada (p2) over the "playwith" scenario: Ashen Odyssey (psx: DuckStation, Mednafen) and Cosmic
// Kart (snes: Mednafen only, its drive absent). Its own file: the stored choices and the added emulators leak.
// The game page's Play of a ROM (RUY-1702, PW-3b-2): the status line by Play with's state, the choose state's picker
// that starts the game on a stored choice, Play dimmed for an absent drive or no app, a new read each time it shows.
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

    // A manager app's window with the pid of its client, so the Shell knows its instance (the ROM door's front-app rule).
    Component {
        id: managerComponent
        Item {
            objectName: "standInManager"
            property string appId: ""
            property int pid: 0
            Keys.onPressed: event => event.accepted = true
        }
    }

    SignalSpy { id: launchedSpy; target: Session; signalName: "launchFinished" }
    SignalSpy { id: itemSpy; target: Session; signalName: "launchItemFinished" }
    SignalSpy { id: preparedSpy; target: Input; signalName: "padsPrepared" }
    SignalSpy { id: answeredSpy; target: Library; signalName: "playWithAnswered" }
    SignalSpy { id: padsAskedSpy; target: Library; signalName: "controllerChoiceAnswered" }
    SignalSpy { id: setSpy; target: Library; signalName: "playWithSet" }
    SignalSpy { id: listedSpy; target: Library; signalName: "playWithCandidatesListed" }
    SignalSpy { id: requestedSpy; target: Library; signalName: "launchRequested" }
    SignalSpy { id: itemsSpy; target: Library; signalName: "itemsChanged" }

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
        readonly property string otherGameToast: "Mednafen is busy"
        // The mock's "romports": two copies of one game and the .play port that plays either.
        readonly property string europe: "rom:1a2b3c4d5e6f708192a3b4c5d6e7f801"
        readonly property string usa: "rom:2b3c4d5e6f708192a3b4c5d6e7f8011a"
        readonly property string port: "play.com.example.lanternfalldx"
        readonly property string portItem: "flatpak:" + port
        property Shell shell: null
        property int preparesBefore: 0

        function find(name) { return findChild(tc.shell, name) }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            Library.resetMockForTests("playwith")
            Session.mockReset()
            Input.mockFail(false)
            Input.mockPrepareDelayMs(0)
            tc.preparesBefore = Input.mockPrepareCalls().length
            Platform.mockReset()
            launchedSpy.clear()
            itemSpy.clear()
            preparedSpy.clear()
            answeredSpy.clear()
            setSpy.clear()
            listedSpy.clear()
            requestedSpy.clear()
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

        // Ada's Play with choice for one key (Library1 SetPlayWith): "item:<rom>" or "system:<id>".
        function store(key, app) {
            const n = setSpy.count
            Library.setPlayWith(key, app, false)
            tryCompare(setSpy, "count", n + 1)
            compare(setSpy.signalArguments[n][3], "ok")
        }
        // Ada's Play with choice for one game.
        function choose(item, app) { store("item:" + item, app) }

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

        function toastDetail(title) {
            return Notifications.model.get(toastTexts().indexOf(title)).detail
        }

        // Lanternfall's European ROM, played by the .play port made for it, behind Home: returns its window.
        function playPort() {
            start()
            Library.resetMockForTests("romports")
            tryVerify(() => Library.item(tc.europe).id === tc.europe)
            choose(tc.europe, tc.port)
            const app = playToWindow(tc.europe, tc.port)
            sendHome(app)
            return app
        }

        // The ROM started with its window in front: returns the window, focused.
        function playToWindow(item, appId) {
            Library.launch(item)
            tryCompare(itemSpy, "count", 1)
            compare(itemSpy.signalArguments[0][2], "ok")
            const instance = itemSpy.signalArguments[0][3]
            tryVerify(() => Session.running.some(r => r.instance === instance && r.state === "running"))
            const app = createTemporaryObject(appComponent, host, { appId: appId ?? tc.emu })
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
            HubKeys.goTo(tc, "home")
            keyClick(Qt.Key_Return)
            tryVerify(() => !app.activeFocus && tc.shell.focusedApp === null && !menu.open, 2000, "Home in front")
            return host.Window.activeFocusItem
        }

        // RUY-2100: a ROM is known by its record's item, not by its app, which has no card of its own.
        function test_home_comes_back_to_the_card_of_the_rom_started_from_it() {
            choose(tc.rom, tc.emu)
            start()
            const column = find("homeColumn")
            verify(column.select(tc.rom))
            column.forceActiveFocus()
            const row = column.currentRowId
            tc.shell.openDetails()
            tryCompare(tc.shell, "currentPage", "appDetail")
            sendHome(playToWindow(tc.rom))
            tryVerify(() => column.activeFocus, 2000)
            compare([column.currentRowId, column.currentId], [row, tc.rom])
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
            compare(Input.mockPrepareCalls().slice(-1)[0].appId, tc.emu, "the pads of the app PlayWith named")
            compare(Input.mockPrepareCalls().slice(-1)[0].profile, "p2")
            compare(host.preparedAtItem, 1, "the pads were prepared before LaunchItem answered")
            compare(Input.mockPrepareCalls().length - tc.preparesBefore, 1, "one PreparePads")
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
        // shell asks PlayWith again, so the game page can show the answer. A launch from anywhere else opens that page
        // (RUY-1703), which asks for itself.
        function test_no_app_opens_the_game_page_or_asks_again_on_it() {
            start()
            Library.launch(tc.rom)
            tryCompare(tc.shell, "currentPage", "appDetail")
            compare(tc.shell.currentParams.id, tc.rom)
            verify(!tc.shell.launching)
            compare(itemSpy.count, 0, "nothing to launch")
            compare(preparedSpy.count, 0, "no pads for no app")
            tryVerify(() => playWithLine() === tc.chooseLine, 2000, "the page explains it")
            compare(toastTexts(), [])
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("page_appDetail") === null, 3000, "the page is gone")

            const was = openGame(tc.kart)
            tryVerify(() => answersFor(tc.kart) === 1)
            Library.launch(tc.kart)
            tryCompare(itemSpy, "count", 1)
            compare(itemSpy.signalArguments[0][2], "no-app")
            expectEndedAt(was, "no-app")
            tryVerify(() => answersFor(tc.kart) === 3, 2000, "PlayWith asked again after LaunchItem's no-app")
            compare(tc.shell.pageStack.length, 1, "no second page")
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
            const prepares = Input.mockPrepareCalls().length
            const asked = padsAskedSpy.count

            Library.launch(tc.kart)
            tryVerify(() => answersFor(tc.kart) > 0 && !tc.shell.launching)
            expectEndedAt(home, "another ROM")
            tryVerify(() => toastTexts().includes(tc.otherGameToast), 2000, toastTexts().join("|"))
            compare(Notifications.model.get(toastTexts().indexOf(tc.otherGameToast)).detail, "Close Ashen Odyssey first.")
            verify(!app.activeFocus, "the app playing another game is not raised")

            Library.launch(tc.rom)              // it runs: its instance is known, Session1 is not asked (RUY-1703)
            tryVerify(() => app.activeFocus, 2000, "the window of this ROM comes back")
            wait(50)
            compare(itemSpy.count, 1, "no LaunchItem for a game whose app runs (RUY-2352)")
            compare([Input.mockPrepareCalls().length, padsAskedSpy.count], [prepares, asked], "no pads, and Library1 is not asked for them")
            verify(!tc.shell.launching)
            compare(toastTexts().filter(t => t.endsWith(" is running")), [])
        }

        // ---- The item the pads and the route name (RUY-2453) -------------------------------------------

        function routesOf(instance) { return Input.mockCalls().filter(c => c.instance === instance) }
        function itemsOf(instance) { return routesOf(instance).map(c => c.item) }
        function end(app, instance) {
            Session.mockEndFromOutside(instance)
            tc.shell.removeApp(app)
            tryVerify(() => !Session.running.some(r => r.instance === instance))
        }

        // One emulator, two ROMs one after the other: each launch is one PreparePads and one SetRoute, both with its own ROM.
        function test_each_rom_of_one_emulator_gives_its_own_item() {
            start()
            choose(tc.rom, tc.emu)
            choose(tc.kart, tc.emu)
            for (const rom of [tc.rom, tc.kart]) {
                Input.mockClearCalls()
                const prepares = Input.mockPrepareCalls().length
                itemSpy.clear()
                const app = playToWindow(rom)
                const instance = itemSpy.signalArguments[0][3]
                tryVerify(() => Input.route === "app" && Input.instance === instance && Input.status === "ok")
                wait(50)                                     // a negative check: nothing else is sent
                compare(Input.mockPrepareCalls().slice(prepares).map(c => c.item), [rom])
                compare(Input.mockCalls().filter(c => c.instance !== "").map(c => c.item), [rom])
                compare(find("inputRoute").itemOf(instance, tc.emu), rom, "the route can ask what the shell started")
                end(app, instance)
                tryVerify(() => Input.route === "shell" && Input.status === "ok")
            }
        }

        // A run the shell did not start has its record's item: the ROM, or the emulator's when the ROM was opened from the
        // emulator's own menu.
        function test_a_run_the_shell_did_not_start_has_its_records_item_data() {
            return [{ tag: "a ROM", rom: true }, { tag: "the emulator", rom: false }]
        }
        function test_a_run_the_shell_did_not_start_has_its_records_item(data) {
            start()
            choose(tc.rom, tc.emu)
            const item = data.rom ? tc.rom : "flatpak:" + tc.emu
            data.rom ? Session.launchItem(tc.rom, "p2") : Session.launch(tc.emu, "p2")
            const spy = data.rom ? itemSpy : launchedSpy
            tryCompare(spy, "count", 1)
            const instance = spy.signalArguments[0][3]
            tryVerify(() => Session.running.some(r => r.instance === instance && r.state === "running"))
            const app = createTemporaryObject(appComponent, host, { appId: tc.emu })
            tc.shell.addApp(app, "p2")
            tryVerify(() => Input.route === "app" && Input.instance === instance && Input.status === "ok", 2000, "in front")
            compare(itemsOf(instance), [item])
        }

        // ruya-session restarts while a ROM runs, and Input does too: the route says the ROM again, never the emulator.
        function test_a_restarted_session_service_keeps_the_roms_item() {
            start()
            choose(tc.rom, tc.emu)
            Input.mockClearCalls()
            playToWindow(tc.rom)
            const instance = itemSpy.signalArguments[0][3]
            tryVerify(() => Input.route === "app" && Input.instance === instance && Input.status === "ok")
            Session.mockServiceLost()
            wait(50)
            Session.mockServiceRegained()
            tryVerify(() => Session.known)
            Input.mockRestart()
            tryVerify(() => routesOf(instance).length >= 2)
            verify(itemsOf(instance).every(i => i === tc.rom), itemsOf(instance).join())
        }

        // A ROM held behind Home keeps its item on another game's page, under another game's launch and while it is closed.
        function test_a_held_rom_keeps_its_item() {
            start()
            choose(tc.rom, tc.emu)
            Input.mockClearCalls()
            const app = playToWindow(tc.rom)
            const instance = itemSpy.signalArguments[0][3]
            sendHome(app)
            tryVerify(() => Input.route === "overlay" && Input.instance === instance && Input.status === "ok", 2000, "held")
            tc.shell.openPage("appDetail", { id: tc.kart })
            const racer = "org.example.Racer"
            const prepares = Input.mockPrepareCalls().length
            Library.launch("flatpak:" + racer)
            tryCompare(launchedSpy, "count", 1, 3000)
            compare(Input.mockPrepareCalls().slice(prepares).map(c => c.item), ["flatpak:" + racer])
            verify(routesOf(instance).length > 0)
            verify(itemsOf(instance).every(i => i === tc.rom), itemsOf(instance).join())
            Session.mockStopDelay(100)
            Session.stop(instance)
            tryVerify(() => !Session.running.some(r => r.instance === instance))
            verify(itemsOf(instance).every(i => i === tc.rom), itemsOf(instance).join())
        }

        // Held behind Home, a Lock and a sign-in: nothing was sent for it in between and the shell did not start it, so the
        // held game's item comes from its own record.
        function test_a_rom_held_over_a_lock_is_named_by_its_record() {
            start()
            choose(tc.rom, tc.emu)
            Session.launchItem(tc.rom, "p2")
            tryCompare(itemSpy, "count", 1)
            const instance = itemSpy.signalArguments[0][3]
            tryVerify(() => Session.running.some(r => r.instance === instance && r.state === "running"))
            const app = createTemporaryObject(appComponent, host, { appId: tc.emu })
            tc.shell.addApp(app, "p2")
            tryVerify(() => app.activeFocus, 2000, "in front")
            sendHome(app)
            tryVerify(() => Input.route === "overlay" && Input.instance === instance && Input.status === "ok", 2000, "held")
            Profiles.lock()
            tryVerify(() => Input.route === "locked" && Input.status === "ok")
            Input.mockClearCalls()
            tryVerify(() => find("profileList").activeFocus, 2000, "the picker")
            keyClick(Qt.Key_Return)
            tryCompare(Profiles, "activeProfile", "p2")
            tryVerify(() => Input.route === "overlay" && Input.instance === instance && Input.status === "ok", 2000, "held again")
            verify(itemsOf(instance).every(i => i === tc.rom), itemsOf(instance).join())
        }

        // RUY-2352: what already runs for the profile, with no window yet, and what the player is told. `launch` starts a
        // Play; nothing is prepared or asked of Session1 for it, and the launch ends with the focus where Play was.
        function test_a_start_of_an_app_that_runs_prepares_no_pads_data() {
            return [{ tag: "nothing runs", runs: "", toast: "" },
                    { tag: "this ROM, no window yet", runs: "rom", toast: "Ashen Odyssey is running" },
                    { tag: "another ROM of the emulator", runs: "kart", toast: "Mednafen is busy" },
                    { tag: "the emulator by itself", runs: "emu", toast: "Mednafen is already open" }]
        }
        function test_a_start_of_an_app_that_runs_prepares_no_pads(data) {
            start()
            choose(tc.rom, tc.emu)
            choose(tc.kart, tc.emu)
            if (data.runs === "emu")
                Session.launch(tc.emu, "p2")
            else if (data.runs !== "")
                Session.launchItem(data.runs === "rom" ? tc.rom : tc.kart, "p2")
            if (data.runs !== "")
                tryVerify(() => Session.running.some(r => r.appId === tc.emu && r.state === "running"))
            wait(50)
            const was = host.Window.activeFocusItem
            const prepares = Input.mockPrepareCalls().length
            const items = itemSpy.count
            const launched = launchedSpy.count
            const asked = padsAskedSpy.count
            Library.launch(tc.rom)
            if (data.runs === "") {
                tryCompare(itemSpy, "count", items + 1)
                compare([Input.mockPrepareCalls().length, padsAskedSpy.count], [prepares + 1, asked + 1])
                return
            }
            tryVerify(() => toastTexts().includes(data.toast), 2000, toastTexts().join("|"))
            expectEndedAt(was, data.tag)
            wait(50)
            compare([padsAskedSpy.count, Input.mockPrepareCalls().length, itemSpy.count, launchedSpy.count], [asked, prepares, items, launched],
                    "no GetControllerChoice, no PreparePads, no LaunchItem, no Launch")
        }

        // The same for an app's own start (launchApp): the app runs with no window yet.
        function test_a_running_app_without_a_window_prepares_no_pads() {
            start()
            Session.launch(tc.emu, "p2")
            tryCompare(launchedSpy, "count", 1)
            tryVerify(() => Session.running.some(r => r.appId === tc.emu && r.state === "running"))
            const was = host.Window.activeFocusItem
            const prepares = Input.mockPrepareCalls().length
            const asked = padsAskedSpy.count
            verify(tc.shell.launchApp(tc.emu, "Mednafen", null), "taken: the player is told")
            verify(!tc.shell.launching)
            tryVerify(() => toastTexts().includes("Mednafen is running"), 2000, toastTexts().join("|"))
            tryVerify(() => host.Window.activeFocusItem === was)
            wait(50)
            compare([padsAskedSpy.count, Input.mockPrepareCalls().length, launchedSpy.count], [asked, prepares, 1])
        }

        // The emulator is stopping by a Stop that was not Close's (the launch splash's): closing all the same (RUY-2352).
        function test_a_rom_of_an_emulator_that_is_stopping_says_it_is_closing() {
            start()
            choose(tc.rom, tc.emu)
            Session.mockIgnoreStop(true)
            Session.launch(tc.emu, "p2")
            tryVerify(() => Session.running.some(r => r.appId === tc.emu && r.state === "running"))
            Session.stop(Session.running[0].instance)
            tryVerify(() => Session.running[0].state === "stopping")
            const prepares = Input.mockPrepareCalls().length
            const asked = padsAskedSpy.count
            const items = itemSpy.count
            Library.launch(tc.rom)
            tryVerify(() => toastTexts().includes("Mednafen is closing"), 2000, toastTexts().join("|"))
            verify(!tc.shell.launching)
            wait(50)
            compare([padsAskedSpy.count, Input.mockPrepareCalls().length, itemSpy.count], [asked, prepares, items])
        }

        // The run has ended and the list still has it: it is no run, the start happens.
        function test_a_start_right_after_the_game_ended_is_asked_of_session1() {
            start()
            choose(tc.rom, tc.emu)
            Session.launch(tc.emu, "p2")
            tryVerify(() => Session.running.some(r => r.appId === tc.emu && r.state === "running"))
            Session.mockListRunningTimesOut(60000)      // the list stays as it is
            Session.mockEndFromOutside(Session.running[0].instance)
            compare(Session.running.length, 1, "still listed")
            const prepares = Input.mockPrepareCalls().length
            const items = itemSpy.count
            Library.launch(tc.rom)
            tryCompare(itemSpy, "count", items + 1)
            compare(itemSpy.signalArguments[items][2], "ok")
            compare(Input.mockPrepareCalls().length, prepares + 1)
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
            const prepared = Input.mockPrepareCalls().length
            Library.launch(tc.kart)
            tryVerify(() => toastTexts().includes("Mednafen is closing"), 2000, toastTexts().join("|"))
            verify(!tc.shell.launching)
            compare(Input.mockPrepareCalls().length, prepared, "no pads for an app that is closing")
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

        // A late answer of a launch that ended (RUY-1705): a new launch of the same game, held before its pads are
        // prepared, has asked Session1 nothing yet (started is false), so no answer of Session1 is its answer. The first
        // launch ends with "sleeping" (its splash ends quietly); the stale answer then comes with each status that would
        // end or advance a splash: nothing changes, no toast, the focus stays on the splash.
        function expectHeld(emitStale) {
            const focus = host.Window.activeFocusItem
            const shown = Notifications.shownCount
            for (const status of ["ok", "already-running"]) {
                emitStale(status)
                verify(tc.shell.launching, status + ": the splash is still up")
                compare(tc.shell.launchState.started, false, status + ": the launch has not started")
                compare(tc.shell.launchState.ok, false, status + ": not answered")
                compare(tc.shell.launchState.instance, "", status + ": no instance taken")
                compare(Notifications.shownCount, shown, status + ": no toast")
                compare(toastTexts(), [])
                verify(host.Window.activeFocusItem === focus, status + ": the focus did not move")
                verify(find("launchSplash").shown, status + ": the splash is shown")
            }
        }

        function test_a_stale_launch_answer_does_not_end_a_new_launch_still_preparing() {
            start()
            const racer = "flatpak:org.example.Racer"
            const was = host.Window.activeFocusItem
            Session.mockSleep()
            Library.launch(racer)
            tryCompare(launchedSpy, "count", 1)
            compare(launchedSpy.signalArguments[0][2], "sleeping")
            expectEndedAt(was, "the first launch")
            Session.mockWake()

            Input.mockPrepareDelayMs(5000)                  // held in PreparePads
            Library.launch(racer)
            verify(tc.shell.launching)
            compare(tc.shell.launchState.started, false)
            expectHeld(status => Session.launchFinished("org.example.Racer", "p2", status, status === "ok" ? "stale-1" : ""))
            compare(launchedSpy.count, 3, "the two stale answers are the only ones (the first launch's, and these)")
        }

        function test_a_stale_launch_item_answer_does_not_end_a_new_launch_still_preparing() {
            start()
            choose(tc.rom, tc.emu)
            const was = host.Window.activeFocusItem
            Session.mockSleep()
            Library.launch(tc.rom)
            tryCompare(itemSpy, "count", 1)
            compare(itemSpy.signalArguments[0][2], "sleeping")
            expectEndedAt(was, "the first launch")
            Session.mockWake()

            Input.mockPrepareDelayMs(5000)                  // PlayWith answers, then held in PreparePads
            answeredSpy.clear()
            Library.launch(tc.rom)
            tryCompare(answeredSpy, "count", 1)
            verify(tc.shell.launching)
            compare(tc.shell.launchState.started, false)
            expectHeld(status => Session.launchItemFinished(tc.rom, "p2", status, status === "ok" ? "stale-1" : ""))
            compare(itemSpy.count, 3, "the two stale answers are the only ones (the first launch's, and these)")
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
            compare(Input.mockPrepareCalls().slice(-1)[0].pads, "xbox")
            compare(itemSpy.count, 1, "one LaunchItem")
        }

        // ---- The game page (RUY-1702) ----

        readonly property string duck: "org.example.DuckStation"
        readonly property string chooseLine: "Choose the app that plays this game."
        readonly property string noneLine: "No app on this console plays PlayStation games yet. Get one in the Store."

        // The game page of `item`, Play focused; returns Play.
        function openGame(item) {
            tc.shell.openPage("appDetail", { id: item })
            tryCompare(tc.shell, "currentPage", "appDetail")
            const play = find("detailPrimary")
            tryVerify(() => play && play.activeFocus, 2000, "Play has the focus")
            return play
        }
        // The status line Play with gives the page ("" when it shows none).
        function playWithLine() {
            const line = find("detailPlayWith")
            return line && line.visible ? line.text : ""
        }
        // No app here plays PlayStation games.
        function removeEmulators() {
            Library.mockRemoveItem("flatpak:" + tc.duck)
            Library.mockRemoveItem("flatpak:" + tc.emu)
        }
        // Play with as `state` for Ashen Odyssey: choose (two candidates, nothing stored), default (the system's),
        // override (this game's), none (no candidate).
        function arrange(state) {
            if (state === "default")
                store("system:psx", tc.emu)
            else if (state === "override")
                choose(tc.rom, tc.emu)
            else if (state === "none")
                removeEmulators()
        }

        function test_the_status_line_data() {
            return [
                { tag: "choose-en", lang: "en", state: "choose", text: "Choose the app that plays this game." },
                { tag: "choose-tr", lang: "tr", state: "choose", text: "Bu oyunu oynatacak uygulamayı seçin." },
                { tag: "default-en", lang: "en", state: "default", text: "Plays with Mednafen, the default for PlayStation games." },
                { tag: "default-tr", lang: "tr", state: "default", text: "Mednafen ile oynanır; PlayStation oyunları için varsayılan." },
                { tag: "override-en", lang: "en", state: "override", text: "Plays with Mednafen, chosen for this game." },
                { tag: "override-tr", lang: "tr", state: "override", text: "Mednafen ile oynanır; bu oyun için seçildi." },
                { tag: "none-en", lang: "en", state: "none", text: noneLine },
                { tag: "none-tr", lang: "tr", state: "none", text: "Bu konsolda henüz PlayStation oyunlarını oynatan bir uygulama yok. Mağaza’dan bir tane kurabilirsiniz." },
            ]
        }
        // The line under Play says which app plays the game and why, or what comes first; only "none" dims Play.
        function test_the_status_line(data) {
            DeviceSettings.language = data.lang
            start()
            arrange(data.state)
            const play = openGame(tc.rom)
            tryVerify(() => playWithLine() === data.text, 2000, playWithLine())
            compare(play.dimmed, data.state === "none", "Play is dimmed for none only")
        }

        // Opening the page reads Play with once (PlayWith and PlayWithCandidates, one each), whatever the candidates.
        // A new list of the library (the Library's itemsChanged: an emulator may have come or gone) reads both again, as
        // on the game options page; nothing else does.
        function test_the_page_reads_play_with_once_when_it_opens() {
            start()
            answeredSpy.clear()
            listedSpy.clear()
            tc.shell.openPage("appDetail", { id: tc.rom })     // the page exists (and has asked) when this returns
            itemsSpy.clear()
            tryVerify(() => playWithLine() === tc.chooseLine)
            tryCompare(find("pageSlot_appDetail"), "settled", true)
            tryVerify(() => answersFor(tc.rom) === 1 + itemsSpy.count && listedSpy.count === 1 + itemsSpy.count, 2000,
                      "one PlayWith and one PlayWithCandidates, and one each per new library list: " + answersFor(tc.rom)
                      + " / " + listedSpy.count + " for " + itemsSpy.count + " lists")
        }

        // Play in the choose state opens the picker (nothing starts yet); a stored choice closes it and starts
        // the game through the launch path, the choice first.
        function test_play_in_the_choose_state_opens_the_picker_then_starts_the_game() {
            start()
            const play = openGame(tc.rom)
            tryVerify(() => playWithLine() === tc.chooseLine)
            verify(!play.dimmed, "Play is not dimmed: Accept asks the player")
            keyClick(Qt.Key_Return)
            const picker = find("detailPlayWithPicker")
            tryVerify(() => picker && picker.shown && picker.activeFocus, 2000, "the picker opens over the page")
            compare(picker.rows, [tc.duck, tc.emu])
            compare(requestedSpy.count, 0, "nothing starts before a choice")
            tryVerify(() => findChild(picker, "playWithRow_" + tc.duck).activeFocus, 2000, "the focus on the first row")
            keyClick(Qt.Key_Down)
            verify(findChild(picker, "playWithRow_" + tc.emu).activeFocus)
            keyClick(Qt.Key_Return)

            tryCompare(itemSpy, "count", 1)
            compare(setSpy.count, 1)
            compare([setSpy.signalArguments[0][0], setSpy.signalArguments[0][1], setSpy.signalArguments[0][3]],
                    ["item:" + tc.rom, tc.emu, "ok"])
            compare(requestedSpy.count, 1)
            compare(requestedSpy.signalArguments[0][0], tc.rom)
            // Only a stored choice gets this far: with nothing stored PlayWith says no_app and no LaunchItem is asked.
            compare(itemSpy.signalArguments[0][2], "ok", "Play was asked for after the choice was stored")
            compare(Input.mockPrepareCalls().slice(-1)[0].appId, tc.emu, "the chosen app's pads")
            verify(!picker.shown, "the picker has closed")
            tryVerify(() => find("launchSplash").activeFocus, 2000, "the splash holds the focus")
        }

        // Back from the picker starts nothing and stores nothing; the focus is back on Play.
        function test_back_from_the_picker_starts_nothing() {
            start()
            const play = openGame(tc.rom)
            tryVerify(() => playWithLine() === tc.chooseLine)
            keyClick(Qt.Key_Return)
            const picker = find("detailPlayWithPicker")
            tryVerify(() => picker && picker.shown && picker.activeFocus)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !picker.shown)
            tryVerify(() => play.activeFocus, 2000, "the focus is back on Play")
            compare(tc.shell.currentPage, "appDetail", "Back closed the picker, not the page")
            compare(setSpy.count, 0)
            compare(requestedSpy.count, 0)
            verify(!tc.shell.launching)
            compare(playWithLine(), tc.chooseLine)
        }

        // Back while the choice is on its way (Accept, then Back before SetPlayWith answered): the choice is stored and
        // the line follows it, but nothing starts after Back (review, round 2).
        function test_back_before_the_choice_is_stored_starts_nothing() {
            start()
            const play = openGame(tc.rom)
            tryVerify(() => playWithLine() === tc.chooseLine)
            keyClick(Qt.Key_Return)
            const picker = find("detailPlayWithPicker")
            tryVerify(() => picker && picker.shown && picker.activeFocus)
            keyClick(Qt.Key_Down)
            verify(findChild(picker, "playWithRow_" + tc.emu).activeFocus)
            Library.mockPlayWithSetDelayMs(400)         // SetPlayWith's answer is late: Back comes first
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Escape)
            compare(setSpy.count, 0, "Back came before the answer")
            verify(!picker.shown, "Back closed the picker")
            tryVerify(() => play.activeFocus, 2000, "the focus is back on Play")
            // Play again before the answer: the picker opens again, and the old choice's answer still starts nothing.
            compare(playWithLine(), tc.chooseLine, "not stored as far as the page knows")
            keyClick(Qt.Key_Return)
            tryVerify(() => picker.shown && picker.activeFocus)
            tryCompare(setSpy, "count", 1)
            compare(setSpy.signalArguments[0][3], "ok")
            tryVerify(() => playWithLine() === "Plays with Mednafen, chosen for this game.", 2000, playWithLine())
            compare(requestedSpy.count, 0, "nothing starts after Back")
            verify(!tc.shell.launching)
            verify(picker.shown, "the reopened picker stays open: its player has not chosen yet")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !picker.shown && play.activeFocus)
            compare(requestedSpy.count, 0)
        }

        // The only candidate is no choice (Session1 does not start it): Play still opens the picker, with that row.
        function test_the_only_candidate_still_opens_the_picker() {
            start()
            Library.mockRemoveItem("flatpak:" + tc.duck)
            const play = openGame(tc.rom)
            tryVerify(() => playWithLine() === tc.chooseLine)
            keyClick(Qt.Key_Return)
            const picker = find("detailPlayWithPicker")
            tryVerify(() => picker && picker.shown && picker.activeFocus)
            compare(picker.rows, [tc.emu])
            compare(requestedSpy.count, 0)
            tryVerify(() => findChild(picker, "playWithRow_" + tc.emu).activeFocus)
            keyClick(Qt.Key_Return)
            tryCompare(itemSpy, "count", 1)
            compare(itemSpy.signalArguments[0][2], "ok", "stored first: LaunchItem does not start the only candidate unstored")
            compare(setSpy.count, 1)
        }

        // RUY-2095: no emulator plays the system, a .play port is made for this ROM: Play is not dimmed, asks once (the
        // port is the only candidate, which is no choice) and starts the ROM with the port.
        function test_a_port_made_for_the_rom_plays_it_after_the_player_chose_it() {
            start()
            Library.resetMockForTests("romports")
            const europe = "rom:1a2b3c4d5e6f708192a3b4c5d6e7f801"
            const port = "play.com.example.lanternfalldx"
            tryVerify(() => Library.item(europe).id === europe)
            const play = openGame(europe)
            tryVerify(() => playWithLine() === tc.chooseLine)
            verify(!play.dimmed)
            keyClick(Qt.Key_Return)
            const picker = find("detailPlayWithPicker")
            tryVerify(() => picker && picker.shown && picker.activeFocus)
            compare(picker.rows, [port])
            keyClick(Qt.Key_Return)
            tryCompare(itemSpy, "count", 1)
            compare(setSpy.signalArguments[0][0], "item:" + europe, "stored for the game, never for the system")
            compare(Input.mockPrepareCalls().slice(-1)[0].appId, port, "the port's pads")
            compare(itemSpy.signalArguments[0][2], "ok")
            const instance = itemSpy.signalArguments[0][3]
            tryVerify(() => Session.running.some(r => r.instance === instance && r.appId === port && r.item === europe))
            tryVerify(() => playWithLine() === "Plays with Lanternfall DX, chosen for this game.", 2000, playWithLine())
        }

        // A drive that is absent dims Play; the status line is the drive reason in place of the Play with line (the
        // lead's decision, round 2), Accept toasts the same sentence and opens nothing (the drive comes before the choice).
        function test_an_absent_drive_dims_play_and_says_why() {
            start()
            const play = openGame(tc.kart)
            verify(find("detailUnavailable").visible)
            tryVerify(() => answersFor(tc.kart) >= 1, 2000, "Play with answered (choose: the only candidate)")
            compare(playWithLine(), "Connect this game's drive.", "the drive reason, not the Play with line")
            verify(play.dimmed, "dimmed: the drive is absent")
            // A dimmed Play promises nothing (RUY-1719): the hint bar names no A, only Back.
            tryVerify(() => findChild(find("hintBar"), "hint_back") !== null && findChild(find("hintBar"), "hint_accept") === null, 2000,
                      "Back only on a dimmed Play")
            const shown = Notifications.shownCount
            keyClick(Qt.Key_Return)
            tryCompare(Notifications, "shownCount", shown + 1)
            compare(toastTexts(), ["Cosmic Kart could not start"])
            compare(toastDetail(toastTexts()[0]), "Connect this game's drive.")
            compare(find("detailPlayWithPicker"), null, "no picker")
            compare(requestedSpy.count, 0)
            verify(play.activeFocus, "the focus stays on Play")
        }

        // No app here plays the system: Play is dimmed and Accept toasts the status line.
        function test_no_app_dims_play_and_says_so() {
            start()
            removeEmulators()
            const play = openGame(tc.rom)
            tryVerify(() => playWithLine() === tc.noneLine)
            verify(play.dimmed)
            const shown = Notifications.shownCount
            keyClick(Qt.Key_Return)
            tryCompare(Notifications, "shownCount", shown + 1)
            compare(toastTexts(), ["Ashen Odyssey could not start"])
            compare(toastDetail(toastTexts()[0]), tc.noneLine)
            compare(find("detailPlayWithPicker"), null, "no picker")
            compare(requestedSpy.count, 0)
            verify(play.activeFocus)
        }

        // Library1 not answering: no line, Play stays usable, and the launch's answer speaks (the generic toast).
        function test_play_with_not_answering_shows_no_line_and_play_goes_ahead() {
            start()
            Library.mockFailRunnerCalls(["playwith"])
            const play = openGame(tc.rom)
            tryVerify(() => answersFor(tc.rom) === 1)
            compare(playWithLine(), "")
            verify(!play.dimmed)
            keyClick(Qt.Key_Return)
            tryCompare(requestedSpy, "count", 1)
            tryVerify(() => toastTexts().includes("Ashen Odyssey could not start"), 2000, toastTexts().join("|"))
            compare(find("detailPlayWithPicker"), null)
        }

        // The page reads Play with again each time it shows: after a choice on the game options page, and after one
        // stored while it was covered by another writer (nothing signals a stored choice).
        function test_the_page_reads_again_when_it_shows_again() {
            start()
            openGame(tc.rom)
            tryVerify(() => playWithLine() === tc.chooseLine)
            keyClick(Qt.Key_Right)
            const gear = find("detail_options")
            verify(gear.activeFocus, "the gear")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "gameOptions")
            tryVerify(() => find("playWithRow") && find("playWithRow").activeFocus)
            keyClick(Qt.Key_Return)
            const picker = find("playWithPicker")
            tryVerify(() => picker && picker.shown && picker.activeFocus)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            tryVerify(() => !picker.shown)
            compare(setSpy.signalArguments[0][1], tc.emu)
            tryCompare(find("playWithRow"), "value", "Mednafen")     // the options page's own read has come back
            let asked = answersFor(tc.rom)
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "appDetail")
            tryVerify(() => gear.activeFocus, 2000, "Back lands on the gear")
            tryVerify(() => answersFor(tc.rom) === asked + 1, 2000, "read again when shown")
            tryVerify(() => playWithLine() === "Plays with Mednafen, chosen for this game.", 2000, playWithLine())
            compare(requestedSpy.count, 0, "a choice on the options page starts nothing")

            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "gameOptions")
            choose(tc.rom, tc.duck)              // stored by another writer: no Play with read follows it
            asked = answersFor(tc.rom)
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "appDetail")
            tryVerify(() => answersFor(tc.rom) === asked + 1, 2000, "read again when shown")
            tryVerify(() => playWithLine() === "Plays with DuckStation, chosen for this game.", 2000, playWithLine())
        }

        // ---- Either answer of Library1 may come first ----

        // What a PlayWithState says while it reads: each `state`, and what whoever acts on `ready` sees.
        Component {
            id: readingComponent
            PlayWithState {
                property var seen: []
                property var acted: []
                onStateChanged: seen.push(state)
                onReadyChanged: if (ready) acted.push([state, app, currentKey, entries.length])
            }
        }
        readonly property var orders: [{ name: "PlayWith first", ms: 0 }, { name: "PlayWith last", ms: 30 }]
        function ordered(rows) {
            return orders.reduce((all, o) => all.concat(rows.map(r => Object.assign({}, r, { tag: r.tag + ", " + o.name, ms: o.ms }))), [])
        }

        function test_the_state_is_never_a_false_one_data() {
            return ordered([{ tag: "choose", state: "choose", app: "" }, { tag: "default", state: "default", app: tc.emu },
                            { tag: "override", state: "override", app: tc.emu }])
        }
        function test_the_state_is_never_a_false_one(data) {
            start()
            arrange(data.state)
            Library.mockPlayWithDelayMs(data.ms)
            const reading = createTemporaryObject(readingComponent, host, { itemId: tc.rom, systemName: "PlayStation" })
            for (let round = 1; round <= 2; ++round) {      // the second read starts from an answer
                reading.seen = []
                reading.acted = []
                reading.load()
                compare(reading.ready, false)
                tryCompare(reading, "ready", true, 2000)
                compare(reading.seen, round === 1 ? [data.state] : ["loading", data.state])
                compare(reading.acted, [[data.state, data.app, data.app, 2]], "everything has followed when it says ready")
            }
        }

        // An app is stored: every way to play the game starts it, with no picker, whichever answer comes last.
        function test_a_stored_app_starts_whichever_answer_is_last_data() {
            const from = ["manager", "card", "page"]
            return ordered(from.map(f => ({ tag: f + ", default", from: f, state: "default" }))
                               .concat(from.map(f => ({ tag: f + ", override", from: f, state: "override" }))))
        }
        function test_a_stored_app_starts_whichever_answer_is_last(data) {
            start()
            arrange(data.state)
            Library.mockPlayWithDelayMs(data.ms)
            let request = ""
            if (data.from === "manager") {
                openManager()
                request = askPlay(tc.rom)
            } else {
                if (data.from === "card") {
                    goTo("card", tc.rom)
                } else {
                    openGame(tc.rom)
                    tryVerify(() => playWithLine().startsWith("Plays with Mednafen"), 2000, playWithLine())
                }
                keyClick(Qt.Key_Return)
            }
            tryCompare(itemSpy, "count", 1)
            compare([itemSpy.signalArguments[0][0], itemSpy.signalArguments[0][2]], [tc.rom, "ok"])
            compare(Input.mockPrepareCalls().slice(-1)[0].appId, tc.emu, "the stored app")
            compare(picker(), null, "no picker")
            compare(find("detailPlayWithPicker"), null, "nor the page's")
            if (request !== "")
                tryVerify(() => answersTo(request).join() === "ok", 2000, "the manager is answered once")
        }

        // ---- A manager app's Play (RUY-1416, RomsManage.Play: no card, the one Play decision) ----

        // The asking app: an app the scenario has installed (the mock Session starts only those, and the mock Platform
        // hands over any app's request), never the game's own app (Mednafen in these tests).
        readonly property string manager: "org.example.DuckStation"

        // The manager app run for Ada with its window in front (its instance known by its pid, so the front-app rule
        // holds for it). Launch's own answer is taken out of launchedSpy: the tests count the game's launches.
        function openManager() {
            Session.launch(tc.manager, "p2")
            tryCompare(launchedSpy, "count", 1)
            const instance = launchedSpy.signalArguments[0][3]
            verify(instance !== "")
            tryVerify(() => Session.running.some(r => r.instance === instance && r.state === "running"))
            const app = createTemporaryObject(managerComponent, host, { appId: tc.manager, pid: Session.mockPidOf(instance) })
            verify(app)
            tc.shell.addApp(app, "p2")
            tryVerify(() => tc.shell.apps.some(r => r.item === app && r.instance === instance), 2000,
                      "the window takes the instance of its process")
            tryVerify(() => app.activeFocus, 2000, "the manager is in front")
            verify(tc.shell.romDoorFront(tc.manager))
            launchedSpy.clear()
            return app
        }

        // A manager app's play of `item` (a "rom:" item) by `profile` (Ada by default); returns the request id.
        function askPlay(item, profile) {
            return Platform.mockManageRequest(profile ?? "p2", tc.manager, "play", { id: item.slice(4) })
        }
        // The shell's answers to `request` so far, as statuses.
        function answersTo(request) {
            return Platform.mockManageAnswers().filter(a => a.request === request).map(a => a.status)
        }

        // A stored choice: no card, the splash at once, PlayWith, the pads, then LaunchItem (the one launch path), and the
        // app is answered ok. The decision is the Shell's one (playGame), as the game page's Play takes it.
        function test_a_manager_play_with_a_choice_goes_through_the_one_launch_path() {
            start()
            choose(tc.rom, tc.emu)
            openManager()
            const decisions = tc.shell.playDecisions
            const request = askPlay(tc.rom)
            tryVerify(() => tc.shell.launching, 2000, "the splash is up")
            tryCompare(itemSpy, "count", 1)
            compare([itemSpy.signalArguments[0][0], itemSpy.signalArguments[0][1], itemSpy.signalArguments[0][2]], [tc.rom, "p2", "ok"])
            compare(Input.mockPrepareCalls().slice(-1)[0].appId, tc.emu, "the chosen app's pads first")
            compare(requestedSpy.count, 1, "through Library.launch")
            compare(launchedSpy.count, 0, "LaunchItem, never Launch")
            tryVerify(() => Platform.mockManageAnswers().length === 1, 2000, "answered")
            compare(answersTo(request), ["ok"])
            compare(tc.shell.playDecisions, decisions + 1, "the one Play decision took it")
            verify(find("launchSplash").shown)
            compare(find("managePlayPicker"), null, "no picker for a stored choice")
            compare(find("romDoor").shown, false, "and no card")
        }

        // Nothing chosen: the shell comes forward (the app that asked goes behind Home), the Play with picker opens over it
        // and the app is answered ok; the choice starts the game through the launch path.
        function test_a_manager_play_with_nothing_chosen_opens_the_picker_then_starts_the_game() {
            start()
            const app = openManager()
            const request = askPlay(tc.rom)
            const picker = find("managePlay")
            tryVerify(() => picker.picker !== null, 2000, "the picker is built")
            tryVerify(() => picker.picker.shown, 2000, "the picker opens")
            tryVerify(() => picker.picker.activeFocus, 2000, "with the focus")
            verify(!app.activeFocus)
            compare(tc.shell.focusedApp, null, "the app went behind Home")
            tryVerify(() => Platform.mockManageAnswers().length === 1, 2000, "answered")
            compare(answersTo(request), ["ok"])
            compare(requestedSpy.count, 0, "nothing starts before a choice")
            compare(picker.picker.rows, [tc.duck, tc.emu])
            compare(picker.picker.gameTitle, "Ashen Odyssey")
            tryVerify(() => findChild(picker.picker, "playWithRow_" + tc.duck).activeFocus)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            tryCompare(itemSpy, "count", 1)
            compare(setSpy.signalArguments[0][1], tc.emu, "the choice is stored first")
            compare(itemSpy.signalArguments[0][2], "ok")
            compare(Input.mockPrepareCalls().slice(-1)[0].appId, tc.emu)
            verify(!picker.picker.shown)
            tryVerify(() => find("launchSplash").activeFocus, 2000, "the splash holds the focus")
        }

        // Back from the picker starts nothing and gives the app that asked the front again.
        function test_back_from_a_manager_play_picker_returns_to_the_app() {
            start()
            const app = openManager()
            askPlay(tc.rom)
            const picker = find("managePlay")
            tryVerify(() => picker.picker !== null && picker.picker.shown, 2000, "the picker over the shell")
            tryVerify(() => picker.picker.activeFocus, 2000, "with the focus")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !picker.picker.shown)
            tryVerify(() => app.activeFocus, 2000, "Back gives the app the front again")
            compare(requestedSpy.count, 0, "nothing started")
            compare(setSpy.count, 0, "nothing stored by Back")
            tryCompare(picker, "busy", false)
        }

        // Consent follows a player act (lead, RUY-1416): a manager app that is not the one in front (behind Home, under
        // the Hub) is answered failed; nothing starts, no picker opens, the shell stays where it is.
        function test_a_manager_play_from_an_app_that_is_not_in_front_answers_failed() {
            start()
            choose(tc.rom, tc.emu)
            const app = openManager()
            const home = sendHome(app)
            const behind = askPlay(tc.rom)
            tryVerify(() => Platform.mockManageAnswers().length === 1, 2000, "answered")
            compare(answersTo(behind), ["failed"], "an app behind Home")
            verify(home.activeFocus, "Home keeps the focus")

            tc.shell.focusApp(app)
            tryVerify(() => app.activeFocus && tc.shell.romDoorFront(tc.manager), 2000, "in front again")
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemActions").activeFocus, 2000, "the Hub opens over it")
            const under = askPlay(tc.rom)
            tryVerify(() => Platform.mockManageAnswers().length === 2, 2000, "answered")
            compare(answersTo(under), ["failed"], "an app under the Hub")
            verify(find("systemActions").activeFocus, "the Hub keeps the focus")

            compare(requestedSpy.count, 0, "nothing started")
            verify(!tc.shell.launching)
            compare(find("managePlayPicker"), null, "no picker")
        }

        // While a play's picker is open a second play is refused (failed), whatever the front rule says: it neither
        // re-points the open picker to another game nor starts one under it. Once the picker has closed, plays are taken.
        function test_a_second_manager_play_while_its_picker_is_open_answers_failed() {
            start()
            openManager()
            const managePlay = find("managePlay")
            const first = askPlay(tc.rom)
            tryVerify(() => managePlay.picker !== null && managePlay.picker.shown, 2000, "the first play's picker")
            managePlay.canStart = () => true            // the front rule alone would refuse it: the busy rule is tested
            const shown = Notifications.shownCount
            const second = askPlay(tc.kart)
            tryVerify(() => Platform.mockManageAnswers().length === 2, 2000, "answered")
            compare(answersTo(first), ["ok"])
            compare(answersTo(second), ["failed"])
            compare(managePlay.itemId, tc.rom, "the picker's game stays")
            compare(managePlay.picker.gameTitle, "Ashen Odyssey")
            verify(managePlay.picker.shown)
            compare(Notifications.shownCount, shown, "the second game was never decided")
            compare(requestedSpy.count, 0)

            keyClick(Qt.Key_Escape)
            tryCompare(managePlay, "busy", false)
            const third = askPlay(tc.rom)
            tryVerify(() => answersTo(third).length === 1, 2000, "answered")
            compare(answersTo(third), ["ok"], "taken again once the picker has closed")
            tryVerify(() => managePlay.picker.shown && managePlay.picker.activeFocus, 2000, "its picker")
            keyClick(Qt.Key_Escape)                      // nothing of this test is read on into the next
            tryCompare(managePlay, "busy", false)
        }

        // A game that runs with no window yet: the act is taken ("ok"), the player is told, no pads (RUY-2352).
        function test_a_manager_play_of_a_game_that_runs_without_a_window_answers_ok() {
            start()
            choose(tc.rom, tc.emu)
            openManager()
            Session.launchItem(tc.rom, "p2")
            tryVerify(() => Session.running.some(r => r.item === tc.rom && r.state === "running"))
            const prepares = Input.mockPrepareCalls().length
            const asked = padsAskedSpy.count
            const request = Platform.mockManageRequest("p2", tc.manager, "play", { id: tc.rom.slice(4) })
            tryVerify(() => Platform.mockManageAnswers().length === 1, 2000, "answered")
            compare(answersTo(request), ["ok"])
            verify(!tc.shell.launching)
            compare([padsAskedSpy.count, Input.mockPrepareCalls().length], [asked, prepares])
        }

        // No such game in the Library: not-found, nothing starts.
        function test_a_manager_play_of_an_unknown_game_answers_not_found() {
            start()
            openManager()
            const decisions = tc.shell.playDecisions
            const request = Platform.mockManageRequest("p2", tc.manager, "play", { id: "f".repeat(32) })
            tryVerify(() => Platform.mockManageAnswers().length === 1, 2000, "answered")
            compare(answersTo(request), ["not-found"])
            compare(requestedSpy.count, 0)
            verify(!tc.shell.launching)
            compare(tc.shell.playDecisions, decisions, "no decision for a game the Library does not hold")
        }

        // A launch on its way: failed, and that launch goes on.
        function test_a_manager_play_while_launching_answers_failed() {
            start()
            choose(tc.rom, tc.emu)
            openManager()
            Input.mockPrepareDelayMs(800)               // the first launch is held in its pads step
            Library.launch(tc.rom)
            verify(tc.shell.launching)
            const request = askPlay(tc.rom)
            tryVerify(() => Platform.mockManageAnswers().length === 1, 2000, "answered")
            compare(answersTo(request), ["failed"])
            compare(requestedSpy.count, 1, "only the first launch")
            verify(tc.shell.launching, "the first launch goes on")
        }

        // A game that cannot start is answered with the reason as a code (ADR-048 A22, PlayWithState.blockedStatus): its
        // drive absent is "unavailable", no app for its system "no-app". Nothing starts and the shell shows no toast,
        // neither over the app nor once it is not in front: the app shows the sentence.
        function test_a_manager_play_of_a_blocked_game_answers_unavailable_with_no_toast() {
            start()
            const app = openManager()
            const shown = Notifications.shownCount
            const request = askPlay(tc.kart)
            tryVerify(() => Platform.mockManageAnswers().length === 1, 2000, "answered")
            compare(answersTo(request), ["unavailable"])
            compare(requestedSpy.count, 0)
            sendHome(app)
            wait(200)
            compare(Notifications.shownCount, shown, "no toast, in front or not")
            compare(toastTexts(), [])
        }

        function test_a_manager_play_of_a_system_no_app_plays_answers_no_app_with_no_toast() {
            start()
            removeEmulators()
            const app = openManager()
            const shown = Notifications.shownCount
            const request = askPlay(tc.rom)
            tryVerify(() => Platform.mockManageAnswers().length === 1, 2000, "answered")
            compare(answersTo(request), ["no-app"])
            compare(requestedSpy.count, 0)
            compare(find("managePlayPicker"), null, "no picker")
            sendHome(app)
            wait(200)
            compare(Notifications.shownCount, shown, "no toast")
            compare(toastTexts(), [])
        }

        // Another profile's request is neither started nor answered (the service ends it), and so is one that comes while
        // nobody is signed in.
        function test_another_profiles_manager_play_is_neither_started_nor_answered() {
            start()
            choose(tc.rom, tc.emu)
            openManager()
            const decisions = tc.shell.playDecisions
            askPlay(tc.rom, "p1")
            wait(100)
            compare(Platform.mockManageAnswers().length, 0, "not answered")
            compare(requestedSpy.count, 0, "not started")
            compare(tc.shell.playDecisions, decisions)

            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            askPlay(tc.rom)
            wait(100)
            compare(Platform.mockManageAnswers().length, 0, "a signed-out shell answers nothing (the service closes it)")
            compare(requestedSpy.count, 0)
            compare(tc.shell.playDecisions, decisions)
        }

        // The game page's Play and a manager's Play take the one decision (Shell.playGame): each counts once.
        function test_the_game_page_and_a_manager_play_share_one_decision() {
            start()
            choose(tc.rom, tc.emu)
            openGame(tc.rom)
            tryVerify(() => playWithLine() === "Plays with Mednafen, chosen for this game.")
            const decisions = tc.shell.playDecisions
            keyClick(Qt.Key_Return)
            tryCompare(itemSpy, "count", 1)
            compare(tc.shell.playDecisions, decisions + 1, "the game page's Play")
            tc.shell.endLaunch(true)
            Session.mockReset()
            itemSpy.clear()
            openManager()
            askPlay(tc.rom)
            tryCompare(itemSpy, "count", 1)
            compare(tc.shell.playDecisions, decisions + 2, "a manager's Play")
        }

        // ---- A ROM from Home, the Games grid and the Options menu (RUY-1703): Shell.acceptItem ----

        readonly property string second: "rom:" + "5".repeat(32)      // Second Quest, psx: another ROM of the same emulators

        function menu() { return find("optionsMenu") }
        function menuIds() { return menu().rows.map(r => r.id) }
        function picker() { return find("managePlayPicker") }
        function addSecond() {
            Library.mockAddRom(tc.second, "Second Quest", "psx", "5".repeat(40))
            tryVerify(() => Library.item(tc.second).id === tc.second)
        }

        // The focus on `item`'s card of Home's first row.
        function toHomeCard(item) {
            const column = find("homeColumn")
            verify(column.select(item), "it is on Home")
            column.forceActiveFocus()
            tryCompare(column, "currentId", item)
            tryVerify(() => column.activeFocus)
        }
        // The focus on what the player presses to play `item` from `from`; returns what must get it back.
        function goTo(from, item) {
            if (from === "grid") {
                tc.shell.openSection("games")
                tryCompare(tc.shell, "currentPage", "games")
                const grid = find("gamesGrid")
                tryVerify(() => grid.count > 0)
                grid.forceActiveFocus()
                grid.currentIndex = grid.ids.indexOf(item)
                verify(grid.currentIndex >= 0)
                return grid
            }
            toHomeCard(item)
            if (from === "card")
                return find("homeColumn")
            if (from === "menu") {
                keyClick(Qt.Key_Menu)
                tryVerify(() => menu().shown && menu().activeFocus, 2000, "the Options menu")
                compare(menuIds()[0], "play", "Play is its first row")
                return find("homeColumn")
            }
            keyClick(Qt.Key_Up)                 // the row's title
            keyClick(Qt.Key_Up)
            const play = find("homePlay")
            tryVerify(() => play.activeFocus, 2000, "the hero's Play")
            return play
        }
        function everywhere() {
            return [{ tag: "card of Home", from: "card" }, { tag: "hero", from: "hero" },
                    { tag: "Games grid", from: "grid" }, { tag: "Options menu", from: "menu" }]
        }

        // A stored choice: the game starts with its app, through the one Play decision, once.
        function test_accept_starts_a_rom_data() { return everywhere() }
        function test_accept_starts_a_rom(data) {
            start()
            choose(tc.rom, tc.emu)
            goTo(data.from, tc.rom)
            const decisions = tc.shell.playDecisions
            keyClick(Qt.Key_Return)
            tryCompare(itemSpy, "count", 1)
            compare([itemSpy.signalArguments[0][0], itemSpy.signalArguments[0][2]], [tc.rom, "ok"])
            compare(Input.mockPrepareCalls().slice(-1)[0].appId, tc.emu, "the chosen app")
            compare(tc.shell.playDecisions, decisions + 1, "the one Play decision")
            compare(requestedSpy.count, 1)
            verify(tc.shell.currentPage !== "appDetail", "no game page")
            compare(picker(), null, "no picker for a stored choice")
            tryCompare(find("managePlay"), "busy", false)
        }

        // Nothing chosen: the picker, over the place it was asked from. Back starts nothing and gives the focus back; a choice
        // starts the game.
        function test_accept_on_a_rom_with_nothing_chosen_opens_the_picker_data() { return everywhere() }
        function test_accept_on_a_rom_with_nothing_chosen_opens_the_picker(data) {
            start()
            const back = goTo(data.from, tc.rom)
            keyClick(Qt.Key_Return)
            tryVerify(() => picker() && picker().shown && picker().activeFocus, 2000, "the picker opens")
            compare([picker().gameTitle, picker().rows.join()], ["Ashen Odyssey", [tc.duck, tc.emu].join()])
            compare(requestedSpy.count, 0, "nothing starts before a choice")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !picker().shown && back.activeFocus, 2000, "Back gives the focus back")
            tryCompare(find("managePlay"), "busy", false)
            compare([requestedSpy.count, setSpy.count], [0, 0])

            goTo(data.from, tc.rom)
            keyClick(Qt.Key_Return)
            tryVerify(() => picker().shown && picker().activeFocus, 2000, "again")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            tryCompare(itemSpy, "count", 1)
            compare([itemSpy.signalArguments[0][0], itemSpy.signalArguments[0][2], Input.mockPrepareCalls().slice(-1)[0].appId],
                    [tc.rom, "ok", tc.emu])
            tryCompare(find("managePlay"), "busy", false)
        }

        // Its drive is absent: the reason, nothing starts, the player stays where he is.
        function test_accept_on_a_rom_whose_drive_is_absent_says_why_data() { return everywhere() }
        function test_accept_on_a_rom_whose_drive_is_absent_says_why(data) {
            start()
            choose(tc.kart, tc.emu)
            const back = goTo(data.from, tc.kart)
            if (data.from === "hero")
                verify(find("homePlay").dimmed, "dimmed, as on its game page (RUY-2075)")
            keyClick(Qt.Key_Return)
            const title = Library.item(tc.kart).title + " could not start"
            tryVerify(() => toastTexts().includes(title), 2000, toastTexts().join("|"))
            compare(toastDetail(title), "Connect this game's drive.")
            compare(requestedSpy.count, 0)
            verify(tc.shell.currentPage !== "appDetail")
            verify(back.activeFocus)
            tryCompare(find("managePlay"), "busy", false)
        }

        // No app plays it: its game page, which says so.
        function test_accept_on_a_rom_no_app_plays_opens_its_page_data() { return everywhere() }
        function test_accept_on_a_rom_no_app_plays_opens_its_page(data) {
            start()
            removeEmulators()
            tryVerify(() => Library.item("flatpak:" + tc.emu).id === undefined)
            goTo(data.from, tc.rom)
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "appDetail")
            compare(tc.shell.currentParams.id, tc.rom)
            tryVerify(() => playWithLine() === tc.noneLine, 2000, playWithLine())
            compare([requestedSpy.count, toastTexts().length], [0, 0])
            tryCompare(find("managePlay"), "busy", false)
        }

        // Accept pressed twice before Play with has answered, and another game's Accept meanwhile: the first one starts, once.
        function test_quick_presses_start_one_rom_once() {
            start()
            addSecond()
            choose(tc.rom, tc.emu)
            choose(tc.second, tc.duck)
            tc.shell.acceptItem(tc.rom)
            verify(find("managePlay").busy)
            tc.shell.acceptItem(tc.rom)
            tc.shell.acceptItem(tc.second)
            tc.shell.acceptItem("flatpak:org.example.Racer")
            compare(requestedSpy.count, 0, "none has started yet")
            tryCompare(itemSpy, "count", 1)
            wait(50)
            compare([itemSpy.count, itemSpy.signalArguments[0][0], requestedSpy.count, launchedSpy.count], [1, tc.rom, 1, 0])
        }

        // The choice for a game is on its way to Library1 when the player goes back and asks for another one: that choice starts
        // neither the one nor the other.
        function test_a_choice_in_progress_starts_no_other_rom() {
            start()
            addSecond()
            goTo("card", tc.rom)
            keyClick(Qt.Key_Return)
            tryVerify(() => picker() && picker().shown && picker().activeFocus, 2000)
            Library.mockPlayWithSetDelayMs(150)
            keyClick(Qt.Key_Return)                     // DuckStation for Ashen Odyssey: stored late
            verify(picker().busy)
            keyClick(Qt.Key_Escape)
            tryCompare(find("managePlay"), "busy", false)
            tc.shell.acceptItem(tc.second)
            tryVerify(() => picker().shown && picker().gameTitle === "Second Quest", 2000, "the other one's picker")
            verify(!picker().busy, "the store under way is not its")
            tryCompare(setSpy, "count", 1)
            wait(50)
            verify(picker().shown, "the first one's choice does not close it")
            compare(requestedSpy.count, 0, "and starts nothing")
            keyClick(Qt.Key_Escape)
        }

        // The answer comes when the shell is not what the player sees any more: dropped.
        function test_a_rom_asked_before_the_hub_opened_or_the_profile_left_does_not_start_data() {
            return [{ tag: "the Hub" }, { tag: "a lock" }, { tag: "a switch" }]
        }
        function test_a_rom_asked_before_the_hub_opened_or_the_profile_left_does_not_start(data) {
            start()
            choose(tc.rom, tc.emu)
            // The mock answers in the order it was asked: the profile leaves before Play with's answer comes.
            if (data.tag === "a lock")
                Profiles.lock()
            else if (data.tag === "a switch")
                Profiles.switchTo("p3")
            tc.shell.acceptItem(tc.rom)
            verify(find("managePlay").busy)
            if (data.tag === "the Hub")
                find("systemPanel").open = true
            tryCompare(find("managePlay"), "busy", false)
            wait(100)
            compare(requestedSpy.count, 0, "nothing starts")
            compare(toastTexts().join("|"), "")
            compare(picker(), null, "no picker")
        }

        // The player went to another page before Play with answered: nothing opens and nothing starts there (RUY-1703).
        function test_a_rom_asked_before_the_player_left_the_page_does_nothing_data() {
            return [{ tag: "no app", item: tc.rom, app: "", noApp: true }, { tag: "nothing chosen", item: tc.rom, app: "" },
                    { tag: "a stored choice", item: tc.rom, app: tc.emu }]
        }
        function test_a_rom_asked_before_the_player_left_the_page_does_nothing(data) {
            start()
            if (data.noApp) {
                removeEmulators()
                tryVerify(() => Library.item("flatpak:" + tc.emu).id === undefined)
            }
            if (data.app !== "")
                choose(data.item, data.app)
            goTo("card", data.item)
            tc.shell.acceptItem(data.item)          // no key: the mock would answer while it is handled
            verify(find("managePlay").busy)
            tc.shell.openSection("settings")
            tryCompare(find("managePlay"), "busy", false)
            wait(100)
            compare(tc.shell.pageStack.map(p => p.key).join(","), "settings", "no page over Settings")
            compare([requestedSpy.count, itemSpy.count], [0, 0], "no game from Settings")
            compare(picker(), null, "no picker")
            verify(!tc.shell.launching)
        }

        // Another card of the same page is not another place: the game the player asked for starts.
        function test_moving_the_focus_while_play_with_is_read_still_starts_the_rom() {
            start()
            choose(tc.rom, tc.emu)
            const column = goTo("card", tc.rom)
            tc.shell.acceptItem(tc.rom)
            verify(find("managePlay").busy)
            verify(column.select("flatpak:" + tc.duck))
            verify(column.currentId !== tc.rom && find("managePlay").busy)
            tryCompare(itemSpy, "count", 1)
            compare([itemSpy.signalArguments[0][0], itemSpy.signalArguments[0][2]], [tc.rom, "ok"])
        }

        // A launch that ends with no app leaves a game that runs in front, and the Hub open over it.
        function test_no_app_leaves_the_game_in_front_and_the_hub_alone_data() {
            return [{ tag: "the Hub", hub: true }, { tag: "the game", hub: false }]
        }
        function test_no_app_leaves_the_game_in_front_and_the_hub_alone(data) {
            start()
            // Another emulator than Cosmic Kart's: with its own running, the launch would end as busy (RUY-2352).
            choose(tc.rom, tc.duck)
            const app = playToWindow(tc.rom, tc.duck)
            Input.mockPrepareDelayMs(300)
            Library.launch(tc.kart)
            verify(tc.shell.launching)
            if (data.hub)
                find("systemPanel").open = true
            tryCompare(itemSpy, "count", 2)
            compare(itemSpy.signalArguments[1][2], "no-app")
            tryVerify(() => !tc.shell.launching, 2000)
            wait(100)
            compare(find("systemPanel").open, data.hub)
            compare(tc.shell.focusedApp, app, "the game is still the one in front")
            verify(tc.shell.appOpen)
            compare(tc.shell.pageStack.length, 0, "no page")
            compare(toastTexts(), [])
        }

        // The picker was the profile's that left.
        function test_a_lock_closes_the_picker_of_a_card() {
            start()
            goTo("card", tc.rom)
            keyClick(Qt.Key_Return)
            tryVerify(() => picker() && picker().shown, 2000)
            Profiles.lock()
            tryVerify(() => !picker().shown, 2000, "it closes")
            tryCompare(find("managePlay"), "busy", false)
            tryVerify(() => find("profileList").activeFocus, 2000, "the profile picker has the keys")
        }

        function hintWords() { return tc.shell.hintList.map(h => h.text).join(",") }

        function chooseRow(id) {
            for (let i = 0; i < 8 && menu().currentId !== id; ++i)
                keyClick(Qt.Key_Down)
            compare(menu().currentId, id)
            keyClick(Qt.Key_Return)
        }

        // A ROM's menu has Play and the rows of the player's Home, like any game's, and they are about the ROM (RUY-1882).
        function test_the_home_rows_of_a_roms_menu() {
            start()
            choose(tc.rom, tc.emu)
            goTo("menu", tc.rom)
            compare(menuIds(), ["play", "details", "gameOptions", "activity", "pin", "hide"])
            chooseRow("pin")
            tryVerify(() => Library.pinnedIds.includes(tc.rom), 2000, "pinned")
            tryVerify(() => find("homeColumn").activeFocus && !menu().visible, 2000)
            keyClick(Qt.Key_Menu)
            tryVerify(() => menu().shown && menu().activeFocus, 2000)
            compare(menuIds().slice(-2), ["unpin", "hide"])
            chooseRow("hide")
            tryVerify(() => Library.hiddenItemIds.includes(tc.rom), 2000, "hidden")
            tryVerify(() => find("homeColumn").rows.every(r => !r.ids.includes(tc.rom)), 2000, "Home does not show it")
            compare(tc.shell.gameRows(tc.rom).map(r => r.id), ["play", "details", "gameOptions", "activity", "show"])
            compare(itemSpy.count, 0, "nothing was started")
        }

        // Its window has not come: there is no Resume, and Close asks nothing, so Details is first (04 §5.7).
        function test_close_is_not_first_for_a_rom_without_a_window() {
            start()
            choose(tc.rom, tc.emu)
            Library.launch(tc.rom)
            tryVerify(() => tc.shell.itemRunState(tc.rom) === "running", 5000)
            compare(tc.shell.gameRows(tc.rom).map(r => r.id), ["details", "close", "gameOptions", "activity", "pin", "hide"])
        }

        // Only the ROM being played runs: its card, the hero, its menu and the Hub; not another ROM the same emulator plays, not
        // the emulator. Accept brings its window back, whatever Play with names by now.
        function test_only_the_rom_being_played_runs() {
            start()
            addSecond()
            choose(tc.rom, tc.emu)
            choose(tc.second, tc.emu)
            const emulator = "flatpak:" + tc.emu
            goTo("card", tc.rom)
            compare(hintWords(), "Open,Options,Sections")
            const app = playToWindow(tc.rom)
            compare([tc.shell.quickMenuApp.title, tc.shell.quickMenuApp.appId], ["Ashen Odyssey", tc.emu])
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemActions").activeFocus, 2000, "the Hub opens")
            compare(HubKeys.frontName(tc), "Ashen Odyssey", "the Hub names the game")
            find("systemPanel").open = false
            tryVerify(() => app.activeFocus, 2000)
            sendHome(app)

            compare([tc.rom, tc.second, tc.kart, emulator].map(i => tc.shell.itemRunState(i)), ["running", "", "", ""])
            const column = find("homeColumn")
            tryVerify(() => column.activeFocus && column.currentId === tc.rom, 2000, "Home is on its card")
            tryVerify(() => find("homeCard_" + column.currentRowId + "_" + tc.rom)?.running === true, 2000, "the pill")
            compare(find("homePlay").text, "Resume")
            compare(hintWords(), "Resume,Options,Sections")
            compare(tc.shell.gameRows(tc.rom).map(r => r.id), ["resume", "close", "details", "gameOptions", "activity", "pin", "hide"])
            compare([tc.second, emulator].map(i => tc.shell.gameRows(i)[0].id), ["play", "play"])
            compare(tc.shell.hubApps.filter(a => !a.front).map(o => o.title), ["Ashen Odyssey"], "the Hub's rows")

            tc.shell.openSection("games")
            const grid = find("gamesGrid")
            tryVerify(() => grid && grid.count > 0)
            grid.forceActiveFocus()
            for (const id of [tc.second, tc.rom]) {
                grid.currentIndex = grid.ids.indexOf(id)
                tryVerify(() => grid.currentItem && grid.currentItem.itemId === id)
                compare(grid.currentItem.running, id === tc.rom, id)
            }
            tryVerify(() => hintWords().startsWith("Resume,"), 2000, hintWords())
            choose(tc.rom, tc.duck)                 // the next Play is DuckStation's; this one is Mednafen's
            const launches = itemSpy.count
            keyClick(Qt.Key_Return)
            tryVerify(() => app.activeFocus, 2000, "its window comes back")
            wait(50)
            compare(itemSpy.count, launches, "nothing new started")
            compare(Session.running.length, 1)
        }

        // The emulator is busy with a ROM: its own card does not bring that game back as if it were the emulator.
        function test_the_emulators_card_says_it_is_busy_while_it_plays_a_rom() {
            start()
            choose(tc.rom, tc.emu)
            const app = playToWindow(tc.rom)
            sendHome(app)
            tc.shell.acceptItem("flatpak:" + tc.emu)
            tryVerify(() => toastTexts().includes(tc.otherGameToast), 2000, toastTexts().join("|"))
            compare(toastDetail(tc.otherGameToast), "Close Ashen Odyssey first.")
            wait(50)
            verify(!app.activeFocus)
            verify(!tc.shell.launching)

            // While that game closes, the emulator is closing too.
            Session.mockStopDelay(60000)
            const run = Session.running.find(r => r.item === tc.rom)
            tc.shell.startClose(run.instance, tc.emu, "Ashen Odyssey", "")
            tryVerify(() => tc.shell.closingAppIds.includes(tc.emu), 2000)
            tc.shell.endClose()
            tc.shell.acceptItem("flatpak:" + tc.emu)
            tryVerify(() => toastTexts().includes("Mednafen is closing"), 2000, toastTexts().join("|"))
        }

        // A game the Library does not list any more has no name to give.
        function test_a_busy_emulator_with_an_unknown_game_names_none() {
            start()
            choose(tc.rom, tc.emu)
            sendHome(playToWindow(tc.rom))
            Library.mockRemoveItem(tc.rom)
            tryVerify(() => Library.item(tc.rom).id === undefined)
            tc.shell.acceptItem("flatpak:" + tc.emu)
            tryVerify(() => toastTexts().includes(tc.otherGameToast), 2000, toastTexts().join("|"))
            compare(toastDetail(tc.otherGameToast), "It is playing another game. Close it first.")
        }

        // The emulator opened by itself plays nothing: a ROM's Accept says so, and claims no other game.
        function test_an_emulator_open_by_itself_is_already_open() {
            start()
            choose(tc.rom, tc.emu)
            Session.launch(tc.emu, "p2")
            tryVerify(() => Session.running.some(r => r.appId === tc.emu && r.state === "running"))
            tc.shell.acceptItem(tc.rom)
            tryVerify(() => toastTexts().includes("Mednafen is already open"), 3000, toastTexts().join("|"))
            compare(toastDetail("Mednafen is already open"), "Close it first.")
            verify(!tc.shell.launching)
        }

        // A .play port made for the ROM, chosen for it (RUY-2095), is that game: both cards run, resume and close it. The
        // other region's ROM of the same port does not run.
        function test_a_port_that_plays_its_rom_runs_on_both_cards() {
            const app = playPort()
            compare([tc.europe, tc.portItem, tc.usa].map(i => tc.shell.itemRunState(i)), ["running", "running", ""])
            compare(tc.shell.gameRows(tc.portItem).slice(0, 2).map(r => r.id), ["resume", "close"])
            openGame(tc.portItem)
            compare(find("detailPrimary").text, "Resume")
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("page_appDetail") === null, 3000)

            // From the port's own card on Home: the window comes back, and Home comes back to that card.
            toHomeCard(tc.portItem)
            compare(tc.shell.heroRunning, true)
            keyClick(Qt.Key_Return)
            tryVerify(() => app.activeFocus, 2000, "Accept resumes it")
            compare(toastTexts(), [])
            compare(tc.shell.quickMenuApp.title, "Lanternfall", "the Hub names the ROM")
            compare(itemSpy.count, 1, "Session1 is not asked again")
            sendHome(app)
            tryVerify(() => find("homeColumn").activeFocus, 2000)
            compare(find("homeColumn").currentId, tc.portItem)

            // The other region's copy: the port is busy with this one.
            choose(tc.usa, tc.port)
            tc.shell.acceptItem(tc.usa)
            tryVerify(() => toastTexts().includes("Lanternfall DX is busy"), 3000, toastTexts().join("|"))
            compare(toastDetail("Lanternfall DX is busy"), "Close Lanternfall first.")

            tc.shell.runOption("home", tc.portItem, "close")
            tryVerify(() => Session.running.length === 0, 3000)
            compare([tc.europe, tc.portItem].map(i => tc.shell.itemRunState(i)), ["", ""])
        }

        // The reverse: the port started from its own card names no ROM, so its ROM's Accept says it is open already.
        function test_a_port_started_by_itself_is_already_open_for_its_rom() {
            start()
            Library.resetMockForTests("romports")
            tryVerify(() => Library.item(tc.europe).id === tc.europe)
            choose(tc.europe, tc.port)
            Session.launch(tc.port, "p2")
            tryVerify(() => Session.running.some(r => r.appId === tc.port && r.state === "running"))
            compare([tc.europe, tc.portItem].map(i => tc.shell.itemRunState(i)), ["", "running"])
            tc.shell.acceptItem(tc.europe)
            tryVerify(() => toastTexts().includes("Lanternfall DX is already open"), 3000, toastTexts().join("|"))
        }

        // A game that runs comes back while another ROM's Play with is still read (Library1 may hang); no other starts.
        function test_a_running_game_resumes_while_play_with_is_read() {
            start()
            choose(tc.rom, tc.emu)
            const app = playToWindow(tc.rom)
            sendHome(app)
            addSecond()                 // not the kart: its drive is absent, so its Play with is never read (RUY-2075)
            tc.shell.acceptItem(tc.second)
            verify(find("managePlay").busy)
            tc.shell.acceptItem("flatpak:org.example.Racer")
            verify(!tc.shell.launching, "no other game starts")
            tc.shell.acceptItem(tc.rom)
            tryVerify(() => app.activeFocus, 2000)
            tryVerify(() => !find("managePlay").busy, 2000)
            compare(itemSpy.count, 1)
            verify(app.activeFocus, "the read that ended under the game does nothing")
        }

        // Close of its menu ends that game, under its own name; the card says Closing until it has gone.
        function test_close_ends_the_rom() {
            start()
            choose(tc.rom, tc.emu)
            sendHome(playToWindow(tc.rom))
            Session.mockStopDelay(300)
            keyClick(Qt.Key_Menu)
            tryVerify(() => menu().shown && menu().activeFocus)
            compare(menuIds().slice(0, 2), ["resume", "close"])
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("launchSplash").shown && find("launchSplash").closing, 2000, "the closing screen")
            compare(find("launchSplash").title, "Ashen Odyssey")
            compare(["rom", "kart"].map(k => tc.shell.itemRunState(tc[k])), ["closing", ""])
            compare(tc.shell.itemRunState("flatpak:" + tc.emu), "")
            tryVerify(() => Session.running.length === 0, 2000)
            tryCompare(find("launchSplash"), "shown", false)
            compare(tc.shell.itemRunState(tc.rom), "")
        }

        function test_a_rom_that_crashes_is_named() {
            start()
            choose(tc.rom, tc.emu)
            playToWindow(tc.rom)
            Session.appExited(Session.running[0].instance, tc.emu, 139, "crashed")
            tryVerify(() => toastTexts().includes("Ashen Odyssey crashed"), 2000, toastTexts().join("|"))
        }

        // Its game page: Resume and Close while it runs, Closing while it stops, Play again after.
        function test_the_game_page_of_a_running_rom_resumes_and_closes_it() {
            start()
            choose(tc.rom, tc.emu)
            const app = playToWindow(tc.rom)
            sendHome(app)
            openGame(tc.kart)
            compare(find("detailPrimary").text, "Play", "another ROM of the emulator")
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("page_appDetail") === null, 3000, "the page is gone")
            openGame(tc.rom)
            compare(find("detailPrimary").text, "Resume")
            verify(find("detail_close"), "and Close")
            keyClick(Qt.Key_Return)
            tryVerify(() => app.activeFocus, 2000)
            sendHome(app)
            tryVerify(() => find("page_appDetail") === null, 3000, "the page is gone")
            openGame(tc.rom)
            Session.mockStopDelay(300)
            tc.shell.runOption("page", tc.rom, "close")
            tryCompare(find("detailPrimary"), "text", "Closing…")
            verify(find("detailPrimary").dimmed, "nothing to press while it closes")
            tryVerify(() => Session.running.length === 0, 2000)
            tryCompare(find("detailPrimary"), "text", "Play")
        }

        // "Your activity" of a ROM is the ROM's, also while its emulator runs it.
        function test_the_activity_of_a_running_rom_is_its_own() {
            start()
            choose(tc.rom, tc.emu)
            sendHome(playToWindow(tc.rom))
            tc.shell.runOption("home", tc.rom, "activity")
            tryCompare(tc.shell, "currentPage", "activityGame")
            compare(tc.shell.currentParams.appId, tc.rom)
        }

        // One game of a Flatpak and a ROM (RUY-137): Play goes by the installation it uses, not by the game's id, and
        // the game runs whichever of the two does.
        function test_a_game_with_a_rom_and_an_app_plays_the_one_it_uses() {
            start()
            const racer = "flatpak:org.example.Racer"
            choose(tc.rom, tc.emu)
            Library.linkInstallations(racer, tc.rom)
            tryVerify(() => Library.item(tc.rom).id === undefined, 2000, "one game")
            compare(InstallationText.romOf(Library.item(racer)), "", "it uses the Flatpak")
            Library.setPreferredInstallation(racer, tc.rom)
            tryVerify(() => InstallationText.romOf(Library.item(racer)) === tc.rom, 2000, "now the ROM")
            tc.shell.acceptItem(racer)
            tryCompare(itemSpy, "count", 1)
            compare([itemSpy.signalArguments[0][0], itemSpy.signalArguments[0][2]], [tc.rom, "ok"])
            tryVerify(() => tc.shell.itemRunState(racer) === "running", 2000)
            compare(tc.shell.itemRunState("flatpak:" + tc.emu), "")
        }

        // ---- Screenshots (dev.ps1 shots): a ROM's card at rest, its picker, running, its menu, the Hub (RUY-1703) ----

        function test_zz_rom_card_shots_data() { return test_zz_game_page_shots_data() }
        function test_zz_rom_card_shots(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            host.width = data.w
            host.height = data.h
            DeviceSettings.language = data.lang
            start()
            const shoot = state => {
                wait(700)                       // the glide, the art and the fades, as the other shots settle
                grabImage(tc.shell).save(shotsDir + "/romplay-card-" + state + "-" + data.tag + ".png")
            }
            toHomeCard(tc.rom)
            shoot("rest")
            keyClick(Qt.Key_Return)
            tryVerify(() => picker() && picker().shown && picker().activeFocus, 2000)
            shoot("picker")
            keyClick(Qt.Key_Escape)
            tryCompare(find("managePlay"), "busy", false)
            keyClick(Qt.Key_Menu)
            tryVerify(() => menu().shown)
            shoot("menu")
            keyClick(Qt.Key_Escape)
            choose(tc.rom, tc.emu)
            const app = playToWindow(tc.rom)
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemActions").activeFocus, 2000)
            shoot("hub")
            find("systemPanel").open = false
            tryVerify(() => app.activeFocus, 2000)
            sendHome(app)
            tryVerify(() => find("homeColumn").activeFocus, 2000)
            shoot("running")
            keyClick(Qt.Key_Menu)
            tryVerify(() => menu().shown)
            shoot("running-menu")
            keyClick(Qt.Key_Escape)
            tc.shell.openSection("games")
            tryVerify(() => find("gamesGrid") && find("gamesGrid").count > 0)
            find("gamesGrid").forceActiveFocus()
            shoot("running-games")
        }

        // A port that plays its ROM, and the toasts of an app that is in use (RUY-1703).
        function test_zz_port_and_busy_shots_data() { return test_zz_game_page_shots_data() }
        function test_zz_port_and_busy_shots(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            host.width = data.w
            host.height = data.h
            DeviceSettings.language = data.lang
            const shoot = state => {
                wait(700)
                grabImage(tc.shell).save(shotsDir + "/romplay-port-" + state + "-" + data.tag + ".png")
            }
            playPort()
            toHomeCard(tc.portItem)
            shoot("running")
            choose(tc.usa, tc.port)
            tc.shell.acceptItem(tc.usa)
            tryVerify(() => Notifications.model.count === 1, 3000)
            shoot("busy")
            Notifications.dismiss(Notifications.model.get(0).toastId)
            tc.shell.runOption("home", tc.portItem, "close")
            tryVerify(() => Session.running.length === 0 && !find("launchSplash").shown, 3000)
            Session.launch(tc.port, "p2")
            tryVerify(() => Session.running.some(r => r.state === "running"))
            tc.shell.acceptItem(tc.europe)
            tryVerify(() => Notifications.model.count === 1, 3000)
            shoot("already-open")
        }

        // ---- Screenshots (dev.ps1 shots): the game page's Play with states, EN and TR at 1080p and 720p ----

        function test_zz_game_page_shots_data() {
            return [{ tag: "en-1080", lang: "en", w: 1920, h: 1080 }, { tag: "en-720", lang: "en", w: 1280, h: 720 },
                    { tag: "tr-1080", lang: "tr", w: 1920, h: 1080 }, { tag: "tr-720", lang: "tr", w: 1280, h: 720 }]
        }
        function test_zz_game_page_shots(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            host.width = data.w
            host.height = data.h
            DeviceSettings.language = data.lang
            start()
            const shoot = (item, state, line) => {
                openGame(item)
                tryVerify(() => playWithLine() === line, 2000, state + ": " + playWithLine())
                tryCompare(find("pageSlot_appDetail"), "settled", true)
                wait(500)                       // the focus glide and the art, as the other shots settle
                grabImage(tc.shell).save(shotsDir + "/romplay-page-" + state + "-" + data.tag + ".png")
                keyClick(Qt.Key_Escape)
                tryVerify(() => find("page_appDetail") === null, 3000, "the page is gone")
            }
            const tr = data.lang === "tr"
            shoot(tc.rom, "choose", tr ? "Bu oyunu oynatacak uygulamayı seçin." : tc.chooseLine)
            shoot(tc.kart, "absent-drive", tr ? "Oyunun sürücüsünü takın." : "Connect this game's drive.")
            store("system:psx", tc.emu)
            shoot(tc.rom, "default", tr ? "Mednafen ile oynanır; PlayStation oyunları için varsayılan." : "Plays with Mednafen, the default for PlayStation games.")
            choose(tc.rom, tc.duck)
            shoot(tc.rom, "override", tr ? "DuckStation ile oynanır; bu oyun için seçildi." : "Plays with DuckStation, chosen for this game.")
            removeEmulators()
            shoot(tc.rom, "none", tr ? "Bu konsolda henüz PlayStation oyunlarını oynatan bir uygulama yok. Mağaza’dan bir tane kurabilirsiniz." : tc.noneLine)
        }

        // ---- Screenshots (dev.ps1 shots): a manager's Play with nothing chosen, the picker over the shell (RUY-1416) ----

        function test_zz_manage_picker_shots_data() {
            return [{ tag: "en-1080", lang: "en", w: 1920, h: 1080 }, { tag: "tr-1080", lang: "tr", w: 1920, h: 1080 }]
        }
        function test_zz_manage_picker_shots(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            host.width = data.w
            host.height = data.h
            DeviceSettings.language = data.lang
            start()
            openManager()
            askPlay(tc.rom)
            const host_ = find("managePlay")
            tryVerify(() => host_.picker !== null && host_.picker.shown && host_.picker.activeFocus, 2000)
            wait(600)                           // the picker's fade-in and the focus ring
            grabImage(tc.shell).save(shotsDir + "/romplay-manage-picker-" + data.tag + ".png")
        }

        // ---- A manager app's ChooseDefaultApp (RUY-1818, ADR-048 A17.5): the picker for a system, over the app ----

        function askDefault(system) {
            return Platform.mockManageRequest("p2", tc.manager, "choose-default-app", { system: system })
        }
        function defaultPicker() { return find("defaultAppPicker") }
        // The picker for `system` over the app, its focus in it; returns the request id.
        function openDefault(system) {
            const request = askDefault(system)
            tryVerify(() => find("romDoor").shown, 2000, "the picker shows over the app")
            tryVerify(() => defaultPicker().shown && defaultPicker().activeFocus, 2000, "with the focus")
            compare(answersTo(request), [], "no answer before the player's")
            return request
        }
        // The one answer to `request`, the picker gone and the app in front with the focus.
        function answeredWith(request, app, status) {
            tryVerify(() => answersTo(request).length > 0, 2000, "answered")
            compare(answersTo(request), [status])
            tryVerify(() => !find("romDoor").shown && !find("romDoor").visible, 2000, "the picker went")
            tryVerify(() => app.activeFocus, 2000, "the app has the focus again")
            compare(tc.shell.focusedApp, app)
            tryVerify(() => Platform.manageRequests.length === 0)
            compare(Platform.mockManageAnswers().length, 1, "one answer")
        }
        // What SetPlayWith was asked: [key, app, all] each.
        function stored() {
            const out = []
            for (let i = 0; i < setSpy.count; ++i)
                out.push([setSpy.signalArguments[i][0], setSpy.signalArguments[i][1], setSpy.signalArguments[i][2]])
            return out
        }

        // The stored default has the focus when the picker opens, whichever answer comes last.
        function test_the_default_app_picker_opens_on_the_stored_one_data() { return ordered([{ tag: "stored" }]) }
        function test_the_default_app_picker_opens_on_the_stored_one(data) {
            start()
            store("system:psx", tc.emu)
            openManager()
            Library.mockPlayWithDelayMs(data.ms)
            openDefault("psx")
            tryVerify(() => findChild(defaultPicker(), "playWithRow_" + tc.emu)?.activeFocus ?? false, 2000, "on the one in use")
        }

        // The system's apps, none stored: a row is stored as the system's default in the player's own layer, the app is
        // answered ok and stays in front, nothing starts. The picker opens with one read of each kind.
        function test_a_default_app_is_chosen_over_the_app_and_answered_ok() {
            failOnWarning(/Binding loop/)
            start()
            const app = openManager()
            GameData.mockReset()
            const request = openDefault("psx")
            const picker = defaultPicker()
            verify(!Session.running.some(r => r.frozen === true), "the app is not frozen")
            compare(tc.shell.focusedApp, app, "the app stays the one in front")
            compare(findChild(picker, "playWithTitle").text, "Play with")
            compare(findChild(picker, "playWithGame").text, "Default app for PlayStation games", "the system, and no game")
            compare(findChild(picker, "playWithAskedBy").text, "Asked by DuckStation.")
            compare(picker.rows, [tc.duck, tc.emu])
            compare(findChild(picker, "playWithRow_" + tc.emu).detail, "Emulator")
            compare([answersFor("system:psx"), listedSpy.count], [1, 1], "PlayWith and PlayWithCandidates once each")
            compare(GameData.mockCalls().filter(c => c.op === "systems").length, 1, "the systems' names once")
            tryVerify(() => findChild(picker, "playWithRow_" + tc.duck).activeFocus)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            answeredWith(request, app, "ok")
            compare(stored(), [["system:psx", tc.emu, false]])
            compare(requestedSpy.count, 0, "nothing starts")

            // Asked again: the stored one is marked; accepting it stores nothing and is a choice all the same.
            Platform.mockReset()
            const again = openDefault("psx")
            compare(defaultPicker().rows, [tc.duck, tc.emu], "by name: a system has no default to follow")
            tryVerify(() => findChild(defaultPicker(), "playWithRow_" + tc.emu).activeFocus, 2000, "on the one in use")
            verify(findChild(defaultPicker(), "playWithRow_" + tc.emu).current)
            keyClick(Qt.Key_Return)
            answeredWith(again, app, "ok")
            compare(setSpy.count, 1, "nothing stored again")
        }

        // The toggle: with nothing stored it names the layer of the choice, with a choice stored it moves it.
        function test_a_default_app_for_all_profiles() {
            start()
            const app = openManager()
            const request = openDefault("psx")
            const toggle = findChild(defaultPicker(), "playWithAllProfiles")
            verify(toggle, "the toggle is there")
            for (let i = 0; i < 6 && !toggle.activeFocus; ++i)
                keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            tryVerify(() => toggle.checked)
            for (let i = 0; i < 6 && !findChild(defaultPicker(), "playWithRow_" + tc.duck).activeFocus; ++i)
                keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Return)
            answeredWith(request, app, "ok")
            compare(stored(), [["system:psx", tc.duck, true]])

            Platform.mockReset()
            const again = openDefault("psx")
            const now = findChild(defaultPicker(), "playWithAllProfiles")
            tryVerify(() => now.checked, 2000, "all profiles' choice")
            for (let i = 0; i < 6 && !now.activeFocus; ++i)
                keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            tryCompare(setSpy, "count", 3)
            compare(stored().slice(1), [["system:psx", tc.duck, false], ["system:psx", "", true]])
            verify(defaultPicker().shown, "the picker stays")
            keyClick(Qt.Key_Escape)
            answeredWith(again, app, "cancelled")
        }

        function test_back_from_a_default_app_picker_is_cancelled_and_stores_nothing() {
            start()
            const app = openManager()
            const request = openDefault("psx")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Escape)
            answeredWith(request, app, "cancelled")
            compare(setSpy.count, 0)
        }

        // Back while the choice is on its way: the app reads DefaultApp after the answer, so the answer waits for the store.
        function test_back_during_the_store_is_answered_with_its_outcome() {
            start()
            const app = openManager()
            const request = openDefault("psx")
            Library.mockPlayWithSetDelayMs(400)
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !defaultPicker().shown)
            compare(setSpy.count, 0, "still on its way")
            compare(answersTo(request), [], "no answer yet")
            answeredWith(request, app, "ok")
            compare(stored(), [["system:psx", tc.duck, false]])
        }

        // A refused store: the picker stays with its caption; the player goes back and the app hears failed. A second try
        // that is stored is ok.
        function test_a_default_app_that_cannot_be_stored_data() {
            return [{ tag: "back", again: false, status: "failed" }, { tag: "again", again: true, status: "ok" }]
        }
        function test_a_default_app_that_cannot_be_stored(data) {
            start()
            const app = openManager()
            const request = openDefault("psx")
            Library.mockFailRunnerCalls(["setplaywith"])
            keyClick(Qt.Key_Return)
            const caption = findChild(defaultPicker(), "playWithError")
            tryVerify(() => caption.visible, 2000, "the refusal is said")
            compare(caption.text, "The choice could not be saved. Try again.")
            verify(defaultPicker().shown)
            compare(answersTo(request), [], "the player is still choosing")
            Library.mockFailRunnerCalls([])
            tryVerify(() => !defaultPicker().busy)
            keyClick(data.again ? Qt.Key_Return : Qt.Key_Escape)
            answeredWith(request, app, data.status)
        }

        // Library1 does not answer: failed at once, and no picker is ever shown.
        function test_a_default_app_is_failed_when_the_library_does_not_answer() {
            start()
            const app = openManager()
            Library.mockFailRunnerCalls(["playwith"])
            const request = askDefault("psx")
            answeredWith(request, app, "failed")
            verify(!defaultPicker().shown)
            compare(setSpy.count, 0)
        }

        // No app plays the system: the picker says so over the Store row, which has the focus; no toggle. The Store row
        // opens the Store's apps for the system with the shell in front, and the app hears cancelled.
        function test_a_system_no_app_plays_says_none_installed_and_leads_to_the_store() {
            start()
            removeEmulators()
            const app = openManager()
            const request = openDefault("psx")
            const picker = defaultPicker()
            const none = findChild(picker, "playWithNone")
            verify(none.visible)
            compare([none.label, none.detail], ["None installed", "No app here plays PlayStation games"])
            compare(findChild(picker, "playWithGame").text, "Default app for PlayStation games")
            verify(!findChild(picker, "playWithAllProfiles").visible)
            const store = findChild(picker, "playWithStore")
            tryVerify(() => store.activeFocus, 2000, "the Store row has the focus")
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Down)
            verify(store.activeFocus, "the only row to be on")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "storeSystem")
            tryVerify(() => answersTo(request).length > 0)
            compare(answersTo(request), ["cancelled"])
            compare(tc.shell.focusedApp, null, "the shell is in front")
            verify(!app.activeFocus)
            compare(setSpy.count, 0)
        }

        // Guide opens the Hub over the picker: held, no answer; it comes back with the Hub gone.
        function test_a_default_app_picker_is_held_under_the_hub() {
            start()
            const app = openManager()
            const request = openDefault("psx")
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemPanel").open, 2000, "Guide passes through")
            tryVerify(() => !defaultPicker().shown, 2000, "held")
            tryVerify(() => find("systemActions").activeFocus, 2000, "the Hub has the focus")
            compare(answersTo(request), [])
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("systemPanel").open)
            tryVerify(() => defaultPicker().shown && defaultPicker().activeFocus, 2000, "back over the app")
            keyClick(Qt.Key_Escape)
            answeredWith(request, app, "cancelled")
        }

        // ---- A store belongs to its request and its profile (RUY-1818 round 2) ----

        // The profile leaves while its store is on its way, and comes back before or after the answer that then never
        // counts: the next request has a live picker, and only the player's own choice there is answered.
        function test_a_profile_that_leaves_during_the_store_leaves_a_live_picker_data() {
            return [{ tag: "lock", to: "", late: false }, { tag: "switch", to: "p1", late: false },
                    { tag: "back before the answer", to: "", late: true }]
        }
        function test_a_profile_that_leaves_during_the_store_leaves_a_live_picker(data) {
            start()
            const app = openManager()
            const first = openDefault("psx")
            Library.mockPlayWithSetDelayMs(data.late ? 600 : 100)
            keyClick(Qt.Key_Return)
            verify(defaultPicker().busy)
            if (data.to === "")
                Profiles.lock()
            else
                Profiles.switchTo(data.to, "1234")
            tryCompare(Profiles, "activeProfile", data.to)
            verify(!defaultPicker().busy, "a profile change ends the store")
            if (!data.late)
                wait(200)                       // the answer came to nobody
            Profiles.switchTo("p2")
            tryCompare(Profiles, "activeProfile", "p2")
            Library.mockPlayWithSetDelayMs(0)
            tc.shell.focusApp(app)
            tryVerify(() => app.activeFocus && tc.shell.romDoorFront(tc.manager), 2000, "in front again")
            const next = openDefault("psx")
            if (data.late)
                tryCompare(setSpy, "count", 1, 2000, "the old answer comes now")
            wait(50)
            compare(answersTo(next), [], "it says nothing to the new request")
            verify(defaultPicker().shown && !defaultPicker().busy)
            for (let i = 0; i < 3; ++i)
                keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Down)
            const before = setSpy.count
            keyClick(Qt.Key_Return)
            answeredWith(next, app, "ok")
            compare(stored().slice(before), [["system:psx", tc.emu, false]])
            compare(answersTo(first), [])
        }

        // The old answer comes while the new request's own store is on its way: it is not taken for that one's.
        function test_an_answer_from_before_a_lock_is_not_the_next_stores() {
            start()
            const app = openManager()
            openDefault("psx")
            Library.mockPlayWithSetDelayMs(1500)
            keyClick(Qt.Key_Return)
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            Profiles.switchTo("p2")
            tryCompare(Profiles, "activeProfile", "p2")
            tc.shell.focusApp(app)
            tryVerify(() => app.activeFocus && tc.shell.romDoorFront(tc.manager), 2000, "in front again")
            const next = openDefault("psx")
            Library.mockFailRunnerCalls(["setplaywith"])
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            compare(setSpy.count, 0, "both on their way")
            verify(defaultPicker().busy)
            tryCompare(setSpy, "count", 1, 3000, "the old ok")
            compare(setSpy.signalArguments[0][3], "ok")
            wait(50)
            compare(answersTo(next), [], "not this store's")
            verify(defaultPicker().busy)
            tryVerify(() => findChild(defaultPicker(), "playWithError").visible, 3000, "its own answer: refused")
            keyClick(Qt.Key_Escape)
            answeredWith(next, app, "failed")
        }

        // The same game played again while the first play's refused store is on its way: the new picker is its own.
        function test_a_store_of_a_manager_play_is_not_the_next_plays() {
            start()
            const app = openManager()
            askPlay(tc.rom)
            tryVerify(() => find("managePlayPicker") && find("managePlayPicker").activeFocus, 2000)
            const picker = find("managePlayPicker")
            Library.mockFailRunnerCalls(["setplaywith"])
            Library.mockPlayWithSetDelayMs(1000)
            keyClick(Qt.Key_Return)
            verify(picker.busy)
            keyClick(Qt.Key_Escape)
            tryVerify(() => app.activeFocus && tc.shell.romDoorFront(tc.manager), 2000, "back in the app")
            askPlay(tc.rom)
            tryVerify(() => picker.shown && picker.activeFocus, 2000, "its picker")
            compare(setSpy.count, 0, "the first store is still on its way")
            verify(!picker.busy)
            tryCompare(setSpy, "count", 1, 2000)
            wait(50)
            compare(picker.errorText, "", "the refusal was the first play's")
            verify(picker.shown)
        }

        // The service ends a request during its store: the store finishes, and the next request hears nothing of it,
        // not its "ok" and not its refusal, whatever system it is for.
        function test_a_store_that_outlives_its_request_answers_no_other_data() {
            return [{ tag: "stored, another system", next: "snes", fails: false },
                    { tag: "stored, the same system", next: "psx", fails: false },
                    { tag: "refused, the same system", next: "psx", fails: true }]
        }
        function test_a_store_that_outlives_its_request_answers_no_other(data) {
            start()
            const app = openManager()
            const first = openDefault("psx")
            if (data.fails)
                Library.mockFailRunnerCalls(["setplaywith"])
            Library.mockPlayWithSetDelayMs(400)
            keyClick(Qt.Key_Return)
            verify(defaultPicker().busy)
            Platform.mockCloseRequest(first)
            tryVerify(() => !defaultPicker().shown)
            const next = openDefault(data.next)
            verify(!defaultPicker().busy, "the store under way is not this request's")
            compare(setSpy.count, 0, "still on its way")
            tryCompare(setSpy, "count", 1)
            wait(50)
            compare(answersTo(next), [], "the player pressed nothing")
            verify(defaultPicker().shown)
            verify(!findChild(defaultPicker(), "playWithError").visible)
            keyClick(Qt.Key_Escape)
            answeredWith(next, app, "cancelled")
            compare(answersTo(first), [])
        }

        // A move between the layers whose request ends takes its second step all the same, and a choice of the next
        // request waits for it, so the two never mix.
        function test_a_layer_move_that_outlives_its_request_finishes_before_the_next_store() {
            start()
            store("system:psx", tc.duck)
            const app = openManager()
            setSpy.clear()
            const first = openDefault("psx")
            const toggle = findChild(defaultPicker(), "playWithAllProfiles")
            for (let i = 0; i < 6 && !toggle.activeFocus; ++i)
                keyClick(Qt.Key_Down)
            Library.mockPlayWithSetDelayMs(300)
            keyClick(Qt.Key_Return)
            verify(defaultPicker().busy)
            Platform.mockCloseRequest(first)
            tryVerify(() => !defaultPicker().shown)
            const next = openDefault("psx")
            tryVerify(() => findChild(defaultPicker(), "playWithRow_" + tc.duck).activeFocus)
            verify(findChild(defaultPicker(), "playWithAllProfiles").checked, "the first step is stored: all profiles' layer")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            answeredWith(next, app, "ok")
            compare(stored(), [["system:psx", tc.duck, true], ["system:psx", "", false], ["system:psx", tc.emu, true]])
        }

        // A manager's Play keeps its picker's source too: a lock during its store leaves the next play's picker alive.
        function test_a_lock_during_a_manager_plays_store_leaves_a_live_picker() {
            start()
            const app = openManager()
            askPlay(tc.rom)
            tryVerify(() => find("managePlayPicker") && find("managePlayPicker").shown, 2000)
            const picker = find("managePlayPicker")
            tryVerify(() => picker.activeFocus)
            Library.mockPlayWithSetDelayMs(100)
            keyClick(Qt.Key_Return)
            verify(picker.busy)
            keyClick(Qt.Key_Escape)
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            wait(200)
            Profiles.switchTo("p2")
            tryCompare(Profiles, "activeProfile", "p2")
            Library.mockPlayWithSetDelayMs(0)
            choose(tc.rom, "")
            tc.shell.focusApp(app)
            tryVerify(() => app.activeFocus && tc.shell.romDoorFront(tc.manager), 2000, "in front again")
            askPlay(tc.rom)
            tryVerify(() => picker.shown && picker.activeFocus, 2000, "the picker opens")
            verify(!picker.busy)
            keyClick(Qt.Key_Return)
            tryVerify(() => requestedSpy.count === 1, 2000, "the choice starts the game")
        }

        // One refusal does not mark the rest of the request: a later step that works, then Back, or the Store row, is
        // cancelled.
        function test_a_refusal_before_a_step_that_works_does_not_count_data() {
            return [{ tag: "a layer move, Back", store: false }, { tag: "the Store row", store: true }]
        }
        function test_a_refusal_before_a_step_that_works_does_not_count(data) {
            start()
            store("system:psx", tc.duck)
            const app = openManager()
            const request = openDefault("psx")
            const picker = defaultPicker()
            Library.mockFailRunnerCalls(["setplaywith"])
            tryVerify(() => findChild(picker, "playWithRow_" + tc.duck).activeFocus)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            tryVerify(() => findChild(picker, "playWithError").visible)
            Library.mockFailRunnerCalls([])
            const target = findChild(picker, data.store ? "playWithStore" : "playWithAllProfiles")
            for (let i = 0; i < 6 && !target.activeFocus; ++i)
                keyClick(Qt.Key_Down)
            setSpy.clear()
            keyClick(Qt.Key_Return)
            if (data.store) {
                tryVerify(() => answersTo(request).length > 0)
                compare(answersTo(request), ["cancelled"])
                tryCompare(tc.shell, "currentPage", "storeSystem")
                return
            }
            tryCompare(setSpy, "count", 2)
            tryVerify(() => !picker.busy)
            keyClick(Qt.Key_Escape)
            answeredWith(request, app, "cancelled")
        }

        // Guide during a store that is then refused: the picker comes back and says so.
        function test_a_refusal_under_the_hub_is_said_when_the_picker_comes_back() {
            start()
            const app = openManager()
            const request = openDefault("psx")
            Library.mockFailRunnerCalls(["setplaywith"])
            Library.mockPlayWithSetDelayMs(400)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemPanel").open && !defaultPicker().shown, 2000, "the Hub is up")
            tryCompare(setSpy, "count", 1)
            compare(answersTo(request), [])
            keyClick(Qt.Key_Escape)
            tryVerify(() => defaultPicker().shown && defaultPicker().activeFocus, 2000, "back over the app")
            const caption = findChild(defaultPicker(), "playWithError")
            tryVerify(() => caption.visible, 2000, "the refusal is said")
            compare(caption.text, "The choice could not be saved. Try again.")
            verify(findChild(defaultPicker(), "playWithRow_" + tc.emu).activeFocus, "on the row it was on")
            keyClick(Qt.Key_Escape)
            answeredWith(request, app, "failed")
        }

        // Guide while the choice is on its way: it is stored and answered under the Hub, and no picker comes back.
        function test_guide_during_the_store_is_answered_under_the_hub() {
            start()
            const app = openManager()
            const request = openDefault("psx")
            Library.mockPlayWithSetDelayMs(400)
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemPanel").open && !defaultPicker().shown, 2000, "the Hub is up")
            compare(answersTo(request), [], "still on its way")
            tryVerify(() => answersTo(request).length > 0, 2000, "answered under the Hub")
            compare(answersTo(request), ["ok"])
            verify(find("systemPanel").open)
            tryVerify(() => Platform.manageRequests.length === 0)
            keyClick(Qt.Key_Escape)
            tryVerify(() => app.activeFocus, 2000, "the app has the focus again")
            verify(!defaultPicker().shown)
        }

        // A17.5, as the delete and import cards: a request of an app that is not in front waits. It neither takes the
        // focus nor changes what is on screen, and the picker shows once the app is in front again.
        function test_a_default_app_picker_waits_for_its_app_data() {
            return [{ tag: "behind Home", game: false }, { tag: "behind a game", game: true }]
        }
        function test_a_default_app_picker_waits_for_its_app(data) {
            start()
            const app = openManager()
            let front = null
            if (data.game) {
                front = createTemporaryObject(appComponent, host)
                tc.shell.addApp(front, "p2")
                tryVerify(() => front.activeFocus, 2000, "the game is in front")
            } else {
                front = sendHome(app)
            }
            const focused = tc.shell.focusedApp
            const page = tc.shell.currentPage
            const request = askDefault("psx")
            // The card has read everything it needs: only the front rule holds it.
            tryVerify(() => find("manageDefaultApp") && find("manageDefaultApp").ready, 2000, "ready to show")
            wait(100)
            verify(!defaultPicker().shown && !find("romDoor").shown, "held")
            verify(front.activeFocus, "what is in front keeps the focus")
            compare([tc.shell.focusedApp, tc.shell.currentPage], [focused, page])
            compare(answersTo(request), [])

            tc.shell.focusApp(app)
            tryVerify(() => defaultPicker().shown && defaultPicker().activeFocus, 2000, "shown with its app")
            keyClick(Qt.Key_Escape)
            answeredWith(request, app, "cancelled")
        }

        // A lock or a switch: the service ends the request (RUY-1720), so the shell answers nothing and the picker goes;
        // it is not in the read-back either when the player signs in again.
        function test_a_lock_or_a_switch_ends_a_default_app_picker_data() {
            return [{ tag: "lock", to: "" }, { tag: "switch", to: "p1" }]
        }
        function test_a_lock_or_a_switch_ends_a_default_app_picker(data) {
            start()
            openManager()
            const request = openDefault("psx")
            if (data.to === "")
                Profiles.lock()
            else
                Profiles.switchTo(data.to, "1234")
            tryCompare(Profiles, "activeProfile", data.to)
            tryVerify(() => !defaultPicker().shown)
            compare(Platform.manageRequests.length, 0)
            Profiles.switchTo("p2")
            tryCompare(Profiles, "activeProfile", "p2")
            tryVerify(() => Platform.mockPendingReplies() === 0)
            wait(100)
            compare(Platform.manageRequests.length, 0, "the service holds it no more")
            verify(!defaultPicker().shown)
            compare(answersTo(request), [])
            compare(setSpy.count, 0)
        }

        // The service ended the request: the picker goes, nobody is answered.
        function test_a_closed_default_app_request_takes_the_picker_away() {
            start()
            const app = openManager()
            const request = openDefault("psx")
            Platform.mockCloseRequest(request)
            tryVerify(() => !defaultPicker().shown)
            tryVerify(() => app.activeFocus)
            compare(answersTo(request), [])
        }

        // ---- Screenshots (dev.ps1 shots): a system's default app, EN and TR ----

        function test_zz_default_app_shots_data() {
            const out = []
            for (const lang of ["en", "tr"]) {
                for (const h of [1080, 720]) {
                    for (const state of ["choose", "none"])
                        out.push({ tag: state + "-" + lang + "-" + h, lang: lang, w: h * 16 / 9, h: h, state: state })
                }
            }
            return out
        }
        function test_zz_default_app_shots(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            host.width = data.w
            host.height = data.h
            DeviceSettings.language = data.lang
            start()
            arrange(data.state === "none" ? "none" : "default")
            openManager()
            openDefault("psx")
            wait(600)                           // the picker's fade-in and the focus ring
            grabImage(tc.shell).save(shotsDir + "/romdoor-default-app-" + data.tag + ".png")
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
            Library.launch(tc.kart)             // its app runs the other game: Session1 is not asked (RUY-2352)
            tryVerify(() => !tc.shell.launching && Notifications.model.count > 0, 2000)
            wait(700)                           // the toast's entrance and the splash's fade, as the other shots settle
            grabImage(tc.shell).save(shotsDir + "/romplay-other-game-" + data.tag + ".png")
        }
    }
}
