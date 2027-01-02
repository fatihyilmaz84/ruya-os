import QtQuick
import QtTest
import RuyaShell
import "DialogPills.js" as DialogPills

// RUY-2290 (ADR-048 A42.1, 02 §1.12, 04 §5.18): a manager app's move, add-location and remove-location at the ROM door. The
// card is GameDriveCard over the app that asked (tst_storage_games has its own words and refusals); here: what is counted before it
// shows, the ends without a card, the list to choose a drive from, what the app hears, the admin at the confirmation, and a
// request that ends while its card is up. Player One (p1) is the admin; the stand-in ROM Manager is org.example.Retro. The mock
// collection: 1 Mock Quest (4 MiB), 2 Mock Racer (700), 3 Mock Kart 64 (32), 4 Mock Saga (3 discs, 1950).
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

    TestCase {
        id: tc
        name: "RomDoorDrives"
        when: windowShown

        readonly property string manager: "org.example.Retro"
        readonly property string e1: "00000000000000000000000000000001"
        readonly property string e2: "00000000000000000000000000000002"
        readonly property string e3: "00000000000000000000000000000003"
        readonly property string e4: "00000000000000000000000000000004"
        readonly property string joins: "000000000000000000000000000000a1"     // no entry yet
        readonly property real gb: 1e9

        property Shell shell: null
        property var front: null

        function find(name) { return findChild(tc.shell, name) }
        function door() { return find("romDoor") }
        function card() { return find("manageDriveCard") }
        function text(name) { return findChild(card(), name).text }
        function button(name) { return findChild(card(), name) }
        function answers() { return Platform.mockManageAnswers() }
        function calls(op) { return GameData.mockCalls().filter(c => c.op === op) }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.language = "en"
            Platform.mockReset()
            GameData.mockReset()
            Profiles.mockSetRole("p1", "admin")
            Library.resetMockForTests("")
            Session.mockReset()
            Storage.mockReset()
            Storage.mockUnplug("vol-old")                  // a drive no console can use: test_the_list_of_drives has one of those
            tryVerify(() => Storage.volumes.length === 1)
            Profiles.switchTo("p1", "1234")             // the library is a profile's
            tryCompare(Profiles, "activeProfile", "p1")
            launchedSpy.clear()
            clearToasts()
        }
        function cleanup() {
            GameData.mockFault("")
            GameData.mockReplyDelay(0)
            DeviceSettings.language = "en"
            DeviceSettings.overscan = 0.05
            Display.setUiScale(0)
            host.width = 1280
            host.height = 720
            if (tc.shell)
                tc.shell.destroy()
            tc.shell = null
            wait(0)
            tryVerify(() => GameDrives.followers === 0, 2000, "nobody follows the drives any more")
        }
        function clearToasts() {
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }
        function toasts() {
            const out = []
            for (let i = 0; i < Notifications.model.count; ++i)
                out.push(Notifications.model.get(i).text + "|" + Notifications.model.get(i).detail)
            return out
        }

        // Player One at Home, with the manager in front.
        function start() {
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = shellComponent.createObject(host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            Profiles.switchTo("p1", "1234")
            tryCompare(Profiles, "activeProfile", "p1")
            tryVerify(() => find("homePlay").activeFocus, 2000)
            Session.launch(manager, "p1")
            tryCompare(launchedSpy, "count", 1)
            const instance = launchedSpy.signalArguments[0][3]
            tryVerify(() => Session.running.some(r => r.instance === instance && r.state === "running"))
            front = createTemporaryObject(appComponent, host, { appId: manager, pid: Session.mockPidOf(instance) })
            tc.shell.addApp(front, "p1")
            tryVerify(() => front.activeFocus, 2000, "the app takes the focus")
        }
        // The stick is plugged in, and holds games when `name` is given: its location's id.
        function plug(name, facts) {
            GameData.mockSetDriveFacts("vol-stick", Object.assign({ name: name }, facts ?? {}))
            GameData.mockSetDrives({ "vol-stick": "free" })
            Storage.mockPlugStick()
            tryVerify(() => Storage.volumes.some(v => v.id === "vol-stick"))
            Storage.mockSetLabel("vol-stick", name)
            return locationOn("vol-stick")
        }
        // The drive at `volume` holds games now: the id of its location.
        function locationOn(volume) {
            let id = ""
            const heard = (call, status, location) => { id = location }
            GameData.addLocationFinished.connect(heard)
            GameData.addLocation(volume)
            tryVerify(() => id !== "")
            GameData.addLocationFinished.disconnect(heard)
            return id
        }
        function moved(ids, location) {
            GameData.move({ ids: ids }, location)
            tryVerify(() => GameData.jobs.length > 0 && GameData.jobs.every(j => j.state === "finished"), 2000)
        }

        function ask(action, args) {
            return Platform.mockManageRequest("p1", manager, action, args ?? {})
        }
        function askMove(ids, location) {
            return ask("move", { filter: ids ? { ids: ids } : {}, location: location })
        }
        function cardUp() {
            tryVerify(() => door().shown && card().shown, 3000, "the card shows")
            tryVerify(() => button("gameDriveCancel").activeFocus, 2000, "Cancel has the focus")
        }
        function press(name) {
            if (!button(name).activeFocus)
                keyClick(name === "gameDriveGo" ? Qt.Key_Right : Qt.Key_Left)
            tryVerify(() => button(name).activeFocus, 1000, name + " has the focus")
            keyClick(Qt.Key_Return)
        }
        // The request ended with this one answer, and the app has the keys again.
        function ended(request, status, job) {
            tryVerify(() => answers().length === 1, 3000, "one answer")
            compare([answers()[0].request, answers()[0].status, answers()[0].result], [request, status, "ok"])
            if (job !== undefined)
                compare(answers()[0].job, job)
            tryVerify(() => !door().shown && Platform.manageRequests.length === 0, 2000)
            tryVerify(() => front.activeFocus, 2000, "the app has the keys")
            compare(front.presses, 0, "and got none of the card's")
        }
        // The same, and no card was seen on the way.
        function endedWithoutCard(request, status) {
            let seen = false
            const look = () => { seen = seen || door().shown }
            door().shownChanged.connect(look)
            ended(request, status, "")
            door().shownChanged.disconnect(look)
            verify(!seen, "no card")
        }

        // ---- move ------------------------------------------------------------------------------------------------------------
        function test_a_move_is_asked_and_started() {
            const there = plug("SANDISK", { free: 44.5 * gb })
            start()
            const before = GameData.mockCalls().length
            const id = askMove([e1, e2, e3], there)
            cardUp()
            compare(text("gameDriveTitle"), "Move 3 games to SANDISK?")
            compare(text("gameDriveFacts"), Storage.formatBytes(736 * 1024 * 1024) + " from this console. SANDISK has 44.5 GB free.")
            compare(text("gameDriveBody"), "Each game is copied and checked before its old copy goes. You can keep playing. This can take a while. Keep the drive connected.")
            verify(!button("gameDriveLeft").visible)
            compare(text("gameDriveAsker"), "Asked by Retro Station.")
            compare([button("gameDriveGo").text, button("gameDriveGo").kind], ["Move", "neutral"])
            compare(find("inputRoute").route, "overlay", "the card holds the app's pads")
            compare(GameData.mockCalls().slice(before).map(c => c.op).sort(), ["countMove", "locations"], "what the card costs")
            compare(calls("move").length, 0, "nothing moves before the player says so")
            press("gameDriveGo")
            ended(id, "ok")
            const move = calls("move")[0]
            compare([calls("move").length, move.filter.ids, move.location, move.owner], [1, [e1, e2, e3], there, "p1"])
            const job = GameData.job(answers()[0].job)
            compare([job.kind, job.location], ["rom-move", there], "the app hears the job")
        }

        function test_one_game_is_named_data() {
            return [{ tag: "a disc set to the drive", back: false, title: "Move “Mock Saga” to SANDISK?", facts: "3 discs, 2 GB from this console. SANDISK has 44.5 GB free." },
                    { tag: "and back", back: true, title: "Move “Mock Saga” to this console?", facts: "3 discs, 2 GB from SANDISK. This console has 84 GB free." }]
        }
        function test_one_game_is_named(data) {
            const there = plug("SANDISK", { free: 44.5 * gb })
            GameData.mockSetFree(84 * gb)
            if (data.back)
                moved([e4], there)
            start()
            askMove([e4], data.back ? "internal" : there)
            cardUp()
            compare(text("gameDriveTitle"), data.title)
            compare(text("gameDriveFacts"), data.facts)
            compare(text("gameDriveBody"), "The game is copied and checked before its old copy goes. You can keep playing. This can take a while. Keep the drive connected.")
        }

        function test_the_whole_collection_from_several_places() {
            const there = plug("SANDISK", { free: 44.5 * gb })
            moved([e1], there)
            GameData.mockSetDrives({ "vol-stick": "free", "vol-stick-2": "free" })
            const other = locationOn("vol-stick-2")
            start()
            askMove(null, other)
            cardUp()
            verify(text("gameDriveFacts").includes(" from several places. "), text("gameDriveFacts"))
        }

        // What stays where it is, because of its drive, is said; the rest can go.
        function test_games_that_stay_data() {
            return [{ tag: "away", state: "", says: "1 more is not on a connected drive. It stays where it is." },
                    { tag: "read-only", state: "read-only", says: "1 more is on a drive that is read-only. It stays there." }]
        }
        function test_games_that_stay(data) {
            const there = plug("SANDISK")
            moved([e1], there)
            GameData.mockSetDrives(data.state === "" ? {} : { "vol-stick": data.state })
            start()
            const before = calls("move").length
            endedWithoutCard(askMove([e1], "internal"), "unavailable")
            compare(calls("move").length, before)
            // With one that can go there is a question.
            GameData.mockSetDrives(Object.assign({ "vol-stick-2": "free" }, data.state === "" ? {} : { "vol-stick": data.state }))
            askMove([e1, e2, e3], locationOn("vol-stick-2"))
            cardUp()
            compare(text("gameDriveTitle"), "Move 2 games to Mock drive?")
            compare(text("gameDriveLeft"), data.says)
        }

        function test_the_ends_of_a_move_without_a_card_data() {
            return [{ tag: "all there already", ids: [e1], to: "internal", status: "ok" },
                    { tag: "no such game", ids: ["f".repeat(32)], to: "drive", status: "ok" },
                    { tag: "no such location", ids: [e1], to: "9".repeat(32), status: "not-found" },
                    { tag: "the drive is away", ids: [e1], to: "drive", drives: {}, status: "unavailable" },
                    { tag: "the drive is read-only", ids: [e1], to: "drive", drives: { "vol-stick": "read-only" }, status: "read-only" },
                    { tag: "the library does not answer", ids: [e1], to: "drive", fault: "failed", status: "failed" }]
        }
        function test_the_ends_of_a_move_without_a_card(data) {
            const there = plug("SANDISK")
            if (data.drives)
                GameData.mockSetDrives(data.drives)
            start()
            GameData.mockFault(data.fault ?? "")
            endedWithoutCard(askMove(data.ids, data.to === "drive" ? there : data.to), data.status)
            compare(calls("move").length, 0, "nothing moved")
        }

        // No room, or a game that is open: the card says it, and there is only Cancel.
        function test_not_enough_room_data() {
            return [{ tag: "a drive", back: false, ids: [e1, e2, e3], title: "Not enough room on Ruya Stick", facts: "These 3 games need 771.8 MB. Ruya Stick has 100 MB free.",
                      body: "Choose fewer games, or free up space on the drive." },
                    { tag: "one game, this console", back: true, ids: [e2], title: "Not enough room on this console", facts: "This game needs 734 MB. This console has 100 MB free.",
                      body: "Free up space on this console." }]
        }
        function test_not_enough_room(data) {
            const there = plug("Ruya Stick")
            if (data.back) {
                moved([e2], there)
                GameData.mockSetFree(1e8)
            } else {
                GameData.mockSetDriveFacts("vol-stick", { name: "Ruya Stick", free: 1e8 })
            }
            start()
            const id = askMove(data.ids, data.back ? "internal" : there)
            const before = calls("move").length
            cardUp()
            compare(text("gameDriveTitle"), data.title)
            compare(text("gameDriveFacts"), data.facts)
            compare(text("gameDriveBody"), data.body)
            verify(!button("gameDriveGo").visible)
            keyClick(Qt.Key_Right)
            verify(button("gameDriveCancel").activeFocus, "nowhere to go")
            keyClick(Qt.Key_Return)
            ended(id, "cancelled", "")
            compare(calls("move").length, before, "nothing moved")
        }

        function test_an_open_game_data() {
            const mine = ids => ({ profile: "p1", app: "org.example.Retro", instance: "a", ids: ids })
            const other = ids => ({ profile: "p2", app: "org.example.Retro", instance: "b", ids: ids })
            return [
                { tag: "one of several", held: [mine([e2])], title: "Close Retro Station first", facts: "It has “Mock Racer” open, one of the 3 games to move.",
                  body: "Press Guide to go to it, then move the games again." },
                { tag: "the only one", ids: [e2], held: [mine([e2])], title: "Close Retro Station first", facts: "It has “Mock Racer” open.",
                  body: "Press Guide to go to it, then move the game again." },
                { tag: "several in one app", held: [mine([e1, e2])], title: "Close Retro Station first", facts: "It has 2 of these games open.",
                  body: "Press Guide to go to it, then move the games again." },
                { tag: "another profile's app", held: [other([e2])], title: "1 game is open", facts: "Another profile's app has some of these games open.",
                  body: "Close it in that profile, then move the games again." },
                { tag: "another profile's app, the only one", ids: [e2], held: [other([e2])], title: "1 game is open", facts: "Another profile's app has this game open.",
                  body: "Close it in that profile, then move the game again." },
                { tag: "none of the selection", held: [mine([e4])], title: "Move 3 games to SANDISK?" }
            ]
        }
        function test_an_open_game(data) {
            const there = plug("SANDISK")
            Platform.mockSetHeldOpen(data.held)
            start()
            const id = askMove(data.ids ?? [e1, e2, e3], there)
            cardUp()
            compare(text("gameDriveTitle"), data.title)
            if (!data.facts)
                return
            compare(text("gameDriveFacts"), data.facts)
            compare(text("gameDriveBody"), data.body)
            verify(!button("gameDriveGo").visible)
            keyClick(Qt.Key_Escape)
            ended(id, "cancelled", "")
        }
        // An open game that is at the target already is not in the way.
        function test_an_open_game_that_is_there_already() {
            const there = plug("SANDISK")
            moved([e2], there)
            Platform.mockSetHeldOpen([{ profile: "p1", app: manager, instance: "a", ids: [e2] }])
            start()
            askMove([e1, e2, e3], there)
            cardUp()
            compare(text("gameDriveTitle"), "Move 2 games to SANDISK?")
        }

        // The service looks again: what it refuses for a rule the card shows, never the app.
        function test_the_service_refuses_what_the_card_did_not_know_data() {
            return [{ tag: "in-use", title: "A game is open", then: () => GameData.mockSetOpen([e1]) },
                    { tag: "no-space", title: "Not enough room on SANDISK", then: () => GameData.mockSetDriveFacts("vol-stick", { name: "SANDISK", free: 1000 }) }]
        }
        function test_the_service_refuses_what_the_card_did_not_know(data) {
            const there = plug("SANDISK")
            start()
            const id = askMove([e1, e2], there)
            cardUp()
            data.then()
            press("gameDriveGo")
            tryVerify(() => text("gameDriveTitle") === data.title, 2000, text("gameDriveTitle"))
            verify(!button("gameDriveGo").visible)
            tryVerify(() => button("gameDriveCancel").activeFocus)
            compare(answers().length, 0, "the app hears nothing yet")
            keyClick(Qt.Key_Return)
            ended(id, "cancelled", "")
        }
        // RUY-2534: the buttons of every question about a drive read whole at 720p, 200 % and a 10 % edge.
        function test_the_cards_buttons_read_whole_data() {
            const out = []
            for (const action of ["add-location", "remove-location", "move"]) {
                for (const lang of ["en", "tr"])
                    out.push({ tag: action + " " + lang, action: action, lang: lang })
            }
            return out
        }
        function test_the_cards_buttons_read_whole(data) {
            let there = ""
            if (data.action === "add-location")
                plugAll(["vol-stick"], { "vol-stick": "free" })
            else
                there = plug("SANDISK")
            DeviceSettings.language = data.lang
            DeviceSettings.overscan = 0.1
            Display.setUiScale(200)
            tryCompare(Theme, "uiScale", 2)
            start()
            if (data.action === "move")
                askMove([e1, e2], there)
            else
                ask(data.action, there === "" ? {} : { location: there })
            cardUp()
            const buttons = find("gameDriveButtons")
            compare(buttons.shown.length, 2)
            compare(DialogPills.problem(tc, buttons), "")
        }
        // The card takes the keys the moment it shows, its fade still at 0: both pills are on screen for them then.
        function test_the_pills_are_there_with_the_focus() {
            const there = plug("SANDISK")
            start()
            const window = host.Window.window
            const seen = []
            const took = () => {
                if (window.activeFocusItem && window.activeFocusItem.objectName === "gameDriveCancel")
                    seen.push(find("gameDriveButtons").shown.length)
            }
            window.activeFocusItemChanged.connect(took)
            askMove([e1, e2], there)
            cardUp()
            window.activeFocusItemChanged.disconnect(took)
            compare(seen[0], 2)
        }
        function test_another_refusal_is_the_apps_to_word() {
            const there = plug("SANDISK")
            start()
            const id = askMove([e1, e2], there)
            cardUp()
            GameData.mockFault("busy")
            press("gameDriveGo")
            ended(id, "busy", "")
        }
        function test_the_numbers_follow_the_drive() {
            const there = plug("SANDISK", { free: 44.5 * gb })
            start()
            const id = askMove([e1, e2], there)
            cardUp()
            GameData.mockSetDriveFacts("vol-stick", { name: "SANDISK", free: 2 * gb })
            GameData.locationsChanged()
            tryVerify(() => text("gameDriveFacts").endsWith("SANDISK has 2 GB free."), 2000)
            verify(button("gameDriveCancel").activeFocus)
            GameData.mockSetDrives({})
            ended(id, "unavailable", "")
        }
        // Move takes what its filter takes when the player confirms, and the app can change that while the card is up: a game that
        // joins is in the numbers, and one that somebody else moved is out of them.
        function test_the_numbers_follow_the_entries() {
            const there = plug("SANDISK")
            start()
            const id = askMove([e1, joins], there)
            cardUp()
            compare(text("gameDriveTitle"), "Move “Mock Quest” to SANDISK?")
            keyClick(Qt.Key_Right)
            verify(button("gameDriveGo").activeFocus)
            GameData.entriesChanged()
            tryVerify(() => !card().counting, 2000)
            verify(button("gameDriveGo").activeFocus, "the card says the same: the focus stays")
            GameData.mockAddCopy(joins, e2)
            GameData.entriesChanged()
            tryVerify(() => text("gameDriveTitle") === "Move 2 games to SANDISK?", 2000, text("gameDriveTitle"))
            verify(button("gameDriveCancel").activeFocus, "it says something else: the player decides again")
            moved([e1, joins], there)
            ended(id, "ok", "")
        }
        // A change during a read is read after it, however many there were, for the first read too.
        function test_a_change_during_a_read_is_read_after_it_data() {
            return [{ tag: "before the card shows", up: false }, { tag: "while it shows", up: true }]
        }
        function test_a_change_during_a_read_is_read_after_it(data) {
            const there = plug("SANDISK")
            start()
            if (!data.up)
                GameData.mockReplyDelay(60)
            const before = calls("countMove").length
            askMove([e1, joins], there)
            if (data.up) {
                cardUp()
                GameData.mockReplyDelay(60)
                GameData.entriesChanged()
            }
            tryVerify(() => calls("countMove").length === before + (data.up ? 2 : 1))
            GameData.mockAddCopy(joins, e2)
            GameData.entriesChanged()
            GameData.locationsChanged()
            GameData.entriesChanged()
            cardUp()
            tryVerify(() => text("gameDriveTitle") === "Move 2 games to SANDISK?", 2000, text("gameDriveTitle"))
            tryVerify(() => !card().counting)
            compare(calls("countMove").length, before + (data.up ? 3 : 2), "one more read, not one each")
        }
        // A confirmation while the numbers are read again waits for them, and counts only when they are what the player saw.
        function test_a_confirmation_waits_for_the_numbers_data() {
            const out = []
            for (const action of ["move", "remove-location"])
                for (const then of ["same", "other", "cancel", "role lost"])
                    out.push({ tag: action + ", " + then, action: action, then: then })
            return out
        }
        function test_a_confirmation_waits_for_the_numbers(data) {
            const there = plug("SANDISK")
            const move = data.action === "move"
            if (!move)
                moved([e1], there)
            start()
            const op = move ? "move" : "removeLocation"
            const before = calls(op).length
            const id = move ? askMove([e1, joins], there) : ask("remove-location", { location: there })
            cardUp()
            keyClick(Qt.Key_Right)
            GameData.mockReplyDelay(100)
            if (data.then === "other")
                move ? GameData.mockAddCopy(joins, e2) : GameData.mockSetDriveFacts("vol-stick", { name: "SANDISK", entries: 500 })
            GameData.entriesChanged()
            verify(card().counting)
            press("gameDriveGo")
            verify(card().waiting && button("gameDriveGo").dimmed)
            compare(calls(op).length, before, "nothing is confirmed by old numbers")
            // RUY-2495: the host's card is not closed by the person change: the host answers when the send comes.
            if (data.then === "role lost") {
                Profiles.mockSetRole("p1", "standard")
                ended(id, "not-allowed", "")
                compare(calls(op).length, before, "nothing was called")
                return
            }
            if (data.then === "cancel") {
                keyClick(Qt.Key_Escape)
                ended(id, "cancelled", "")
                tryVerify(() => GameData.mockPendingReplies() === 0)
                wait(20)
                compare(calls(op).length, before)
                return
            }
            if (data.then === "other") {
                const words = () => move ? text("gameDriveTitle") : text("gameDriveFacts")
                const says = move ? "Move 2 games to SANDISK?" : "Its 500 games leave the library, for every profile."
                tryVerify(() => words() === says, 2000, words())
                tryVerify(() => button("gameDriveCancel").activeFocus && !button("gameDriveGo").dimmed, 1000, "it is asked again")
                compare([calls(op).length, answers().length], [before, 0])
                press("gameDriveGo")
            }
            ended(id, "ok")
            compare(calls(op).length, before + 1)
        }
        function test_the_number_of_a_remove_follows() {
            const there = plug("SANDISK")
            moved([e1], there)
            start()
            const id = ask("remove-location", { location: there })
            cardUp()
            compare(text("gameDriveFacts"), "Its 1 game leaves the library, for every profile.")
            moved([e2], there)
            tryVerify(() => text("gameDriveFacts") === "Its 2 games leave the library, for every profile.", 2000, text("gameDriveFacts"))
            // Settings stops using it meanwhile: there is nothing left to ask.
            GameData.removeLocation(there)
            ended(id, "not-found", "")
        }

        // The answer is the end of a request: nothing is read for it once more while the service takes it.
        function test_an_answered_request_reads_nothing_again_data() {
            return [{ tag: "move", action: "move", costs: { countMove: 1, locations: 1 } },
                    { tag: "nothing to move", action: "move", ids: [joins], costs: { countMove: 1, locations: 1 } },
                    { tag: "add", action: "add-location", costs: { locations: 1, locationDrives: 1 } },
                    { tag: "remove", action: "remove-location", costs: { locations: 1 } },
                    { tag: "no such place", action: "remove-location", place: "9".repeat(32), costs: { locations: 1 } }]
        }
        function test_an_answered_request_reads_nothing_again(data) {
            let there = ""
            if (data.action === "add-location")
                plugAll(["vol-stick"], { "vol-stick": "free" })
            else
                there = plug("SANDISK")
            start()
            const ops = ["countMove", "locations", "locationDrives"]
            const before = ops.map(op => calls(op).length)
            const id = data.action === "move" ? askMove(data.ids ?? [e1, e2], there) : ask(data.action, there === "" ? {} : { location: data.place ?? there })
            if (data.ids || data.place) {
                endedWithoutCard(id, data.place ? "not-found" : "ok")
            } else {
                cardUp()
                keyClick(Qt.Key_Escape)
                ended(id, "cancelled", "")
            }
            wait(20)
            compare(ops.map((op, i) => calls(op).length - before[i]), ops.map(op => data.costs[op] ?? 0))
        }

        // A name from outside is shown as it is, whatever is in it.
        function test_a_name_with_a_mark_of_ours() {
            const there = plug("A%2 %1", { free: 44.5 * gb })
            start()
            askMove([e4], there)
            cardUp()
            compare(text("gameDriveTitle"), "Move “Mock Saga” to A%2 %1?")
            verify(text("gameDriveFacts").endsWith("A%2 %1 has 44.5 GB free."), text("gameDriveFacts"))
            card().again(Object.assign({}, card().move, { title: "100%2" }))
            compare(text("gameDriveTitle"), "Move “100%2” to A%2 %1?")
        }
        // The request is over when the service refuses the move the player confirmed: the player hears it, in a toast.
        function test_a_move_that_did_not_start_after_its_request_ended() {
            const there = plug("SANDISK")
            start()
            const id = askMove([e1, e2], there)
            cardUp()
            GameData.mockReplyDelay(100)
            GameData.mockFault("busy")
            press("gameDriveGo")
            Platform.mockCloseRequest(id, true, "timeout")
            tryVerify(() => toasts().length === 1, 2000)
            compare(toasts()[0], "The games were not moved|The game library is busy. Try again in a moment.")
            compare(answers().length, 0)
        }

        // ---- the admin, at the confirmation too ----
        function test_no_admin_any_more_changes_nothing_data() {
            return [{ tag: "move", action: "move", op: "move" }, { tag: "add", action: "add-location", op: "addLocation" },
                    { tag: "remove", action: "remove-location", op: "removeLocation" }]
        }
        function test_no_admin_any_more_changes_nothing(data) {
            const there = data.action === "add-location" ? "" : plug("SANDISK")
            if (data.action === "add-location") {
                GameData.mockSetDrives({ "vol-stick": "free" })
                Storage.mockPlugStick()
                tryVerify(() => Storage.volumes.some(v => v.id === "vol-stick"))
            }
            start()
            const before = calls(data.op).length
            const id = data.action === "move" ? askMove([e1, e2], there) : ask(data.action, there === "" ? {} : { location: there })
            cardUp()
            // Who asked is not the admin at the console any more by the time the press arrives.
            page().asked = Object.assign({}, page().asked, { profile: "p2" })
            press("gameDriveGo")
            ended(id, "not-allowed", "")
            compare(calls(data.op).length, before, "nothing was called")
        }
        function test_a_standard_profile_is_refused_at_once_data() {
            return [{ tag: "move", args: { filter: {}, location: "internal" } }, { tag: "add-location", args: {} },
                    { tag: "remove-location", args: { location: "0".repeat(32) } }]
        }
        function test_a_standard_profile_is_refused_at_once(data) {
            Profiles.switchTo("p2", "")
            tryCompare(Profiles, "activeProfile", "p2")
            const id = Platform.mockManageRequest("p2", manager, data.tag, data.args)
            tryVerify(() => answers().length === 1)
            compare([answers()[0].request, answers()[0].status], [id, "not-allowed"])
            compare(Platform.manageRequests.length, 0)
        }

        // The role itself goes while the card is up: the card goes, and a press reaches the app alone.
        function test_a_role_that_is_lost_takes_the_card_along() {
            const there = plug("SANDISK")
            start()
            const before = calls("move").length
            askMove([e1, e2], there)
            cardUp()
            keyClick(Qt.Key_Right)
            Profiles.mockSetRole("p1", "standard")
            tryVerify(() => !door().shown && front.activeFocus, 2000)
            keyClick(Qt.Key_Return)
            compare([calls("move").length, front.presses], [before, 1])
        }

        // ---- a request that ends while its card is up ----
        function test_a_request_that_ends_takes_its_card_along_data() {
            const out = []
            for (const reason of ["timeout", "ended", "root"])
                for (const action of ["move", "add-location", "remove-location"])
                    out.push({ tag: action + ", " + reason, action: action, reason: reason })
            return out
        }
        function test_a_request_that_ends_takes_its_card_along(data) {
            const there = data.action === "add-location" ? "" : plug("SANDISK")
            if (there === "") {
                GameData.mockSetDrives({ "vol-stick": "free" })
                Storage.mockPlugStick()
                tryVerify(() => Storage.volumes.some(v => v.id === "vol-stick"))
            }
            start()
            const ops = ["move", "addLocation", "removeLocation"]
            const before = ops.map(op => calls(op).length)
            const id = data.action === "move" ? askMove([e1, e2], there) : ask(data.action, there === "" ? {} : { location: there })
            cardUp()
            Platform.mockCloseRequest(id, true, data.reason)
            tryVerify(() => !door().shown && !card().opened, 2000, "the card goes, not only out of sight")
            tryVerify(() => front.activeFocus)
            keyClick(Qt.Key_Return)
            compare(ops.map(op => calls(op).length), before, "nothing is called")
            compare(answers().length, 0, "and nothing answered")
            tryCompare(GameDrives, "followers", 0)
            // The next request is asked afresh.
            GameData.mockSetDrives({ "vol-stick": "free" })
            ask("remove-location", { location: "9".repeat(32) })
            tryVerify(() => answers().length === 1)
            compare(answers()[0].status, "not-found")
        }
        // It ends before its numbers are in, or while the move it was confirmed for is asked: no card, no answer.
        function test_a_request_that_ends_while_something_is_on_its_way_data() {
            return [{ tag: "the numbers", confirm: false }, { tag: "the move", confirm: true }]
        }
        function test_a_request_that_ends_while_something_is_on_its_way(data) {
            const there = plug("SANDISK")
            start()
            const before = calls("move").length
            if (!data.confirm)
                GameData.mockReplyDelay(100)
            const id = askMove([e1, e2], there)
            if (data.confirm) {
                cardUp()
                GameData.mockReplyDelay(100)
                press("gameDriveGo")
                verify(card().busy)
            }
            Platform.mockCloseRequest(id, true, "timeout")
            tryVerify(() => GameData.mockPendingReplies() === 0 && Platform.manageRequests.length === 0, 2000)
            wait(20)
            verify(!door().shown && !card().opened)
            compare(answers().length, 0)
            compare(calls("move").length, before + (data.confirm ? 1 : 0))
            tryVerify(() => front.activeFocus)
        }
        function test_a_switch_of_the_profile_takes_the_card_along() {
            const there = plug("SANDISK")
            start()
            const before = calls("move").length
            askMove([e1, e2], there)
            cardUp()
            Profiles.lock()
            tryVerify(() => !door().shown && !card().shown, 2000)
            compare([calls("move").length, answers().length], [before, 0])
        }
        // The Hub over the card: it waits, and comes back as it was.
        function test_the_hub_holds_the_card() {
            const there = plug("SANDISK")
            start()
            const id = askMove([e1, e2], there)
            cardUp()
            const read = calls("countMove").length
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemPanel").open && !card().shown, 2000)
            compare(answers().length, 0)
            keyClick(Qt.Key_Escape)
            cardUp()
            compare(calls("countMove").length, read, "nothing is read again")
            press("gameDriveGo")
            ended(id, "ok")
        }

        function inHub() {
            let item = host.Window.activeFocusItem
            while (item && item !== find("systemPanel"))
                item = item.parent
            return item !== null
        }
        // The player opens the Hub while the confirmation waits for the numbers: the Hub keeps the focus when they come.
        function test_the_hub_keeps_the_focus_when_a_confirmation_goes_out() {
            const there = plug("SANDISK")
            start()
            const before = calls("move").length
            askMove([e1, e2], there)
            cardUp()
            GameData.mockReplyDelay(400)
            GameData.entriesChanged()
            press("gameDriveGo")
            verify(card().waiting)
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemPanel").open && !card().shown && inHub(), 2000)
            verify(card().waiting, "the numbers are not in yet")
            tryVerify(() => calls("move").length === before + 1, 2000)
            verify(inHub())
            tryVerify(() => answers().length === 1, 2000)
            verify(inHub())
        }

        // ---- add-location ----
        function plugAll(ids, drives) {
            GameData.mockSetDrives(drives)
            Storage.mockPlug(ids)
            tryVerify(() => ids.every(id => Storage.volumes.some(v => v.id === id)))
        }
        function listUp() {
            tryVerify(() => door().shown && find("driveSheet").enabled, 3000, "the list shows")
        }
        function row(volume) { return find("driveSheetRow_" + volume) }

        function test_the_only_drive_goes_straight_to_the_card() {
            plugAll(["vol-stick"], { "vol-stick": "free" })
            start()
            const id = ask("add-location")
            cardUp()
            verify(!find("driveSheet").visible)
            compare(text("gameDriveTitle"), "Use Ruya Stick for games?")
            compare(text("gameDriveFacts"), "You can move games to it and play them from it.")
            compare(text("gameDriveAsker"), "Asked by Retro Station.")
            press("gameDriveGo")
            ended(id, "ok", "")
            compare([calls("addLocation").length, calls("addLocation")[0].volume], [1, "vol-stick"])
        }
        function test_the_check_of_a_used_drive_is_the_apps_job() {
            plugAll(["vol-stick"], { "vol-stick": "free" })
            GameData.mockSetCheck({ added: 212, bytes: 1000 })
            start()
            const id = ask("add-location")
            cardUp()
            press("gameDriveGo")
            ended(id, "ok")
            compare(GameData.job(answers()[0].job).kind, "rom-check")
        }
        function test_the_list_of_drives() {
            plugAll(["vol-stick-2", "vol-stick", "vol-stick-raw", "vol-card"],
                    { "vol-stick": "free", "vol-stick-2": "free", "vol-stick-raw": "unsupported", "vol-card": "read-only" })
            GameData.addLocation("vol-stick-2")
            start()
            const id = ask("add-location")
            listUp()
            compare(find("driveSheetTitle").text, "Choose a drive for games")
            compare(find("driveSheetAsker").text, "Asked by Retro Station.")
            tryVerify(() => row("vol-stick").activeFocus, 2000, "the first one that can be used")
            compare(row("vol-stick").detail, "exFAT · 44.5 GB free of 64 GB")
            compare(row("vol-stick-2").detail, "Already used for games")
            compare(row("vol-stick-raw").detail, "Its format is not supported. Formatting it as exFAT on a computer erases it.")
            compare(row("vol-card").detail, "Read-only. Turn off its lock switch, then plug it in again.")
            compare(["vol-stick", "vol-stick-2", "vol-stick-raw", "vol-card"].map(v => row(v).dimmed), [false, true, true, true])
            compare(["vol-stick", "vol-card"].map(v => findChild(row(v), "chevron").visible), [true, false], "one that opens nothing has no chevron")
            // One that can't be used takes the focus and does nothing.
            for (let i = 0; i < 5 && !row("vol-card").activeFocus; ++i)
                keyClick(Qt.Key_Down)
            verify(row("vol-card").activeFocus)
            compare(tc.shell.hintList.map(h => h.action), ["back"])
            keyClick(Qt.Key_Return)
            verify(find("driveSheet").enabled && !card().shown)
            for (let i = 0; i < 5 && !row("vol-stick").activeFocus; ++i)
                keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Return)
            cardUp()
            compare(text("gameDriveTitle"), "Use Ruya Stick for games?")
            // Back is the list it was chosen from, on its drive; Back there is the end.
            keyClick(Qt.Key_Escape)
            listUp()
            tryVerify(() => row("vol-stick").activeFocus)
            compare(answers().length, 0)
            keyClick(Qt.Key_Return)
            cardUp()
            keyClick(Qt.Key_Return)
            listUp()
            tryVerify(() => row("vol-stick").activeFocus, 2000, "Cancel does the same")
            keyClick(Qt.Key_Escape)
            ended(id, "cancelled", "")
            compare(calls("addLocation").length, 1, "only the test's own")
        }
        // Why a drive can't be used can be read: whole, and not dimmed with its row.
        function test_the_reasons_are_whole_data() { return test_the_cards_fit_data() }
        function test_the_reasons_are_whole(data) {
            const states = ["unsupported", "read-only", "twin", "added"]
            plugAll(["vol-stick", "vol-stick-2"], { "vol-stick": "free", "vol-stick-2": "free" })
            start()
            DeviceSettings.language = data.lang
            Display.setUiScale(data.scale === 100 ? 0 : data.scale)
            tryCompare(Theme, "uiScale", data.scale / 100)
            ask("add-location")
            listUp()
            for (const state of states) {
                GameData.mockSetDrives({ "vol-stick": state === "added" ? "free" : state, "vol-stick-2": "free" })
                if (state === "added")
                    GameData.addLocation("vol-stick")
                GameData.locationsChanged()
                tryVerify(() => row("vol-stick").detail === GameDriveText.cannotChoose(state), 2000, state)
                const detail = findChild(row("vol-stick"), "detail")
                tryVerify(() => detail.width > 0 && !detail.truncated, 1000, state + " is whole: " + detail.text)
                fuzzyCompare(detail.color.a, 1, 0.01)
                const top = detail.parent.mapFromItem(findChild(row("vol-stick"), "label"), 0, 0).y
                verify(top >= 0 && detail.y + detail.height <= row("vol-stick").height, "in its row")
            }
        }
        // The size of the UI changes under the list: the drive with the focus is still whole in it.
        function test_the_focused_drive_is_in_sight_at_every_size() {
            const all = ["vol-stick", "vol-stick-2", "vol-stick-raw", "vol-card"]
            plugAll(all, { "vol-stick": "free", "vol-stick-2": "free", "vol-stick-raw": "unsupported", "vol-card": "read-only" })
            start()
            ask("add-location")
            listUp()
            for (let i = 0; i < 5 && (row("vol-card") === null || !row("vol-card").activeFocus); ++i)
                keyClick(Qt.Key_Down)
            const list = find("driveSheetList")
            const top = () => row("vol-card").mapToItem(list, 0, 0).y
            for (const [scale, height] of [[150, 720], [200, 720], [100, 1080], [100, 720], [200, 1080], [100, 1080]]) {
                host.width = height * 16 / 9
                host.height = height
                Display.setUiScale(scale === 100 ? 0 : scale)
                tryCompare(Theme, "uiScale", scale / 100)
                waitForRendering(list)
                tryVerify(() => row("vol-card") !== null && row("vol-card").activeFocus, 1000)
                tryVerify(() => top() >= -0.5 && top() + row("vol-card").height <= list.height + 0.5, 1000,
                          "whole in the list at " + scale + ", " + height + ": " + top() + " of " + list.height)
            }
        }
        function test_back_on_the_list_is_cancel() {
            plugAll(["vol-stick", "vol-card"], { "vol-stick": "free", "vol-card": "free" })
            start()
            const id = ask("add-location")
            listUp()
            tryVerify(() => row("vol-stick").activeFocus)
            keyClick(Qt.Key_Escape)
            ended(id, "cancelled", "")
        }
        function test_no_drive_and_then_one() {
            start()
            const id = ask("add-location")
            listUp()
            compare(find("driveSheetNoneText").text, "No drive to use. Connect a USB drive.")
            tryVerify(() => find("driveSheetCancel").activeFocus)
            compare(tc.shell.hintList.map(h => h.action), ["accept", "back"])
            plugAll(["vol-stick"], { "vol-stick": "free" })
            tryVerify(() => row("vol-stick") !== null && row("vol-stick").activeFocus && !row("vol-stick").dimmed, 3000, "the drive is in the list")
            // Another one comes: the focus stays on it.
            plugAll(["vol-stick-2"], { "vol-stick": "free", "vol-stick-2": "free" })
            tryVerify(() => row("vol-stick-2") !== null && !row("vol-stick-2").dimmed, 3000)
            tryVerify(() => row("vol-stick").activeFocus)
            keyClick(Qt.Key_Return)
            cardUp()
            press("gameDriveGo")
            ended(id, "ok", "")
        }
        // The last thing that is read fails: the drives are known, and the player is asked.
        function test_a_read_that_fails_last() {
            plugAll(["vol-stick"], { "vol-stick": "free" })
            start()
            GameData.mockReplyDelay(50)
            ask("add-location")
            tryVerify(() => GameDrives.reading)
            GameData.entriesChanged()               // the locations once more, after the drives
            GameData.mockFault("failed")
            tryVerify(() => GameData.mockPendingReplies() === 0 && !GameDrives.reading, 2000)
            GameData.mockFault("")
            cardUp()
            compare(text("gameDriveTitle"), "Use Ruya Stick for games?")
        }
        function test_a_refusal_follows_the_language() {
            plugAll(["vol-stick"], { "vol-stick": "free" })
            start()
            ask("add-location")
            cardUp()
            GameData.mockFault("not-found")
            press("gameDriveGo")
            tryVerify(() => card().step === "refused", 2000)
            compare(text("gameDriveFacts"), "The drive is no longer connected.")
            DeviceSettings.language = "tr"
            tryVerify(() => text("gameDriveFacts") === "Sürücü artık bağlı değil.", 1000, text("gameDriveFacts"))
        }
        // Why a drive can't be used is the player's to know; the app hears a word that says nothing of it.
        function test_a_refused_drive_data() {
            return [{ tag: "twin", status: "failed" }, { tag: "no-space", status: "failed" }, { tag: "busy", status: "busy" }, { tag: "not-found", status: "failed" }]
        }
        function test_a_refused_drive(data) {
            plugAll(["vol-stick"], { "vol-stick": "free" })
            start()
            const id = ask("add-location")
            cardUp()
            GameData.mockFault(data.tag)
            press("gameDriveGo")
            tryVerify(() => card().step === "refused", 2000)
            compare(text("gameDriveTitle"), "Ruya Stick can't be used for games")
            compare(answers().length, 0, "it is read first")
            tryVerify(() => button("gameDriveCancel").activeFocus)
            keyClick(Qt.Key_Return)
            ended(id, data.status, "")
        }
        // From the list it is the list again, as after Cancel: another drive may do.
        function test_a_refused_drive_from_the_list_data() {
            return [{ tag: "Close", key: Qt.Key_Return, fault: "twin" }, { tag: "Back", key: Qt.Key_Escape, fault: "no-space" },
                    { tag: "no admin", key: Qt.Key_Return, fault: "not-allowed", status: "not-allowed" }]
        }
        function test_a_refused_drive_from_the_list(data) {
            plugAll(["vol-stick", "vol-card"], { "vol-stick": "free", "vol-card": "free" })
            start()
            const id = ask("add-location")
            listUp()
            for (let i = 0; i < 3 && !row("vol-card").activeFocus; ++i)
                keyClick(Qt.Key_Down)
            verify(row("vol-card").activeFocus)
            keyClick(Qt.Key_Return)
            cardUp()
            GameData.mockFault(data.fault)
            press("gameDriveGo")
            tryVerify(() => card().step === "refused", 2000)
            GameData.mockFault("")
            tryVerify(() => button("gameDriveCancel").activeFocus)
            keyClick(data.key)
            if (data.status) {
                ended(id, data.status, "")
                return
            }
            listUp()
            tryVerify(() => row("vol-card").activeFocus, 2000, "on the drive that was refused")
            compare(answers().length, 0, "the app hears nothing yet")
            // The other drive, and its own answer.
            for (let i = 0; i < 3 && !row("vol-stick").activeFocus; ++i)
                keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Return)
            cardUp()
            press("gameDriveGo")
            ended(id, "ok", "")
        }

        // ---- remove-location ----
        function test_a_drive_is_no_longer_used() {
            const there = plug("SANDISK")
            moved([e1, e2], there)
            start()
            const id = ask("remove-location", { location: there })
            cardUp()
            compare(text("gameDriveTitle"), "Stop using SANDISK for games?")
            compare(text("gameDriveFacts"), "Its 2 games leave the library, for every profile.")
            compare(button("gameDriveGo").kind, "danger")
            press("gameDriveGo")
            ended(id, "ok", "")
            compare(calls("removeLocation").map(c => c.location), [there])
        }
        // "not-found": it went between the numbers and the press.
        function test_a_remove_that_is_refused_data() {
            return [{ tag: "busy" }, { tag: "not-found" }, { tag: "failed" }]
        }
        function test_a_remove_that_is_refused(data) {
            const there = plug("SANDISK")
            start()
            const id = ask("remove-location", { location: there })
            cardUp()
            GameData.mockFault(data.tag)
            press("gameDriveGo")
            ended(id, data.tag, "")
        }

        // ---- the words at every size ----
        function test_the_cards_fit_data() {
            const out = []
            for (const lang of ["en", "tr"])
                for (const scale of [100, 150, 200])
                    out.push({ tag: lang + " " + scale, lang: lang, scale: scale })
            return out
        }
        readonly property string longName: "The Big Black Backup Drive Of The House"
        function test_the_cards_fit(data) {
            const there = plug(longName)
            start()
            DeviceSettings.language = data.lang
            Display.setUiScale(data.scale === 100 ? 0 : data.scale)
            tryCompare(Theme, "uiScale", data.scale / 100)
            askMove([e1, e2], there)
            cardUp()
            compare(text("gameDriveFacts").includes("The Big"), false, "the sentences say the drive: " + text("gameDriveFacts"))
            const base = { state: "ask", count: 120, bytes: 9.6 * gb, need: 9.7 * gb, to: there, toName: longName, free: 44.5 * gb, from: "internal", fromName: "",
                           title: "", discs: 1, away: 3, readonly: 2, open: { count: 1, title: "The Long Winter of the Northern Marches", app: "Snes Player", elsewhere: false } }
            for (const state of ["ask", "room", "open"]) {
                card().again(Object.assign({}, base, { state: state }))
                waitForRendering(card())
                const panel = findChild(card(), "gameDrivePanel")
                const top = panel.mapToItem(host, 0, 0).y
                const bottom = panel.mapToItem(host, 0, panel.height).y
                verify(top >= 0 && bottom <= find("hintBar").mapToItem(host, 0, 0).y + 0.5, state + ": " + top + " to " + bottom)
                compare(text("gameDriveBody") === card().words.brief, state === "ask" && data.scale >= 200, "how a move works is left out there")
            }
        }

        // ---- screenshots ----
        readonly property var looks: [["", "en", 100, 1080], ["-tr", "tr", 100, 1080], ["-720", "en", 100, 720], ["-720-tr", "tr", 100, 720],
                                      ["-200", "en", 200, 1080], ["-200-tr", "tr", 200, 1080]]
        function shoot(name) {
            for (const shot of tc.looks) {
                host.width = shot[3] * 16 / 9
                host.height = shot[3]
                DeviceSettings.language = shot[1]
                Display.setUiScale(shot[2] === 100 ? 0 : shot[2])
                tryCompare(Theme, "uiScale", shot[2] / 100)
                clearToasts()
                wait(700)                               // fades and glides
                grabImage(tc.shell).save(shotsDir + "/28-drive-door-" + name + shot[0] + ".png")
            }
        }
        function test_zz_screenshots_move() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const there = plug("SANDISK", { free: 44.5 * gb })
            start()
            askMove([e4], there)
            cardUp()
            shoot("move-one")
            const many = { state: "ask", count: 120, bytes: 9.6 * gb, need: 9.7 * gb, to: there, toName: "SANDISK", free: 44.5 * gb, from: "internal", fromName: "",
                           title: "", discs: 1, away: 0, readonly: 0, open: { count: 0, title: "", app: "", elsewhere: false } }
            const show = (name, more) => { card().again(Object.assign({}, many, more)); shoot(name) }
            show("move", {})
            show("move-left", { away: 3, readonly: 2 })
            show("move-long", { toName: tc.longName })
            show("move-back", { to: "internal", toName: "", from: there, fromName: "SANDISK", free: 84 * gb })
            show("move-room", { state: "room", toName: "Ruya Stick", free: 9e8 })
            show("move-open", { state: "open", open: { count: 1, title: "Lanternfall", app: "Snes Player", elsewhere: false } })
            show("move-open-other", { state: "open", open: { count: 3, title: "Lanternfall", app: "", elsewhere: true } })
        }
        function test_zz_screenshots_add() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start()
            const none = ask("add-location")
            listUp()
            shoot("add-none")
            plugAll(["vol-stick", "vol-stick-2", "vol-stick-raw", "vol-card"],
                    { "vol-stick": "free", "vol-stick-2": "free", "vol-stick-raw": "unsupported", "vol-card": "read-only" })
            GameData.addLocation("vol-stick-2")
            tryVerify(() => row("vol-stick") !== null && !row("vol-stick").dimmed && row("vol-stick-2").dimmed, 3000)
            shoot("add-choose")
            for (let i = 0; i < 5 && (row("vol-card") === null || !row("vol-card").activeFocus); ++i)     // at 200 % the list builds a row when it comes into sight
                keyClick(Qt.Key_Down)
            verify(row("vol-card").activeFocus)
            shoot("add-choose-dimmed")
            page().use(page().rows.find(r => r.volume === "vol-stick"))
            cardUp()
            shoot("add")
            GameData.mockReplyDelay(60000)
            press("gameDriveGo")
            tryVerify(() => card().busy)
            shoot("add-busy")
            card().answered("no-space", "")
            shoot("add-refused")
        }
        function page() { return find("manageDrive") }
        function test_zz_screenshots_remove() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const there = plug("SANDISK", { entries: 214, bytes: 18.4 * gb })
            start()
            ask("remove-location", { location: there })
            cardUp()
            shoot("remove")
        }
    }
}
