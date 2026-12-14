import QtQuick
import QtTest
import RuyaShell

// RUY-1724: the GameData facade (org.ruyaos.GameData1 Delete and CountEntries) against the mock
// backend: the answer repeats the call's number, ids no entry has are left out, statuses as the XML,
// and a fault (busy, failed) answers without changing anything.
Item {
    id: host
    width: 320
    height: 240

    SignalSpy { id: deleteSpy; target: GameData; signalName: "deleteFinished" }
    SignalSpy { id: countSpy; target: GameData; signalName: "countFinished" }

    TestCase {
        id: tc
        name: "GameData"
        when: windowShown

        readonly property string e1: "00000000000000000000000000000001"
        readonly property string e2: "00000000000000000000000000000002"
        readonly property string e3: "00000000000000000000000000000003"
        readonly property double mib: 1024 * 1024

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            GameData.mockReset()
            deleteSpy.clear()
            countSpy.clear()
        }

        // The filter on the wire (DBusGameDataBackend): ids and sha1s as `as`, never the `av` of a
        // QML array. A C++ check in tst_main.cpp, since QtDBus runs only on Linux.
        function test_the_count_filter_goes_out_as_the_service_reads_it() {
            compare(gameDataFilterCheck, "")
        }

        function test_delete_answers_the_call_with_the_ids_it_removed() {
            const absent = "ffffffffffffffffffffffffffffffff"
            const call = GameData.deleteEntries([e3, absent, e1])
            tryCompare(deleteSpy, "count", 1)
            compare(deleteSpy.signalArguments[0][0], call)
            compare(deleteSpy.signalArguments[0][1], "ok")
            compare(JSON.stringify(deleteSpy.signalArguments[0][2]), JSON.stringify([e3, e1]), "in the order asked, the absent one left out")
            compare(JSON.stringify(Object.keys(GameData.mockEntries())), JSON.stringify([e2]))
        }

        function test_each_call_gets_its_own_number() {
            const a = GameData.deleteEntries([e1])
            const b = GameData.deleteEntries([e2])
            const c = GameData.countEntries({})
            verify(a !== b && b !== c && a !== c)
            tryCompare(deleteSpy, "count", 2)
            tryCompare(countSpy, "count", 1)
            compare(countSpy.signalArguments[0][0], c)
        }

        function test_delete_without_ids_is_invalid_argument() {
            GameData.deleteEntries([])
            tryCompare(deleteSpy, "count", 1)
            compare(deleteSpy.signalArguments[0][1], "invalid-argument")
            compare(Object.keys(GameData.mockEntries()).length, 3)
        }

        function test_count_takes_the_entries_and_their_bytes() {
            GameData.countEntries({ ids: [e1, e2] })
            tryCompare(countSpy, "count", 1)
            compare(countSpy.signalArguments[0][1], "ok")
            compare(countSpy.signalArguments[0][2], 2)
            compare(countSpy.signalArguments[0][3], 704 * mib)
        }

        function test_count_of_an_empty_filter_is_the_whole_collection() {
            GameData.countEntries({})
            tryCompare(countSpy, "count", 1)
            compare(countSpy.signalArguments[0][2], 3)
        }

        function test_count_refuses_an_unknown_filter_key() {
            GameData.countEntries({ ids: [e1], colour: "red" })   // a good key does not excuse an unknown one
            tryCompare(countSpy, "count", 1)
            compare(countSpy.signalArguments[0][1], "invalid-argument")
            compare(countSpy.signalArguments[0][2], 0)
        }

        function test_a_fault_answers_without_changing_anything() {
            GameData.mockFault("busy")
            GameData.deleteEntries([e1])
            GameData.countEntries({})
            tryCompare(deleteSpy, "count", 1)
            tryCompare(countSpy, "count", 1)
            compare(deleteSpy.signalArguments[0][1], "busy")
            compare(deleteSpy.signalArguments[0][2].length, 0)
            compare(countSpy.signalArguments[0][1], "busy")
            compare(Object.keys(GameData.mockEntries()).length, 3)
            GameData.mockFault("")
            GameData.deleteEntries([e1])
            tryCompare(deleteSpy, "count", 2)
            compare(deleteSpy.signalArguments[1][1], "ok")
        }
    }
}
