import QtQuick
import QtTest
import RuyaShell

// Session singleton against the mock backend: Launch/Stop statuses, the running list, AppExited
// reasons and the "stopped unexpectedly" toast (hosted by Shell).
Item {
    id: host
    width: 640
    height: 360

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test" }
    }

    SignalSpy { id: launched; target: Session; signalName: "launchFinished" }
    SignalSpy { id: launchedItems; target: Session; signalName: "launchItemFinished" }
    SignalSpy { id: startedSpy; target: Session; signalName: "appStarted" }
    SignalSpy { id: stopped; target: Session; signalName: "stopFinished" }
    SignalSpy { id: exited; target: Session; signalName: "appExited" }
    SignalSpy { id: freezeSpy; target: Session; signalName: "freezeFinished" }
    SignalSpy { id: thawSpy; target: Session; signalName: "thawFinished" }
    SignalSpy { id: playWithSet; target: Library; signalName: "playWithSet" }
    // A test changed the mock Library (the ROM launch): cleanup() puts the default one back.
    property bool libraryChanged: false

    // The record's state when each FrozenChanged(false) arrives (RUY-1235: "stopping" already on a stop).
    property var statesAtThaw: []
    // The record's state when AppExited of `exitWatch` arrives (RUY-1235: "stopping" already on a Kill).
    property string exitWatch: ""
    property string stateAtExit: ""
    function stateOf(instance) {
        const r = Session.running.find(a => a.instance === instance)
        return r ? r.state : "unlisted"
    }
    Connections {
        target: Session
        function onFrozenChanged(instance, frozen) {
            if (!frozen)
                host.statesAtThaw = host.statesAtThaw.concat([host.stateOf(instance)])
        }
        function onAppExited(instance) {
            if (instance === host.exitWatch)
                host.stateAtExit = host.stateOf(instance)
        }
    }

    TestCase {
        id: tc
        name: "Session"
        when: windowShown

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            Session.mockReset()
            tryVerify(() => Profiles.profiles.length === 3)
            tryVerify(() => Session.running.length === 0)
            launched.clear()
            launchedItems.clear()
            startedSpy.clear()
            stopped.clear()
            exited.clear()
            freezeSpy.clear()
            thawSpy.clear()
            host.statesAtThaw = []
            host.exitWatch = ""
            host.stateAtExit = ""
        }

        function cleanup() {
            if (!host.libraryChanged)
                return
            host.libraryChanged = false
            Library.resetMockForTests("")
            Library.profile = ""
        }

        // Launches and returns the instance of an "ok" launch.
        function launchOk(appId, profile) {
            const n = launched.count
            Session.launch(appId, profile)
            tryCompare(launched, "count", n + 1)
            const args = launched.signalArguments[n]
            compare(args[2], "ok")
            verify(args[3] !== "")
            return args[3]
        }

        function launchStatus(appId, profile) {
            const n = launched.count
            Session.launch(appId, profile)
            tryCompare(launched, "count", n + 1)
            const args = launched.signalArguments[n]
            compare(args[0], appId)
            compare(args[1], profile)
            if (args[2] !== "ok")
                compare(args[3], "")
            return args[2]
        }

        function test_statuses() {
            compare(launchStatus("org.nope.Missing", "p1"), "unknown-app")
            compare(launchStatus("org.example.Racer", "nobody"), "unknown-profile")
            compare(launchStatus("", "p1"), "invalid")
            compare(launchStatus("org.example.Racer", ""), "invalid")
            const instance = launchOk("org.example.Racer", "p1")
            compare(launchStatus("org.example.Racer", "p1"), "already-running")
            // The same app may run for another profile.
            launchOk("org.example.Racer", "p2")

            Session.stop("no-such-instance")
            tryCompare(stopped, "count", 1)
            compare(stopped.signalArguments[0][1], "unknown-instance")
            Session.stop("")
            tryCompare(stopped, "count", 2)
            compare(stopped.signalArguments[1][1], "invalid")
            Session.stop(instance)
            tryCompare(stopped, "count", 3)
            compare(stopped.signalArguments[2][0], instance)
            compare(stopped.signalArguments[2][1], "ok")
            tryCompare(exited, "count", 1)
        }

        function test_running_list_and_quit() {
            const instance = launchOk("org.example.Chess", "p1")
            tryVerify(() => Session.running.length === 1)
            let r = Session.running[0]
            compare(r.instance, instance)
            compare(r.appId, "org.example.Chess")
            compare(r.profile, "p1")
            verify(r.started > 0)
            tryVerify(() => Session.instanceOf("org.example.Chess", "p1").state === "running")

            const shown = Notifications.shownCount
            Session.stop(instance)
            tryCompare(exited, "count", 1)
            compare(exited.signalArguments[0][0], instance)
            compare(exited.signalArguments[0][1], "org.example.Chess")
            compare(exited.signalArguments[0][2], 0)
            compare(exited.signalArguments[0][3], "quit")
            tryVerify(() => Session.running.length === 0)
            // A normal quit says nothing (checked with Shell hosted in test_crash_toast).
            compare(Notifications.shownCount, shown)
        }

        // ADR-041 (RUY-1051): every record names its Library1 item; an app launched by Launch has no parent.
        function test_records_carry_item_and_parent() {
            const instance = launchOk("org.example.Racer", "p1")
            tryVerify(() => Session.running.length === 1)
            const r = Session.running[0]
            compare(r.instance, instance)
            compare(r.item, "flatpak:org.example.Racer")
            compare(r.parent, "")
        }

        // LaunchItem's answer: { status, instance }. The instance is "" unless the status is "ok", or
        // "already-running" for a Steam game (its child).
        function launchItemAnswer(item, profile) {
            const n = launchedItems.count
            Session.launchItem(item, profile)
            tryCompare(launchedItems, "count", n + 1)
            const args = launchedItems.signalArguments[n]
            compare(args[0], item)
            compare(args[1], profile)
            if (args[2] !== "ok" && !(args[2] === "already-running" && item.startsWith("steam:")))
                compare(args[3], "")
            return { status: args[2], instance: args[3] }
        }

        function launchItemStatus(item, profile) {
            return launchItemAnswer(item, profile).status
        }

        // The AppExited at `index`: instance, app id, exit code, reason.
        function exitAt(index) {
            const a = exited.signalArguments[index]
            return [a[0], a[1], a[2], a[3]].join(" ")
        }

        // LaunchItem as ruya-session answers it: a Flatpak item is Launch, anything but a Steam game
        // "invalid" (a Steam game: test_launch_steam_item).
        function test_launch_item() {
            compare(launchItemStatus("flatpak:org.example.Chess", "p1"), "ok")
            const instance = launchedItems.signalArguments[0][3]
            verify(instance !== "")
            tryVerify(() => Session.instanceOf("org.example.Chess", "p1").instance === instance)
            compare(Session.instanceOf("org.example.Chess", "p1").item, "flatpak:org.example.Chess")
            compare(launchItemStatus("flatpak:org.example.Chess", "p1"), "already-running")
            compare(launchStatus("org.example.Chess", "p1"), "already-running", "the same app as Launch's")
            compare(launchItemStatus("flatpak:org.nope.Missing", "p1"), "unknown-app")
            compare(launchItemStatus("flatpak:org.example.Racer", "nobody"), "unknown-profile")
            compare(launchItemStatus("steam:70", "nobody"), "unknown-profile")
            compare(launchItemStatus("steam:70", ""), "invalid")
            for (const bad of ["", "flatpak:", "steam:", "steam:7a", "play:x", "org.example.Racer", "rom:",
                               "rom:0123", "rom:0123456789ABCDEF0123456789ABCDEF"])
                compare(launchItemStatus(bad, "p1"), "invalid", bad)
            compare(launched.count, 1, "launchItem answers with launchItemFinished only")
            compare(Session.running.length, 1, "no refused Steam game left a record")
        }

        // Stores a Play with choice of profile p1 (Library.profile) in the mock Library and waits for its answer.
        function choose(key, app, allProfiles) {
            const n = playWithSet.count
            Library.setPlayWith(key, app, allProfiles)
            tryCompare(playWithSet, "count", n + 1)
            compare(playWithSet.signalArguments[n][3], "ok", key)
        }

        // LaunchItem of a ROM (RUY-1414, ADR-048 A13.3), as ruya-session: it asks Library1 PlayWith (the mock
        // Library, RUY-1683) and without the player's stored choice it is "no-app" (also for the single
        // candidate) and nothing is granted or started; with one the chosen app runs with the ROM as its item
        // and its launch record grants the ROM to that instance (RUY-1455: after the start, naming it); a
        // running emulator is "already-running" whatever it plays; a ROM not in the collection is "invalid",
        // a PlayWith that fails "failed".
        function test_launch_rom_item() {
            const rom = "rom:0123456789abcdef0123456789abcdef"     // psx: DuckStation and Mednafen
            const other = "rom:fedcba9876543210fedcba9876543210"   // snes: Mednafen only
            const emu = "org.example.Mednafen"
            Library.resetMockForTests("playwith")
            Library.profile = "p1"
            host.libraryChanged = true
            compare(launchItemStatus(rom, "p1"), "no-app")
            compare(launchItemStatus(other, "p1"), "no-app", "the only candidate is not a choice")
            compare(launchItemStatus("rom:11111111111111111111111111111111", "p1"), "invalid", "not in the collection")
            compare(Session.mockCalls(), [], "nothing granted without a choice")
            compare(Session.running.length, 0)

            choose("item:" + rom, emu, true)            // every profile's, so "nobody" reaches the profile check
            choose("item:" + other, emu, false)
            compare(launchItemStatus(rom, ""), "invalid")
            compare(launchItemStatus(rom, "nobody"), "unknown-profile")
            const first = launchItemAnswer(rom, "p1")
            compare(first.status, "ok")
            compare(Session.mockCalls(),
                    ["grant 0123456789abcdef0123456789abcdef " + emu + " " + first.instance])
            tryVerify(() => Session.running.length === 1)
            const r = Session.running[0]
            compare([r.instance, r.appId, r.item, r.parent], [first.instance, emu, rom, ""])
            compare(launchItemStatus(other, "p1"), "already-running")
            compare(launchItemStatus("flatpak:" + emu, "p1"), "already-running")
            compare(Session.mockCalls().length, 1, "a refused launch grants nothing")

            choose("item:" + other, "", false)
            compare(launchItemStatus(other, "p1"), "no-app", "a cleared choice is no choice")
            Library.mockAddEmulator("org.nope.Missing", "Missing", ["snes"])
            choose("item:" + other, "org.nope.Missing", false)
            compare(launchItemStatus(other, "p1"), "unknown-app")
            Library.mockFailRunnerCalls(["playwith"])
            compare(launchItemStatus(other, "p1"), "failed", "Library1 did not answer")
            compare(Session.running.length, 1)
        }

        // LaunchItem of a Steam game (RUY-1067), as ruya-session: Steam is launched with the game or
        // handed it, the game is a starting child until its scope comes, then running; without one it
        // is "launch-failed" after the wait; a second LaunchItem answers "already-running" with the child.
        function test_launch_steam_item() {
            const steamId = "com.valvesoftware.Steam"
            Session.mockChildLaunchWait(60000)
            const first = launchItemAnswer("steam:70", "p1")
            compare(first.status, "ok")
            const game = first.instance
            verify(game !== "")
            tryVerify(() => Session.running.length === 2)
            const steam = Session.instanceOf(steamId, "p1")
            compare(steam.parent, "", "Steam itself was launched")
            verify(steam.instance !== game)
            let child = Session.running.find(r => r.instance === game)
            compare(child.state, "starting")
            compare(child.item, "steam:70")
            compare(child.parent, steam.instance)
            compare(child.appId, steamId)
            compare(child.profile, "p1")
            compare(Session.mockCalls(), [], "a stopped Steam is launched, not handed the game")
            let again = launchItemAnswer("steam:70", "p1")
            compare([again.status, again.instance], ["already-running", game])

            // Its scope comes: running, and AppStarted with Steam's app id.
            tryVerify(() => Session.instanceOf(steamId, "p1").state === "running")
            startedSpy.clear()
            compare(Session.mockStartChild(steam.instance, "steam:70"), game)
            tryCompare(startedSpy, "count", 1)
            compare(startedSpy.signalArguments[0][0], game)
            compare(startedSpy.signalArguments[0][1], steamId)
            tryVerify(() => Session.running.find(r => r.instance === game).state === "running")
            again = launchItemAnswer("steam:70", "p1")
            compare([again.status, again.instance], ["already-running", game])

            // Steam runs: the next game is handed to it, and without a scope it is "launch-failed".
            Session.mockChildLaunchWait(300)
            const other = launchItemAnswer("steam:7670", "p1")
            compare(other.status, "ok")
            compare(Session.mockCalls(), ["forward steam:7670"])
            tryVerify(() => Session.running.length === 3)
            compare(Session.running.find(r => r.instance === other.instance).state, "starting")
            tryCompare(exited, "count", 1)
            compare(exitAt(0), [other.instance, steamId, -1, "launch-failed"].join(" "))
            tryVerify(() => Session.running.length === 2)
            compare(Session.instanceOf(steamId, "p1").instance, steam.instance, "Steam runs on")
        }

        // Stop of a Steam game still waiting for its scope ends it at once, with nothing sent to it; Stop of
        // Steam ends its starting game first, "launch-failed" (RUY-1067).
        function test_stop_of_a_starting_steam_game() {
            const steamId = "com.valvesoftware.Steam"
            Session.mockChildLaunchWait(60000)
            const game = launchItemAnswer("steam:70", "p1").instance
            tryVerify(() => Session.running.length === 2)
            Session.stop(game)
            tryCompare(exited, "count", 1)
            compare(exitAt(0), [game, steamId, -1, "quit"].join(" "))
            compare(Session.mockCalls(), [], "nothing of it to reach")
            const steam = Session.instanceOf(steamId, "p1").instance
            tryVerify(() => Session.running.length === 1)

            const second = launchItemAnswer("steam:80", "p1").instance
            tryVerify(() => Session.running.length === 2)
            Session.stop(steam)
            tryCompare(exited, "count", 3)
            compare(exitAt(1), [second, steamId, -1, "launch-failed"].join(" "))
            compare(exited.signalArguments[2][0], steam)
            compare(Session.mockCalls(), ["forward steam:80", "stop " + steam])
            tryVerify(() => Session.running.length === 0)
        }

        // Kill of a starting Steam game is "killed" with nothing sent; Kill keeps its profile check (RUY-1067).
        function test_kill_of_a_starting_steam_game() {
            Profiles.switchTo("p2", "")
            tryCompare(Profiles, "activeProfile", "p2")
            Session.mockChildLaunchWait(60000)
            const game = launchItemAnswer("steam:70", "p2").instance
            tryVerify(() => Session.running.length === 2)
            Session.kill(game)
            tryCompare(exited, "count", 1)
            compare(exitAt(0), [game, "com.valvesoftware.Steam", -1, "killed"].join(" "))
            compare(Session.mockCalls(), [])
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
        }

        // The mock's seam for B6: a Steam game as a child of a running Steam instance (ADR-041).
        function test_mock_child_seam() {
            const steam = launchOk("org.example.Steam", "p1")
            compare(Session.mockStartChild(steam, "steam:70"), "", "the parent is still starting")
            tryVerify(() => Session.instanceOf("org.example.Steam", "p1").state === "running")
            startedSpy.clear()
            compare(Session.mockStartChild(steam, "flatpak:org.example.Racer"), "", "not a Steam game")
            compare(Session.mockStartChild("no-such-instance", "steam:70"), "")
            const game = Session.mockStartChild(steam, "steam:70")
            verify(game !== "" && game !== steam)
            tryCompare(startedSpy, "count", 1)
            compare(startedSpy.signalArguments[0][0], game)
            compare(startedSpy.signalArguments[0][1], "org.example.Steam", "AppStarted carries the parent's app id")
            tryVerify(() => Session.running.length === 2)
            const child = Session.running.find(r => r.instance === game)
            verify(child !== undefined)
            compare(child.item, "steam:70")
            compare(child.parent, steam)
            compare(child.appId, "org.example.Steam")
            compare(child.profile, "p1")
            compare(child.state, "running")
            compare(Session.mockStartChild(game, "steam:80"), "", "a child has no children")

            Session.mockEndChild(game)
            tryCompare(exited, "count", 1)
            compare(exited.signalArguments[0][0], game)
            compare(exited.signalArguments[0][1], "org.example.Steam")
            compare(exited.signalArguments[0][3], "quit")
            tryVerify(() => Session.running.length === 1)
            compare(Session.running[0].instance, steam)
            Session.mockEndChild(steam)
            wait(50)
            compare(exited.count, 1, "endChild ends children only")

            // Stop on the parent stops its children first.
            const second = Session.mockStartChild(steam, "steam:80")
            verify(second !== "")
            tryVerify(() => Session.running.length === 2)
            Session.stop(steam)
            tryCompare(exited, "count", 3)
            compare(exited.signalArguments[1][0], second)
            compare(exited.signalArguments[2][0], steam)
            compare(Session.mockCalls(), ["stop " + second, "stop " + steam])
            tryVerify(() => Session.running.length === 0)
        }

        // Kill on a parent kills its children first (ADR-041, lead decision on RUY-1051).
        function test_mock_kill_ends_children_first() {
            Profiles.switchTo("p2", "")
            tryCompare(Profiles, "activeProfile", "p2")
            const steam = launchOk("org.example.Steam", "p2")
            tryVerify(() => Session.instanceOf("org.example.Steam", "p2").state === "running")
            const game = Session.mockStartChild(steam, "steam:70")
            verify(game !== "")
            tryVerify(() => Session.running.length === 2)
            Session.kill(steam)
            tryCompare(exited, "count", 2)
            compare(exited.signalArguments[0][0], game)
            compare(exited.signalArguments[0][3], "killed")
            compare(exited.signalArguments[1][0], steam)
            compare(Session.mockCalls(), ["kill " + game, "kill " + steam])
            tryVerify(() => Session.running.length === 0)
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
        }

        // Freeze and Thaw (T-457), as ruya-session answers them: a running app of the signed-in
        // profile only, a second freeze changes nothing, a stop thaws a frozen app first.
        function freezeStatus(instance) {
            const n = freezeSpy.count
            Session.freeze(instance)
            tryCompare(freezeSpy, "count", n + 1)
            compare(freezeSpy.signalArguments[n][0], instance)
            return freezeSpy.signalArguments[n][1]
        }

        function test_freeze_and_thaw() {
            Profiles.switchTo("p2", "")
            tryCompare(Profiles, "activeProfile", "p2")
            const mine = launchOk("org.example.Racer", "p2")
            const theirs = launchOk("org.example.Racer", "p1")
            compare(freezeStatus(mine), "not-running", "still starting")
            tryVerify(() => Session.instanceOf("org.example.Racer", "p2").state === "running")
            tryVerify(() => Session.instanceOf("org.example.Racer", "p1").state === "running")
            compare(freezeStatus(""), "invalid")
            compare(freezeStatus("no-such-instance"), "not-running")
            compare(freezeStatus(theirs), "not-allowed", "another profile's app")
            compare(freezeStatus(mine), "ok")
            tryVerify(() => Session.instanceOf("org.example.Racer", "p2").frozen === true)
            compare(freezeStatus(mine), "ok", "a second freeze is ok")
            compare(Session.mockCalls(), ["freeze " + mine], "and does nothing")
            verify(!Session.instanceOf("org.example.Racer", "p1").frozen)

            Session.thaw(mine)
            tryCompare(thawSpy, "count", 1)
            compare(thawSpy.signalArguments[0][1], "ok")
            tryVerify(() => Session.instanceOf("org.example.Racer", "p2").frozen === false)

            compare(freezeStatus(mine), "ok")
            tryVerify(() => Session.instanceOf("org.example.Racer", "p2").frozen === true)
            Session.stop(mine)
            tryCompare(exited, "count", 1)
            compare(exited.signalArguments[0][3], "quit")
            compare(Session.mockCalls(), ["freeze " + mine, "thaw " + mine, "freeze " + mine,
                                          "thaw " + mine, "stop " + mine], "a stop thaws first")
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
        }

        // ADR-051 (RUY-1548): the record's frozenBy follows FrozenChanged in the same change as `frozen`; the
        // sleep freezes every running app ("sleep"), a paused one keeps "pause", Thaw and Launch answer
        // "sleeping" until the wake, and the wake thaws nothing.
        function test_the_sleep_freezes_every_app_and_names_why() {
            Profiles.switchTo("p2", "")
            tryCompare(Profiles, "activeProfile", "p2")
            const paused = launchOk("org.example.Racer", "p2")
            const running = launchOk("org.example.Chess", "p2")
            tryVerify(() => Session.instanceOf("org.example.Racer", "p2").state === "running")
            tryVerify(() => Session.instanceOf("org.example.Chess", "p2").state === "running")
            compare(freezeStatus(paused), "ok")
            tryVerify(() => Session.instanceOf("org.example.Racer", "p2").frozenBy === "pause")
            verify(Session.instanceOf("org.example.Racer", "p2").frozen)
            compare(Session.instanceOf("org.example.Chess", "p2").frozenBy, "")

            Session.mockSleep()
            tryVerify(() => Session.instanceOf("org.example.Chess", "p2").frozen === true)
            compare(Session.instanceOf("org.example.Chess", "p2").frozenBy, "sleep", "with its reason, at once")
            compare(Session.instanceOf("org.example.Racer", "p2").frozenBy, "pause", "a frozen app keeps its reason")
            compare(Session.mockCalls(), ["freeze " + paused, "freeze " + running])
            Session.thaw(running)
            tryCompare(thawSpy, "count", 1)
            compare(thawSpy.signalArguments[0][1], "sleeping")
            compare(launchStatus("org.example.Puzzle", "p2"), "sleeping")

            Session.mockWake()
            wait(50)
            verify(Session.instanceOf("org.example.Chess", "p2").frozen, "the wake thaws nothing")
            Session.thaw(running)
            tryCompare(thawSpy, "count", 2)
            compare(thawSpy.signalArguments[1][1], "ok")
            tryVerify(() => Session.instanceOf("org.example.Chess", "p2").frozen === false)
            compare(Session.instanceOf("org.example.Chess", "p2").frozenBy, "")
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
        }

        // RUY-1235: the system goes down (StopAll replayed in ruya-session's order). AppStopping makes each
        // record "stopping" in place, before the thaw of the frozen game arrives and long before any exit,
        // though the shell asked for no stop.
        function test_stop_all_marks_every_run_stopping_before_its_thaw() {
            Profiles.switchTo("p2", "")
            tryCompare(Profiles, "activeProfile", "p2")
            const game = launchOk("org.example.Racer", "p2")
            const other = launchOk("org.example.Chess", "p2")
            tryVerify(() => Session.instanceOf("org.example.Racer", "p2").state === "running")
            tryVerify(() => Session.instanceOf("org.example.Chess", "p2").state === "running")
            compare(freezeStatus(game), "ok")
            tryVerify(() => Session.instanceOf("org.example.Racer", "p2").frozen === true)
            Session.mockStopDelay(400)

            Session.mockStopAll()
            tryVerify(() => Session.instanceOf("org.example.Racer", "p2").state === "stopping")
            tryVerify(() => Session.instanceOf("org.example.Chess", "p2").state === "stopping")
            tryVerify(() => Session.instanceOf("org.example.Racer", "p2").frozen === false)
            compare(host.statesAtThaw, ["stopping"], "AppStopping came before FrozenChanged(false)")
            compare(exited.count, 0, "the runs end later")
            compare(Session.mockCalls(), ["freeze " + game, "thaw " + game, "stop " + game, "stop " + other])
            Session.mockStopAll()
            compare(Session.mockCalls().length, 4, "a run stopping already is left alone")
            tryCompare(exited, "count", 2)
            tryVerify(() => Session.running.length === 0)
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
        }

        // A parent's Kill: each child is "stopping" before its AppExited (RUY-1235).
        function test_kill_marks_children_stopping_before_they_end() {
            Profiles.switchTo("p2", "")
            tryCompare(Profiles, "activeProfile", "p2")
            const steam = launchOk("org.example.Steam", "p2")
            tryVerify(() => Session.instanceOf("org.example.Steam", "p2").state === "running")
            const game = Session.mockStartChild(steam, "steam:70")
            tryVerify(() => Session.running.length === 2)
            host.exitWatch = game
            Session.kill(steam)
            tryCompare(exited, "count", 2)
            compare(host.stateAtExit, "stopping")
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
        }

        function test_crash_toast() {
            const shell = createTemporaryObject(shellComponent, host)
            verify(shell)
            const shown = Notifications.shownCount

            // A normal quit: no toast.
            const instance = launchOk("org.example.Chess", "p1")
            tryVerify(() => Session.instanceOf("org.example.Chess", "p1").state === "running")
            Session.stop(instance)
            tryCompare(exited, "count", 1)
            wait(50)
            compare(Notifications.shownCount, shown)

            // A crash: exactly one toast, reason "crashed".
            launchOk("crashy", "p1")
            tryCompare(exited, "count", 2)
            compare(exited.signalArguments[1][1], "crashy")
            compare(exited.signalArguments[1][2], 139)
            compare(exited.signalArguments[1][3], "crashed")
            tryCompare(Notifications, "shownCount", shown + 1)
            wait(50)
            compare(Notifications.shownCount, shown + 1)
            compare(Notifications.model.get(Notifications.model.count - 1).text, "crashy stopped unexpectedly")
            tryVerify(() => Session.running.length === 0)

            // Never reached running: one toast, reason "launch-failed", no AppStarted.
            const started = Session.running.length
            launchOk("nolaunch", "p1")
            tryCompare(exited, "count", 3)
            compare(exited.signalArguments[2][1], "nolaunch")
            compare(exited.signalArguments[2][2], -1)
            compare(exited.signalArguments[2][3], "launch-failed")
            tryCompare(Notifications, "shownCount", shown + 2)
            wait(50)
            compare(Notifications.shownCount, shown + 2)
            compare(Notifications.model.get(Notifications.model.count - 1).text, "nolaunch could not start")
            tryVerify(() => Session.running.length === started)
        }
    }
}
