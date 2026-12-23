import QtQuick
import QtTest
import RuyaShell

// When a game was last played (RUY-2120, 02 §1.10): the signed-in profile's play record (Session1 GetLastPlayed, `Usage`) and
// Library1's time, which is Steam's only, make one `lastPlayed` in `Library`; Home's rows, `recent` and Games read that. The
// mocks answer as the services do. Signs in as "Ada" (p2, no PIN) and "Sam" (p3).
Item {
    id: host
    width: 1920
    height: 1080

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    TestCase {
        id: tc
        name: "LastPlayed"
        when: windowShown

        readonly property string racer: "flatpak:org.example.Racer"
        readonly property string puzzle: "flatpak:org.example.Puzzle"
        readonly property string hopper: "flatpak:org.example.Platformer"
        readonly property real late: 1790000000     // after every time of the mock Library's Steam games

        property Shell shell: null
        property var seen: []       // every content of Continue playing since `watch`

        function find(name) { return findChild(tc.shell, name) }
        function rowOf(id) { return find("homeColumn").rows.find(r => r.id === id) }
        function playing() { return rowOf("continue")?.ids ?? [] }
        function note() { tc.seen.push(playing().join("|")) }
        function watch() {
            tc.seen = []
            find("homeColumn").rowsChanged.connect(note)
        }
        function idsOf(list) { return list.map(i => i.id) }

        function open(scenario) {
            Library.resetMockForTests(scenario)
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            tryVerify(() => find("profileList").activeFocus, 2000, "picker has focus on start")
            keyClick(Qt.Key_Right)
        }
        function signIn(profile) {
            keyClick(Qt.Key_Return)
            tryCompare(Profiles, "activeProfile", profile)
        }
        function read() {
            tryCompare(tc.shell, "homeRead", true)
            tryVerify(() => Library.mockPendingReplies() === 0)
        }
        function start(scenario, times) {
            open(scenario)
            if (times)
                Usage.mockSetLastPlayed("p2", times)
            signIn("p2")
            read()
        }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            Session.mockReset()
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            Library.profile = ""
            Usage.mockReset()
        }
        function cleanup() {
            Usage.mockReset()
            Library.resetMockForTests("")
        }

        function test_library1_knows_the_time_of_steam_games_only() {
            Library.resetMockForTests("")
            tryVerify(() => Library.mockPendingReplies() === 0 && Library.items.length === 10)
            const timed = Library.items.filter(i => i.lastPlayed > 0)
            compare(timed.length, 5)
            compare(timed.filter(i => i.source !== "steam"), [])
        }

        // A Flatpak game, a .play game, a ROM and a Steam game, the newest first, wherever the order is shown.
        function test_every_kind_of_game_is_in_continue_playing() {
            const rom = "rom:1a2b3c4d5e6f708192a3b4c5d6e7f801"
            const play = "flatpak:play.com.example.lanternfalldx"
            const times = {}
            times[rom] = late + 4
            times["steam:620"] = late + 3       // played here after Steam wrote its own time
            times[play] = late + 2
            times[racer] = late + 1
            times["flatpak:not.in.Library"] = late + 9
            start("romports", times)
            const steam = ["steam:730", "steam:440", "steam:105600", "steam:367520"]     // by Steam's own times
            compare(playing(), [rom, "steam:620", play, racer].concat(steam))
            compare(rowOf("continue").title, "Continue playing")
            const added = rowOf("added")?.ids ?? []
            verify(added.includes(puzzle), "new and not played")
            compare(added.filter(id => playing().includes(id)), [], "what was played is not in Recently added")
            compare(idsOf(Library.recent), playing())
            compare(idsOf(Library.games).slice(0, 8), playing())
            compare(Library.item(rom).lastPlayed, late + 4)
            compare(Library.item("steam:620").lastPlayed, late + 3)
        }

        // The later one of its installations.
        function test_a_game_with_two_installations() {
            const second = "flatpak:play.com.example.racer"
            const times = {}
            times[puzzle] = late
            times[second] = late + 1
            start("installations", times)
            Library.linkInstallations(racer, second)
            tryVerify(() => Library.item(second).id === undefined || Library.item(racer).id === undefined)
            compare(Library.items[0].installations.length, 2)
            compare(Library.items[0].lastPlayed, late + 1)
            compare(playing()[0], Library.items[0].id)
        }

        // An answer from before the history was cleared, which comes while the newer one is still on its way (T-191): it
        // must not bring the cleared times back, not even until that one is here.
        function test_a_late_answer_is_dropped() {
            const times = {}
            times[racer] = late
            start("unplayed", times)
            tryVerify(() => Library.item(racer).lastPlayed === late)
            Usage.mockLastPlayedDelayed(300)
            compare(Usage.mockPendingReplies(), 1)
            Usage.mockHoldLastPlayed(true)
            const reads = Usage.mockLastPlayedReads()
            Usage.clearHistory()
            tryVerify(() => Usage.mockLastPlayedReads() === reads + 1)
            compare(Library.item(racer).lastPlayed, 0)
            tryVerify(() => Usage.mockPendingReplies() === 0, 2000)
            compare(Library.item(racer).lastPlayed, 0, "the late answer was dropped")
            Usage.mockHoldLastPlayed(false)
            tryVerify(() => Usage.mockPendingReplies() === 0)
            compare(Library.item(racer).lastPlayed, 0)
        }

        function test_each_profile_has_its_own_order() {
            open("unplayed")
            const ada = {}
            ada[puzzle] = late
            ada[hopper] = late - 5
            Usage.mockSetLastPlayed("p2", ada)
            Usage.mockSetLastPlayed("p3", {})
            signIn("p2")
            read()
            compare(playing(), [puzzle, hopper])
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            compare(Library.items.filter(i => i.lastPlayed > 0), [], "nobody's list has no times of Ada's")
            tryVerify(() => find("profileList").activeFocus)
            keyClick(Qt.Key_Right)
            signIn("p3")
            read()
            compare(rowOf("continue").title, "Installed", "Sam has played nothing")
            compare(Library.recent, [])
        }

        // No order shows that then changes: the rows come with the record.
        function test_the_rows_wait_for_the_record() {
            open("")
            Usage.mockHoldLastPlayed(true)
            watch()
            signIn("p2")
            tryVerify(() => Library.itemsLoaded)
            tryVerify(() => Library.mockPendingReplies() === 0)
            compare(Library.homeLoaded, false)
            compare(tc.shell.homeRead, false)
            compare(find("homeColumn").rows, [])
            Usage.mockHoldLastPlayed(false)
            read()
            compare(playing()[0], racer)
            compare(tc.seen.filter(s => s !== "" && s !== playing().join("|")), [], "one order from the start")
        }

        // They do not wait for ever; the late answer puts them in order as long as the player has pressed nothing.
        function test_a_late_record_data() {
            return [{ tag: "nothing pressed", key: false }, { tag: "a key pressed", key: true }]
        }
        function test_a_late_record(data) {
            open("")
            Usage.mockHoldLastPlayed(true)
            signIn("p2")
            tryCompare(tc.shell, "homeRead", true, 4000)
            compare(playing()[0], "steam:730", "as if nothing was played here")
            if (data.key) {
                keyClick(Qt.Key_Down)
                tryVerify(() => find("homeColumn").activeFocus)
            }
            Usage.mockHoldLastPlayed(false)
            if (data.key) {
                tryCompare(Usage, "lastPlayedHeld", true)
                compare(playing()[0], "steam:730", "nothing moves under the player")
                Usage.reportPresence("another app", "active")
            }
            tryVerify(() => playing()[0] === racer)
            compare(Usage.lastPlayedHeld, false)
        }

        function test_a_record_that_cannot_be_read_is_empty_and_read_again() {
            open("")
            Usage.mockFailLastPlayed(true)
            signIn("p2")
            read()
            compare(playing()[0], "steam:730")
            const reads = Usage.mockLastPlayedReads()
            Usage.reportPresence("another app", "active")
            tryVerify(() => Usage.mockPendingReplies() === 0)
            Usage.reportPresence("another app", "active")
            compare(Usage.mockLastPlayedReads(), reads + 1, "a repeated report changes nothing: no read")
            Usage.mockFailLastPlayed(false)
            Usage.reportPresence("", "active")
            tryVerify(() => playing()[0] === racer)
            Usage.reportPresence("another app", "active")
            compare(Usage.mockLastPlayedReads(), reads + 2, "read, so not again")
        }

        // The first play of a game: it is in the row from the moment it runs and stays when it has ended, while the record that
        // knows of it is still on its way. Heartbeats of a running game read nothing.
        function test_a_game_that_ends_keeps_its_place_data() {
            return [{ tag: "played", recorded: true }, { tag: "under 10 s", recorded: false }]
        }
        function test_a_game_that_ends_keeps_its_place(data) {
            const before = {}
            before[hopper] = late - 5
            start("unplayed", before)
            const reads = Usage.mockLastPlayedReads()
            compare(reads, 1, "one read at the sign-in")
            Session.launch("org.example.Puzzle", "p2")
            tryVerify(() => playing().join("|") === [puzzle, hopper].join("|"))
            Usage.mockTouch("p2")
            Usage.mockTouch("p2")
            compare(Usage.mockLastPlayedReads(), reads)
            if (data.recorded) {
                const after = Object.assign({}, before)
                after[puzzle] = late
                Usage.mockSetLastPlayed("p2", after)
            }
            Usage.mockHoldLastPlayed(true)
            watch()
            Session.mockEndFromOutside(Session.running[0].instance)
            tryVerify(() => Session.running.length === 0)
            compare(playing()[0], puzzle)
            verify(!tc.seen.some(s => !s.startsWith(puzzle)), "it never left: " + tc.seen)
            Usage.mockHoldLastPlayed(false)
            tryVerify(() => Library.item(puzzle).lastPlayed === (data.recorded ? late : 0))
            compare(playing(), data.recorded ? [puzzle, hopper] : [hopper])
        }

        function test_a_cleared_history_empties_the_order_at_once() {
            start("")
            compare(playing()[0], racer)
            Usage.mockHoldLastPlayed(true)
            Usage.clearHistory()
            tryVerify(() => Library.item(racer).lastPlayed === 0, 2000, "without waiting for the next answer")
            compare(playing().filter(id => !id.startsWith("steam:")), [], "Steam's own times are not the console's record")
            Usage.mockHoldLastPlayed(false)
            tryVerify(() => Usage.mockPendingReplies() === 0)
            compare(Library.item(racer).lastPlayed, 0)
        }
    }
}
