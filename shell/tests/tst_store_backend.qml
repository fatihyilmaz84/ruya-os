import QtQuick
import QtTest
import RuyaShell

// Store singleton against the mock backend: catalogue, search, install, update and uninstall.
Item {
    id: host
    width: 320
    height: 240

    SignalSpy { id: finished; target: Store; signalName: "jobFinished" }
    SignalSpy { id: reconciled; target: Store; signalName: "jobsReconciled" }
    SignalSpy { id: jobsSpy; target: Store; signalName: "jobsChanged" }

    // The jobs the facade showed at the moment the service's job table had been applied.
    property var jobsAtReconcile: []
    Connections {
        target: Store
        function onJobsReconciled() { host.jobsAtReconcile = Object.keys(Store.jobs) }
    }

    SignalSpy { id: actions; target: Store; signalName: "jobActionDone" }
    SignalSpy { id: stats; target: Store; signalName: "downloadStatsLoaded" }

    TestCase {
        id: tc
        name: "StoreBackend"
        when: windowShown

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            // A job table the last test asked for lands before the reset, not in this test.
            tryVerify(() => Store.mockPendingJobLists() === 0)
            Store.mockReset()
            tryVerify(() => Store.catalogue.length === 14)
            tryVerify(() => Store.installed.length === 3)
            tryVerify(() => Store.mockPendingReplies() === 0)   // the reset's own replies have landed
            finished.clear()
            reconciled.clear()
            jobsSpy.clear()
            actions.clear()
            stats.clear()
            host.jobsAtReconcile = []
        }

        function isInstalled(id) { return Store.installed.some(a => a.id === id) }

        function test_search() {
            const all = Store.catalogue
            compare(all.length, 14)
            const sources = new Set(all.map(a => a.source))
            compare(sources.size, 3)
            const levels = new Set(all.map(a => a.controller))
            compare(levels.size, 3)
            Store.search("xyz-none")
            tryCompare(Store, "available", true)
            tryVerify(() => Store.results.length === 0)
            Store.search("chess")
            tryVerify(() => Store.results.length === 1)
            compare(Store.results[0].id, "org.example.Chess")
            Store.search("")
            tryVerify(() => Store.results.length === 14)
        }

        function test_install_patches_flags_without_a_new_search() {
            const id = "org.example.Racer"
            Store.search("")
            tryVerify(() => Store.results.length === 14)
            const searches = Store.mockSearchCount()
            Store.install(id)
            tryCompare(finished, "count", 1)
            tryVerify(() => isInstalled(id))
            tryVerify(() => Store.app(id).installed === true)
            tryVerify(() => Store.results.find(a => a.id === id).installed === true)
            compare(Store.mockSearchCount(), searches, "installing must not search again")
            Store.uninstall(id, false)
            tryCompare(finished, "count", 2)
            tryVerify(() => Store.app(id).installed === false)
            compare(Store.mockSearchCount(), searches)
        }

        function test_catalog_changed_repeats_the_last_query() {
            Store.search("chess")
            tryVerify(() => Store.results.length === 1)
            const searches = Store.mockSearchCount()
            Store.mockCatalogChanged()
            tryVerify(() => Store.mockSearchCount() === searches + 2) // the catalogue and the query
            tryVerify(() => Store.results.length === 1)
            compare(Store.results[0].id, "org.example.Chess")
            compare(Store.catalogue.length, 14)
            Store.search("")
            tryVerify(() => Store.results.length === 14)
        }

        function test_controller_filter() {
            compare(Store.controllerFilter, "any")
            Store.controllerFilter = "gamepad"
            tryVerify(() => Store.results.length === 10 && Store.results.every(a => a.controller !== "none"))
            compare(Store.catalogue.length, 14, "the catalogue stays whole")
            Store.search("editor")
            tryVerify(() => Store.results.length === 0)
            Store.controllerFilter = "any"
            tryVerify(() => Store.results.length === 1)
            Store.search("")
            tryVerify(() => Store.results.length === 14)
        }

        // RUY-1685: the App record's `systems` reaches QML as the client reads it; an older service's record
        // without the key reads as no system.
        function test_the_record_carries_its_systems() {
            const read = Store.mockParseRecord({ id: "org.example.Emu", name: "Emu", systems: ["snes", "nes"],
                                                 categories: ["Game"] })
            compare(read.systems, ["snes", "nes"])
            compare(read.categories, ["Game"])
            compare(Store.mockParseRecord({ id: "org.example.Old", name: "Old" }).systems, [])
        }

        // RUY-1685: the apps that play a system are those whose record names it, in catalogue order, the
        // controller filter aside and an incompatible app left out (the rule of the Store's lists); the mock's
        // emulator plays the Library mock's ROM systems.
        function test_ids_for_a_system_follow_the_records() {
            const rule = system => Store.catalogue.filter(a => a.compatible && a.systems.indexOf(system) >= 0).map(a => a.id)
            compare(Store.app("org.example.Mednafen").systems, ["psx", "snes"])
            compare(Store.idsForSystem("psx"), ["org.example.Mednafen"])
            compare(Store.idsForSystem("psx"), rule("psx"))
            compare(Store.idsForSystem("snes"), rule("snes"))
            compare(Store.idsForSystem("n64"), [])
            compare(Store.idsForSystem(""), [])
            Store.controllerFilter = "gamepad"
            compare(Store.idsForSystem("psx"), ["org.example.Mednafen"], "no controller support named: still listed")
            Store.controllerFilter = "any"
            Store.mockSetMinApiLevel("org.example.Mednafen", 1)
            tryVerify(() => Store.app("org.example.Mednafen").compatible === false)
            compare(Store.idsForSystem("psx"), [], "needs a newer API level: not listed")
            compare(Store.idsForSystem("psx"), rule("psx"))
        }

        function test_install_lifecycle() {
            const id = "org.example.Racer"
            verify(!isInstalled(id))
            const percents = []
            // No local inside this closure: qmllint goes blind on one (T-189, scripts/lint-test-members.ps1).
            const onJobs = () => { if (Store.jobs[id]) percents.push(Store.jobs[id].percent) }
            Store.jobsChanged.connect(onJobs)
            Store.install(id)
            tryCompare(finished, "count", 1)
            Store.jobsChanged.disconnect(onJobs)
            compare(finished.signalArguments[0][0], id)
            compare(finished.signalArguments[0][1], "ok")
            verify(percents.length > 2)
            for (let i = 1; i < percents.length; ++i)
                verify(percents[i] >= percents[i - 1])
            compare(percents[percents.length - 1], 100)
            tryVerify(() => isInstalled(id))
            tryVerify(() => Store.app(id).installed)
            compare(Store.jobs[id], undefined)
        }

        // T-167: the reset drops the mock's running jobs without a JobFinished; the facade
        // must not keep the progress it had seen (a test after it saw "one job" and failed at random).
        function test_reset_drops_a_running_job() {
            const id = "org.example.Racer"
            Store.install(id)
            tryVerify(() => Store.jobs[id] !== undefined, 2000, "progress arrived")
            verify(Store.jobs[id].percent < 100, "the job is still running")
            Store.mockReset()
            compare(Object.keys(Store.jobs).length, 0)
            tryVerify(() => Store.installed.length === 3)
            wait(100)                                   // no late progress brings it back
            compare(Object.keys(Store.jobs).length, 0)
            verify(!isInstalled(id))
        }

        // T-171: the service vanishes mid-install; the job would never finish, so none is shown.
        function test_service_loss_drops_running_jobs() {
            const id = "org.example.Racer"
            Store.install(id)
            tryVerify(() => Store.jobs[id] !== undefined, 2000, "progress arrived")
            Store.mockServiceLost()
            compare(Object.keys(Store.jobs).length, 0)
            wait(100)                                   // no late progress brings it back
            compare(Object.keys(Store.jobs).length, 0)
        }

        // T-188: the service restarts mid-install. It cannot resume Flatpak's transaction, so the job
        // is failed (interrupted); the facade already said so when it lost the service and says
        // nothing more when the new service's job table agrees.
        function test_restart_keeps_an_interrupted_job_failed() {
            const id = "org.example.Racer"
            Store.install(id)
            tryVerify(() => Store.jobs[id] !== undefined, 2000, "progress arrived")
            Store.mockServiceLost()
            compare(finished.count, 1)
            compare(finished.signalArguments[0][0], id)
            compare(finished.signalArguments[0][1], "failed")
            Store.mockServiceRegained()
            tryCompare(reconciled, "count", 1)
            compare(host.jobsAtReconcile.length, 0)
            compare(Object.keys(Store.jobs).length, 0)
            compare(finished.count, 1, "no second verdict for the same job")
            verify(!isInstalled(id))
        }

        // T-188: Flatpak completed the install while the service was away; the hung "installing"
        // becomes "installed", not "failed, retry".
        function test_restart_finds_the_install_flatpak_completed() {
            const id = "org.example.Racer"
            Store.install(id)
            tryVerify(() => Store.jobs[id] !== undefined, 2000, "progress arrived")
            Store.mockServiceLost()
            compare(finished.signalArguments[0][1], "failed", "given up at once")
            Store.mockServiceRegained([id])
            tryCompare(finished, "count", 2)
            compare(finished.signalArguments[1][0], id)
            compare(finished.signalArguments[1][1], "ok")
            tryVerify(() => isInstalled(id))
            tryVerify(() => Store.app(id).installed === true)
            compare(Object.keys(Store.jobs).length, 0)
        }

        // T-188: a job the new service runs is shown from its job table.
        function test_restart_shows_the_jobs_the_new_service_runs() {
            Store.install("org.example.Racer")
            tryVerify(() => Store.jobs["org.example.Racer"] !== undefined, 2000, "progress arrived")
            Store.mockServiceLost()
            Store.install("org.example.Platformer")      // asked of the new service at once
            Store.mockServiceRegained()
            tryCompare(reconciled, "count", 1)
            compare(host.jobsAtReconcile.join(), "org.example.Platformer", "only the job that runs")
            tryCompare(finished, "count", 2)             // Racer failed at the loss, Platformer ends
            compare(finished.signalArguments[1][0], "org.example.Platformer")
            compare(finished.signalArguments[1][1], "ok")
            compare(Object.keys(Store.jobs).length, 0)
        }

        // T-188: what the facade shows is replaced by the job table, also when it missed a JobFinished.
        // Covers a finished job the shell does NOT track (mockForgetJobs untracks it since T-191): no
        // verdict. The tracked variant is test_a_tracked_job_the_table_lists_as_finished_is_reported.
        function test_job_table_replaces_a_stale_entry() {
            const id = "org.example.Racer"
            Store.install(id)
            tryVerify(() => Store.jobs[id] !== undefined, 2000, "progress arrived")
            Store.mockForgetJobs()                       // the service ended it; no signal reached us
            verify(Store.jobs[id] !== undefined, "the facade still shows it")
            Store.mockServiceRegained()
            tryCompare(reconciled, "count", 1)
            compare(Object.keys(Store.jobs).length, 0)
            compare(finished.count, 0, "an app that was not given up has no verdict to correct")
        }

        // T-188: a reply that comes late must not put back what a newer reply took away.
        function test_a_late_job_table_is_dropped() {
            const id = "org.example.Racer"
            Store.install(id)
            tryVerify(() => Store.jobs[id] !== undefined, 2000, "progress arrived")
            Store.mockListJobsDelayed(300)               // a snapshot in which Racer is still running
            compare(Store.mockPendingJobLists(), 1)
            Store.mockServiceLost()
            Store.mockServiceRegained()                  // the newer table: Racer interrupted
            tryCompare(reconciled, "count", 1)
            compare(Object.keys(Store.jobs).length, 0)
            tryVerify(() => Store.mockPendingJobLists() === 0, 2000)
            wait(50)
            compare(reconciled.count, 1, "the late reply was not reported")
            compare(Object.keys(Store.jobs).length, 0, "and did not bring the job back")
        }

        // T-191: the job table is a snapshot. A JobFinished that reached the shell before the reply
        // must not be undone by the reply, which still lists the job as running.
        function test_a_job_finished_before_the_table_reply_stays_finished() {
            const id = "org.example.Racer"
            Store.install(id)
            tryVerify(() => Store.jobs[id] !== undefined, 2000, "progress arrived")
            Store.mockListJobsDelayed(600)               // a snapshot in which Racer still runs
            compare(Store.mockPendingJobLists(), 1)
            tryCompare(finished, "count", 1)             // the JobFinished comes first
            compare(finished.signalArguments[0][1], "ok")
            tryVerify(() => Store.mockPendingJobLists() === 0, 3000)
            tryCompare(reconciled, "count", 1)
            compare(Object.keys(Store.jobs).length, 0, "the reply did not bring a finished job back")
            compare(host.jobsAtReconcile.length, 0, "it was never shown as running after the reply")
            compare(finished.count, 1)
        }

        // T-191: a newer read that fails ends the older one too: its reply is stale.
        function test_an_old_job_table_after_a_failed_newer_one_is_dropped() {
            const id = "org.example.Racer"
            Store.install(id)
            tryVerify(() => Store.jobs[id] !== undefined, 2000, "progress arrived")
            Store.mockListJobsDelayed(400)               // an older snapshot in which Racer runs
            Store.mockServiceLost()                      // the service restarted: Racer is gone
            compare(Object.keys(Store.jobs).length, 0)
            Store.mockListJobsFailing()                  // the newer read fails
            tryVerify(() => Store.mockPendingJobLists() === 0, 3000)
            compare(reconciled.count, 0, "the old table was not applied")
            compare(Object.keys(Store.jobs).length, 0, "and did not bring the job back")
        }

        // T-191: a job the shell tracks that the table lists as finished, whose JobFinished never
        // reached it, is reported (a page waiting for it would hang), not forgotten.
        function test_a_tracked_job_the_table_lists_as_finished_is_reported() {
            const id = "org.example.Racer"
            Store.install(id)
            tryVerify(() => Store.jobs[id] !== undefined, 2000, "progress arrived")
            Store.mockEndJobsUnheard("network")          // it ended; the signal never came
            compare(finished.count, 0)
            Store.mockServiceRegained()                  // the table is read again
            tryCompare(reconciled, "count", 1)
            tryCompare(finished, "count", 1)
            compare(finished.signalArguments[0][0], id)
            compare(finished.signalArguments[0][1], "network")
            compare(Object.keys(Store.jobs).length, 0)
        }

        // T-191: a lost job is corrected by its own id, not by the last job its app has in the table.
        function test_a_lost_job_is_corrected_by_its_id() {
            const id = "org.example.Racer"
            Store.install(id)
            tryVerify(() => Store.jobs[id] !== undefined, 2000, "progress arrived")
            Store.mockServiceLost()
            compare(finished.count, 1)
            compare(finished.signalArguments[0][1], "failed")
            Store.mockRecordFinishedJob(id, "remove", "failed")   // another client's job, later
            Store.mockServiceRegained([id])              // Flatpak completed the install after all
            tryCompare(finished, "count", 2)
            compare(finished.signalArguments[1][0], id)
            compare(finished.signalArguments[1][1], "ok", "the install, not the later remove")
            tryVerify(() => isInstalled(id))
        }

        // T-191: once a later job of the app is reported, the lost one is history.
        function test_a_lost_job_is_forgotten_when_the_app_gets_a_new_one() {
            const id = "org.example.Racer"
            Store.install(id)
            tryVerify(() => Store.jobs[id] !== undefined, 2000, "progress arrived")
            Store.mockServiceLost()
            compare(finished.count, 1)
            Store.install(id)                            // the new service runs a new job
            tryVerify(() => Store.jobs[id] !== undefined, 2000, "the new job reports progress")
            Store.mockPauseJobs(true)
            Store.mockServiceRegained([id])              // the table finds the lost install completed
            tryCompare(reconciled, "count", 1)
            compare(finished.count, 1, "no verdict for the old job while a new one runs")
            verify(Store.jobs[id] !== undefined, "the new job is the one shown")
        }

        // T-191: the installed list is a snapshot too (ruya-store answers concurrently, and
        // InstalledChanged can come before the reply of the call that caused it).
        function test_a_late_installed_list_is_dropped() {
            verify(isInstalled("org.example.Puzzle"))
            Store.mockInstalledDelayed(400)              // a snapshot with Puzzle installed
            compare(Store.mockPendingReplies(), 1)
            Store.uninstall("org.example.Puzzle", false)
            tryCompare(finished, "count", 1)
            tryVerify(() => !isInstalled("org.example.Puzzle"))
            tryVerify(() => Store.mockPendingReplies() === 0, 3000)
            verify(!isInstalled("org.example.Puzzle"), "the late snapshot was dropped")
            compare(Store.installed.length, 2)
        }

        // T-191: the same for a catalogue read that is overtaken by a newer one.
        function test_a_late_catalogue_is_dropped() {
            Store.mockCatalogueDelayed(400)              // a snapshot with Puzzle installed
            compare(Store.mockPendingReplies(), 1)
            Store.uninstall("org.example.Puzzle", false)
            tryCompare(finished, "count", 1)
            tryVerify(() => Store.app("org.example.Puzzle").installed === false)
            Store.search("")                             // a newer read of the whole catalogue
            tryVerify(() => Store.mockPendingReplies() === 0, 3000)
            compare(Store.app("org.example.Puzzle").installed, false, "the late snapshot was dropped")
        }

        // While a call is unanswered the signals of the job it will name are kept: the newest record and the end, however
        // many came.
        function test_a_late_reply_brings_the_newest_record_and_the_end() {
            Store.mockAnswerLate("org.example.Racer", 50)
            compare(Store.jobs["org.example.Racer"].percent, 50)
            compare(jobsSpy.count, 1, "one record was kept, not fifty")
            compare(finished.count, 0)
            Store.mockAnswerLate("org.example.Chess", 3, "failed")
            compare(finished.count, 1)
            compare(finished.signalArguments[0][0], "org.example.Chess")
            compare(finished.signalArguments[0][1], "failed")
            compare(Store.jobs["org.example.Chess"], undefined)
            Store.mockReset()
        }

        function test_install_failure() {
            Store.install("org.example.Broken")
            tryCompare(finished, "count", 1)
            compare(finished.signalArguments[0][1], "failed")
            verify(!isInstalled("org.example.Broken"))
            compare(Store.app("org.example.Broken").installed, false)
        }

        function test_refused_requests() {
            Store.install("org.example.Puzzle")
            tryCompare(finished, "count", 1)
            compare(finished.signalArguments[0][1], "already-installed")
            Store.install("org.example.nope")
            tryCompare(finished, "count", 2)
            compare(finished.signalArguments[1][1], "unknown-app")
        }

        // RUY-634: the backend, not the button, refuses an app that needs a newer level.
        function test_install_of_an_incompatible_app_is_refused() {
            const id = "org.example.Future"
            compare(Store.app(id).compatible, false)
            compare(Store.app(id).minApiLevel, 1)
            Store.install(id)
            tryCompare(finished, "count", 1)
            compare(finished.signalArguments[0][1], "incompatible")
            verify(!isInstalled(id))
            Store.mockSetApiLevel(1)
            Store.install(id)
            tryCompare(finished, "count", 2)
            compare(finished.signalArguments[1][1], "ok", "the level now fits")
        }

        // RUY-1181: the same rule for an update; Open Chess is installed and has one.
        function test_update_of_an_incompatible_app_is_refused() {
            const id = "org.example.Chess"
            verify(Store.app(id).updateAvailable)
            Store.mockSetMinApiLevel(id, 1)
            tryVerify(() => Store.app(id).compatible === false)
            Store.update(id)
            tryCompare(finished, "count", 1)
            compare(finished.signalArguments[0][1], "incompatible")
            verify(Store.app(id).updateAvailable, "the update is still there")
            Store.mockSetApiLevel(1)
            Store.update(id, "", "", ["all-devices"])
            tryCompare(finished, "count", 2)
            compare(finished.signalArguments[1][1], "ok", "the level now fits")
        }

        // RUY-1244: Play1 owns a .play app, so the Store answers play-managed to every mutation and starts no job.
        function test_a_play_app_is_refused_play_managed() {
            const id = "play.com.example.starhopper"
            Store.mockInstallOutside(id, "starhopper", ["network"])
            Store.refreshInstalled()
            tryVerify(() => isInstalled(id))
            Store.update(id)
            Store.uninstall(id, false)
            Store.install(id)
            tryCompare(finished, "count", 3)
            for (let i = 0; i < 3; ++i) {
                compare(finished.signalArguments[i][0], id)
                compare(finished.signalArguments[i][1], "play-managed")
            }
            verify(isInstalled(id), "nothing was removed")
            compare(Object.keys(Store.jobs).length, 0, "no job was started")
            // An app that is not a .play app keeps its own answers.
            Store.uninstall("org.example.Puzzle", false)
            tryCompare(finished, "count", 4)
        }

        // The same for a removed .play app that the local remote still offers: Install is Play1's (RUY-1244).
        function test_install_of_a_removed_play_app_is_refused_play_managed() {
            const id = "play.com.example.removed"
            Store.mockOffer(id, "removed")
            tryVerify(() => Store.app(id).installed === false)
            Store.install(id)
            tryCompare(finished, "count", 1)
            compare(finished.signalArguments[0][1], "play-managed")
            verify(!isInstalled(id))
            compare(Object.keys(Store.jobs).length, 0, "no job was started")
            Store.mockReset()
            Store.mockCatalogChanged()                   // the reset does not announce the catalogue
            tryVerify(() => Store.catalogue.length === 14)
        }

        function test_update() {
            verify(Store.app("org.example.Chess").updateAvailable)
            Store.update("org.example.Chess", "", "", ["all-devices"])
            tryCompare(finished, "count", 1)
            compare(finished.signalArguments[0][1], "ok")
            tryVerify(() => !Store.app("org.example.Chess").updateAvailable)
            verify(isInstalled("org.example.Chess"))
        }

        // The game page data (RUY-523): one check per key of the app record.
        function test_game_page_keys_come_with_getApp_only() {
            const id = "org.example.Racer"
            // A fresh search: an earlier test's loaded record may still sit in the old catalogue.
            Store.search("racer")
            tryVerify(() => Store.results.length === 2 && Store.mockPendingReplies() === 0)
            const listed = Store.results.find(a => a.id === id)
            tryVerify(() => Store.installed.length === 3)
            verify(Store.installed.every(a => a.screenshots.length === 0 && a.releaseNotes === ""),
                   "ListInstalled carries no screenshots or release notes")
            compare(listed.screenshots.length, 0, "lists carry no screenshots")
            compare(listed.releaseNotes, "", "lists carry no release notes")
            Store.loadApp(id)
            tryVerify(() => Store.app(id).screenshots.length === 5)
            const a = Store.app(id)
            compare(a.screenshots[0].caption, "The start grid")
            verify(a.screenshots[0].image.length > 0)
            verify(a.screenshots[0].thumb.length > 0)
            verify(a.screenshots[2].image.indexOf("nonexistent") >= 0, "the third cannot load")
            compare(a.version, "1.4.2")
            verify(a.releaseDate > 0)
            verify(a.releaseNotes.indexOf("• Steering") >= 0)
            compare(a.installedVersion, "", "not installed")
            verify(a.downloadSize > 0)
            verify(a.downloadSize < a.installedSize)
            compare(a.license, "MIT")
            compare(a.categories, ["Game", "AdventureGame", "LogicGame"])
        }

        function test_game_page_keys_after_a_list_refresh_keep_the_loaded_ones() {
            const id = "org.example.Racer"
            Store.loadApp(id)
            tryVerify(() => Store.app(id).screenshots.length === 5)
            Store.mockCatalogChanged()
            tryCompare(Store, "available", true)
            tryVerify(() => Store.mockPendingReplies() === 0)
            compare(Store.app(id).screenshots.length, 5)
            compare(Store.app(id).releaseNotes.indexOf("Faster cars"), 0)
        }

        function test_installed_version_and_update_notes() {
            const chess = Store.app("org.example.Chess")
            compare(chess.installedVersion, "1.4.2")
            compare(chess.version, "1.5.0")
            Store.loadApp("org.example.Chess")
            tryVerify(() => Store.app("org.example.Chess").releaseNotes.length > 0)
            Store.update("org.example.Chess", "", "", ["all-devices"])
            tryCompare(finished, "count", 1)
            tryVerify(() => Store.app("org.example.Chess").installedVersion === "1.5.0")
            Store.install("org.example.Racer")
            tryCompare(finished, "count", 2)
            tryVerify(() => Store.app("org.example.Racer").installedVersion === "1.4.2")
        }

        function test_the_empty_board_app_has_nothing_to_show() {
            const id = "org.example.Puzzle"
            Store.loadApp(id)
            tryVerify(() => Store.app(id).downloadSize > 0)
            const a = Store.app(id)
            compare(a.screenshots.length, 0)
            compare(a.description, "")
            compare(a.license, "")
            verify(Store.catalogue.every(x => x.downloadSize > 0 && x.installedSize > 0), "every mock app has both sizes")
        }

        function test_uninstall() {
            Store.uninstall("org.example.Puzzle", true)
            tryCompare(finished, "count", 1)
            compare(finished.signalArguments[0][1], "ok")
            tryVerify(() => !isInstalled("org.example.Puzzle"))
            verify(Store.mockDataDeleted("org.example.Puzzle"))
            Store.uninstall("org.example.Editor", false)
            tryCompare(finished, "count", 2)
            tryVerify(() => !isInstalled("org.example.Editor"))
            verify(!Store.mockDataDeleted("org.example.Editor"))
        }

        // ---- Job record v2 and the job actions (RUY-28) ----

        function queued(id) { return Store.queue.find(j => j.appId === id) }

        function test_a_running_job_carries_bytes_and_a_rate() {
            const id = "org.example.Racer"
            Store.install(id)
            tryVerify(() => Store.jobs[id] !== undefined && Store.jobs[id].bytesDone > 0, 3000)
            const job = Store.jobs[id]
            compare(job.state, "running")
            compare(job.source, "store")
            compare(job.title, "Turbo Racer")
            verify(job.bytesTotal > 0, "the download size is known")
            verify(job.rateBps > 0, "a rate while bytes come in")
            verify(job.etaS > 0)
            verify(job.resumable)
            compare(queued(id).id, job.id, "the queue has the same job")
            tryCompare(finished, "count", 1)
            verify(!Store.queue.some(j => j.id === job.id), "a finished job leaves the queue")
        }

        function test_pause_and_resume_a_running_job() {
            const id = "org.example.Racer"
            Store.install(id)
            tryVerify(() => Store.jobs[id] !== undefined, 3000)
            const jobId = Store.jobs[id].id
            Store.mockPauseJobs(true)               // the job stands still while it is paused
            const bytes = Store.jobs[id].bytesDone
            Store.pauseJob(jobId)
            tryCompare(actions, "count", 1)
            compare(actions.signalArguments[0][0], "pause")
            compare(actions.signalArguments[0][1], jobId)
            compare(actions.signalArguments[0][2], "ok")
            compare(Store.jobs[id], undefined, "a paused job is not running")
            compare(queued(id).state, "paused")
            compare(queued(id).bytesDone, bytes, "it keeps what it fetched")
            compare(queued(id).position, 0)
            compare(finished.count, 0, "no JobFinished for a pause")
            Store.install(id)
            tryCompare(finished, "count", 1)
            compare(finished.signalArguments[0][1], "busy", "a paused job holds its app")
            Store.pauseJob(jobId)
            tryCompare(actions, "count", 2)
            compare(actions.signalArguments[1][2], "wrong-state")
            Store.mockPauseJobs(false)
            Store.resumeJob(jobId)
            tryCompare(actions, "count", 3)
            compare(actions.signalArguments[2][2], "ok")
            tryCompare(finished, "count", 2, 5000)
            compare(finished.signalArguments[1][0], id)
            compare(finished.signalArguments[1][1], "ok")
        }

        function test_a_paused_job_does_not_hold_the_queue() {
            const first = "org.example.Racer"
            const second = "org.example.Platformer"
            Store.mockPauseJobs(true)
            Store.install(first)
            Store.install(second)
            tryVerify(() => queued(second) !== undefined && queued(second).position === 1)
            Store.pauseJob(queued(first).id)
            tryCompare(actions, "count", 1)
            compare(queued(first).state, "paused")
            Store.mockPauseJobs(false)
            tryCompare(finished, "count", 1, 5000)
            compare(finished.signalArguments[0][0], second, "the next job ran")
            compare(finished.signalArguments[0][1], "ok")
            verify(!isInstalled(first))
        }

        function test_cancel_a_queued_job_and_a_running_one() {
            const running = "org.example.Racer"
            const waiting = "org.example.Platformer"
            Store.mockPauseJobs(true)
            Store.install(running)
            Store.install(waiting)
            tryVerify(() => queued(waiting) !== undefined)
            Store.cancelJob(queued(waiting).id)
            tryCompare(finished, "count", 1)
            compare(finished.signalArguments[0][0], waiting)
            compare(finished.signalArguments[0][1], "cancelled")
            Store.cancelJob(queued(running).id)
            tryCompare(finished, "count", 2)
            compare(finished.signalArguments[1][0], running)
            compare(finished.signalArguments[1][1], "cancelled")
            compare(Store.queue.length, 0)
            compare(Object.keys(Store.jobs).length, 0)
            verify(!isInstalled(running) && !isInstalled(waiting), "nothing installed")
            tryCompare(actions, "count", 2)
            compare(actions.signalArguments[0][2], "ok")
            compare(actions.signalArguments[1][2], "ok")
        }

        function test_move_sets_the_order_and_refusals_have_their_status() {
            const ids = ["org.example.Racer", "org.example.Platformer", "org.example.Retro", "org.example.Player"]
            Store.mockPauseJobs(true)
            for (const id of ids)
                Store.install(id)
            tryVerify(() => Store.queue.length === 4)
            Store.moveJob(queued(ids[3]).id, 1)
            tryCompare(actions, "count", 1)
            compare(actions.signalArguments[0][2], "ok")
            compare(Store.queue.map(j => j.appId), [ids[0], ids[3], ids[1], ids[2]], "running first, then by position")
            Store.moveJob(queued(ids[1]).id, 0)
            Store.moveJob(queued(ids[1]).id, 4)
            Store.moveJob(queued(ids[0]).id, 1)       // it runs
            Store.moveJob("mock-999", 1)
            Store.uninstall("org.example.Puzzle", false)
            tryVerify(() => queued("org.example.Puzzle") !== undefined)
            Store.pauseJob(queued("org.example.Puzzle").id)
            tryCompare(actions, "count", 6)
            compare([1, 2, 3, 4, 5].map(i => actions.signalArguments[i][2]),
                    ["invalid", "invalid", "wrong-state", "unknown-job", "unsupported"])
            Store.mockPauseJobs(false)
            tryCompare(finished, "count", 5, 10000)
            compare([0, 1, 2, 3, 4].map(i => finished.signalArguments[i][0]),
                    [ids[0], ids[3], ids[1], ids[2], "org.example.Puzzle"])
        }

        function test_download_stats_count_todays_bytes() {
            Store.install("org.example.Puzzle")      // installed already: refused, nothing counted
            Store.install("org.example.Racer")
            tryCompare(finished, "count", 2, 5000)
            Store.loadDownloadStats(1)
            tryCompare(stats, "count", 1)
            compare(stats.signalArguments[0][0], "ok")
            const days = stats.signalArguments[0][1]
            compare(days.length, 1)
            compare(days[0].jobs, 1)
            compare(days[0].failed, 0)
            compare(days[0].bytes, Store.app("org.example.Racer").downloadSize, "the whole download")
            Store.loadDownloadStats(0)
            tryCompare(stats, "count", 2)
            compare(stats.signalArguments[1][0], "invalid")
            compare(stats.signalArguments[1][1].length, 0)
        }
    }
}
