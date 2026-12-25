import QtQuick
import QtTest
import RuyaShell

// The Ruya Hub pauses the game (T-457, 02 §1.6, ADR-033 point 3): opening the Hub over an app asks
// Session1 to freeze it; Resume, B and Guide thaw it; Home leaves it frozen (its Running card thaws
// it); Close game thaws, then stops; "Switch to" thaws the chosen app and leaves the old one frozen;
// with the setting off nothing is frozen or thawed; a failed freeze leaves the Hub open with no
// "Paused". The mock Session logs every freeze, thaw and stop that reaches an app (mockCalls).
// Signs in as "Ada" (p2), controller keys only.
Item {
    id: host
    width: 1280
    height: 720

    // A 1080p screen inside the 720p test window (the fit test): the menu sizes itself from its parent.
    Item {
        id: bigHost
        width: 1920
        height: 1080
    }

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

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

    // A Wayland surface and the shell's window as the probe sees them (tst_hub_performance.qml).
    Component { id: surfaceComponent; QtObject { signal redraw() } }
    Component { id: windowComponent; QtObject { signal afterSynchronizing(); signal frameSwapped() } }

    // A game window whose process Session1 knows, so the shell knows its instance.
    Component {
        id: pidAppComponent
        Item {
            objectName: "standInApp"
            property string appId: "org.example.Racer"
            property int pid: 0
            Keys.onPressed: event => event.accepted = true
        }
    }

    readonly property string xbox: "usb-045e-0b12-8e01c2d4a9f3"      // the mock's Xbox pad

    SignalSpy { id: launchedSpy; target: Session; signalName: "launchFinished" }
    SignalSpy { id: freezeSpy; target: Session; signalName: "freezeFinished" }
    SignalSpy { id: frozenSpy; target: Session; signalName: "frozenChanged" }

    TestCase {
        id: tc
        name: "HubPause"
        when: windowShown

        property Shell shell: null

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
        }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.reducedMotion = false
            DeviceSettings.pauseGamesInHub = true
            Library.resetMockForTests("")
            Session.mockReset()
            launchedSpy.clear()
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
            freezeSpy.clear()
            frozenSpy.clear()
        }

        // Ada signed in by the Xbox pad (player 1) with the Racer in front: { app, instance }.
        function playRacerOnPad() {
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            tryVerify(() => find("profileList").activeFocus, 2000, "picker has focus on start")
            tryVerify(() => Input.devices.some(d => d.id === host.xbox), 2000, "the Xbox pad is listed")
            Input.mockPadButton(host.xbox, "dpad_left")     // the pad in use: it takes seat 1
            Profiles.switchTo("p2", "")
            tryCompare(Profiles, "activeProfile", "p2")
            tryVerify(() => Input.players.length === 1 && Input.players[0].device_id === host.xbox, 2000,
                      "player 1 is on the Xbox pad")
            tryVerify(() => Library.items.length === 10)
            tryVerify(() => find("homePlay").activeFocus, 2000, "Play takes focus after sign-in")
            keyClick(Qt.Key_Return)
            tryCompare(launchedSpy, "count", 1)
            const instance = launchedSpy.signalArguments[0][3]
            tryVerify(() => recordOf(instance) !== undefined && recordOf(instance).state === "running")
            const app = createTemporaryObject(pidAppComponent, host, { pid: Session.mockPidOf(instance) })
            tc.shell.addApp(app, "p2")
            tryVerify(() => app.activeFocus, 2000, "the app takes the focus")
            tryVerify(() => tc.shell.apps.length === 1 && tc.shell.apps[0].instance === instance, 2000,
                      "the shell knows the window's instance")
            return { app: app, instance: instance }
        }

        function losePad() {
            Input.mockRemoveDevice(host.xbox)
            tryVerify(() => Input.players.length === 1 && Input.players[0].held === true, 2000, "seat 1 is held")
        }

        function endGame(run) {
            Session.mockEndFromOutside(run.instance)
            tryVerify(() => recordOf(run.instance) === undefined, 2000, "ListRunning without it")
        }

        function test_a_pad_lost_after_the_game_ended_opens_no_hub() {
            const run = playRacerOnPad()
            endGame(run)                    // its window is still up
            losePad()
            verify(!find("systemPanel").open, "no Hub over a game that has ended")
            run.app.destroy()
            tryVerify(() => find("homePlay").activeFocus, 2000, "Home, Play has the focus")
            verify(!find("systemPanel").open)
        }

        function test_the_lost_pad_hub_stays_while_its_game_runs_and_closes_when_it_ends() {
            const run = playRacerOnPad()
            losePad()
            tryVerify(() => find("systemActions").activeFocus, 2000, "the Hub opens")
            tryVerify(() => recordOf(run.instance).frozen === true, 2000, "a list change with the game still in it")
            verify(find("systemPanel").open, "the Hub stays")
            endGame(run)                    // its window is still up
            tryVerify(() => !find("systemPanel").open, 2000, "the Hub closes with its game")
            run.app.destroy()
            tryVerify(() => find("homePlay").activeFocus, 2000, "Home, Play has the focus")
        }

        function test_a_hub_the_player_opened_stays_when_the_game_ends() {
            const run = playRacerOnPad()
            losePad()
            tryVerify(() => find("systemActions").activeFocus, 2000, "the lost-pad Hub")
            keyClick(Qt.Key_Escape)                          // B: closed, so the next Hub is the player's
            tryVerify(() => run.app.activeFocus, 2000)
            openHub()
            endGame(run)
            verify(find("systemPanel").open, "the player's Hub stays")
            tryVerify(() => find("systemActions").activeFocus, 2000, "with the focus")
        }

        function test_a_lost_pad_hub_the_player_went_on_in_stays_when_the_game_ends() {
            const run = playRacerOnPad()
            losePad()
            tryVerify(() => find("systemActions").activeFocus, 2000, "the lost-pad Hub")
            goTo("panel:power")
            keyClick(Qt.Key_Return)
            tryCompare(find("systemPanel"), "powerMode", true)
            endGame(run)
            verify(find("systemPanel").open, "the power choices stay")
            tryVerify(() => find("systemActions").activeFocus, 2000, "with the focus")
        }

        // Launches `appId` and waits until it runs; returns its instance.
        function launchRunning(appId) {
            const n = launchedSpy.count
            Session.launch(appId, "p2")
            tryCompare(launchedSpy, "count", n + 1)
            const instance = launchedSpy.signalArguments[n][3]
            tryVerify(() => recordOf(instance) !== undefined && recordOf(instance).state === "running")
            return instance
        }

        function test_the_lost_pad_hub_over_a_stopping_game_closes_when_it_ends() {
            const run = playRacerOnPad()
            Session.mockStopDelay(60000)
            Session.stop(run.instance)
            tryVerify(() => recordOf(run.instance).state === "stopping", 2000, "it is being stopped")
            losePad()
            tryVerify(() => find("systemActions").activeFocus, 2000, "the Hub opens over it")
            endGame(run)
            tryVerify(() => !find("systemPanel").open, 2000, "the Hub closes with its game")
        }

        function test_a_lost_pad_hub_over_an_unknown_window_does_not_take_another_apps_instance() {
            const run = playRacerOnPad()
            const others = [launchRunning("org.example.Puzzle"),        // two apps without a window: no guess
                            launchRunning("org.example.Painter")]       // at which is the unknown window's is safe
            const unknown = createTemporaryObject(appComponent, host, { appId: "" })
            tc.shell.addApp(unknown, "p2")
            tryVerify(() => unknown.activeFocus, 2000, "the unknown window is in front")
            losePad()
            tryVerify(() => find("systemActions").activeFocus, 2000, "the Hub opens")
            for (const instance of others.concat([run.instance]))     // whichever a guess would have taken
                Session.mockEndFromOutside(instance)
            tryVerify(() => Session.running.length === 0, 2000)
            verify(find("systemPanel").open, "no other app's end closes it")
        }

        // Ada's Racer behind a Puzzle in front, both with windows Session1 knows; the pad lost: the Puzzle's Hub.
        function loseThePadOverASecondApp() {
            const racer = playRacerOnPad()
            const instance = launchRunning("org.example.Puzzle")
            const app = createTemporaryObject(pidAppComponent, host,
                                              { appId: "org.example.Puzzle", pid: Session.mockPidOf(instance) })
            tc.shell.addApp(app, "p2")
            tryVerify(() => app.activeFocus, 2000, "the second app is in front")
            tryVerify(() => tc.shell.apps.length === 2 && tc.shell.apps[1].instance === instance, 2000)
            losePad()
            tryVerify(() => find("systemActions").activeFocus, 2000, "the Hub opens")
            return { racer: racer, puzzle: { app: app, instance: instance } }
        }

        function test_the_lost_pad_hub_stays_for_the_app_behind_an_ended_game() {
            const both = loseThePadOverASecondApp()
            endGame(both.puzzle)
            verify(find("systemPanel").open, "no pad: the Hub stays over the app behind")
            both.puzzle.app.destroy()
            tryVerify(() => find("systemActions").activeFocus, 2000, "with the focus")
            endGame(both.racer)             // it is now that app's Hub
            tryVerify(() => !find("systemPanel").open, 2000, "and closes with it")
        }

        // The other order: the game's window goes first, the app behind comes in front and freezes, then the list.
        function test_the_lost_pad_hub_stays_for_a_frozen_app_that_came_in_front_first() {
            const both = loseThePadOverASecondApp()
            both.puzzle.app.destroy()
            tryVerify(() => recordOf(both.racer.instance).frozen === true, 2000, "the app behind is frozen under the Hub")
            endGame(both.puzzle)
            verify(find("systemPanel").open, "no pad: the Hub stays")
            tryVerify(() => find("hubGameCard") !== null && find("hubGameCard").visible
                      && find("systemPanel").app.instance === both.racer.instance, 2000, "it shows the app behind")
            tryVerify(() => find("systemActions").activeFocus, 2000, "with the focus")
            endGame(both.racer)
            tryVerify(() => !find("systemPanel").open, 2000, "and closes with it")
        }

        function test_the_lost_pad_hub_closes_onto_the_app_behind_when_the_pad_is_back() {
            tryVerify(() => Input.devices.some(d => d.id === host.xbox), 2000, "the Xbox pad is listed")
            const record = JSON.parse(JSON.stringify(Input.devices.find(d => d.id === host.xbox)))
            const both = loseThePadOverASecondApp()
            Input.mockAddDevice(record)
            tryVerify(() => Input.players[0].held === false, 2000, "the seat is the pad's again")
            endGame(both.puzzle)
            tryVerify(() => !find("systemPanel").open, 2000, "the Hub closes")
        }

        function cleanup() {
            Input.mockResetDevices()
            Performance.frameSource = null
            Performance.frameWindow = null
            DeviceSettings.pauseGamesInHub = true
            Session.mockFailFreeze(false)
            Session.mockFailThaw(false)
        }

        function toastTexts() {
            const out = []
            for (let i = 0; i < Notifications.model.count; ++i)
                out.push(Notifications.model.get(i).text)
            return out
        }

        // From the picker (the focus on the profile list), Ada (p2, no PIN) signs in.
        function signInAda() {
            tryVerify(() => find("profileList").activeFocus, 2000, "the picker has the focus")
            for (let i = 0; i < 3; ++i)
                keyClick(Qt.Key_Left)                    // to the first profile, whichever the picker kept
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(Profiles, "activeProfile", "p2")
        }

        // The running record of `instance`, or undefined.
        function recordOf(instance) {
            return Session.running.find(r => r.instance === instance)
        }

        // Play on the hero, the app running and its window: returns { app, instance }, the app focused.
        function playRacer(component) {
            keyClick(Qt.Key_Return)
            tryCompare(launchedSpy, "count", 1)
            const instance = launchedSpy.signalArguments[0][3]
            verify(instance !== "")
            tryVerify(() => recordOf(instance) !== undefined && recordOf(instance).state === "running")
            const app = createTemporaryObject(component ?? appComponent, host)
            verify(app)
            tc.shell.addApp(app, "p2")
            tryVerify(() => app.activeFocus, 2000, "the app takes the focus")
            return { app: app, instance: instance }
        }

        function openHub() {
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemActions").activeFocus, 2000, "the Hub opens")
        }

        // Opens the Hub over the app and waits until the service says it is frozen ("Paused" shows).
        function openHubAndPause(instance) {
            openHub()
            tryVerify(() => recordOf(instance).frozen === true, 2000, "the game is frozen")
            tryVerify(() => find("hubCardState").text.startsWith("Paused"), 2000, "the game card says Paused")
            compare(Session.mockCalls(), ["freeze " + instance])
            verify(find("quickMenuItem_resume").focused, "the focus starts on Resume")
        }

        function focusedKey() {
            return find("systemPanel").currentKey
        }

        function goTo(key) {
            const menu = find("systemPanel")
            const list = find("systemActions")
            if (key === "switch" && !menu.powerMode) {
                // Switch profile is the last choice of the Power panel (T-471)
                goTo("panel:power")
                keyClick(Qt.Key_Return)
                tryCompare(menu, "powerMode", true)
            }
            // Up/Down to the control's row, then Left/Right along it (T-471: a row may hold several controls).
            for (let i = 0; i < 30 && menu.currentKey !== key; ++i)
                keyClick(menu.itemKeys.indexOf(menu.rowKeyOf(key)) > list.currentIndex ? Qt.Key_Down
                         : menu.itemKeys.indexOf(menu.rowKeyOf(key)) < list.currentIndex ? Qt.Key_Up
                         : menu.columnOf(key) > menu.currentColumn ? Qt.Key_Right : Qt.Key_Left)
            compare(focusedKey(), key)
            verify(find("quickMenuItem_" + key).focused, key + " has the focus ring")
        }

        // The Hub's open time goes to the journal like a page's (T-455): one line per open that settles,
        // none for an open that is closed before it has.
        function test_the_hub_writes_its_open_time() {
            start()
            const probe = find("pageProbe")
            const lines = probe.lineCount
            keyClick(Qt.Key_HomePage)                        // Guide
            tryCompare(probe, "lineCount", lines + 1, 3000, "the open settled and was written")
            verify(probe.lastLine.indexOf("page-open hub ") === 0, probe.lastLine)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("systemPanel").open)
            keyClick(Qt.Key_HomePage)
            keyClick(Qt.Key_Escape)                          // closed before the slide ended
            tryVerify(() => !find("systemPanel").open)
            compare(probe.pendingKey, "", "an open that did not settle is not measured")
        }

        // ---- the Resume probe and the shell-own frame count (RUY-405) ---------------------------------

        // Stands the surface and the window in for the compositor's (Compositor.qml sets the same two).
        function fakeFrames() {
            const surface = createTemporaryObject(surfaceComponent, host)
            const win = createTemporaryObject(windowComponent, host)
            Performance.frameWindow = win
            Performance.frameSource = surface
            return { surface: surface, win: win }
        }

        // One frame: its sync (the scene graph takes the game's buffer) then its swap; a commit comes before
        // the sync.
        function present(frames, commit) {
            if (commit)
                frames.surface.redraw()
            frames.win.afterSynchronizing()
            frames.win.frameSwapped()
        }

        // Presents frames of the game (a commit, then a presented frame) until the probe has written
        // `lines` lines.
        function presentUntil(frames, probe, lines) {
            tryVerify(() => {
                present(frames, true)
                return probe.lineCount >= lines
            }, 3000, "the Resume line is written")
        }

        // One line per Resume, with the times in numbers and the Thaw's status; frames after it add none.
        function test_a_resume_writes_one_line_with_its_times() {
            start()
            const run = playRacer()
            const frames = fakeFrames()
            const probe = find("hubProbe")
            openHubAndPause(run.instance)
            const lines = probe.lineCount
            compare(probe.pending, false, "nothing is measured while the Hub is open")
            keyClick(Qt.Key_Return)                          // Resume
            presentUntil(frames, probe, lines + 1)
            verify(/^hub-resume thawReply=\d+ firstFrame=\d+ status=ok$/.test(probe.lastLine), probe.lastLine)
            compare(probe.pending, false)
            for (let i = 0; i < 5; ++i)
                present(frames, true)
            wait(50)
            compare(probe.lineCount, lines + 1, "one line per Resume")
            // B resumes too: a second line
            openHub()
            tryVerify(() => recordOf(run.instance).frozen === true, 2000, "the game is frozen again")
            keyClick(Qt.Key_Escape)
            presentUntil(frames, probe, lines + 2)
            verify(probe.lastLine.indexOf("hub-resume ") === 0, probe.lastLine)
        }

        // The first frame is the first one that takes a commit made after the Thaw's answer.
        function test_the_first_frame_needs_a_commit_after_the_thaw_reply() {
            start()
            const run = playRacer()
            const frames = fakeFrames()
            const probe = find("hubProbe")
            openHubAndPause(run.instance)
            present(frames, true)                            // a commit from before the Resume
            const lines = probe.lineCount
            keyClick(Qt.Key_Return)
            tryVerify(() => recordOf(run.instance).frozen === false, 2000, "the Thaw was answered")
            wait(50)
            verify(probe.pending, "still waiting for the game's frame")
            for (let i = 0; i < 4; ++i)
                present(frames, false)                       // the shell draws, the game has not committed
            wait(50)
            compare(probe.lineCount, lines, "frames without a new commit are not the game's")
            verify(probe.pending)
            present(frames, true)
            tryCompare(probe, "lineCount", lines + 1, 3000, "the game's next frame ends it")
            verify(/^hub-resume thawReply=\d+ firstFrame=\d+ status=ok$/.test(probe.lastLine), probe.lastLine)
        }

        function test_a_failed_thaw_writes_its_status_and_no_first_frame() {
            start()
            const run = playRacer()
            fakeFrames()
            const probe = find("hubProbe")
            openHubAndPause(run.instance)
            Session.mockFailThaw(true)
            const lines = probe.lineCount
            keyClick(Qt.Key_Return)
            tryCompare(probe, "lineCount", lines + 1, 3000, "the line is written at the answer")
            verify(/^hub-resume thawReply=\d+ status=failed$/.test(probe.lastLine), probe.lastLine)
        }

        function test_no_frame_after_the_thaw_writes_a_timeout() {
            start()
            const run = playRacer()
            fakeFrames()                                     // a display that presents nothing
            const probe = find("hubProbe")
            probe.timeoutMs = 100
            openHubAndPause(run.instance)
            const lines = probe.lineCount
            keyClick(Qt.Key_Return)
            tryCompare(probe, "lineCount", lines + 1, 3000, "the timeout writes the line")
            verify(/^hub-resume thawReply=\d+ firstFrame=timeout status=ok$/.test(probe.lastLine), probe.lastLine)
        }

        function test_home_and_whos_playing_write_no_resume_line() {
            start()
            const run = playRacer()
            const frames = fakeFrames()
            const probe = find("hubProbe")
            const lines = probe.lineCount
            openHubAndPause(run.instance)                    // Home leaves the game frozen: no Thaw to time
            goTo("home")
            keyClick(Qt.Key_Return)
            tryVerify(() => !tc.shell.appOpen, 2000, "Home is in front")
            compare(probe.pending, false)
            keyClick(Qt.Key_Return)                          // the Running card resumes: not the Hub's close
            tryVerify(() => run.app.activeFocus, 2000, "the card resumes the game")
            tryVerify(() => recordOf(run.instance).frozen === false)
            compare(probe.pending, false, "a card's Resume is not timed")
            // "Who's playing?" over the game freezes it and thaws it on close: not timed either
            const who = find("whosPlaying")
            who.shown = true
            tryVerify(() => recordOf(run.instance).frozen === true, 2000, "the prompt pauses the game")
            who.shown = false
            tryVerify(() => recordOf(run.instance).frozen === false, 2000, "closing it thaws the game")
            compare(probe.pending, false)
            for (let i = 0; i < 3; ++i)
                present(frames, true)
            wait(50)
            compare(probe.lineCount, lines, "no line for either")
        }

        // The shell-own frame count: a presented frame with no commit of the game since the one before.
        function test_the_shell_counts_only_its_own_frames_and_only_with_the_perf_log() {
            start()
            const frames = fakeFrames()
            const probe = find("hubProbe")
            compare(probe.countFrames, false, "RUYA_PERF_LOG is not set in the tests")
            compare(probe.counting, false, "no counter runs without it")
            for (let i = 0; i < 4; ++i)
                frames.win.frameSwapped()
            compare(probe.ownFrames, 0, "nothing is counted")
            probe.countFrames = true                         // what RUYA_PERF_LOG=1 does
            verify(probe.counting)
            present(frames, false)                           // nothing of the game: the shell drew by itself
            present(frames, false)
            compare(probe.ownFrames, 2)
            present(frames, true)                            // the game's frame: not the shell's own
            compare(probe.ownFrames, 2, "a frame that presents the game's buffer does not count")
            present(frames, false)
            compare(probe.ownFrames, 3)
            // The threaded render loop: a commit lands between a frame's sync and its swap and shows on the
            // next frame, which must not count as the shell's own.
            frames.surface.redraw()
            frames.win.afterSynchronizing()                  // frame N takes the commit before
            frames.surface.redraw()                          // the next one arrives mid-frame
            frames.win.frameSwapped()
            present(frames, false)                           // frame N+1 shows it
            compare(probe.ownFrames, 3, "a commit between sync and swap shows on the next frame")
            probe.countFrames = false
            verify(!probe.counting)
            present(frames, false)
            compare(probe.ownFrames, 3, "switched off: not counted")
            probe.countFrames = true
            Performance.frameSource = null                   // no game in front: Home draws, not counted
            verify(!probe.counting)
        }

        function test_opening_the_hub_freezes_the_game_and_resume_thaws_it() {
            start()
            const run = playRacer()
            verify(!recordOf(run.instance).frozen)
            openHubAndPause(run.instance)
            compare(find("hubCardState").text, "Paused", "under a minute: Paused alone")
            verify(find("hubGameCard").paused)
            keyClick(Qt.Key_Return)                          // Resume
            tryVerify(() => run.app.activeFocus, 2000, "Resume gives the game the focus back")
            verify(!find("systemPanel").open)
            compare(Session.mockCalls(), ["freeze " + run.instance, "thaw " + run.instance])
            tryVerify(() => recordOf(run.instance).frozen === false, 2000, "the game runs again")
        }

        // RUY-1054, ADR-042: the Hub asks to freeze Steam's instance and the service freezes its game
        // too; the sweep must not thaw that game as "frozen behind the Hub's back".
        function test_a_game_frozen_with_its_parent_stays_frozen_and_resume_thaws_both() {
            start()
            const run = playRacer()
            const game = Session.mockStartChild(run.instance, "steam:70")
            verify(game !== "")
            tryVerify(() => recordOf(game) !== undefined && recordOf(game).state === "running")
            openHub()
            tryVerify(() => recordOf(run.instance).frozen === true, 2000, "the parent is frozen")
            tryVerify(() => recordOf(game).frozen === true, 2000, "the game is frozen with it")
            // Give the sweep (every change of the running list) its turns.
            wait(300)
            verify(recordOf(game).frozen, "the sweep leaves the game of an asked parent alone")
            compare(Session.mockCalls(), ["freeze " + game, "freeze " + run.instance])
            keyClick(Qt.Key_Return)                          // Resume
            tryVerify(() => recordOf(run.instance).frozen === false && recordOf(game).frozen === false, 2000,
                      "both run again")
            compare(Session.mockCalls(), ["freeze " + game, "freeze " + run.instance, "thaw " + game, "thaw " + run.instance])
        }

        function test_b_and_guide_thaw_the_game() {
            start()
            const run = playRacer()
            openHubAndPause(run.instance)
            keyClick(Qt.Key_Escape)                          // B
            tryVerify(() => run.app.activeFocus, 2000, "B returns to the game")
            compare(Session.mockCalls(), ["freeze " + run.instance, "thaw " + run.instance])
            tryVerify(() => recordOf(run.instance).frozen === false)

            keyClick(Qt.Key_HomePage)                        // Guide again: frozen again
            tryVerify(() => find("systemActions").activeFocus, 2000, "the Hub opens again")
            tryVerify(() => recordOf(run.instance).frozen === true)
            keyClick(Qt.Key_HomePage)                        // Guide closes it
            tryVerify(() => run.app.activeFocus, 2000, "Guide returns to the game")
            compare(Session.mockCalls(), ["freeze " + run.instance, "thaw " + run.instance,
                                          "freeze " + run.instance, "thaw " + run.instance])
            tryVerify(() => recordOf(run.instance).frozen === false)
        }

        function test_home_keeps_the_game_frozen_until_its_card_resumes_it() {
            start()
            keyClick(Qt.Key_Down)                            // from its card
            const run = playRacer()
            openHubAndPause(run.instance)
            goTo("home")
            keyClick(Qt.Key_Return)
            tryVerify(() => !tc.shell.appOpen, 2000, "Home is in front")
            tryVerify(() => find("homeRow_continue").focused, 2000, "the focus is on the game's card")
            compare(Session.mockCalls(), ["freeze " + run.instance], "Home does not thaw")
            verify(recordOf(run.instance).frozen, "the game stays frozen behind Home")
            keyClick(Qt.Key_Return)                          // Accept on the Running card: resume
            tryVerify(() => run.app.activeFocus, 2000, "the card resumes the game")
            compare(Session.mockCalls(), ["freeze " + run.instance, "thaw " + run.instance])
            tryVerify(() => recordOf(run.instance).frozen === false)
        }

        function test_close_game_thaws_the_game_then_stops_it() {
            start()
            const run = playRacer()
            openHubAndPause(run.instance)
            goTo("closeGame")
            keyClick(Qt.Key_Return)
            tryVerify(() => !tc.shell.appOpen, 2000, "Home is in front")
            compare(Session.mockCalls(), ["freeze " + run.instance, "thaw " + run.instance, "stop " + run.instance])
            tryVerify(() => recordOf(run.instance) === undefined, 2000, "the game quit")
        }

        // ADR-052 (RUY-1551): the paused game is killed from outside (a SIGKILL, the OOM killer) while the
        // Hub is open over it. Its window goes with its process, and ruya-session ends it with AppExited
        // "killed" alone (no FrozenChanged). The Hub drops it: no Resume (no thaw), its game card goes, the
        // focus stays in the Hub, and B then leaves to Home with no Running card for it.
        function test_a_paused_game_killed_from_outside_is_dropped_from_the_hub_with_no_thaw() {
            start()
            const run = playRacer()
            openHubAndPause(run.instance)
            frozenSpy.clear()
            run.app.destroy()
            Session.mockEndFromOutside(run.instance)
            tryVerify(() => recordOf(run.instance) === undefined, 2000, "ListRunning without it")
            tryVerify(() => find("hubGameCard") === null || !find("hubGameCard").visible, 2000,
                      "the Hub shows no card of the game")
            verify(find("systemPanel").open, "the Hub stays open")
            tryVerify(() => find("systemActions").activeFocus, 2000, "the focus stays in the Hub")
            compare(frozenSpy.count, 0, "no FrozenChanged before or after its end")
            compare(Session.mockCalls(), ["freeze " + run.instance], "no Resume: nothing is thawed")
            keyClick(Qt.Key_Escape)                          // B
            tryVerify(() => !find("systemPanel").open, 2000, "B closes the Hub")
            tryVerify(() => find("homePlay").activeFocus, 2000, "Home is in front, Play has the focus")
            verify(!Session.running.some(r => r.instance === run.instance), "no Running card for it")
            compare(Session.mockCalls(), ["freeze " + run.instance], "still nothing thawed")
        }

        function test_switch_to_thaws_the_chosen_game_and_leaves_the_old_one_frozen() {
            start()
            const racer = playRacer()
            const n = launchedSpy.count
            Session.launch("org.example.Puzzle", "p2")
            tryCompare(launchedSpy, "count", n + 1)
            const puzzleInstance = launchedSpy.signalArguments[n][3]
            tryVerify(() => recordOf(puzzleInstance) !== undefined && recordOf(puzzleInstance).state === "running")
            const puzzle = createTemporaryObject(appComponent, host, { appId: "org.example.Puzzle" })
            tc.shell.addApp(puzzle, "p2")
            tryVerify(() => puzzle.activeFocus, 2000, "the newest window is in front")

            openHubAndPause(puzzleInstance)
            goTo("to:org.example.Racer")
            keyClick(Qt.Key_Return)
            tryVerify(() => racer.app.activeFocus, 2000, "Turbo Racer is in front")
            compare(Session.mockCalls(), ["freeze " + puzzleInstance], "Turbo Racer was not frozen: nothing to thaw")
            verify(recordOf(puzzleInstance).frozen, "the old game stays frozen")

            openHub()                                        // over Turbo Racer now
            tryVerify(() => recordOf(racer.instance).frozen === true)
            goTo("to:org.example.Puzzle")
            keyClick(Qt.Key_Return)
            tryVerify(() => puzzle.activeFocus, 2000, "Block Puzzle is in front")
            compare(Session.mockCalls(), ["freeze " + puzzleInstance, "freeze " + racer.instance,
                                          "thaw " + puzzleInstance], "the chosen game is thawed, the old one is not")
            tryVerify(() => recordOf(puzzleInstance).frozen === false)
            verify(recordOf(racer.instance).frozen, "Turbo Racer stays frozen")
        }

        function test_with_the_setting_off_the_hub_neither_freezes_nor_thaws() {
            start()
            DeviceSettings.pauseGamesInHub = false
            const run = playRacer()
            openHub()
            wait(50)                                         // a freeze would be asked synchronously
            compare(Session.mockCalls(), [])
            verify(!find("hubCardState").text.startsWith("Paused"))
            keyClick(Qt.Key_Escape)
            tryVerify(() => run.app.activeFocus, 2000, "B returns to the game")
            compare(Session.mockCalls(), [], "no Thaw either")
            openHub()
            goTo("closeGame")
            keyClick(Qt.Key_Return)
            tryVerify(() => !tc.shell.appOpen, 2000)
            compare(Session.mockCalls(), ["stop " + run.instance], "Close game only stops")
        }

        function test_a_failed_freeze_leaves_the_hub_open_and_shows_no_paused() {
            start()
            const run = playRacer()
            Session.mockFailFreeze(true)
            openHub()
            tryCompare(freezeSpy, "count", 1)
            compare(freezeSpy.signalArguments[0][0], run.instance)
            compare(freezeSpy.signalArguments[0][1], "failed")
            verify(find("systemPanel").open, "the Hub stays open")
            verify(find("systemActions").activeFocus, "with the focus")
            verify(find("quickMenuItem_resume").focused)
            compare(find("hubCardState").text, "Just started", "nothing is shown as paused")
            verify(!recordOf(run.instance).frozen, "the game keeps running")
            compare(frozenSpy.count, 0)
            keyClick(Qt.Key_Escape)
            tryVerify(() => run.app.activeFocus, 2000)
            compare(Session.mockCalls(), ["freeze " + run.instance], "no Thaw for a game that was never frozen")
        }

        function test_the_setting_is_in_system_settings_and_on_by_default() {
            start()
            verify(DeviceSettings.pauseGamesInHub, "on by default")
            keyClick(Qt.Key_Up)                              // the section nav
            for (let i = 0; i < 5; ++i)
                keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)                          // Settings
            tryCompare(tc.shell, "currentPage", "settings")
            const list = find("categoryList")
            tryVerify(() => list.activeFocus, 2000, "category list has focus")
            for (let i = 0; i < 20 && list.currentItem.objectName !== "category_system"; ++i)
                keyClick(Qt.Key_Down)
            compare(list.currentItem.objectName, "category_system")
            keyClick(Qt.Key_Right)
            tryVerify(() => find("paneSystem").activeFocus, 2000, "System pane has focus")
            const row = find("rowPauseGames")
            for (let i = 0; i < 20 && !row.activeFocus; ++i)
                keyClick(Qt.Key_Down)
            verify(row.activeFocus, "the row is reachable with Down")
            compare(row.label, "Pause games when Ruya Hub opens")
            verify(row.checked)
            keyClick(Qt.Key_Return)
            tryVerify(() => !DeviceSettings.pauseGamesInHub, 2000, "Accept turns it off")
            verify(!row.checked)
            verify(row.activeFocus, "the focus stays on the row")
            keyClick(Qt.Key_Return)
            tryVerify(() => DeviceSettings.pauseGamesInHub, 2000, "and on again")
            verify(row.checked)
            keyClick(Qt.Key_Escape)                          // Back leaves the pane
            tryVerify(() => list.activeFocus, 2000, "Back returns to the categories")
        }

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

        // Review (T-457 round 2): Switch profile from the Hub over a frozen game, then the same profile
        // signs in again: the game is in front and runs (a Thaw was seen), not frozen without "Paused".
        // T-165 (RUY-87): until then the game is frozen. Before, it ran on behind the picker (freezing a
        // locked profile's apps was not built, RUY-539), and this test only checked the return. The Hub
        // closes first (its Thaw), then the profile locks and the service freezes the game: the final
        // state behind the picker is frozen, whatever the order of the two.
        function test_switch_profile_from_the_hub_then_signing_back_in_thaws_the_game() {
            start()
            const run = playRacer()
            openHubAndPause(run.instance)
            goTo("switch")
            keyClick(Qt.Key_Return)
            tryCompare(Profiles, "activeProfile", "")
            tryVerify(() => recordOf(run.instance).frozen === true, 2000, "frozen behind the picker")
            compare(Session.mockCalls(), ["freeze " + run.instance, "thaw " + run.instance, "freeze " + run.instance],
                    "the Hub's Thaw, then the freeze of the profile that left")
            verify(!run.app.visible, "the game is hidden")
            tryVerify(() => find("profileList").activeFocus, 2000, "the picker has the focus")
            signInAda()
            tryVerify(() => run.app.activeFocus, 2000, "the game is in front again")
            verify(run.app.visible)
            tryVerify(() => recordOf(run.instance).frozen === false, 2000, "and runs")
            compare(Session.mockCalls(), ["freeze " + run.instance, "thaw " + run.instance, "freeze " + run.instance,
                                          "thaw " + run.instance], "the sweep's Thaw at the sign-in")
        }

        // T-165 (RUY-87, ADR-004): a profile switch freezes the profile's apps and hides them; another
        // profile sees none of them; the profile that signs in again gets its game back, running, in
        // front and focused. Without the Hub: lock, Player One signs in, lock, Ada signs in.
        function test_a_profile_switch_freezes_the_game_and_signing_back_in_brings_it_back() {
            start()
            const run = playRacer()
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tryVerify(() => recordOf(run.instance).frozen === true, 2000, "frozen as Ada leaves")
            Profiles.switchTo("p1", "1234")
            tryCompare(Profiles, "activeProfile", "p1")
            tryVerify(() => find("homePlay").activeFocus, 2000, "Player One starts at Home")
            verify(recordOf(run.instance).frozen === true, "Ada's game stays frozen for Player One")
            compare(recordOf(run.instance).state, "running", "listed as running, frozen")
            verify(!run.app.visible, "no app item is visible")
            verify(!tc.shell.appOpen)
            verify(tc.shell.appRunning, "a frozen app still counts as running for the nightly restart (T-154)")
            verify(!run.app.activeFocus)
            compare(Session.mockCalls(), ["freeze " + run.instance], "frozen once")
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            compare(Session.mockCalls(), ["freeze " + run.instance], "Player One leaving asks nothing of Ada's game")
            signInAda()
            tryVerify(() => recordOf(run.instance).frozen === false, 2000, "running again")
            tryVerify(() => run.app.activeFocus, 2000, "in front and focused")
            verify(run.app.visible)
            verify(tc.shell.appOpen)
            compare(Session.mockCalls(), ["freeze " + run.instance, "thaw " + run.instance])
        }

        // Review (T-457 round 2): a game left frozen when the shell restarted (nobody in the new shell
        // asked for it) is thawed as soon as its profile signs in, so it can end or be resumed.
        function test_a_game_left_frozen_before_a_shell_restart_is_thawed_at_sign_in() {
            Profiles.switchTo("p2", "")
            tryCompare(Profiles, "activeProfile", "p2")
            const n = launchedSpy.count
            Session.launch("org.example.Racer", "p2")
            tryCompare(launchedSpy, "count", n + 1)
            const instance = launchedSpy.signalArguments[n][3]
            tryVerify(() => recordOf(instance) !== undefined && recordOf(instance).state === "running")
            Session.freeze(instance)                         // the old shell's Hub
            tryVerify(() => recordOf(instance).frozen === true)
            start()                                          // a new shell: locks, then Ada signs in
            tryVerify(() => recordOf(instance).frozen === false, 2000, "thawed after the sign-in")
            compare(Session.mockCalls(), ["freeze " + instance, "thaw " + instance])
        }

        // ADR-051 (RUY-1548): a game that slept frozen is not the sweep's, even for a shell that starts after
        // the wake (no Thaw answered "sleeping" to learn it from): the record's frozenBy "sleep" makes it the
        // Hub's to resume, and it stays frozen until the player does.
        function test_a_game_that_slept_frozen_before_a_shell_restart_stays_frozen() {
            Profiles.switchTo("p2", "")
            tryCompare(Profiles, "activeProfile", "p2")
            const n = launchedSpy.count
            Session.launch("org.example.Racer", "p2")
            tryCompare(launchedSpy, "count", n + 1)
            const instance = launchedSpy.signalArguments[n][3]
            tryVerify(() => recordOf(instance) !== undefined && recordOf(instance).state === "running")
            Session.mockSleep()
            Session.mockWake()
            tryVerify(() => recordOf(instance).frozen && recordOf(instance).frozenBy === "sleep")
            start()                                         // a new shell: locks, then Ada signs in
            tryVerify(() => Profiles.activeProfile === "p2" && find("hubPause").asked.indexOf(instance) >= 0, 2000,
                      "the new shell's sweep adopted it")
            verify(recordOf(instance).frozen, "still frozen")
            compare(Session.mockCalls(), ["freeze " + instance], "no Thaw")
        }

        // Review (T-457 round 2): a refused Thaw says so, the game stays frozen, and the next Hub over it
        // thaws it when it closes.
        function test_a_failed_thaw_toasts_and_the_next_close_tries_again() {
            start()
            const run = playRacer()
            openHubAndPause(run.instance)
            Session.mockFailThaw(true)
            keyClick(Qt.Key_Escape)
            tryVerify(() => run.app.activeFocus, 2000)
            tryVerify(() => toastTexts().includes("Could not resume the game"), 2000, "a warning toast")
            const resumeToast = Array.from({ length: Notifications.model.count }, (v, i) => Notifications.model.get(i))
                                     .find(t => t.text === "Could not resume the game")
            compare(resumeToast.detail, "Open Ruya Hub and choose Resume.", "with what to do")
            verify(recordOf(run.instance).frozen, "still frozen")
            Session.mockFailThaw(false)
            openHub()
            tryVerify(() => find("hubCardState").text.startsWith("Paused"), 2000, "the game card says Paused again")   // a reply, not an instant (T-463: flaky at the short motion scale)
            keyClick(Qt.Key_Escape)
            tryVerify(() => recordOf(run.instance).frozen === false, 2000, "the second close thaws it")
            compare(Session.mockCalls(), ["freeze " + run.instance, "thaw " + run.instance, "thaw " + run.instance],
                    "the second Freeze is a no-op (the game is frozen already), two Thaws")
        }

        // ---- A frozen game stays frozen behind another one (T-464) ------------------------------------

        // The Racer frozen by the Hub and left behind Home: returns { app, instance }.
        function racerFrozenBehindHome() {
            keyClick(Qt.Key_Down)                            // from its card
            const run = playRacer()
            openHubAndPause(run.instance)
            goTo("home")
            keyClick(Qt.Key_Return)
            tryVerify(() => !tc.shell.appOpen, 2000, "Home is in front")
            tryVerify(() => find("homeRow_continue").focused, 2000, "the focus is on the game card")
            verify(recordOf(run.instance).frozen, "the game stays frozen behind Home")
            return run
        }

        // Launches `appId` through Play's path; returns the instance once it runs.
        function launchOther(appId, title) {
            const n = launchedSpy.count
            tc.shell.launchApp(appId, title, "")
            tryCompare(launchedSpy, "count", n + 1)
            const instance = launchedSpy.signalArguments[n][3]
            verify(instance !== "")
            tryVerify(() => recordOf(instance) !== undefined && recordOf(instance).state === "running")
            return instance
        }

        // The study on the Dell: pygame closes its first window and opens a second. The frozen game
        // behind Home was the last shown app, so it became the front app, was thawed, and ran on unseen.
        function test_a_recreated_window_does_not_thaw_the_frozen_game_behind_it() {
            start()
            const racer = racerFrozenBehindHome()
            const puzzleInstance = launchOther("org.example.Puzzle", "Block Puzzle")
            const first = createTemporaryObject(appComponent, host, { appId: "org.example.Puzzle" })
            tc.shell.addApp(first, "p2")
            tryVerify(() => first.activeFocus, 2000, "the first window is in front")
            tc.shell.removeApp(first)                        // the window goes before the second one opens
            first.destroy()
            tryVerify(() => !tc.shell.appOpen, 2000, "the frozen game is not the front app: Home shows")
            verify(tc.shell.focusedApp === null)
            verify(!racer.app.activeFocus, "the frozen game has no focus")
            tryVerify(() => find("homeRow_continue").focused || find("homePlay").activeFocus, 2000, "the focus is on Home")
            wait(100)
            verify(recordOf(racer.instance).frozen, "the game is still frozen")
            compare(Session.mockCalls(), ["freeze " + racer.instance], "no Thaw was sent")

            const second = createTemporaryObject(appComponent, host, { appId: "org.example.Puzzle" })
            tc.shell.addApp(second, "p2")
            tryVerify(() => second.activeFocus, 2000, "the second window is in front")
            verify(tc.shell.appOpen)
            wait(100)
            verify(recordOf(racer.instance).frozen, "the game is still frozen behind it")
            compare(Session.mockCalls(), ["freeze " + racer.instance])
            verify(recordOf(puzzleInstance) !== undefined)
        }

        // A starting game keeps starting under the Hub and is paused as its window comes (02 §1.4b, RUY-2116).
        function test_a_window_that_arrives_under_the_open_hub_is_frozen() {
            start()
            const instance = launchOther("org.example.Puzzle", "Block Puzzle")
            openHub()
            compare(Session.mockCalls(), [], "no app in front yet")
            const app = createTemporaryObject(appComponent, host, { appId: "org.example.Puzzle" })
            tc.shell.addApp(app, "p2")
            tryVerify(() => recordOf(instance).frozen === true, 2000, "it is paused as it comes")
            verify(find("systemPanel").open && !app.activeFocus, "under the Hub")
            keyClick(Qt.Key_Escape)
            tryVerify(() => app.activeFocus && recordOf(instance).frozen === false, 2000, "and goes on with the Hub closed")
            compare(Session.mockCalls(), ["freeze " + instance, "thaw " + instance])
        }

        // A window of `appId` that comes and is shown: the item.
        function windowComes(appId) {
            const app = createTemporaryObject(appComponent, host, { appId: appId })
            tc.shell.addApp(app, "p2")
            return app
        }

        // RUY-2285: a Windows game's setup opens and closes windows for minutes. One of them under the Hub paused the game,
        // and with that window gone no Resume reached it: it stood still for good.
        function test_a_starting_game_whose_window_closes_under_the_hub_starts_on() {
            start()
            const instance = launchOther("org.example.Puzzle", "Block Puzzle")
            openHub()                                        // over the launch splash
            const setup = windowComes("org.example.Puzzle")
            tryVerify(() => recordOf(instance).frozen === true, 2000, "paused with its setup window")
            setup.destroy()
            tryVerify(() => recordOf(instance).frozen === false, 2000, "it starts on with no window left")
            verify(find("systemPanel").open, "under the open Hub")
            compare(Session.mockCalls(), ["freeze " + instance, "thaw " + instance])
            const game = windowComes("org.example.Puzzle")
            tryVerify(() => recordOf(instance).frozen === true, 2000, "paused again as its next window comes")
            tryVerify(() => find("hubCardState").text.startsWith("Paused"), 2000, "and the Hub says so")
            keyClick(Qt.Key_Escape)
            tryVerify(() => game.activeFocus && recordOf(instance).frozen === false, 2000, "B resumes it")
        }

        // The window closed as fast as it came: the Freeze is still on its way (the VM's run, 2 ms).
        function test_a_window_that_only_flashes_under_the_hub_leaves_the_game_running() {
            start()
            const instance = launchOther("org.example.Puzzle", "Block Puzzle")
            openHub()
            const setup = windowComes("org.example.Puzzle")
            tryVerify(() => Session.mockCalls().length > 0 || freezeSpy.count > 0, 2000, "the Freeze went out")
            tc.shell.removeApp(setup)
            setup.destroy()
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("homePlay").activeFocus, 2000, "Home")
            tryVerify(() => freezeSpy.count === 1 && recordOf(instance).frozen === false, 2000, "the game runs")
            wait(100)
            compare(recordOf(instance).frozen, false)
        }

        // The splash goes as the main window comes: the game has a window all along, so it is not thawed in between.
        function test_a_window_replaced_at_once_under_the_hub_leaves_the_game_paused() {
            start()
            const instance = launchOther("org.example.Puzzle", "Block Puzzle")
            openHub()
            const splash = windowComes("org.example.Puzzle")
            tryVerify(() => recordOf(instance).frozen === true, 2000, "paused with its splash")
            tc.shell.removeApp(splash)
            splash.destroy()
            windowComes("org.example.Puzzle")
            wait(100)
            compare(Session.mockCalls(), ["freeze " + instance])
            verify(recordOf(instance).frozen, "still paused")
        }

        // A window whose app is not known may be the paused game's: the game waits on.
        function test_a_paused_game_waits_while_a_windows_app_is_unknown() {
            start()
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            tryCompare(launchedSpy, "count", 1)
            const instance = launchedSpy.signalArguments[0][3]
            tryVerify(() => recordOf(instance) !== undefined && recordOf(instance).state === "running")
            const app = windowComes("")                      // names no app: the only one that runs
            tryVerify(() => app.activeFocus, 2000)
            openHubAndPause(instance)
            goTo("home")
            keyClick(Qt.Key_Return)
            tryVerify(() => !tc.shell.appOpen, 2000, "Home is in front")
            Session.launch("org.example.Painter", "p2")      // two that run: whose window it is cannot be told
            tryVerify(() => Session.running.length === 2 && Session.running.every(r => r.state === "running"), 2000)
            wait(100)
            verify(recordOf(instance).frozen, "the game is still paused")
            compare(Session.mockCalls(), ["freeze " + instance])
        }

        // Signed out its window is not the shell's to show, but the game still has one: it waits on.
        function test_a_game_paused_behind_home_waits_through_a_sign_out() {
            start()
            const run = racerFrozenBehindHome()
            const calls = Session.mockCalls()
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            signInAda()
            tryVerify(() => tc.shell.shownApps.length === 1, 2000, "its window is back behind Home")
            wait(100)
            verify(recordOf(run.instance).frozen, "the game is still paused")
            compare(Session.mockCalls().filter(c => c.startsWith("thaw")), calls.filter(c => c.startsWith("thaw")))
        }

        // ADR-051: what the sleep froze waits for the player, also with no window; its card and "Switch to" resume it.
        function test_a_starting_game_that_slept_before_its_window_came_resumes_data() {
            return [{ tag: "card", resume: () => tc.shell.launchApp("org.example.Puzzle", "Block Puzzle", "") },
                    { tag: "switch to", resume: () => tc.shell.switchToApp("org.example.Puzzle") }]
        }
        function test_a_starting_game_that_slept_before_its_window_came_resumes(data) {
            start()
            const instance = launchOther("org.example.Puzzle", "Block Puzzle")
            const setup = windowComes("org.example.Puzzle")
            tryVerify(() => setup.activeFocus, 2000)
            tc.shell.removeApp(setup)
            setup.destroy()
            Session.mockSleep()
            tryVerify(() => recordOf(instance).frozenBy === "sleep", 2000)
            Session.mockWake()
            wait(100)
            launchOther("org.example.Painter", "Painter")
            const other = windowComes("org.example.Painter")
            tryVerify(() => other.activeFocus, 2000)
            wait(100)
            compare(Session.mockCalls(), ["freeze " + instance], "neither the wake nor another app's window thaws it")
            data.resume()
            tryVerify(() => recordOf(instance).frozen === false, 2000, "the player's act does")
            compare(Session.mockCalls(), ["freeze " + instance, "thaw " + instance])
        }

        // "Switch to" an app that runs closes the Hub at once: the app is not paused for that moment.
        function test_switch_to_a_running_app_does_not_freeze_it() {
            start()
            DeviceSettings.pauseGamesInHub = false
            playRacer()
            launchOther("org.example.Puzzle", "Block Puzzle")
            const other = createTemporaryObject(appComponent, host, { appId: "org.example.Puzzle" })
            tc.shell.addApp(other, "p2")
            tryVerify(() => other.activeFocus, 2000)
            tc.shell.focusApp(tc.shell.windowOf("org.example.Racer").item)
            openHub()
            DeviceSettings.pauseGamesInHub = true            // now: the Hub found both running
            tc.shell.switchToApp("org.example.Puzzle")
            tryVerify(() => other.activeFocus, 2000)
            wait(50)
            compare(Session.mockCalls(), [])
        }

        function test_a_game_that_crashes_at_start_leaves_the_frozen_game_frozen_and_shows_home() {
            start()
            const racer = racerFrozenBehindHome()
            tc.shell.launchApp("crashy", "Crashy", "")
            // Session1 starts it once Input has answered PreparePads (RUY-837); its window comes after that.
            tryVerify(() => tc.shell.launchState && tc.shell.launchState.started, 2000, "the launch has started")
            const app = createTemporaryObject(appComponent, host, { appId: "crashy" })
            tc.shell.addApp(app, "p2")                       // its window comes, and the game dies
            tryVerify(() => toastTexts().includes("crashy crashed"), 3000)
            tc.shell.removeApp(app)
            app.destroy()
            tryVerify(() => !tc.shell.appOpen, 2000, "Home shows, not the frozen game")
            tryVerify(() => find("homeRow_continue").focused || find("homePlay").activeFocus, 2000)
            wait(100)
            verify(recordOf(racer.instance).frozen, "the game is still frozen")
            compare(Session.mockCalls(), ["freeze " + racer.instance], "no Thaw was sent")
        }

        function test_a_game_that_cannot_start_leaves_the_frozen_game_frozen_and_shows_home() {
            start()
            const racer = racerFrozenBehindHome()
            tc.shell.launchApp("nolaunch", "No Launch", "")
            tryVerify(() => find("launchSplash").shown)
            tryCompare(find("launchSplash"), "shown", false)
            tryVerify(() => toastTexts().includes("No Launch could not start"), 2000)
            verify(!tc.shell.appOpen, "Home shows")
            wait(100)
            verify(recordOf(racer.instance).frozen, "the game is still frozen")
            compare(Session.mockCalls(), ["freeze " + racer.instance])
        }

        function test_the_player_can_still_resume_the_frozen_game_from_its_card() {
            start()
            const racer = racerFrozenBehindHome()
            launchOther("org.example.Puzzle", "Block Puzzle")
            const first = createTemporaryObject(appComponent, host, { appId: "org.example.Puzzle" })
            tc.shell.addApp(first, "p2")
            tc.shell.removeApp(first)
            first.destroy()
            tryVerify(() => !tc.shell.appOpen, 2000)
            tc.shell.focusApp(racer.app)                     // what Accept on the Running card does
            tryVerify(() => racer.app.activeFocus, 2000, "the card brings the game back")
            tryVerify(() => recordOf(racer.instance).frozen === false, 2000, "and it runs again")
            compare(Session.mockCalls(), ["freeze " + racer.instance, "thaw " + racer.instance])
        }

        // The belt: something else thaws the frozen game while another game is in front.
        function test_a_frozen_game_thawed_by_something_else_is_frozen_again_while_another_is_in_front() {
            start()
            const racer = racerFrozenBehindHome()
            launchOther("org.example.Puzzle", "Block Puzzle")
            const puzzle = createTemporaryObject(appComponent, host, { appId: "org.example.Puzzle" })
            tc.shell.addApp(puzzle, "p2")
            tryVerify(() => puzzle.activeFocus, 2000, "Block Puzzle is in front")
            Session.thaw(racer.instance)                     // not HubPause: a stray Thaw
            tryVerify(() => Session.mockCalls().filter(c => c === "freeze " + racer.instance).length === 2, 2000,
                      "frozen again")
            tryVerify(() => recordOf(racer.instance).frozen === true, 2000)
            verify(puzzle.activeFocus)
            compare(Session.mockCalls(), ["freeze " + racer.instance, "thaw " + racer.instance, "freeze " + racer.instance])
        }

        // The belt does not undo a Thaw HubPause sends itself (the Running card's Resume).
        function test_the_belt_leaves_a_resumed_game_alone() {
            start()
            const racer = racerFrozenBehindHome()
            keyClick(Qt.Key_Return)                          // the Running card resumes it
            tryVerify(() => racer.app.activeFocus, 2000)
            tryVerify(() => recordOf(racer.instance).frozen === false, 2000)
            wait(100)
            compare(Session.mockCalls(), ["freeze " + racer.instance, "thaw " + racer.instance])
        }

        // ---- The sleep (ADR-051, RUY-1548): an app is never running when the machine sleeps ---------
        // Session.mockSleep / mockWake stand in for logind's PrepareForSleep(true) / (false) as ruya-session
        // follows them: every running app frozen ("sleep"), Thaw "sleeping" until the wake, nothing thawed by it.

        // Hub > Power > Sleep, which does not ask for an open game: the Hub stays open (its close would thaw the game as the system
        // sleeps), back on its first row.
        function suspendFromTheHub() {
            goTo("panel:power")
            keyClick(Qt.Key_Return)
            tryCompare(find("systemPanel"), "powerMode", true)
            keyClick(Qt.Key_Return)                          // Sleep, the first choice
            tryCompare(Power, "lastAction", "suspend")
            verify(!find("overlayPowerConfirm").shown)
            verify(find("systemPanel").open, "the Hub stays open over the game")
            compare(find("systemPanel").powerMode, false, "on the Hub's first row again")
            tryVerify(() => find("quickMenuItem_resume").focused, 2000, "the focus is on Resume")
        }

        // The wake leaves the game frozen and sends no Thaw; Resume thaws it and gives it the focus back.
        function wakeAndResume(run, callsBefore) {
            Session.mockWake()
            wait(100)                                        // the sweep's turns: it must not thaw the game
            verify(recordOf(run.instance).frozen, "the wake thaws nothing")
            compare(Session.mockCalls(), callsBefore, "no Thaw before the player's Resume")
            verify(find("systemPanel").open && find("quickMenuItem_resume").focused, "the Hub waits on Resume")
            keyClick(Qt.Key_Return)                          // Resume
            tryVerify(() => run.app.activeFocus, 2000, "Resume gives the game the focus back")
            compare(Session.mockCalls(), callsBefore.concat(["thaw " + run.instance]))
            tryVerify(() => recordOf(run.instance).frozen === false, 2000, "the game runs again")
        }

        function test_hub_suspend_sends_no_thaw_and_resume_after_the_wake_thaws() {
            start()
            const run = playRacer()
            openHubAndPause(run.instance)
            suspendFromTheHub()
            wait(100)
            compare(Session.mockCalls(), ["freeze " + run.instance], "the suspend thaws nothing")
            Session.mockSleep()                              // frozen already: it keeps its reason
            wait(50)
            compare(recordOf(run.instance).frozenBy, "pause")
            wakeAndResume(run, ["freeze " + run.instance])
        }

        function test_with_the_setting_off_the_sleep_freezes_the_game_and_resume_after_the_wake_thaws() {
            start()
            DeviceSettings.pauseGamesInHub = false
            const run = playRacer()
            openHub()
            suspendFromTheHub()
            compare(Session.mockCalls(), [], "nothing paused the game before the sleep")
            Session.mockSleep()
            tryVerify(() => recordOf(run.instance).frozen === true, 2000, "the sleep froze the game")
            compare(recordOf(run.instance).frozenBy, "sleep")
            wakeAndResume(run, ["freeze " + run.instance])
        }

        // The idle stage's suspend (IdleClock calls Power.suspend with the game in front, no Hub): the game
        // sleeps frozen and the player wakes to the Hub over it.
        function test_a_game_in_front_that_slept_frozen_wakes_under_the_hub() {
            start()
            const run = playRacer()
            verify(!find("systemPanel").open)
            Session.mockSleep()
            tryVerify(() => find("systemPanel").open, 2000, "the Hub opens over the game")
            tryVerify(() => find("quickMenuItem_resume").focused, 2000, "on Resume")
            tryVerify(() => find("hubCardState").text.startsWith("Paused"), 2000, "the game card says Paused")
            compare(Session.mockCalls(), ["freeze " + run.instance], "no Freeze of the Hub's own on top")
            wakeAndResume(run, ["freeze " + run.instance])
        }

        // A Resume that crosses the sleep (the Thaw served after the sleep's freeze) is answered "sleeping":
        // the game stays frozen and the Hub comes back over it.
        function test_a_resume_answered_sleeping_brings_the_hub_back() {
            start()
            const run = playRacer()
            openHubAndPause(run.instance)
            Session.mockSleep()
            keyClick(Qt.Key_Return)                          // Resume, as the system goes to sleep
            tryVerify(() => find("systemPanel").open && find("quickMenuItem_resume").focused, 2000,
                      "the Hub is back over the game")
            verify(recordOf(run.instance).frozen)
            compare(Session.mockCalls(), ["freeze " + run.instance], "the Thaw did nothing")
            wakeAndResume(run, ["freeze " + run.instance])
        }

        // RUY-2258: the sleep freezes a Steam game and never Steam (ADR-042). An X11 game's window counts as Steam's own, a
        // Wayland game's as the game, so the instance in front is either of the two. steamGame(own): Steam runs, its game
        // with it, and the game's window is in front: { steam, game, app }.
        function steamWindows() {
            return [{ tag: "x11", own: false }, { tag: "wayland", own: true }]
        }
        function steamGame(own) {
            const steamId = "com.valvesoftware.Steam"
            Session.launch(steamId, "p2")
            tryVerify(() => Session.running.some(r => r.appId === steamId && r.state === "running"), 2000)
            const steam = Session.running.find(r => r.appId === steamId).instance
            const game = Session.mockStartChild(steam, "steam:70")
            tryVerify(() => recordOf(game) !== undefined && recordOf(game).state === "running", 2000)
            return { steam: steam, game: game, app: steamWindow(own ? game : steam) }
        }
        function steamWindow(instance) {
            const app = createTemporaryObject(pidAppComponent, host, { appId: "com.valvesoftware.Steam", pid: Session.mockPidOf(instance) })
            tc.shell.addApp(app, "p2")
            tryVerify(() => tc.shell.recordOf(app).instance === instance, 2000, "the shell knows the window's instance")
            return app
        }
        function homeOverIt() {
            openHub()
            goTo("home")
            keyClick(Qt.Key_Return)
            tryVerify(() => !tc.shell.appOpen, 2000, "Home is in front")
        }
        function verifyItRunsOn(run) {
            tryVerify(() => run.app.activeFocus && !recordOf(run.game).frozen, 2000, "the game is back in front")
            wait(300)                                        // the belt's turns
            verify(!recordOf(run.game).frozen, "and it is not frozen again")
            verify(!recordOf(run.steam).frozen, "Steam runs too")
            verify(!tc.shell.appFrozen(tc.shell.recordOf(run.app)), "its window is no paused game's")
        }

        function test_a_steam_game_that_slept_frozen_wakes_under_the_hub_and_resumes_data() { return steamWindows() }
        function test_a_steam_game_that_slept_frozen_wakes_under_the_hub_and_resumes(data) {
            start()
            const run = steamGame(data.own)
            tryVerify(() => run.app.activeFocus, 2000)
            Session.mockSleep()
            tryVerify(() => find("systemPanel").open && find("quickMenuItem_resume").focused, 2000, "the Hub opens over it, on Resume")
            verify(recordOf(run.game).frozen && !recordOf(run.steam).frozen, "the game alone is frozen")
            verify(tc.shell.appFrozen(tc.shell.recordOf(run.app)), "its window is a paused game's")
            Session.mockWake()
            keyClick(Qt.Key_Return)                          // Resume
            verifyItRunsOn(run)
            compare(Session.mockCalls(), ["freeze " + run.game, "thaw " + run.game])
        }

        // Its Running card's Accept is launchApp(): the mock's Library has no Steam item, so there is no card to press.
        function test_a_steam_game_behind_home_sleeps_frozen_and_comes_back_data() {
            return [{ tag: "x11", own: false, pause: false }, { tag: "wayland", own: true, pause: false },
                    { tag: "x11, paused by the Hub", own: false, pause: true }, { tag: "wayland, paused by the Hub", own: true, pause: true }]
        }
        function test_a_steam_game_behind_home_sleeps_frozen_and_comes_back(data) {
            start()
            DeviceSettings.pauseGamesInHub = data.pause
            const run = steamGame(data.own)
            homeOverIt()
            Session.mockSleep()
            tryVerify(() => recordOf(run.game).frozen, 2000)
            Session.mockWake()
            wait(200)
            verify(recordOf(run.game).frozen && !find("systemPanel").open, "it waits behind Home")
            tc.shell.launchApp("com.valvesoftware.Steam", "Steam", "")
            verifyItRunsOn(run)
        }

        // A change of profile freezes Steam itself as well (ADR-046 point 2). Back again, the game still waits behind Home.
        function test_a_steam_game_that_slept_behind_home_waits_through_a_change_of_profile_data() { return steamWindows() }
        function test_a_steam_game_that_slept_behind_home_waits_through_a_change_of_profile(data) {
            start()
            DeviceSettings.pauseGamesInHub = false
            const run = steamGame(data.own)
            homeOverIt()
            Session.mockSleep()
            tryVerify(() => recordOf(run.game).frozen, 2000)
            Session.mockWake()
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tryVerify(() => recordOf(run.steam).frozen, 2000, "Steam is frozen with its profile away")
            signInAda()
            wait(300)
            verify(!tc.shell.appOpen, "Home is in front")
            verify(recordOf(run.game).frozen, "the game still waits")
            tc.shell.launchApp("com.valvesoftware.Steam", "Steam", "")
            verifyItRunsOn(run)
        }

        // In front when the profile changed: both run again when it is back.
        function test_a_steam_game_in_front_runs_again_when_its_profile_is_back_data() { return steamWindows() }
        function test_a_steam_game_in_front_runs_again_when_its_profile_is_back(data) {
            start()
            const run = steamGame(data.own)
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tryVerify(() => recordOf(run.steam).frozen && recordOf(run.game).frozen, 2000)
            signInAda()
            verifyItRunsOn(run)
        }

        // A game that was starting gets a window of its own under Steam's Hub: it is paused there too. (An X11 one is not,
        // RUY-2267: its window counts as Steam's.)
        function test_a_starting_steam_game_is_paused_under_the_open_hub() {
            start()
            const steamId = "com.valvesoftware.Steam"
            Session.launch(steamId, "p2")
            tryVerify(() => Session.running.some(r => r.appId === steamId && r.state === "running"), 2000)
            const steam = Session.running.find(r => r.appId === steamId).instance
            const app = steamWindow(steam)
            tryVerify(() => app.activeFocus, 2000)
            openHub()
            wait(200)
            const game = Session.mockStartChild(steam, "steam:70")
            tryVerify(() => recordOf(game) !== undefined && recordOf(game).state === "running", 2000)
            const win = steamWindow(game)
            tryVerify(() => recordOf(game).frozen, 2000, "paused under the Hub")
            keyClick(Qt.Key_Escape)
            verifyItRunsOn({ steam: steam, game: game, app: win })
        }

        // The Resume of a Steam game is timed by the answer that comes: its Thaw is asked for Steam.
        function test_the_resume_of_a_steam_game_is_timed_data() { return steamWindows() }
        function test_the_resume_of_a_steam_game_is_timed(data) {
            start()
            const run = steamGame(data.own)
            tryVerify(() => run.app.activeFocus, 2000)
            const frames = fakeFrames()
            const probe = find("hubProbe")
            openHub()
            tryVerify(() => recordOf(run.game).frozen, 2000)
            const lines = probe.lineCount
            keyClick(Qt.Key_Return)
            presentUntil(frames, probe, lines + 1)
            verify(/^hub-resume thawReply=\d+ firstFrame=\d+ status=ok$/.test(probe.lastLine), probe.lastLine)
        }

        // Two games with windows of their own: Resume of one brings Steam back under it, also when a change of profile froze Steam.
        function test_two_steam_games_that_slept_behind_home_come_back_together() {
            start()
            DeviceSettings.pauseGamesInHub = false
            const run = steamGame(true)
            const second = Session.mockStartChild(run.steam, "steam:80")
            tryVerify(() => recordOf(second) !== undefined && recordOf(second).state === "running", 2000)
            homeOverIt()
            Session.mockSleep()
            tryVerify(() => recordOf(run.game).frozen && recordOf(second).frozen, 2000)
            Session.mockWake()
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tryVerify(() => recordOf(run.steam).frozen, 2000)
            signInAda()
            wait(300)
            verify(recordOf(run.game).frozen && recordOf(second).frozen, "both wait")
            tc.shell.launchApp("com.valvesoftware.Steam", "Steam", "")
            verifyItRunsOn(run)
            verify(!recordOf(second).frozen, "the other one too")
        }

        // B as the console goes to sleep: the Thaw is refused ("sleeping"), and the Hub is over the frozen game again.
        function test_a_resume_that_crosses_the_sleep_leaves_the_hub_over_a_steam_game_data() {
            return [{ tag: "x11", own: false, under: false }, { tag: "wayland", own: true, under: false },
                    { tag: "its window came under Steam's Hub", own: false, under: true }]
        }
        function test_a_resume_that_crosses_the_sleep_leaves_the_hub_over_a_steam_game(data) {
            start()
            const run = steamGame(data.own)
            openHub()
            tryVerify(() => recordOf(run.game).frozen, 2000)
            if (data.under)
                run.app = steamWindow(run.game)
            Session.mockSleep()
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("systemPanel").open && find("quickMenuItem_resume").focused, 2000, "the Hub is back, on Resume")
            verify(recordOf(run.game).frozen)
            Session.mockWake()
            keyClick(Qt.Key_Return)
            verifyItRunsOn(run)
        }

        // The belt holds a game that was frozen already when it became this object's again: after a Thaw that failed, and
        // after one the sleep refused.
        function test_the_belt_holds_a_game_whose_thaw_did_not_come_data() {
            return [{ tag: "failed", sleeps: false }, { tag: "sleeping", sleeps: true }]
        }
        function test_the_belt_holds_a_game_whose_thaw_did_not_come(data) {
            start()
            const run = playRacer()
            openHubAndPause(run.instance)
            if (data.sleeps) {
                Session.mockSleep()
                keyClick(Qt.Key_Escape)
                tryVerify(() => find("systemPanel").open && find("quickMenuItem_resume").focused, 2000, "the Hub is back")
                Session.mockWake()
                goTo("home")
                keyClick(Qt.Key_Return)
                tryVerify(() => !tc.shell.appOpen, 2000)
            } else {
                Session.mockFailThaw(true)
                keyClick(Qt.Key_Escape)
                Session.launch("com.valvesoftware.Steam", "p2")     // the list changes while nobody holds the game
                tryVerify(() => Session.running.some(r => r.appId === "com.valvesoftware.Steam" && r.state === "running"), 2000)
                wait(200)
                verify(recordOf(run.instance).frozen, "every Thaw failed")
                Session.mockFailThaw(false)
                homeOverIt()
            }
            wait(100)
            verify(recordOf(run.instance).frozen, "it waits behind Home")
            const before = Session.mockCalls().filter(c => c === "freeze " + run.instance).length
            Session.thaw(run.instance)                       // by something else
            tryVerify(() => Session.mockCalls().filter(c => c === "freeze " + run.instance).length > before, 2000, "the belt asks again")
            tryVerify(() => recordOf(run.instance).frozen, 2000)
        }

        // Steam waits behind Home (the Hub asked for its Freeze, which Steam itself never gets) and a game of it is started: it
        // runs, or its window would never come (seen on the Dell, 0.0.132: frozen 4 s after its start, before its window).
        function test_a_steam_game_started_while_steam_waits_behind_home_runs_data() { return steamWindows() }
        function test_a_steam_game_started_while_steam_waits_behind_home_runs(data) {
            start()
            const first = steamGame(false)
            homeOverIt()
            tryVerify(() => recordOf(first.game).frozen, 2000, "the game that was in front is paused")
            const game = Session.mockStartChild(first.steam, "steam:80")
            tryVerify(() => recordOf(game) !== undefined && recordOf(game).state === "running", 2000)
            wait(300)                                        // the belt's turns
            verify(!recordOf(game).frozen, "it runs before its window is there")
            verify(recordOf(first.game).frozen, "the paused one waits")
            const app = steamWindow(data.own ? game : first.steam)
            verifyItRunsOn({ steam: first.steam, game: game, app: app })
        }

        // The belt still holds a paused Steam game: thawed by something else behind Home, it is frozen again.
        function test_a_paused_steam_game_thawed_behind_home_is_frozen_again() {
            start()
            const run = steamGame(false)
            homeOverIt()
            tryVerify(() => recordOf(run.game).frozen, 2000)
            Session.thaw(run.game)
            tryVerify(() => Session.mockCalls().filter(c => c === "freeze " + run.game).length === 2, 2000, "the belt asks again")
            tryVerify(() => recordOf(run.game).frozen, 2000)
        }

        // The Hub is open over Steam and the game's own window comes under it (RUY-2116): Resume is the game's, and the belt
        // does not freeze Steam, which would take the game with it.
        function test_a_steam_game_whose_window_comes_under_steams_hub_resumes_data() {
            return [{ tag: "awake", sleeps: false }, { tag: "slept", sleeps: true }]
        }
        function test_a_steam_game_whose_window_comes_under_steams_hub_resumes(data) {
            start()
            const run = steamGame(false)
            openHub()
            tryVerify(() => recordOf(run.game).frozen, 2000)
            run.app = steamWindow(run.game)
            if (data.sleeps) {
                Session.mockSleep()
                wait(100)
                Session.mockWake()
            }
            keyClick(Qt.Key_Escape)
            verifyItRunsOn(run)
        }

        // A page or Home in front (the Power page's suspend): the game behind it sleeps frozen, no Hub opens,
        // and its Running card resumes it after the wake.
        function test_a_game_behind_home_sleeps_frozen_and_its_card_resumes_it() {
            start()
            keyClick(Qt.Key_Down)                            // from its card
            DeviceSettings.pauseGamesInHub = false
            const run = playRacer()
            openHub()
            goTo("home")
            keyClick(Qt.Key_Return)
            tryVerify(() => !tc.shell.appOpen, 2000, "Home is in front")
            tryVerify(() => find("homeRow_continue").focused, 2000, "the focus is on the game's card")
            verify(!recordOf(run.instance).frozen, "with the setting off it runs behind Home")
            Session.mockSleep()
            tryVerify(() => recordOf(run.instance).frozen === true, 2000, "the sleep froze it")
            Session.mockWake()
            wait(100)
            verify(!find("systemPanel").open, "no Hub over Home")
            verify(find("homeRow_continue").focused)
            compare(Session.mockCalls(), ["freeze " + run.instance], "no Thaw behind Home")
            keyClick(Qt.Key_Return)                          // the Running card resumes it
            tryVerify(() => run.app.activeFocus, 2000, "the card resumes the game")
            compare(Session.mockCalls(), ["freeze " + run.instance, "thaw " + run.instance])
        }

        // The setting survives a restart (tst_main.cpp, an ini file in a temporary directory).
        function test_the_setting_survives_a_restart() {
            compare(pausePersistence, "")
        }

        // ---- Screenshots (dev.ps1 shots) ------------------------------------------------------------

        function test_zz_screenshots_hub_over_a_paused_game() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start()
            const run = playRacer(pictureAppComponent)
            openHubAndPause(run.instance)
            wait(800)
            grabImage(tc.shell).save(shotsDir + "/hub-5-paused.png")
        }

        // ADR-051 (RUY-1548): the console woke from a sleep that froze the game in front: the Hub over it, paused.
        function test_zz_screenshots_hub_after_the_wake() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start()
            playRacer(pictureAppComponent)
            Session.mockSleep()
            Session.mockWake()
            tryVerify(() => find("systemPanel").open && find("hubCardState").text.startsWith("Paused"), 2000)
            wait(800)
            grabImage(tc.shell).save(shotsDir + "/hub-6-after-wake.png")
        }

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

        function test_zz_screenshots_settings_pause_row() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start()
            keyClick(Qt.Key_Up)                              // the section nav
            for (let i = 0; i < 5; ++i)
                keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)                          // Settings
            tryCompare(tc.shell, "currentPage", "settings")
            const list = find("categoryList")
            tryVerify(() => list.activeFocus, 2000)
            for (let i = 0; i < 20 && list.currentItem.objectName !== "category_system"; ++i)
                keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Right)
            tryVerify(() => find("paneSystem").activeFocus, 2000)
            const row = find("rowPauseGames")
            for (let i = 0; i < 20 && !row.activeFocus; ++i)
                keyClick(Qt.Key_Down)
            verify(row.activeFocus)
            wait(800)
            grabImage(tc.shell).save(shotsDir + "/hub-6-settings-pause-row.png")
        }
    }
}
