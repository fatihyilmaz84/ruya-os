import QtQuick
import QtTest
import RuyaKit
import RuyaPlatform
import RomManager

// The files that need a system (RUY-1872, RUY-2086; 04 §5.6), on the mock backends: RomFiling (SetSystem in calls of 500).
Item {
    id: host
    width: 1920
    height: 1080

    Component { id: filingComponent; RomFiling {} }

    SignalSpy { id: setSpy; target: RomsManage; signalName: "setSystemFinished" }

    TestCase {
        id: testCase
        name: "RomManagerNeeds"
        when: windowShown

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            hooks.setLanguage("en")
            Lifecycle.mockReset()
            RomsManage.mockReset()
            setSpy.clear()
        }

        function idOf(i) {
            return "e" + String(i).padStart(31, "0")
        }

        // `n` files without a system, "File 0001.bin" of i KB each, each with its own sha1; all other entries are gone.
        function putFiles(n) {
            RomsManage.mockClear()
            const files = Array.from({ length: n }, (_, i) => {
                const name = "File " + String(i + 1).padStart(4, "0") + ".bin"
                return { id: idOf(i), system: "", title: name, identified: false, size: (i + 1) * 1000,
                         members: [{ name: name, size: (i + 1) * 1000, hashes: { sha1: String(i).padStart(40, "a") } }] }
            })
            RomsManage.mockPut(files)
            return files.map(f => f.id)
        }

        // More than 500: calls of 500, one after another, and what each could not file, of every call.
        function test_filing_asks_in_calls_of_500() {
            const ids = putFiles(1001)
            RomsManage.mockKeep([ids[3], ids[1000]])
            const filing = createTemporaryObject(filingComponent, host)
            const done = createTemporaryObject(spyComponent, host, { target: filing, signalName: "finished" })
            filing.begin(ids, "psx")
            verify(filing.open)
            tryCompare(done, "count", 1)
            compare(done.signalArguments[0][0], "ok")
            compare(setSpy.count, 3)
            compare([filing.filed, filing.waiting.length, filing.open], [999, 0, false])
            compare(filing.kept, [{ id: ids[3], reason: "failed" }, { id: ids[1000], reason: "failed" }])
        }

        // A refusal ends it: the calls before it hold, the rest is still waiting.
        function test_filing_stops_at_the_first_refusal() {
            const ids = putFiles(1001)
            const filing = createTemporaryObject(filingComponent, host)
            const done = createTemporaryObject(spyComponent, host, { target: filing, signalName: "finished" })
            RomsManage.mockHold("SetSystem", true)
            filing.begin(ids, "psx")
            RomsManage.mockFail("SetSystem", "busy")
            RomsManage.mockHold("SetSystem", false)
            tryCompare(done, "count", 1)
            compare(done.signalArguments[0][0], "busy")
            compare(setSpy.count, 2)
            compare(filing.filed, 500)
            compare(filing.waiting, ids.slice(500))
        }
    }

    Component { id: spyComponent; SignalSpy {} }
}
