import QtQuick
import QtTest
import RuyaKit
import RuyaPlatform
import RomManager

// The ROM Manager's Storage tab and a place's page (RUY-2298; 04 §5.18 "ROM Manager"), on the mock backends: every state of a
// place, the drive that is added and the one that is no longer used, the moves and searches that run and that ended, and the
// focus through all of it. The screenshots (EN and TR, 1080p, 720p and 200 %) are `dev.ps1 shots`' (rommanager-storage-*.png).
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

    Component { id: againComponent; RomAgain {} }

    SignalSpy { id: registerSpy; target: Lifecycle; signalName: "registerInstanceFinished" }
    SignalSpy { id: addSpy; target: RomsManage; signalName: "addLocationFinished" }
    SignalSpy { id: removeSpy; target: RomsManage; signalName: "removeLocationFinished" }
    SignalSpy { id: cancelSpy; target: RomsManage; signalName: "cancelJobFinished" }
    SignalSpy { id: locationsSpy; target: RomsManage; signalName: "listLocationsFinished" }

    TestCase {
        id: testCase
        name: "RomManagerStorage"
        when: windowShown

        // The mock's games: a NES game, a Mega Drive game, a two-disc PlayStation set; and the file that needs a system.
        readonly property string alpha: "a1000000000000000000000000000001"
        readonly property string beta: "b2000000000000000000000000000002"
        readonly property string gamma: "c3000000000000000000000000000003"
        readonly property string file: "e5000000000000000000000000000005"
        readonly property string one: "a".repeat(32)
        readonly property string two: "b".repeat(32)
        readonly property real now: new Date(2026, 11, 7, 14, 0, 0).getTime() / 1000

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            hooks.setLanguage("en")
            hooks.setUiScale(1)
            Lifecycle.mockReset()
            RomsManage.mockReset()
            for (const spy of [registerSpy, addSpy, removeSpy, cancelSpy, locationsSpy])
                spy.clear()
        }

        function drive(over) {
            verify(RomsManage.mockFire("drive-location", Object.assign({ id: one, name: "SANDISK", state: "present", free: 44500000000 }, over)))
        }

        // A move to the drive that runs, 38 % of the way.
        function job(over) {
            verify(RomsManage.mockFire("job-changed", Object.assign({
                id: "m1", kind: "rom-move", title: "SANDISK", location: one, state: "running", status: "", reason: "", phase: "copy",
                percent: 38, bytes_done: 3600000000, bytes_total: 9600000000, rate_bps: 0, eta_s: 300,
                started: now - 300, finished: 0, mine: true
            }, over)))
        }
        function check(over) {
            job(Object.assign({ id: "c1", kind: "rom-check", phase: "scan", percent: 12, bytes_done: 0, bytes_total: 0, eta_s: 0 }, over))
        }
        function ended(id, over) {
            job(Object.assign({ id: id, state: "finished", status: "ok", percent: 100, finished: now - 300 }, over))
        }

        function makeApp(w, h) {
            const app = createTemporaryObject(appComponent, host, { width: w ?? 1920, height: h ?? 1080 })
            verify(app, "the app was created")
            tryVerify(() => app.page !== null, 2000, "the first page is made")
            tryCompare(registerSpy, "count", 1)
            app.page.jobs.now = now
            return app
        }

        function openStorage(app) {
            keyClick(Qt.Key_PageDown)
            compare(app.page.title, "Storage")
            tryCompare(app.page.settings, "locationsLoaded", true)
            tryVerify(() => child(app, "place_internal").activeFocus, 2000, "the tab opens on This console")
            return app.page
        }

        // The page of the place `id`, opened from its row.
        function openPlace(app, id) {
            const row = child(app, "place_" + id)
            row.forceActiveFocus()
            keyClick(Qt.Key_Return)
            tryVerify(() => app.stack.length === 2 && app.page.games !== undefined && app.page.games.loaded)
            return app.page
        }

        function child(parent, name) {
            tryVerify(() => findChild(parent, name) !== null, 1000, name + " exists")
            return findChild(parent, name)
        }

        function hints(app) {
            return app.hints.map(h => h.text).join("|")
        }

        function placeIds(app) {
            const rows = child(app, "placeRows")
            const out = []
            for (let i = 0; i < rows.count; ++i)
                out.push(rows.itemAt(i).placeId)
            return out
        }

        // The job rows and captions of a list ("runningJobs", "endedJobs").
        function jobRows(app, name) {
            const rows = child(app, name)
            const out = []
            for (let i = 0; i < rows.count; ++i)
                out.push(rows.itemAt(i))
            return out
        }
        function lineOf(row) {
            return findChild(row, "jobLine").text
        }

        // ---- the hint shade (RUY-2318, 04 §2 "Hint shade") -------------------------------------------

        // The tabs of rows end the shade on the hint band, so no focused row is under it at any size; the library's
        // covers run under its ramp.
        function test_rows_are_clear_of_the_shade_data() {
            const out = []
            for (const scale of [1, 1.5, 2])
                for (const edge of [0, 0.05, 0.1])
                    out.push({ tag: scale * 100 + ", edge " + edge * 100, scale: scale, edge: edge })
            return out
        }
        function test_rows_are_clear_of_the_shade(data) {
            drive({ ids: [alpha] })
            job({})
            ended("m0", { status: "cancelled", moved: 3 })
            const app = makeApp()
            hooks.setSafeArea(data.edge)
            hooks.setUiScale(data.scale)
            const shade = child(app, "hintShade")
            const foot = item => item.mapToItem(app, 0, item.height).y
            tryVerify(() => shade.rise > 0, 2000, "the library's covers run under the ramp")
            for (const title of ["Storage", "Import", "Settings"]) {
                keyClick(Qt.Key_PageDown)
                compare(app.page.title, title)
                tryCompare(shade, "rise", 0)
                let last = null
                for (let i = 0; i < 30; ++i) {
                    const item = app.Window.activeFocusItem
                    if (item === last)
                        break
                    last = item
                    tryVerify(() => foot(item) <= shade.mapToItem(app, 0, 0).y + 0.5, 2000,
                              title + ": " + item.objectName + " ends at " + Math.round(foot(item)) + ", the shade starts at "
                              + Math.round(shade.mapToItem(app, 0, 0).y))
                    keyClick(Qt.Key_Down)
                }
                verify(last !== null)
            }
            hooks.setUiScale(1)
            hooks.setSafeArea(0.05)
        }

        // The longest sentence of an ended job is whole at the largest UI size with a 10 % edge.
        function test_a_long_end_of_a_job_is_whole() {
            job({ state: "finished", status: "failed", reason: "collection-failed", moved: 1214, finished: now - 300 })
            const app = makeApp()
            hooks.setSafeArea(0.1)
            hooks.setUiScale(2)
            openStorage(app)
            const rows = jobRows(app, "endedJobs")
            compare(rows.length, 1)
            const line = findChild(rows[0], "jobLine")
            verify(line.text.indexOf("1,214") >= 0, line.text)
            tryVerify(() => !line.truncated && line.parent.height <= rows[0].height, 2000, "whole: " + line.text)
            hooks.setUiScale(1)
            hooks.setSafeArea(0.05)
        }

        // ---- the places ------------------------------------------------------------------------------

        // The console, a drive that is there, one that is away and one that can't be written to: what each holds, and its room.
        function test_every_state_of_a_place() {
            drive({ ids: [alpha, file] })
            drive({ id: two, name: "", state: "absent", ids: [beta] })
            drive({ id: "c".repeat(32), name: "Archive", state: "read-only", ids: [] })
            const app = makeApp()
            openStorage(app)
            compare(placeIds(app), ["internal", one, two, "c".repeat(32)])
            const said = id => [child(app, "place_" + id).label, child(app, "place_" + id).value]
            compare(said("internal"), ["This console", Format.bytes(64 * 1024 * 1024 * 1024) + " free"])
            compare(said(one), ["SANDISK", "44.5 GB free"])
            compare(said(two), ["USB drive", "Not connected"], "without a label")
            compare(said("c".repeat(32)), ["Archive", "Read-only"])
            verify(child(app, "place_" + one).detail.startsWith("1 game · "), child(app, "place_" + one).detail)
            verify(child(app, "place_" + one).detail.endsWith(" · 1 needs a system"), "the file is no game, and takes its room")
            verify(child(app, "place_internal").detail.startsWith("2 games · "))
            verify(!child(app, "noDriveNote").visible)
            compare(hints(app), "Open|Tabs")
        }

        // Nothing is there: only the room, as on the place's own page.
        function test_an_empty_place_says_its_room_alone() {
            drive({ ids: [] })
            const app = makeApp()
            openStorage(app)
            const row = child(app, "place_" + one)
            compare([row.detail, row.value], ["", "44.5 GB free"])
            drive({ ids: [file] })
            tryVerify(() => row.detail.startsWith("0 games · "), 2000, "a file that needs a system takes room")
        }

        // Without a drive: the console, the way to add one, and what that is for.
        function test_no_drive_is_the_console_and_a_note() {
            const app = makeApp()
            openStorage(app)
            compare(placeIds(app), ["internal"])
            compare(child(app, "noDriveNote").text, "Games can also live on a USB drive. Plug one in to use it.")
            verify(child(app, "noDriveNote").visible)
            verify(!child(app, "endedLabel").visible)
            keyClick(Qt.Key_Up)
            verify(child(app, "tabBar").activeFocus, "Up from the first row reaches the pill")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            verify(child(app, "addDriveRow").activeFocus)
            compare(hints(app), "Select|Tabs")
        }

        // Before the first answer: the title alone, no row that says nothing is there, and the focus comes with the answer.
        function test_nothing_is_said_before_the_places_are_known() {
            const app = makeApp()
            const settings = app.page.settings
            tryCompare(settings, "locationsLoaded", true)
            tryCompare(settings, "locationsCall", 0)
            settings.locationsLoaded = false            // as before the first answer
            settings.locations = []
            app.stepTab(1)                              // no key: it would let the answer in
            compare(app.page.condition, "ready")
            verify(!findChild(app, "addDriveRow").visible && !findChild(app, "noDriveNote").visible)
            verify(findChild(app, "tabBar").activeFocus)
            tryVerify(() => settings.locationsLoaded && child(app, "place_internal").activeFocus, 2000, "the row takes the focus when it comes")
        }

        // A read that is refused is no empty list: the failed state, and Try again brings the places back.
        function test_a_refused_read_is_the_failed_state() {
            drive()
            RomsManage.mockFail("ListLocations", "failed")
            const app = makeApp()
            keyClick(Qt.Key_PageDown)
            tryCompare(app.page, "condition", "failed")
            verify(!child(app, "noDriveNote").visible)
            verify(!child(app, "stateDetail").visible, "no status word")
            tryVerify(() => child(app, "stateButton").activeFocus)
            compare(hints(app), "Try again|Tabs")
            RomsManage.mockFail("ListLocations", "")
            keyClick(Qt.Key_Return)
            tryCompare(app.page, "condition", "ready")
            compare(placeIds(app), ["internal", one])
            tryVerify(() => child(app, "place_internal").activeFocus)
        }

        // A read that is refused later (a move changes the library more often than the door answers) covers nothing: the places
        // stay, and the running move with its Stop; the places are read again without a signal or a press.
        function test_a_later_refusal_covers_nothing_data() {
            return [{ tag: "rate-limited" }, { tag: "failed" }]
        }
        function test_a_later_refusal_covers_nothing(data) {
            drive()
            job()
            const app = makeApp()
            openStorage(app)
            const page = app.page
            const row = jobRows(app, "runningJobs")[0]
            row.forceActiveFocus()
            for (const member of ["ListLocations", "ListSystems", "ListJobs"])
                RomsManage.mockFail(member, data.tag)
            locationsSpy.clear()
            drive({ id: two, name: "Family disk" })
            page.library.reload()
            page.jobs.refresh()
            tryVerify(() => locationsSpy.count > 0 && !page.library.reloading && !page.jobs.refreshing)
            compare(locationsSpy.signalArguments[0][1], data.tag)
            compare([page.library.problem, page.library.status, page.jobs.status], ["", data.tag, data.tag])
            compare(page.condition, "ready")
            compare(placeIds(app), ["internal", one])
            verify(row.activeFocus, "the same row")
            compare(hints(app), "Stop…|Tabs")

            for (const member of ["ListLocations", "ListSystems", "ListJobs"])
                RomsManage.mockFail(member, "")
            tryVerify(() => placeIds(app).length === 3, 5000, "the places are read again")
            tryCompare(page.library, "status", "ok", 5000, "the library")
            tryCompare(page.jobs, "status", "ok", 5000, "and the jobs")
            verify(row.activeFocus)
        }

        // The profile may not use the app any more: that is said of a later read too, whoever hears it, and nothing stays on screen.
        function test_a_later_not_allowed_takes_the_page_data() {
            return [{ tag: "ListSystems" }, { tag: "ListLocations" }]
        }
        function test_a_later_not_allowed_takes_the_page(data) {
            drive()
            job()
            const app = makeApp()
            openStorage(app)
            RomsManage.mockFail(data.tag, "not-allowed")
            if (data.tag === "ListSystems")
                app.page.library.reload()
            else
                app.page.settings.readStorage()
            tryCompare(app.page, "condition", "not-allowed")
            compare(child(app, "stateSentence").text, "This profile can't use ROM Manager.")
            tryVerify(() => child(app, "tabBar").activeFocus, 2000, "no stop is left")
            RomsManage.mockFail(data.tag, "")
            tryCompare(app.page, "condition", "ready", 5000, "it may again")
        }

        // Each retry that is refused waits longer for the next one; an answer ends that. A read that a signal asked for is no retry:
        // however many of them are refused, the wait stays what it was.
        function test_the_wait_grows_while_the_door_refuses() {
            const again = createTemporaryObject(againComponent, host)
            const waits = []
            for (let i = 0; i < 7; ++i) {
                again.refused()
                verify(again.running)
                waits.push(again.interval)
                for (let k = 0; k < 5; ++k) {
                    again.stop()                // a signal's read, refused
                    again.refused()
                }
                compare(again.interval, waits[i])
                again.triggered()
            }
            compare(waits, [2000, 4000, 8000, 16000, 32000, 60000, 60000])
            again.answered()
            verify(!again.running)
            again.refused()
            compare(again.interval, 2000)
        }

        // The tab reads the places once when it opens, whatever their number, and each page over it once.
        function test_one_read_per_page() {
            drive({ ids: [alpha] })
            const app = makeApp()
            tryCompare(app.page.settings, "locationsLoaded", true)
            wait(200)                       // the Systems tab's own read, and its settling
            locationsSpy.clear()
            openStorage(app)
            tryCompare(locationsSpy, "count", 1)
            wait(200)
            compare(locationsSpy.count, 1, "the tab opened: one read")
            openPlace(app, one)
            tryCompare(locationsSpy, "count", 2)
            wait(200)
            compare(locationsSpy.count, 2, "the place's page: one")
        }

        // A drive that comes, goes away or is no longer used changes its row; the focus stays, or goes to the row in its place.
        function test_places_change_under_the_focus() {
            drive()
            const app = makeApp()
            openStorage(app)
            drive({ id: two, name: "Family disk" })
            tryVerify(() => placeIds(app).length === 3)
            const row = child(app, "place_" + one)
            row.forceActiveFocus()
            drive({ state: "absent" })
            tryCompare(row, "value", "Not connected")
            verify(row.activeFocus, "the same row")
            drive({ state: "none" })
            tryVerify(() => placeIds(app).length === 2)
            tryVerify(() => child(app, "place_" + two).activeFocus, 2000, "the row that stands there now")
        }

        // ---- a drive is added ------------------------------------------------------------------------

        function onAddRow(app) {
            openStorage(app)
            const row = child(app, "addDriveRow")
            row.forceActiveFocus()
            return row
        }

        // A asks AddLocation once; the shell lets the player choose; the new drive is a row, and the focus stays.
        function test_use_a_drive_asks_the_shell() {
            const app = makeApp()
            const row = onAddRow(app)
            keyClick(Qt.Key_Return)
            tryVerify(() => RomsManage.mockOpenRequest() !== "", 2000, "the shell's card is open")
            keyClick(Qt.Key_Return)
            tryCompare(addSpy, "count", 1)
            wait(50)
            compare(addSpy.count, 1, "a second A asks nothing while the first is open")
            verify(RomsManage.mockAnswer("ok"))
            tryVerify(() => placeIds(app).length === 2)
            verify(row.activeFocus)
            verify(!child(app, "addDriveCaption").visible)
            verify(!child(app, "noDriveNote").visible, "there is a drive now")
        }

        // "ok" with a job: the search for games on the drive is a row of this tab.
        function test_a_drive_with_games_is_searched() {
            const app = makeApp()
            onAddRow(app)
            keyClick(Qt.Key_Return)
            tryVerify(() => RomsManage.mockOpenRequest() !== "")
            verify(RomsManage.mockAnswer("ok"))
            check()
            tryVerify(() => jobRows(app, "runningJobs").length === 1)
            compare(lineOf(jobRows(app, "runningJobs")[0]), "Looking for games")
            verify(child(app, "addDriveRow").activeFocus, "a row above it does not take the focus")
        }

        function test_a_refused_add_says_why_data() {
            return [
                { tag: "cancelled", status: "cancelled", en: "", tr: "" },
                { tag: "failed", status: "failed", en: "No drive was added.", tr: "Sürücü eklenmedi." },
                { tag: "busy", status: "busy", en: "The game library is busy with another job. Try again when it is done.", tr: "Oyun kitaplığı başka bir işle meşgul. Bitince yeniden deneyin." },
                { tag: "not-allowed", status: "not-allowed", en: "This profile can't change drives for games.", tr: "Bu profil oyun sürücülerini değiştiremez." }
            ]
        }
        function test_a_refused_add_says_why(data) {
            const app = makeApp()
            const row = onAddRow(app)
            keyClick(Qt.Key_Return)
            tryVerify(() => RomsManage.mockOpenRequest() !== "")
            verify(RomsManage.mockAnswer(data.status))
            const caption = child(app, "addDriveCaption")
            if (data.en === "") {
                tryVerify(() => !app.page.adding.open)
                verify(!caption.visible, "the player's no is no refusal")
                return
            }
            tryVerify(() => caption.visible)
            compare(caption.text, data.en)
            verify(row.activeFocus)
            const refused = data.status === "not-allowed"
            compare(app.page.settings.notAdmin, refused)
            compare(row.value, refused ? "Admin only" : "")
            if (data.tr !== "") {
                hooks.setLanguage("tr")
                tryCompare(caption, "text", data.tr)
            }
            if (refused) {
                verify(!child(app, "noDriveNote").visible, "no advice this profile can't follow")
                compare(hints(app), "Sekmeler", "a dimmed row names no A")
                keyClick(Qt.Key_Return)
                wait(50)
                compare(addSpy.count, 1, "nothing more is asked")
            }
        }

        // ---- a place's page --------------------------------------------------------------------------

        // The games at the place and no others, with the system under each; the head has its figures.
        function test_a_place_lists_its_games() {
            drive({ ids: [alpha, gamma, file] })
            const app = makeApp()
            openStorage(app)
            const page = openPlace(app, one)
            compare(page.title, "SANDISK")
            compare(page.games.list.map(e => e.id).sort(), [alpha, gamma, file].sort())
            tryVerify(() => child(app, "placeGrid").activeFocus, 2000, "the page opens on the first game")
            compare(child(app, "entryCard_" + alpha).detail, app.page.library.systemName("nes"))
            compare(child(app, "entryCard_" + file).detail, "Needs a system")
            verify(child(app, "placeFacts").text.startsWith("2 games · "))
            verify(child(app, "placeFacts").text.endsWith(" · 44.5 GB free"))
            keyClick(Qt.Key_Up)
            verify(child(app, "moveGames").activeFocus)
            compare(hints(app), "Select|Back|Tabs")
            keyClick(Qt.Key_Right)
            verify(child(app, "stopUsing").activeFocus)
            keyClick(Qt.Key_Left)
            verify(child(app, "moveGames").activeFocus)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Down)
            verify(child(app, "placeGrid").activeFocus)

            keyClick(Qt.Key_Escape)
            compare(app.page.title, "Storage")
            tryVerify(() => child(app, "place_" + one).activeFocus, 2000, "Back returns to the drive's row")
        }

        // The console has nothing to stop using: its games can be moved, and no more.
        function test_the_console_is_never_let_go() {
            const app = makeApp()
            openStorage(app)
            const page = openPlace(app, "internal")
            compare(page.title, "This console")
            verify(!child(app, "stopUsing").visible)
            tryVerify(() => child(app, "placeGrid").activeFocus)
            keyClick(Qt.Key_Up)
            verify(child(app, "moveGames").activeFocus)
            keyClick(Qt.Key_Right)
            verify(child(app, "moveGames").activeFocus, "nothing stands there")
            keyClick(Qt.Key_Up)
            verify(child(app, "tabBar").activeFocus)
        }

        // A opens the game, and for a file that needs a system the page where it gets one.
        function test_a_opens_the_game_or_the_files_page() {
            drive({ ids: [alpha] })
            drive({ id: two, name: "Files", ids: [file] })
            const app = makeApp()
            openStorage(app)
            openPlace(app, one)
            tryVerify(() => child(app, "placeGrid").activeFocus)
            compare(hints(app), "Details|Back|Tabs")
            keyClick(Qt.Key_Return)
            compare(app.stack.length, 3)
            tryCompare(app.page, "title", "Alpha Quest")
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Escape)
            openPlace(app, two)
            tryVerify(() => child(app, "placeGrid").activeFocus)
            compare(hints(app), "Open|Back|Tabs")
            keyClick(Qt.Key_Return)
            compare(app.stack.length, 3)
            tryCompare(app.page, "title", "Needs a system")
        }

        // The page of the files that need a system opens on the file that was chosen here, wherever it is in the pile.
        function test_a_file_opens_on_its_row() {
            const files = []
            for (let i = 0; i < 30; ++i)
                files.push({ id: "e" + String(i).padStart(31, "0"), title: "File " + String(i).padStart(2, "0"), system: "" })
            RomsManage.mockPut(files)
            drive({ ids: files.map(f => f.id) })
            const app = makeApp()
            openStorage(app)
            openPlace(app, one)
            const grid = child(app, "placeGrid")
            tryVerify(() => grid.activeFocus && grid.count === 30)
            grid.currentIndex = grid.indexOfKey("entryId", files[20].id)
            keyClick(Qt.Key_Return)
            compare(app.stack.length, 3)
            const list = child(app, "needsList")
            tryVerify(() => list.currentItem !== null && list.currentItem.activeFocus, 2000, "a row has the focus")
            compare(app.page.rows[list.currentIndex].id, files[20].id)
            const top = list.currentItem.mapToItem(list, 0, 0).y
            verify(top >= -0.5 && top + list.currentItem.height <= list.height + 0.5, "the row is in view")
            keyClick(Qt.Key_Escape)
            tryVerify(() => grid.activeFocus)
            compare(grid.items.get(grid.currentIndex).entryId, files[20].id, "Back is on the file's card")
        }

        // An empty drive says so, and can still be let go.
        function test_an_empty_place() {
            drive({ ids: [] })
            const app = makeApp()
            openStorage(app)
            const page = openPlace(app, one)
            tryCompare(page, "condition", "empty")
            compare(child(page, "stateSentence").text, "No games here yet.")
            verify(!child(page, "stateButton").visible)
            compare(child(app, "placeFacts").text, "44.5 GB free", "nothing is there: only the room")
            tryVerify(() => child(app, "stopUsing").activeFocus, 2000, "the page opens on the button")
            child(app, "tabBar").forceActiveFocus()
            keyClick(Qt.Key_Down)
            verify(child(app, "stopUsing").activeFocus, "Down reaches the button")
        }

        // Away: every card says so, the head says what it means, and the drive can still be let go.
        function test_a_place_that_is_away() {
            drive({ state: "absent", ids: [alpha, gamma] })
            const app = makeApp()
            openStorage(app)
            openPlace(app, one)
            compare(child(app, "placeFacts").text, "Not connected. Connect it to play, move or delete these games.")
            verify(child(app, "entryCard_" + alpha).unavailable && child(app, "entryCard_" + gamma).unavailable)
            drive({})
            tryVerify(() => child(app, "placeFacts").text.endsWith(" free"), 2000, "it is back")
            tryVerify(() => !child(app, "entryCard_" + alpha).unavailable)
        }

        // Games that leave a place (a move goes on) keep the focus: on the same game, else on the one in its place.
        function test_games_that_leave_keep_the_focus() {
            const many = []
            for (let i = 0; i < 12; ++i)
                many.push({ id: "f" + String(i).padStart(31, "0"), title: "Game " + String(i).padStart(2, "0"), system: "nes" })
            RomsManage.mockPut(many)
            const ids = many.map(e => e.id)
            drive({ ids: ids })
            const app = makeApp()
            openStorage(app)
            openPlace(app, one)
            const grid = child(app, "placeGrid")
            tryVerify(() => grid.activeFocus && grid.count === 12)
            for (let i = 0; i < 3; ++i)
                keyClick(Qt.Key_Right)
            compare(grid.items.get(grid.currentIndex).entryId, ids[3])
            drive({ ids: ids.slice(2) })
            tryVerify(() => grid.count === 10)
            compare(grid.items.get(grid.currentIndex).entryId, ids[3], "the same game")
            verify(grid.activeFocus)
            drive({ ids: ids.slice(4) })
            tryVerify(() => grid.count === 8)
            compare(grid.currentIndex, 1, "it left: the same position")
            verify(grid.activeFocus)
        }

        // ---- a drive is no longer used ---------------------------------------------------------------

        function onStopUsing(app) {
            openStorage(app)
            const page = openPlace(app, one)
            const button = child(app, "stopUsing")
            button.forceActiveFocus()
            return page
        }

        // The shell asks the player; the page goes with the place, and the tab stands on the row in its place.
        function test_stop_using_takes_the_page_away() {
            drive({ ids: [alpha] })
            const app = makeApp()
            onStopUsing(app)
            keyClick(Qt.Key_Return)
            tryVerify(() => RomsManage.mockOpenRequest() !== "")
            compare(app.stack.length, 2, "not before the player said yes")
            verify(RomsManage.mockAnswer("ok"))
            tryVerify(() => app.stack.length === 1)
            compare(app.page.title, "Storage")
            tryVerify(() => placeIds(app).length === 1)
            tryVerify(() => child(app, "addDriveRow").activeFocus, 2000, "the row that stands there now")
        }

        function test_a_refused_stop_says_why_data() {
            return [
                { tag: "cancelled", status: "cancelled", en: "" },
                { tag: "failed", status: "failed", en: "This could not be saved. Try again." },
                { tag: "busy", status: "busy", en: "The game library is busy with another job. Try again when it is done." },
                { tag: "not-allowed", status: "not-allowed", en: "This profile can't change drives for games." }
            ]
        }
        function test_a_refused_stop_says_why(data) {
            drive({ ids: [alpha] })
            const app = makeApp()
            const page = onStopUsing(app)
            const facts = child(app, "placeFacts")
            const before = facts.text
            keyClick(Qt.Key_Return)
            tryVerify(() => RomsManage.mockOpenRequest() !== "")
            verify(RomsManage.mockAnswer(data.status))
            tryVerify(() => !page.removing.open)
            tryCompare(facts, "text", data.en === "" ? before : data.en)
            compare(facts.color, data.en === "" ? Theme.text : Theme.errorText)
            compare(app.stack.length, 2, "the page stays")
            verify(child(app, "stopUsing").activeFocus)
            compare(page.settings.notAdmin, data.status === "not-allowed")
            compare(child(app, "stopUsing").dimmed, data.status === "not-allowed")
            if (data.status === "not-allowed") {
                page.removing.problem = ""
                keyClick(Qt.Key_Return)
                compare(facts.text, data.en, "Accept on the dimmed button says why")
                compare(removeSpy.count, 1, "and asks nothing")
            }
        }

        // The place goes by another hand (another session, the shell's Settings): its page goes, with the game's page over it.
        function test_a_place_that_goes_takes_its_pages_away() {
            drive({ ids: [alpha] })
            const app = makeApp()
            openStorage(app)
            openPlace(app, one)
            tryVerify(() => child(app, "placeGrid").activeFocus)
            keyClick(Qt.Key_Return)
            compare(app.stack.length, 3)
            drive({ state: "none" })
            tryVerify(() => app.stack.length === 1)
            compare(app.page.title, "Storage")
            tryVerify(() => child(app, "addDriveRow").activeFocus, 2000, "the row that stands there now")
        }

        // ---- moves and searches ----------------------------------------------------------------------

        // They are the Storage tab's and an import is the Import tab's.
        function test_each_job_is_in_its_own_tab() {
            job()
            check()
            job({ id: "i1", kind: "rom-import", location: "" })
            const app = makeApp()
            openStorage(app)
            tryVerify(() => jobRows(app, "runningJobs").length === 2)
            compare(jobRows(app, "runningJobs").map(r => r.model.jobId).sort(), ["c1", "m1"])
            keyClick(Qt.Key_PageDown)
            compare(app.page.title, "Import")
            const rows = child(app, "jobRepeater")
            compare(rows.count, 1)
            compare(rows.itemAt(0).model.jobId, "i1")
        }

        function test_running_jobs_say_what_they_do() {
            job()
            check({ title: "", location: two, bytes_done: 1000000000, bytes_total: 4000000000 })
            job({ id: "m2", title: "", location: "internal", started: now - 900 })
            const app = makeApp()
            openStorage(app)
            tryVerify(() => jobRows(app, "runningJobs").length === 3)
            const said = {}
            for (const row of jobRows(app, "runningJobs"))
                said[row.model.jobId] = [findChild(row, "jobTitle").text, lineOf(row), findChild(row, "jobBar").visible]
            compare(said.m1, ["To SANDISK", "Moving games · 3.6 GB of 9.6 GB · 5 min left", true])
            compare(said.c1, ["USB drive", "Looking for games · 1 GB of 4 GB", true])
            compare(said.m2[0], "To this console", "a move to the console")
        }

        // A move's row says where the games go, running and ended; a search's names its drive.
        function test_a_row_says_where_the_games_go_data() {
            return [
                { tag: "a drive", over: {}, en: "To SANDISK", tr: "SANDISK sürücüsüne" },
                { tag: "no label", over: { title: "" }, en: "To the USB drive", tr: "USB sürücüye" },
                { tag: "the console", over: { location: "internal", title: "" }, en: "To this console", tr: "Bu konsola" },
                { tag: "a search", over: { kind: "rom-check" }, en: "SANDISK", tr: "SANDISK" }
            ]
        }
        function test_a_row_says_where_the_games_go(data) {
            job(data.over)
            ended("e1", data.over)
            const app = makeApp()
            openStorage(app)
            const rows = jobRows(app, "runningJobs").concat(jobRows(app, "endedJobs"))
            compare(rows.length, 2)
            const titles = () => rows.map(r => findChild(r, "jobTitle").text)
            compare(titles(), [data.en, data.en])
            hooks.setLanguage("tr")
            tryVerify(() => titles().every(t => t === data.tr), 2000, titles().join())
        }

        // The row that adds a drive is whole at every size, also beside "Admin only".
        function test_the_add_row_is_whole_data() {
            const out = []
            for (const lang of ["en", "tr"])
                for (const scale of [1, 1.5, 2])
                    out.push({ tag: lang + " " + scale, lang: lang, scale: scale })
            return out
        }
        function test_the_add_row_is_whole(data) {
            hooks.setLanguage(data.lang)
            hooks.setUiScale(data.scale)
            const app = makeApp()
            keyClick(Qt.Key_PageDown)
            const row = child(app, "addDriveRow")
            app.page.settings.notAdmin = true
            tryVerify(() => row.visible && row.value !== "")
            waitForRendering(app)
            verify(!findChild(row, "label").truncated, findChild(row, "label").text)
            verify(!findChild(row, "value").truncated, findChild(row, "value").text)
        }

        function test_ended_jobs_say_what_they_did_data() {
            const move = { moved: 40, added: 0 }
            const search = { kind: "rom-check", added: 3 }
            const failed = reason => ({ status: "failed", reason: reason })
            return [
                { tag: "move", over: { moved: 116, problems: 4 }, en: "116 games moved · 4 stayed · 5 min ago", tr: "116 oyun taşındı · 4 oyun yerinde kaldı · 5 dk önce" },
                { tag: "one", over: { moved: 1 }, en: "1 game moved · 5 min ago", tr: "1 oyun taşındı · 5 dk önce" },
                { tag: "search", over: { kind: "rom-check", added: 212, problems: 3 }, en: "212 games added · 3 problems · 5 min ago", tr: "212 oyun eklendi · 3 sorun · 5 dk önce" },
                { tag: "nothing", over: { kind: "rom-check" }, en: "No new games · 5 min ago", tr: "Yeni oyun yok · 5 dk önce" },
                { tag: "stopped move", over: Object.assign({ status: "cancelled" }, move), en: "Stopped. 40 games were moved.", tr: "Durduruldu. 40 oyun taşındı." },
                { tag: "stopped search", over: Object.assign({ status: "cancelled" }, search), en: "Stopped. 3 games were added.", tr: "Durduruldu. 3 oyun eklendi." },
                { tag: "unplugged", over: Object.assign(failed("drive-gone"), move), en: "The drive was unplugged. 40 games were moved.", tr: "Sürücünün bağlantısı kesildi. 40 oyun taşındı." },
                { tag: "power", over: failed("interrupted"), en: "The console was turned off before it was done.", tr: "Bitmeden konsol kapandı." },
                { tag: "read-only", over: failed("drive-read-only"), en: "The drive can't be written to any more.", tr: "Sürücüye artık yazılamıyor." },
                { tag: "library", over: failed("collection-failed"), en: "The game library couldn't be saved. Restart the console, then try again.", tr: "Oyun kitaplığı kaydedilemedi. Konsolu yeniden başlatıp deneyin." },
                { tag: "search failed", over: Object.assign({}, search, failed("helper-failed")), en: "The search stopped unexpectedly. Try again.", tr: "Arama beklenmedik şekilde durdu. Yeniden deneyin." },
                { tag: "move failed", over: failed("a-word-of-tomorrow"), en: "The move stopped unexpectedly. Try again.", tr: "Taşıma beklenmedik şekilde durdu. Yeniden deneyin." }
            ]
        }
        // An ended job is read-only: it can have the focus, and offers no A.
        function test_ended_jobs_say_what_they_did(data) {
            ended("e1", data.over)
            const app = makeApp()
            openStorage(app)
            tryVerify(() => jobRows(app, "endedJobs").length === 1)
            compare(child(app, "endedLabel").text, "Moves and searches")
            compare(jobRows(app, "runningJobs").length, 0)
            const row = jobRows(app, "endedJobs")[0]
            verify(lineOf(row).startsWith(data.en), lineOf(row))
            row.forceActiveFocus()
            compare(hints(app), "Tabs")
            keyClick(Qt.Key_Return)
            verify(!child(app, "stopDialog").shown)
            hooks.setLanguage("tr")
            tryVerify(() => lineOf(row).startsWith(data.tr), 2000, lineOf(row))
        }

        // A move that ends goes from the top of the tab to the ended ones; the focus on it goes to the row in its place.
        function test_a_job_that_ends_changes_its_list() {
            drive()
            job()
            const app = makeApp()
            openStorage(app)
            const row = jobRows(app, "runningJobs")[0]
            keyClick(Qt.Key_Up)
            verify(row.activeFocus, "it runs above the places")
            compare(hints(app), "Stop…|Tabs")
            keyClick(Qt.Key_Up)
            verify(child(app, "tabBar").activeFocus, "the first row now")
            row.forceActiveFocus()
            ended("m1", { moved: 2 })
            tryVerify(() => jobRows(app, "runningJobs").length === 0 && jobRows(app, "endedJobs").length === 1)
            tryVerify(() => child(app, "place_internal").activeFocus, 2000, "the row that stands there now")
        }

        // The second of two jobs ends: the focus is on the row that stands there now, not back at the top.
        function test_a_second_job_that_ends_keeps_the_place() {
            job()
            check({ started: now - 900 })
            const app = makeApp()
            openStorage(app)
            tryVerify(() => jobRows(app, "runningJobs").length === 2)
            const second = jobRows(app, "runningJobs")[1]
            compare(second.model.jobId, "c1")
            second.forceActiveFocus()
            ended("c1", { kind: "rom-check", added: 3 })
            tryVerify(() => jobRows(app, "runningJobs").length === 1)
            tryVerify(() => child(app, "place_internal").activeFocus, 2000, "the row that stands there now")
        }

        // Stop asks first, in the words of the kind; the safe answer has the focus, and Back is it.
        function test_stop_asks_first_data() {
            return [
                { tag: "move", over: {}, title: "Stop moving games?", detail: "Games that have arrived stay on SANDISK. The others stay where they are.", keep: "Keep moving", stop: "Stop moving",
                  trTitle: "Oyun taşıma durdurulsun mu?", trDetail: "Taşınmış oyunlar SANDISK sürücüsünde kalır. Diğerleri oldukları yerde kalır." },
                { tag: "to the console", over: { location: "internal", title: "" }, title: "Stop moving games?", detail: "Games that have arrived stay on this console. The others stay where they are.", keep: "Keep moving", stop: "Stop moving",
                  trTitle: "Oyun taşıma durdurulsun mu?", trDetail: "Taşınmış oyunlar bu konsolda kalır. Diğerleri oldukları yerde kalır." },
                { tag: "no label", over: { title: "" }, title: "Stop moving games?", detail: "Games that have arrived stay on the drive. The others stay where they are.", keep: "Keep moving", stop: "Stop moving",
                  trTitle: "Oyun taşıma durdurulsun mu?", trDetail: "Taşınmış oyunlar sürücüde kalır. Diğerleri oldukları yerde kalır." },
                { tag: "check", over: { kind: "rom-check", phase: "scan" }, title: "Stop looking for games?", detail: "Games that were found stay in the library.", keep: "Keep looking", stop: "Stop looking",
                  trTitle: "Oyun araması durdurulsun mu?", trDetail: "Bulunan oyunlar kitaplıkta kalır." }
            ]
        }
        function test_stop_asks_first(data) {
            job(data.over)
            const app = makeApp()
            openStorage(app)
            const row = jobRows(app, "runningJobs")[0]
            row.forceActiveFocus()
            keyClick(Qt.Key_Return)
            const dialog = child(app, "stopDialog")
            tryVerify(() => dialog.shown)
            compare([dialog.title, dialog.detail, dialog.safeText, dialog.confirmText], [data.title, data.detail, data.keep, data.stop])
            keyClick(Qt.Key_Escape)
            tryVerify(() => !dialog.shown)
            verify(row.activeFocus)
            compare(cancelSpy.count, 0)
            keyClick(Qt.Key_Return)
            tryVerify(() => dialog.shown)
            hooks.setLanguage("tr")
            tryCompare(dialog, "title", data.trTitle)
            compare(dialog.detail, data.trDetail)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(cancelSpy, "count", 1)
            compare(cancelSpy.signalArguments[0][1], "ok")
        }

        // Another profile's move: a profile that is no admin is refused once, in the tab's words, and then offered nothing.
        function test_another_profiles_job() {
            RomsManage.mockRole("standard")
            job({ mine: false })
            const app = makeApp()
            openStorage(app)
            const row = jobRows(app, "runningJobs")[0]
            verify(lineOf(row).endsWith("another profile started it"), lineOf(row))
            row.forceActiveFocus()
            keyClick(Qt.Key_Return)
            tryVerify(() => child(app, "stopDialog").shown)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryVerify(() => jobRows(app, "runningJobs").length === 2)
            compare(jobRows(app, "runningJobs")[1].text, "Only the profile that started this, or an admin, can stop it.")
            verify(app.page.settings.notAdmin)
            verify(row.activeFocus)
            compare(hints(app), "Tabs")
        }

        // The job ends under the card: the card closes, and the focus is on a row.
        function test_the_job_ends_under_the_card() {
            job()
            const app = makeApp()
            openStorage(app)
            jobRows(app, "runningJobs")[0].forceActiveFocus()
            keyClick(Qt.Key_Return)
            const dialog = child(app, "stopDialog")
            tryVerify(() => dialog.shown)
            ended("m1", { moved: 2 })
            tryVerify(() => !dialog.shown)
            tryVerify(() => child(app, "place_internal").activeFocus)
            compare(cancelSpy.count, 0)
        }

        // ---- Turkish, geometry ------------------------------------------------------------------------

        function test_the_tab_speaks_turkish() {
            drive({ ids: [alpha, file] })
            drive({ id: two, name: "", state: "absent" })
            job()
            const app = makeApp()
            openStorage(app)
            hooks.setLanguage("tr")
            tryCompare(app.page, "title", "Depolama")
            compare(child(app, "place_internal").label, "Bu konsol")
            compare(child(app, "place_" + one).value, "44,5 GB boş")
            verify(child(app, "place_" + one).detail.startsWith("1 oyun · "))
            verify(child(app, "place_" + one).detail.endsWith(" · 1 dosyaya sistem gerekiyor"))
            compare([child(app, "place_" + two).label, child(app, "place_" + two).value], ["USB sürücü", "Bağlı değil"])
            compare(child(app, "addDriveRow").label, "Oyunlar için sürücü kullan…")
            verify(lineOf(jobRows(app, "runningJobs")[0]).startsWith("Oyunlar taşınıyor · "))
            openPlace(app, two)
            compare([child(app, "moveGames").text, child(app, "stopUsing").text], ["Oyunları taşı…", "Kullanmayı bırak…"])
            compare(child(app, "placeFacts").text, "Bağlı değil. Bu oyunları oynamak, taşımak ya da silmek için bağlayın.")
        }

        // The places are 1200 x 112 from the content area's left edge; four tabs and the library's size do not touch; the head's
        // line stays in the page, beside the button or under it.
        function test_geometry_data() {
            return [{ tag: "1080p", w: 1920, h: 1080, scale: 1 }, { tag: "720p", w: 1280, h: 720, scale: 1 },
                    { tag: "150 %", w: 1920, h: 1080, scale: 1.5 }, { tag: "200 %", w: 1920, h: 1080, scale: 2 }, { tag: "720p 200 %", w: 1280, h: 720, scale: 2 }]
        }
        function test_geometry(data) {
            hooks.setUiScale(data.scale)
            hooks.setLanguage("tr")
            drive({ ids: [alpha, file] })
            const app = createTemporaryObject(appComponent, host, { width: data.w, height: data.h })
            tryVerify(() => app.page !== null)
            tryVerify(() => app.page.library.games > 0)
            waitForRendering(app)
            const bar = child(app, "tabBar")
            const size = child(app, "librarySize")
            const edge = item => item.mapToItem(app, item.width, 0).x
            tryVerify(() => !size.visible || edge(bar) <= size.mapToItem(app, 0, 0).x, 2000, "the tabs end before the library's size")
            compare(size.visible, data.scale < 2, "at 200 % the tabs have its room")
            verify(edge(bar) <= data.w * (1 - Theme.safeArea) + 0.5, "the tabs are inside the safe area")
            keyClick(Qt.Key_PageDown)
            const u = app.page.u
            const row = child(app, "place_" + one)
            fuzzyCompare(row.width, Math.min(1200 * u, app.page.width), 0.5)
            fuzzyCompare(row.height, 112 * u, 0.5)
            fuzzyCompare(row.mapToItem(app, 0, 0).x, data.w * Theme.safeArea, 0.5)
            openPlace(app, one)
            const facts = child(app, "placeFacts")
            const button = child(app, "stopUsing")
            tryVerify(() => facts.x + facts.width <= app.page.width + 0.5 && !facts.truncated, 2000, "the line is whole")
            const move = child(app, "moveGames")
            verify(button.x >= move.width || button.y >= move.height, "the two buttons are clear of each other")
            for (const b of [move, button])
                verify(b.x + b.width <= app.page.width + 0.5 && (facts.x >= b.x + b.width || facts.y >= b.y + b.height), "the line is clear of " + b.text)
            const first = child(app, "entryCard_" + alpha)
            const under = () => first.mapToItem(app, 0, 0).y >= facts.mapToItem(app, 0, facts.height).y - 0.5
            const head = child(app, "placeHead")
            const grid = child(app, "placeGrid")
            tryVerify(() => grid.activeFocus)
            // From 150 % there is too little room for a whole card: the games slide up, and the head is gone then, as on a system's page.
            const slides = data.scale >= 1.5
            tryVerify(() => under() === !slides && head.opacity === (slides ? 0 : 1), 2000, "the games and the head are never on each other")
            button.forceActiveFocus()
            tryVerify(() => under() && head.opacity === 1, 2000, "with the focus in the head the games are under it")
        }

        // ---- the shots ------------------------------------------------------------------------------

        function hasFocus(app, name) {
            const target = findChild(app, name)
            return target !== null && target.activeFocus
        }

        function focusLastEnded(app) {
            const last = jobRows(app, "endedJobs").slice(-1)[0]
            last.forceActiveFocus()
            tryVerify(() => last.activeFocus)
        }

        function shelf() {
            const games = ["Amber Coast", "Brass Orchard", "Cinder Vale", "Dune Runner", "Echo Harbor", "Frostline", "Glass Meridian", "Hollow Pines"]
                .map((title, i) => ({ id: "f" + String(i).padStart(31, "0"), title: title, system: ["nes", "psx", "megadrive"][i % 3] }))
            RomsManage.mockPut(games)
            return games.map(g => g.id)
        }

        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const drives = () => {
                drive({ ids: shelf().concat([file]) })
                drive({ id: two, name: "Family disk", state: "absent", ids: [beta] })
                drive({ id: "c".repeat(32), name: "Archive", state: "read-only", ids: [gamma] })
            }
            const place = (id, focus) => app => {
                openPlace(app, id)
                child(app, focus).forceActiveFocus()
            }
            const setups = [
                { name: "none", focus: "place_internal", prepare: () => {} },
                { name: "places", focus: "place_" + one, prepare: drives, act: app => child(app, "place_" + one).forceActiveFocus() },
                { name: "jobs", focus: "jobRow", prepare: () => {
                    drives()
                    job()
                    ended("e1", { moved: 116, problems: 4 })
                    ended("e2", { kind: "rom-check", title: "Family disk", location: two, status: "failed", reason: "drive-gone", added: 3, finished: now - 7200 })
                }, act: app => jobRows(app, "runningJobs")[0].forceActiveFocus() },
                { name: "ended", focus: "", prepare: () => {
                    drives()
                    ended("e1", { moved: 116, problems: 4 })
                    ended("e2", { kind: "rom-check", title: "Family disk", location: two, status: "failed", reason: "drive-gone", added: 3, finished: now - 7200 })
                }, act: app => focusLastEnded(app) },
                { name: "stop", focus: "", prepare: () => { drives(); job() }, act: app => {
                    jobRows(app, "runningJobs")[0].forceActiveFocus()
                    keyClick(Qt.Key_Return)
                    tryVerify(() => child(app, "stopDialog").shown)
                } },
                { name: "add-refused", focus: "addDriveRow", prepare: () => {}, act: app => {
                    child(app, "addDriveRow").forceActiveFocus()
                    keyClick(Qt.Key_Return)
                    tryVerify(() => RomsManage.mockOpenRequest() !== "")
                    RomsManage.mockAnswer("not-allowed")
                    tryVerify(() => child(app, "addDriveCaption").visible)
                } },
                { name: "failed", focus: "stateButton", prepare: () => { RomsManage.mockFail("ListLocations", "failed") }, failed: true },
                { name: "place", focus: "placeGrid", prepare: drives, act: place(one, "placeGrid") },
                { name: "place-head", focus: "stopUsing", prepare: drives, act: place(one, "stopUsing") },
                { name: "place-away", focus: "placeGrid", prepare: drives, act: place(two, "placeGrid") },
                { name: "place-empty", focus: "stopUsing", prepare: () => drive({ ids: [] }), act: place(one, "stopUsing") }
            ]
            for (const size of [{ w: 1920, h: 1080, tag: "1080", ui: 1 }, { w: 1920, h: 1080, tag: "1080-200", ui: 2 }, { w: 1280, h: 720, tag: "720", ui: 1 }]) {
                for (const setup of setups) {
                    init()
                    hooks.setUiScale(size.ui)
                    setup.prepare()
                    const app = makeApp(size.w, size.h)
                    if (setup.failed) {
                        keyClick(Qt.Key_PageDown)
                        tryCompare(app.page, "condition", "failed")
                    } else {
                        openStorage(app)
                    }
                    if (setup.act)
                        setup.act(app)
                    if (setup.focus !== "")
                        tryVerify(() => hasFocus(app, setup.focus), 2000, setup.name + ": the focus rests on " + setup.focus)
                    for (const lang of ["en", "tr"]) {
                        hooks.setLanguage(lang)
                        wait(200)                                         // the focus glide and the fills settle
                        grabImage(app).save(shotsDir + "/rommanager-storage-" + setup.name + "-" + lang + "-" + size.tag + ".png")
                    }
                    app.destroy()
                    wait(50)
                }
            }
        }
    }
}
