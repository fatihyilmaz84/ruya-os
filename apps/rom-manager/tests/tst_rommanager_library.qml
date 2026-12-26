import QtQuick
import QtTest
import RuyaKit
import RuyaPlatform
import RomManager

// The ROM Manager's library object on its own (RomLibrary; RUY-1569 and RUY-1409): what it makes of ListSystems and the
// order in which the door's answers and signals meet. The pages' tests are the frame's and the Systems tab's.
Item {
    id: host
    width: 400
    height: 300

    Component {
        id: libraryComponent
        RomLibrary {}
    }

    SignalSpy {
        id: driveSpy
        target: RomsManage
        signalName: "importAvailableFinished"
    }

    TestCase {
        id: testCase
        name: "RomLibrary"
        when: windowShown

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            RomsManage.mockReset()
            driveSpy.clear()
        }

        function makeLibrary() {
            const library = createTemporaryObject(libraryComponent, host)
            verify(library)
            tryCompare(library, "phase", "ready")
            tryCompare(driveSpy, "count", 1)                           // the start's own ImportAvailable has answered
            return library
        }

        // Every system, by entries descending, then name (RUY-1890: the ones with no game come last, the Systems tab shows them);
        // the library size is the sum of the entries; `allSystems` (the fix sheet's picker) is by name.
        function test_systems_by_entries_then_name_the_empty_ones_last() {
            const library = makeLibrary()
            RomsManage.listSystemsFinished(library.listCall, "ok", [
                { id: "a", name: "Zeta", entries: 3, bytes: 30 }, { id: "b", name: "Empty", entries: 0, bytes: 0 },
                { id: "c", name: "Beta", entries: 3, bytes: 20 }, { id: "d", name: "Gamma", entries: 9, bytes: 5 },
                { id: "e", name: "Absent", entries: 0, bytes: 0 }])
            compare(library.systems.map(s => s.id).join(""), "dcaeb", "Gamma (9), Beta and Zeta (3 each, by name), then Absent and Empty (0)")
            compare(library.allSystems.map(s => s.id).join(""), "ecbda","the picker's list: by name")
            compare(library.games, 15)
            compare(library.bytes, 55)
            compare(library.empty, false)
        }

        // Names stand in the UI language's order, not the system's, also when the language changes (RUY-1914).
        function test_the_names_are_in_the_ui_languages_order() {
            const library = makeLibrary()
            RomsManage.listSystemsFinished(library.listCall, "ok", [
                { id: "d", name: "Dama", entries: 1, bytes: 0 }, { id: "ch", name: "Çay", entries: 1, bytes: 0 },
                { id: "c", name: "Cep", entries: 1, bytes: 0 }, { id: "z", name: "çin", entries: 7, bytes: 0 }])
            compare(library.allSystems.map(s => s.id), ["ch", "c", "z", "d"], "English: ç is a c, upper and lower case are one")
            compare(library.systems.map(s => s.id), ["z", "ch", "c", "d"])
            hooks.setLanguage("tr")
            tryVerify(() => library.allSystems.map(s => s.id).join() === "c,ch,z,d", 1000, "Turkish: ç comes after c")
            compare(library.systems.map(s => s.id), ["z", "c", "ch", "d"])
            hooks.setLanguage("en")
            tryVerify(() => library.allSystems[0].id === "ch")
        }

        // With no game anywhere the library is empty (the first run's panel), whatever number of systems it lists.
        function test_no_game_in_any_system_is_empty() {
            const library = makeLibrary()
            RomsManage.listSystemsFinished(library.listCall, "ok", [
                { id: "a", name: "Zeta", entries: 0, bytes: 0 }, { id: "b", name: "Empty", entries: 0, bytes: 0 }])
            compare(library.systems.length, 2, "the systems are listed")
            compare(library.empty, true)
            compare(library.games, 0)
        }

        // A re-read that is refused forgets nothing, and is made again by itself.
        function test_a_later_refusal_keeps_the_systems_data() {
            return [{ tag: "rate-limited" }, { tag: "failed" }]
        }
        function test_a_later_refusal_keeps_the_systems(data) {
            const library = makeLibrary()
            const games = library.games
            verify(games > 0)
            RomsManage.mockFail("ListSystems", data.tag)
            library.reload()
            tryCompare(library, "reloading", false)
            compare([library.status, library.problem, library.phase, library.games], [data.tag, "", "ready", games])
            verify(library.systems.length > 0 && library.allSystems.length > 0)
            const refused = library.listCall
            RomsManage.mockFail("ListSystems", "")
            tryCompare(library, "status", "ok", 5000)
            verify(library.listCall !== refused)
        }

        // A move changes the library batch by batch: one read, once the signals are quiet.
        function test_a_burst_of_signals_is_one_read() {
            const library = makeLibrary()
            const before = library.listCall
            for (let i = 0; i < 10; ++i) {
                RomsManage.entriesChanged([], [], [])
                wait(20)
            }
            compare(library.listCall, before, "not while they come")
            tryVerify(() => library.listCall !== before)
            const read = library.listCall
            wait(300)
            compare(library.listCall, read, "one read")
        }

        // The signal of a drive that came overtakes the call asked before it: the older reply, arriving after the signal,
        // is dropped (RUY-1587 item 3: the driveCall guard had no test); the newest call's reply is taken.
        function test_a_drive_signal_overtakes_an_older_reply() {
            const library = makeLibrary()
            library.driveCall = 4242                                   // a call on its way
            RomsManage.importAvailableChanged(true)                    // the signal comes first ...
            compare(library.importAvailable, true)
            RomsManage.importAvailableFinished(4242, "ok", false)      // ... then the older reply
            compare(library.importAvailable, true, "the older reply did not replace the signal")

            library.driveCall = 4243                                   // a newer call's reply is taken
            RomsManage.importAvailableFinished(4243, "ok", false)
            compare(library.importAvailable, false, "the newest call's reply is taken")
        }

        // A reply to an older ImportAvailable than the newest is dropped as well.
        function test_an_older_drive_reply_is_dropped() {
            const library = makeLibrary()
            library.driveCall = 7
            RomsManage.importAvailableFinished(6, "ok", true)
            compare(library.importAvailable, false, "call 6 is older than call 7")
            RomsManage.importAvailableFinished(7, "failed", true)
            compare(library.importAvailable, false, "a failed answer says nothing about the drive")
        }
    }
}
