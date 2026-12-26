import QtQuick
import QtTest
import RuyaShell

// RUY-1724 and RUY-1737: the GameData facade (org.ruyaos.GameData1 Delete, CountEntries, ListEntries
// and ManageSystems) against the mock backend: the answer repeats the call's number, ids no entry
// has are left out, statuses as the XML, a fault (busy, failed) answers without changing anything,
// and the cards' reads: a page of a system's entries, the entries of a hash, the counts.
Item {
    id: host
    width: 320
    height: 240

    SignalSpy { id: deleteSpy; target: GameData; signalName: "deleteFinished" }
    SignalSpy { id: countSpy; target: GameData; signalName: "countFinished" }
    SignalSpy { id: listSpy; target: GameData; signalName: "entriesFinished" }
    SignalSpy { id: systemsSpy; target: GameData; signalName: "systemCountsFinished" }
    SignalSpy { id: changedSpy; target: GameData; signalName: "locationsChanged" }
    SignalSpy { id: entriesSpy; target: GameData; signalName: "entriesChanged" }

    TestCase {
        id: tc
        name: "GameData"
        when: windowShown

        readonly property string e1: "00000000000000000000000000000001"
        readonly property string e2: "00000000000000000000000000000002"
        readonly property string e3: "00000000000000000000000000000003"
        readonly property double mib: 1024 * 1024
        property int total: 0   // the entries of the default collection

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            GameData.mockReset()
            total = Object.keys(GameData.mockEntries()).length
            deleteSpy.clear()
            countSpy.clear()
            listSpy.clear()
            systemsSpy.clear()
            tryVerify(() => GameData.mockPendingReplies() === 0)
            changedSpy.clear()
        }

        // GameData.<method>(args...) and its own answer: [status, value].
        function ask(method, ...args) {
            let reply = null
            let call = -1
            const done = (n, ...answer) => { if (n === call) reply = answer }
            const answered = { listLocations: "locationsFinished", listManagedEntries: "entriesFinished" }[method] ?? method + "Finished"
            GameData[answered].connect(done)
            call = GameData[method](...args)
            tryVerify(() => reply !== null, 2000, method + " answered")
            GameData[answered].disconnect(done)
            return reply
        }

        // The entries of the last list answer, by id.
        function listed(index) {
            return listSpy.signalArguments[index][2]
        }

        function listAll(filter) {
            const before = listSpy.count
            GameData.listEntries(filter, 0, 500)
            tryCompare(listSpy, "count", before + 1)
            compare(listSpy.signalArguments[before][1], "ok")
            return listed(before)
        }

        // The filter on the wire (DBusGameDataBackend): ids and sha1s as `as`, never the `av` of a
        // QML array. A C++ check in tst_main.cpp, since QtDBus runs only on Linux.
        function test_the_count_filter_goes_out_as_the_service_reads_it() {
            compare(gameDataFilterCheck, "")
        }

        // RUY-1907: the manager's list (ManageList) holds the entries that need a system, with system ""; the plain list and
        // the count never do (ADR-048 A11.6).
        function test_the_managed_list_holds_the_entries_that_need_a_system() {
            const ids = ["f0000000000000000000000000000001", "f0000000000000000000000000000002"]
            GameData.mockAddNeedsSystem(ids)
            compare(listAll({ ids: ids }).length, 0, "the plain list holds none")
            GameData.countEntries({ ids: ids })
            tryCompare(countSpy, "count", 1)
            compare(countSpy.signalArguments[0][2], 0, "nor does the count")
            const before = listSpy.count
            GameData.listManagedEntries({ ids: ids }, 0, 500)
            tryCompare(listSpy, "count", before + 1)
            compare(listSpy.signalArguments[before][1], "ok")
            const found = listed(before)
            compare(found.map(e => e.id).sort(), ids)
            verify(found.every(e => e.system === ""), "each says it needs a system")
            compare(listAll({}).length, total, "the plain list of the collection is as before")
        }

        // The Entry record as the cards read it (size of every member, the sha1, the defaults).
        function test_an_entry_record_is_shaped_for_the_cards() {
            compare(gameDataEntryCheck, "")
        }

        function test_delete_answers_the_call_with_the_ids_it_removed() {
            const absent = "ffffffffffffffffffffffffffffffff"
            const call = GameData.deleteEntries([e3, absent, e1])
            tryCompare(deleteSpy, "count", 1)
            compare(deleteSpy.signalArguments[0][0], call)
            compare(deleteSpy.signalArguments[0][1], "ok")
            compare(JSON.stringify(deleteSpy.signalArguments[0][2]), JSON.stringify([e3, e1]), "in the order asked, the absent one left out")
            const left = Object.keys(GameData.mockEntries())
            compare(left.length, total - 2)
            verify(left.indexOf(e2) >= 0 && left.indexOf(e1) < 0 && left.indexOf(e3) < 0)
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
            compare(Object.keys(GameData.mockEntries()).length, total)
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
            compare(countSpy.signalArguments[0][2], total)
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
            compare(Object.keys(GameData.mockEntries()).length, total)
            GameData.mockFault("")
            GameData.deleteEntries([e1])
            tryCompare(deleteSpy, "count", 2)
            compare(deleteSpy.signalArguments[1][1], "ok")
        }

        // The mock collection the cards are built against: at least 40 entries, a 3-disc set, an
        // incomplete set and an unidentified file, in the service's order (system, title, id).
        function test_the_mock_collection_has_the_sets_and_the_odd_files() {
            verify(total >= 40)
            const all = listAll({})
            compare(all.length, total)
            const set = all.filter(e => e.discs === 3 && e.available)
            compare(set.length, 1)
            verify(set[0].size > 1900 * mib, "a set's size is every disc")
            const incomplete = all.filter(e => !e.available)
            compare(incomplete.length, 1)
            compare(incomplete[0].discs, 3)
            compare(incomplete[0].missing.length, 1)
            const unidentified = all.filter(e => !e.identified)
            compare(unidentified.length, 1)
            compare(unidentified[0].region, "")
            for (let i = 1; i < all.length; ++i) {
                const a = all[i - 1], b = all[i]
                verify(a.system < b.system || (a.system === b.system && (a.title < b.title || (a.title === b.title && a.id < b.id))),
                       "ordered by system, title, id")
            }
        }

        function test_listing_a_system_takes_its_entries_in_pages() {
            const psx = listAll({ system: "psx" })
            verify(psx.length >= 8)
            for (const e of psx)
                compare(e.system, "psx")
            const call = GameData.listEntries({ system: "psx" }, 2, 3)
            tryCompare(listSpy, "count", 2)
            compare(listSpy.signalArguments[1][0], call)
            compare(JSON.stringify(listed(1).map(e => e.id)), JSON.stringify(psx.slice(2, 5).map(e => e.id)))
            GameData.listEntries({ system: "psx" }, 1000, 3)   // past the end: ok and empty
            tryCompare(listSpy, "count", 3)
            compare(listSpy.signalArguments[2][1], "ok")
            compare(listed(2).length, 0)
            GameData.listEntries({}, 0, 1000)                  // the service caps a page at 500
            tryCompare(listSpy, "count", 4)
            compare(listed(3).length, total)
        }

        function test_the_entries_of_a_hash_are_none_one_or_several() {
            const all = listAll({ system: "snes" })
            const one = all[0].sha1
            const two = all[1].sha1
            compare(listAll({ system: "snes", sha1s: [one] }).length, 1)
            compare(listAll({ system: "snes", sha1s: [one] })[0].id, all[0].id)
            compare(listAll({ system: "snes", sha1s: [one, two] }).length, 2)
            compare(listAll({ system: "snes", sha1s: ["0123456789012345678901234567890123456789"] }).length, 0)
            // The system holds: the sha1 of another system's entry matches nothing here.
            const other = listAll({ system: "n64" })[0]
            compare(listAll({ system: "snes", sha1s: [other.sha1] }).length, 0)
        }

        function test_the_primary_sha1_of_a_set_is_a_disc_not_the_playlist() {
            const set = listAll({ system: "psx" }).filter(e => e.discs === 3 && e.available)[0]
            compare(listAll({ sha1s: [set.sha1] }).length, 1)
        }

        function test_a_list_filter_with_a_bad_key_or_value_is_invalid_argument() {
            const bad = [{ colour: "red" }, { system: "NES" }, { system: "all" }, { system: 7 },
                         { sha1s: ["abc"] }, { sha1s: "x" }, { ids: ["z" + e1.slice(1)] }]
            for (const filter of bad) {
                const before = listSpy.count
                GameData.listEntries(filter, 0, 10)
                tryCompare(listSpy, "count", before + 1)
                compare(listSpy.signalArguments[before][1], "invalid-argument", JSON.stringify(filter))
                compare(listed(before).length, 0)
            }
        }

        function test_counting_a_system_and_the_hash_entries() {
            const psx = listAll({ system: "psx" })
            GameData.countEntries({ system: "psx" })
            tryCompare(countSpy, "count", 1)
            compare(countSpy.signalArguments[0][1], "ok")
            compare(countSpy.signalArguments[0][2], psx.length)
            compare(countSpy.signalArguments[0][3], psx.reduce((sum, e) => sum + e.size, 0))
            GameData.countEntries({ system: "psx", sha1s: [psx[0].sha1] })
            tryCompare(countSpy, "count", 2)
            compare(countSpy.signalArguments[1][2], 1)
            compare(countSpy.signalArguments[1][3], psx[0].size)
            GameData.countEntries({ ids: [] })   // takes nothing: ok with 0 and 0
            tryCompare(countSpy, "count", 3)
            compare(countSpy.signalArguments[2][1], "ok")
            compare(countSpy.signalArguments[2][2], 0)
        }

        // One call gives every system with its counts: the card's systems line.
        function test_the_systems_come_in_one_call_with_their_counts() {
            const call = GameData.systemCounts()
            tryCompare(systemsSpy, "count", 1)
            compare(systemsSpy.signalArguments[0][0], call)
            compare(systemsSpy.signalArguments[0][1], "ok")
            const systems = systemsSpy.signalArguments[0][2]
            verify(systems.length >= 5)
            let entries = 0
            for (const s of systems) {
                verify(s.id.length > 0 && s.name.length > 0)
                entries += s.entries
            }
            compare(entries, total)
            const psx = systems.filter(s => s.id === "psx")[0]
            compare(psx.entries, listAll({ system: "psx" }).length)
            verify(systems.some(s => s.entries === 0), "a system without games is listed too")
            compare(GameData.mockCalls().filter(c => c.op === "systems").length, 1, "one call, not one per system")
        }

        // Import's arguments on the wire (RUY-1492): `systems` as `as` with "" kept, never without
        // `scan`, never `location`. A C++ check in tst_main.cpp, since QtDBus runs only on Linux.
        function test_the_import_arguments_go_out_as_the_service_reads_them() {
            compare(gameDataImportCheck, "")
        }

        function test_a_fault_answers_a_list_and_the_systems_too() {
            GameData.mockFault("failed")
            GameData.listEntries({ system: "psx" }, 0, 10)
            GameData.systemCounts()
            tryCompare(listSpy, "count", 1)
            tryCompare(systemsSpy, "count", 1)
            compare(listSpy.signalArguments[0][1], "failed")
            compare(listed(0).length, 0)
            compare(systemsSpy.signalArguments[0][1], "failed")
            compare(systemsSpy.signalArguments[0][2].length, 0)
        }

        // RUY-2235 (ADR-048 A42.1): a drive becomes a location of the collection, is asked again, leaves, comes back and is
        // forgotten while it is away. Each change says locationsChanged once.
        function test_a_drive_becomes_a_location_and_is_forgotten() {
            signIn("p1", "1234")
            GameData.mockSetDrives({ "vol-a": "free", "vol-b": "twin" })
            const states = () => ask("locationDrives")[1].map(d => [d.volume, d.location, d.state].join(" "))
            compare(states(), ["vol-a  free", "vol-b  twin"])
            const [status, location] = ask("addLocation", "vol-a")
            compare(status, "ok")
            verify(/^[0-9a-f]{32}$/.test(location))
            tryCompare(changedSpy, "count", 1)
            compare(states()[0], "vol-a " + location + " added")
            compare(ask("addLocation", "vol-a"), ["ok", location, ""], "again: the same location, nothing to check")
            const added = GameData.mockCalls().filter(c => c.op === "addLocation")
            compare([added[0].volume, added[0].owner], ["vol-a", "p1"], "for the active profile")

            const drive = () => ask("listLocations")[1].filter(l => l.kind === "drive")
            compare(drive().map(l => [l.id, l.present, l.read_only]), [[location, true, false]])
            GameData.mockSetDrives({})
            tryCompare(changedSpy, "count", 2)
            compare(drive()[0].present, false)
            compare(states(), [], "a drive that is away is no row")
            compare(ask("removeLocation", location)[0], "ok")
            tryCompare(changedSpy, "count", 3)
            compare(drive(), [])
            compare(ask("removeLocation", location)[0], "not-found")
            compare(ask("removeLocation", "internal")[0], "invalid-argument")
        }

        // RUY-2296: what counts the games of a drive hears that they changed (EntriesChanged): a drive that leaves takes its
        // games along, and one that is added has them found again by its check.
        function test_the_entries_change_with_a_drive_and_with_its_check() {
            const location = drive()
            entriesSpy.clear()
            compare(ask("removeLocation", location)[0], "ok")
            tryCompare(entriesSpy, "count", 1)
            GameData.mockSetDriveFacts("vol-a", { name: "SANDISK", entries: 7, bytes: 5 })
            GameData.mockSetCheck({ added: 2, duplicates: 1, problems: [{ file: "a", member: "", reason: "", code: "unreadable" },
                                                                       { file: "b", member: "", reason: "", code: "duplicate" }] })
            const [status, again, job] = ask("addLocation", "vol-a")
            compare(status, "ok")
            verify(job !== "", "the check that was asked for")
            tryVerify(() => GameData.job(job).state === "finished", 2000)
            const ended = GameData.job(job)
            compare([ended.kind, ended.added, ended.duplicates, ended.problems], ["rom-check", 2, 1, 1])
            compare(ask("jobProblems", job)[1].map(p => p.code), ["unreadable", "duplicate"])
            const there = held(again)
            compare([there.name, there.entries, there.bytes], ["SANDISK", 7, 5])
        }

        // ---- moving games between the locations (RUY-2277, ADR-048 A42.8) ------------------------------------------------

        // A drive's location, and the move `filter` to `location` as its job, held at its start.
        function drive() {
            signIn("p1", "1234")
            GameData.mockSetDrives({ "vol-a": "free" })
            return ask("addLocation", "vol-a")[1]
        }
        function moves(filter, location) {
            GameData.mockHoldJob(true)
            const [status, id] = ask("move", filter, location)
            compare(status, "ok")
            verify(id !== "")
            tryVerify(() => GameData.job(id).state === "running", 2000)
            return id
        }
        function step(times) {
            for (let i = 0; i < times; ++i)
                GameData.mockStepJob()
        }
        function held(location) {
            return ask("listLocations")[1].find(l => l.id === location)
        }

        function test_a_move_is_a_job_that_brings_games_to_the_drive_and_back() {
            const there = drive()
            const filter = { ids: [e1, e2, e3] }
            const bytes = (4 + 700 + 32) * 1024 * 1024
            const id = moves(filter, there)
            const call = GameData.mockCalls().find(c => c.op === "move")
            compare([call.filter.ids.length, call.location, call.owner], [3, there, "p1"], "for the active profile")
            let job = GameData.job(id)
            compare([job.kind, job.title, job.from, job.location, job.phase, job.mine, job.bytesTotal, job.moved],
                    ["rom-move", "Mock drive", "internal", there, "copy", true, bytes, 0])
            compare(ask("move", filter, "internal")[0], "busy", "one job at a time")
            step(2)
            compare(held(there).entries, 2, "the first batch is there while the rest is copied")
            compare([GameData.job(id).state, GameData.job(id).moved], ["running", 0], "the counts come with the end")
            step(1)
            job = GameData.job(id)
            compare([job.state, job.status, job.moved, job.bytesMoved, job.problems, job.added], ["finished", "ok", 3, bytes, 0, 0])
            compare([held(there).entries, held(there).bytes, held("internal").entries], [3, bytes, total - 3])

            compare(ask("move", filter, there), ["ok", ""], "every game is there already: no job")
            const back = moves({ location: there }, "internal")
            compare([GameData.job(back).title, GameData.job(back).from, GameData.job(back).location], ["", there, "internal"])
            step(3)
            compare([GameData.job(back).moved, held(there).entries, held("internal").entries], [3, 0, total])
        }

        // RUY-2329: a location's drive has its size, also while it is away; the console has none. A move of games of two
        // places comes from no one of them.
        function test_a_drive_has_a_size_and_a_move_of_two_places_no_one_origin() {
            const there = drive()
            GameData.mockSetDriveFacts("vol-a", { size: 64e9 })
            GameData.mockSetDrives({})
            compare([held(there).present, held(there).size, held("internal").size], [false, 64e9, 0])
            GameData.mockSetDrives({ "vol-a": "free", "vol-b": "free" })
            moves({ ids: [e1] }, there)
            step(3)
            const other = ask("addLocation", "vol-b")[1]
            compare(GameData.job(moves({ ids: [e1, e2] }, other)).from, "")
        }

        // Something else fills the target while it runs: each game that does not fit stays, with its name; the smaller ones go.
        function test_a_move_leaves_the_games_that_do_not_fit() {
            const there = drive()
            moves({ ids: [e1, e2, e3] }, there)
            step(3)
            GameData.mockFillDuringMove(100 * 1024 * 1024)
            const id = moves({ ids: [e1, e2, e3] }, "internal")
            step(3)
            compare([GameData.job(id).status, GameData.job(id).moved, GameData.job(id).problems], ["ok", 2, 1])
            const problems = ask("jobProblems", id)[1]
            compare(problems.map(p => [p.file, p.member, p.reason, p.code].join("|")), ["mock-racer.iso||no-space|no-space"])
            compare(held(there).entries, 1)
        }

        // The drive leaves, the player stops it, the service starts again: what is moved by then stays moved, and is counted.
        function test_a_move_that_does_not_come_to_its_end_data() {
            return [{ tag: "drive-gone", status: "failed", reason: "drive-gone" },
                    { tag: "cancelled", status: "cancelled", reason: "" },
                    { tag: "interrupted", status: "failed", reason: "interrupted" }]
        }
        function test_a_move_that_does_not_come_to_its_end(data) {
            const there = drive()
            const id = moves({ ids: [e1, e2, e3] }, there)
            step(2)
            if (data.tag === "drive-gone") {
                GameData.mockSetDrives({})
                step(1)
            } else if (data.tag === "cancelled") {
                compare(ask("cancelJob", id)[0], "ok")
            } else {
                GameData.mockRestart()
            }
            tryVerify(() => GameData.known && GameData.job(id).state === "finished", 2000)
            const job = GameData.job(id)
            compare([job.kind, job.from, job.location, job.status, job.reason, job.moved],
                    ["rom-move", "internal", there, data.status, data.reason, 2])
            verify(job.bytesMoved > 0 && job.bytesMoved < job.bytesTotal)
            compare([held(there).entries, held("internal").entries], [2, total - 2], "no game is lost")
            step(1)
            compare(held(there).entries, 2, "nothing goes on")
        }

        // The games of a location that was removed stay on its drive: adding the drive again answers with the location and
        // the job that brings them back, under their ids (RUY-2289, ADR-048 A42.11).
        function checks() {
            const there = drive()
            moves({ ids: [e1, e2, e3] }, there)
            step(3)
            compare(ask("removeLocation", there)[0], "ok")
            compare(held("internal").entries, total - 3, "its games left the list")
            const [status, location, id] = ask("addLocation", "vol-a")
            compare(status, "ok")
            verify(id !== "")
            tryVerify(() => GameData.job(id).state === "running", 2000)
            return [location, id]
        }
        function test_a_drive_that_is_added_again_brings_its_games_back() {
            const [location, id] = checks()
            const bytes = (4 + 700 + 32) * 1024 * 1024
            let job = GameData.job(id)
            compare([job.kind, job.title, job.from, job.location, job.phase, job.mine, job.bytesTotal, job.added],
                    ["rom-check", "Mock drive", "", location, "scan", true, bytes, 0])
            compare(held(location).entries, 0, "the location is there first")
            compare(ask("addLocation", "vol-a")[0], "busy", "one job at a time")
            step(1)
            job = GameData.job(id)
            compare([held(location).entries, job.phase, job.rateBps > 0], [2, "scan", true])
            step(1)
            job = GameData.job(id)
            compare([job.state, job.status, job.added, job.bytesAdded, job.moved], ["finished", "ok", 3, bytes, 0])
            compare([held(location).entries, held(location).bytes], [3, bytes])
            const ids = ask("listManagedEntries", { location: location }, 0, 500)[1].map(e => e.id)
            compare(ids.sort(), [e1, e2, e3].sort(), "under their own ids")
            compare(ask("addLocation", "vol-a"), ["ok", location, ""], "nothing is left to check")
        }

        // What was added when a check ends early stays, and adding the drive again goes on with the rest.
        function test_a_check_that_was_cut_short_goes_on_data() {
            return [{ tag: "drive-gone", status: "failed", reason: "drive-gone" },
                    { tag: "cancelled", status: "cancelled", reason: "" },
                    { tag: "interrupted", status: "failed", reason: "interrupted" }]
        }
        function test_a_check_that_was_cut_short_goes_on(data) {
            const [location, id] = checks()
            step(1)
            if (data.tag === "drive-gone") {
                GameData.mockSetDrives({})
                step(1)
                GameData.mockSetDrives({ "vol-a": "free" })
            } else if (data.tag === "cancelled") {
                compare(ask("cancelJob", id)[0], "ok")
            } else {
                GameData.mockRestart()
            }
            tryVerify(() => GameData.known && GameData.job(id).state === "finished", 2000)
            const job = GameData.job(id)
            compare([job.status, job.reason, job.added, job.moved], [data.status, data.reason, 2, 0])
            compare(held(location).entries, 2)
            const again = ask("addLocation", "vol-a")
            compare(again.slice(0, 2), ["ok", location])
            tryVerify(() => GameData.job(again[2]).state === "running", 2000)
            step(2)
            compare([GameData.job(again[2]).added, held(location).entries], [1, 3], "the rest alone")
        }

        function test_what_a_move_refuses() {
            const there = drive()
            const absent = "0".repeat(31) + "9"
            compare(ask("move", {}, "elsewhere"), ["invalid-argument", ""])
            compare(ask("move", { colour: "red" }, there), ["invalid-argument", ""])
            compare(ask("move", {}, absent), ["not-found", ""])
            GameData.mockSetDrives({ "vol-a": "read-only" })
            compare(ask("move", {}, there), ["read-only", ""])
            GameData.mockSetDrives({})
            compare(ask("move", {}, there), ["unavailable", ""])
            GameData.mockSetDrives({ "vol-a": "free" })
            compare(ask("move", { ids: [absent] }, there), ["ok", ""], "no such game: no job")
            // All or nothing (RUY-2307): no room for all of them, or one that is open.
            GameData.mockSetDriveFacts("vol-a", { free: 100 * 1024 * 1024 })
            compare(ask("move", { ids: [e1, e2] }, there), ["no-space", ""])
            GameData.mockSetOpen([e1])
            compare(ask("move", { ids: [e1, e2] }, there), ["in-use", ""], "an open game is said before the room")
            compare(GameData.jobs.length, 0)
            // The open one can't go for another reason too, its drive: all or nothing all the same.
            GameData.mockSetDrives({ "vol-a": "free", "vol-b": "free" })
            const other = ask("addLocation", "vol-b")[1]
            GameData.mockSetOpen([])
            GameData.mockSetDriveFacts("vol-a", {})
            const job = ask("move", { ids: [e1] }, there)[1]
            tryVerify(() => GameData.job(job).state === "finished")
            GameData.mockSetDrives({ "vol-b": "free" })
            GameData.mockSetOpen([e1])
            compare(ask("move", { ids: [e1, e2] }, other), ["in-use", ""], "it is away")
            compare(ask("move", { ids: [e1] }, other), ["unavailable", ""], "none can go")
            compare(GameData.jobs.length, 1, "the one move that went")
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            compare(ask("move", {}, there), ["not-allowed", ""])
        }

        // RUY-2290: CountMove's values as the card reads them: what would go, from where, and what stays on a drive that is away or
        // read-only. A call of its own changes nothing.
        function test_what_a_move_would_move() {
            const there = drive()
            const MiB = 1024 * 1024
            const count = (filter, location) => ask("countMove", filter, location)
            let [status, c] = count({ ids: [e1, e2, e3] }, there)
            compare([status, c.entries, c.bytes, c.away, c.readonly, c.from], ["ok", 3, 736 * MiB, 0, 0, "internal"])
            verify(c.need > c.bytes, "the room is more than the files' bytes")
            const none = { entries: 0, bytes: 0, need: 0, away: 0, readonly: 0, from: "" }
            for (const [filter, location, word] of [[{}, "elsewhere", "invalid-argument"], [{ colour: "red" }, there, "invalid-argument"],
                                                    [{}, "0".repeat(31) + "9", "not-found"]])
                compare(count(filter, location), [word, none])
            compare(GameData.jobs.length, 0)

            moves({ ids: [e1, e2] }, there)
            step(3)
            compare(count({ ids: [e1, e2, e3] }, there)[1].entries, 1, "what is there already is in no number")
            c = count({ ids: [e1, e2, e3] }, "internal")[1]
            compare([c.entries, c.from], [2, there])
            GameData.mockSetDrives({ "vol-a": "free", "vol-b": "free" })
            const other = ask("addLocation", "vol-b")[1]
            c = count({ ids: [e1, e3] }, other)[1]
            compare([c.entries, c.from], [2, ""], "from several places")
            GameData.mockSetDrives({ "vol-a": "read-only", "vol-b": "free" })
            c = count({ ids: [e1, e2, e3] }, other)[1]
            compare([c.entries, c.readonly, c.away, c.from], [1, 2, 0, "internal"])
            compare(count({}, there), ["read-only", none])
            GameData.mockSetDrives({ "vol-b": "free" })
            c = count({ ids: [e1, e2] }, other)[1]
            compare([c.entries, c.readonly, c.away, c.from], [0, 0, 2, ""])
            compare(ask("move", { ids: [e1, e2] }, other), ["unavailable", ""], "none can go now")
        }

        // What AddLocation refuses comes as the service's word, with no location and nothing changed.
        function test_a_drive_that_cannot_be_a_location_data() {
            return ["read-only", "unsupported", "twin", "no-space", "failed"].map(word => ({ tag: word }))
        }
        function test_a_drive_that_cannot_be_a_location(data) {
            signIn("p1", "1234")
            GameData.mockSetDrives({ "vol-a": data.tag })
            compare(ask("addLocation", "vol-a"), [data.tag, "", ""])
            compare(ask("addLocation", "vol-gone"), ["not-found", "", ""])
            compare(ask("listLocations")[1].length, 1)
            compare(changedSpy.count, 0)
        }

        function test_a_location_needs_a_player_and_a_restart_reads_them_again() {
            GameData.mockSetDrives({ "vol-a": "free" })
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            compare(ask("addLocation", "vol-a"), ["not-allowed", "", ""])
            compare(changedSpy.count, 0)
            GameData.mockRestart()
            tryCompare(changedSpy, "count", 1, 2000, "a new GameData1 may have other locations")
        }

        function signIn(id, pin) {
            if (Profiles.activeProfile === id)
                return
            tryVerify(() => Profiles.profiles.length > 0)
            Profiles.switchTo(id, pin)
            tryCompare(Profiles, "activeProfile", id)
        }
    }
}
