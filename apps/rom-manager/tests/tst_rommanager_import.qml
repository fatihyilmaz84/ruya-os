import QtQuick
import QtTest
import RuyaKit
import RuyaPlatform
import RomManager

// The ROM Manager's Import tab (RUY-1411, RM-3): the drive row, the jobs, the cancel dialog and the named
// problems, on the mock backends. The cases are the ones the ticket names: no drive, one drive, a running job,
// a cancel of one's own job, a cancel refused (`not-allowed`), a finished job with a named problem; and the
// interactions between them (held A, the job ending under the dialog, a drive plugged in or out, the focus).
// The screenshots (EN and TR, 720p and 1080p) are `dev.ps1 shots`' (rommanager-import-*.png).
Item {
    id: host
    width: 1920
    height: 1080

    Component {
        id: appComponent
        RomManagerApp {
            focus: true
        }
    }

    SignalSpy {
        id: registerSpy
        target: Lifecycle
        signalName: "registerInstanceFinished"
    }
    SignalSpy {
        id: startSpy
        target: RomsManage
        signalName: "startImportFinished"
    }
    SignalSpy {
        id: cancelSpy
        target: RomsManage
        signalName: "cancelJobFinished"
    }
    SignalSpy {
        id: listSpy
        target: RomsManage
        signalName: "listJobsFinished"
    }

    TestCase {
        id: testCase
        name: "RomManagerImport"
        when: windowShown

        // 7 Dec 2026, 14:00 local time: the clock the ages of finished jobs are read against.
        readonly property real now: new Date(2026, 11, 7, 14, 0, 0).getTime() / 1000
        readonly property real midnight: new Date(2026, 11, 7, 0, 0, 0).getTime() / 1000

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            hooks.setLanguage("en")
            hooks.setUiScale(1)
            Lifecycle.mockReset()
            RomsManage.mockReset()
            registerSpy.clear()
            startSpy.clear()
            cancelSpy.clear()
            listSpy.clear()
        }

        // A job as the door sends it: the one that runs, 38 % of the way, started five minutes ago.
        function job(over) {
            return Object.assign({
                id: "j1", kind: "rom-import", title: "SANDISK", state: "running", status: "", reason: "", phase: "copy",
                percent: 38, bytes_done: 1200000000, bytes_total: 3200000000, rate_bps: 38000000, eta_s: 60,
                started: now - 300, finished: 0, mine: true
            }, over)
        }

        function put(over) {
            verify(RomsManage.mockFire("job-changed", job(over)), "the mock took the job")
        }

        // A job whose games are being put into the library: CancelJob comes too late.
        function adding(over) {
            put(Object.assign({ phase: "add", percent: 99, bytes_done: 3200000000, rate_bps: 0, eta_s: 0 }, over))
        }

        // A job whose drive is still looked at.
        function reading(over) {
            put(Object.assign({ phase: "scan", percent: 0, bytes_done: 0, bytes_total: 0, rate_bps: 0, eta_s: 0 }, over))
        }

        function ended(id, finishedAgo, over) {
            put(Object.assign({ id: id, state: "finished", status: "ok", percent: 100, phase: "add", eta_s: 0, rate_bps: 0,
                                bytes_done: 3200000000, bytes_added: 3200000000, started: now - finishedAgo - 300, finished: now - finishedAgo }, over))
        }

        function makeApp(w, h) {
            const app = createTemporaryObject(appComponent, host, { width: w ?? 1920, height: h ?? 1080 })
            verify(app, "the app was created")
            tryVerify(() => app.page !== null, 2000, "the first page is made")
            tryCompare(registerSpy, "count", 1)
            app.page.jobs.now = now
            return app
        }

        // The tab opened with the focus where the page takes it (Down from the pill goes to the page's first stop).
        function openImport(app) {
            keyClick(Qt.Key_PageDown)
            keyClick(Qt.Key_PageDown)
            compare(app.page.title, "Import")
            if (child(app, "tabBar").activeFocus)
                keyClick(Qt.Key_Down)
            return app.page
        }

        function child(app, name) {
            const item = findChild(app, name)
            verify(item, name + " exists")
            return item
        }

        function hintTexts(app) {
            return app.hints.map(h => h.text)
        }

        // The entries of the tab's list (jobs and captions), in order.
        function entries(app) {
            const repeater = child(app, "jobRepeater")
            const out = []
            for (let i = 0; i < repeater.count; ++i)
                out.push(repeater.itemAt(i))
            return out
        }

        function jobRows(app) {
            return entries(app).filter(e => e.objectName === "jobRow")
        }

        function lineOf(row) {
            return findChild(row, "jobLine").text
        }

        // ---- no drive, one drive -------------------------------------------------------------------

        // No drive and no job: the state panel with its own sentence (not the first run's), no button and no hint
        // but the tabs; the focus rests on the pill and Down finds nothing.
        function test_no_drive_and_no_job_is_the_empty_state() {
            const app = makeApp()
            openImport(app)
            tryCompare(app.page, "condition", "empty")
            compare(child(app, "stateSentence").text, "Plug in a USB drive with your game files. Every folder on it is searched, and nothing on it is run.")
            compare(child(app, "stateIcon").name, "usb")
            verify(!child(app, "stateButton").visible, "no button")
            for (const name of ["stateReason", "stateNote", "stateCaption", "stateDetail"])
                verify(!child(app, name).visible, name + " says nothing here")
            verify(!child(app, "driveRow").visible)
            compare(hintTexts(app).join("|"), "Tabs")
            verify(child(app, "tabBar").activeFocus, "the focus rests on the pill")
            keyClick(Qt.Key_Down)
            verify(child(app, "tabBar").activeFocus, "Down finds nothing")
        }

        // One drive: the row with its detail and chevron, focused, the hint says Import, no jobs label yet.
        function test_a_drive_shows_the_import_row_with_the_focus() {
            verify(RomsManage.mockFire("import-available", true))
            const app = makeApp()
            openImport(app)
            const row = child(app, "driveRow")
            tryVerify(() => row.visible && row.activeFocus, 2000, "the drive row has the focus")
            compare(app.page.condition, "ready")
            compare(row.label, "Import from USB")
            compare(row.detail, "A drive is plugged in. You choose what to copy.")
            compare(row.iconName, "usb")
            verify(findChild(row, "chevron").visible)
            verify(!child(app, "importsLabel").visible, "no job: no group label")
            compare(entries(app).length, 0)
            compare(hintTexts(app).join("|"), "Import|Tabs")
        }

        // What a refused StartImport says, by the word the door sent (04 §5.6 "Import").
        readonly property var refusals: [
            { status: "not-found", en: "The drive was unplugged.", tr: "Sürücü çıkarıldı." },
            { status: "rate-limited", en: "Wait a moment before importing again.", tr: "Yeniden içe aktarmadan önce biraz bekleyin." },
            { status: "not-allowed", en: "This profile can't import games.", tr: "Bu profil oyun içe aktaramaz." },
            { status: "failed", en: "Something went wrong. Try again.", tr: "Bir şeyler ters gitti. Yeniden deneyin." }
        ]

        // A held A asks the door once (the kit's rule, keySender sends the repeats); a second press while the sheet is
        // open is the door's "busy", a caption under the row.
        function test_a_held_a_starts_the_import_once() {
            verify(RomsManage.mockFire("import-available", true))
            const app = makeApp()
            openImport(app)
            const row = child(app, "driveRow")
            tryVerify(() => row.activeFocus)

            keySender.hold(host.Window.window, Qt.Key_Return, 5)
            tryCompare(startSpy, "count", 1)
            compare(startSpy.signalArguments[0][1], "ok")
            verify(RomsManage.mockOpenRequest() !== "", "the request is open")
            verify(!child(app, "driveCaption").visible)
            wait(50)
            compare(startSpy.count, 1, "five repeats of the hold add no call")

            keyClick(Qt.Key_Return)
            tryCompare(startSpy, "count", 2)
            tryVerify(() => child(app, "driveCaption").visible)
            compare(child(app, "driveCaption").text, "The game library is busy. Try again in a moment.")
            compare(child(app, "driveCaption").color, Theme.errorText)
            tryVerify(() => child(app, "driveCaption").y > row.y + row.height - 1, 2000, "under the row")
            verify(row.activeFocus, "the focus stays on the row")
        }

        // Every refusal of StartImport is a caption under the drive row, and a new ask clears it first.
        function test_a_refused_start_is_a_caption_under_the_drive_row() {
            verify(RomsManage.mockFire("import-available", true))
            const app = makeApp()
            openImport(app)
            const row = child(app, "driveRow")
            const caption = child(app, "driveCaption")
            tryVerify(() => row.activeFocus)
            for (const refusal of refusals) {
                const status = refusal.status
                startSpy.clear()
                RomsManage.mockFail("StartImport", status)
                keyClick(Qt.Key_Return)
                tryCompare(startSpy, "count", 1)
                tryVerify(() => caption.visible, 2000, status)
                compare(caption.text, refusal.en, status)
                hooks.setLanguage("tr")
                tryCompare(caption, "text", refusal.tr, 2000, status + " in Turkish")
                hooks.setLanguage("en")
                verify(row.activeFocus, status + ": the focus stays")
            }
            RomsManage.mockFail("StartImport", "")
            startSpy.clear()
            keyClick(Qt.Key_Return)
            tryCompare(startSpy, "count", 1)
            tryVerify(() => !caption.visible, 2000, "an accepted ask clears the caption")

            // The shell's sheet is answered afterwards: "not-found" (the drive went) is a caption, the player cancelling
            // the sheet and a good answer are not.
            verify(RomsManage.mockAnswer("cancelled"))
            wait(50)
            verify(!caption.visible, "cancelled is no refusal")
            keyClick(Qt.Key_Return)
            tryCompare(startSpy, "count", 2)
            verify(!RomsManage.mockAnswer("unavailable"), "an import never ends with it (Platform1.xml, ManageResponse)")
            verify(RomsManage.mockAnswer("not-found"))
            tryVerify(() => caption.visible, 2000, "not-found after the sheet")
            compare(caption.text, "The drive was unplugged.")
            hooks.setLanguage("tr")
            tryCompare(caption, "text", "Sürücü çıkarıldı.")
            hooks.setLanguage("en")
            // "busy" says which: another request of this app before the door took the call, a job that runs after it.
            keyClick(Qt.Key_Return)
            tryCompare(startSpy, "count", 3)
            verify(RomsManage.mockAnswer("busy"))
            tryCompare(caption, "text", "The game library is busy with another job. Try again when it is done.")
            RomsManage.mockFail("StartImport", "busy")
            keyClick(Qt.Key_Return)
            tryCompare(caption, "text", "The game library is busy. Try again in a moment.")
        }

        // A red caption means this drive just refused: it goes with the drive (and a new one starts clean), and the
        // tab entered again does not show the last visit's.
        function test_a_refusal_does_not_outlive_its_drive_or_its_visit() {
            verify(RomsManage.mockFire("import-available", true))
            const app = makeApp()
            openImport(app)
            const row = child(app, "driveRow")
            const caption = child(app, "driveCaption")
            const library = app.page.library
            tryVerify(() => row.activeFocus)
            RomsManage.mockFail("StartImport", "failed")
            keyClick(Qt.Key_Return)
            tryVerify(() => caption.visible)

            verify(RomsManage.mockFire("import-available", false))
            tryCompare(library, "importProblem", "", 2000, "the drive went: the refusal went")
            verify(!caption.visible)
            verify(RomsManage.mockFire("import-available", true))
            tryVerify(() => row.visible)
            verify(!caption.visible, "the next drive starts clean")

            keyClick(Qt.Key_Down)       // the focus had gone to the pill with the row
            tryVerify(() => row.activeFocus)
            keyClick(Qt.Key_Return)
            tryVerify(() => caption.visible)
            keyClick(Qt.Key_Up)
            verify(child(app, "tabBar").activeFocus)
            keyClick(Qt.Key_PageUp)
            verify(app.page.title !== "Import", "left the tab")
            compare(library.importProblem, "failed", "leaving keeps it")
            keyClick(Qt.Key_PageDown)
            compare(app.page.title, "Import")
            compare(library.importProblem, "", "the tab entered again starts clean")
            verify(!child(app, "driveCaption").visible)
        }

        // ---- the jobs ------------------------------------------------------------------------------

        // A job that runs: the drive's label, the line with the sizes, rate and time left, the bar and the percent.
        function test_a_running_job_shows_label_line_bar_and_percent() {
            put({})
            const app = makeApp()
            openImport(app)
            const row = jobRows(app)[0]
            verify(row, "a job row")
            tryVerify(() => row.activeFocus, 2000, "no drive: the first job has the focus")
            compare(findChild(row, "jobTitle").text, "SANDISK")
            compare(lineOf(row), "Copying · 1.2 GB of 3.2 GB · 38 MB/s · 1 min left")
            compare(findChild(row, "jobPercent").text, "38 %")
            verify(findChild(row, "jobPercent").visible)
            verify(findChild(row, "jobBar").visible)
            fuzzyCompare(findChild(row, "jobBar").value, 0.38, 0.001)
            compare(findChild(row, "jobGlyph").name, "usb")
            verify(child(app, "importsLabel").visible)
            compare(child(app, "importsLabel").text, "Imports")
            compare(hintTexts(app).join("|"), "Cancel import|Tabs", "it copies: it can be stopped")
            fuzzyCompare(row.height, 140, 0.5)
            fuzzyCompare(row.width, 1200, 0.5)
        }

        // "Looking at the drive…" is the phase "scan" alone, with an empty bar and no percent; a copy that has nothing yet is
        // a copy (RUY-1877), and "add" is the last step; rate and time left are left out at 0; a job whose size is not known
        // says what it has; a job of another profile says so.
        function test_the_line_follows_the_figures() {
            reading({ bytes_total: 3200000000 })
            const app = makeApp()
            openImport(app)
            const row = jobRows(app)[0]
            compare(lineOf(row), "Looking at the drive…")
            verify(!findChild(row, "jobPercent").visible, "no percent")
            compare(findChild(row, "jobBar").value, 0)
            verify(findChild(row, "jobBar").visible, "the bar is there, empty")

            put({ phase: "scan", percent: 50 })
            tryCompare(row, "line", "Looking at the drive…")
            verify(!findChild(row, "jobPercent").visible)
            compare(findChild(row, "jobBar").value, 0)

            put({ phase: "copy", percent: 50, rate_bps: 0, eta_s: 0 })
            tryCompare(row, "line", "Copying · 1.2 GB of 3.2 GB")
            compare(findChild(row, "jobPercent").text, "50 %")

            put({ percent: 0, bytes_done: 0, rate_bps: 0, eta_s: 0 })
            tryCompare(row, "line", "Copying · 0 bytes of 3.2 GB")
            compare(findChild(row, "jobPercent").text, "0 %")

            put({ percent: 0, bytes_total: 0, eta_s: 0 })
            tryCompare(row, "line", "Copying · 1.2 GB · 38 MB/s")
            verify(!findChild(row, "jobPercent").visible, "a share of a size not known is none")

            adding()
            tryCompare(row, "line", "Adding to your library…")
            compare(findChild(row, "jobPercent").text, "99 %")
            fuzzyCompare(findChild(row, "jobBar").value, 0.99, 0.001)

            put({ phase: "verify", percent: 50 })
            tryCompare(row, "line", "Working…", 5000, "a phase of a later version: it runs, no word says at what")
            compare(findChild(row, "jobPercent").text, "50 %")

            put({ mine: false, percent: 38 })
            tryCompare(row, "line", "Copying · 1.2 GB of 3.2 GB · 38 MB/s · 1 min left · another profile started it")

            put({ title: "", mine: true, eta_s: 45, rate_bps: 1500000 })
            tryCompare(row, "line", "Copying · 1.2 GB of 3.2 GB · 1.5 MB/s · 45 s left")
            compare(findChild(row, "jobTitle").text, "USB drive", "a drive with no label")
        }

        // The jobs that run come first, newest first, then the last five that ended, newest first.
        function test_the_list_keeps_what_runs_then_the_last_five_that_ended() {
            for (let i = 0; i < 7; ++i)
                ended("done" + i, 3600 * (i + 1))        // done0 ended an hour ago, done6 seven hours ago
            put({ id: "old", started: now - 600 })
            put({ id: "new", started: now - 60 })
            const app = makeApp()
            openImport(app)
            compare(jobRows(app).map(r => r.model.jobId).join(","), "new,old,done0,done1,done2,done3,done4")
            tryVerify(() => jobRows(app)[0].activeFocus, 2000, "the first job that runs has the focus")

            // A job that ends moves down among the finished ones, in place of the oldest.
            ended("old", 30)
            tryVerify(() => jobRows(app).map(r => r.model.jobId).join(",") === "new,old,done0,done1,done2,done3")
            ended("done9", 100, { started: now - 800 })
            tryVerify(() => jobRows(app).map(r => r.model.jobId).join(",") === "new,old,done9,done0,done1,done2", 2000, "still five that ended")
        }

        // How long ago, read against a fixed clock: just now, minutes, hours today, yesterday, days.
        function test_the_age_of_a_finished_job_is_in_plain_words() {
            const app = makeApp()
            const jobs = app.page.jobs
            compare(jobs.ago(now - 20, now), "just now")
            compare(jobs.ago(now - 300, now), "5 min ago")
            compare(jobs.ago(now - 60, now), "1 min ago")
            compare(jobs.ago(now - 3300, now), "55 min ago")
            compare(jobs.ago(now - 7200, now), "2 h ago")
            compare(jobs.ago(midnight + 60, now), "13 h ago")
            compare(jobs.ago(midnight - 3600, now), "yesterday")
            compare(jobs.ago(midnight - 86400 - 3600, now), "2 days ago")
            compare(jobs.ago(midnight - 5 * 86400 + 60, now), "5 days ago")
            hooks.setLanguage("tr")
            compare(jobs.ago(now - 300, now), "5 dk önce")
            compare(jobs.ago(midnight - 3600, now), "dün")
            compare(jobs.ago(now - 7200, now), "2 sa önce")
            compare(jobs.ago(midnight - 3 * 86400 + 60, now), "3 gün önce")
            compare(jobs.ago(now - 20, now), "şimdi")
        }

        // The size of a job that ended ok is what came in: not the refused files, nothing for nothing (RUY-1877).
        function test_a_finished_job_says_the_size_that_came_in() {
            ended("some", 300, { bytes_done: 7800000000, bytes_total: 7800000000, bytes_added: 1200000000, added: 1, problems: 1 })
            ended("none", 600, { bytes_done: 7800000000, bytes_total: 7800000000, bytes_added: 0, added: 0, problems: 1 })
            const app = makeApp()
            openImport(app)
            compare(jobRows(app).map(lineOf), ["Done · 1.2 GB · 5 min ago", "Done · 10 min ago"])
        }

        // A job that ended ok, one that was cancelled, one that failed: the glyph and the line of each.
        function test_a_finished_job_says_how_it_ended() {
            ended("ok", 300)
            ended("cancelled", 16 * 3600, { status: "cancelled", bytes_done: 100 })    // 22:00 the day before
            ended("failed", 600, { status: "failed", reason: "no-space" })
            const app = makeApp()
            openImport(app)
            const rows = jobRows(app)
            compare(rows.map(r => r.model.jobId).join(","), "ok,failed,cancelled")
            compare(lineOf(rows[0]), "Done · 3.2 GB · 5 min ago")
            compare(findChild(rows[0], "jobGlyph").name, "check_circle")
            verify(findChild(rows[0], "jobGlyph").filled)
            compare(lineOf(rows[1]), "There is not enough space on this console.")
            compare(findChild(rows[1], "jobGlyph").name, "warning")
            compare(findChild(rows[1], "jobGlyph").color, Theme.warningText)
            compare(lineOf(rows[2]), "Cancelled · yesterday")
            compare(findChild(rows[2], "jobGlyph").name, "info")
            for (const row of rows) {
                verify(!findChild(row, "jobBar").visible, "no bar once it ended")
                verify(!findChild(row, "jobPercent").visible, "no percent once it ended")
            }
        }

        // Every named problem has its sentence; a word this app does not know reads as the stage that failed, never as
        // the word itself.
        function test_a_failed_job_names_its_problem() {
            put({ state: "finished", status: "failed", reason: "interrupted", percent: 0, finished: now - 60 })
            const app = makeApp()
            openImport(app)
            const row = jobRows(app)[0]
            const words = {
                "interrupted": "The import was interrupted. Start it again.",
                "no-space": "There is not enough space on this console.",
                "bad-archive": "A zip or 7z file on the drive is damaged.",
                "stage-failed": "Some files could not be copied. Try again.",
                "drive-unreadable": "The drive could not be read. Check it and try again.",
                "helper-failed": "The game library had a problem. Try again.",
                "collection-failed": "The game library had a problem. Try again.",
                "something-new": "Some files could not be copied. Try again.",
                "": "Some files could not be copied. Try again."
            }
            for (const reason of Object.keys(words)) {
                put({ state: "finished", status: "failed", reason: reason, percent: 0, finished: now - 60 })
                tryCompare(row, "line", words[reason], 2000, "reason '" + reason + "'")
            }
            hooks.setLanguage("tr")
            put({ state: "finished", status: "failed", reason: "bad-archive", percent: 0, finished: now - 60 })
            tryCompare(row, "line", "Sürücüdeki bir zip ya da 7z dosyası bozuk.")
            put({ state: "finished", status: "failed", reason: "interrupted", percent: 0, finished: now - 60 })
            tryCompare(row, "line", "İçe aktarma yarıda kesildi. Yeniden başlatın.")
        }

        // A job started by the first run's button shows on this tab: the jobs are the app's, not the page's.
        function test_a_job_started_from_the_first_run_shows_on_the_import_tab() {
            RomsManage.mockClear()
            verify(RomsManage.mockFire("import-available", true))
            const app = makeApp()
            const button = child(app, "stateButton")
            tryVerify(() => button.activeFocus && !button.dimmed)
            keyClick(Qt.Key_Return)
            tryVerify(() => RomsManage.mockOpenRequest() !== "")
            verify(RomsManage.mockAnswer("ok"))
            tryVerify(() => app.page.jobs.list.length === 1)
            openImport(app)
            const rows = jobRows(app)
            compare(rows.length, 1)
            compare(findChild(rows[0], "jobTitle").text, "USB drive")
            compare(lineOf(rows[0]), "Looking at the drive…")
        }

        // The answer that names a job the list does not know reads the list again; one it knows does not.
        function test_a_response_that_names_an_unknown_job_reads_the_list_again() {
            const app = makeApp()
            tryCompare(listSpy, "count", 1)
            RomsManage.manageResponse("r1", "ok", "")
            wait(30)
            compare(listSpy.count, 1, "no job named: no call")
            RomsManage.manageResponse("r2", "ok", "elsewhere")
            tryCompare(listSpy, "count", 2)
            put({ id: "known" })
            tryVerify(() => app.page.jobs.find("known") !== null)
            RomsManage.manageResponse("r3", "ok", "known")
            wait(30)
            compare(listSpy.count, 2, "a known job: no call")
        }

        // A job that moves on does not cost the focus: its row is the same item, with the focus, before and after.
        function test_progress_keeps_the_row_and_its_focus() {
            put({ id: "a", started: now - 100 })
            put({ id: "b", started: now - 200 })
            const app = makeApp()
            openImport(app)
            const rows = jobRows(app)
            tryVerify(() => rows[0].activeFocus)
            keyClick(Qt.Key_Down)
            verify(rows[1].activeFocus, "the second job")
            for (let i = 1; i <= 5; ++i)
                put({ id: "b", started: now - 200, percent: 38 + i * 10, bytes_done: 1200000000 + i * 100000000 })
            tryCompare(findChild(rows[1], "jobPercent"), "text", "88 %")
            compare(jobRows(app)[1], rows[1], "the same row item")
            verify(rows[1].activeFocus, "the focus stayed")

            // It ends: it moves below the one that runs, and keeps the focus.
            put({ id: "a", state: "finished", status: "ok", percent: 100, finished: now - 5, started: now - 100 })
            tryVerify(() => jobRows(app).map(r => r.model.jobId).join(",") === "b,a")
            compare(jobRows(app)[0], rows[1], "b is first now, the same item")
            verify(rows[1].activeFocus)
            compare(hintTexts(app).join("|"), "Cancel import|Tabs", "a job that copies can be cancelled")
        }

        // ---- cancel ---------------------------------------------------------------------------------

        // A on a job that is being scanned opens the card with Keep importing focused; Back and Keep close it with nothing
        // asked; only Cancel import calls CancelJob, and the job then shows as cancelled with the focus where it was.
        function test_cancel_asks_first_and_only_cancel_import_sends_it() {
            reading()
            const app = makeApp()
            openImport(app)
            const row = jobRows(app)[0]
            tryVerify(() => row.activeFocus)
            const dialog = child(app, "cancelDialog")
            verify(!dialog.shown)

            keyClick(Qt.Key_Return)
            tryVerify(() => dialog.shown)
            verify(child(app, "keepImporting").activeFocus, "Keep importing has the focus")
            compare(child(app, "cancelTitle").text, "Cancel this import?")
            compare(child(app, "cancelDetail").text, "If you cancel now, no game from SANDISK is added.")
            compare(child(app, "keepImportingLabel").text, "Keep importing")
            compare(child(app, "cancelImportLabel").text, "Cancel import")
            compare(hintTexts(app).join("|"), "Select|Back", "the card's hints, no tabs")
            compare(dialog.parent, child(app, "dialogLayer"), "over everything")

            keyClick(Qt.Key_PageDown)
            compare(app.page.title, "Import", "the tabs do not move under the card")
            keyClick(Qt.Key_Up)
            verify(child(app, "keepImporting").activeFocus, "nor does Up reach the pill")

            keyClick(Qt.Key_Escape)                              // Back
            tryVerify(() => !dialog.shown)
            verify(row.activeFocus, "Back returns the focus to the job")
            compare(cancelSpy.count, 0, "nothing was asked")
            compare(hintTexts(app).join("|"), "Cancel import|Tabs")

            keyClick(Qt.Key_Return)
            tryVerify(() => dialog.shown)
            keyClick(Qt.Key_Return)                               // A on Keep importing
            tryVerify(() => !dialog.shown)
            verify(row.activeFocus)
            compare(cancelSpy.count, 0, "Keep importing asks nothing")
            verify(row.running)

            keyClick(Qt.Key_Return)
            tryVerify(() => dialog.shown)
            keyClick(Qt.Key_Right)
            verify(child(app, "cancelImport").activeFocus)
            keyClick(Qt.Key_Left)
            verify(child(app, "keepImporting").activeFocus)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)                               // A on Cancel import
            tryVerify(() => !dialog.shown)
            tryCompare(cancelSpy, "count", 1)
            compare(cancelSpy.signalArguments[0][1], "ok")
            tryVerify(() => !row.running, 2000, "the job is cancelled")
            compare(lineOf(row), "Cancelled")
            compare(findChild(row, "jobGlyph").name, "info")
            verify(row.activeFocus, "the focus stays on the job")
            verify(!findChild(app, "jobCaption"), "no refusal")
            compare(hintTexts(app).join("|"), "Tabs", "a job that ended has no verb")
        }

        // A held A on the job opens the card; its repeats land on Keep importing and fire nothing, and a held A on
        // Cancel import acts once.
        function test_a_held_a_fires_nothing_in_the_card_the_first_time() {
            reading()
            const app = makeApp()
            openImport(app)
            const row = jobRows(app)[0]
            tryVerify(() => row.activeFocus)
            const dialog = child(app, "cancelDialog")
            const win = host.Window.window

            keySender.press(win, Qt.Key_Return, true)           // repeats alone on the job open no card
            keySender.press(win, Qt.Key_Enter, true)
            keySender.release(win, Qt.Key_Return)
            wait(50)
            verify(!dialog.shown, "repeats alone do not open the card")

            keySender.hold(win, Qt.Key_Return, 6)
            tryVerify(() => dialog.shown)
            verify(child(app, "keepImporting").activeFocus, "the card opened on Keep importing")
            wait(50)
            verify(dialog.shown, "the repeats of the press that opened it chose nothing")
            compare(cancelSpy.count, 0)

            keySender.press(win, Qt.Key_Return, true)           // repeats alone on Keep importing close nothing
            keySender.release(win, Qt.Key_Return)
            wait(50)
            verify(dialog.shown, "repeats alone do not choose Keep importing")

            keyClick(Qt.Key_Right)
            verify(child(app, "cancelImport").activeFocus)
            keySender.press(win, Qt.Key_Return, true)           // repeats alone, as a held A that came from before
            keySender.press(win, Qt.Key_Enter, true)
            keySender.release(win, Qt.Key_Return)
            wait(50)
            verify(dialog.shown, "repeats alone do not cancel the import")
            compare(cancelSpy.count, 0)

            keySender.hold(win, Qt.Key_Return, 5)               // A held on Cancel import: one call
            tryVerify(() => !dialog.shown)
            tryCompare(cancelSpy, "count", 1)
            wait(50)
            compare(cancelSpy.count, 1, "one call for the whole hold")
        }

        // Accept on a job that ended does nothing, and the hint bar does not offer it.
        function test_a_finished_job_has_no_verb() {
            ended("done", 300)
            const app = makeApp()
            openImport(app)
            const row = jobRows(app)[0]
            tryVerify(() => row.activeFocus)
            compare(hintTexts(app).join("|"), "Tabs")
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Enter)
            wait(50)
            verify(!child(app, "cancelDialog").shown, "no card")
            compare(cancelSpy.count, 0)
            verify(row.activeFocus)
        }

        // A profile that did not start the import (and is no admin) is refused: a caption under that job's row, the card
        // closed, the job untouched. From then on no job of another profile offers Cancel (RUY-1593); its own does.
        function test_a_refused_cancel_is_a_caption_under_the_job() {
            reading({ mine: false })
            reading({ id: "j2", started: now - 900, mine: false })
            verify(RomsManage.mockRole("standard"))
            const app = makeApp()
            openImport(app)
            const row = jobRows(app)[0]
            tryVerify(() => row.activeFocus)
            compare(lineOf(row), "Looking at the drive… · another profile started it")
            keyClick(Qt.Key_Return)
            tryVerify(() => child(app, "cancelDialog").shown)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(cancelSpy, "count", 1)
            compare(cancelSpy.signalArguments[0][1], "not-allowed")
            const caption = child(app, "jobCaption")
            tryVerify(() => caption.visible)
            compare(caption.text, "Only the profile that started this import, or an admin, can cancel it.")
            compare(caption.color, Theme.errorText)
            verify(!child(app, "cancelDialog").shown, "the card is closed")
            verify(row.running, "the job is untouched")
            verify(row.activeFocus, "the focus is on the job")
            compare(entries(app).map(e => e.objectName).join(","), "jobRow,jobCaption,jobRow", "the caption stands between its job and the next")
            verify(caption.y >= row.y + row.height - 1, "under the row")

            // The refusal told this profile it is no admin: A over another profile's job has no verb, and does nothing.
            compare(hintTexts(app).join("|"), "Tabs")
            keyClick(Qt.Key_Return)
            verify(!child(app, "cancelDialog").shown)
            keyClick(Qt.Key_Down)
            verify(jobRows(app)[1].activeFocus, "the caption takes no focus")
            compare(hintTexts(app).join("|"), "Tabs", "nor on the other job of another profile")
            keyClick(Qt.Key_Return)
            verify(!child(app, "cancelDialog").shown)
            compare(cancelSpy.count, 1, "nothing more was asked")

            // Its own job still offers it.
            reading({ id: "j2", started: now - 900, mine: true })
            tryCompare(jobRows(app)[1].model, "mine", true)
            tryVerify(() => hintTexts(app).join("|") === "Cancel import|Tabs")
            keyClick(Qt.Key_Return)
            tryVerify(() => child(app, "cancelDialog").shown)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !child(app, "cancelDialog").shown)

            // The job ending removes its caption.
            put({ mine: false, state: "finished", status: "ok", percent: 100, finished: now - 5 })
            tryVerify(() => !findChild(app, "jobCaption"))
        }

        // "Not found" means the job is gone: the list is read again, no caption. Any other status is one sentence.
        function test_a_cancel_that_finds_no_job_refreshes_and_other_failures_are_one_sentence() {
            reading()
            const app = makeApp()
            openImport(app)
            const row = jobRows(app)[0]
            tryVerify(() => row.activeFocus)
            tryCompare(listSpy, "count", 1)

            RomsManage.mockFail("CancelJob", "not-found")
            keyClick(Qt.Key_Return)
            tryVerify(() => child(app, "cancelDialog").shown)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(cancelSpy, "count", 1)
            tryCompare(listSpy, "count", 2)
            verify(!findChild(app, "jobCaption"), "no caption")

            for (const status of ["failed", "rate-limited", "busy"]) {
                cancelSpy.clear()
                RomsManage.mockFail("CancelJob", status)
                keyClick(Qt.Key_Return)
                tryVerify(() => child(app, "cancelDialog").shown)
                keyClick(Qt.Key_Right)
                keyClick(Qt.Key_Return)
                tryCompare(cancelSpy, "count", 1)
                tryVerify(() => findChild(app, "jobCaption") && findChild(app, "jobCaption").visible, 2000, status)
                compare(child(app, "jobCaption").text, "Something went wrong. Try again.", status)
                verify(row.activeFocus, status + ": the focus is on the job")
                verify(row.running, status + ": the job is untouched")
            }
        }

        // Once the games are put into the library the job cannot be stopped: no hint, and A opens no card (RUY-1593).
        function test_a_job_that_adds_its_games_offers_no_cancel() {
            adding()
            const app = makeApp()
            openImport(app)
            const row = jobRows(app)[0]
            tryVerify(() => row.activeFocus)
            compare(hintTexts(app).join("|"), "Tabs")
            keyClick(Qt.Key_Return)
            verify(!child(app, "cancelDialog").shown, "no card")
            compare(cancelSpy.count, 0)
            verify(row.activeFocus)
        }

        // The copy starts while the card is open: the job can still be stopped, so the card stays and asks. Its games are
        // added: the card closes by itself, nothing is asked, the focus is on that row.
        function test_the_card_closes_when_its_job_adds_its_games() {
            reading()
            const app = makeApp()
            openImport(app)
            const row = jobRows(app)[0]
            tryVerify(() => row.activeFocus)
            compare(hintTexts(app).join("|"), "Cancel import|Tabs")
            const dialog = child(app, "cancelDialog")
            keyClick(Qt.Key_Return)
            tryVerify(() => dialog.shown)
            keyClick(Qt.Key_Right)
            put({ percent: 1, bytes_done: 30000000 })
            wait(50)
            verify(dialog.shown, "the copy started: the card stays")
            verify(child(app, "cancelImport").activeFocus)
            adding()
            tryVerify(() => !dialog.shown, 2000, "it is too late: the card closes")
            tryVerify(() => row.activeFocus, 2000, "the focus lands on that job's row")
            compare(cancelSpy.count, 0, "nothing was asked")
            compare(hintTexts(app).join("|"), "Tabs")
        }

        // The job ends while the card is open: the card closes by itself, nothing is asked, the focus is on that row.
        function test_the_card_closes_when_its_job_ends() {
            reading()
            reading({ id: "j2", started: now - 900 })
            const app = makeApp()
            openImport(app)
            const rows = jobRows(app)
            tryVerify(() => rows[0].activeFocus)
            const dialog = child(app, "cancelDialog")
            keyClick(Qt.Key_Return)
            tryVerify(() => dialog.shown)
            verify(child(app, "keepImporting").activeFocus)
            keyClick(Qt.Key_Right)

            put({ id: "j2", state: "finished", status: "ok", percent: 100, finished: now - 3, started: now - 900 })
            wait(50)
            verify(dialog.shown, "another job ended: the card stays")

            put({ state: "finished", status: "ok", percent: 100, finished: now - 2 })
            tryVerify(() => !dialog.shown, 2000, "its job ended: the card closes")
            tryVerify(() => rows[0].activeFocus, 2000, "the focus lands on that job's row")
            compare(cancelSpy.count, 0, "nothing was asked")
            compare(hintTexts(app).join("|"), "Tabs")
        }

        // A drive plugged in or out while the tab is open adds or takes away its row without moving the focus off a job.
        function test_a_drive_comes_and_goes_without_moving_the_focus_off_a_job() {
            reading()
            reading({ id: "j2", started: now - 900 })
            const app = makeApp()
            openImport(app)
            const rows = jobRows(app)
            tryVerify(() => rows[0].activeFocus)
            keyClick(Qt.Key_Down)
            verify(rows[1].activeFocus)
            const drive = child(app, "driveRow")
            verify(!drive.visible)

            verify(RomsManage.mockFire("import-available", true))
            tryVerify(() => drive.visible)
            verify(rows[1].activeFocus, "the drive row appeared above: the focus stays on the job")
            compare(hintTexts(app).join("|"), "Cancel import|Tabs")
            keyClick(Qt.Key_Up)
            verify(rows[0].activeFocus)
            keyClick(Qt.Key_Up)
            verify(drive.activeFocus, "Up reaches the new first row")
            compare(hintTexts(app).join("|"), "Import|Tabs")

            verify(RomsManage.mockFire("import-available", false))
            tryVerify(() => !drive.visible)
            tryVerify(() => rows[0].activeFocus, 2000, "the focused drive row went: the first job has the focus")

            verify(RomsManage.mockFire("import-available", true))
            tryVerify(() => drive.visible)
            keyClick(Qt.Key_Up)
            verify(drive.activeFocus, "and Up from the first job reaches it")
        }

        // The focused drive row goes and no job is there: the state panel, and the focus on the pill.
        function test_the_last_drive_going_leaves_the_focus_on_the_pill() {
            verify(RomsManage.mockFire("import-available", true))
            const app = makeApp()
            openImport(app)
            const drive = child(app, "driveRow")
            tryVerify(() => drive.activeFocus)
            verify(RomsManage.mockFire("import-available", false))
            tryCompare(app.page, "condition", "empty")
            tryVerify(() => child(app, "tabBar").activeFocus, 2000, "the pill has the focus")
            compare(hintTexts(app).join("|"), "Tabs")

            verify(RomsManage.mockFire("import-available", true))
            tryCompare(app.page, "condition", "ready")
            verify(child(app, "tabBar").activeFocus, "the pill keeps the focus")
            keyClick(Qt.Key_Down)
            verify(drive.activeFocus, "Down finds the drive row")
        }

        // ---- the keys -------------------------------------------------------------------------------

        // Up from the first row goes to the pill and Down returns to that row; LB/RB step the tabs from a row.
        function test_up_goes_to_the_pill_and_down_returns() {
            verify(RomsManage.mockFire("import-available", true))
            put({})
            const app = makeApp()
            openImport(app)
            const drive = child(app, "driveRow")
            const row = jobRows(app)[0]
            tryVerify(() => drive.activeFocus)
            keyClick(Qt.Key_Down)
            verify(row.activeFocus)
            keyClick(Qt.Key_Down)
            verify(row.activeFocus, "the last row: Down stays")
            keyClick(Qt.Key_Up)
            verify(drive.activeFocus)
            keyClick(Qt.Key_Up)
            verify(child(app, "tabBar").activeFocus, "Up from the first row reaches the pill")
            keyClick(Qt.Key_Down)
            verify(drive.activeFocus, "Down returns")

            keyClick(Qt.Key_PageDown)
            compare(app.page.title, "Settings", "RB from a row")
            keyClick(Qt.Key_PageUp)
            compare(app.page.title, "Import")

            // With no drive the first job is the first stop.
            verify(RomsManage.mockFire("import-available", false))
            tryVerify(() => !child(app, "driveRow").visible)
            tryVerify(() => jobRows(app)[0].activeFocus || child(app, "tabBar").activeFocus)
            child(app, "tabBar").forceActiveFocus()
            keyClick(Qt.Key_Down)
            verify(jobRows(app)[0].activeFocus)
            keyClick(Qt.Key_Up)
            verify(child(app, "tabBar").activeFocus, "Up from the first job reaches the pill")
        }

        // Back at the tab root does nothing here too (the pane takes it, the page does not leave).
        function test_back_does_nothing_at_the_root() {
            reading({})
            const app = makeApp()
            openImport(app)
            const row = jobRows(app)[0]
            tryVerify(() => row.activeFocus)
            const page = app.page
            const backs = soundLog.backs()
            for (const key of [Qt.Key_Escape, Qt.Key_Backspace, Qt.Key_Left]) {
                keyClick(key)
                compare(app.page, page)
                verify(row.activeFocus, "the focus stays after key " + key)
                compare(soundLog.backs(), backs, "silent: nothing is left (key " + key + ")")
            }
            verify(!child(app, "cancelDialog").shown)
            // Where Back does something it sounds.
            keyClick(Qt.Key_Return)
            tryVerify(() => child(app, "cancelDialog").shown)
            keyClick(Qt.Key_Escape)
            compare(soundLog.backs(), backs + 1)
        }

        // ---- other kinds of job, the list that is not known, the card without a label ----------------

        // The door's jobs include the collection's moves (kind "rom-move") and checks ("rom-check"): they are no import. Not a row, not the drive
        // row's company, not the end of the empty state; the imports beside them are as they were.
        function test_a_move_job_is_no_import() {
            put({ id: "m1", kind: "rom-move", title: "Move to the big disk" })
            const app = makeApp()
            tryCompare(app.page.jobs, "loaded", true)
            openImport(app)
            compare(app.page.condition, "empty", "a move on the door's list is no import: the empty state stays")
            compare(entries(app).length, 0)
            compare(app.page.jobs.list.length, 0)

            put({ id: "m2", kind: "rom-move", title: "Move again", started: now - 10 })
            put({ id: "c1", kind: "rom-check", title: "The big disk", phase: "scan", started: now - 5 })
            put({ id: "j1" })
            put({ id: "m1", kind: "rom-move", state: "finished", status: "ok", percent: 100, finished: now - 60 })
            tryVerify(() => app.page.jobs.list.length === 1)
            tryCompare(app.page, "condition", "ready")
            const rows = jobRows(app)
            compare(rows.length, 1)
            compare(rows[0].model.jobId, "j1")
            compare(rows[0].model.kind, "rom-import", "the record keeps its kind")
            compare(entries(app).length, 1, "no row, no caption for a move")
        }

        // The list is not known before ListJobs answered: no empty state (the tab does not flash a sentence that is
        // not true yet), then the answer says which.
        function test_nothing_is_said_before_the_list_is_known() {
            const app = makeApp()
            openImport(app)
            const jobs = app.page.jobs
            tryCompare(jobs, "loaded", true)
            compare(app.page.condition, "empty")
            jobs.loaded = false
            compare(app.page.condition, "ready", "the list is not known: no empty state")
            verify(!child(app, "stateSentence").visible)
            jobs.loaded = true
            compare(app.page.condition, "empty")
            verify(child(app, "stateSentence").visible)
        }

        // A ListJobs that failed is the frame's failed state: its sentence, the status word, Try again, which asks the
        // jobs again (and the library); a good answer brings the tab back.
        function test_a_failed_list_is_the_failed_state_and_try_again_asks_again() {
            RomsManage.mockFail("ListJobs", "failed")
            put({})
            const app = makeApp()
            openImport(app)
            tryCompare(app.page, "condition", "failed")
            compare(child(app, "stateSentence").text, "ROM Manager can't reach your game library.")
            compare(child(app, "stateDetail").text, "Details: failed")
            compare(hintTexts(app).join("|"), "Try again|Tabs")
            const button = child(app, "stateButton")
            tryVerify(() => button.activeFocus)
            compare(app.page.jobs.list.length, 0)

            RomsManage.mockFail("ListJobs", "")
            const asked = listSpy.count
            keyClick(Qt.Key_Return)
            tryCompare(app.page, "condition", "ready")
            verify(listSpy.count > asked, "Try again asked ListJobs")
            compare(jobRows(app).length, 1)
            tryVerify(() => jobRows(app)[0].activeFocus, 2000, "the focus is on the first row")
        }

        // A reply to a ListJobs that is not the newest call's is dropped: a stale failure blanks nothing.
        function test_a_reply_to_an_older_list_call_is_dropped() {
            put({})
            const app = makeApp()
            openImport(app)
            const jobs = app.page.jobs
            tryCompare(jobs, "loaded", true)
            compare(jobs.list.length, 1)
            listSpy.clear()
            RomsManage.mockFail("ListJobs", "failed")
            const stale = RomsManage.listJobs()
            verify(stale !== jobs.listCall, "a call the jobs did not make")
            tryCompare(listSpy, "count", 1)
            compare(listSpy.signalArguments[0][1], "failed")
            wait(50)
            compare(jobs.list.length, 1, "the stale failure left the list")
            verify(!jobs.failed)
            compare(app.page.condition, "ready")
        }

        // A drive with no label: the card says "the drive", in both languages (no "USB sürücü sürücüsünden").
        function test_the_card_for_a_drive_without_a_label_says_the_drive() {
            reading({ title: "" })
            const app = makeApp()
            openImport(app)
            const row = jobRows(app)[0]
            tryVerify(() => row.activeFocus)
            compare(findChild(row, "jobTitle").text, "USB drive", "the row names it anyway")
            keyClick(Qt.Key_Return)
            tryVerify(() => child(app, "cancelDialog").shown)
            compare(child(app, "cancelDetail").text, "If you cancel now, no game from the drive is added.")
            hooks.setLanguage("tr")
            tryCompare(child(app, "cancelDetail"), "text", "Şimdi iptal ederseniz sürücüden hiçbir oyun eklenmez.")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !child(app, "cancelDialog").shown)
        }

        // ---- the frame's states and Turkish -----------------------------------------------------------

        function test_the_failed_state_covers_the_tab() {
            RomsManage.mockFail("ListSystems", "failed")
            const app = makeApp()
            openImport(app)
            compare(app.page.condition, "failed")
            compare(child(app, "stateSentence").text, "ROM Manager can't reach your game library.")
            compare(hintTexts(app).join("|"), "Try again|Tabs")
        }

        function test_the_not_allowed_state_covers_the_tab() {
            RomsManage.mockRole("guest")
            const app = makeApp()
            openImport(app)
            compare(app.page.condition, "not-allowed")
            compare(child(app, "stateSentence").text, "This profile can't use ROM Manager.")
            verify(child(app, "tabBar").activeFocus)
            compare(hintTexts(app).join("|"), "Tabs")
        }

        function test_the_tab_speaks_turkish() {
            verify(RomsManage.mockFire("import-available", true))
            put({})
            reading({ id: "j2", started: now - 900, mine: false })
            ended("j3", 300)
            ended("j4", 600, { status: "cancelled" })
            const app = makeApp()
            openImport(app)
            hooks.setLanguage("tr")
            const drive = child(app, "driveRow")
            tryCompare(drive, "label", "USB’den içe aktar")
            compare(drive.detail, "Bir sürücü takılı. Neyin kopyalanacağını siz seçersiniz.")
            tryCompare(child(app, "importsLabel"), "text", "İçe aktarmalar")
            const rows = jobRows(app)
            compare(lineOf(rows[0]), "Kopyalanıyor · 3,2 GB’ın 1,2 GB’ı · 38 MB/sn · 1 dk kaldı")
            compare(findChild(rows[0], "jobPercent").text, "%38")
            compare(lineOf(rows[1]), "Sürücüye bakılıyor… · başka bir profil başlattı")
            compare(lineOf(rows[2]), "Bitti · 3,2 GB · 5 dk önce")
            compare(lineOf(rows[3]), "İptal edildi · 10 dk önce")
            compare(hintTexts(app).join("|"), "İçe aktar|Sekmeler")
            tryVerify(() => drive.activeFocus)
            keyClick(Qt.Key_Down)
            compare(hintTexts(app).join("|"), "İçe aktarmayı iptal et|Sekmeler", "the job that copies")
            keyClick(Qt.Key_Down)
            compare(hintTexts(app).join("|"), "İçe aktarmayı iptal et|Sekmeler")
            keyClick(Qt.Key_Return)
            tryVerify(() => child(app, "cancelDialog").shown)
            compare(child(app, "cancelTitle").text, "Bu içe aktarma iptal edilsin mi?")
            compare(child(app, "cancelDetail").text, "Şimdi iptal ederseniz SANDISK sürücüsünden hiçbir oyun eklenmez.")
            compare(child(app, "keepImportingLabel").text, "Devam et")
            compare(child(app, "cancelImportLabel").text, "İçe aktarmayı iptal et")
            keyClick(Qt.Key_Escape)
        }

        function test_the_empty_state_speaks_turkish() {
            const app = makeApp()
            openImport(app)
            hooks.setLanguage("tr")
            tryCompare(child(app, "stateSentence"), "text", "Oyun dosyalarınızın bulunduğu bir USB sürücü takın. İçindeki tüm klasörler aranır ve içindeki hiçbir şey çalıştırılmaz.")
            compare(hintTexts(app).join("|"), "Sekmeler")
        }

        // ---- geometry -------------------------------------------------------------------------------

        function test_rows_follow_the_content_area_data() {
            return [{ tag: "1080p", w: 1920, h: 1080 }, { tag: "720p", w: 1280, h: 720 }]
        }
        // At 1080p the drive row starts at x 96, y 258 and is 1200 wide, the job rows are 1200 x 140, `spaceS` apart; at
        // 720p the same at 2/3 (04 §5.6 "Import").
        function test_rows_follow_the_content_area(data) {
            verify(RomsManage.mockFire("import-available", true))
            put({})
            ended("done", 300)
            const app = makeApp(data.w, data.h)
            openImport(app)
            waitForRendering(app)
            const u = data.h / 1080
            const drive = child(app, "driveRow")
            const rows = jobRows(app)
            compare(rows.length, 2)
            tryVerify(() => drive.visible)
            const at = item => item.mapToItem(app, 0, 0)
            fuzzyCompare(at(drive).x, data.w * Theme.safeArea, 0.5, "x 96 at 1080p")
            fuzzyCompare(at(drive).y, 258 * u, 0.5, "y 258 at 1080p")
            fuzzyCompare(drive.width, 1200 * u, 0.5)
            fuzzyCompare(drive.height, Theme.rowHeight * u, 0.5)
            for (const row of rows) {
                fuzzyCompare(row.width, 1200 * u, 0.5)
                fuzzyCompare(row.height, 140 * u, 0.5)
            }
            const label = child(app, "importsLabel")
            fuzzyCompare(at(label).y - (at(drive).y + drive.height), Theme.spaceS * u, 0.5, "spaceS under the drive row")
            fuzzyCompare(label.height, Theme.spaceXl * u + findChild(label, "groupLabelText").implicitHeight + (Theme.spaceXs - Theme.spaceS) * u, 0.5, "the kit's group label")
            fuzzyCompare(findChild(label, "groupLabelText").font.pixelSize, Theme.typeHeadline * u, 1, "typeHeadline")
            fuzzyCompare(at(rows[0]).y - (at(label).y + label.height), Theme.spaceS * u, 0.5)
            fuzzyCompare(at(rows[1]).y - (at(rows[0]).y + rows[0].height), Theme.spaceS * u, 0.5, "spaceS between the job rows")
            const bar = findChild(rows[0], "jobBar")
            fuzzyCompare(bar.height, Theme.spaceS * u, 0.5, "the 16 u track")
            verify(bar.width > 600 * u, "the bar fills the middle")
            const glyph = findChild(rows[0], "jobGlyph")
            fuzzyCompare(glyph.mapToItem(rows[0], 0, 0).x, Theme.spaceL * u, 0.5, "padding spaceL")
        }

        // ---- the shots ------------------------------------------------------------------------------

        // Whether the item called `name` under `app` has the active focus.
        function hasFocus(app, name) {
            const target = findChild(app, name)
            return target !== null && target.activeFocus
        }

        // The tab's states, EN and TR, at 1080p and 720p (the boards `Rm-imp-*`): no drive, one drive, a scan, a running
        // import beside a finished one, a refused cancel, the card, and the finished jobs with a named problem.
        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const setups = [
                { name: "nodrive", focus: "tabBar", prepare: () => {} },
                { name: "drive", focus: "driveRow", prepare: () => { RomsManage.mockFire("import-available", true) } },
                { name: "scan", focus: "jobRow", prepare: () => { reading() } },
                // The copy of one large file, as the owner's (RUY-1877), and the short step after it.
                { name: "copy", focus: "jobRow", prepare: () => {
                    put({ percent: 15, bytes_done: 1200000000, bytes_total: 7800000000, rate_bps: 24000000, eta_s: 275 })
                } },
                { name: "add", focus: "jobRow", prepare: () => { adding() } },
                { name: "running", focus: "driveRow", prepare: () => {
                    RomsManage.mockFire("import-available", true)
                    put({})
                    put({ id: "j2", title: "", started: now - 900, mine: false, percent: 12, bytes_done: 400000000, bytes_total: 3300000000, rate_bps: 0, eta_s: 0 })
                    ended("j3", 300)
                } },
                { name: "refused", focus: "jobRow", prepare: () => {
                    reading({ mine: false })
                    RomsManage.mockRole("standard")
                }, act: app => {
                    keyClick(Qt.Key_Return)
                    tryVerify(() => child(app, "cancelDialog").shown)
                    keyClick(Qt.Key_Right)
                    keyClick(Qt.Key_Return)
                    tryVerify(() => findChild(app, "jobCaption") && findChild(app, "jobCaption").visible)
                } },
                { name: "cancel", focus: "keepImporting", prepare: () => { reading() }, act: app => {
                    keyClick(Qt.Key_Return)
                    tryVerify(() => child(app, "cancelDialog").shown)
                    tryVerify(() => child(app, "keepImporting").activeFocus)
                } },
                { name: "done", focus: "jobRow", prepare: () => {
                    ended("d1", 300)
                    ended("d2", 16 * 3600, { status: "cancelled" })
                    ended("d3", 1200, { status: "failed", reason: "no-space" })
                    ended("d4", 3600 * 3, { status: "failed", reason: "bad-archive" })
                    ended("d5", 3600 * 4, { status: "failed", reason: "interrupted" })
                } }
            ]
            for (const size of [{ w: 1920, h: 1080, tag: "1080", ui: 1 }, { w: 1920, h: 1080, tag: "1080-150", ui: 1.5 }, { w: 1280, h: 720, tag: "720", ui: 1 }]) {
                for (const setup of setups) {
                    init()
                    hooks.setUiScale(size.ui)
                    setup.prepare()
                    const app = makeApp(size.w, size.h)
                    openImport(app)
                    if (setup.act)
                        setup.act(app)
                    tryVerify(() => hasFocus(app, setup.focus), 2000, setup.name + ": the focus rests on " + setup.focus)
                    for (const lang of ["en", "tr"]) {
                        hooks.setLanguage(lang)
                        tryCompare(app.page, "title", lang === "en" ? "Import" : "İçe aktar")
                        wait(150)                                         // the focus glide and the fills settle
                        grabImage(app).save(shotsDir + "/rommanager-import-" + setup.name + "-" + lang + "-" + size.tag + ".png")
                    }
                    app.destroy()
                    wait(50)
                }
            }
        }
    }
}
