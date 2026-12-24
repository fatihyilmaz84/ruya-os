import QtQuick
import QtTest
import RuyaShell

// RUY-1492 (ADR-048 A16): the import sheet's client against the mock GameData1. ImportSession: each
// drive the mock can stand for (no games, unreadable, an incomplete set, duplicates only, the
// entries that need a system, not enough space) reaches its state with its numbers; ScanFinished
// before the Scan reply, a running scan that waits, another scan's signal ignored, an unplug while
// scanning and after; Import's answers and the gate on its owner. GameData's job book: the
// snapshot, a JobChanged that overtakes the Import reply or a ListJobs reply, `mine`, the final
// state, CancelJob, ImportAvailable. Round 2: a GameData1 restart (scan ended, jobs read again),
// a late Import answer after a new start, an empty selection never sent. RUY-1885: the scan's
// named problems, and a late ScanResult that keeps them to itself. Its own file: the session is a
// singleton.
Item {
    id: host
    width: 320
    height: 240

    SignalSpy { id: finishedSpy; target: ImportSession; signalName: "finished" }
    SignalSpy { id: locationsSpy; target: GameData; signalName: "locationsFinished" }
    SignalSpy { id: cancelSpy; target: GameData; signalName: "cancelJobFinished" }
    SignalSpy { id: problemsSpy; target: GameData; signalName: "jobProblemsFinished" }
    SignalSpy { id: importSpy; target: GameData; signalName: "importFinished" }

    // The order in which ScanFinished and the Scan reply reached the shell.
    property var events: []
    // ImportSession.job at the moment Import was answered.
    property var jobAtAnswer: ({})
    Connections {
        target: GameData
        function onScanFinished(scan) { host.events.push("finished " + scan) }
        function onPreviewScanFinished(call, status, scan) { host.events.push("reply " + scan) }
    }
    Connections {
        target: ImportSession
        function onFinished(status, job) { host.jobAtAnswer = ImportSession.job }
    }

    TestCase {
        id: tc
        name: "ImportSession"
        when: windowShown

        readonly property double mib: 1024 * 1024
        readonly property string drive: "vol-usb"

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            ImportSession.cancel()
            GameData.mockReset()
            Storage.mockReset()
            Profiles.resetMockForTests("seeded")
            tryVerify(() => Profiles.profiles.length === 3)
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            signIn("p1", "1234")
            tryVerify(() => GameData.mockPendingReplies() === 0)
            GameData.mockReset()   // the calls of the reset above are not this test's
            host.events = []
            host.jobAtAnswer = ({})
            finishedSpy.clear()
            locationsSpy.clear()
            cancelSpy.clear()
            problemsSpy.clear()
            importSpy.clear()
        }

        function signIn(id, pin) {
            Profiles.switchTo(id, pin)
            tryCompare(Profiles, "activeProfile", id)
        }

        function calls(op) {
            return GameData.mockCalls().filter(c => c.op === op)
        }

        function scanTo(state, volume) {
            ImportSession.start(volume || drive)
            tryCompare(ImportSession, "state", state)
            tryVerify(() => GameData.mockPendingReplies() === 0)
        }

        // The default drive: three groups (snes, psx with a 2-disc set, "" last), a duplicate, an
        // incomplete set; every group chosen, the sums of all of them, the free space read.
        function test_a_drive_with_games_is_ready_with_its_numbers() {
            scanTo("ready")
            compare(ImportSession.volume, drive)
            verify(ImportSession.scanId.startsWith("scan-"))
            compare(ImportSession.result.games, 6)
            compare(ImportSession.result.duplicates, 1)
            compare(ImportSession.result.not_games, 2)
            compare(ImportSession.systems.map(s => s.system), ["snes", "psx", ""])
            compare(ImportSession.systems[1].multi_disc, 1)
            compare(ImportSession.systems.map(s => s.unchecked), [0, 0, 1])
            compare(ImportSession.incomplete.length, 1)
            compare(ImportSession.incomplete[0].title, "Mock Chronicle")
            compare(ImportSession.incomplete[0].missing, ["Mock Chronicle (Disc 2).chd"])
            compare(ImportSession.selected, ["snes", "psx", ""])
            compare(ImportSession.toCopyGames, 6)
            compare(ImportSession.toCopyBytes, (12 + 1950 + 700) * mib)
            compare(ImportSession.free, 64 * 1024 * mib)
            verify(ImportSession.enoughSpace)
            // Cost of one open: Scan, ListLocations, one ScanResult.
            compare(GameData.mockCalls().map(c => c.op), ["scan", "locations", "scanResult"])
        }

        // A16 point 1: ScanFinished can come before the Scan reply (the mock sends it so), so the
        // session asks ScanResult once after an "ok" reply instead of waiting for a signal it missed.
        function test_scan_finished_before_the_reply_is_not_missed() {
            scanTo("ready")
            const id = ImportSession.scanId
            compare(host.events, ["finished " + id, "reply " + id])
            compare(calls("scanResult").length, 1)
            compare(calls("scanResult")[0].scan, id)
        }

        // A "running" answer waits for ScanFinished, then asks again.
        function test_a_running_scan_waits_for_its_end() {
            GameData.mockHoldScan(true)
            ImportSession.start(drive)
            tryVerify(() => calls("scanResult").length === 1)
            tryVerify(() => GameData.mockPendingReplies() === 0)
            compare(ImportSession.state, "scanning")
            compare(ImportSession.result, ({}))
            GameData.mockFinishScan()
            tryCompare(ImportSession, "state", "ready")
            compare(calls("scanResult").length, 2)
        }

        // Only the current scan's ScanFinished asks for a result.
        function test_another_scans_signal_is_ignored() {
            GameData.mockHoldScan(true)
            ImportSession.start(drive)
            tryVerify(() => calls("scanResult").length === 1)
            tryVerify(() => GameData.mockPendingReplies() === 0)
            GameData.mockSignalScanFinished("scan-999")
            compare(calls("scanResult").length, 1, "no result asked for another scan")
            compare(ImportSession.state, "scanning")
        }

        function test_no_games_is_empty() {
            GameData.mockSetScan({ systems: [], incomplete: [], result: { files: 5, not_games: 5 } })
            scanTo("empty")
            compare(ImportSession.result.not_games, 5)
            compare(ImportSession.systems.length, 0)
            compare(ImportSession.toCopyGames, 0)
            verify(!ImportSession.importNow("p1"), "nothing to import")
        }

        function test_only_duplicates_is_all_duplicates() {
            GameData.mockSetScan({ systems: [], result: { duplicates: 4, files: 4 } })
            scanTo("allDuplicates")
            compare(ImportSession.result.duplicates, 4)
            compare(ImportSession.result.games, 0)
        }

        function test_an_unreadable_drive_and_another_failure() {
            GameData.mockSetScan({ systems: [], result: { status: "failed", reason: "drive-unreadable" } })
            scanTo("unreadable")
            compare(ImportSession.reason, "drive-unreadable")
            GameData.mockSetScan({ systems: [], result: { status: "failed", reason: "bad-archive" } })
            scanTo("failed")
            compare(ImportSession.reason, "bad-archive")
        }

        // RUY-1904: the service serves no system, set or problem for a scan that did not end "ok" (the mock
        // did, from the spec); the default drive names two problems, so the sheet's shots show them.
        function test_a_scan_that_failed_serves_no_problem_and_the_default_has_two() {
            scanTo("ready")
            compare(ImportSession.result.problems, 2)
            compare(ImportSession.problems.length, 2)
            GameData.mockSetScan({ systems: [{ system: "snes", games: 1, multi_disc: 0, bytes: 4 * mib }],
                                   incomplete: [{ title: "Saga", missing: [] }],
                                   problems: [{ file: "x.zip", member: "", reason: "damaged", code: "bad-archive" }],
                                   result: { status: "failed", reason: "io-error" } })
            scanTo("failed")
            compare(ImportSession.systems.length, 0)
            compare(ImportSession.incomplete.length, 0)
            compare(ImportSession.problems.length, 0)
        }

        function test_an_incomplete_set_is_named() {
            GameData.mockSetScan({
                systems: [{ system: "snes", games: 1, multi_disc: 0, bytes: 4 * mib }],
                incomplete: [{ title: "Saga", missing: ["Saga (Disc 2).chd", "Saga (Disc 3).chd"] }],
                result: { incomplete: 1 }
            })
            scanTo("ready")
            compare(ImportSession.result.incomplete, 1)
            compare(ImportSession.incomplete[0].title, "Saga")
            compare(ImportSession.incomplete[0].missing, ["Saga (Disc 2).chd", "Saga (Disc 3).chd"])
            compare(ImportSession.toCopyBytes, 4 * mib)
        }

        // RUY-1885 (A16 point 12): the ScanProblem records as the service serves them, beside the full
        // count; none while the scan runs; a new start() forgets them.
        function test_the_problems_are_named() {
            const problems = [{ file: "zip/Locked.zip", member: "", reason: "unsupported", code: "unsupported-archive" },
                              { file: "zip/Set.zip", member: "inner.zip", reason: "unsupported", code: "nested-archive" }]
            GameData.mockSetScan({ systems: [{ system: "snes", games: 1, multi_disc: 0, bytes: 4 * mib }],
                                   problems: problems, result: { problems: 20 } })
            GameData.mockHoldScan(true)
            ImportSession.start(drive)
            tryVerify(() => calls("scanResult").length === 1)
            tryVerify(() => GameData.mockPendingReplies() === 0)
            compare(ImportSession.state, "scanning")
            compare(ImportSession.problems, [], "a running scan names no problem")
            GameData.mockFinishScan()
            tryCompare(ImportSession, "state", "ready")
            compare(ImportSession.result.problems, 20)
            compare(ImportSession.problems, problems)
            GameData.mockHoldScan(false)
            GameData.mockSetScan({ systems: [{ system: "snes", games: 1, multi_disc: 0, bytes: 4 * mib }] })
            ImportSession.start(drive)
            compare(ImportSession.problems, [], "a new scan starts with none")
            tryCompare(ImportSession, "state", "ready")
            compare(ImportSession.problems, [])
        }

        // RUY-1885: the ScanResult of a scan the session left (a new start() before its reply) is not
        // the new scan's: its problems never reach `problems`.
        function test_a_late_result_keeps_its_problems_to_itself() {
            const old = [{ file: "old.nes", member: "", reason: "bad-name", code: "bad-name" }]
            const now = [{ file: "cue/Saga.cue", member: "", reason: "bad-set", code: "set-empty" }]
            GameData.mockSetScan({ systems: [{ system: "snes", games: 1, multi_disc: 0, bytes: 4 * mib }],
                                   problems: old, result: { problems: 1 } })
            GameData.mockReplyDelay(50)
            ImportSession.start(drive)
            tryVerify(() => calls("scanResult").length === 1)
            verify(GameData.mockPendingReplies() > 0, "the first ScanResult is still on its way")
            GameData.mockSetScan({ systems: [{ system: "snes", games: 1, multi_disc: 0, bytes: 4 * mib }],
                                   problems: now, result: { problems: 1 } })
            // The new scan runs until released: every reply on its way arrives first, the late one too.
            GameData.mockHoldScan(true)
            ImportSession.start(drive)
            tryVerify(() => calls("scanResult").length === 2)
            tryVerify(() => GameData.mockPendingReplies() === 0)
            compare(ImportSession.state, "scanning")
            compare(ImportSession.problems, [], "the late result's problems are not the new scan's")
            GameData.mockFinishScan()
            tryCompare(ImportSession, "state", "ready")
            compare(ImportSession.problems, now)
        }

        // Only entries that need a system: the "" group is chosen and goes out as "" in `systems`.
        function test_needs_system_only_imports_the_empty_group() {
            GameData.mockSetScan({ systems: [{ system: "", games: 2, multi_disc: 0, bytes: 9 * mib }] })
            scanTo("ready")
            compare(ImportSession.selected, [""])
            compare(ImportSession.toCopyGames, 2)
            verify(ImportSession.importNow("p1"))
            tryCompare(finishedSpy, "count", 1)
            compare(finishedSpy.signalArguments[0][0], "ok")
            compare(calls("import")[0].args.systems, [""])
        }

        // RUY-2204: whether it fits goes by the rows' `room` (the duplicates are copied too), "to copy" by their games.
        function test_the_room_counts_the_games_already_there() {
            GameData.mockSetScan({ systems: [{ system: "snes", games: 1, multi_disc: 0, bytes: 4 * mib, duplicates: 9, room: 400 * mib },
                                             { system: "psx", games: 1, multi_disc: 0, bytes: 50 * mib }],
                                   result: { duplicates: 9 } })
            GameData.mockSetFree(449 * mib)
            scanTo("ready")
            tryCompare(ImportSession, "free", 449 * mib)
            compare(ImportSession.toCopyBytes, 54 * mib)
            compare(ImportSession.neededBytes, 450 * mib)
            compare(ImportSession.knownGames, 9)
            verify(!ImportSession.enoughSpace)
            ImportSession.toggle("psx")
            compare(ImportSession.neededBytes, 400 * mib)
            verify(ImportSession.enoughSpace)
            ImportSession.toggle("snes")
            compare(ImportSession.knownGames, 0)
        }

        // The chosen groups' sums, and enough space against `free` (ListLocations, net of the reserve).
        function test_the_chosen_groups_and_the_space_they_need() {
            GameData.mockSetFree(500 * mib)
            scanTo("ready")
            tryCompare(ImportSession, "free", 500 * mib)
            verify(!ImportSession.enoughSpace, "2.6 GiB do not fit in 500 MiB")
            ImportSession.toggle("psx")
            compare(ImportSession.selected, ["snes", ""])
            compare(ImportSession.toCopyGames, 4)
            compare(ImportSession.toCopyBytes, (12 + 700) * mib)
            verify(!ImportSession.enoughSpace)
            ImportSession.toggle("")
            compare(ImportSession.toCopyBytes, 12 * mib)
            verify(ImportSession.enoughSpace)
            ImportSession.toggle("psx")
            compare(ImportSession.selected, ["snes", "psx"], "the scan's order, not the clicks'")
            ImportSession.toggle("n64")
            compare(ImportSession.selected, ["snes", "psx"], "a group the scan has not is no choice")
            ImportSession.toggle("snes")
            ImportSession.toggle("psx")
            compare(ImportSession.selected, [])
            verify(!ImportSession.importNow("p1"), "no group chosen")
            compare(calls("import").length, 0)
        }

        // Unplugged while it scans: ScanFinished, then ScanResult not-found: "the drive was unplugged".
        function test_unplugged_while_scanning_is_gone() {
            GameData.mockHoldScan(true)
            ImportSession.start(drive)
            tryVerify(() => ImportSession.scanId !== "")
            GameData.mockUnplug(drive)
            tryCompare(ImportSession, "state", "gone")
            compare(ImportSession.scanId, "")
        }

        // A finished scan is dropped silently (no signal): Import answers not-found.
        function test_unplugged_after_the_scan_is_gone_at_import() {
            scanTo("ready")
            GameData.mockUnplug(drive)
            compare(ImportSession.state, "ready")
            verify(ImportSession.importNow("p1"))
            tryCompare(finishedSpy, "count", 1)
            compare(finishedSpy.signalArguments[0][0], "not-found")
            compare(finishedSpy.signalArguments[0][1], "")
            compare(ImportSession.state, "gone")
        }

        // A drive Storage still lists did not leave (RUY-2203): a Scan of it that is not-found is a drive the service
        // refuses; a scan the service no longer holds (ScanResult, Import) is a failure to try again. Then the drive goes.
        function test_a_listed_drive_is_never_gone_data() {
            return [{ tag: "Scan", at: "scan", state: "unreadable" }, { tag: "ScanResult", at: "result", state: "failed" },
                    { tag: "Import", at: "import", state: "failed" },
                    { tag: "a cancelled scan", at: "cancelled", state: "failed", reason: "cancelled" }]
        }
        function test_a_listed_drive_is_never_gone(data) {
            Storage.mockPlugStick()
            tryVerify(() => Storage.volumes.some(v => v.id === "vol-stick" && v.mounted))
            if (data.at === "scan") {
                GameData.mockUnplug("vol-stick")
                ImportSession.start("vol-stick")
            } else if (data.at === "result") {
                GameData.mockHoldScan(true)
                ImportSession.start("vol-stick")
                tryVerify(() => ImportSession.scanId !== "" && GameData.mockPendingReplies() === 0)
                GameData.mockUnplug("vol-stick")
            } else if (data.at === "cancelled") {
                GameData.mockSetScan({ systems: [], result: { status: "cancelled" } })
                ImportSession.start("vol-stick")
            } else {
                scanTo("ready", "vol-stick")
                GameData.mockUnplug("vol-stick")
                verify(ImportSession.importNow("p1"))
            }
            tryCompare(ImportSession, "state", data.state)
            compare(ImportSession.reason, data.reason ?? "not-found")
            Storage.eject("vol-stick")
            tryCompare(ImportSession, "state", "gone")
            compare(ImportSession.reason, "")
        }

        // The session follows Storage too: a volume it saw that leaves is gone at once.
        function test_a_volume_storage_drops_is_gone() {
            Storage.mockPlugStick()
            tryVerify(() => Storage.volumes.some(v => v.id === "vol-stick" && v.mounted))
            scanTo("ready", "vol-stick")
            Storage.eject("vol-stick")
            tryCompare(ImportSession, "state", "gone")
        }

        // Import: the scan and the chosen groups (as `as`), the owner; the scan is consumed.
        function test_import_starts_a_job_and_consumes_the_scan() {
            scanTo("ready")
            const scan = ImportSession.scanId
            ImportSession.toggle("psx")
            verify(ImportSession.importNow("p1"))
            verify(!ImportSession.importNow("p1"), "one Import at a time")
            tryCompare(finishedSpy, "count", 1)
            compare(finishedSpy.signalArguments[0][0], "ok")
            const job = finishedSpy.signalArguments[0][1]
            verify(job.startsWith("job-"))
            const sent = calls("import")
            compare(sent.length, 1)
            compare(sent[0].volume, drive)
            compare(sent[0].owner, "p1")
            compare(sent[0].args.scan, scan)
            compare(sent[0].args.systems, ["snes", ""])
            compare(Object.keys(sent[0].args).sort(), ["scan", "systems"])
            compare(ImportSession.state, "idle")
            compare(ImportSession.scanId, "")
            verify(!ImportSession.importNow("p1"), "a retry needs a new scan")
            tryVerify(() => ImportSession.job.state === "finished")
            compare(ImportSession.job.id, job)
            compare(ImportSession.job.service, "gamedata")
            compare(ImportSession.job.status, "ok")
            compare(ImportSession.job.percent, 100)
            compare(ImportSession.job.bytesTotal, (12 + 700) * mib)
            verify(ImportSession.job.mine)
        }

        function test_import_refusals_map_to_states() {
            for (const status of ["busy", "not-allowed", "failed"]) {
                GameData.mockFault("")
                scanTo("ready")
                GameData.mockFault(status)
                finishedSpy.clear()
                verify(ImportSession.importNow("p1"))
                tryCompare(finishedSpy, "count", 1)
                compare(finishedSpy.signalArguments[0][0], status)
                compare(ImportSession.state, "failed", status)
                compare(ImportSession.reason, status)
                compare(ImportSession.scanId, "")
            }
        }

        // The shell gates the owner: never empty, the active profile only, never a guest.
        function test_a_guest_or_empty_owner_is_never_sent() {
            scanTo("ready")
            verify(!ImportSession.importNow(""))
            verify(!ImportSession.importNow("p2"), "not the active profile")
            signIn("p3", "")
            verify(!ImportSession.importNow("p3"), "a guest-role profile")
            compare(calls("import").length, 0)
            compare(ImportSession.state, "ready")
        }

        function test_cancel_drops_the_scan() {
            scanTo("ready")
            const scan = ImportSession.scanId
            ImportSession.cancel()
            compare(ImportSession.state, "idle")
            compare(calls("cancelScan").length, 1)
            compare(calls("cancelScan")[0].scan, scan)
        }

        // A Scan replaced before its reply is cancelled when the reply names it; only the new
        // scan's answers count.
        function test_a_new_start_replaces_the_scan() {
            GameData.mockHoldScan(true)
            ImportSession.start("vol-a")
            ImportSession.start("vol-b")
            tryVerify(() => ImportSession.scanId !== "")
            tryVerify(() => GameData.mockPendingReplies() === 0)
            compare(ImportSession.volume, "vol-b")
            GameData.mockFinishScan()
            tryCompare(ImportSession, "state", "ready")
            compare(ImportSession.volume, "vol-b")
        }

        // The held job of GameData.jobs, stepped until it has ended; its records on the way.
        function stepToTheEnd() {
            const now = () => Object.assign({}, GameData.jobs[0])      // a copy: an element of the property reads the list of now
            const seen = [now()]
            while (seen[seen.length - 1].state !== "finished" && seen.length < 20) {
                GameData.mockStepJob()
                seen.push(now())
            }
            return seen
        }

        // RUY-1877: the mock's job is one large file as the service tells it: its size is known from the start, its bytes
        // grow while it is copied, with the rate and the time left, and only its end says 100.
        function test_a_job_of_one_large_file_shows_how_far_it_is() {
            GameData.mockSetScan({
                result: { games: 1, files: 1, folders: 0, bytes: 7800000000 },
                systems: [{ system: "", games: 1, multi_disc: 0, bytes: 7800000000, unchecked: 0, duplicates: 0, room: 7800000000 }],
                incomplete: [], problems: []
            })
            GameData.mockHoldJob(true)
            scanTo("ready")
            verify(ImportSession.importNow("p1"))
            tryVerify(() => GameData.jobs.length === 1)
            const seen = stepToTheEnd()
            compare(seen.map(j => [j.phase, j.percent, j.bytesDone, j.rateBps, j.etaS].join(" ")),
                    ["scan 0 0 0 0", "copy 0 0 0 0", "copy 15 1170000000 24000000 277", "copy 60 4680000000 24000000 130",
                     "add 99 7800000000 0 0", "add 100 7800000000 0 0"])
            verify(seen.every(j => j.bytesTotal === 7800000000))
        }

        // The job book: a JobChanged that overtakes the Import reply is in the book when the reply
        // comes, and a job whose every change came first is final there.
        function test_job_changed_before_the_import_reply() {
            GameData.mockJobOvertakes(true)
            GameData.mockHoldJob(true)
            scanTo("ready")
            verify(ImportSession.importNow("p1"))
            tryCompare(finishedSpy, "count", 1)
            compare(host.jobAtAnswer.id, finishedSpy.signalArguments[0][1], "the early JobChanged was kept")
            compare(host.jobAtAnswer.phase, "scan")
            GameData.mockStepJob()
            tryVerify(() => ImportSession.job.phase === "copy")
            stepToTheEnd()
            tryVerify(() => ImportSession.job.state === "finished")
        }

        function test_a_job_that_ended_before_the_reply_is_final() {
            GameData.mockJobOvertakes(true)
            scanTo("ready")
            GameData.mockReplyDelay(50)
            verify(ImportSession.importNow("p1"))
            tryCompare(finishedSpy, "count", 1)
            compare(host.jobAtAnswer.state, "finished")
            compare(host.jobAtAnswer.status, "ok")
        }

        // A ListJobs reply is older than a JobChanged that came while it was on its way.
        function test_a_list_snapshot_does_not_undo_a_later_change() {
            GameData.mockHoldJob(true)
            scanTo("ready")
            verify(ImportSession.importNow("p1"))
            tryCompare(finishedSpy, "count", 1)
            tryVerify(() => GameData.jobs.length === 1 && GameData.jobs[0].phase === "scan")
            GameData.mockReplyDelay(50)
            GameData.refreshJobs()      // its snapshot: phase scan
            GameData.mockStepJob()      // JobChanged phase copy, before the snapshot arrives
            tryVerify(() => GameData.mockPendingReplies() === 0)
            compare(GameData.jobs.length, 1)
            compare(GameData.jobs[0].phase, "copy")
        }

        // ListJobs: every job with `service` and `mine` against the active profile.
        function test_the_snapshot_and_mine() {
            scanTo("ready")
            verify(ImportSession.importNow("p1"))
            tryVerify(() => GameData.jobs.length === 1 && GameData.jobs[0].state === "finished")
            const before = calls("listJobs").length
            GameData.refreshJobs()
            tryVerify(() => calls("listJobs").length === before + 1 && GameData.mockPendingReplies() === 0)
            compare(GameData.jobs.length, 1)
            compare(GameData.jobs[0].service, "gamedata")
            compare(GameData.jobs[0].kind, "rom-import")
            verify(GameData.jobs[0].mine)
            verify(GameData.jobs[0].owner === undefined, "the owner stays beside the record")
            signIn("p2", "")
            tryVerify(() => !GameData.jobs[0].mine)
        }

        // The Job record's counts in the shell's names, [added, duplicates, notGames, problems].
        function counts(job) {
            return [job.added, job.duplicates, job.notGames, job.problems]
        }

        // JobProblems of `job`: [status, records].
        function askProblems(job) {
            const before = problemsSpy.count
            const call = GameData.jobProblems(job)
            tryCompare(problemsSpy, "count", before + 1)
            const args = problemsSpy.signalArguments[before]
            compare(args[0], call)
            return [args[1], args[2]]
        }

        // RUY-1960 (ADR-048 A21 points 3 and 4): what the import did is counted on the job and named by
        // JobProblems once it finished, the problems before the duplicates; while it runs both are empty.
        function test_a_finished_job_tells_what_it_did() {
            GameData.mockHoldJob(true)
            scanTo("ready")
            ImportSession.toggle("psx")
            verify(ImportSession.importNow("p1"))
            tryVerify(() => GameData.jobs.length === 1)
            const id = GameData.jobs[0].id
            compare(counts(GameData.jobs[0]), [0, 0, 0, 0])
            let answer = askProblems(id)
            compare(answer[0], "ok")
            compare(answer[1].length, 0)
            GameData.mockStepJob()
            compare(GameData.job(id).phase, "copy")
            compare(counts(GameData.job(id)), [0, 0, 0, 0])
            compare(GameData.job(id).bytesAdded, 0)
            stepToTheEnd()
            compare(GameData.job(id).state, "finished")
            compare(counts(GameData.job(id)), [3 + 1, 1, 2, 2], "the chosen groups' games")
            compare(GameData.job(id).bytesAdded, GameData.job(id).bytesTotal, "and their bytes")
            answer = askProblems(id)
            compare(answer[0], "ok")
            compare(answer[1].map(p => p.reason), ["unsupported", "too-large", "duplicate"])
            compare(answer[1][1], { file: "snes/Pack.7z", member: "Mock Quest (USA).sfc", reason: "too-large",
                                    code: "member-too-large" })
            compare(calls("jobProblems").map(c => c.job), [id, id])
            compare(askProblems("job-99")[0], "not-found")
            GameData.mockFault("failed")
            compare(askProblems(id), ["failed", []])
        }

        function test_an_archive_that_ended_the_helper_is_named() {
            GameData.mockJobFailure("bad-archive")
            scanTo("ready")
            verify(ImportSession.importNow("p1"))
            tryVerify(() => ImportSession.job.state === "finished")
            compare(counts(ImportSession.job), [0, 0, 0, 1])
            const problems = askProblems(ImportSession.job.id)[1]
            compare(problems.length, 1)
            compare([problems[0].reason, problems[0].code], ["damaged", "bad-archive"])
        }

        function test_a_failed_job_ends_with_its_reason() {
            GameData.mockJobFailure("no-space")
            scanTo("ready")
            verify(ImportSession.importNow("p1"))
            tryVerify(() => ImportSession.job.state === "finished")
            compare(ImportSession.job.status, "failed")
            compare(ImportSession.job.reason, "no-space")
        }

        function test_cancel_job_for_the_active_profile() {
            GameData.mockHoldJob(true)
            scanTo("ready")
            verify(ImportSession.importNow("p1"))
            tryCompare(finishedSpy, "count", 1)
            const job = finishedSpy.signalArguments[0][1]
            GameData.cancelJob(job)
            tryCompare(cancelSpy, "count", 1)
            compare(cancelSpy.signalArguments[0][1], "ok")
            const sent = calls("cancelJob")[0]
            compare(sent.job, job)
            compare(sent.profile, "p1")
            compare(sent.admin, true)
            tryVerify(() => ImportSession.job.status === "cancelled")
        }

        // An Import still on its way when the session starts another scan: its answer is repeated
        // by finished() and leaves the new scan alone (no CancelScan, no state change).
        function test_a_late_import_answer_leaves_the_new_scan_alone() {
            scanTo("ready")
            GameData.mockUnplug(drive)          // the Import will answer not-found
            verify(ImportSession.importNow("p1"))
            ImportSession.start("vol-b")
            tryCompare(finishedSpy, "count", 1)
            compare(finishedSpy.signalArguments[0][0], "not-found")
            tryCompare(ImportSession, "state", "ready")
            tryVerify(() => GameData.mockPendingReplies() === 0)
            compare(ImportSession.state, "ready")
            compare(ImportSession.volume, "vol-b")
            verify(ImportSession.scanId !== "")
            compare(calls("cancelScan").length, 0)
            verify(ImportSession.importNow("p1"), "the new scan can be imported")
        }

        // The args are never built without a group: {scan} alone would import every group.
        function test_an_empty_selection_is_never_sent() {
            scanTo("ready")
            GameData.importVolume(drive, "p1", ImportSession.scanId, [])
            tryCompare(importSpy, "count", 1)
            compare(importSpy.signalArguments[0][1], "invalid-argument")
            compare(calls("import").length, 0)
        }

        // GameData1 restarts: its scan is gone without a ScanFinished, the session ends it.
        function test_a_restart_ends_a_running_scan() {
            GameData.mockHoldScan(true)
            ImportSession.start(drive)
            tryVerify(() => ImportSession.scanId !== "" && GameData.mockPendingReplies() === 0)
            GameData.mockRestart()
            tryCompare(ImportSession, "state", "failed")
            compare(ImportSession.reason, "restarted")
            compare(ImportSession.scanId, "")
        }

        function test_a_restart_ends_a_ready_scan() {
            scanTo("ready")
            GameData.mockRestart()
            tryCompare(ImportSession, "state", "failed")
            compare(ImportSession.reason, "restarted")
            verify(!ImportSession.importNow("p1"))
        }

        // The running job the old owner left is "interrupted" with no JobChanged: the jobs and
        // ImportAvailable are read again from the new owner.
        function test_a_restart_reads_the_jobs_again() {
            GameData.mockHoldJob(true)
            scanTo("ready")
            verify(ImportSession.importNow("p1"))
            tryVerify(() => GameData.jobs.length === 1 && GameData.jobs[0].state === "running")
            const lists = calls("listJobs").length
            const reads = calls("importAvailable").length
            GameData.mockRestart()
            tryVerify(() => GameData.jobs[0].state === "finished")
            compare(GameData.jobs[0].status, "failed")
            compare(GameData.jobs[0].reason, "interrupted")
            compare(calls("listJobs").length, lists + 1)
            compare(calls("importAvailable").length, reads + 1)
        }

        function test_import_available_follows_the_service() {
            compare(GameData.importAvailable, false)
            GameData.mockSetImportAvailable(true)
            tryCompare(GameData, "importAvailable", true)
            GameData.mockSetImportAvailable(false)
            tryCompare(GameData, "importAvailable", false)
        }

        function test_locations_carry_the_free_space() {
            GameData.mockSetFree(3 * mib)
            const call = GameData.listLocations()
            tryCompare(locationsSpy, "count", 1)
            compare(locationsSpy.signalArguments[0][0], call)
            compare(locationsSpy.signalArguments[0][1], "ok")
            const internal = locationsSpy.signalArguments[0][2][0]
            compare(internal.id, "internal")
            compare(internal.free, 3 * mib)
        }
    }
}
