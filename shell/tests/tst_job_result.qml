import QtQuick
import QtTest
import RuyaShell
import "HubKeys.js" as HubKeys

// RUY-2331 (02 §1.12, 04 §5.18 "Result of a move or a check"): how a move or a check ended, in the result sheet and in the one
// notification of its end, on the bell's page and in the Hub. The sheet from a drive's row is tst_storage_games. Player One (p1) is
// the admin, Ada (p2) a standard profile. On the stick SANDISK: nothing at first; Mock Quest (e1), Mock Racer (e2) and Mock Kart 64
// (e3) are on the console.
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }
    Component {
        id: appComponent
        Rectangle {
            property string appId: "org.example.Retro"
            property int pid: 0
            color: "steelblue"
            Keys.onPressed: event => event.accepted = true
        }
    }
    SignalSpy { id: launchedSpy; target: Session; signalName: "launchFinished" }

    TestCase {
        id: tc
        name: "JobResult"
        when: windowShown

        readonly property string e1: "00000000000000000000000000000001"
        readonly property string e2: "00000000000000000000000000000002"
        readonly property string e3: "00000000000000000000000000000003"
        readonly property var codes: ["no-space", "too-big", "name-not-allowed", "source-changed", "changed", "in-use", "copy-failed", "drive-gone",
                                      "drive-read-only", "brand-new-code"]

        property Shell shell: null
        property string place: ""
        property var said: []               // every toast since the start

        function find(name) { return findChild(tc.shell, name) }
        function sheet() { return find("jobResultSheet") }
        function part(name) { return findChild(sheet(), name) }
        function page() { return find("page_notifications") }
        function view() { return findChild(page(), "centreView") }

        Connections {
            target: Notifications.model
            function onRowsInserted(parent, first, last) {
                for (let i = first; i <= last; ++i)
                    tc.said = tc.said.concat([Notifications.model.get(i).text + "|" + Notifications.model.get(i).detail])
            }
        }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            GameData.mockReset()
            Session.mockReset()
            Storage.mockReset()
            NotificationCentre.mockReset()
            tryVerify(() => Storage.volumes.length === 2)
            launchedSpy.clear()
            place = ""
        }
        function cleanup() {
            GameData.mockFault("")
            GameData.mockReplyDelay(0)
            DeviceSettings.language = "en"
            Display.setUiScale(0)
            host.width = 1280
            host.height = 720
            if (tc.shell)
                tc.shell.destroy()
            tc.shell = null
            wait(0)
            clearToasts()
        }
        function clearToasts() {
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
            said = []
        }

        // `who` at Home, SANDISK plugged in and used for games; no notification and no toast left.
        function start(who, label) {
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = shellComponent.createObject(host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            signIn(who ?? "p1")
            clearToasts()
            const name = label ?? "SANDISK"
            GameData.mockSetDriveFacts("vol-stick", { name: name })
            GameData.mockSetDrives({ "vol-stick": "free" })
            Storage.mockPlugStick()
            tryVerify(() => Storage.volumes.some(v => v.id === "vol-stick"))
            Storage.mockSetLabel("vol-stick", name)
            tryVerify(() => Storage.volumes.some(v => v.id === "vol-stick" && v.label === name))
            tryVerify(() => said.length === 1, 3000, "the toast of the drive")
            GameData.addLocation("vol-stick")
            tryVerify(() => GameDrives.holder("vol-stick") !== "" && !GameDrives.reading, 3000)
            place = GameDrives.holder("vol-stick")
            NotificationCentre.dismissAll()
            tryCompare(NotificationCentre, "count", 0)
            clearToasts()
        }
        function signIn(who) {
            Profiles.switchTo(who, who === "p1" ? "1234" : "")
            tryCompare(Profiles, "activeProfile", who)
            tryVerify(() => find("homePlay") !== null && find("homePlay").activeFocus, 3000)
            tryVerify(() => NotificationCentre.profile === who && NotificationCentre.loaded, 2000)
        }
        function lock() {
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
        }
        // A job of the active profile, held at its first step; its id.
        function hold(kind, ids) {
            GameData.mockHoldJob(true)
            const before = GameData.jobs.map(j => j.id)         // the service keeps 16 that are over, so their number can stay
            const fresh = () => GameData.jobs.find(j => !before.includes(j.id) && j.state === "running")
            if (kind === "check")
                GameData.addLocation("vol-stick")
            else
                GameData.move({ ids: ids ?? [e1, e2] }, kind === "home" ? "internal" : place)
            tryVerify(() => fresh() !== undefined, 3000)
            return fresh().id
        }
        function finish(id) {
            for (let i = 0; i < 4 && GameData.job(id).state === "running"; ++i)
                GameData.mockStepJob()
            tryVerify(() => GameData.job(id).state === "finished", 2000)
        }
        function run(kind, ids) {
            const id = hold(kind, ids)
            finish(id)
            return id
        }
        function settle() {
            tryVerify(() => GameData.mockPendingReplies() === 0 && NotificationCentre.mockPendingReplies() === 0, 3000)
            wait(50)
        }
        function ends() {
            settle()
            return NotificationCentre.items.filter(i => (i.actions[0]?.id ?? "").startsWith("result:")).map(i => i.title + "|" + i.body)
        }
        function problem(code, i) {
            return { file: "Game " + i + ".sfc", member: "", reason: "", code: code }
        }

        function openPage() {
            tc.shell.openPage("notifications", {})
            tryVerify(() => find("pageSlot_notifications") !== null && find("pageSlot_notifications").settled, 3000)
            tryVerify(() => view().activeFocus, 2000)
        }
        // The sheet over the page, for a job that may have no notification.
        function show(id, state) {
            if (!page())
                openPage()
            page().showResult(id)
            tryVerify(() => sheet().visible && sheet().shown && sheet().view === state, 3000, state)
        }
        function close() {
            keyClick(Qt.Key_Escape)
            tryVerify(() => !sheet().shown && !sheet().visible, 3000)
        }
        function lines() { return sheet().outcome.lines.map(l => l.text) }

        // ---- the sheet ----
        function test_a_move_that_is_done_data() {
            return [{ tag: "all moved", title: "2 games moved", place: "To SANDISK · ", glyph: "check_circle", state: "resultNone", says: "There were no problems." },
                    { tag: "some stayed", total: 20, title: "2 games moved", place: "To SANDISK · ", stay: "20 games stay where they were", glyph: "warning",
                      state: "result", list: "Not moved · showing 10 of 20" },
                    { tag: "none moved", fill: 1, title: "No games moved", place: "To SANDISK · ", stay: "2 games stay where they were", glyph: "warning",
                      state: "result", list: "Not moved" },
                    { tag: "to the console", home: true, title: "2 games moved", place: "To this console · ", glyph: "check_circle", state: "resultNone",
                      says: "There were no problems." },
                    { tag: "no label", label: "", title: "2 games moved", place: "To the USB drive · ", glyph: "check_circle", state: "resultNone",
                      says: "There were no problems." }]
        }
        function test_a_move_that_is_done(data) {
            start("p1", data.label)
            if (data.home)
                run("to")
            if (data.total)
                GameData.mockSetMove({ problems: codes.map(problem), total: data.total })
            if (data.fill)
                GameData.mockFillDuringMove(data.fill)
            const id = run(data.home ? "home" : "to")
            show(id, data.state)
            compare(part("importSheetTitle").text, data.title)
            verify(lines()[0].startsWith(data.place), lines()[0])
            compare(lines().slice(1), data.stay ? [data.stay] : [])
            compare([part("importSheetIcon").name, sheet().outcome.rest], [data.glyph, ""])
            verify(!part("importSheetProblemsMore").visible, "it went through its whole list")
            if (data.list) {
                compare(sheet().outcome.listTitle, data.list)
                tryVerify(() => part("importSheetProblem_0").activeFocus)
                keyClick(Qt.Key_Return)
                verify(sheet().shown, "A does nothing on a row")
            } else {
                compare(sheet().messageText(), data.says)
                tryVerify(() => part("importSheetClose").activeFocus)
            }
        }

        // After a stop the numbers are the least it can be: how many stayed is not said.
        function test_a_move_that_ended_early_data() {
            return [{ tag: "interrupted", says: "The console was turned off before it was done." },
                    { tag: "drive-gone", says: "The drive was unplugged. 0 games were moved." },
                    { tag: "drive-read-only", says: "The drive can't be written to any more." },
                    { tag: "collection-failed", says: "The game library couldn't be saved. Restart the console, then try again." },
                    { tag: "brand-new-reason", says: "The move stopped unexpectedly. Try again." },
                    { tag: "cancelled", says: "Stopped. 1 game was moved." }]
        }
        function test_a_move_that_ended_early(data) {
            start()
            const stopped = data.tag === "cancelled"
            GameData.mockSetMove({ problems: [problem("in-use", 0)] })
            GameData.mockJobFailure(stopped ? "" : data.tag)
            const id = hold("to")
            if (stopped) {
                GameData.mockStepJob()
                GameData.mockStepJob()
                GameData.cancelJob(id)
            }
            finish(id)
            show(id, stopped ? "resultNone" : "result")
            compare(sheet().outcome.title, "The move did not finish")
            compare(lines()[0], data.says)
            compare(lines().length, 2)
            verify(lines()[1].startsWith("To SANDISK · "))
            compare(sheet().outcome.rest, "Other games may not have been moved either.")
            compare(part("importSheetProblemsMore").visible && part("importSheetProblems").visible, !stopped, "under the list, when there is one")
            compare([sheet().outcome.glyph, sheet().outcome.lines[0].warn], stopped ? ["info", false] : ["warning", true])
            compare(sheet().outcome.listTitle, "Not moved")
            if (stopped)
                verify(!part("importSheetMessageText").visible, "not \"There were no problems\" after a stop")
        }

        // Each early end says how many games were moved by then, once; none is no number.
        function test_an_early_end_says_how_many_data() {
            const out = []
            for (const kind of ["rom-move", "rom-check"]) {
                for (const reason of ["interrupted", "drive-gone", "drive-read-only", "collection-failed", "brand-new-reason", "cancelled"])
                    out.push({ tag: kind + " " + reason, kind: kind, reason: reason })
            }
            return out
        }
        function test_an_early_end_says_how_many(data) {
            const job = n => ({ kind: data.kind, state: "finished", status: data.reason === "cancelled" ? "cancelled" : "failed", reason: data.reason, moved: n, added: n })
            const says = data.kind === "rom-move" ? "moved" : "added"
            for (const [n, words] of [[1, "1 game was " + says + "."], [3, "3 games were " + says + "."]]) {
                const text = GameDriveText.ended(job(n))
                compare(text.split(words).length, 2, text)
                verify(text.endsWith(" " + words), text)
            }
            if (data.reason !== "cancelled" && data.reason !== "drive-gone")
                verify(!/[0-9]/.test(GameDriveText.ended(job(0))), GameDriveText.ended(job(0)))
        }

        // The nine codes of the contract and one it may get later, in the rows at the biggest size: whole, and never the bare code.
        function test_every_reason_is_whole_data() {
            return [{ tag: "en", name: "SANDISK" }, { tag: "tr", name: "SANDISK" }, { tag: "en-long", name: "My very long drive name 123456" },
                    { tag: "tr-long", name: "My very long drive name 123456" }]
        }
        function test_every_reason_is_whole(data) {
            start("p1", data.name)
            host.width = 1920
            host.height = 1080
            DeviceSettings.language = data.tag.slice(0, 2)
            Display.setUiScale(200)
            tryCompare(Theme, "uiScale", 2)
            GameData.mockSetMove({ problems: codes.map(problem) })
            const id = run("to")
            show(id, "result")
            const said = []
            for (let i = 0; i < codes.length; ++i) {
                tryVerify(() => part("importSheetProblem_" + i)?.activeFocus === true, 2000, codes[i])
                const row = part("importSheetProblem_" + i), reason = findChild(row, "importSheetProblemReason")
                verify(!reason.truncated, codes[i] + ": " + reason.text)
                verify(reason.text !== codes[i] && reason.text.length > 10, reason.text)
                compare(findChild(row, "importSheetProblemDetails").visible, codes[i] === "brand-new-code")
                said.push(reason.text)
                keyClick(Qt.Key_Down)
            }
            compare(new Set(said).size, codes.length, "each its own")
            verify(!part("importSheetTitle").truncated)
            verify(!part("importSheetIcon").visible, "no room for it at this size")
            compare(lines().length, 1, "nor for how many stayed")
            verifyInside()
        }
        // The result view at every UI size on both screens (RUY-2408; 200 % with each reason is the table above): inside the
        // sheet, clear of the hint shade, and Down reaches every row whole.
        function test_the_result_fits_every_size_data() {
            const out = []
            for (const size of [[1920, 1080], [1280, 720]]) {
                for (const scale of [100, 125, 150, 200]) {
                    for (const language of ["en", "tr"])
                        out.push({ tag: size[1] + "p " + scale + " " + language, size: size, scale: scale, language: language })
                }
            }
            return out
        }
        function test_the_result_fits_every_size(data) {
            start("p1", "My very long drive name 123456")
            host.width = data.size[0]
            host.height = data.size[1]
            DeviceSettings.language = data.language
            Display.setUiScale(data.scale)
            tryCompare(Theme, "uiScale", data.scale / 100)
            GameData.mockSetMove({ problems: codes.map(problem) })
            const id = run("to")
            show(id, "result")
            const list = part("importSheetProblemList")
            for (let i = 0; i < codes.length; ++i) {
                tryVerify(() => part("importSheetProblem_" + i)?.activeFocus === true, 2000, codes[i])
                const row = part("importSheetProblem_" + i)
                tryVerify(() => !list.moving)
                const at = row.mapToItem(list, 0, 0).y
                verify(at >= -0.5 && at + row.height <= list.height + 0.5, codes[i] + " is whole: " + [at, row.height, list.height])
                const reason = findChild(row, "importSheetProblemReason")
                verify(!reason.truncated, codes[i] + ": " + reason.text)
                keyClick(Qt.Key_Down)
            }
            verifyInside()
            const panel = part("importSheetPanel")
            verify(panel.mapToItem(null, 0, panel.height).y <= find("hintShade").mapToItem(null, 0, 0).y + 0.5, "clear of the shade")
        }
        // What the sheet shows keeps its padding above the sheet's edge.
        function verifyInside() {
            const content = part("importSheetContent"), panel = part("importSheetPanel")
            tryVerify(() => content.y + content.height <= panel.y + panel.height - sheet().padding + 0.5, 1000,
                      "" + [content.y + content.height, panel.y + panel.height, sheet().padding])
        }
        function test_why_it_ended_early_is_whole_data() {
            const out = []
            for (const language of ["en", "tr"]) {
                for (const reason of ["interrupted", "drive-gone", "drive-read-only", "collection-failed", "brand-new-reason", "cancelled"])
                    out.push({ tag: language + " " + reason, language: language, reason: reason })
            }
            return out
        }
        function test_why_it_ended_early_is_whole(data) {
            start("p1", "My very long drive name 123456")       // its row takes two lines too
            host.width = 1920
            host.height = 1080
            DeviceSettings.language = data.language
            Display.setUiScale(200)
            tryCompare(Theme, "uiScale", 2)
            GameData.mockSetMove({ problems: ["no-space", "in-use"].map(problem), moved: 1 })
            const stopped = data.reason === "cancelled"
            GameData.mockJobFailure(stopped ? "" : data.reason)
            const id = hold("to")
            if (stopped)
                GameData.cancelJob(id)
            finish(id)
            show(id, stopped ? "resultNone" : "result")
            const why = part("importSheetResultLine")
            compare([why.text, lines().length], [lines()[0], 1])
            verify(!why.truncated, why.text)
            verify(why.text.includes("My very long drive name 123456"), "the drive is named: " + why.text)
            if (stopped)
                return
            const row = part("importSheetProblem_0"), list = part("importSheetProblemList")
            verify(part("importSheetProblemsMore").visible && !part("importSheetProblemsMore").truncated)
            // No peek fits under it: the title says where the focus is.
            const title = data.language === "en" ? "Not moved · " : "Taşınmayanlar · "
            const label = () => findChild(part("importSheetProblems"), "importSheetProblemsLabel").text
            compare(label(), title + "1 / 2")
            compare(list.height, row.height, "nor a few pixels of the next row")
            tryVerify(() => row.activeFocus, 2000)
            const at = row.mapToItem(list, 0, 0).y
            verify(at >= -0.5 && at + row.height <= list.height + 0.5, "the first row is whole under it: " + [at, row.height, list.height])
            verifyInside()
            keyClick(Qt.Key_Down)
            tryVerify(() => part("importSheetProblem_1").activeFocus, 2000)
            compare(label(), title + "2 / 2")
        }
        // A peek that shows enough of the next row says it already.
        function test_a_list_that_peeks_has_no_place() {
            start()
            GameData.mockSetMove({ problems: codes.map(problem) })
            show(run("to"), "result")
            const list = part("importSheetProblemList")
            verify(list.scrolls && list.peeks)
            verify(list.height - list.wholeHeight - list.spacing >= Theme.radiusM * sheet().u)
            compare(findChild(part("importSheetProblems"), "importSheetProblemsLabel").text, "Not moved")
        }
        function test_the_console_has_no_room() {
            start()
            run("to")
            GameData.mockFillDuringMove(1)
            const id = run("home")
            show(id, "result")
            compare(findChild(part("importSheetProblem_0"), "importSheetProblemReason").text, "There was no room left on this console.")
        }
        // The drive is not used for games any more: the job still has its name.
        function test_a_drive_that_is_no_longer_used_keeps_its_name() {
            start()
            const id = run("to")
            GameData.removeLocation(place)
            tryVerify(() => GameDrives.record(place) === undefined, 2000)
            show(id, "resultNone")
            verify(lines()[0].startsWith("To SANDISK · "), lines()[0])
        }

        function test_a_result_that_can_not_be_shown() {
            start()
            const id = run("to")
            openPage()
            const reads = () => GameData.mockCalls().filter(c => c.op === "listJobs").length
            const before = reads()
            show("job-99", "resultGone")
            compare(reads(), before, "the list is known")
            compare([sheet().outcome.title, sheet().messageText(), lines().length], ["Result", "This result is no longer kept.", 0])
            verify(!part("importSheetTryAgain").visible)
            close()
            // Kept in the list, and gone by the time it is read.
            GameData.mockFault("not-found")
            show(id, "resultGone")
            compare(sheet().outcome.title, "Result")
            close()
            // The list is not known: that says nothing about the job.
            GameData.mockFault("failed")
            GameData.refreshJobs()
            settle()
            verify(!GameData.known)
            show("job-99", "resultFailed")
            compare(sheet().messageText(), "The files can't be listed right now.")
            GameData.mockFault("")
            GameData.mockReplyDelay(300)
            tryVerify(() => part("importSheetTryAgain").activeFocus)
            keyClick(Qt.Key_Return)
            tryVerify(() => sheet().view === "resultLoading", 1000)
            tryVerify(() => sheet().view === "resultGone", 3000)
            verify(GameData.known)
        }
        // The names of another player's games are not shown to a profile that may not stop the job.
        function test_another_profiles_result_is_not_shown() {
            start()
            const id = run("to")
            lock()
            signIn("p2")
            const reads = () => GameData.mockCalls().filter(c => c.op === "jobProblems").length
            const before = reads()
            show(id, "resultGone")
            compare(reads(), before)
        }

        // ---- the notification ----
        function test_the_words_of_the_end_data() {
            return [{ tag: "all", says: "2 games moved|To SANDISK", kind: "success", tr: "2 oyun taşındı|SANDISK sürücüsüne" },
                    { tag: "some", problems: 4, says: "2 games moved|To SANDISK · 4 not moved", kind: "warning", tr: "2 oyun taşındı|SANDISK sürücüsüne · 4 taşınmadı" },
                    { tag: "none", fill: 1, says: "No games moved|To SANDISK · 2 not moved", kind: "warning", tr: "Hiç oyun taşınmadı|SANDISK sürücüsüne · 2 taşınmadı" },
                    { tag: "failed", reason: "collection-failed", moved: 1, kind: "warning",
                      says: "The move did not finish|The game library couldn't be saved. Restart the console, then try again. 1 game was moved.",
                      tr: "Taşıma tamamlanmadı|Oyun kitaplığı kaydedilemedi. Konsolu yeniden başlatıp deneyin. 1 oyun taşındı." },
                    { tag: "failed at once", reason: "interrupted", kind: "warning",
                      says: "The move did not finish|The console was turned off before it was done.", tr: "Taşıma tamamlanmadı|Bitmeden konsol kapandı." },
                    { tag: "check", check: { added: 212, problems: [problem("duplicate", 1), problem("unreadable", 2)] }, kind: "warning",
                      says: "212 games added|SANDISK · 1 not added", tr: "212 oyun eklendi|SANDISK · 1 eklenmedi" },
                    { tag: "nothing new", check: { duplicates: 2 }, kind: "info", says: "No games added|SANDISK", tr: "Hiç oyun eklenmedi|SANDISK" }]
        }
        function test_the_words_of_the_end(data) {
            for (const lang of ["en", "tr"]) {
                if (tc.shell)
                    cleanup()
                init()
                start()
                DeviceSettings.language = lang
                if (data.moved)
                    GameData.mockSetMove({ moved: data.moved })
                if (data.problems)
                    GameData.mockSetMove({ problems: Array(data.problems).fill(0).map((_, i) => problem("changed", i)) })
                GameData.mockFillDuringMove(data.fill ?? 0)
                GameData.mockJobFailure(data.reason ?? "")
                GameData.mockSetCheck(data.check ?? {})
                const id = run(data.check ? "check" : "to")
                const says = lang === "en" ? data.says : data.tr
                compare(ends(), [says])
                compare(said, [says], "and one toast")
                const item = NotificationCentre.items[0]
                compare([item.kind, item.source, item.actions.map(a => a.id + "=" + a.label).join()],
                        [data.kind, "devices", "result:" + id + "=" + (lang === "en" ? "Details" : "Ayrıntılar")])
            }
        }
        function test_one_end_is_told_once() {
            start()
            run("to")
            compare(ends().length, 1)
            for (let i = 0; i < 2; ++i) {
                GameData.refreshJobs()
                settle()
            }
            compare(ends().length, 1, "the list read again")
            GameData.mockRestart()
            tryVerify(() => GameData.known, 2000)
            compare(ends().length, 1, "the service started again")
            lock()
            signIn("p2")
            compare(ends(), [], "another profile")
            lock()
            signIn("p1")
            compare([ends().length, said.length], [1, 1])
        }
        // The shell starts while the job runs: it knows of it from the list alone.
        function test_a_shell_that_starts_during_the_job() {
            start()
            const id = hold("to")
            GameDrives.watched = []
            GameDrives.asks = []
            GameDrives.seen = {}
            GameData.refreshJobs()
            settle()
            finish(id)
            compare(ends(), ["2 games moved|To SANDISK"])
        }
        function test_an_end_that_no_shell_saw_is_not_told() {
            start()
            const id = run("to")
            settle()
            NotificationCentre.dismissAll()
            tryCompare(NotificationCentre, "count", 0)
            GameDrives.seen = {}
            GameData.refreshJobs()
            settle()
            compare(ends(), [])
            compare(GameData.job(id).state, "finished")
        }
        function test_the_owner_signs_in_later() {
            start()
            const first = hold("to")
            lock()
            finish(first)
            signIn("p2")
            const second = hold("home")
            compare(ends(), [], "not Ada's")
            lock()
            finish(second)
            signIn("p1")
            compare(ends(), ["2 games moved|To SANDISK"])
            lock()
            signIn("p2")
            compare(ends(), ["2 games moved|To this console"], "and Ada has hers")
        }
        // Quiet mode is the profile's own, read with its notifications: the end waits for it.
        function test_the_owners_quiet_mode_holds_at_the_sign_in() {
            start()
            NotificationCentre.setQuiet(true)
            tryCompare(NotificationCentre, "quiet", true)
            finish(hold("to"))
            compare([ends().length, said.length], [1, 0], "the item, and no toast")
            const id = hold("home")
            lock()
            finish(id)
            signIn("p1")
            compare([ends().length, said.length], [2, 0], "nor at the sign-in")
        }
        function test_a_service_that_goes_during_the_job() {
            start()
            hold("to")
            GameData.mockServiceLost()
            settle()
            verify(!GameData.known)
            compare(ends(), [], "it has not said how the job ended")
            GameData.mockServiceRegained()
            tryVerify(() => GameData.known, 2000)
            compare(ends(), ["The move did not finish|The console was turned off before it was done."])
        }
        function test_a_job_that_is_stopped_has_no_item() {
            start()
            const id = hold("to")
            GameDrives.stop(GameData.job(id), false)
            tryVerify(() => GameData.job(id).state === "finished", 2000)
            settle()
            compare(NotificationCentre.items.map(i => i.title), [])
            compare(said, ["Stopped. 0 games were moved.|"])
        }
        function test_stop_and_eject_says_one_thing() {
            start()
            const id = hold("to")
            GameDriveAway.eject("vol-stick")
            tryVerify(() => find("driveLeaveCard")?.shown === true && find("driveLeaveCard").acceptReady, 3000)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryVerify(() => GameData.job(id).state === "finished" && said.length > 0, 3000)
            compare(ends(), [])
            compare(said, ["Safe to remove|"])
        }
        // Who stops it quietly says how it ended; a job that was over by then has its item alone. A stop that failed is no stop.
        function test_a_quiet_stop() {
            start()
            const id = hold("to")
            GameDrives.mark(id, "quiet")
            finish(id)
            compare(ends(), ["2 games moved|To SANDISK"])
            compare(said, [])
            const next = hold("home")
            GameData.mockFault("failed")
            GameDrives.stop(GameData.job(next), true)
            GameData.mockFault("")
            settle()
            compare(said, ["Could not stop moving|Try again."])
            finish(next)
            compare(ends().length, 2)
            compare(said.length, 2, "it ended by itself")
        }
        function test_a_pull_has_an_item_and_no_toast_of_the_job() {
            start()
            const id = hold("to")
            GameData.mockStepJob()
            GameData.mockStepJob()
            Storage.mockUnplug("vol-stick")
            GameData.mockSetDrives({})
            finish(id)
            compare(GameData.job(id).reason, "drive-gone")
            compare(ends(), ["The move did not finish|The drive was unplugged. 1 game was moved."])
            tryVerify(() => said.length > 0, 3000)
            settle()
            compare(said.map(t => t.split("|")[0]), ["SANDISK was unplugged"])
        }
        // The one who asked for the search is told in a toast of its own, also when the search is over before AddLocation answers.
        function test_nothing_new_is_said_once_data() { return [{ tag: "the answer first" }, { tag: "the end first", late: 250 }] }
        function test_nothing_new_is_said_once(data) {
            start()
            GameData.mockHoldJob(false)
            GameData.mockSetCheck({ duplicates: 2 })
            GameData.mockJobOvertakes(data.late !== undefined)
            GameData.mockReplyDelay(data.late ?? 0)
            GameDrives.add("vol-stick", "SANDISK", "look", false)
            tryVerify(() => said.length > 0, 3000)
            settle()
            compare(said, ["SANDISK: no new games|"])
            compare(NotificationCentre.items.map(i => i.title), ["SANDISK: no new games"])
        }
        // Whoever asked is signed out when it ends: the item comes at the next sign-in.
        function test_nothing_new_waits_for_who_asked() {
            start()
            GameData.mockSetCheck({ duplicates: 2 })
            GameData.mockHoldJob(true)
            GameDrives.add("vol-stick", "SANDISK", "look", false)
            tryVerify(() => GameDrives.watched.length === 1, 3000)
            const id = GameDrives.watched[0].job
            lock()
            finish(id)
            signIn("p2")
            compare(ends(), [])
            lock()
            signIn("p1")
            compare(ends(), ["No games added|SANDISK"])
        }
        // A stop that comes after the end was told does not tell it again.
        function test_a_quiet_stop_of_a_told_end() {
            start()
            const id = run("to")
            compare(ends().length, 1)
            GameDrives.stop(GameData.job(id), true)
            GameData.refreshJobs()
            compare(ends().length, 1)
        }
        // A source that is off keeps no item and shows no toast, a pull's included.
        function test_the_source_can_be_off() {
            start()
            NotificationCentre.setSetting("SourcesEnabled", ({ devices: false }))
            tryVerify(() => NotificationCentre.sourcesEnabled.devices === false, 2000)
            run("to")
            compare([ends(), said], [[], []])
        }

        // ---- Details ----
        function test_details_on_the_page() {
            start()
            GameData.mockSetMove({ problems: codes.slice(0, 3).map(problem) })
            run("to")
            for (const title of ["Newer", "Newest"])
                Notifications.show(title, "info")
            tryCompare(NotificationCentre, "count", 3)
            openPage()
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            const id = view().focusId
            compare(view().currentItem.title, "2 games moved")
            compare(find("hintBar").hints[0].text, "Details")
            keyClick(Qt.Key_Return)
            tryVerify(() => sheet()?.shown && sheet().view === "result", 2000)
            tryVerify(() => part("importSheetProblem_0").activeFocus)
            compare(find("hintBar").hints.map(h => h.text).join(), "Close")
            keyClick(Qt.Key_HomePage)
            wait(50)
            verify(!find("systemPanel").open && part("importSheetProblem_0").activeFocus, "Guide does nothing over a dialog")
            close()
            tryVerify(() => view().activeFocus, 2000)
            compare([view().focusId, NotificationCentre.count], [id, 3], "the same item, still there")
            compare(NotificationCentre.mockCalls("invoke"), 0)
            compare(GameData.mockCalls().filter(c => c.op === "jobProblems").length, 1)
            // An item that arrived meanwhile does not move the focus either; the menu's row does the same as A.
            keyClick(Qt.Key_Menu)
            tryVerify(() => find("optionsMenu").shown && find("optionsMenu").activeFocus, 2000)
            compare(find("optionsMenu").rows[0].label, "Details")
            keyClick(Qt.Key_Return)
            tryVerify(() => sheet().shown && sheet().view === "result", 2000)
            Notifications.show("Arrived", "info")
            tryCompare(NotificationCentre, "count", 4)
            close()
            tryVerify(() => view().activeFocus, 2000)
            compare(view().focusId, id)
            compare(tc.shell.focusRepairs, 0)
        }
        function test_details_in_the_hub_data() { return [{ tag: "home" }, { tag: "over a game", game: true }, { tag: "over the page", onPage: true }] }
        function test_details_in_the_hub(data) {
            start()
            run("to")
            Notifications.show("Newer", "info")
            tryCompare(NotificationCentre, "count", 2)
            const id = String(NotificationCentre.items.find(i => i.title === "2 games moved").id)
            if (data.onPage)
                openPage()
            let app = null
            if (data.game) {
                Session.launch("org.example.Retro", "p1")
                tryCompare(launchedSpy, "count", 1)
                const instance = launchedSpy.signalArguments[0][3]
                tryVerify(() => Session.running.some(r => r.instance === instance && r.state === "running"))
                app = createTemporaryObject(appComponent, host, { pid: Session.mockPidOf(instance) })
                tc.shell.addApp(app, "p1")
                tryVerify(() => app.activeFocus, 2000)
            }
            clearToasts()
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemActions").activeFocus && find("systemPanel").settled, 3000)
            HubKeys.openTab(tc, "notifications")
            HubKeys.goTo(tc, "notifications:n:" + id)
            keyClick(Qt.Key_Return)
            tryVerify(() => !find("systemPanel").open && sheet()?.shown && sheet().view === "resultNone", 3000)
            tryVerify(() => find("pageSlot_notifications").settled, 3000)
            tryVerify(() => part("importSheetClose").activeFocus, 2000, "once the page has come in too")
            if (data.game)
                compare(Session.running[0].frozen, true, "it stays paused")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !sheet().shown && view().activeFocus, 2000)
            compare([view().focusId, NotificationCentre.count], [id, 2])
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "pageOpen", false)
            compare(tc.shell.focusRepairs, 0)
        }
        function test_the_sheet_goes_with_the_profile_data() { return [{ tag: "locked" }, { tag: "switched" }] }
        function test_the_sheet_goes_with_the_profile(data) {
            start()
            const id = run("to")
            show(id, "resultNone")
            const was = sheet()
            if (data.tag === "locked")
                Profiles.lock()
            else
                Profiles.switchTo("p2", "")
            tryVerify(() => Profiles.activeProfile !== "p1", 2000)
            verify(!was || !was.shown, "at once")
            if (data.tag === "locked")
                tryVerify(() => find("profileList").activeFocus, 3000)
            else
                tryVerify(() => find("homePlay").activeFocus || (view() !== null && view().activeFocus), 3000, "" + host.Window.activeFocusItem)
        }

        // ---- screenshots (dev.ps1 shots) ----
        readonly property var looks: [["", "en", 100], ["-tr", "tr", 100], ["-200", "en", 200], ["-200-tr", "tr", 200]]
        function test_the_foot_is_clear_of_the_hint_shade() {
            start()
            GameData.mockSetMove({ problems: ["too-big", "in-use", "changed", "no-space", "copy-failed", "too-big", "in-use", "changed", "no-space"].map(problem) })
            const id = run("to")
            Display.setUiScale(200)
            tryCompare(Theme, "uiScale", 2)
            show(id, "result")
            const panel = part("importSheetPanel"), foot = () => panel.mapToItem(null, 0, panel.height).y
            const shade = () => find("hintShade").mapToItem(null, 0, 0).y
            // Once its rows are laid out it reaches into the shade as a page has it.
            tryVerify(() => foot() > sheet().bandBottom - Theme.spaceXxl * sheet().u + 2, 1500, "low enough to be dimmed")
            tryVerify(() => foot() <= shade() + 0.5, 1500, "clear of the shade")
            const edge = foot()             // the sheet is emptied as it closes
            close()
            tryVerify(() => shade() < edge - 1, 1500, "the page has its shade again")
        }
        function look(shot) {
            host.width = 1920
            host.height = 1080
            DeviceSettings.language = shot[1]
            Display.setUiScale(shot[2] === 100 ? 0 : shot[2])
            tryCompare(Theme, "uiScale", shot[2] / 100)
        }
        function save(name) {
            wait(900)
            grabImage(tc.shell).save(shotsDir + "/job-result-" + name + ".png")
        }
        // A move that ends early with one game at the drive; that game is on this console again after it.
        function early(reason, problems) {
            GameData.mockSetMove({ problems: problems, moved: 1 })
            GameData.mockJobFailure(reason)
            const id = run("to", [e3])
            GameData.mockJobFailure("")
            run("home", [e3])
            return id
        }
        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start()
            const named = (file, code) => ({ file: file, member: "", reason: "", code: code })
            for (const shot of looks) {
                look(shot)
                GameData.mockJobFailure("")
                const stay = [named("Glass Meridian.iso", "too-big"), named("Lanternfall: Gold.cue", "name-not-allowed"),
                              named("Tin Parade.sfc", "source-changed"), named("Harbour Kart.z64", "no-space"), named("Brass Harbor.sfc", "in-use")]
                GameData.mockSetMove({ problems: stay })
                const moved = run("to")
                run("home")
                const failed = early("collection-failed", stay), pulled = early("drive-gone", stay)
                GameData.mockSetMove({})
                GameData.mockSetCheck({ added: 212, bytes: 18100000000, problems: [named("RuyaOS/ROMs/snes/Moss.sfc", "member-missing")] })
                run("check")
                GameData.mockSetCheck({})
                settle()
                show(moved, "result")
                clearToasts()
                save("moved" + shot[0])
                close()
                show(failed, "result")
                save("failed" + shot[0])
                close()
                show(pulled, "result")
                save("pulled" + shot[0])
                close()
                show("job-99", "resultGone")
                save("gone" + shot[0])
                close()
                save("page" + shot[0])
                tc.shell.closePage()
                tryCompare(tc.shell, "slotCount", 0)
                early("collection-failed", stay)
                settle()
                save("toast" + shot[0])
                NotificationCentre.dismissAll()
                tryCompare(NotificationCentre, "count", 0)
                clearToasts()
            }
        }
    }
}
