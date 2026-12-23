import QtQuick
import QtTest
import RuyaShell

// RUY-1879: a profile's Home (row order and hidden flag, pins, hidden items) in the Library facade, on the mock by
// Library1's rules: what the Home rows, the edit menus and Settings > Home read and call.
Item {
    width: 320
    height: 240

    TestCase {
        id: tc
        name: "LibraryHome"
        when: windowShown

        readonly property string racer: "flatpak:org.example.Racer"
        readonly property string counter: "steam:730"

        SignalSpy { id: changed; target: Library; signalName: "homeChanged" }
        // The pins at every homeChanged, in order.
        property var pinsSeen: []
        Connections {
            target: Library
            function onHomeChanged() { tc.pinsSeen = tc.pinsSeen.concat([Library.pinnedIds.join(",")]) }
        }
        SignalSpy { id: finished; target: Library; signalName: "homeCallFinished" }
        SignalSpy { id: installed; target: Library; signalName: "installationCallFinished" }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            Library.resetMockForTests("")
            signIn("p1")
        }

        function cleanup() {
            Library.profile = ""
            Library.resetMockForTests("")
        }

        function signIn(profile) {
            Library.profile = profile
            tryCompare(Library, "itemsLoaded", true)
            tryVerify(() => Library.homeLoaded && Library.items.length > 0, 2000, "the Home and the list are read")
            settled()
        }

        // Every reply on its way has landed.
        function settled() {
            tryVerify(() => Library.mockPendingReplies() === 0, 2000, "no reply is due")
        }

        function rows() {
            return Library.homeRows.map(r => r.id + (r.hidden ? " hidden" : "")).join(",")
        }

        // Makes a call and waits for its answer and for the Home it changed.
        function answered(call, status, run) {
            finished.clear()
            run()
            tryVerify(() => finished.count === 1, 2000, call + " answers")
            compare(finished.signalArguments[0][0], call)
            compare(finished.signalArguments[0][2], status, call)
            settled()
            return finished.signalArguments[0][1]
        }

        // Whether the last answer was of a call that asked to hide.
        function asked() { return finished.signalArguments[0][3] ? "hide" : "show" }

        function test_the_mock_holds_to_the_shared_cases_data() {
            const xhr = new XMLHttpRequest()
            xhr.open("GET", Qt.resolvedUrl("../../api/cases/library-home.json"), false)
            xhr.send()
            return JSON.parse(xhr.responseText).cases.map(c => ({ tag: c.name, steps: c.steps }))
        }
        // The cases ruya-library runs too (tests/home_cases.rs): the mock's rules are the service's.
        function test_the_mock_holds_to_the_shared_cases(data) {
            verify(data.steps.length > 0)
            for (let n = 0; n < data.steps.length; ++n) {
                const step = data.steps[n]
                const at = "step " + (n + 1) + ": " + JSON.stringify(step)
                changed.clear()
                if (step.gone !== undefined) {
                    Library.mockRemoveItem(step.gone)
                    settled()
                } else if (step.home !== undefined) {
                    compare(Library.homeRows.map(r => (r.hidden ? "-" : "") + r.id).join(","), step.home.rows, at)
                    compare(Library.pinnedIds, step.home.pinned, at)
                    compare(Library.hiddenItemIds, step.home.hidden, at)
                } else if (step.changed === undefined) {
                    installed.clear()
                    invoke(step)
                    tryVerify(() => installed.count === 1, 2000, at)
                    compare(installed.signalArguments[0][1], step.status, at)
                    settled()
                } else {
                    answered(step.call, step.status, () => invoke(step))
                    compare(changed.count, step.changed ? 1 : 0, "HomeChanged, " + at)
                }
            }
        }

        // Calls the facade's method of a Library1 one: the same name, its first letter small.
        function invoke(step) {
            const name = step.call.charAt(0).toLowerCase() + step.call.slice(1)
            Library[name](...step.args)
        }

        function test_a_profile_that_changed_nothing_has_the_default_home() {
            compare(rows(), "continue,pinned,added")
            compare(Library.pinnedIds, [])
            compare(Library.hiddenItemIds, [])
        }

        function test_rows_move_and_hide() {
            compare(answered("MoveHomeRow", "ok", () => Library.moveHomeRow("added", 0)), "added", "the answer names the row")
            compare(rows(), "added,continue,pinned")
            answered("SetHomeRowHidden", "ok", () => Library.setHomeRowHidden("continue", true))
            compare(asked(), "hide")
            compare(rows(), "added,continue hidden,pinned")
            answered("SetHomeRowHidden", "ok", () => Library.setHomeRowHidden("continue", false))
            answered("MoveHomeRow", "ok", () => Library.moveHomeRow("added", 99))
            compare(rows(), "continue,pinned,added", "past the end is the last place")
            answered("MoveHomeRow", "ok", () => Library.moveHomeRow("pinned", -1))
            compare(rows(), "pinned,continue,added", "below 0 is the first")
            answered("SetHomeRowHidden", "unknown", () => Library.setHomeRowHidden("app:org.example.App", true))
            answered("SetHomeRowHidden", "invalid", () => Library.setHomeRowHidden("downloads", true))
            compare(rows(), "pinned,continue,added")
        }

        function test_an_app_row_and_an_unknown_row_are_listed_and_take_the_calls() {
            Library.mockSetHomeRows("p1", [{ id: "someday", hidden: true }, { id: "app:org.example.App", hidden: false },
                                           { id: "continue", hidden: false }, { id: "pinned", hidden: false },
                                           { id: "added", hidden: false }])
            tryVerify(() => rows() === "someday hidden,app:org.example.App,continue,pinned,added")
            answered("SetHomeRowHidden", "ok", () => Library.setHomeRowHidden("someday", false))
            answered("MoveHomeRow", "ok", () => Library.moveHomeRow("app:org.example.App", 4))
            compare(rows(), "someday,continue,pinned,added,app:org.example.App")
        }

        function test_pins_keep_the_players_order() {
            compare(answered("PinItem", "ok", () => Library.pinItem(racer)), racer, "the answer names the item")
            answered("PinItem", "ok", () => Library.pinItem(counter))
            answered("PinItem", "ok", () => Library.pinItem("steam:620"))
            compare(Library.pinnedIds, [racer, counter, "steam:620"], "the newest last")
            changed.clear()
            answered("PinItem", "ok", () => Library.pinItem(racer))
            compare(changed.count, 0, "pinned already: nothing changed")
            answered("MovePin", "ok", () => Library.movePin(racer, 1))
            compare(Library.pinnedIds, [counter, racer, "steam:620"])
            answered("UnpinItem", "ok", () => Library.unpinItem(counter))
            compare(Library.pinnedIds, [racer, "steam:620"])
            answered("UnpinItem", "unknown", () => Library.unpinItem(counter))
            answered("MovePin", "unknown", () => Library.movePin(counter, 0))
            answered("PinItem", "unknown", () => Library.pinItem("flatpak:org.example.NotHere"))
            answered("PinItem", "invalid", () => Library.pinItem("racer"))
            compare(Library.pinnedIds, [racer, "steam:620"])
        }

        // RUY-496: the flag is the profile's, and the item stays in the library.
        function test_an_item_is_hidden_and_shown_for_one_profile() {
            answered("SetItemHidden", "ok", () => Library.setItemHidden(racer, true))
            compare(asked(), "hide")
            compare(Library.hiddenItemIds, [racer])
            compare(Library.item(racer).id, racer, "still in the library")
            signIn("p2")
            compare(Library.hiddenItemIds, [], "not hidden for Ada")
            answered("PinItem", "ok", () => Library.pinItem(counter))
            signIn("p1")
            compare(Library.hiddenItemIds, [racer])
            compare(Library.pinnedIds, [], "Ada's pin is not Player One's")
            answered("SetItemHidden", "ok", () => Library.setItemHidden(racer, false))
            compare(asked(), "show")
            compare(Library.hiddenItemIds, [])
        }

        function test_a_link_keeps_the_pin_under_the_games_id() {
            answered("PinItem", "ok", () => Library.pinItem(counter))
            Library.linkInstallations(racer, counter)
            tryVerify(() => Library.pinnedIds.length === 1 && Library.pinnedIds[0] === racer, 2000, "the game's id now")
            // The pinned installation goes: the pin goes on with the one that is left, also once a change settled the pins.
            Library.mockRemoveItem(counter)
            settled()
            compare(Library.pinnedIds, [racer])
            answered("MoveHomeRow", "ok", () => Library.moveHomeRow("added", 0))
            compare(Library.pinnedIds, [racer])
        }

        function test_an_item_that_is_gone_leaves_the_home() {
            answered("PinItem", "ok", () => Library.pinItem(racer))
            answered("PinItem", "ok", () => Library.pinItem(counter))
            answered("SetItemHidden", "ok", () => Library.setItemHidden(racer, true))
            Library.mockRemoveItem(racer)
            tryVerify(() => Library.pinnedIds.length === 1, 2000, "ItemsChanged reads the Home again")
            compare(Library.pinnedIds, [counter])
            compare(Library.hiddenItemIds, [])
        }

        // ADR-064 point 6: an app that comes back after it was removed is a new one; the pin of the game it was linked
        // to stays that game's.
        function test_a_removed_app_comes_back_without_its_pin_and_its_link() {
            answered("PinItem", "ok", () => Library.pinItem(racer))
            Library.linkInstallations(racer, counter)
            tryVerify(() => Library.item(racer).installations.length === 2)
            Library.mockRemoveItem(racer)
            tryVerify(() => Library.pinnedIds.length === 1 && Library.pinnedIds[0] === counter)
            Library.mockAddEmulator(racer.slice("flatpak:".length), "Racer", [])
            settled()
            compare(Library.pinnedIds, [counter])
            compare(Library.item(racer).installations.length, 1)
            compare(Library.item(counter).installations.length, 1)
        }

        function test_a_late_home_of_the_previous_profile_is_dropped_data() {
            return [{ tag: "before the new profile's", ms: 0 }, { tag: "after it", ms: 150 }]
        }
        // At a profile change the Home of the previous one goes at once, and its late reply never lands, whether it
        // comes before or after the new profile's own.
        function test_a_late_home_of_the_previous_profile_is_dropped(data) {
            answered("PinItem", "ok", () => Library.pinItem(racer))
            Library.mockHomeDelayed("p1", data.ms)
            pinsSeen = []
            Library.profile = "p2"
            verify(!Library.homeLoaded)
            compare(Library.homeRows, [], "nothing of p1 is left")
            compare(Library.pinnedIds, [])
            tryVerify(() => Library.homeLoaded)
            settled()
            compare(Library.pinnedIds, [])
            compare(pinsSeen.join(""), "", "p1's late Home was never p2's")
        }

        // An older reply after a newer one of the same profile.
        function test_a_stale_home_does_not_replace_a_newer_one() {
            Library.mockHomeDelayed("p1", 150)      // read with nothing pinned
            finished.clear()
            Library.pinItem(racer)
            tryVerify(() => Library.pinnedIds.length === 1)
            verify(Library.mockPendingReplies() > 0, "the old reply is still due")
            settled()
            compare(Library.pinnedIds, [racer])
        }

        function test_another_profiles_change_does_not_read_the_home_again() {
            const rows = [{ id: "added", hidden: false }]
            Library.mockSetHomeRows("p2", rows)
            compare(Library.mockPendingReplies(), 0, "p2's HomeChanged asks for nothing")
            Library.mockSetHomeRows("p1", rows)
            compare(Library.mockPendingReplies(), 1, "p1's own does")
        }

        function test_a_failed_call_changes_nothing_and_a_failed_read_keeps_the_home() {
            answered("PinItem", "ok", () => Library.pinItem(racer))
            Library.mockFailHomeCalls(["MovePin", "SetHomeRowHidden", "GetHome"])
            answered("SetHomeRowHidden", "failed", () => Library.setHomeRowHidden("added", true))
            compare(rows(), "continue,pinned,added")
            answered("PinItem", "ok", () => Library.pinItem(counter))
            compare(Library.pinnedIds, [racer], "the read after it failed: what was read stays")
            // The first read of a profile fails: the default Home, never one without rows.
            signIn("p2")
            compare(rows(), "continue,pinned,added")
            compare(Library.pinnedIds, [])
            Library.mockFailHomeCalls([])
            signIn("p1")
            compare(Library.pinnedIds, [racer, counter])
        }

        function test_nobody_has_no_home() {
            Library.profile = ""
            compare(Library.homeRows, [])
            verify(!Library.homeLoaded)
            compare(Library.mockPendingReplies(), 1, "nobody's list is asked for, and no Home")
        }
    }
}
