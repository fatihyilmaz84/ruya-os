import QtQuick
import QtTest
import RuyaShell

// RUY-1766 (ADR-048 A11.3, 04 §5.6 "The ROM door's shell surfaces"): an app's ROM request of scope `pick`, and a `hash`
// that several entries match, is asked with the access picker over that app, by the Shell's RomDoorHost (the third
// card beside the manage card and the access card). It shows only while the app that asked is in front, for the active
// profile only, one card at a time, oldest first. It never freezes the app; its pads go to "overlay". Picking is the
// consent: Accept answers `once` with the id; several: Share answers `once` with every chosen id; Back and Guide answer
// `cancel`. Answers go to Platform.answerAccess() only.
// Mock profiles: p1 Player One (admin, PIN 1234), p2 Ada (standard, no PIN), p3 Sam (guest role). The stand-in app
// is org.example.Retro ("Retro Station"). The mock collection (service order: title, then id): PlayStation 10 (Mock
// Chronicle, Mock Game 03 .. 33, Mock Racer, Mock Saga, a 3-disc USA set), Super Nintendo 9 (Mock Game 01 .. 36, Mock
// Quest), Game Boy Advance 8 (Mock Game 05 .. 35 and homebrew-demo, unidentified, 2 MiB); Dreamcast none.
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    // An app window with the pid of its client; it takes every key and counts the presses.
    Component {
        id: appComponent
        Rectangle {
            objectName: "standInApp"
            property string appId: "org.example.Retro"
            property int pid: 0
            property int presses: 0
            color: "steelblue"
            Rectangle { anchors { left: parent.left; right: parent.right; bottom: parent.bottom } height: parent.height / 3; color: "darkgreen" }
            Rectangle { x: parent.width * 0.55; y: parent.height * 0.2; width: parent.width * 0.2; height: width; radius: width / 2; color: "gold" }
            Keys.onPressed: event => { presses += 1; event.accepted = true }
        }
    }

    SignalSpy { id: launchedSpy; target: Session; signalName: "launchFinished" }

    // What the door shows at the moment a switch has finished (every activeProfileChanged handler has run), while
    // `recording`.
    Connections {
        target: Profiles
        enabled: tc.recording
        function onSwitchFinished(id, status) {
            const p = tc.lone.accessPicker
            tc.atSwitch = { active: Profiles.activeProfile, request: tc.accessHead().request ?? "",
                            profile: tc.accessHead().profile ?? "", pending: p.pending, ready: p.ready,
                            allowed: p.allowed, door: tc.lone.shown, picker: p.shown }
        }
    }

    // The door on its own, every app in front: only the cards' own rules decide what shows.
    Component {
        id: loneDoorComponent
        RomDoorHost { anchors.fill: parent; canShowFor: appId => true; titleOf: appId => "Retro Station" }
    }

    TestCase {
        id: tc
        name: "RomPicker"
        when: windowShown

        readonly property string retro: "org.example.Retro"
        readonly property real mib: 1024 * 1024
        // The primary sha1s of Mock Quest (entry 1) and Mock Game 01 (entry 0x1000), both Super Nintendo.
        readonly property string questSha1: "0000000000000000000000000000000100000000"
        readonly property string game01Sha1: "0000000000000000000000000000100000000000"

        property Shell shell: null
        property string profile: "p1"
        property bool recording: false
        property var atSwitch: null
        property RomDoorHost lone: null

        function find(name) { return findChild(tc.shell, name) }
        function door() { return find("romDoor") }
        function picker() { return find("accessPicker") }
        function card() { return find("accessCard") }
        // An entry id: 32 hex digits.
        function eid(n) { return n.toString(16).padStart(32, "0") }
        function row(n) { return find("accessPickerRow_" + eid(n)) }
        // The PlayStation entries in the service's order.
        function psxIds() {
            return [5, 0x1002, 0x1007, 0x100c, 0x1011, 0x1016, 0x101b, 0x1020, 2, 4].map(n => eid(n))
        }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.language = "en"
            DeviceSettings.pauseGamesInHub = true
            // The facade's queues before the profiles: a lock closes every open request.
            Platform.mockReset()
            GameData.mockReset()
            Library.resetMockForTests("")
            Session.mockReset()
            launchedSpy.clear()
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }

        function cleanup() {
            DeviceSettings.language = "en"
            GameData.mockFault("")
            GameData.mockReplyDelay(0)
            Platform.mockAccessFault("")
            tc.recording = false
            tc.atSwitch = null
            tc.lone = null
            host.width = 1280
            host.height = 720
        }

        // The Shell, with `who` signed in at Home (p1 Player One by default).
        function start(who) {
            tc.profile = who ?? "p1"
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            Profiles.switchTo(tc.profile, tc.profile === "p1" ? "1234" : "")
            tryCompare(Profiles, "activeProfile", tc.profile)
            tryVerify(() => find("homePlay").activeFocus, 2000, "the profile starts at Home")
        }

        // Runs `appId` for the signed-in profile and puts its window in front. Returns { app, instance }.
        function openApp(appId) {
            const n = launchedSpy.count
            Session.launch(appId, tc.profile)
            tryCompare(launchedSpy, "count", n + 1)
            const instance = launchedSpy.signalArguments[n][3]
            verify(instance !== "")
            tryVerify(() => Session.running.some(r => r.instance === instance && r.state === "running"))
            const app = createTemporaryObject(appComponent, host, { appId: appId, pid: Session.mockPidOf(instance) })
            tc.shell.addApp(app, tc.profile)
            tryVerify(() => tc.shell.apps.some(r => r.item === app && r.instance === instance), 2000,
                      "the window takes the instance of its process")
            tryVerify(() => app.activeFocus || door().shown, 2000, "the app takes the focus")
            return { app: app, instance: instance }
        }

        function ask(scope, args, who) {
            return Platform.mockAccessRequest(who ?? tc.profile, retro, scope, args)
        }
        function askPick(system, several, who) { return ask("pick", { system: system, several: several === true }, who) }

        // The picker is up with the focus on `name` (the first row when none is given).
        function waitPicker(name) {
            tryVerify(() => door().shown && door().current === picker(), 2000, "the picker shows")
            tryVerify(() => picker().opacity === 1, 2000, "faded in")
            if (name === undefined) {
                const first = picker().shownIds[0]
                tryVerify(() => find("accessPickerRow_" + first) !== null && find("accessPickerRow_" + first).activeFocus,
                          2000, "the first row has the focus")
            } else {
                tryVerify(() => find(name) !== null && find(name).activeFocus, 2000, name + " has the focus")
            }
        }

        function answers() { return Platform.mockAccessAnswers() }
        // The oldest request of each door ({} for none), how many ROM requests wait behind it, and an answer to the
        // oldest ROM request by its id (RUY-1770: the facade lists the requests and every answer names one).
        function accessHead() { return Platform.accessRequests[0] ?? ({}) }
        function manageHead() { return Platform.manageRequests[0] ?? ({}) }
        function accessWaiting() { return Math.max(0, Platform.accessRequests.length - 1) }
        function answerHead(choice, ids) { Platform.answerAccess(accessHead().request ?? "", choice, ids ?? []) }
        function noCurrent() { return Object.keys(accessHead()).length === 0 }
        function text(name) { return find(name).text }
        function lists() { return GameData.mockCalls().filter(c => c.op === "list") }
        function toastTexts() {
            const out = []
            for (let i = 0; i < Notifications.model.count; ++i)
                out.push(Notifications.model.get(i).text)
            for (const t of Notifications.pending)
                out.push(t.text)
            return out
        }
        // The collection: `count` Super Nintendo entries "Entry 1" .. "Entry <count>", entry k with id eid(k).
        function setEntries(count) {
            const map = {}
            for (let k = 1; k <= count; ++k)
                map[eid(k)] = k * 1024
            GameData.mockSetEntries(map)
        }
        // Types `word` on the search keyboard (a physical keyboard) and finishes with Start.
        function search(word) {
            keyClick(Qt.Key_Return)
            const entry = find("accessPickerSearchEntry")
            tryVerify(() => entry.shown && entry.activeFocus, 2000, "the keyboard opens")
            for (const ch of word)
                keyClick(ch)
            compare(entry.text, word)
            keyClick(Qt.Key_Menu)
            tryVerify(() => !entry.shown)
        }

        // ---- pick one ----

        function test_pick_one_lists_the_system_and_answers_once() {
            start()
            const run = openApp(retro)
            const id = askPick("psx")
            waitPicker()
            compare(text("accessPickerTitle"), "Retro Station wants a PlayStation game")
            compare(text("accessPickerCaption"), "Pick one. Retro Station gets a read-only copy of its files, nothing else.")
            compare(JSON.stringify(picker().shownIds), JSON.stringify(psxIds()), "the service's order: title, then id")
            verify(!find("accessPickerSearch").visible, "no search row for 10 entries")
            verify(!find("accessPickerFooter").visible, "no footer for one game")
            verify(!find("accessPickerMessage").visible)
            // A set is one row: its region, discs and the bytes of every member.
            compare(picker().rowLine(picker().byId[eid(4)]), "USA · 3 discs · " + Storage.formatBytes(96 + 3 * 650 * mib))
            compare(row(5).entry.title, "Mock Chronicle")
            compare(findChild(row(5), "accessPickerRowLine").text, "Europe · 3 discs · " + Storage.formatBytes(96 + 3 * 400 * mib))
            // Down moves the focus; Accept on a game answers once with its id.
            keyClick(Qt.Key_Down)
            tryVerify(() => row(0x1002).activeFocus, 2000, "Down: the second row")
            keyClick(Qt.Key_Up)
            tryVerify(() => row(5).activeFocus, 2000, "Up: the first again")
            keyClick(Qt.Key_Up)
            verify(row(5).activeFocus, "Up at the first row with no search stays")
            keyClick(Qt.Key_Down)
            tryVerify(() => row(0x1002).activeFocus)
            keyClick(Qt.Key_Return)
            tryVerify(() => answers().length === 1)
            compare(answers()[0].request, id)
            compare(answers()[0].choice, "once")
            compare(JSON.stringify(answers()[0].ids), JSON.stringify([eid(0x1002)]))
            tryVerify(() => !door().shown, 2000, "the picker closes")
            tryVerify(() => run.app.activeFocus, 2000, "the focus goes back to the app")
            tryVerify(() => noCurrent())
            keyClick(Qt.Key_Return)
            wait(50)
            compare(answers().length, 1, "once")
            compare(run.app.presses, 1, "the app got only the key after the picker")
            // One list of the system (one page) and one read of the systems: nothing else.
            compare(lists().length, 1)
            compare(lists()[0].filter.system, "psx")
            compare(lists()[0].filter.sha1s, undefined)
            compare(lists()[0].offset, 0)
            compare(lists()[0].limit, 500)
            compare(GameData.mockCalls().filter(c => c.op === "systems").length, 1)
            compare(GameData.mockCalls().length, 2, "nothing else is read")
        }

        // An entry the identification table does not know: its file stem and "Not identified".
        function test_an_unidentified_row_says_so() {
            start()
            openApp(retro)
            askPick("gba")
            waitPicker()
            const ids = picker().shownIds
            compare(ids.length, 8)
            const last = ids.indexOf(eid(6))
            verify(last >= 0)
            for (let i = 0; i < last; ++i)
                keyClick(Qt.Key_Down)
            tryVerify(() => row(6) !== null && row(6).activeFocus, 2000, "down to homebrew-demo")
            compare(findChild(row(6), "accessPickerRowTitle").text, "homebrew-demo")
            compare(findChild(row(6), "accessPickerRowLine").text, "Not identified · " + Storage.formatBytes(2 * mib))
        }

        // Whole rows scroll; the row after the last whole one peeks at peekOpacity.
        function test_rows_scroll_whole_with_a_peek() {
            start()
            openApp(retro)
            askPick("psx")
            waitPicker()
            const list = find("accessPickerList")
            const full = list.fullRows
            verify(full >= 2 && full < 10, "some rows are in view, not all: " + full)
            compare(list.peekIndex, full)
            tryCompare(find("accessPickerRow_" + psxIds()[full]), "opacity", Theme.peekOpacity)
            compare(row(5).opacity, 1)
            for (let i = 0; i < full; ++i)
                keyClick(Qt.Key_Down)
            tryVerify(() => find("accessPickerRow_" + psxIds()[full]).activeFocus, 2000, "down to the peek row")
            compare(list.firstRow, 1, "one whole row scrolled")
            compare(list.contentY, list.originY + list.rowStep, "by a whole row")
            tryCompare(find("accessPickerRow_" + psxIds()[full]), "opacity", 1)
            compare(list.peekIndex, full + 1)
            // The sheet: 1296 u wide, from the safe area to the hint bar's band.
            const sheet = find("accessPickerSheet")
            const u = tc.shell.u
            compare(sheet.width, 1296 * u)
            compare(sheet.y, tc.shell.height * Theme.safeArea)
            compare(sheet.y + sheet.height, tc.shell.height - tc.shell.height * Theme.safeArea - (Theme.glyphSize + Theme.spaceM) * u)
            compare(row(5).height, 140 * u)
            compare(list.width, 1200 * u)
        }

        // ---- the search ----

        function test_a_search_row_only_above_twelve_data() {
            return [{ tag: "12", count: 12, search: false }, { tag: "13", count: 13, search: true }]
        }

        function test_a_search_row_only_above_twelve(data) {
            setEntries(data.count)
            start()
            openApp(retro)
            askPick("snes")
            waitPicker()
            compare(picker().shownIds.length, data.count)
            compare(find("accessPickerSearch").visible, data.search)
            keyClick(Qt.Key_Up)
            if (!data.search) {
                verify(row(1).activeFocus, "no search row: Up stays on the first row")
                return
            }
            tryVerify(() => find("accessPickerSearch").activeFocus, 2000, "Up from the first row: Search")
            compare(find("accessPickerSearch").label, "Search Super Nintendo games")
            compare(find("accessPickerSearch").value, "Title")
            search("Entry 13")
            compare(JSON.stringify(picker().shownIds), JSON.stringify([eid(13)]))
            tryVerify(() => row(13).activeFocus, 2000, "the first result has the focus")
            compare(find("accessPickerSearch").value, "Entry 13")
            keyClick(Qt.Key_Return)
            tryVerify(() => answers().length === 1)
            compare(answers()[0].choice, "once")
            compare(JSON.stringify(answers()[0].ids), JSON.stringify([eid(13)]))
        }

        // A search that finds nothing says so and keeps the focus on Search.
        function test_a_search_with_no_match() {
            setEntries(20)
            start()
            openApp(retro)
            askPick("snes")
            waitPicker()
            keyClick(Qt.Key_Up)
            tryVerify(() => find("accessPickerSearch").activeFocus)
            search("zzz")
            compare(picker().shownIds.length, 0)
            verify(find("accessPickerNoMatch").visible)
            compare(text("accessPickerNoMatch"), "No match")
            tryVerify(() => find("accessPickerSearch").activeFocus, 2000, "nothing to focus but Search")
            keyClick(Qt.Key_Down)
            verify(find("accessPickerSearch").activeFocus)
            compare(answers().length, 0)
        }

        // A request that ends while the search keyboard is open takes the keyboard with it.
        function test_the_keyboard_goes_with_the_request() {
            setEntries(20)
            start()
            const run = openApp(retro)
            const id = askPick("snes")
            waitPicker()
            keyClick(Qt.Key_Up)
            tryVerify(() => find("accessPickerSearch").activeFocus)
            keyClick(Qt.Key_Return)
            const entry = find("accessPickerSearchEntry")
            tryVerify(() => entry.shown && entry.activeFocus, 2000, "the keyboard opens")
            Platform.mockCloseRequest(id, true, "timeout")
            tryVerify(() => !door().shown)
            verify(!entry.shown, "the keyboard closed with it")
            tryVerify(() => run.app.activeFocus, 2000, "the focus goes back to the app")
            askPick("snes")
            waitPicker()
            verify(!entry.shown, "the next request starts on the rows")
        }

        // Every 500-entry page is read before anything shows, and the search filters all of them.
        function test_every_page_is_read_before_the_search() {
            setEntries(1203)
            start()
            openApp(retro)
            GameData.mockReplyDelay(200)
            const id = askPick("snes")
            tryVerify(() => accessHead().request === id)
            tryVerify(() => lists().length === 2, 3000, "the second page is asked after the first came back full")
            verify(!door().shown, "nothing before every page is in")
            waitPicker()
            const pages = lists()
            compare(pages.length, 3)
            compare(JSON.stringify(pages.map(p => p.offset)), JSON.stringify([0, 500, 1000]))
            verify(pages.every(p => p.limit === 500 && p.filter.system === "snes"))
            compare(picker().entries.length, 1203)
            keyClick(Qt.Key_Up)
            tryVerify(() => find("accessPickerSearch").activeFocus)
            search("Entry 1203")
            compare(JSON.stringify(picker().shownIds), JSON.stringify([eid(1203)]), "the third page's entry is found")
            keyClick(Qt.Key_Return)
            tryVerify(() => answers().length === 1)
            compare(JSON.stringify(answers()[0].ids), JSON.stringify([eid(1203)]))
            compare(lists().length, 3, "nothing is read again")
        }

        // A reply of a request that is no longer current is dropped by its call number: the next request's rows are
        // its own.
        function test_a_late_page_of_an_ended_request_is_dropped() {
            start()
            openApp(retro)
            GameData.mockReplyDelay(100)
            const first = askPick("psx")
            tryVerify(() => lists().length === 1)
            Platform.mockCloseRequest(first, true, "timeout")
            tryVerify(() => noCurrent())
            const second = askPick("gba")
            tryVerify(() => accessHead().request === second)
            waitPicker()
            tryVerify(() => GameData.mockPendingReplies() === 0)
            compare(picker().entries.length, 8, "the Game Boy Advance list only")
            verify(picker().entries.every(e => e.system === "gba"))
        }

        // ---- several ----

        function test_several_toggle_and_share() {
            start()
            const run = openApp(retro)
            const id = askPick("psx", true)
            waitPicker()
            compare(text("accessPickerTitle"), "Retro Station wants some PlayStation games")
            compare(text("accessPickerCaption"), "Choose the ones to share. It gets read-only copies of those games.")
            verify(find("accessPickerFooter").visible)
            compare(text("accessPickerChosenCount"), "0 chosen")
            compare(find("accessPickerShare").text, "Share 0 games")
            verify(find("accessPickerShare").dimmed, "dimmed with none chosen")
            let hints = tc.shell.hintList
            verify(hints.some(h => h.action === "accept" && h.text === "Choose"), JSON.stringify(hints))
            // Accept toggles; the chosen row has check_circle.
            keyClick(Qt.Key_Return)
            tryCompare(picker(), "chosenCount", 1)
            verify(findChild(row(5), "accessPickerChosen").visible, "the check")
            compare(text("accessPickerChosenCount"), "1 chosen")
            compare(find("accessPickerShare").text, "Share 1 game")
            verify(!find("accessPickerShare").dimmed)
            hints = tc.shell.hintList
            verify(hints.some(h => h.action === "accept" && h.text === "Remove"), JSON.stringify(hints))
            verify(hints.some(h => h.action === "done" && h.text === "Share 1 game"), JSON.stringify(hints))
            compare(answers().length, 0, "a toggle answers nothing")
            keyClick(Qt.Key_Down)
            tryVerify(() => row(0x1002).activeFocus)
            keyClick(Qt.Key_Return)
            tryCompare(picker(), "chosenCount", 2)
            keyClick(Qt.Key_Return)
            tryCompare(picker(), "chosenCount", 1)
            verify(!findChild(row(0x1002), "accessPickerChosen").visible, "toggled off")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            tryCompare(picker(), "chosenCount", 2)
            // Down from the last row: Share.
            for (let i = 0; i < 10; ++i)
                keyClick(Qt.Key_Down)
            tryVerify(() => find("accessPickerShare").activeFocus, 2000, "Down from the last row reaches Share")
            keyClick(Qt.Key_Up)
            tryVerify(() => row(4).activeFocus, 2000, "Up from Share: the last row")
            keyClick(Qt.Key_Down)
            tryVerify(() => find("accessPickerShare").activeFocus)
            keyClick(Qt.Key_Return)
            tryVerify(() => answers().length === 1)
            compare(answers()[0].request, id)
            compare(answers()[0].choice, "once")
            compare(JSON.stringify(answers()[0].ids), JSON.stringify([eid(5), eid(0x1007)]), "the chosen, in the list's order")
            tryVerify(() => !door().shown)
            tryVerify(() => run.app.activeFocus, 2000)
        }

        // Start shares from anywhere; with none chosen it does nothing.
        function test_start_shares() {
            start()
            openApp(retro)
            askPick("psx", true)
            waitPicker()
            keyClick(Qt.Key_Menu)
            wait(50)
            compare(answers().length, 0, "none chosen: nothing")
            verify(door().shown)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            tryCompare(picker(), "chosenCount", 1)
            keyClick(Qt.Key_Menu)
            tryVerify(() => answers().length === 1)
            compare(JSON.stringify(answers()[0].ids), JSON.stringify([eid(0x1002)]))
        }

        // At most 256 (the instance's cap): the next Accept chooses nothing; Share sends the 256.
        function test_several_stops_at_256() {
            setEntries(300)
            start()
            openApp(retro)
            askPick("snes", true)
            waitPicker()
            const ids = picker().shownIds
            const many = {}
            for (let i = 1; i <= 256; ++i)
                many[ids[i]] = true
            picker().chosen = many              // 256 chosen, the first row not among them
            compare(picker().chosenCount, 256)
            keyClick(Qt.Key_Return)
            wait(50)
            compare(picker().chosenCount, 256, "at the cap: no 257th")
            verify(picker().chosen[ids[0]] !== true)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            tryCompare(picker(), "chosenCount", 255)
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Return)
            tryCompare(picker(), "chosenCount", 256, 2000, "room again for one")
            keyClick(Qt.Key_Menu)
            tryVerify(() => answers().length === 1)
            compare(answers()[0].ids.length, 256)
        }

        // ---- a hash that several entries match ----

        function test_a_hash_with_several_matches_is_the_picker_of_those() {
            start()
            const run = openApp(retro)
            const id = ask("hash", { system: "snes", sha1s: [questSha1, game01Sha1] })
            waitPicker()
            verify(!card().pending, "not the access card's")
            compare(text("accessPickerTitle"), "Retro Station: which copy of Mock Game 01?")
            compare(text("accessPickerCaption"), "You have more than one version it accepts. It gets the one you pick.")
            compare(JSON.stringify(picker().shownIds), JSON.stringify([eid(0x1000), eid(1)]), "the matches only")
            verify(!find("accessPickerSearch").visible, "no search row")
            verify(!find("accessPickerFooter").visible, "one only")
            verify(row(0x1000).activeFocus, "the first row")
            // The access card's read is handed over: nothing is read again.
            compare(GameData.mockCalls().length, 2, JSON.stringify(GameData.mockCalls()))
            compare(lists()[0].limit, 16)
            keyClick(Qt.Key_Down)
            tryVerify(() => row(1).activeFocus)
            keyClick(Qt.Key_Return)
            tryVerify(() => answers().length === 1)
            compare(answers()[0].request, id)
            compare(answers()[0].choice, "once", "once only: no Always for a version")
            compare(JSON.stringify(answers()[0].ids), JSON.stringify([eid(1)]))
            tryVerify(() => !door().shown)
            tryVerify(() => run.app.activeFocus, 2000)
        }

        // A hash's matches are a handful of versions, never a list to search, even above twelve (the access card
        // reads at most 16).
        function test_a_hash_with_more_than_twelve_matches_has_no_search() {
            setEntries(14)
            start()
            openApp(retro)
            const sha1s = []
            for (let k = 1; k <= 14; ++k)
                sha1s.push(eid(k) + "00000000")       // entry k's primary sha1 (the mock: its id and member 0)
            ask("hash", { system: "snes", sha1s: sha1s })
            waitPicker()
            compare(picker().shownIds.length, 14)
            verify(!find("accessPickerSearch").visible, "no search row for a hash")
            keyClick(Qt.Key_Up)
            verify(row(1).activeFocus, "Up at the first row stays")
        }

        // ---- messages ----

        function test_the_empty_message_data() {
            return [{ tag: "player", who: "p1", glyph: "usb",
                      text: "You have no Dreamcast games yet. Import them from a USB drive.", caption: "" },
                    { tag: "guest", who: "p3", glyph: "info", text: "You have no Dreamcast games yet.",
                      caption: "Guests can't import games. Switch to your profile to add some." }]
        }

        function test_the_empty_message(data) {
            start(data.who)
            const run = openApp(retro)
            const id = askPick("dreamcast")
            waitPicker("accessPickerCancel")
            verify(find("accessPickerMessage").visible)
            verify(!find("accessPickerList").visible)
            compare(find("accessPickerGlyph").name, data.glyph)
            compare(text("accessPickerMessageText"), data.text)
            compare(find("accessPickerMessageCaption").visible, data.caption !== "")
            if (data.caption !== "")
                compare(text("accessPickerMessageCaption"), data.caption)
            verify(!find("accessPickerTryAgain").visible, "Cancel only: no Import (RUY-1740), no Try again")
            compare(find("accessPickerCancel").text, "Cancel")
            keyClick(Qt.Key_Left)
            verify(find("accessPickerCancel").activeFocus)
            // The sheet is as high as its message, from 120 u.
            const sheet = find("accessPickerSheet")
            compare(sheet.y, 120 * tc.shell.u)
            verify(sheet.height < 600 * tc.shell.u, "auto height: " + sheet.height)
            keyClick(Qt.Key_Return)
            tryVerify(() => answers().length === 1)
            compare(answers()[0].request, id)
            compare(answers()[0].choice, "cancel")
            compare(answers()[0].ids.length, 0)
            tryVerify(() => !door().shown)
            tryVerify(() => run.app.activeFocus, 2000)
        }

        // A failed list: the library can't be read; Try again reads again and the games come.
        function test_the_error_message_and_try_again() {
            start()
            openApp(retro)
            GameData.mockFault("failed")
            askPick("psx")
            waitPicker("accessPickerTryAgain")
            compare(find("accessPickerGlyph").name, "warning")
            compare(text("accessPickerMessageText"), "Your game library can't be read.")
            compare(text("accessPickerMessageCaption"), "Details: failed")
            keyClick(Qt.Key_Right)
            tryVerify(() => find("accessPickerCancel").activeFocus, 2000, "Right: Cancel")
            keyClick(Qt.Key_Left)
            tryVerify(() => find("accessPickerTryAgain").activeFocus, 2000, "Left: Try again")
            GameData.mockFault("")
            const before = lists().length
            keyClick(Qt.Key_Return)
            tryVerify(() => lists().length === before + 1, 2000, "read again")
            tryVerify(() => !picker().message, 2000, "the rows come")
            verify(door().shown, "the picker stayed up")
            tryVerify(() => row(5) !== null && row(5).activeFocus, 2000, "the focus on the first row")
            compare(answers().length, 0)
        }

        // ---- leaving ----

        function test_back_cancels() {
            start()
            const run = openApp(retro)
            const id = askPick("psx", true)
            waitPicker()
            keyClick(Qt.Key_Return)
            tryCompare(picker(), "chosenCount", 1)
            keyClick(Qt.Key_Escape)
            tryVerify(() => answers().length === 1)
            compare(answers()[0].request, id)
            compare(answers()[0].choice, "cancel", "Back shares nothing")
            compare(answers()[0].ids.length, 0)
            tryVerify(() => !door().shown)
            tryVerify(() => run.app.activeFocus, 2000)
        }

        // Guide answers `cancel` and goes on: the Hub opens.
        function test_guide_cancels_and_opens_the_hub() {
            start()
            openApp(retro)
            const id = askPick("psx")
            waitPicker()
            keyClick(Qt.Key_HomePage)
            tryVerify(() => answers().length === 1)
            compare(answers()[0].request, id)
            compare(answers()[0].choice, "cancel")
            tryVerify(() => find("systemPanel").open, 2000, "the Hub opens")
            tryVerify(() => !door().shown)
            tryVerify(() => noCurrent())
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("systemPanel").open)
            wait(50)
            verify(!door().shown, "it does not come back")
            compare(answers().length, 1)
        }

        // A key held from before the picker opened sends only auto-repeats: they do nothing. A held Accept picks once.
        function test_held_keys_act_once() {
            start()
            openApp(retro)
            askPick("psx")
            waitPicker()
            const w = tc.shell.Window.window
            for (let i = 0; i < 3; ++i) {
                keySender.press(w, Qt.Key_Escape, true)
                keySender.press(w, Qt.Key_Return, true)
            }
            keySender.release(w, Qt.Key_Escape)
            keySender.release(w, Qt.Key_Return)
            wait(50)
            verify(door().shown, "repeats neither cancel nor pick")
            compare(answers().length, 0)
            keySender.hold(w, Qt.Key_Return, 4)
            tryVerify(() => answers().length === 1)
            wait(50)
            compare(answers().length, 1, "a held Accept picks once")
            compare(answers()[0].choice, "once")
            compare(JSON.stringify(answers()[0].ids), JSON.stringify([eid(5)]))
        }

        function test_a_closed_request_closes_the_picker_quietly() {
            start()
            const run = openApp(retro)
            const id = askPick("psx")
            waitPicker()
            Platform.mockCloseRequest(id, true, "timeout")
            tryVerify(() => !door().shown, 2000, "AccessClosed closes the picker")
            tryVerify(() => run.app.activeFocus, 2000, "the focus goes back to the app")
            compare(answers().length, 0, "no answer")
            compare(toastTexts().length, 0, "no toast")
        }

        // ---- the active profile's requests only ----

        // Another profile's pick and several-match hash: no picker, nothing read, nothing answered (the picker reads the
        // active profile's library).
        function test_another_profiles_request_is_not_shown() {
            start()
            const run = openApp(retro)
            askPick("psx", true, "p2")
            ask("hash", { system: "snes", sha1s: [questSha1, game01Sha1] }, "p2")
            const mine = askPick("gba")
            tryVerify(() => accessHead().request === mine, 2000, "the active profile's request is current")
            waitPicker()
            compare(accessWaiting(), 0, "the other profile's requests are not queued")
            compare(lists().length, 1, "only the active profile's request is read: " + JSON.stringify(lists()))
            compare(lists()[0].filter.system, "gba")
            compare(answers().length, 0, "nothing is answered")
            verify(run.app)
        }

        // A switch with the picker up closes it: the service ends the request of the profile that left, unanswered.
        function test_a_profile_switch_closes_the_picker() {
            start()
            openApp(retro)
            const id = askPick("psx")
            waitPicker()
            Profiles.switchTo("p2", "")
            tryCompare(Profiles, "activeProfile", "p2")
            tryVerify(() => noCurrent(), 2000, "the request leaves the queue")
            verify(!door().shown, "no picker for Ada")
            verify(!picker().shown)
            compare(answers().length, 0, "the shell answers nothing")
            wait(50)
            verify(!door().shown)
            compare(Platform.mockAccessAnswers().filter(a => a.request === id).length, 0)
        }

        // A request whose answer is on its way at a switch stays current until the reply (Platform judges it again
        // then): the picker is the old profile's and does not show to the new one. In the Shell the switch also takes
        // the app out of front; here the door stands alone with every app in front, and the answer is sent past the
        // picker: the door hides it as `answering` (RUY-1770), and the picker's `allowed` is false as well.
        function test_an_answer_on_its_way_at_a_switch_is_not_shown() {
            tc.profile = "p1"
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tryVerify(() => Profiles.profiles.length === 3)
            Profiles.switchTo("p1", "1234")
            tryCompare(Profiles, "activeProfile", "p1")
            tc.lone = createTemporaryObject(loneDoorComponent, host)
            verify(tc.lone)
            const id = askPick("psx")
            tryVerify(() => tc.lone.shown && tc.lone.current === tc.lone.accessPicker, 2000, "the picker shows")
            tc.recording = true
            Profiles.switchTo("p2", "")        // the switch is queued first,
            answerHead("cancel", [])           // then the service's reply
            tryVerify(() => tc.atSwitch !== null, 2000, "the switch finished")
            compare(tc.atSwitch.active, "p2")
            compare(tc.atSwitch.request, id, "still current: its answer is on its way")
            compare(tc.atSwitch.profile, "p1")
            verify(tc.atSwitch.pending && tc.atSwitch.ready, "the picker still holds it")
            verify(!tc.atSwitch.door && !tc.atSwitch.picker, "not shown to Ada")
            verify(!tc.atSwitch.allowed, "not the active profile's")
            tryVerify(() => noCurrent(), 2000, "the reply removes it")
            verify(!tc.lone.shown)
        }

        function test_held_until_the_app_is_in_front() {
            start()
            const id = askPick("psx")
            tryVerify(() => accessHead().request === id)
            tryVerify(() => GameData.mockPendingReplies() === 0)
            tryVerify(() => picker() !== null && picker().ready)
            verify(!door().shown, "no picker at Home")
            verify(find("homePlay").activeFocus)
            const retroRun = openApp(retro)
            waitPicker()
            const game = openApp("org.example.Racer")
            tryVerify(() => !door().shown, 2000, "held behind another app")
            verify(game.app.activeFocus)
            tc.shell.focusApp(retroRun.app)
            waitPicker()
            compare(accessHead().request, id)
            compare(answers().length, 0)
        }

        // RUY-1770: a held older pick of an app behind does not hold the front app's newer hash that several entries
        // match: its picker shows; the pick stays listed, unanswered, and its picker shows when its app is in front.
        function test_a_held_older_pick_does_not_hold_the_front_apps_hash() {
            start()
            const racer = "org.example.Racer"
            const racerRun = openApp(racer)
            openApp(retro)
            const older = Platform.mockAccessRequest("p1", racer, "pick", { system: "psx", several: false })
            tryVerify(() => accessHead().request === older)
            tryVerify(() => GameData.mockPendingReplies() === 0)
            verify(!door().shown, "the Racer is behind: held")
            const newer = ask("hash", { system: "snes", sha1s: [questSha1, game01Sha1] })
            waitPicker()
            compare(picker().requestId, newer, "the front app's hash")
            compare(accessHead().request, older, "the pick keeps its place")
            compare(answers().length, 0, "and is not answered")
            tc.shell.focusApp(racerRun.app)
            tryVerify(() => door().shown && picker().requestId === older, 2000, "the Racer's pick once it is in front")
            waitPicker()
            compare(answers().length, 0)
        }

        // One card at a time with the manage card, oldest first.
        function test_one_card_at_a_time_with_the_manage_card() {
            start()
            const run = openApp(retro)
            const manage = Platform.mockManageRequest("p1", retro, "delete", { ids: [eid(4)] })
            tryVerify(() => manageHead().request === manage)
            askPick("psx")
            tryVerify(() => GameData.mockPendingReplies() === 0)
            tryVerify(() => door().shown && door().current === find("manageConfirm"), 2000, "the older request first")
            verify(!picker() || !picker().shown, "one card at a time")
            keyClick(Qt.Key_Escape)
            waitPicker()
            verify(!find("manageConfirm").shown, "still one at a time")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !door().shown)
            tryVerify(() => run.app.activeFocus, 2000)
            compare(Platform.mockManageAnswers().length, 1)
            compare(answers().length, 1)
        }

        // The app is not frozen: its pads go to "overlay", the hint bar says what the keys do.
        function test_no_freeze_and_the_hints() {
            start()
            const run = openApp(retro)
            askPick("psx")
            waitPicker()
            compare(find("inputRoute").route, "overlay", "the picker holds the app's pads")
            verify(!Session.mockCalls().some(c => c.startsWith("freeze")), "the picker does not freeze the app")
            verify(Session.running.find(r => r.instance === run.instance).frozen !== true)
            const hints = tc.shell.hintList
            verify(hints.some(h => h.action === "accept" && h.text === "Select"), JSON.stringify(hints))
            verify(hints.some(h => h.action === "back" && h.text === "Cancel"), JSON.stringify(hints))
        }

        // ---- the answer ----

        // An answer the service could not take: the picker comes back with the retry line and the choice kept; a second
        // answer goes out.
        function test_a_failed_answer_shows_the_picker_again() {
            start()
            const run = openApp(retro)
            const id = askPick("psx", true)
            waitPicker()
            keyClick(Qt.Key_Return)
            tryCompare(picker(), "chosenCount", 1)
            Platform.mockAccessFault("failed")
            keyClick(Qt.Key_Menu)
            tryVerify(() => answers().length === 1)
            compare(answers()[0].result, "failed")
            waitPicker()
            verify(find("accessPickerRetry").visible, "the retry line")
            compare(text("accessPickerRetry"), "Couldn't send your answer. Try again.")
            compare(picker().chosenCount, 1, "the choice is kept")
            verify(!card().failedAnswer, "the access card heard nothing of it")
            compare(accessHead().request, id)
            Platform.mockAccessFault("")
            keyClick(Qt.Key_Menu)
            tryVerify(() => answers().length === 2)
            compare(answers()[1].request, id)
            compare(answers()[1].result, "ok")
            compare(JSON.stringify(answers()[1].ids), JSON.stringify([eid(5)]))
            tryVerify(() => !door().shown)
            tryVerify(() => run.app.activeFocus, 2000)
        }

        // A pick at the instance's cap of ROMs is answered limit-reached (the app hears failed): no toast.
        function test_a_pick_at_the_cap_shows_no_toast() {
            start()
            openApp(retro)
            askPick("psx")
            waitPicker()
            Platform.mockAccessFault("limit-reached")
            keyClick(Qt.Key_Return)
            tryVerify(() => answers().length === 1)
            compare(answers()[0].result, "limit-reached")
            tryVerify(() => !door().shown)
            tryVerify(() => noCurrent())
            wait(50)
            compare(toastTexts().indexOf("Saved for this time only"), -1, JSON.stringify(toastTexts()))
        }

        // ---- Turkish ----

        function test_turkish_words() {
            DeviceSettings.language = "tr"
            start()
            openApp(retro)
            askPick("psx", true)
            waitPicker()
            compare(text("accessPickerTitle"), "Retro Station birkaç PlayStation oyunu istiyor")
            compare(text("accessPickerCaption"), "Paylaşılacakları seçin. Yalnızca bu oyunların salt okunur kopyalarını alır.")
            compare(text("accessPickerChosenCount"), "0 seçildi")
            compare(find("accessPickerShare").text, "0 oyunu paylaş")
            compare(findChild(row(5), "accessPickerRowLine").text, "Europe · 3 disk · " + Storage.formatBytes(96 + 3 * 400 * mib))
            keyClick(Qt.Key_Escape)
            tryVerify(() => !door().shown)
            askPick("dreamcast")
            waitPicker("accessPickerCancel")
            compare(text("accessPickerMessageText"), "Henüz Dreamcast oyununuz yok. Bir USB sürücüden içe aktarın.")
            compare(find("accessPickerCancel").text, "İptal")
        }

        function test_turkish_one_hash_and_error() {
            DeviceSettings.language = "tr"
            start()
            openApp(retro)
            askPick("psx")
            waitPicker()
            compare(text("accessPickerTitle"), "Retro Station bir PlayStation oyunu istiyor")
            compare(text("accessPickerCaption"), "Birini seçin. Retro Station yalnızca dosyalarının salt okunur kopyalarını alır.")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !door().shown)
            ask("hash", { system: "snes", sha1s: [questSha1, game01Sha1] })
            waitPicker()
            compare(text("accessPickerTitle"), "Retro Station: Mock Game 01 oyununun hangi kopyası?")
            compare(text("accessPickerCaption"), "Kabul ettiği birden fazla sürümünüz var. Seçtiğinizi alır.")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !door().shown)
            GameData.mockFault("failed")
            askPick("gba")
            waitPicker("accessPickerTryAgain")
            compare(text("accessPickerMessageText"), "Oyun kitaplığınız okunamıyor.")
            compare(text("accessPickerMessageCaption"), "Ayrıntılar: failed")
            compare(find("accessPickerTryAgain").text, "Yeniden dene")
        }

        // ---- screenshots: EN and TR at 720p and 1080p (the canvas boards a-pick, a-pick-many, a-pick-empty,
        // a-pick-guest, a-pick-error, a-hash-multi, and the search row) ----
        function showPicker(board, lang) {
            DeviceSettings.language = lang
            Platform.mockReset()
            GameData.mockReset()
            Session.mockReset()
            launchedSpy.clear()
            if (board.entries)
                setEntries(board.entries)
            if (board.fault)
                GameData.mockFault(board.fault)
            start(board.who)
            openApp(retro)
            ask(board.scope, board.args)
            waitPicker(board.first)
            if (board.choose) {
                keyClick(Qt.Key_Return)
                keyClick(Qt.Key_Down)
                keyClick(Qt.Key_Down)
                keyClick(Qt.Key_Return)
                keyClick(Qt.Key_Down)
                tryCompare(picker(), "chosenCount", 2)
            }
            wait(900)
        }

        function test_zz_screenshots_access_picker() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const boards = [
                { name: "a-pick", scope: "pick", args: { system: "psx", several: false }, who: "p1" },
                { name: "a-pick-search", scope: "pick", args: { system: "snes", several: false }, who: "p1", entries: 40 },
                { name: "a-pick-many", scope: "pick", args: { system: "psx", several: true }, who: "p1", choose: true },
                { name: "a-pick-empty", scope: "pick", args: { system: "dreamcast", several: false }, who: "p1",
                  first: "accessPickerCancel" },
                { name: "a-pick-guest", scope: "pick", args: { system: "dreamcast", several: false }, who: "p3",
                  first: "accessPickerCancel" },
                { name: "a-pick-error", scope: "pick", args: { system: "psx", several: false }, who: "p1", fault: "failed",
                  first: "accessPickerTryAgain" },
                { name: "a-hash-multi", scope: "hash", args: { system: "snes", sha1s: [questSha1, game01Sha1] }, who: "p1" }
            ]
            for (const v of [[1280, 720], [1920, 1080]]) {
                host.width = v[0]
                host.height = v[1]
                for (const lang of ["en", "tr"]) {
                    for (const b of boards) {
                        showPicker(b, lang)
                        grabImage(tc.shell).save(shotsDir + "/rom-picker-" + b.name + "-" + lang + "-" + host.height + "p.png")
                        GameData.mockFault("")
                        tc.shell.destroy()
                        wait(100)
                    }
                }
            }
        }
    }
}
