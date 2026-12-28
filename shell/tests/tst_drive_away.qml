import QtQuick
import QtTest
import RuyaShell
import "SettingsNav.js" as SettingsNav

// RUY-2297 (02 §1.12 "Eject" and "Pull", 04 §5.18): a drive with games is ejected, pulled and plugged in again, with no
// Settings page open: GameDriveAway and its card in the Shell. The menu's way to Eject is in tst_storage_games. Player One (p1) is the
// admin, Ada (p2) a standard profile, Sam (p3) a guest; the stand-in emulator is org.example.Retro ("Retro Station"). On the
// stick SANDISK: Mock Quest (e1) and Mock Racer (e2); Mock Kart 64 (e3) stays on the console.
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }
    Component { id: cardStateComponent; LibraryCardState {} }
    Component { id: pageItemComponent; GamePageItem {} }
    Component {
        id: appComponent
        Rectangle {
            property string appId: "org.example.Retro"
            property int pid: 0
            property int presses: 0
            color: "steelblue"
            Rectangle { anchors { left: parent.left; right: parent.right; bottom: parent.bottom } height: parent.height / 3; color: "darkgreen" }
            Keys.onPressed: event => { presses += 1; event.accepted = true }
        }
    }

    SignalSpy { id: launchedSpy; target: Session; signalName: "launchFinished" }
    SignalSpy { id: exitedSpy; target: Session; signalName: "appExited" }
    SignalSpy { id: ejectedSpy; target: Storage; signalName: "finished" }
    SignalSpy { id: addedSpy; target: Storage; signalName: "driveAdded" }
    SignalSpy { id: listedSpy; target: Library; signalName: "itemsChanged" }        // one for each ListItems

    TestCase {
        id: tc
        name: "DriveAway"
        when: windowShown

        readonly property string emulator: "org.example.Retro"
        readonly property string e1: "00000000000000000000000000000001"
        readonly property string e2: "00000000000000000000000000000002"
        readonly property string e3: "00000000000000000000000000000003"

        property Shell shell: null
        property var front: null
        property string instance: ""
        property string place: ""
        property int cardsSeen: 0
        property var said: []               // every toast since the drive was plugged in, also those that are gone

        function find(name) { return findChild(tc.shell, name) }
        function holder() { return find("driveLeave") }
        function card() { return find("driveLeaveCard") }
        function text(name) { return findChild(card(), name).text }
        function button(name) { return findChild(card(), name) }
        function calls(op) { return GameData.mockCalls().filter(c => c.op === op).length }

        Connections {
            target: Notifications.model
            function onRowsInserted(parent, first, last) {
                for (let i = first; i <= last; ++i) {
                    const t = Notifications.model.get(i)
                    tc.said = tc.said.concat([t.text + "|" + t.detail])
                }
            }
        }
        Connections {
            target: tc.shell ? tc.find("driveLeave") : null
            function onOpenForChanged() {
                if (tc.holder().openFor !== 0)
                    tc.cardsSeen += 1
            }
        }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.language = "en"
            Platform.mockReset()
            GameData.mockReset()
            Library.resetMockForTests("")
            Session.mockReset()
            Storage.mockReset()
            tryVerify(() => Storage.volumes.length === 2)
            GameDriveAway.ejects = []
            GameDriveAway.pulls = []
            GameDriveAway.arrivals = []
            Profiles.mockSetRole("p1", "admin")
            Profiles.switchTo("p1", "1234")
            tryCompare(Profiles, "activeProfile", "p1")
            launchedSpy.clear()
            exitedSpy.clear()
            ejectedSpy.clear()
            place = ""
            instance = ""
        }
        function cleanup() {
            GameData.mockFault("")
            GameData.mockReplyDelay(0)
            Storage.mockHoldEject(false)
            Storage.mockHoldPowerOff(false)
            DeviceSettings.language = "en"
            Display.setUiScale(0)
            host.width = 1280
            host.height = 720
            if (tc.shell)
                tc.shell.destroy()
            tc.shell = null
            wait(0)
            clearToasts()
        }
        function clearToasts() {
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
            said = []
            cardsSeen = 0
        }

        // `who` at Home, SANDISK plugged in with e1 and e2 on it.
        function start(who) {
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = shellComponent.createObject(host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            signIn("p1")
            GameData.mockSetDriveFacts("vol-stick", { name: "SANDISK" })
            GameData.mockSetDrives({ "vol-stick": "free" })
            plugIn()
            tryVerify(() => said.length === 1, 3000, "the toast of the drive")
            GameData.addLocation("vol-stick")
            tryVerify(() => GameDrives.holder("vol-stick") !== "", 3000)
            place = GameDrives.holder("vol-stick")
            GameData.move({ ids: [e1, e2] }, place)
            tryVerify(() => GameData.jobs.length === 1 && GameData.jobs[0].state === "finished", 3000)
            if (who && who !== "p1") {
                Profiles.lock()
                tryCompare(Profiles, "activeProfile", "")
                signIn(who)
            }
            tryVerify(() => !GameDrives.reading)
            clearToasts()
        }
        function signIn(who) {
            Profiles.switchTo(who, who === "p1" ? "1234" : "")
            tryCompare(Profiles, "activeProfile", who)
            tryVerify(() => find("homePlay") !== null && find("homePlay").activeFocus, 3000)
        }
        function plugIn() {
            Storage.mockPlugStick()
            tryVerify(() => Storage.volumes.some(v => v.id === "vol-stick"))
            Storage.mockSetLabel("vol-stick", "SANDISK")
            tryVerify(() => Storage.volumes.some(v => v.label === "SANDISK"))
        }
        // As on the console: Devices1 says it first, GameData1 a moment later.
        function pull() {
            Storage.mockUnplug("vol-stick")
            tryVerify(() => !Storage.volumes.some(v => v.id === "vol-stick"))
            GameData.mockSetDrives({})
        }
        // The emulator in front, with the games `ids` open.
        function play(ids) {
            const who = Profiles.activeProfile
            const before = launchedSpy.count
            Session.launch(emulator, who)
            tryCompare(launchedSpy, "count", before + 1)
            instance = launchedSpy.signalArguments[before][3]
            tryVerify(() => Session.running.some(r => r.instance === instance && r.state === "running"))
            front = createTemporaryObject(appComponent, host, { appId: emulator, pid: Session.mockPidOf(instance) })
            tc.shell.addApp(front, who)
            tryVerify(() => front.activeFocus, 2000, "the app takes the focus")
            hold([{ profile: who, app: emulator, instance: instance, ids: ids }])
        }
        // The same game in the app of another profile, which runs on behind the one that is signed in.
        function playElsewhere(ids) {
            const before = launchedSpy.count
            Session.launch("org.example.Other", "p2")
            tryCompare(launchedSpy, "count", before + 1)
            const other = launchedSpy.signalArguments[before][3]
            tryVerify(() => Session.running.some(r => r.instance === other))
            hold([{ profile: "p2", app: "org.example.Other", instance: other, ids: ids }])
            return other
        }
        function hold(held) { Platform.mockSetHeldOpen(held) }
        function toHome() {
            tc.shell.sendAppsHome()
            tc.shell.focusCurrent()
            tryVerify(() => find("homePlay").activeFocus || find("homeColumn").activeFocus, 2000, "Home is in front")
        }

        // `cardUp`: and it takes an answer.
        function cardUp(title) {
            cardShown(title)
            tryVerify(() => card().acceptReady, 2000, "it takes an answer")
        }
        function cardShown(title) {
            tryVerify(() => holder().shown && card() !== null && card().shown, 3000, "the card shows")
            compare(text("gameDriveTitle"), title)
            tryVerify(() => button("gameDriveCancel").activeFocus, 2000, "its safe button has the focus")
        }
        function cardGone() {
            tryVerify(() => !holder().shown && !holder().visible, 3000, "the card is gone")
        }
        function pressGo() {
            keyClick(Qt.Key_Right)
            tryVerify(() => button("gameDriveGo").activeFocus, 1000)
            keyClick(Qt.Key_Return)
        }
        // Everything that was asked for has been answered.
        function quiet() {
            tryVerify(() => GameDriveAway.lookups.length === 0 && !GameDrives.reading && GameData.mockPendingReplies() === 0, 3000)
            wait(50)
        }
        function ejects() { return Storage.mockEjectCalls() }

        // ---- eject: a game --------------------------------------------------------------------------------------------------
        function test_eject_closes_the_game_first() {
            start()
            play([e1, e3])                              // e3 is on the console: it is not of this card
            Session.mockIgnoreStop(true)                // it ends when the test says so
            GameDriveAway.eject("vol-stick")
            cardShown("“Mock Quest” is open")
            verify(card().acceptReady, "the player asked for it: no wait")
            compare(text("gameDriveFacts"), "Retro Station is playing it from SANDISK.")
            compare(text("gameDriveBody"), "Close the game before you take the drive. Unsaved progress may be lost.")
            compare([button("gameDriveGo").text, button("gameDriveGo").kind], ["Close game and eject", "danger"])
            compare(find("inputRoute").route, "overlay", "the card holds the app's pads")
            GameDriveAway.eject("vol-stick")
            compare(GameDriveAway.ejects.length, 1, "asked once")
            pressGo()
            tryVerify(() => tc.shell.closingScreen, 1000, "the usual closing screen")
            tryVerify(() => find("launchSplash").activeFocus, 1000, "which has the keys")
            compare([exitedSpy.count, ejects()], [0, 0], "nothing is ejected before it has ended")
            verify(GameDriveAway.leaving("vol-stick"))
            Session.mockEndFromOutside(instance)
            tryCompare(exitedSpy, "count", 1, 3000)
            tryVerify(() => ejects() === 1, 3000)
            tryVerify(() => said.length === 1, 3000)
            quiet()
            compare(said, ["Safe to remove|"], "and no word of a pull")
            compare([cardsSeen, front.presses], [1, 0])
        }
        function test_eject_costs_two_calls_and_none_for_a_drive_without_games() {
            start()
            const other = Storage.volumes.find(v => v.id === "vol-old").id
            let asked = 0
            const count = () => { asked += 1 }
            Platform.heldOpenListed.connect(count)
            const before = GameData.mockCalls().length
            play([e1, e2, e3])
            GameDriveAway.eject("vol-stick")
            cardUp("2 games are open")
            compare(text("gameDriveFacts"), "Mock Racer, Mock Quest")     // the service's order: by system
            compare(button("gameDriveGo").text, "Close games and eject")
            compare([asked, GameData.mockCalls().slice(before).map(c => c.op)], [1, ["list"]])
            keyClick(Qt.Key_Escape)
            cardGone()
            GameDriveAway.eject(other)
            compare(ejects(), 1, "sent at once")
            quiet()
            compare(asked, 1)
            Platform.heldOpenListed.disconnect(count)
        }
        function test_cancel_leaves_all_as_it_was_data() { return [{ tag: "Cancel", key: Qt.Key_Return }, { tag: "Back", key: Qt.Key_Escape }] }
        function test_cancel_leaves_all_as_it_was(data) {
            start()
            play([e1])
            GameDriveAway.eject("vol-stick")
            cardUp("“Mock Quest” is open")
            keyClick(data.key)
            cardGone()
            tryVerify(() => front.activeFocus, 2000, "the game has the keys again")
            quiet()
            compare([ejects(), said.length, front.presses, GameDriveAway.ejects.length], [0, 0, 0, 0])
            verify(Session.running.some(r => r.instance === instance && r.state === "running"))
        }
        function test_another_profiles_game_has_no_close_button_data() {
            return [{ tag: "its alone", mine: false, title: "“Mock Racer” is open" }, { tag: "and one of mine", mine: true, title: "“Mock Racer” is open" }]
        }
        function test_another_profiles_game_has_no_close_button(data) {
            start()
            const other = playElsewhere([e2])
            if (data.mine) {
                play([e1])
                hold([{ profile: "p2", app: "org.example.Other", instance: other, ids: [e2] }, { profile: "p1", app: emulator, instance: instance, ids: [e1] }])
            }
            GameDriveAway.eject("vol-stick")
            cardUp(data.title)
            compare(text("gameDriveFacts"), "Another profile has a game from SANDISK open.")
            compare(text("gameDriveBody"), "Close it in that profile, then eject the drive again.")
            verify(!button("gameDriveGo").visible)
            keyClick(Qt.Key_Right)
            verify(button("gameDriveCancel").activeFocus)
            keyClick(Qt.Key_Return)
            cardGone()
            quiet()
            compare(ejects(), 0)
        }
        function test_a_game_that_ends_under_the_card_ejects_nothing() {
            start()
            play([e1])
            toHome()
            GameDriveAway.eject("vol-stick")
            cardUp("“Mock Quest” is open")
            Session.mockEndFromOutside(instance)
            cardGone()
            quiet()
            compare([ejects(), GameDriveAway.ejects.length], [0, 0], "nobody asked for it any more")
            verify(!said.some(t => t.startsWith("Safe")))
        }

        // The eject waits for the game to end, and is dropped.
        function test_a_wait_is_dropped_data() {
            return [{ tag: "the drive goes" }, { tag: "another profile" }, { tag: "Wait at Home" }, { tag: "the stop is refused" }]
        }
        function test_a_wait_is_dropped(data) {
            start()
            play([e1])
            Session.mockIgnoreStop(true)
            tc.shell.forceQuitAfterMs = 200
            if (data.tag === "the stop is refused")
                Session.mockStopAnswer("failed")
            GameDriveAway.eject("vol-stick")
            cardUp("“Mock Quest” is open")
            pressGo()
            switch (data.tag) {
            case "the drive goes":
                tryVerify(() => GameDriveAway.leaving("vol-stick"))
                pull()
                break
            case "another profile":
                tryVerify(() => GameDriveAway.leaving("vol-stick"))
                Profiles.lock()
                break
            case "Wait at Home":
                tryVerify(() => find("launchSplash").offersForceQuit, 3000)
                keyClick(Qt.Key_Escape)
                break
            }
            tryVerify(() => GameDriveAway.ejects.length === 0, 3000)
            if (data.tag === "the drive goes")
                plugIn()                                // the next drive has the same volume id
            Session.mockEndFromOutside(instance)
            tryVerify(() => !Session.running.some(r => r.instance === instance), 3000)
            quiet()
            compare(ejects(), 0)
            compare(said.filter(t => t.includes("not ejected")), data.tag === "Wait at Home" ? ["SANDISK was not ejected|"] : [], "the player's own choice is told")
        }
        // The way of the player: the drive's menu in Settings, with the game behind it.
        function test_cancel_gives_the_focus_back_to_the_row_data() { return [{ tag: "Cancel", key: Qt.Key_Return }, { tag: "Back", key: Qt.Key_Escape }] }
        function test_cancel_gives_the_focus_back_to_the_row(data) {
            start()
            play([e1])
            toHome()
            SettingsNav.openPane(tc, "storage")
            const row = find("storageVol_vol-stick")
            for (let i = 0; i < 25 && !row.activeFocus; ++i)
                keyClick(Qt.Key_Down)
            verify(row.activeFocus)
            keyClick(Qt.Key_Return)
            const menu = find("optionsMenu")
            tryVerify(() => menu.shown && menu.activeFocus, 2000)
            for (let i = 0; i < 8 && menu.rows[menu.current].id !== "eject"; ++i)
                keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            cardUp("“Mock Quest” is open")
            keyClick(data.key)
            cardGone()
            tryVerify(() => row.activeFocus, 2000, "the drive's row has the focus")
            quiet()
            compare([ejects(), tc.shell.currentPage], [0, "settings"])
        }

        // ---- eject: a job ---------------------------------------------------------------------------------------------------
        function startJob(kind) {
            GameData.mockHoldJob(true)
            const jobs = GameData.jobs.length
            if (kind === "to")
                GameData.move({ ids: [e3] }, place)
            else if (kind === "from")
                GameData.move({ ids: [e1] }, "internal")
            else if (kind === "several") {              // e1 is on another drive's place, so the games come from two
                GameData.mockSetDriveFacts("vol-card", { name: "Card" })
                GameData.mockSetDrives({ "vol-stick": "free", "vol-card": "free" })
                GameData.addLocation("vol-card")
                tryVerify(() => GameDrives.locations.length === 2)
                GameData.move({ ids: [e1, e3] }, GameDrives.locations.find(l => l.id !== place).id)
            } else {
                GameData.mockSetCheck({ added: 1, bytes: 1000 })
                GameData.addLocation("vol-stick")
            }
            tryVerify(() => GameData.jobs.length === jobs + 1 && GameData.jobs[jobs].state === "running", 3000)
        }
        function test_eject_stops_a_job_first_data() {
            const others = "If you eject the drive now, the move stops. Games that have arrived stay there; the others stay where they are."
            return [
                { tag: "to", title: "Games are being moved to SANDISK", facts: "", safe: "Keep moving",
                  body: "If you eject it now, the move stops. Games that have arrived stay on the drive; the others stay where they are." },
                { tag: "from", title: "Games are being moved from SANDISK", facts: "", body: others, safe: "Keep moving" },
                { tag: "several", title: "Games are being moved", facts: "Some of them may come from SANDISK.", body: others, safe: "Keep moving" },
                { tag: "check", title: "SANDISK is being searched for games", facts: "", safe: "Keep looking",
                  body: "If you eject it now, the search stops. Games it has found stay in your library." }
            ]
        }
        function test_eject_stops_a_job_first(data) {
            start()
            startJob(data.tag)
            GameDriveAway.eject("vol-stick")
            cardUp(data.title)
            compare([text("gameDriveFacts"), text("gameDriveBody")], [data.facts, data.body])
            compare([button("gameDriveCancel").text, button("gameDriveGo").text, button("gameDriveGo").kind], [data.safe, "Stop and eject", "neutral"])
            keyClick(Qt.Key_Escape)
            cardGone()
            quiet()
            compare([calls("cancelJob"), ejects()], [0, 0], data.safe)
            GameDriveAway.eject("vol-stick")
            cardUp(data.title)
            GameData.mockReplyDelay(200)
            pressGo()
            tryVerify(() => ejects() === 1, 3000)
            compare(GameData.jobs[GameData.jobs.length - 1].state, "finished", "only after its end")
            compare(calls("cancelJob"), 1)
            tryVerify(() => said.length > 0, 3000)
            quiet()
            compare(said, ["Safe to remove|"], "one toast for one act")
        }
        function test_a_job_that_ends_under_the_card_ejects_nothing() {
            start()
            startJob("to")
            GameDriveAway.eject("vol-stick")
            cardUp("Games are being moved to SANDISK")
            GameData.mockHoldJob(false)
            GameData.mockStepJob()
            cardGone()
            quiet()
            compare([ejects(), GameDriveAway.ejects.length], [0, 0])
        }
        function test_a_job_that_can_not_be_stopped_data() {
            return [{ tag: "move", job: "to", toast: "Could not stop moving|Try again." }, { tag: "check", job: "check", toast: "Could not stop looking|Try again." }]
        }
        function test_a_job_that_can_not_be_stopped(data) {
            start()
            startJob(data.job)
            GameDriveAway.eject("vol-stick")
            tryVerify(() => holder().shown)
            GameData.mockFault("failed")
            pressGo()
            tryVerify(() => said.length === 1, 3000)
            quiet()
            compare(said, [data.toast])
            compare([ejects(), GameDriveAway.ejects.length], [0, 0])
        }
        function test_another_profiles_job_data() {
            return [{ tag: "move", job: "to", title: "Games are being moved to SANDISK", facts: "Another profile has this move running." },
                    { tag: "check", job: "check", title: "SANDISK is being searched for games", facts: "Another profile has a search on it running." }]
        }
        function test_another_profiles_job(data) {
            start()
            startJob(data.job)
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            signIn("p2")
            GameDriveAway.eject("vol-stick")
            cardUp(data.title)
            compare(text("gameDriveFacts"), data.facts)
            compare(text("gameDriveBody"), "Wait until it is done, or stop it in that profile. Then eject the drive again.")
            verify(!button("gameDriveGo").visible)
            keyClick(Qt.Key_Return)
            cardGone()
            compare(ejects(), 0)
        }
        // The game is closed, and the move is asked about before the drive goes.
        function test_a_job_beside_a_game_is_asked_about_after_it() {
            start()
            play([e1])
            startJob("to")
            GameDriveAway.eject("vol-stick")
            cardUp("“Mock Quest” is open")
            pressGo()
            tryVerify(() => holder().shown && text("gameDriveTitle") === "Games are being moved to SANDISK", 4000)
            compare(ejects(), 0)
            pressGo()
            tryVerify(() => ejects() === 1, 3000)
        }

        // ---- an eject is no pull ----------------------------------------------------------------------------------------------
        function test_an_eject_is_no_pull_data() {
            return [{ tag: "the answer first" }, { tag: "the drive first" }, { tag: "a power-off past the deadline" }]
        }
        function test_an_eject_is_no_pull(data) {
            start()
            if (data.tag === "the drive first")
                Storage.mockHoldEject(true)
            const slow = data.tag === "a power-off past the deadline"
            Storage.mockHoldPowerOff(slow)
            GameDriveAway.eject("vol-stick")
            tryVerify(() => ejects() === 1, 3000)
            if (slow) {
                tryVerify(() => Storage.volumes.some(v => v.id === "vol-stick" && !v.mounted))
                Storage.mockExpireEjects()          // the shell gave up; the service did not
                tryCompare(ejectedSpy, "count", 1, 3000)
                quiet()
                compare(said, ["Could not eject SANDISK.|"])
                Storage.mockHoldPowerOff(false)
            }
            if (data.tag === "the drive first") {
                pull()
                quiet()
                compare(said, [], "the answer is not there yet")
                Storage.mockHoldEject(false)
            }
            tryCompare(ejectedSpy, "count", 1, 3000)
            tryVerify(() => !Storage.volumes.some(v => v.id === "vol-stick"))
            GameData.mockSetDrives({})
            quiet()
            verify(!said.some(t => t.includes("unplugged")), said.join())
            // The next time it is pulled.
            plugIn()
            GameData.mockSetDrives({ "vol-stick": "free" })
            tryVerify(() => GameDrives.record(place).present && GameDrives.holder("vol-stick") === place, 3000)
            tryVerify(() => said.some(t => t.startsWith("Drive inserted")), 3000)
            clearToasts()
            pull()
            tryVerify(() => said.length === 1, 3000)
            compare(said, ["SANDISK was unplugged|2 games can't be played now"])
        }
        // "failed": it is unmounted, and only the power-off did not work, so the eject's mark is gone.
        function test_an_ejected_card_leaves_much_later_data() { return [{ tag: "ok" }, { tag: "failed" }] }
        function test_an_ejected_card_leaves_much_later(data) {
            start()
            Storage.mockFailPowerOff(data.tag === "failed")
            GameData.mockSetDriveFacts("vol-card", { name: "Card" })
            GameData.mockSetDrives({ "vol-stick": "free", "vol-card": "free" })
            Storage.mockPlug(["vol-card"])
            GameData.addLocation("vol-card")
            tryVerify(() => GameDrives.holder("vol-card") !== "", 3000)
            tryVerify(() => said.length === 1, 3000)
            GameDriveAway.eject("vol-card")
            tryVerify(() => Storage.volumes.some(v => v.id === "vol-card" && !v.mounted), 3000)
            tryCompare(ejectedSpy, "count", 1, 3000)
            compare(ejectedSpy.signalArguments[0][2], data.tag)
            clearToasts()
            Storage.mockUnplug("vol-card")
            tryVerify(() => !Storage.volumes.some(v => v.id === "vol-card"))
            quiet()
            compare(said, [])
        }
        function test_a_busy_drive_that_is_pulled_after_all() {
            start()
            Storage.mockSetBusy("vol-stick", true)
            GameDriveAway.eject("vol-stick")
            tryVerify(() => said.length === 1, 3000)
            compare(said[0], "SANDISK is still in use. Close what uses it and try again.|")
            verify(!GameDriveAway.leaving("vol-stick"))
            clearToasts()
            pull()
            tryVerify(() => said.length === 1, 3000)
            compare(said, ["SANDISK was unplugged|2 games can't be played now"])
        }

        // ---- pull --------------------------------------------------------------------------------------------------------------
        function test_a_pull_under_the_players_game_is_a_card_data() {
            return [{ tag: "in front", who: "p1" }, { tag: "behind Home", who: "p1", home: true }, { tag: "a guest's", who: "p3" }]
        }
        function test_a_pull_under_the_players_game_is_a_card(data) {
            start(data.who)
            play([e2])
            if (data.home)
                toHome()
            pull()
            cardUp("SANDISK was unplugged")
            compare(text("gameDriveFacts"), "“Mock Racer” plays from this drive and may stop working. Save now if you can.")
            compare(text("gameDriveBody"), "To go on, connect the drive and start the game again.")
            compare([button("gameDriveCancel").text, button("gameDriveGo").text, button("gameDriveGo").kind], ["Keep playing", "Close game", "danger"])
            compare(holder().modalHints.map(h => h.text), ["Select", "Keep playing"])
            quiet()
            keyClick(Qt.Key_Escape)
            cardGone()
            if (data.home)
                tryVerify(() => find("homePlay").activeFocus || find("homeColumn").activeFocus, 2000)
            else
                tryVerify(() => front.activeFocus, 2000, "the game has the pad again")
            quiet()
            compare([cardsSeen, said.length], [1, 0], "a card and no toast")
            const run = Session.running.find(r => r.instance === instance)
            compare([run.state, data.home || !run.frozen, front.presses], ["running", true, 0], "the game is neither closed nor frozen")
        }
        function test_close_game_on_the_card_of_a_pull() {
            start()
            play([e1])
            Session.mockIgnoreStop(true)
            pull()
            cardUp("SANDISK was unplugged")
            pressGo()
            tryVerify(() => tc.shell.closingScreen, 1000)
            Session.mockEndFromOutside(instance)
            tryCompare(exitedSpy, "count", 1, 3000)
            tryVerify(() => !tc.shell.closingScreen && (find("homePlay").activeFocus || find("homeColumn").activeFocus), 3000)
            quiet()
            compare([cardsSeen, said.length, ejects()], [1, 0, 0])
        }
        function test_a_pull_without_the_players_game_is_one_toast_data() {
            return [{ tag: "nothing is open" }, { tag: "another profile's game" }, { tag: "a game of the console" }, { tag: "HeldOpen fails" },
                    { tag: "the list fails", detail: "" }, { tag: "a game that is closing" }, { tag: "nobody is signed in" }]
        }
        function test_a_pull_without_the_players_game_is_one_toast(data) {
            start()
            switch (data.tag) {
            case "another profile's game": playElsewhere([e1]); break
            case "a game of the console": play([e3]); break
            case "HeldOpen fails":
                play([e1])
                Platform.mockSetHeldOpen([{ profile: "p1", app: emulator, instance: instance, ids: [e1] }], "failed")
                break
            case "the list fails":
                play([e1])
                GameData.mockFault("failed")
                break
            case "a game that is closing":
                play([e1])
                Session.mockIgnoreStop(true)
                Session.stop(instance)
                tryVerify(() => Session.running.some(r => r.instance === instance && r.state === "stopping"))
                break
            case "nobody is signed in": Profiles.lock(); tryCompare(Profiles, "activeProfile", ""); break
            }
            clearToasts()
            pull()
            tryVerify(() => said.length + Notifications.pending.length === 1, 3000)
            quiet()
            const all = said.concat(Notifications.pending.map(t => t.text + "|" + t.detail))
            compare(all, ["SANDISK was unplugged|" + (data.detail ?? "2 games can't be played now")])     // no number is better than an old one
            compare(cardsSeen, 0)
        }
        function test_a_game_that_ends_under_the_card_of_a_pull() {
            start()
            play([e1])
            toHome()
            pull()
            cardUp("SANDISK was unplugged")
            Session.mockEndFromOutside(instance)
            cardGone()
            quiet()
            verify(!said.some(t => t.includes("unplugged")), "no toast after it: " + said.join())
        }
        function sounds() { return [SoundPlayer.selectCount, SoundPlayer.backCount, SoundPlayer.navigateCount].join() }
        function pressEarly(keys) {
            card().graceMs = 60000              // and starts it again
            const before = sounds()
            for (const key of keys)
                keyClick(key)
            compare(sounds(), before, "no sound")
            verify(holder().shown && button("gameDriveCancel").activeFocus && !tc.shell.closingScreen, "the press did nothing")
        }
        // A press that was meant for the game answers nothing.
        function test_the_card_of_a_pull_takes_no_press_at_first_data() {
            return [{ tag: "A", keys: [Qt.Key_Return] }, { tag: "B", keys: [Qt.Key_Escape] }, { tag: "Right and A", keys: [Qt.Key_Right, Qt.Key_Return], closes: true }]
        }
        function test_the_card_of_a_pull_takes_no_press_at_first(data) {
            start()
            play([e1])
            Session.mockIgnoreStop(true)
            pull()
            cardShown("SANDISK was unplugged")
            compare([card().graceMs, card().acceptReady], [1000, false])
            pressEarly(data.keys)
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemPanel").open && !card().shown, 2000, "Guide is not the card's")
            card().graceMs = 10
            tryVerify(() => card().acceptReady)
            card().graceMs = 60000
            keyClick(Qt.Key_Escape)             // the next press comes at once, before the first frame of the fade
            cardShown("SANDISK was unplugged")
            verify(!card().acceptReady, "again when it comes back")
            pressEarly(data.keys)
            card().graceMs = 10
            tryVerify(() => card().acceptReady)
            for (const key of data.keys)
                keyClick(key)
            cardGone()
            compare(tc.shell.closingScreen, data.closes === true)
        }
        // The stick was held for the game when the card came: it does not walk to Close game after the grace.
        function test_a_key_that_was_down_before_the_card_does_nothing() {
            start()
            play([e1])
            pull()
            cardUp("SANDISK was unplugged")
            for (const repeat of [true, false]) {
                const event = { key: Qt.Key_Right, isAutoRepeat: repeat, accepted: false }
                card().takeEarly(event)
                compare(event.accepted, repeat)
            }
        }
        // Two pulls of one drive under one card, as with a loose plug.
        function test_a_loose_plug_is_one_card_data() { return [{ tag: "both known" }, { tag: "HeldOpen fails the second time", failed: true }] }
        function test_a_loose_plug_is_one_card(data) {
            start()
            play([e1])
            pull()
            cardUp("SANDISK was unplugged")
            plugIn()
            GameData.mockSetDrives({ "vol-stick": "free" })
            tryVerify(() => GameDrives.holder("vol-stick") === place, 3000)
            if (data.failed)
                Platform.mockSetHeldOpen([{ profile: "p1", app: emulator, instance: instance, ids: [e1] }], "failed")
            pull()
            quiet()
            const told = said.concat(Notifications.pending.map(t => t.text))        // a toast can wait for the card to go
            compare([GameDriveAway.pulls.length, told.filter(t => t.includes("unplugged")).length], [1, 0], "a card and no toast")
            keyClick(Qt.Key_Escape)
            cardGone()
            compare(cardsSeen, 1)
        }
        function test_the_hub_holds_the_card() {
            start()
            play([e1])
            pull()
            cardUp("SANDISK was unplugged")
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemPanel").open && !card().shown, 2000)
            keyClick(Qt.Key_Escape)
            cardUp("SANDISK was unplugged")
            keyClick(Qt.Key_Return)
            cardGone()
            tryVerify(() => front.activeFocus, 2000)
            compare(cardsSeen, 1)
        }
        function test_another_profile_takes_the_card_along() {
            start()
            play([e1])
            pull()
            cardUp("SANDISK was unplugged")
            Profiles.lock()
            tryVerify(() => GameDriveAway.question === null && !holder().shown, 2000)
        }

        // ---- the drive is back -------------------------------------------------------------------------------------------------
        function test_a_return_is_one_toast_data() {
            return [{ tag: "with its games", detail: "SANDISK · 2 games are back" }, { tag: "the service is late", late: true, detail: "SANDISK · 2 games are back" },
                    { tag: "another drive", other: true, detail: "KINGSTON" }]
        }
        function test_a_return_is_one_toast(data) {
            start()
            pull()
            tryVerify(() => said.length === 1, 3000)
            quiet()
            clearToasts()
            if (data.other) {
                GameData.mockSwapDrive("vol-stick")
                Storage.mockSwapVolume("vol-stick", "KINGSTON")
                Storage.mockPlugStick()
            } else {
                if (!data.late)
                    GameData.mockSetDrives({ "vol-stick": "free" })
                plugIn()
            }
            if (data.late) {
                // LocationDrives knows the drive by its file system before the location is there.
                GameDrives.volumeOf = { [place]: "vol-stick" }
                GameDrives.drivesCall = 0
                tryVerify(() => GameDriveAway.arrivals.length === 1, 3000)
                compare(said, [], "not before they can be played")
                GameData.mockSetDrives({ "vol-stick": "free" })
            }
            tryVerify(() => said.length === 1, 3000)
            quiet()
            compare(said, ["Drive inserted|" + data.detail])
        }
        function test_two_drives_of_one_name_have_their_size() {
            start()
            GameData.mockSetDriveFacts("vol-card", { name: "SANDISK", size: 128e9 })
            GameData.mockSetDrives({ "vol-stick": "free", "vol-card": "free" })
            GameData.addLocation("vol-card")
            tryVerify(() => GameDrives.locations.length === 2, 3000)
            const size = GameDrives.record(place).size
            pull()
            tryVerify(() => said.length === 1, 3000)
            compare(said[0], "SANDISK (" + Storage.formatBytes(size) + ") was unplugged|2 games can't be played now")
            compare(GameDriveText.nameAmong({ id: "a", name: "A drive with a name that is far too long", size: 128e9 },
                                            [{ id: "b", name: "A drive with a name that is far too long", size: 64e9 }]), "A drive with a name… (128 GB)")
            compare(GameDriveText.nameAmong({ id: "a", name: "X", size: 0 }, [{ id: "b", name: "X", size: 64e9 }]), "X", "a size that is not known")
        }

        // ---- the library's cards and the game's page (RUY-2330) ------------------------------------------------------------------
        readonly property string quest: "rom:" + e1
        // The two games of the drive in the library too, and one of the console.
        function shelve() {
            for (const [id, title] of [[e1, "Mock Quest"], [e2, "Mock Racer"], [e3, "Mock Kart 64"]])
                Library.mockAddRom("rom:" + id, title, "vectrex", "")
            place_(true)
        }
        // The library has read the collection again: the games of the drive are there, or not.
        function place_(there) {
            Library.mockSetRomPlace([quest, "rom:" + e2], place, there)
            tryVerify(() => Library.mockPendingReplies() === 0 && Library.item(quest).installations[0].available === there)
        }
        // Home with `id` as the only card: its hero, focused.
        function showOnHome(id) {
            keyClick(Qt.Key_PageUp)
            tryCompare(tc.shell, "currentPage", "")      // Home has no page name
            Library.pinItem(id)
            tryVerify(() => find("homeColumn").select(id), 2000)
            for (const row of find("homeColumn").rows.filter(r => !r.ids.includes(id)))
                Library.setHomeRowHidden(row.id, true)
            tryVerify(() => find("homeColumn").rows[0].ids.includes(id) && find("homeColumn").select(id), 2000)
            find("heroBlock").focusFirst()
        }
        function openGames() {
            keyClick(Qt.Key_PageDown)
            tryCompare(tc.shell, "currentPage", "games")
            tryVerify(() => find("gamesGrid").activeFocus && find("gamesGrid").count > 0, 3000)
            return find("gamesGrid")
        }
        // The Games page with the focus on a game.
        function focusGame(id) {
            const grid = tc.shell.currentPage === "games" ? find("gamesGrid") : openGames()
            const at = grid.ids.indexOf(id)
            for (let i = 0; i < grid.count && grid.currentIndex !== at; ++i)
                keyClick(at - grid.currentIndex >= grid.columns ? Qt.Key_Down : at > grid.currentIndex ? Qt.Key_Right : Qt.Key_Left)
            compare(grid.ids[grid.currentIndex], id)
        }
        function openGame(id) {
            tc.shell.openPage("appDetail", { id: id })
            tryVerify(() => find("detailPrimary") !== null && find("detailPrimary").activeFocus, 3000)
            tryVerify(() => find("detailPrimary").dimmed === (line() === noApp || InstallationText.unavailable(Library.item(id))), 2000)
        }
        readonly property string noApp: "No app on this console plays vectrex games yet."
        function line() { return find("detailPlayWith")?.text ?? "" }
        function gameCard(id) { return find("gameCard_" + (id ?? quest)) }
        // The drive is back for Devices1 and GameData1; the library follows with place_(true).
        function comeBack() {
            GameData.mockSetDrives({ "vol-stick": "free" })
            plugIn()
            tryVerify(() => GameDrives.holder("vol-stick") === place && GameDrives.record(place).present && !GameDrives.reading, 3000)
        }

        function test_the_card_names_the_drive() {
            start()
            shelve()
            openGames()
            tryVerify(() => gameCard() !== null)
            const card = gameCard(), other = gameCard("rom:" + e3)
            compare([card.stateText, card.detail], ["", ""], "a drive that is there is not on the card")
            pull()
            tryVerify(() => said.length === 1, 3000)
            compare([card.stateText, card.detail], ["Unavailable", "On SANDISK"], "before the library has read it again")
            verify(findChild(card, "artCardDetail").visible)
            compare(card.Accessible.name, "Mock Quest, On SANDISK, Unavailable")
            compare([other.stateText, other.detail], ["", ""], "a game of the console")
            place_(false)
            compare(card.detail, "On SANDISK")
            DeviceSettings.language = "tr"
            compare(card.detail, "Sürücü: SANDISK")
        }
        // The line over the hint bar has what the card cuts or has no room for, and keeps the end of a long name.
        function test_the_focused_game_names_the_drive_at_every_size_data() { return test_the_cards_fit_data() }
        function test_the_focused_game_names_the_drive_at_every_size(data) {
            start()
            shelve()
            GameData.mockSetDriveFacts("vol-stick", { name: "SANDISK", size: 64e9 })
            GameData.mockSetDriveFacts("vol-card", { name: "SANDISK", size: 128e9 })
            GameData.mockSetDrives({ "vol-stick": "free", "vol-card": "free" })
            GameData.addLocation("vol-card")
            tryVerify(() => GameDrives.locations.length === 2 && GameDrives.record(place).size === 64e9, 3000)
            const northern = "rom:" + "f".repeat(32)
            Library.mockAddRom(northern, "Harbour Lights Chronicles - The Long Winter and the Lighthouse Keeper of the North (Europe) (Rev 1)", "vectrex", "")
            Library.mockSetRomPlace([northern], place, true)
            tryVerify(() => Library.item(northern).installations?.[0].location === place)
            look(["", data.lang, data.scale, 720])
            focusGame(quest)
            const place2 = find("focusedName"), lead = findChild(place2, "focusedNameLead"), words = findChild(place2, "focusedNameLine")
            tryVerify(() => words.text === "Mock Quest" && !lead.visible && words.x === 0, 2000, words.text)
            pull()
            const drive = data.lang === "tr" ? "Sürücü: " : "On "
            const size = GameDriveText.sizeTail(GameDrives.record(place), GameDrives.locations)
            verify(size.startsWith(" (64"), size)
            tryVerify(() => lead.visible && lead.text === drive + "SANDISK" + size && words.text === "Mock Quest", 2000, lead.text)
            focusGame(northern)
            tryVerify(() => lead.text === drive + "SANDISK" + size && words.text.endsWith("(Europe) (Rev 1)"), 2000, words.text)
            // The longest name of a drive: it is cut, not its size, and leaves the game half of the line.
            GameDrives.locations = GameDrives.locations.map(l => Object.assign({}, l, { name: "WWWWWWWW BACKUP WWWWWWWWWWWWWWW" }))
            tryVerify(() => lead.text.startsWith(drive + "WWW") && lead.text.endsWith("…" + size), 2000, lead.text)
            verify(words.text.endsWith("(Europe) (Rev 1)"), words.text)
            verify(words.x <= place2.width / 2 + 0.5, words.x + " of " + place2.width)
            verify(words.x > lead.width && words.x + words.implicitWidth <= place2.width + 0.5, "they stand beside each other")
        }
        // At the pull the page follows in place: the focus stays on Play, and what it says of the drive goes with the drive.
        function test_the_page_names_the_drive() {
            start()
            shelve()
            openGame(quest)
            compare([line(), find("fact_stored").label, find("fact_stored").value], [noApp, "Stored on", "SANDISK"])
            verify(!find("detailUnavailable")?.visible)
            pull()
            tryVerify(() => line() === "Connect SANDISK to play this game.", 2000)
            verify(find("detailUnavailable").visible && find("detailPrimary").dimmed && find("detailPrimary").activeFocus)
            compare(find("fact_stored").value, "SANDISK")
            tryVerify(() => said.length === 1, 3000)
            place_(false)
            clearToasts()
            keyClick(Qt.Key_Return)
            tryVerify(() => said.length === 1, 1000)
            compare(said, ["Mock Quest could not start|Connect SANDISK to play this game."])
            DeviceSettings.language = "tr"
            tryVerify(() => line() === "Bu oyunu oynamak için SANDISK sürücüsünü takın.", 1000, line())
            compare([find("fact_stored").label, find("fact_stored").value], ["Bulunduğu yer", "SANDISK"])
            DeviceSettings.language = "en"
            comeBack()
            const speed = Theme.motionFactor
            Theme.motionFactor = 5                      // the fade is the subject: long enough to be seen
            place_(true)
            verify(!InstallationText.unavailable(Library.item(quest)))
            const pill = find("detailUnavailable"), reason = find("detailPlayWith")
            tryVerify(() => pill.opacity < 1 && reason.opacity < 1, 1000)
            compare([pill.visible, reason.text], [true, "Connect SANDISK to play this game."])
            Theme.motionFactor = speed
            tryVerify(() => line() === noApp, 2000, line())
            compare(reason.opacity, 1)
            verify(!find("detailUnavailable")?.visible && find("detailPrimary").activeFocus)
        }
        function test_a_game_of_the_console_names_no_drive() {
            start()
            shelve()
            openGame("rom:" + e3)
            compare([find("fact_stored"), line()], [null, noApp])
        }
        // Two drives of one name, one of them away: both have their size, from what the service kept of them.
        function test_two_drives_of_one_name_on_card_and_page() {
            start()
            GameData.mockSetDriveFacts("vol-stick", { name: "SANDISK", size: 64e9 })
            GameData.mockSetDriveFacts("vol-card", { name: "SANDISK", size: 128e9 })
            GameData.mockSetDrives({ "vol-stick": "free", "vol-card": "free" })
            GameData.addLocation("vol-card")
            tryVerify(() => GameDrives.locations.length === 2 && GameDrives.record(place).size === 64e9, 3000)
            shelve()
            openGames()
            pull()
            tryVerify(() => said.length === 1, 3000)
            place_(false)
            compare(gameCard().detail, "On SANDISK (64 GB)")
            // Where the line has no room the drive's name is cut, not the size.
            DeviceSettings.language = "tr"
            const second = findChild(gameCard(), "artCardDetail")
            tryVerify(() => /^Sürücü: SAN.*… \(64.GB\)$/.test(second.text), 1000, second.text)
            verify(second.implicitWidth <= gameCard().width, second.implicitWidth + " of " + gameCard().width)
            DeviceSettings.language = "en"
            openGame(quest)
            compare([line(), find("fact_stored").value], ["Connect SANDISK (64 GB) to play this game.", "SANDISK (64 GB)"])
        }
        function test_the_folder_is_gone_from_a_drive_that_is_there() {
            start()
            shelve()
            openGames()
            Library.mockSetRomPlace([quest], place, false)      // e2 is still there
            tryVerify(() => gameCard().stateText === "Unavailable")
            compare(gameCard().detail, "", "it is not on SANDISK")
            openGame(quest)
            compare([line(), find("fact_stored")], ["This game is no longer on SANDISK.", null])
        }
        // A drive that is not known (the list can't be read): the words of before.
        function test_a_drive_without_a_record_is_not_named() {
            start()
            shelve()
            Library.mockSetRomPlace([quest], "d".repeat(32), false)
            tryVerify(() => InstallationText.unavailable(Library.item(quest)))
            compare(InstallationText.romPlayReason(Library.item(quest)), "Connect this game's drive.")
            compare([InstallationText.driveOf(Library.item(quest)), InstallationText.awayLine(Library.item(quest))], ["", ""])
        }
        // Every step between the plug and the library's answer: no word of a game that is gone, and no toast before its card.
        function test_a_return_says_nothing_wrong_on_the_way() {
            start()
            shelve()
            openGames()
            pull()
            place_(false)
            tryVerify(() => said.length === 1, 3000)
            quiet()
            clearToasts()
            comeBack()
            tryVerify(() => GameDriveAway.arrivals.length === 1, 3000, "the drive is announced, and its toast waits")
            compare([gameCard().stateText, gameCard().detail, said.length], ["Unavailable", "On SANDISK", 0], "the library does not have them yet")
            compare(InstallationText.romPlayReason(Library.item(quest)), "Connect SANDISK to play this game.")
            place_(true)
            compare([gameCard().stateText, gameCard().detail], ["", ""])
            tryVerify(() => said.length === 1, 1000)
            compare(said, ["Drive inserted|SANDISK · 2 games are back"])
        }
        // The drive goes again while its toast waits, and is back before the service has answered: one drive, one toast.
        function test_a_drive_pulled_again_in_the_wait() {
            start()
            shelve()
            pull()
            place_(false)
            tryVerify(() => said.length === 1, 3000)
            quiet()
            comeBack()
            tryVerify(() => GameDriveAway.arrivals.length === 1, 3000)
            verify(GameDrives.returning(place))
            clearToasts()
            addedSpy.clear()
            GameData.mockReplyDelay(600)
            Storage.mockUnplug("vol-stick")
            tryVerify(() => !Storage.volumes.some(v => v.id === "vol-stick"))
            verify(!GameDrives.returning(place), "what was waited for went with the drive")
            plugIn()
            tryCompare(addedSpy, "count", 1, 3000)
            compare(GameDriveAway.arrivals.length, 1, "it is announced once")
            GameData.mockReplyDelay(0)
            tryVerify(() => GameDrives.holder("vol-stick") === place && !GameDrives.reading, 3000)
            place_(true)
            tryVerify(() => said.some(t => t.startsWith("Drive inserted")), 3000)
            quiet()
            compare(said.filter(t => t.startsWith("Drive inserted")), ["Drive inserted|SANDISK · 2 games are back"])
        }
        // The drive is back before the library has said a word of the pull: its list of then comes late, and calls nothing gone.
        function test_a_list_from_before_the_return() {
            start()
            shelve()
            pull()
            tryVerify(() => said.length === 1, 3000)
            quiet()
            comeBack()
            compare(InstallationText.romPlayReason(Library.item(quest)), "")
            place_(false)
            compare(InstallationText.romPlayReason(Library.item(quest)), "Connect SANDISK to play this game.")
            place_(true)
            compare(InstallationText.romPlayReason(Library.item(quest)), "")
            tryVerify(() => !GameDrives.settling(place), 1000)
            place_(false)                               // a list of now
            compare(InstallationText.romPlayReason(Library.item(quest)), "This game is no longer on SANDISK.")
        }
        // A loose plug that the library never heard of: its list counts again after the wait, also for one game of several. A
        // drive the library lists no games for has nothing to wait for.
        function test_a_drive_that_was_gone_for_a_moment_settles() {
            start()
            pull()
            quiet()
            comeBack()
            verify(!GameDrives.settling(place), "no games of it are listed")
            shelve()
            pull()
            quiet()
            comeBack()
            verify(GameDrives.settling(place) && !GameDrives.returning(place))
            openGames()
            const drawn = findChild(gameCard(), "artCardDetail")
            Library.mockSetRomPlace([quest], place, false)      // e2 is still there
            tryVerify(() => InstallationText.unavailable(Library.item(quest)))
            compare(InstallationText.romPlayReason(Library.item(quest)), "Connect SANDISK to play this game.")
            compare([drawn.visible, drawn.text], [true, "On SANDISK"])
            tryVerify(() => !GameDrives.settling(place), GameDrives.settleWait.interval + 2000)
            compare([drawn.visible, gameCard().stateText], [false, "Unavailable"], "the card names no drive that is there")
            compare(InstallationText.romPlayReason(Library.item(quest)), "This game is no longer on SANDISK.")
        }
        // The library never has them back: it is waited for once, and then said as it is.
        function test_a_return_without_the_library_ends() {
            start()
            shelve()
            pull()
            place_(false)
            tryVerify(() => said.length === 1, 3000)
            const before = GameDrives.backWait.interval
            GameDrives.backWait.interval = 300
            comeBack()
            verify(GameDrives.returning(place))
            tryVerify(() => !GameDrives.returning(place), 2000)
            GameDrives.backWait.interval = before
            compare(InstallationText.romPlayReason(Library.item(quest)), "This game is no longer on SANDISK.")
        }
        // LocationDrives fails after the drive is back: the service's word counts, and the game can be played.
        function test_a_return_that_location_drives_does_not_tell() {
            start()
            shelve()
            pull()
            tryVerify(() => InstallationText.unavailable(Library.item(quest)))
            quiet()
            GameDrives.statesFailed = true
            verify(InstallationText.unavailable(Library.item(quest)), "it is away for the service too")
            GameDrives.locations = GameDrives.locations.map(l => Object.assign({}, l, { present: true }))
            verify(!InstallationText.unavailable(Library.item(quest)))
            GameDrives.statesFailed = false
        }
        // The player keeps playing after a pull: nothing on the card and the page asks for the drive to play it.
        function test_a_game_that_runs_on_after_the_pull() {
            start()
            shelve()
            const facts = createTemporaryObject(cardStateComponent, host, { itemId: quest })
            pull()
            place_(false)
            compare([facts.unavailable, facts.driveLine], [true, "On SANDISK"])
            facts.runState = () => "running"
            compare([facts.running, facts.driveLine], [true, ""])
            const about = createTemporaryObject(pageItemComponent, host, { params: { id: quest }, optionRows: () => [{ id: "play" }] })
            compare(about.romStatusLine, "Connect SANDISK to play this game.")
            about.optionRows = () => [{ id: "resume" }, { id: "close" }]
            verify(about.running && !about.romStatusLine.startsWith("Connect"), about.romStatusLine)
        }

        // 600 of 2,002 games go and come back at once, more than one EntriesChanged names (its "list again").
        function test_cards_change_in_place_data() {
            const out = []
            for (const way of ["pull", "return"])
                for (const what of ["order", "scroll", "focus"])
                    out.push({ tag: way + ", " + what, back: way === "return", what: what })
            return out
        }
        function test_cards_change_in_place(data) {
            start()
            Library.resetMockForTests("collection")
            tryVerify(() => Library.games.length > 1900, 5000)
            const grid = openGames()
            const theirs = grid.ids.filter(id => id.startsWith("rom:")).slice(0, 600)
            Library.mockSetRomPlace(theirs, place, true)
            tryVerify(() => Library.item(theirs[599]).installations[0].location === place, 3000)
            for (let i = 0; i < 6; ++i)
                keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Right)
            const id = grid.ids[grid.currentIndex]
            verify(theirs.includes(id), "the focus is on a game of the drive")
            const card = gameCard(id)
            tryVerify(() => card.focused && grid.contentY > 0 && !grid.moving, 2000)
            wait(Theme.glideMs + Theme.pageMs)
            if (data.back) {
                pull()
                Library.mockSetRomPlace(theirs, place, false)
                tryVerify(() => said.length === 1 && Library.mockPendingReplies() === 0, 3000)
                quiet()
            }
            const order = Array.from(grid.ids), top = grid.contentY
            listedSpy.clear()
            const before = GameData.mockCalls().length
            if (data.back)
                comeBack()
            else
                pull()
            compare(listedSpy.count, 0, "the drive itself reads no library")
            Library.mockSetRomPlace(theirs, place, data.back)
            tryVerify(() => card.stateText === (data.back ? "" : "Unavailable") && card.detail === (data.back ? "" : "On SANDISK"), 3000)
            quiet()
            wait(Theme.glideMs + Theme.pageMs)
            switch (data.what) {
            case "order": compare(grid.ids, order); break
            case "scroll": compare(grid.contentY, top); break
            case "focus":
                verify(card.activeFocus || grid.activeFocus)
                compare([grid.ids[grid.currentIndex], card.focused], [id, true])
                verify(gameCard(id) === card, "the same card: it was not made again")
                break
            }
            compare(listedSpy.count, 1, "the library is listed once, whatever the number of games")
            const calls = GameData.mockCalls().slice(before).map(c => c.op)
            verify(calls.every(op => ["locations", "locationDrives"].includes(op)) && calls.length <= 5, "no call for a game: " + calls.join())
        }

        // ---- look ----------------------------------------------------------------------------------------------------------------
        readonly property string longName: "The Big Black Backup Drive Of The House"
        readonly property string longTitle: "The Long Winter of the Northern Marches"
        readonly property var abouts: {
            const game = { drive: "SANDISK (64 GB)", count: 1, titles: [tc.longTitle], app: "Snes Player" }
            const job = { state: "job", drive: "SANDISK (64 GB)", check: false, way: "to", mayStop: true }
            return {
                "eject-game": Object.assign({ state: "game" }, game),
                "eject-games": { state: "game", drive: "SANDISK", count: 5, titles: ["Lanternfall", tc.longTitle, "Mock Racer", "a", "b"], app: "" },
                "eject-other": Object.assign({ state: "elsewhere" }, game),
                "eject-move": job,
                "eject-several": Object.assign({}, job, { way: "" }),
                "eject-check": Object.assign({}, job, { check: true }),
                "eject-move-other": Object.assign({}, job, { mayStop: false }),
                "pulled": Object.assign({ state: "pulled" }, game),
                "pulled-several": { state: "pulled", drive: "SANDISK", count: 3, titles: ["a", "b", "c"], app: "" }
            }
        }
        function test_the_cards_fit_data() {
            const out = []
            for (const lang of ["en", "tr"])
                for (const scale of [100, 150, 200])
                    out.push({ tag: lang + " " + scale, lang: lang, scale: scale })
            return out
        }
        function test_the_cards_fit(data) {
            start()
            play([e1])
            pull()
            cardUp("SANDISK was unplugged")
            DeviceSettings.language = data.lang
            Display.setUiScale(data.scale === 100 ? 0 : data.scale)
            tryCompare(Theme, "uiScale", data.scale / 100)
            for (const name of Object.keys(abouts)) {
                card().about = abouts[name]
                waitForRendering(card())
                const panel = findChild(card(), "gameDrivePanel")
                const top = panel.mapToItem(host, 0, 0).y
                const bottom = panel.mapToItem(host, 0, panel.height).y
                verify(top >= 0 && bottom <= find("hintBar").mapToItem(host, 0, 0).y + 0.5, name + ": " + top + " to " + bottom)
                tryVerify(() => bottom <= find("hintShade").y + 0.5, 1000, name + ": clear of the shade over the hints")
                const buttons = ["gameDriveCancel", "gameDriveGo"].map(button).filter(b => b.visible)
                for (const b of buttons)
                    verify(!findChild(b, b.objectName + "Label").truncated, name + ": the label of a button is cut: " + b.text)
                const left = buttons[0].mapToItem(panel, 0, 0).x
                const last = buttons[buttons.length - 1]
                fuzzyCompare(left, panel.width - last.mapToItem(panel, last.width, 0).x, 1, name + ": the buttons are in the middle")
            }
        }

        // RUY-2318: Home's hero with a game whose drive is away. At 200 % its reason takes two lines; Play and Details are
        // never under the hint shade, the reason is whole, and only where the block does not fit it is wider and then the
        // title's line gives room, never under typeTitle's.
        function test_the_heros_buttons_are_clear_of_the_shade_data() {
            const out = []
            for (const lang of ["en", "tr"])
                for (const scale of [100, 150, 200])
                    for (const edge of [0, 0.05, 0.1])
                        out.push({ tag: lang + " " + scale + ", edge " + edge * 100, lang: lang, scale: scale, edge: edge })
            return out
        }
        function test_the_heros_buttons_are_clear_of_the_shade(data) {
            start()
            shelve()
            focusGame(quest)
            pull()
            place_(false)
            showOnHome(quest)
            host.width = 1920
            host.height = 1080
            const edge = DeviceSettings.overscan
            DeviceSettings.language = data.lang
            DeviceSettings.overscan = data.edge
            Display.setUiScale(data.scale === 100 ? 0 : data.scale)
            tryCompare(Theme, "uiScale", data.scale / 100)
            keyClick(Qt.Key_Down)                   // the block comes back when it is entered
            for (let i = 0; i < 2 && !find("heroBlock").activeFocus; ++i)
                keyClick(Qt.Key_Up)
            const hero = find("heroBlock")
            const foot = item => item.mapToItem(tc.shell, 0, item.height).y
            const shade = () => find("hintShade").mapToItem(tc.shell, 0, 0).y
            tryVerify(() => hero.activeFocus && hero.opacity === 1)
            for (const button of [hero.playButton, hero.detailsButton])
                tryVerify(() => foot(button) <= shade() + 0.5, 2000,
                          button.objectName + " ends at " + Math.round(foot(button)) + ", the shade starts at " + Math.round(shade()))
            const note = find("heroNote")
            verify(note.text !== "" && !note.truncated, "the reason is whole: " + note.text)
            verify(hero.mapToItem(tc.shell, 0, 0).y >= find("sectionNav").mapToItem(tc.shell, 0, find("sectionNav").height).y, "under the top bar")
            verify(hero.titleHeight >= hero.fullTitleHeight * Theme.typeTitle / Theme.typeHero - 0.5, "the title's line is at least typeTitle's")
            if (data.edge < 0.1)
                compare(hero.titleHeight, hero.fullTitleHeight, "the title keeps its line where there is room")
            if (hero.tight)             // wider before the title gives anything
                compare(hero.width, tc.shell.width * (1 - 2 * data.edge))
            if (data.scale === 200 && data.edge === 0.1)
                verify(hero.tight, "200 % with a 10 % edge is the case that does not fit")
            if (shotsDir && data.edge !== 0) {
                while (Notifications.model.count > 0)       // no toast over the hero, nor one in the other language
                    Notifications.dismiss(Notifications.model.get(0).toastId)
                Notifications.pending = []
                wait(700)
                grabImage(tc.shell).save(shotsDir + "/41-clear-of-shade-hero-" + data.lang + "-" + data.scale
                                         + (data.edge > 0.05 ? "-edge10" : "") + ".png")
            }
            DeviceSettings.overscan = edge
        }

        readonly property var looks: [["", "en", 100, 1080], ["-tr", "tr", 100, 1080], ["-720", "en", 100, 720], ["-200", "en", 200, 1080], ["-200-tr", "tr", 200, 1080]]
        function look(shot) {
            host.width = shot[3] * 16 / 9
            host.height = shot[3]
            DeviceSettings.language = shot[1]
            Display.setUiScale(shot[2] === 100 ? 0 : shot[2])
            tryCompare(Theme, "uiScale", shot[2] / 100)
        }
        function test_zz_screenshots_cards() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start()
            play([e1])
            pull()
            cardUp("SANDISK was unplugged")
            for (const name of Object.keys(abouts)) {
                card().about = Object.assign({}, abouts[name], name === "eject-game" || name === "pulled" ? { titles: ["Lanternfall"], drive: "SANDISK" } : {})
                for (const shot of tc.looks) {
                    look(shot)
                    wait(500)                           // fades and glides
                    grabImage(tc.shell).save(shotsDir + "/29-drive-away-" + name + shot[0] + ".png")
                }
            }
        }
        // The library and a game's page while the drive is away and when it is back (RUY-2330).
        function test_zz_screenshots_library() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start()
            shelve()
            focusGame(quest)
            const shoot = name => {
                wait(600)                           // the glide, the fades and the art
                grabImage(tc.shell).save(shotsDir + "/30-drive-library-" + name + ".png")
            }
            for (const shot of tc.looks) {
                look(shot)
                clearToasts()
                pull()
                place_(false)
                tryVerify(() => said.length === 1, 3000)
                tryVerify(() => gameCard().stateText !== "")
                shoot("away" + shot[0])
                clearToasts()
                comeBack()
                place_(true)
                tryVerify(() => said.length === 1, 3000)
                shoot("back" + shot[0])
            }
            clearToasts()
            pull()
            place_(false)
            tryVerify(() => said.length === 1, 3000)
            for (const name of ["SANDISK", longName]) {
                GameDrives.locations = GameDrives.locations.map(l => Object.assign({}, l, { name: name }))
                for (const shot of tc.looks) {
                    look(shot)
                    openGame(quest)
                    clearToasts()
                    shoot((name === longName ? "page-long" : "page") + shot[0])
                    keyClick(Qt.Key_Return)
                    tryVerify(() => said.length === 1, 1000)
                    shoot((name === longName ? "refused-long" : "refused") + shot[0])
                    clearToasts()
                    keyClick(Qt.Key_Escape)
                    tryVerify(() => find("page_appDetail") === null, 3000)
                }
                if (name === longName) {
                    Library.mockRemoveItem(quest)          // the mock adds, it does not rename
                    Library.mockAddRom(quest, longTitle + " (Europe)", "vectrex", "")
                    Library.mockSetRomPlace([quest], place, false)
                    tryVerify(() => Library.item(quest).title.startsWith(longTitle))
                    focusGame(quest)                    // the name has moved it: at 200 % its card may be out of view
                    tryVerify(() => gameCard()?.title.startsWith(longTitle) && gameCard().detail !== "")
                    for (const shot of tc.looks) {
                        look(shot)
                        focusGame(quest)
                        shoot("away-long" + shot[0])
                    }
                    Library.mockRemoveItem(quest)
                    Library.mockAddRom(quest, "Mock Quest", "vectrex", "")
                    Library.mockSetRomPlace([quest], place, false)
                }
            }
            // A second drive of that name: the size is on both.
            const one = Object.assign({}, GameDrives.record(place), { name: "SANDISK", size: 64e9 })
            GameDrives.locations = [one, Object.assign({}, one, { id: "e".repeat(32), size: 128e9 })]
            for (const shot of tc.looks) {
                look(shot)
                shoot("away-twin" + shot[0])
            }
            // Home's hero.
            showOnHome(quest)
            for (const shot of tc.looks) {
                look(shot)
                keyClick(Qt.Key_Down)               // the block comes back when it is entered
                for (let i = 0; i < 2 && !find("heroBlock").activeFocus; ++i)
                    keyClick(Qt.Key_Up)
                tryVerify(() => find("heroBlock").activeFocus && find("heroBlock").opacity === 1)
                shoot("hero" + shot[0])
            }
        }
        function test_zz_screenshots_toasts() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start()
            for (const shot of tc.looks) {
                look(shot)
                clearToasts()
                pull()
                tryVerify(() => said.length === 1, 3000)
                wait(500)
                grabImage(tc.shell).save(shotsDir + "/29-drive-away-toast" + shot[0] + ".png")
                clearToasts()
                GameData.mockSetDrives({ "vol-stick": "free" })
                plugIn()
                tryVerify(() => said.length === 1, 3000)
                wait(500)
                grabImage(tc.shell).save(shotsDir + "/29-drive-away-back" + shot[0] + ".png")
            }
        }
    }
}
