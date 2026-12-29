import QtQuick
import QtTest
import RuyaShell
import "Admins.js" as Admins
import "SettingsNav.js" as SettingsNav

// Settings -> Storage, games on a drive (RUY-2296, 04 section 5.18, 02 section 1.12) against the mocks of Storage and
// GameData: the menu, the rows and the note for each state of a drive; the card (use, stop using) with its PIN step and
// every answer; a call that takes long, whose card or pane was left, or whose drive was pulled; the rows that change in
// place; the check with its progress, its end and its result sheet; what one opening costs. "Ada" is a standard profile,
// "Player One" the admin (PIN 1234).
Item {
    id: host
    width: 1280
    height: 720

    SignalSpy { id: addedSpy; target: Storage; signalName: "driveAdded" }

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }
    // The card as an app's request will show it (RUY-2290).
    Component {
        id: cardComponent
        GameDriveCard { anchors.fill: parent; u: 1 }
    }

    TestCase {
        id: tc
        name: "StorageGames"
        when: windowShown

        property Shell shell: null
        readonly property string stick: "storageVol_vol-stick"
        readonly property string hex: "0123456789abcdef0123456789abcdef"

        function find(name) { return findChild(tc.shell, name) }
        function row(name) { const r = find(name); return r !== null && r.visible ? r : null }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            Storage.mockReset()
            addedSpy.clear()
            GameData.mockReset()
            tryVerify(() => Storage.volumes.length === 2)
            GameDrives.locations = []
            GameDrives.locationsKnown = false
            GameDrives.locationsFailed = false
            GameDrives.driveStates = {}
            GameDrives.statesFailed = false
            GameDrives.volumeOf = {}
            GameDrives.leftFrom = {}
            GameDrives.watched = []
            GameDrives.asks = []
            GameDrives.settled = {}
            GameDriveAway.ejects = []
            GameDriveAway.pulls = []
            GameDriveAway.arrivals = []
            Profiles.switchTo("p2", "")             // plug("added") adds the drive as somebody
            tryCompare(Profiles, "activeProfile", "p2")
        }

        function cleanup() {
            GameData.mockFault("")
            GameData.mockReplyDelay(0)
            DeviceSettings.language = "en"
            Display.setUiScale(0)
            clearToasts()
            Profiles.mockSetRole("p1", "admin")             // a test takes it away
            Thermal.mockSet("mock:cpu", "cpu", 50, "normal")
            if (tc.shell)
                tc.shell.destroy()
            tc.shell = null
            wait(0)
            tryVerify(() => GameDrives.followers === 0)
            Admins.remove(tc, Profiles)
        }

        readonly property string toastText: toasts().join()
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

        // Signs in and opens Settings > Storage.
        function start(who) {
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = shellComponent.createObject(host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => !GameDrives.reading)
            readBefore = reads()
            tryVerify(() => Profiles.profiles.length === 3)
            tryVerify(() => find("profileList").activeFocus, 2000)
            const id = who === "admin" ? "p1" : who === "guest" ? "p3" : "p2"
            Profiles.switchTo(id, who === "admin" ? "1234" : "")
            tryCompare(Profiles, "activeProfile", id)
            tryVerify(() => find("homePlay") !== null && find("homePlay").activeFocus, 3000)
            openStorage()
            clearToasts()
        }
        function openStorage() {
            keyClick(Qt.Key_Up)
            for (let i = 0; i < 5; ++i)
                keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "settings")
            tryVerify(() => find("categoryList").activeFocus, 2000)
            SettingsNav.select(tc, "storage")
            keyClick(Qt.Key_Right)
            tryVerify(() => find("paneStorage").visible)
            tryVerify(() => find("storageInternal").activeFocus, 2000)
        }
        // A stick that is `state`; "added": it holds games already (`facts`).
        function plug(state, facts) {
            GameData.mockSetDriveFacts("vol-stick", Object.assign({ name: "Ruya Stick" }, facts ?? {}))
            GameData.mockSetDrives({ "vol-stick": state === "added" ? "free" : state })
            Storage.mockPlugStick()
            tryVerify(() => Storage.volumes.length === 3)
            tryCompare(addedSpy, "count", 1, 3000)      // or its toast comes in the middle of a test
            clearToasts()
            if (state === "added")
                GameData.addLocation("vol-stick")
        }
        function unplug() {
            GameData.mockSetDrives({})
            Storage.eject("vol-stick")
            tryVerify(() => Storage.volumes.length === 2)
        }
        // ListLocations and LocationDrives asked so far, and before the page was opened.
        property var readBefore: []
        function reads() { return [calls("locations"), calls("locationDrives")] }
        // KINGSTON is plugged in where the stick was, with the same volume id: "pulled", the stick left the list first, or
        // "one list", it is replaced within one.
        function swap(how) {
            if (how === "pulled")
                unplug()
            GameData.mockSwapDrive("vol-stick")
            GameData.mockSetDriveFacts("vol-stick", { name: "KINGSTON" })
            Storage.mockSwapVolume("vol-stick", "KINGSTON")
            if (how === "pulled")
                Storage.mockPlugStick()
            tryVerify(() => Storage.volumes.some(v => v.id === "vol-stick" && v.label === "KINGSTON"))
        }
        function location() { return GameDrives.locationOn("vol-stick") }
        function used() { tryVerify(() => location() !== "" && GameDrives.record(location()) !== undefined, 3000, "the stick is in use") }

        function goTo(name) {
            tryVerify(() => row(name) !== null, 3000, name + " exists")
            for (let i = 0; i < 25 && !find(name).activeFocus; ++i)
                keyClick(Qt.Key_Down)
            for (let i = 0; i < 25 && !find(name).activeFocus; ++i)
                keyClick(Qt.Key_Up)
            tryVerify(() => find(name).activeFocus, 2000, name + " has the focus")
        }
        function menu() { return find("optionsMenu") }
        function menuLabels(item) {
            return (item.objectName === "menuRowLabel" ? [item] : []).concat(...Array.from(item.children).map(menuLabels))
        }
        function menuIds() { return menu().rows.map(r => (r.divider ? "/" : "") + r.id).join() }
        function openMenu(volume) {
            goTo(volume ? "storageVol_" + volume : tc.stick)
            keyClick(Qt.Key_Return)
            tryVerify(() => menu().shown && menu().activeFocus, 2000, "the menu is open")
        }
        function closeMenu() {
            keyClick(Qt.Key_Escape)
            tryVerify(() => !menu().shown)
        }
        function choose(action, volume) {
            openMenu(volume)
            for (let i = 0; i < 8 && menu().rows[menu().current].id !== action; ++i)
                keyClick(Qt.Key_Down)
            compare(menu().rows[menu().current].id, action)
            keyClick(Qt.Key_Return)
            tryVerify(() => !menu().shown)
        }
        function card() { return find("storageGameDriveCard") }
        function cardOpen(step) { tryVerify(() => card() !== null && card().shown && card().step === step, 3000, "the card is at " + step) }
        function text(name) { return findChild(card(), name).text }
        function button(name) { return findChild(card(), name) }
        function press(name) {
            if (!button(name).activeFocus)
                keyClick(name === "gameDriveGo" ? Qt.Key_Right : Qt.Key_Left)
            tryVerify(() => button(name).activeFocus, 1000, name + " has the focus")
            keyClick(Qt.Key_Return)
        }
        function enterPin(pin) {
            tryVerify(() => find("gameDrivePinPad").shown, 2000, "the PIN pad is open")
            for (const ch of pin)
                keyClick(Qt.Key_0 + Number(ch))
            keyClick(Qt.Key_Enter)
        }
        function calls(op) { return GameData.mockCalls().filter(c => c.op === op).length }
        function hints() {
            return ControlState.resolveHints(host.Window.activeFocusItem, find("paneStorage").hints).map(h => h.text).join()
        }
        // The names of the rows under the stick, from top to bottom as they are drawn.
        function rowsOf(id) {
            return Array.from(find("storageInternal").parent.children)
                .filter(c => c.visible && (c.objectName ?? "").startsWith("storageScan_" + id + "_"))
                .sort((a, b) => a.y - b.y).map(r => r.label + "=" + r.value)
        }

        // ---- the menu, its note and the rows, per state ----
        function test_menu_and_note_data() {
            const erase = "Can't be used for games: its format is not supported. Formatting it as exFAT on a computer erases it."
            return [
                { tag: "free", state: "free", menu: "use,packages,rescan,/eject", note: "" },
                { tag: "added", state: "added", menu: "look,packages,rescan,/stopUsing,eject", note: "" },
                { tag: "unsupported", state: "unsupported", menu: "packages,rescan,/eject", note: erase },
                { tag: "read-only", state: "read-only", menu: "packages,rescan,/eject",
                  note: "Can't be used for games: it is read-only. Turn off its lock switch, then plug it in again." },
                { tag: "twin", state: "twin", menu: "packages,rescan,/eject",
                  note: "This is a copy of a drive you already use for games. Unplug one of the two." },
                { tag: "failed", state: "free", fault: "failed", menu: "packages,rescan,/eject",
                  note: "Games can't be set up on drives right now." },
                { tag: "guest", state: "free", who: "guest", menu: "packages,rescan,/eject", note: "" },
                { tag: "guest and a drive in use", state: "added", who: "guest", menu: "packages,rescan,/eject", note: "" }
            ]
        }
        function test_menu_and_note(data) {
            if (data.fault)
                GameData.mockFault(data.fault)
            plug(data.state)
            start(data.who ?? "standard")
            if (data.state === "added" && !data.who)
                used()
            else if (!data.who)
                tryVerify(() => GameDrives.stateOf("vol-stick") === (data.fault ?? data.state))
            tryVerify(() => Storage.scans["vol-stick"] !== undefined && Storage.scans["vol-stick"].state !== "running")
            openMenu()
            compare(menuIds(), data.menu)
            compare(find("paneStorage").volumeNote("vol-stick"), data.note)
            closeMenu()
            compare(row("storageScan_vol-stick_check"), null)
            if (data.who === "guest") {
                compare(reads(), readBefore, "a guest's pane does not ask")
                verify(!rowsOf("vol-stick").some(r => r.startsWith("Games=") && r.includes("None")))
            }
        }

        function test_games_row_takes_the_place_of_the_scans_number() {
            plug("added", { entries: 214, bytes: 18400000000 })
            start()
            used()
            tryCompare(row("storageScan_vol-stick_cat:games"), "value", "214 games · 18.4 GB")
            compare(rowsOf("vol-stick").filter(r => r.startsWith("Games=")).length, 1, "one number of games")
            compare(rowsOf("vol-stick")[0], "Games=214 games · 18.4 GB", "first")
        }
        function test_no_games_yet() {
            plug("added")
            start()
            used()
            tryCompare(row("storageScan_vol-stick_cat:games"), "value", "None yet")
            compare(row("storageScan_vol-stick_none"), null)
        }

        // ---- what an opening costs ----
        function test_one_read_of_each_per_opening_and_per_change() {
            plug("added")
            start()
            used()
            tryVerify(() => GameDrives.locationsCall === 0 && GameDrives.drivesCall === 0)
            compare(reads(), readBefore.map(n => n + 1), "opening the page")
            // Many changes while one read is on its way: one more read, not one each.
            GameData.mockReplyDelay(100)
            for (let i = 0; i < 5; ++i)
                GameDrives.refresh()
            tryVerify(() => GameDrives.locationsCall === 0 && GameDrives.drivesCall === 0, 2000)
            compare(reads(), readBefore.map(n => n + 3))
        }
        function test_the_count_follows_the_library() {
            plug("added", { entries: 3, bytes: 1000000 })
            start()
            used()
            GameData.mockSetDriveFacts("vol-stick", { name: "Ruya Stick", entries: 4, bytes: 1000000 })
            const drives = calls("locationDrives")
            GameData.entriesChanged()
            tryCompare(row("storageScan_vol-stick_cat:games"), "value", "4 games · 1 MB")
            compare(calls("locationDrives"), drives, "the drives are not asked for a game")
        }

        // ---- using a drive ----
        function test_admin_uses_a_drive_without_a_pin() {
            plug("free")
            start("admin")
            tryVerify(() => GameDrives.stateOf("vol-stick") === "free")
            choose("use")
            cardOpen("ask")
            tryVerify(() => button("gameDriveCancel").activeFocus, 1000, "Cancel first")
            compare(text("gameDriveTitle"), "Use Ruya Stick for games?")
            compare(button("gameDriveGo").text, "Use for games")
            compare(text("gameDriveFacts"), "You can move games to it and play them from it.")
            verify(!button("gameDriveAsker").visible)
            GameData.mockReplyDelay(300)
            press("gameDriveGo")
            cardOpen("busy")
            compare(button("gameDriveGo").text, "Setting up…")
            compare(text("gameDriveBody"), "This can take a few minutes. Keep the drive connected.")
            verify(button("gameDriveGo").activeFocus && button("gameDriveGo").dimmed && button("gameDriveCancel").dimmed)
            compare(card().modalHints.length, 0)
            keyClick(Qt.Key_Return)                     // a second press
            keyClick(Qt.Key_Escape)                     // and Back
            verify(card().shown && card().busy, "nothing happens while the call runs")
            tryVerify(() => !card().shown, 3000)
            compare(calls("addLocation"), 1)
            used()
            tryVerify(() => row(tc.stick).activeFocus, 2000, "the drive's row has the focus again")
            compare(toasts().length, 0, "the rows say it")
        }
        function test_a_standard_profile_needs_an_admins_pin() {
            plug("free")
            start()
            tryVerify(() => GameDrives.stateOf("vol-stick") === "free")
            choose("use")
            cardOpen("ask")
            press("gameDriveGo")
            cardOpen("pin")
            enterPin("9999")
            wait(50)
            compare(calls("addLocation"), 0, "a wrong PIN asks the service nothing")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !card().shown)
            compare(calls("addLocation"), 0)
            tryVerify(() => row(tc.stick).activeFocus)
            choose("use")
            cardOpen("ask")
            press("gameDriveGo")
            enterPin("1234")
            tryVerify(() => !card().shown, 3000)
            compare(calls("addLocation"), 1)
            used()
        }
        // RUY-2310.
        function test_the_second_of_two_admins_can_approve() {
            plug("free")
            start()
            tryVerify(() => GameDrives.stateOf("vol-stick") === "free")
            Admins.add(tc, Profiles)
            choose("use")
            cardOpen("ask")
            press("gameDriveGo")
            tryVerify(() => find("gameDrivePinPad").choosing, 2000)
            keySender.hold(host.Window.window, Qt.Key_Escape, 4)
            tryVerify(() => !card().shown)
            tryVerify(() => row(tc.stick).activeFocus, 2000, "a held Back goes no further than the pane")
            choose("use")
            cardOpen("ask")
            press("gameDriveGo")
            Admins.chooseSecond(tc, find("gameDrivePinPad"))
            enterPin("5678")
            tryVerify(() => !card().shown, 3000)
            compare(calls("addLocation"), 1)
        }
        function test_cancel_and_back_ask_nothing_data() { return [{ tag: "Cancel", key: Qt.Key_Return }, { tag: "Back", key: Qt.Key_Escape }] }
        function test_cancel_and_back_ask_nothing(data) {
            plug("free")
            start("admin")
            tryVerify(() => GameDrives.stateOf("vol-stick") === "free")
            choose("use")
            cardOpen("ask")
            tryVerify(() => button("gameDriveCancel").activeFocus)
            keyClick(data.key)
            tryVerify(() => !card().shown)
            compare(calls("addLocation"), 0)
            tryVerify(() => row(tc.stick).activeFocus)
        }

        function test_add_refusals_data() {
            return [
                { tag: "unsupported", retry: false, says: "Its format is not supported. Formatting it as exFAT on a computer erases it." },
                { tag: "read-only", retry: false, says: "It is read-only. Turn off its lock switch, then plug it in again." },
                { tag: "twin", retry: false, says: "This is a copy of a drive you already use for games. Unplug one of the two." },
                { tag: "not-found", retry: false, says: "The drive is no longer connected." },
                { tag: "no-space", retry: true, says: "There is no room left on the drive. Delete something on it first." },
                { tag: "limit-reached", retry: false, says: "16 drives are in use for games. Stop using one of them first." },
                { tag: "busy", retry: true, says: "The game library is busy. Try again in a moment." },
                { tag: "not-allowed", retry: false, says: "This profile can't change drives for games." },
                { tag: "invalid-argument", retry: true, says: "The drive could not be prepared. Try again. If that does not help, check it on a computer." },
                { tag: "failed", retry: true, says: "The drive could not be prepared. Try again. If that does not help, check it on a computer." }
            ]
        }
        function test_add_refusals(data) {
            plug("free")
            start("admin")
            tryVerify(() => GameDrives.stateOf("vol-stick") === "free")
            choose("use")
            cardOpen("ask")
            GameData.mockFault(data.tag)
            press("gameDriveGo")
            cardOpen("refused")
            compare(text("gameDriveTitle"), "Ruya Stick can't be used for games")
            compare(text("gameDriveFacts"), data.says)
            compare(button("gameDriveGo").visible, data.retry)
            compare(text("gameDriveCancel"), "Close")
            tryVerify(() => button("gameDriveCancel").activeFocus)
            compare(toasts().length, 0)
            GameData.mockFault("")
            if (data.retry) {
                press("gameDriveGo")                    // no second PIN, no second question
                tryVerify(() => !card().shown, 3000)
                compare(calls("addLocation"), 2)
                used()
            } else {
                keyClick(Qt.Key_Return)
                tryVerify(() => !card().shown)
                compare(calls("addLocation"), 1)
            }
        }

        // The pane was left while the call ran: the answer is a toast, and until then nothing asks twice.
        function test_an_answer_after_the_pane_was_left_data() {
            return [{ tag: "refused", fault: "no-space", toast: "Ruya Stick not set up|There is no room left on the drive. Delete something on it first." },
                    { tag: "ok", fault: "", toast: "" }]
        }
        function test_an_answer_after_the_pane_was_left(data) {
            plug("free")
            start("admin")
            tryVerify(() => GameDrives.stateOf("vol-stick") === "free")
            choose("use")
            cardOpen("ask")
            GameData.mockFault(data.fault)
            GameData.mockReplyDelay(400)
            press("gameDriveGo")
            cardOpen("busy")
            tc.shell.destroy()
            tc.shell = null
            tryCompare(GameDrives, "followers", 0)
            compare(GameDrives.asking("vol-stick").how, "add")
            compare(GameDrives.add("vol-stick", "Ruya Stick", "add", false), 0, "the call that is on its way is the one")
            compare(calls("addLocation"), 1)
            tryVerify(() => GameDrives.asks.length === 0, 3000)
            compare(toasts().join(), data.toast)
        }
        function test_the_drive_is_pulled_while_the_call_runs() {
            plug("free")
            start("admin")
            tryVerify(() => GameDrives.stateOf("vol-stick") === "free")
            choose("use")
            cardOpen("ask")
            GameData.mockReplyDelay(300)
            GameData.mockFault("not-found")
            press("gameDriveGo")
            cardOpen("busy")
            unplug()
            cardOpen("refused")
            compare(text("gameDriveFacts"), "The drive is no longer connected.")
            GameData.mockFault("")
            keyClick(Qt.Key_Return)
            tryVerify(() => !card().shown)
            tryVerify(() => find("paneStorage").activeFocus, 2000, "its row is gone; the pane has the focus")
        }

        // ---- another drive with the same volume id ----
        function test_a_question_ends_when_its_drive_goes_data() {
            const out = []
            for (const how of ["pulled", "one list"])
                for (const step of ["ask", "pin", "refused", "busy"])
                    out.push({ tag: step + ", " + how, step: step, how: how })
            return out
        }
        function test_a_question_ends_when_its_drive_goes(data) {
            plug("free")
            start(data.step === "pin" ? "standard" : "admin")
            tryVerify(() => GameDrives.stateOf("vol-stick") === "free")
            choose("use")
            cardOpen("ask")
            if (data.step === "refused")
                GameData.mockFault("no-space")
            if (data.step === "busy") {
                GameData.mockReplyDelay(300)
                GameData.mockFault("failed")                // an answer that offers Try again
            }
            if (data.step !== "ask")
                press("gameDriveGo")
            cardOpen(data.step)
            if (data.step === "refused")
                verify(button("gameDriveGo").visible, "Try again is there")
            const sent = calls("addLocation")
            swap(data.how)
            if (data.step === "busy")
                compare(GameDrives.asking("vol-stick"), undefined, "the other drive is not being set up")
            tryVerify(() => card().step === "refused" && text("gameDriveFacts") === "The drive is no longer connected.", 2000)
            GameData.mockFault("")
            GameData.mockReplyDelay(0)
            compare(text("gameDriveTitle"), "Ruya Stick can't be used for games")
            verify(!find("gameDrivePinPad").shown)
            verify(!button("gameDriveGo").visible, "nothing to try again")
            verify(button("gameDriveCancel").activeFocus)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryVerify(() => !card().shown)
            compare(calls("addLocation"), sent, "the other drive is not touched")
        }
        function test_looking_ends_when_its_drive_goes_data() { return [{ tag: "pulled" }, { tag: "one list" }] }
        function test_looking_ends_when_its_drive_goes(data) {
            plug("added")
            start()
            used()
            const sent = calls("addLocation")
            choose("look")
            tryVerify(() => find("gameDrivePinPad").shown, 2000)
            swap(data.tag)
            tryVerify(() => !card().shown && !find("gameDrivePinPad").shown, 2000)
            verify(toasts().includes("Ruya Stick not searched|The drive is no longer connected."), toasts().join())
            compare(calls("addLocation"), sent)
            tryVerify(() => find("paneStorage").activeFocus)
        }
        // The location goes with its drive, whether LocationDrives answers late, fails, or answers what it read before.
        function test_another_drive_has_not_the_firsts_games_data() {
            return [{ tag: "pulled, read held", how: "pulled", held: true }, { tag: "one list, read held", how: "one list", held: true },
                    { tag: "pulled, read fails", how: "pulled" }, { tag: "one list, read fails", how: "one list" },
                    { tag: "one list, an old answer", how: "one list", old: true }]
        }
        function test_another_drive_has_not_the_firsts_games(data) {
            plug("added", { entries: 214, bytes: 18400000000 })
            start("admin")
            used()
            const id = location()
            tryVerify(() => GameDrives.locationsCall === 0 && GameDrives.drivesCall === 0)
            goTo(tc.stick)
            if (data.held || data.old)
                GameData.mockReplyDelay(300)
            if (data.old)
                GameDrives.refresh()                        // asked while the first drive is there
            if (!data.held)
                GameData.mockFault("failed")
            swap(data.how)
            const other = () => {
                compare(location(), "")
                verify(!find("paneStorage").volumeOptionRows("vol-stick").some(r => r.id === "look" || r.id === "stopUsing"))
                verify(!rowsOf("vol-stick").includes("Games=214 games · 18.4 GB"), rowsOf("vol-stick").join())
                compare(row("storageAway_" + id).label, "Ruya Stick")
                verify(row("storageAway_" + id).activeFocus, "the first drive's row has the focus still")
                compare(row(tc.stick).label, "KINGSTON")
            }
            other()
            tryVerify(() => GameDrives.locationsCall === 0 && GameDrives.drivesCall === 0 && GameData.mockPendingReplies() === 0, 3000)
            other()
            GameData.mockFault("")
            GameData.mockReplyDelay(0)
            GameDrives.refresh()
            tryVerify(() => GameDrives.stateOf("vol-stick") === "free")
            other()
            choose("use")
            cardOpen("ask")
            compare(text("gameDriveTitle"), "Use KINGSTON for games?")
        }
        // The first drive's call is still on its way when KINGSTON's card makes its own: each answer goes to who asked.
        function test_the_firsts_answer_is_not_the_nexts_data() {
            const lost = "Ruya Stick not searched|The drive is no longer connected."
            const left = "Ruya Stick not set up|The drive is no longer connected."
            const out = []
            for (const how of ["pulled", "one list"]) {
                out.push({ tag: "look refused, " + how, how: how, first: "look", answer: "failed", toast: lost })
                out.push({ tag: "add refused, " + how, how: how, first: "add", answer: "failed", toast: left })
                out.push({ tag: "add ok, " + how, how: how, first: "add", answer: "", toast: "" })
            }
            return out
        }
        function test_the_firsts_answer_is_not_the_nexts(data) {
            const told = () => toasts().filter(t => t.includes(" not ")).join()     // the rest is of the drives that come and go
            plug("free")
            start("admin")
            tryVerify(() => GameDrives.stateOf("vol-stick") === "free")
            GameData.mockReplyDelay(5000)               // the answers are given by hand below, in the order that is asked for
            GameData.mockFault(data.answer)
            const first = GameDrives.add("vol-stick", "Ruya Stick", data.first, false)       // its card was left
            GameData.mockReplyDelay(0)
            GameData.mockFault("")
            swap(data.how)
            tryVerify(() => GameDrives.stateOf("vol-stick") === "free" && (data.answer !== "" || GameDrives.locations.length === 1))
            compare(row("storageScan_vol-stick_check"), null, "KINGSTON is not being set up")
            choose("use")
            cardOpen("ask")
            GameData.mockReplyDelay(5000)
            GameData.mockFault("no-space")
            press("gameDriveGo")
            cardOpen("busy")
            compare(GameDrives.asks.length, 2, "both are on their way")
            const second = GameDrives.asks[1].token
            GameData.addLocationFinished(first, data.answer === "" ? "ok" : data.answer, data.answer === "" ? GameDrives.locations[0].id : "", "")
            compare(GameDrives.asks.length, 1)
            verify(card().shown && card().busy, "KINGSTON's own call still runs")
            compare(told(), data.toast)
            compare(location(), "", "nothing of the first drive is on KINGSTON")
            verify(!find("paneStorage").volumeOptionRows("vol-stick").some(r => r.id === "stopUsing"))
            GameData.addLocationFinished(second, "no-space", "", "")
            compare(card().step, "refused")
            compare(text("gameDriveTitle"), "KINGSTON can't be used for games")
            compare(text("gameDriveFacts"), "There is no room left on the drive. Delete something on it first.")
            compare(told(), data.toast, "its card says it")
        }
        // The drive was pulled while it was searched and is in another port by now: the answer does not say that it is away.
        function test_a_late_ok_moves_no_drive() {
            plug("added")
            start("admin")
            used()
            const id = location()
            GameData.mockReplyDelay(300)
            GameDrives.add("vol-stick", "Ruya Stick", "look", false)
            GameDrives.forget("vol-stick")
            GameDrives.volumeOf = { [id]: "vol-old" }
            tryVerify(() => GameDrives.asks.length === 0, 3000)
            compare(GameDrives.holder("vol-old"), id)
        }
        // The one call for a drive is somebody else's (an app's card, RUY-2290): this card says so and takes no answer of it.
        function test_a_call_that_is_on_its_way_already() {
            plug("free")
            start("admin")
            tryVerify(() => GameDrives.stateOf("vol-stick") === "free")
            choose("use")
            cardOpen("ask")
            GameData.mockReplyDelay(500)
            GameDrives.add("vol-stick", "Ruya Stick", "add", false)
            press("gameDriveGo")
            cardOpen("refused")
            compare(text("gameDriveFacts"), "The game library is busy. Try again in a moment.")
            compare(calls("addLocation"), 1)
            tryVerify(() => GameDrives.asks.length === 0, 3000)
            verify(card().shown && card().step === "refused", "the other's answer is not this card's")
        }
        function test_the_next_drive_has_no_state_until_it_is_read_data() { return [{ tag: "pulled" }, { tag: "one list" }] }
        function test_the_next_drive_has_no_state_until_it_is_read(data) {
            plug("read-only")
            start("admin")
            tryVerify(() => GameDrives.stateOf("vol-stick") === "read-only")
            tryVerify(() => GameDrives.drivesCall === 0)
            GameData.mockReplyDelay(400)
            swap(data.tag)
            compare(GameDrives.stateOf("vol-stick"), "")
            verify(!find("paneStorage").volumeNote("vol-stick").includes("read-only"), "nothing is said of KINGSTON yet")
            tryVerify(() => GameDrives.stateOf("vol-stick") === "free", 3000)
        }
        function test_an_open_menu_closes_when_its_drive_goes_data() { return [{ tag: "pulled" }, { tag: "one list" }] }
        function test_an_open_menu_closes_when_its_drive_goes(data) {
            plug("free")
            start("admin")
            tryVerify(() => GameDrives.stateOf("vol-stick") === "free")
            openMenu()
            swap(data.tag)
            tryVerify(() => !menu().shown, 2000, "the menu was the first drive's")
            tryVerify(() => find("paneStorage").activeFocus)
            openMenu()                                  // KINGSTON has its own
            compare(menuIds(), "use,packages,rescan,/eject")
            closeMenu()
        }

        // ---- an SD card after Eject: it stays in its reader, listed and not mounted ----
        function test_an_ejected_card_keeps_its_one_row_data() { return [{ tag: "with games", used: true }, { tag: "without", used: false }] }
        function test_an_ejected_card_keeps_its_one_row(data) {
            GameData.mockSetDriveFacts("vol-card", { name: "Camera Card", entries: 5, bytes: 1000000 })
            GameData.mockSetDrives({ "vol-card": "free" })
            Storage.mockPlug(["vol-card"])
            tryVerify(() => Storage.volumes.length === 3)
            tryCompare(addedSpy, "count", 1, 3000)
            if (data.used)
                GameData.addLocation("vol-card")
            start("admin")
            tryVerify(() => GameDrives.stateOf("vol-card") === (data.used ? "added" : "free") && (!data.used || GameDrives.locations.length === 1), 3000)
            const item = row("storageVol_vol-card")
            const pane = find("paneStorage")
            goTo("storageVol_vol-card")
            choose("eject", "vol-card")
            GameData.mockSetDrives({})
            tryCompare(item, "value", "Ejected", 2000)
            const id = GameDrives.locationOn("vol-card")
            compare(id !== "", data.used)
            for (let i = 0; i < 3; ++i) {
                const keys = JSON.stringify(pane.shownDrives().map(d => d.key))
                compare(Array.from(pane.shownDrives()).filter(d => d.id === "vol-card" || d.location === id && id !== "").length, 1, "one row")
                verify(row("storageVol_vol-card") === item && item.activeFocus, "the same row, with the focus")
                Storage.mockRepublish()
                wait(50)
                tryVerify(() => GameDrives.drivesCall === 0 && GameDrives.locationsCall === 0)
                compare(JSON.stringify(pane.shownDrives().map(d => d.key)), keys, "nothing is made again")
            }
            verify(!item.hasOptions)
            if (data.used) {
                compare(row("storageAway_" + id), null, "not a second time as a drive that is away")
                compare(item.detail, "Plug it in to play them")
                compare(rowsOf("vol-card").join(), "Games=5 games · 1 MB")
                compare(hints(), "Stop using…,Back")
                Display.setUiScale(200)
                tryCompare(item, "detail", "Ejected", 2000)
                keyClick(Qt.Key_Return)
                cardOpen("ask")
                compare(text("gameDriveTitle"), "Stop using Camera Card for games?")
            } else {
                compare(item.detail, "")
                compare(hints(), "Why,Back")
                clearToasts()
                keyClick(Qt.Key_Return)
                compare(toasts().join(), "Plug it in again to use it.|")
            }
        }

        // What an admin started is nothing for a guest, nor its answer for anybody else.
        function test_a_call_is_told_to_who_asked_data() {
            return [{ tag: "a guest, add", to: "p3", how: "add" }, { tag: "a guest, look", to: "p3", how: "look" },
                    { tag: "another profile, add", to: "p2", how: "add" }, { tag: "another profile, look", to: "p2", how: "look" },
                    { tag: "who asked", to: "p1", how: "add", told: true }]
        }
        function test_a_call_is_told_to_who_asked(data) {
            plug("free")
            start("admin")
            tryVerify(() => GameDrives.stateOf("vol-stick") === "free")
            GameData.mockReplyDelay(400)
            GameData.mockFault("no-space")
            GameDrives.add("vol-stick", "Ruya Stick", data.how, false)
            tryVerify(() => row("storageScan_vol-stick_check") !== null, 2000)
            if (data.to !== "p1") {
                Profiles.switchTo(data.to, "")
                tryCompare(Profiles, "activeProfile", data.to)
                clearToasts()
            }
            find("paneStorage").syncRows()
            compare(row("storageScan_vol-stick_check") !== null, data.to !== "p3")
            compare(GameDrives.asks.length, 1, "it is still on its way")
            tryVerify(() => GameDrives.asks.length === 0, 3000)
            compare(toasts().some(t => t.startsWith("Ruya Stick not")), data.told === true, toasts().join())
        }

        // RUY-2495: the admin's word on the card was one person's. A refused add keeps it for Try again, never for the next one.
        function test_an_approval_ends_with_its_person_data() {
            return [{ tag: "typed, then a guest", who: "standard", next: () => Profiles.switchTo("p3", "") },
                    { tag: "an admin's own, then a guest", who: "admin", next: () => Profiles.switchTo("p3", "") },
                    { tag: "the role is lost", who: "admin", next: () => Profiles.mockSetRole("p1", "standard") }]
        }
        function test_an_approval_ends_with_its_person(data) {
            plug("free")
            start(data.who)
            tryVerify(() => GameDrives.stateOf("vol-stick") === "free")
            choose("use")
            cardOpen("ask")
            GameData.mockFault("failed")                    // an answer that offers Try again
            press("gameDriveGo")
            if (data.who !== "admin")
                enterPin("1234")
            cardOpen("refused")
            const sent = calls("addLocation")
            const person = Profiles.person
            data.next()
            tryVerify(() => Profiles.person !== person)
            tryVerify(() => !card().shown && !card().opened, 2000, "the card is over")
            GameData.mockFault("")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            wait(20)
            compare(calls("addLocation"), sent, "nothing goes out")
        }

        // RUY-2495: a card that ends while something lies over it moves no focus; when that goes, the keys are on the
        // page. (Guide does nothing over a dialog, so the Hub cannot come over this card; a notice can.)
        function test_a_card_that_ends_under_a_notice_takes_no_focus() {
            plug("free")
            start("admin")
            tryVerify(() => GameDrives.stateOf("vol-stick") === "free")
            choose("use")
            cardOpen("ask")
            GameData.mockReplyDelay(500)
            press("gameDriveGo")
            cardOpen("busy")
            Thermal.mockSet("mock:cpu", "cpu", 97, "critical")
            const onNotice = () => tc.shell.hasAncestor(host.Window.activeFocusItem, find("thermalNotice"))
            tryVerify(onNotice, 2000, "the notice has the keys")
            tryVerify(() => !card().opened, 3000, "the add ended")
            verify(onNotice(), "and keeps them")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("paneStorage").activeFocus, 2000, "back on the Storage pane")
        }

        // ---- a drive that goes and comes ----
        function test_rows_change_in_place_when_the_drive_goes_and_comes() {
            plug("added", { entries: 214, bytes: 18400000000 })
            start()
            used()
            const id = location()
            goTo(tc.stick)
            const item = find(tc.stick)
            unplug()
            tryVerify(() => row("storageAway_" + id) !== null, 2000, "it keeps its row")
            const away = row("storageAway_" + id)
            verify(away === item, "the same row")
            verify(away.activeFocus, "with the focus")
            compare(away.label, "Ruya Stick")
            compare(away.value, "Not connected")
            compare(hints(), "Stop using…,Back")
            verify(away.y < row("storageVol_vol-internal").y, "before the drives without games")
            tryCompare(row("storageScan_" + id + "_cat:games"), "value", "214 games · 18.4 GB")
            GameData.mockSetDrives({ "vol-stick": "free" })
            Storage.mockPlugStick()
            tryVerify(() => row(tc.stick) === item && item.entryKind === "volume", 2000, "and is back in the same row")
            verify(item.activeFocus)
        }
        function test_a_new_drive_with_games_leaves_the_focus() {
            plug("free")
            start()
            goTo("storageVol_vol-old")
            GameData.addLocation("vol-stick")
            used()
            tryVerify(() => row(tc.stick).y < row("storageVol_vol-internal").y, 2000, "drives with games come first")
            verify(row("storageVol_vol-old").activeFocus)
        }
        function test_a_failed_read_keeps_what_is_shown() {
            plug("added", { entries: 2, bytes: 1000000 })
            start()
            used()
            GameData.mockFault("failed")
            GameDrives.refresh()
            tryVerify(() => GameDrives.statesFailed)
            compare(row("storageScan_vol-stick_cat:games").value, "2 games · 1 MB")
        }

        // At a big UI size the state is on a line of its own: "Bağlı değil" cut after "Bağlı" says the opposite.
        function test_the_words_are_whole_at_a_big_size_data() {
            const out = []
            for (const lang of ["en", "tr"])
                for (const scale of [100, 150, 200])
                    out.push({ tag: lang + " " + scale, lang: lang, scale: scale })
            return out
        }
        function test_the_words_are_whole_at_a_big_size(data) {
            plug("added", { entries: 214, bytes: 18400000000 })
            start("admin")
            used()
            GameData.mockSetCheck({ problems: problems() })
            choose("look")
            tryVerify(() => row("storageScan_vol-stick_result") !== null, 3000)
            DeviceSettings.language = data.lang
            Display.setUiScale(data.scale === 100 ? 0 : data.scale)
            tryCompare(Theme, "uiScale", data.scale / 100)
            const result = row("storageScan_vol-stick_result")
            waitForRendering(tc.shell)
            for (const part of ["label", "detail"])
                verify(!findChild(result, part) || !findChild(result, part).truncated, part + ": " + findChild(result, part)?.text)
            const id = location()
            unplug()
            tryVerify(() => row("storageAway_" + id) !== null, 2000)
            const away = row("storageAway_" + id)
            waitForRendering(tc.shell)
            goTo("storageAway_" + id)
            tryVerify(() => away.mapToItem(tc.shell, 0, away.height).y <= find("hintShade").y + 1, 2000, "the focused row is clear of the hint shade")
            if (data.scale === 100) {
                compare(away.detail, data.lang === "tr" ? "Oynamak için takın" : "Plug it in to play them")
                verify(!findChild(away, "detail").truncated)
            }
            const state = findChild(away, data.scale === 100 ? "value" : "detail")
            compare(state.text, data.lang === "tr" ? "Bağlı değil" : "Not connected")
            verify(!state.truncated, "the state is whole")
            compare(data.scale === 100 ? away.accessibleValue : away.detail, state.text)
        }
        // From 150 % the number of games and their size have a line each: beside each other the size was cut.
        function test_the_games_of_a_drive_are_whole_data() {
            const out = []
            for (const lang of ["en", "tr"])
                for (const scale of [100, 150, 200])
                    out.push({ tag: lang + " " + scale, lang: lang, scale: scale })
            return out
        }
        function test_the_games_of_a_drive_are_whole(data) {
            plug("added", { entries: 1214, bytes: 118400000000 })
            start("admin")
            used()
            DeviceSettings.language = data.lang
            Display.setUiScale(data.scale === 100 ? 0 : data.scale)
            tryCompare(Theme, "uiScale", data.scale / 100)
            const games = row("storageScan_vol-stick_cat:games")
            const count = data.lang === "tr" ? "1214 oyun" : "1214 games"
            const size = data.lang === "tr" ? "118,4 GB" : "118.4 GB"
            tryVerify(() => games.label === (data.scale === 100 ? (data.lang === "tr" ? "Oyunlar" : "Games") : count), 2000, games.label)
            compare(games.value, data.scale === 100 ? count + " · " + size : "")
            compare(games.detail, data.scale === 100 ? "" : size)
            waitForRendering(tc.shell)
            for (const part of ["label", "detail", "value"]) {
                const words = findChild(games, part)
                verify(!words || words.text === "" || !words.truncated, part + ": " + words?.text)
            }
        }
        // A drive's own row at the largest size, and its menu's rows.
        function test_the_drives_row_and_menu_are_whole_data() { return [{ tag: "en" }, { tag: "tr" }] }
        function test_the_drives_row_and_menu_are_whole(data) {
            plug("added", { entries: 214, bytes: 18400000000 })
            Storage.mockSetLabel("vol-stick", "SANDISK")
            start("admin")
            used()
            DeviceSettings.language = data.tag
            Display.setUiScale(200)
            tryCompare(Theme, "uiScale", 2)
            goTo(tc.stick)
            waitForRendering(tc.shell)
            for (const part of ["label", "detail"])
                verify(!findChild(row(tc.stick), part).truncated, part + ": " + findChild(row(tc.stick), part).text)
            verify(row(tc.stick).detail.includes("44"), row(tc.stick).detail)
            openMenu()
            for (let i = 0; i < menu().rows.length; ++i) {
                compare(menu().current, i)
                waitForRendering(tc.shell)
                const labels = menuLabels(menu())
                verify(labels.length > 0)
                for (const label of labels)
                    verify(!label.truncated, label.text)
                keyClick(Qt.Key_Down)
            }
            closeMenu()
        }

        // ---- not using it any more ----
        function test_stop_using() {
            plug("added", { entries: 214, bytes: 18400000000 })
            start()
            used()
            choose("stopUsing")
            cardOpen("ask")
            tryVerify(() => button("gameDriveCancel").activeFocus, 1000, "Cancel first")
            compare(text("gameDriveTitle"), "Stop using Ruya Stick for games?")
            compare(text("gameDriveFacts"), "Its 214 games leave the library, for every profile.")
            verify(text("gameDriveBody").includes("Use the drive for games again to add them back."))
            verify(text("gameDriveBody").endsWith("Pins, names, matches, apps and controls you chose for these games are lost."))
            press("gameDriveGo")
            enterPin("1234")
            tryVerify(() => !card().shown, 3000)
            compare(calls("removeLocation"), 1)
            tryVerify(() => location() === "" && row("storageScan_vol-stick_cat:games") !== null || rowsOf("vol-stick").length > 0)
            tryVerify(() => row(tc.stick) !== null && row(tc.stick).activeFocus, 2000)
            compare(toasts().join(), "Ruya Stick no longer used|Its games are still on the drive.")
        }
        // The number is what is removed: a change while an admin's PIN is asked for is asked about again.
        function test_stop_using_says_the_number_of_now() {
            plug("added", { entries: 3, bytes: 1000000 })
            start()
            used()
            choose("stopUsing")
            cardOpen("ask")
            const now = n => { GameData.mockSetDriveFacts("vol-stick", { name: "Ruya Stick", entries: n, bytes: 1000000 }); GameData.entriesChanged() }
            now(4)
            tryVerify(() => text("gameDriveFacts") === "Its 4 games leave the library, for every profile.", 2000)
            press("gameDriveGo")
            cardOpen("pin")
            now(5)
            tryVerify(() => card().games === 5, 2000)
            enterPin("1234")
            cardOpen("ask")
            compare(text("gameDriveFacts"), "Its 5 games leave the library, for every profile.")
            tryVerify(() => button("gameDriveCancel").activeFocus)
            compare(calls("removeLocation"), 0)
            press("gameDriveGo")
            enterPin("1234")
            tryVerify(() => !card().shown, 3000)
            compare(calls("removeLocation"), 1)
        }
        // The read a confirmation waits for fails: nothing is removed by the old number, and the card says none.
        function test_stop_using_after_a_read_that_failed() {
            plug("added", { entries: 3, bytes: 1000000 })
            start("admin")
            used()
            choose("stopUsing")
            cardOpen("ask")
            keyClick(Qt.Key_Right)
            GameData.mockReplyDelay(600)           // long enough that a busy PC still sees the wait
            GameData.mockFault("failed")
            GameData.entriesChanged()
            GameData.mockFault("")
            press("gameDriveGo")
            verify(card().waiting)
            tryVerify(() => !card().waiting && card().step === "ask", 2000)
            compare(calls("removeLocation"), 0)
            verify(!button("gameDriveFacts").visible, "no number: " + text("gameDriveFacts"))
            tryVerify(() => button("gameDriveCancel").activeFocus)
            GameData.entriesChanged()
            tryVerify(() => text("gameDriveFacts") === "Its 3 games leave the library, for every profile.", 2000)
        }
        function test_stop_using_a_drive_without_games() {
            plug("added")
            start("admin")
            used()
            choose("stopUsing")
            cardOpen("ask")
            verify(!button("gameDriveFacts").visible)
            compare(text("gameDriveBody"), "Nothing on the drive changes.")
        }
        function test_stop_using_a_drive_that_is_away() {
            plug("added", { entries: 1, bytes: 1000000 })
            start("admin")
            used()
            const id = location()
            unplug()
            goTo("storageAway_" + id)
            keyClick(Qt.Key_Return)
            cardOpen("ask")
            compare(text("gameDriveFacts"), "Its 1 game leaves the library, for every profile.")
            press("gameDriveGo")
            tryVerify(() => !card().shown, 3000)
            tryVerify(() => row("storageAway_" + id) === null, 2000)
            tryVerify(() => find("paneStorage").activeFocus, 2000)
            verify(find("paneStorage").focusedRowIndex() >= 0, "a row has the focus")
        }
        function test_remove_refusals_data() {
            return [{ tag: "busy", says: "It is being searched for games. Wait until that is done, or stop it." },
                    { tag: "invalid-argument", says: "This could not be saved. Try again." },
                    { tag: "failed", says: "This could not be saved. Try again." }]
        }
        function test_remove_refusals(data) {
            plug("added")
            start("admin")
            used()
            choose("stopUsing")
            cardOpen("ask")
            GameData.mockFault(data.tag)
            press("gameDriveGo")
            cardOpen("refused")
            compare(text("gameDriveTitle"), "Ruya Stick is still in use for games")
            compare(text("gameDriveFacts"), data.says)
            verify(button("gameDriveGo").visible)
            GameData.mockFault("")
            press("gameDriveGo")
            tryVerify(() => !card().shown, 3000)
            compare(calls("removeLocation"), 2)
        }
        function test_remove_of_one_that_is_gone_is_done() {
            plug("added")
            start("admin")
            used()
            choose("stopUsing")
            cardOpen("ask")
            GameData.mockFault("not-found")
            press("gameDriveGo")
            tryVerify(() => !card().shown, 3000)
            GameData.mockFault("")
            compare(toasts()[0], "Ruya Stick no longer used|", "it had no games")
        }

        // ---- the check ----
        function problems() {
            return [{ file: "RuyaOS/ROMs/psx/" + tc.hex, member: "", reason: "", code: "member-missing" },
                    { file: "RuyaOS/ROMs/snes/Holiday.zip", member: "", reason: "", code: "not-one-game" },
                    { file: "RuyaOS/ROMs/snes/New.sfc", member: "", reason: "", code: "brand-new-code" }]
        }
        function test_check_shows_its_progress_and_its_result() {
            plug("added", { entries: 5, bytes: 1000000 })
            start("admin")
            used()
            GameData.mockSetCheck({ added: 212, bytes: 18400000000, duplicates: 1, problems: problems() })
            GameData.mockHoldJob(true)
            choose("look")
            tryVerify(() => row("storageScan_vol-stick_check") !== null, 2000)
            verify(!card().shown, "nothing to ask")
            const line = row("storageScan_vol-stick_check")
            compare(line.label, "Looking for games")
            tryCompare(line, "value", "0 %")
            GameData.mockStepJob()
            tryCompare(line, "value", "60 %")
            verify(row("storageScan_vol-stick_check") === line, "the same row")
            fuzzyCompare(line.fraction, 0.6, 0.001)
            openMenu()
            compare(menuIds(), "stopLooking,packages,rescan,/stopUsing,eject")
            closeMenu()
            GameData.mockStepJob()
            tryVerify(() => row("storageScan_vol-stick_result") !== null, 2000)
            compare(row("storageScan_vol-stick_check"), null)
            compare(row("storageScan_vol-stick_result").label, "3 games were not added")

            goTo("storageScan_vol-stick_result")
            compare(hints(), "Open,Back")
            keyClick(Qt.Key_Return)
            const sheet = find("jobResultSheet")
            tryVerify(() => sheet.shown && sheet.view === "result", 2000)
            compare(sheet.outcome.title, "212 games added")
            compare(sheet.outcome.lines.map(l => l.text)[1], "3 problems · 1 already in the library")
            verify(sheet.outcome.lines[0].text.startsWith("Ruya Stick · 18.4 GB · "))
            compare(sheet.outcome.listTitle, "Not added · showing 3 of 4")
            tryCompare(findChild(sheet, "importSheetProblem_0"), "label", "A PlayStation game")
            compare(findChild(sheet, "importSheetProblem_1").label, "Holiday.zip")
            compare(sheet.outcome.reasonOf(problems()[1]), "This folder does not hold exactly one game.")
            compare(sheet.outcome.detailsOf(problems()[1]), "")
            compare(sheet.outcome.detailsOf(problems()[2]), "brand-new-code")
            tryVerify(() => findChild(sheet, "importSheetProblem_0").activeFocus)
            compare(calls("jobProblems"), 1)
            compare(calls("cancel"), 0, "a result is no import: nothing of a scan is dropped")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !sheet.shown)
            tryVerify(() => row("storageScan_vol-stick_result").activeFocus, 2000)
        }
        function test_the_result_goes_when_the_drive_is_checked_again() {
            plug("added")
            start("admin")
            used()
            GameData.mockSetCheck({ problems: problems() })
            choose("look")
            tryVerify(() => row("storageScan_vol-stick_result") !== null, 3000)
            GameData.mockSetCheck({})
            clearToasts()
            choose("look")
            tryVerify(() => row("storageScan_vol-stick_result") === null, 3000)
            tryVerify(() => toasts().join() === "Ruya Stick: no new games|", 2000)
        }
        function test_the_result_goes_with_an_eject() {
            plug("added")
            start("admin")
            used()
            GameData.mockSetCheck({ problems: problems() })
            choose("look")
            tryVerify(() => row("storageScan_vol-stick_result") !== null, 3000)
            const id = location()
            Storage.eject("vol-stick")
            GameData.mockSetDrives({})
            tryVerify(() => row("storageAway_" + id) !== null, 2000)
            GameData.mockSetDrives({ "vol-stick": "free" })
            Storage.mockPlugStick()
            tryVerify(() => row(tc.stick) !== null, 2000)
            compare(row("storageScan_vol-stick_result"), null)
        }
        function test_result_messages_data() {
            return [{ tag: "resultNone", set: { problems: [], total: 2 }, says: "There were no problems.", retry: false },
                    { tag: "resultFailed", fault: "failed", set: { total: 2 }, says: "The files can't be listed right now.", retry: true },
                    { tag: "resultGone", fault: "not-found", set: { total: 2 }, says: "This result is no longer kept.", retry: false }]
        }
        function test_result_messages(data) {
            plug("added")
            start("admin")
            used()
            GameData.mockSetCheck(data.set)
            choose("look")
            goTo("storageScan_vol-stick_result")
            GameData.mockFault(data.fault ?? "")
            keyClick(Qt.Key_Return)
            const sheet = find("jobResultSheet")
            tryVerify(() => sheet.shown && sheet.view === data.tag, 2000)
            compare(sheet.messageText(), data.says)
            GameData.mockFault("")
            if (data.retry) {
                keyClick(Qt.Key_Return)
                tryVerify(() => sheet.view === "resultNone", 2000, "Try again reads it again")
            }
            keyClick(Qt.Key_Escape)
            tryVerify(() => !sheet.shown)
        }
        // The sheet is an import's too: a result that is opened and closed leaves a scan that runs elsewhere alone.
        function test_a_result_drops_no_scan() {
            plug("added")
            start("admin")
            used()
            GameData.mockSetCheck({ problems: problems() })
            choose("look")
            goTo("storageScan_vol-stick_result")
            GameData.mockHoldScan(true)
            ImportSession.start("vol-stick")
            tryCompare(ImportSession, "state", "scanning")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("jobResultSheet").shown && find("jobResultSheet").view === "result", 2000)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("jobResultSheet").shown)
            compare(ImportSession.state, "scanning")
            ImportSession.cancel()
        }
        function test_a_check_that_fails_data() {
            return [{ tag: "drive-gone", says: "The drive was unplugged. 0 games were added." },
                    { tag: "interrupted", says: "The console was turned off before it was done." },
                    { tag: "collection-failed", says: "The game library couldn't be saved. Restart the console, then try again." },
                    { tag: "failed", says: "The search stopped unexpectedly. Try again." }]
        }
        function test_a_check_that_fails(data) {
            plug("added")
            start("admin")
            used()
            GameData.mockSetCheck({ added: 3 })
            GameData.mockJobFailure(data.tag)
            choose("look")
            tryVerify(() => row("storageScan_vol-stick_result") !== null, 3000)
            compare(row("storageScan_vol-stick_result").label, "The search did not finish")
            goTo("storageScan_vol-stick_result")
            keyClick(Qt.Key_Return)
            const sheet = find("jobResultSheet")
            tryVerify(() => sheet.shown && sheet.view !== "resultLoading", 2000)
            compare(sheet.outcome.title, "The search did not finish")
            compare(sheet.outcome.lines[0].text, data.says)
            verify(sheet.outcome.lines[0].warn)
        }
        function test_stop_looking() {
            plug("added")
            start()
            used()
            GameData.mockSetCheck({ problems: problems() })
            GameData.mockHoldJob(true)
            choose("look")
            enterPin("1234")
            tryVerify(() => row("storageScan_vol-stick_check") !== null, 2000)
            choose("stopLooking")
            tryVerify(() => row("storageScan_vol-stick_check") === null, 3000, "its own check, no PIN")
            compare(row("storageScan_vol-stick_result"), null, "stopped by the player: no row")
            tryCompare(tc, "toastText", "Stopped. 0 games were added.|")
        }
        function test_stop_looking_that_fails() {
            plug("added")
            start("admin")
            used()
            GameData.mockSetCheck({ problems: problems() })
            GameData.mockHoldJob(true)
            choose("look")
            tryVerify(() => row("storageScan_vol-stick_check") !== null, 2000)
            openMenu()
            GameData.mockFault("failed")
            keyClick(Qt.Key_Return)
            tryCompare(tc, "toastText", "Could not stop looking|Try again.")
            verify(row("storageScan_vol-stick_check") !== null, "it goes on")
            GameData.mockFault("")
            clearToasts()
            choose("stopLooking")
            tryCompare(tc, "toastText", "Stopped. 0 games were added.|")
        }
        // A search that brings nothing says so, also when it found games the library has.
        function test_a_search_without_new_games_says_so() {
            plug("added")
            start("admin")
            used()
            GameData.mockSetCheck({ duplicates: 2 })
            choose("look")
            tryCompare(tc, "toastText", "Ruya Stick: no new games|")
            compare(row("storageScan_vol-stick_result"), null)
            clearToasts()
            GameData.mockSetCheck({ added: 2, duplicates: 1 })
            choose("look")
            tryVerify(() => GameDrives.watched.length === 0 && GameDrives.asks.length === 0 && GameDrives.check(location()).added === 2, 2000)
            tryCompare(tc, "toastText", "2 games added|Ruya Stick")      // the notification of its end (tst_job_result)
        }

        // ---- two drives ----
        function twoDrives() {
            GameData.mockSetDriveFacts("vol-stick", { name: "Ruya Stick" })
            GameData.mockSetDriveFacts("vol-card", { name: "Camera Card" })
            GameData.mockSetDrives({ "vol-stick": "free", "vol-card": "free" })
            Storage.mockPlug(["vol-stick", "vol-card"])
            tryVerify(() => Storage.volumes.length === 4)
            tryCompare(addedSpy, "count", 2, 3000)
            GameData.addLocation("vol-stick")
            GameData.addLocation("vol-card")
            start("admin")
            tryVerify(() => GameDrives.locationOn("vol-stick") !== "" && GameDrives.locationOn("vol-card") !== "", 3000)
            tryVerify(() => GameDrives.locations.length === 2)
        }
        function test_a_check_belongs_to_its_drive() {
            twoDrives()
            GameData.mockSetCheck({ problems: problems() })
            choose("look")
            tryVerify(() => row("storageScan_vol-stick_result") !== null, 3000)
            const first = GameDrives.check(location()).id
            GameData.mockHoldJob(true)
            choose("look", "vol-card")
            tryVerify(() => row("storageScan_vol-card_check") !== null, 2000)
            const second = GameDrives.check(GameDrives.locationOn("vol-card")).id
            verify(first !== second)
            compare(row("storageScan_vol-stick_check"), null, "the other drive is not searched")
            verify(row("storageScan_vol-stick_result") !== null, "and keeps its own result")
            compare(row("storageScan_vol-card_result"), null)
            openMenu()
            compare(menuIds(), "look,packages,rescan,/stopUsing,eject")
            closeMenu()
            choose("stopLooking", "vol-card")
            tryVerify(() => row("storageScan_vol-card_check") === null, 3000)
            compare(GameData.mockCalls().filter(c => c.op === "cancelJob").map(c => c.job).join(), second)
            verify(row("storageScan_vol-stick_result") !== null)
        }
        function test_two_quick_stops_keep_both_answers() {
            twoDrives()
            GameData.mockSetCheck({ problems: problems() })
            choose("look")
            tryVerify(() => row("storageScan_vol-stick_result") !== null, 3000)
            GameData.mockHoldJob(true)
            choose("look", "vol-card")
            tryVerify(() => row("storageScan_vol-card_check") !== null, 2000)
            clearToasts()
            GameData.mockFault("failed")
            GameDrives.stop(GameDrives.check(location()))
            GameData.mockFault("")
            GameDrives.stop(GameDrives.check(GameDrives.locationOn("vol-card")))
            tryVerify(() => toasts().includes("Could not stop looking|Try again.") && toasts().includes("Stopped. 0 games were added.|"), 2000)
        }
        function test_only_the_starter_and_an_admin_stop_a_check() {
            plug("added")
            start("admin")
            used()
            GameData.mockSetCheck({ problems: problems() })
            GameData.mockHoldJob(true)
            choose("look")
            tryVerify(() => row("storageScan_vol-stick_check") !== null, 2000)
            Profiles.switchTo("p2", "")
            tryCompare(Profiles, "activeProfile", "p2")
            verify(!GameDrives.mayStop(GameDrives.check(location())))
            verify(!find("paneStorage").volumeOptionRows("vol-stick").some(r => r.id === "stopLooking" || r.id === "look"))
            GameData.mockStepJob()
            GameData.mockStepJob()
            tryVerify(() => GameDrives.check(location()).state === "finished", 2000)
            compare(GameDrives.result(location()), null, "its files are not another profile's")
        }
        function test_look_refused_is_a_toast() {
            plug("added")
            start("admin")
            used()
            openMenu()
            GameData.mockFault("busy")
            for (let i = 0; i < 8 && menu().rows[menu().current].id !== "look"; ++i)
                keyClick(Qt.Key_Down)
            compare(menu().rows[menu().current].id, "look")
            keyClick(Qt.Key_Return)
            tryVerify(() => toasts().join() === "Ruya Stick not searched|The game library is busy. Try again in a moment.", 2000)
            verify(find("paneStorage").activeFocus)
        }

        // Every code of a check that the contract names has a sentence, and none is shown as it is.
        function test_every_problem_code_has_a_sentence() {
            for (const code of ["not-one-game", "member-missing", "link-or-device", "unreadable", "index-full", "duplicate",
                                "unfinished-change", "bad-folder", "id-taken", "unknown-system", "too-many-files", "took-too-long"])
                verify(GameDriveText.problem(code).length > 10, code)
            compare(GameDriveText.problem("brand-new-code"), "")
        }

        // ---- the card, for an app and at the largest size ----
        function test_the_card_names_the_app_that_asks_and_fits_data() {
            const out = []
            for (const lang of ["en", "tr"])
                for (const scale of [100, 150, 200])
                    out.push({ tag: lang + " " + scale, lang: lang, scale: scale })
            return out
        }
        function test_the_card_names_the_app_that_asks_and_fits(data) {
            DeviceSettings.language = data.lang
            Display.setUiScale(data.scale === 100 ? 0 : data.scale)
            tryCompare(Theme, "uiScale", data.scale / 100)
            const card = createTemporaryObject(cardComponent, host, { u: Theme.uiScale * 720 / 1080, appName: "ROM Manager" })
            for (const open of [() => card.openAdd("vol-stick", "A drive with a long name on it"),
                                () => card.openRemove("l", "A drive with a long name on it", 214)]) {
                open()
                waitForRendering(card)
                tryVerify(() => findChild(card, "gameDriveAsker").visible)
                verify(findChild(card, "gameDriveAsker").text.includes("ROM Manager"))
                const panel = findChild(card, "gameDrivePanel")
                const at = panel.mapToItem(host, 0, 0)
                const end = panel.mapToItem(host, 0, panel.height)      // it is drawn smaller where it is too tall
                verify(at.y >= 0 && end.y <= host.height, "the card fits: " + at.y + " to " + end.y)
                const go = findChild(card, "gameDriveGo")
                const inside = go.mapToItem(panel, 0, 0)
                verify(inside.x >= 0 && inside.x + go.width <= panel.width, "its buttons are in it")
                keyClick(Qt.Key_Escape)
                tryVerify(() => !card.shown)
            }
        }
        function test_a_drive_without_a_label() {
            compare(GameDriveText.driveName(""), "USB drive")
            compare(GameDriveText.driveName("<b>X</b>"), "<b>X</b>")
        }

        // ---- screenshots ----
        // One look: which language, UI size and height; the names of the files say which.
        readonly property var looks: [["", "en", 100, 1080], ["-tr", "tr", 100, 1080], ["-720", "en", 100, 720], ["-150", "en", 150, 1080], ["-150-tr", "tr", 150, 1080],
                                      ["-200", "en", 200, 1080], ["-200-tr", "tr", 200, 1080]]
        function look(shot) {
            host.width = shot[3] * 16 / 9
            host.height = shot[3]
            DeviceSettings.language = shot[1]
            Display.setUiScale(shot[2] === 100 ? 0 : shot[2])
            tryCompare(Theme, "uiScale", shot[2] / 100)
        }
        function settle() {
            tryVerify(() => Storage.scans["vol-stick"] === undefined || Storage.scans["vol-stick"].state !== "running")
            clearToasts()
            wait(700)                                   // fades and glides
        }
        function endLooks() {
            host.width = 1280
            host.height = 720
        }
        function problemShots() {
            return problems().slice(0, 2).concat([{ file: "RuyaOS/ROMs/snes/Kart (USA).sfc", member: "", reason: "", code: "unfinished-change" },
                                                  { file: "RuyaOS/ROMs/snes/Star.sfc", member: "", reason: "", code: "duplicate" }])
        }

        function test_zz_screenshots_drive() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            plug("added", { name: "SANDISK", entries: 214, bytes: 18400000000 })
            Storage.mockSetLabel("vol-stick", "SANDISK")
            start("admin")
            used()
            GameData.mockSetCheck({ added: 212, bytes: 18400000000, duplicates: 1, problems: problemShots() })
            GameData.mockHoldJob(true)
            choose("look")
            GameData.mockStepJob()
            tryCompare(row("storageScan_vol-stick_check"), "value", "60 %")
            for (const shot of tc.looks) {
                look(shot)
                goTo(tc.stick)
                settle()
                grabImage(tc.shell).save(shotsDir + "/27-storage-games-check" + shot[0] + ".png")
            }
            look(tc.looks[0])
            goTo("storageInternal")                     // the pane follows the focus, not a new size
            openMenu()
            settle()
            grabImage(tc.shell).save(shotsDir + "/27-storage-games-menu-check.png")
            closeMenu()
            GameData.mockStepJob()
            tryVerify(() => row("storageScan_vol-stick_result") !== null, 2000)
            for (const shot of tc.looks) {
                look(shot)
                goTo("storageScan_vol-stick_result")
                settle()
                grabImage(tc.shell).save(shotsDir + "/27-storage-games-checked" + shot[0] + ".png")
                keyClick(Qt.Key_Return)
                tryVerify(() => find("jobResultSheet").shown && find("jobResultSheet").view === "result", 2000)
                settle()
                grabImage(tc.shell).save(shotsDir + "/27-storage-games-result" + shot[0] + ".png")
                keyClick(Qt.Key_Escape)
                tryVerify(() => !find("jobResultSheet").shown)
            }
            for (const shot of tc.looks) {
                look(shot)
                openMenu()
                settle()
                grabImage(tc.shell).save(shotsDir + "/27-storage-games-menu" + shot[0] + ".png")
                closeMenu()
                choose("stopUsing")
                cardOpen("ask")
                settle()
                grabImage(tc.shell).save(shotsDir + "/27-storage-games-remove" + shot[0] + ".png")
                keyClick(Qt.Key_Escape)
                tryVerify(() => !card().shown)
            }
            const id = location()
            unplug()
            for (const shot of tc.looks) {
                look(shot)
                goTo("storageAway_" + id)
                settle()
                grabImage(tc.shell).save(shotsDir + "/27-storage-games-away" + shot[0] + ".png")
            }
            endLooks()
        }

        function test_zz_screenshots_add() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            plug("free")
            Storage.mockSetLabel("vol-stick", "SANDISK")
            start("admin")
            tryVerify(() => GameDrives.stateOf("vol-stick") === "free")
            for (const shot of tc.looks) {
                look(shot)
                openMenu()
                settle()
                grabImage(tc.shell).save(shotsDir + "/27-storage-games-menu-free" + shot[0] + ".png")
                closeMenu()
                choose("use")
                cardOpen("ask")
                settle()
                grabImage(tc.shell).save(shotsDir + "/27-storage-games-add" + shot[0] + ".png")
                GameData.mockReplyDelay(4000)
                GameData.mockFault("no-space")
                press("gameDriveGo")
                cardOpen("busy")
                settle()
                grabImage(tc.shell).save(shotsDir + "/27-storage-games-add-busy" + shot[0] + ".png")
                tryVerify(() => card().step === "refused", 8000)
                GameData.mockReplyDelay(0)
                GameData.mockFault("")
                settle()
                grabImage(tc.shell).save(shotsDir + "/27-storage-games-add-refused" + shot[0] + ".png")
                keyClick(Qt.Key_Escape)
                tryVerify(() => !card().shown)
            }
            GameData.mockSetDrives({ "vol-stick": "unsupported" })
            GameDrives.refresh()                        // another drive would come with another list of volumes
            tryVerify(() => GameDrives.stateOf("vol-stick") === "unsupported")
            for (const shot of tc.looks) {
                look(shot)
                openMenu()
                settle()
                grabImage(tc.shell).save(shotsDir + "/27-storage-games-cant" + shot[0] + ".png")
                closeMenu()
            }
            endLooks()
        }
    }
}
