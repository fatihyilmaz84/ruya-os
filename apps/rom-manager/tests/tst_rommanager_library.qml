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

        // The systems with at least one game, by entries descending, then name; the library size is their sum.
        function test_systems_with_games_by_entries_then_name() {
            const library = makeLibrary()
            RomsManage.listSystemsFinished(library.listCall, "ok", [
                { id: "a", name: "Zeta", entries: 3, bytes: 30 }, { id: "b", name: "Empty", entries: 0, bytes: 0 },
                { id: "c", name: "Beta", entries: 3, bytes: 20 }, { id: "d", name: "Gamma", entries: 9, bytes: 5 }])
            compare(library.systems.map(s => s.id).join(""), "dca", "Gamma (9), then Beta and Zeta (3 each, by name); none for 0")
            compare(library.games, 15)
            compare(library.bytes, 55)
            compare(library.empty, false)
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
