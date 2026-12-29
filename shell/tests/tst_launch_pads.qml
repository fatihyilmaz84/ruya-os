import QtQuick
import QtTest
import RuyaShell
import "HubKeys.js" as HubKeys

// Which pads a launch gets (RUY-2303, LaunchPads.qml): Library1 is asked which controller the app sees, Input1 for
// those pads, then Session1 starts it, all inside one second; every route that names the run says the word it started
// with. Racer is a Linux game ("match" by its kind), DuckStation an emulator ("xbox"). Signs in as Ada (p2, no PIN).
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
            objectName: "standInApp"
            property string appId: tc.racer
            Keys.onPressed: event => event.accepted = true
        }
    }

    SignalSpy { id: launchedSpy; target: Session; signalName: "launchFinished" }
    SignalSpy { id: itemSpy; target: Session; signalName: "launchItemFinished" }
    SignalSpy { id: preparedSpy; target: Input; signalName: "padsPrepared" }
    SignalSpy { id: answeredSpy; target: Library; signalName: "controllerChoiceAnswered" }
    SignalSpy { id: setSpy; target: Library; signalName: "controllerChoiceSet" }

    // What held when Session1 answered the last launch: the preparations answered, and the time.
    property int preparedAtLaunch: -1
    property real launchedAt: 0
    Connections {
        target: Session
        function onLaunchFinished() {
            host.preparedAtLaunch = preparedSpy.count
            host.launchedAt = Date.now()
        }
    }

    TestCase {
        id: tc
        name: "LaunchPads"
        when: windowShown

        readonly property string racer: "org.example.Racer"
        readonly property string puzzle: "org.example.Puzzle"
        readonly property string duck: "org.example.DuckStation"
        property Shell shell: null

        function find(name) { return findChild(tc.shell, name) }
        function prepares() { return Input.mockPrepareCalls() }
        function words() { return prepares().map(c => c.appId + " " + c.pads) }
        function recordOf(instance) { return Session.running.find(r => r.instance === instance) }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.reducedMotion = false
            DeviceSettings.pauseGamesInHub = true
            Library.resetMockForTests("playwith")
            Session.mockReset()
            Input.mockFail(false)
            Input.mockPrepareDelayMs(0)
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
            tryVerify(() => Library.items.length >= 12, 2000)
            tryVerify(() => Input.route === "shell" && Input.status === "ok", 2000, "Home")
            for (const spy of [launchedSpy, itemSpy, preparedSpy, answeredSpy, setSpy])
                spy.clear()
            host.preparedAtLaunch = -1
            Input.mockClearCalls()
        }

        function cleanup() {
            Input.mockFail(false)
            Input.mockPrepareDelayMs(0)
        }

        function choose(appId, choice) {
            const n = setSpy.count
            Library.setControllerChoice("flatpak:" + appId, choice)
            tryVerify(() => setSpy.count === n + 1)
            compare(setSpy.signalArguments[n][2], "ok")
        }

        // Starts `appId` and shows its window; returns { app, instance }.
        function run(appId) {
            const n = launchedSpy.count
            Library.launch("flatpak:" + appId)
            tryVerify(() => launchedSpy.count === n + 1, 3000)
            const instance = launchedSpy.signalArguments[n][3]
            verify(instance !== "")
            tryVerify(() => recordOf(instance) !== undefined && recordOf(instance).state === "running")
            const app = createTemporaryObject(appComponent, host, { appId: appId })
            tc.shell.addApp(app, "p2")
            tryVerify(() => Input.route === "app" && Input.instance === instance && Input.status === "ok", 2000, "in front")
            return { app: app, instance: instance }
        }
        function lastRoute() { return Input.mockCalls().slice(-1)[0] }

        // ---- The word, by Library1's answer ----

        function test_a_launch_uses_library1s_answer_data() {
            return [
                { tag: "a Linux game matches", app: tc.racer, choice: "", pads: "match" },
                { tag: "the player says Xbox", app: tc.racer, choice: "xbox", pads: "xbox" },
                { tag: "an emulator gets Xbox", app: tc.duck, choice: "", pads: "xbox" },
                { tag: "the player matches an emulator", app: tc.duck, choice: "match", pads: "match" },
                { tag: "no choice for a plain app", app: "org.example.Browser", choice: "", pads: "xbox" }
            ]
        }
        function test_a_launch_uses_library1s_answer(data) {
            if (data.choice !== "")
                choose(data.app, data.choice)
            const asked = answeredSpy.count
            const generation = Input.mockPadGeneration()
            const game = run(data.app)
            compare(answeredSpy.count, asked + 1, "Library1 is asked once")
            compare(words(), [data.app + " " + data.pads], "one PreparePads, with the word")
            compare(host.preparedAtLaunch, 1, "ready before the start")
            compare([lastRoute().instance, lastRoute().pads], [game.instance, data.pads], "the route says the same")
            compare(Input.mockPadGeneration(), generation + 1, "one set of pads: the window takes the prepared ones")
        }

        // The app that plays a ROM is asked about, by the app itself.
        function test_a_rom_gets_the_pads_of_its_app() {
            const rom = "rom:0123456789abcdef0123456789abcdef"
            choose(tc.duck, "match")
            Library.setPlayWith("item:" + rom, tc.duck, false)
            wait(50)
            Library.launch(rom)
            tryCompare(itemSpy, "count", 1, 3000)
            compare(itemSpy.signalArguments[0][2], "ok")
            compare(words(), [tc.duck + " match"])
            const instance = itemSpy.signalArguments[0][3]
            compare(find("launchPads").startedWith(instance, tc.duck, "p2"), "match", "the run keeps it")
            compare(find("launchPads").padsOf(instance, tc.racer, "p2"), "xbox", "not for another app")
            compare(prepares()[0].item, rom, "the pads are prepared for the ROM, not its app")
            compare(find("launchPads").itemOf(instance, tc.duck, "p2"), rom, "and the run keeps it")
            compare(find("launchPads").itemOf(instance, tc.racer, "p2"), "", "not for another app")
        }

        // The app itself is asked about, not the installation its game prefers now.
        function test_the_app_that_starts_is_asked_about() {
            choose(tc.racer, "xbox")
            Library.linkInstallations("flatpak:" + tc.racer, "flatpak:" + tc.puzzle)
            tryVerify(() => Library.item("flatpak:" + tc.racer).installations.length === 2)
            Library.setPreferredInstallation("flatpak:" + tc.racer, "flatpak:" + tc.puzzle)
            tryVerify(() => Library.sessionAppId("flatpak:" + tc.racer) === tc.puzzle)
            verify(tc.shell.launchApp(tc.racer, "Turbo Racer"))
            tryCompare(launchedSpy, "count", 1, 3000)
            compare(words(), [tc.racer + " xbox"])
        }

        // The Library still speaks for another profile: its choice is not this player's, so nobody is asked.
        function test_another_profiles_library_is_not_asked() {
            Library.profile = "p1"
            verify(tc.shell.launchApp(tc.racer, "Turbo Racer"))
            tryCompare(launchedSpy, "count", 1, 3000)
            compare(answeredSpy.count, 0)
            compare(words(), [tc.racer + " xbox"])
            Library.profile = "p2"
        }

        // ---- No answer ----

        function test_an_error_of_library1_is_xbox() {
            Library.mockFailRunnerCalls(["getcontroller"])
            const game = run(tc.racer)
            compare(words(), [tc.racer + " xbox"])
            compare(lastRoute().pads, "xbox")
            verify(recordOf(game.instance))
        }

        function test_a_silent_library1_is_xbox_and_leaves_time_for_the_pads() {
            ignoreWarning(/GetControllerChoice org\.example\.Racer did not answer in time/)
            Library.mockControllerDelayMs(-1)
            const pressed = Date.now()
            Library.launch("flatpak:" + tc.racer)
            tryCompare(launchedSpy, "count", 1, 3000)
            compare(words(), [tc.racer + " xbox"])
            compare(host.preparedAtLaunch, 1, "the pads were ready")
            verify(host.launchedAt - pressed < 950, "inside the second: " + (host.launchedAt - pressed))
        }

        // Both steps share the one second: a slow Library1 takes its time from Input's.
        function test_both_steps_together_take_one_second_at_most() {
            ignoreWarning(/PreparePads org\.example\.Racer did not answer in time/)
            Library.mockControllerDelayMs(300)
            Input.mockPrepareDelayMs(-1)
            const pressed = Date.now()
            Library.launch("flatpak:" + tc.racer)
            tryCompare(launchedSpy, "count", 1, 3000)
            compare(words(), [tc.racer + " match"])
            const took = host.launchedAt - pressed
            verify(took >= 950 && took < 1250, "one second for both, not one after the other: " + took)
            compare(launchedSpy.count, 1)
        }

        function test_a_refused_preparation_starts_the_game_all_the_same() {
            ignoreWarning(/PreparePads org\.example\.Racer answered failed/)
            Input.mockFail(true)
            Library.launch("flatpak:" + tc.racer)
            tryCompare(launchedSpy, "count", 1, 900)
            Input.mockFail(false)
        }

        // Library1 answers after its time: the launch has Xbox pads by then, and keeps them.
        function test_a_late_answer_changes_nothing() {
            ignoreWarning(/GetControllerChoice org\.example\.Racer did not answer in time/)
            Library.mockControllerDelayMs(600)
            Input.mockPrepareDelayMs(400)
            Library.launch("flatpak:" + tc.racer)
            tryCompare(launchedSpy, "count", 1, 3000)
            compare(answeredSpy.count, 1, "the late answer came while the pads were made")
            compare(words(), [tc.racer + " xbox"], "one PreparePads")
            compare(find("launchPads").startedWith(launchedSpy.signalArguments[0][3], tc.racer, "p2"), "xbox")
        }

        // ---- The answer of another launch ----

        // The first launch's splash ends while Library1 is asked; the same game starts again with another choice.
        function test_an_answer_for_an_ended_launch_is_not_the_next_ones() {
            Library.mockControllerDelayMs(150)
            Library.launch("flatpak:" + tc.racer)           // asked: "match"
            verify(tc.shell.launching)
            tc.shell.endLaunch(true)
            choose(tc.racer, "xbox")
            Library.mockControllerDelayMs(300)
            Library.launch("flatpak:" + tc.racer)
            tryCompare(launchedSpy, "count", 1, 3000)
            compare(answeredSpy.count, 2, "both answers came")
            compare(words(), [tc.racer + " xbox"], "only the second launch's counts")
        }

        // Nothing is prepared for a launch that ended before Library1 answered.
        function test_an_ended_launch_prepares_nothing() {
            Library.mockControllerDelayMs(100)
            Library.launch("flatpak:" + tc.racer)
            tc.shell.endLaunch(true)
            tryCompare(answeredSpy, "count", 1)
            wait(50)
            compare(words(), [])
            compare(launchedSpy.count, 0)
        }

        // The first launch ended in its pads step: their answer does not start the second one, which is still asking, or
        // waits for its own pads.
        function test_the_pads_of_an_ended_launch_do_not_start_the_next_one_data() {
            return [{ tag: "asking", ask: 350, prepare: 200 }, { tag: "waiting for its pads", ask: 0, prepare: 600 }]
        }
        function test_the_pads_of_an_ended_launch_do_not_start_the_next_one(data) {
            Input.mockPrepareDelayMs(200)
            Library.launch("flatpak:" + tc.racer)
            tryVerify(() => prepares().length === 1)
            tc.shell.endLaunch(true)
            Library.mockControllerDelayMs(data.ask)
            Input.mockPrepareDelayMs(data.prepare)
            Library.launch("flatpak:" + tc.racer)
            tryCompare(launchedSpy, "count", 1, 3000)
            compare(words().length, 2, "the second launch prepared its own")
            compare(host.preparedAtLaunch, 2, "and waited for them")
        }

        // ---- The word stays for the run ----

        // The player changes the choice while the game is held behind Home; a restarted Input asks for its pads again.
        function test_a_held_game_keeps_its_pads_when_the_choice_changes() {
            const game = run(tc.racer)
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemActions").activeFocus, 2000, "the Hub opens")
            HubKeys.goTo(tc, "home")
            keyClick(Qt.Key_Return)
            tryVerify(() => Input.route === "overlay" && Input.instance === game.instance, 2000, "held behind Home")
            choose(tc.racer, "xbox")
            Input.mockRestart()
            tryVerify(() => Input.mockServiceInstance() === game.instance, 2000, "Input knows the game again")
            verify(Input.mockCalls().filter(c => c.instance !== "").every(c => c.pads === "match"), "every route said match")
            compare(lastRoute().pads, "match")
        }

        // Two games with another word each: a route says the word of the run it names, the held or the front one's.
        function test_each_route_says_the_word_of_the_run_it_names() {
            const held = run(tc.racer)
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemActions").activeFocus, 2000, "the Hub opens")
            HubKeys.goTo(tc, "home")
            keyClick(Qt.Key_Return)
            tryVerify(() => Input.route === "overlay" && Input.instance === held.instance, 2000)
            const front = run(tc.duck)
            verify(Input.mockCalls().some(c => c.instance === held.instance) && Input.mockCalls().some(c => c.instance === front.instance))
            for (const c of Input.mockCalls().filter(c => c.instance !== ""))
                compare(c.pads, c.instance === held.instance ? "match" : "xbox", c.route + " " + c.instance)
        }

        // The window can come before Session1's answer names the instance: the launch's own word counts. A run nobody
        // here started has Xbox pads.
        function test_a_run_is_known_from_its_start() {
            const pads = find("launchPads")
            let between = ""
            let item = ""
            const look = () => {
                between = pads.padsOf("not-named-yet", tc.racer, "p2")
                item = pads.itemOf("not-named-yet", tc.racer, "p2")
            }
            pads.ready.connect(look)
            const game = run(tc.racer)
            pads.ready.disconnect(look)
            compare(between, "match")
            compare(item, "flatpak:" + tc.racer)
            compare(pads.itemOf(game.instance, tc.racer, "p2"), "flatpak:" + tc.racer)
            compare(pads.padsOf("not-named-yet", tc.racer, "p2"), "xbox", "answered: only the instance it named")
            compare(pads.padsOf(game.instance, tc.racer, "p2"), "match")
        }

        // The game has exited; Session1's list and its window still have it for a moment: no route gives it another word. The
        // next start forgets it.
        function test_a_game_that_has_exited_keeps_its_word_until_the_next_start() {
            const game = run(tc.racer)
            Session.mockListRunningTimesOut(60000)      // the list stays as it is
            Session.mockEndFromOutside(game.instance)
            wait(50)
            verify(recordOf(game.instance), "still listed")
            verify(Input.mockCalls().filter(c => c.instance === game.instance).every(c => c.pads === "match"), JSON.stringify(Input.mockCalls()))
            tc.shell.removeApp(game.app)
            tryVerify(() => !tc.shell.appOpen)
            Session.mockListRunningTimesOut(-1)
            Session.refresh()
            tryVerify(() => recordOf(game.instance) === undefined, 4000)
            const next = run(tc.duck)
            compare(Object.keys(find("launchPads").runs), [next.instance])
        }

        // A start that Session1 refuses leaves no word behind for a run it did not start.
        function test_a_refused_start_leaves_no_word() {
            Session.mockSleep()
            Library.launch("flatpak:" + tc.racer)
            tryCompare(launchedSpy, "count", 1, 3000)
            compare(launchedSpy.signalArguments[0][2], "sleeping")
            compare(find("launchPads").padsOf("someone", tc.racer, "p2"), "xbox")
            Session.mockWake()
        }
    }
}
