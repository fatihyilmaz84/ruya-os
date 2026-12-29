import QtQuick
import QtTest
import RuyaShell

// RUY-2455 (06 §7.1, RemovedGameControls.qml): the controls of a removed game go, for every player, and only an
// answer that proves a game is gone removes anything. The shell hosts the sweep; no profile is signed in.
Item {
    id: host
    width: 1280
    height: 720

    // One for the file: a second sweep would answer the same signals.
    Shell {
        id: shellItem
        anchors.fill: parent
        version: "test"
        focus: true
    }

    SignalSpy { id: savedSpy; target: Input; signalName: "profileSaved" }

    TestCase {
        id: tc
        name: "RemovedGames"
        when: windowShown

        readonly property var sweep: findChild(shellItem, "removedGameControls")

        readonly property string racer: "flatpak:org.example.Racer"
        readonly property string puzzle: "flatpak:org.example.Puzzle"
        readonly property string gone: "flatpak:org.example.Gone"
        readonly property string there: "0123456789abcdef0123456789abcdef"
        readonly property string needs: "00000000000000000000000000000002"
        readonly property string lost: "fedcba9876543210fedcba9876543210"
        readonly property string lost2: "00000000000000000000000000000003"

        function calls(method) {
            return Input.mockProfileCalls().filter(c => c.method === method)
        }

        // What was forgotten, sorted; every call names every player ("").
        function forgotten() {
            const all = calls("ForgetItemControls")
            for (const c of all)
                compare(c.args.profile, "", "for every player")
            return all.map(c => c.args.item).sort()
        }

        // Runs `then` once, as StoredItems is answered and after the sweep took the answer (its handler is connected
        // first): the ManageList calls are out and not yet answered.
        function whenStored(then) {
            function once() {
                Input.storedItemsListed.disconnect(once)
                then()
            }
            Input.storedItemsListed.connect(once)
        }

        function lists() {
            return GameData.mockCalls().filter(c => c.op === "list" && c.managed)
        }

        // Controls of `item` for the player `profile`.
        function keep(profile, item) {
            const id = "c" + item.replace(/[^a-z0-9]/gi, "").slice(-20).toLowerCase()
            const before = savedSpy.count
            Input.saveProfile(profile, JSON.stringify({ schema_version: 1, id: id, name: "Mine",
                                                        scope: { type: "game", game_id: item } }))
            tryCompare(savedSpy, "count", before + 1)
            compare(savedSpy.signalArguments[before][1], "ok", item)
        }

        // Every pass that is due has run.
        function idle() {
            tryVerify(() => !tc.sweep.due && tc.sweep.pass === null)
        }

        function appsChanged() {
            // Library1's InstalledAppsChanged: the mock announces it when an item is removed.
            Library.mockRemoveItem("flatpak:org.example.Platformer")
            tryVerify(() => tc.sweep.due || tc.sweep.pass !== null)
            idle()
        }

        function romsGone() {
            GameData.mockEntriesChanged([], ["rom:whichever"], [], [])
            verify(tc.sweep.due)
            idle()
        }

        function initTestCase() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            verify(tc.sweep, "the shell hosts the sweep")
            // The pass of the shell's start.
            tryVerify(() => calls("StoredItems").length >= 1)
            idle()
        }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            idle()
            Library.resetMockForTests("seeded")
            GameData.mockReset()
            GameData.mockSetEntries({ [tc.there]: 10 })
            GameData.mockAddNeedsSystem([tc.needs])
            Input.mockResetProfiles()
            wait(50) // the reset's own list of apps
            idle()
            tc.sweep.roms = false
            tc.sweep.pageSize = 500
            Input.mockClearProfileCalls()
        }

        function test_a_removed_apps_controls_go_and_an_installed_ones_stay() {
            keep("p1", tc.racer)
            keep("p1", tc.puzzle)
            keep("p2", tc.gone)
            appsChanged()
            compare(forgotten(), [tc.gone], "Racer and Puzzle are installed")
            compare(calls("StoredItems").length, 1)
            compare(lists().filter(c => c.filter.ids.length === 0).length, 0)
            Input.mockClearProfileCalls()
            Library.mockRemoveItem(tc.racer)
            tryVerify(() => calls("ForgetItemControls").length === 1)
            idle()
            compare(forgotten(), [tc.racer])
            compare(calls("StoredItems").length, 1, "one a pass")
        }

        // A ROM that is in the collection keeps its controls, one that needs a system too (ManageList lists it).
        function test_a_removed_roms_controls_go_and_a_listed_ones_stay() {
            keep("p1", "rom:" + tc.there)
            keep("p2", "rom:" + tc.needs)
            keep("p2", "rom:" + tc.lost)
            const before = lists().length
            romsGone()
            compare(forgotten(), ["rom:" + tc.lost])
            compare(calls("StoredItems").length, 1)
            compare(lists().length, before + 1, "one ManageList for all of them")
        }

        function test_only_entries_that_left_or_a_new_list_start_a_pass() {
            keep("p1", "rom:" + tc.lost)
            GameData.mockEntriesChanged(["rom:a"], [], [], [])
            GameData.mockEntriesChanged([], [], ["rom:a"], [])
            GameData.mockEntriesChanged([], [], [], ["rom:a"])
            verify(!tc.sweep.due, "added, changed and behind take nothing away")
            GameData.mockEntriesChanged([], [], [], [])
            verify(tc.sweep.due, "all four empty: list again")
            idle()
            compare(forgotten(), ["rom:" + tc.lost])
        }

        function test_a_new_owner_of_the_games_service_starts_a_pass() {
            keep("p1", "rom:" + tc.lost)
            GameData.mockServiceRegained()
            verify(tc.sweep.due)
            idle()
            compare(forgotten(), ["rom:" + tc.lost])
        }

        function test_signals_in_a_row_give_one_pass() {
            keep("p1", "rom:" + tc.lost)
            for (let i = 0; i < 3; ++i)
                GameData.mockEntriesChanged([], ["rom:x"], [], [])
            idle()
            compare(calls("StoredItems").length, 1)
        }

        function test_a_signal_during_a_pass_gives_one_more() {
            keep("p1", "rom:" + tc.lost)
            whenStored(() => GameData.mockEntriesChanged([], ["rom:x"], [], []))
            romsGone()
            compare(calls("StoredItems").length, 2)
        }

        function test_a_failed_StoredItems_removes_nothing_and_the_roms_are_looked_at_again() {
            keep("p1", "rom:" + tc.lost)
            Input.mockSetProfileStatusOnce("StoredItems", "failed")
            romsGone()
            compare(forgotten(), [])
            appsChanged()
            compare(forgotten(), ["rom:" + tc.lost], "the next pass looks at the ROMs too")
        }

        function test_the_removed_apps_of_a_failed_pass_go_with_the_next_one() {
            keep("p1", tc.gone)
            Input.mockSetProfileStatusOnce("StoredItems", "failed")
            appsChanged()
            compare(forgotten(), [])
            romsGone()
            compare(forgotten(), [tc.gone])
            // The list was judged: it serves no third pass.
            keep("p1", tc.gone)
            Input.mockClearProfileCalls()
            romsGone()
            compare(forgotten(), [])
        }

        // An older list could miss an app installed since.
        function test_a_newer_list_wins_over_the_one_of_a_failed_pass() {
            keep("p1", tc.gone)
            Input.mockSetProfileStatusOnce("StoredItems", "failed")
            tc.sweep.apps = []
            tc.sweep.due = true
            tc.sweep.start()
            Library.installedAppsListed(["org.example.Gone"])
            idle()
            compare(calls("StoredItems").length, 2)
            compare(forgotten(), [])
        }

        function test_a_failed_list_of_roms_removes_no_rom() {
            keep("p1", "rom:" + tc.lost)
            keep("p1", tc.gone)
            GameData.mockFault("failed")
            Library.mockRemoveItem("flatpak:org.example.Platformer")
            GameData.mockEntriesChanged([], ["rom:x"], [], [])
            idle()
            compare(forgotten(), [tc.gone], "the apps' own answer proves them gone")
            GameData.mockFault("")
            Input.mockClearProfileCalls()
            appsChanged()
            verify(forgotten().indexOf("rom:" + tc.lost) >= 0, "the next pass looks again")
        }

        function test_more_roms_than_a_page_are_asked_in_portions() {
            tc.sweep.pageSize = 1
            keep("p1", "rom:" + tc.there)
            keep("p1", "rom:" + tc.lost)
            keep("p1", "rom:" + tc.lost2)
            const before = lists().length
            romsGone()
            compare(lists().length, before + 3)
            compare(forgotten(), ["rom:" + tc.lost2, "rom:" + tc.lost])
        }

        function test_one_failed_portion_removes_no_rom() {
            tc.sweep.pageSize = 1
            keep("p1", "rom:" + tc.there)
            keep("p1", "rom:" + tc.lost)
            keep("p1", "rom:" + tc.lost2)
            whenStored(() => GameData.entriesFinished(Number(Object.keys(tc.sweep.pass.waiting)[0]), "failed", []))
            romsGone()
            compare(forgotten(), [])
            verify(tc.sweep.roms, "looked at again")
        }

        function test_a_record_without_an_id_proves_nothing() {
            keep("p1", "rom:" + tc.lost)
            whenStored(() => GameData.entriesFinished(Number(Object.keys(tc.sweep.pass.waiting)[0]), "ok", [{}]))
            romsGone()
            compare(forgotten(), [])
        }
    }
}
