import QtQuick
import QtTest
import RuyaKit
import RuyaPlatform
import RomManager
import "layout.js" as Layout

// Moving games in the ROM Manager (RUY-2334; 04 §5.18 "Choose what moves", "Choose where", "A game"), on the mock backends: the
// games of a place and of a system, all of them as a filter and up to 500 one by one, the places they can go to and why one
// can't take them, "Another drive…", every answer of Move, and one game from "Stored on". The screenshots (EN and TR, 1080p,
// 720p and 200 %) are `dev.ps1 shots`' (rommanager-move-*.png).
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

    SignalSpy { id: registerSpy; target: Lifecycle; signalName: "registerInstanceFinished" }
    SignalSpy { id: moveSpy; target: RomsManage; signalName: "moveFinished" }
    SignalSpy { id: entriesSpy; target: RomsManage; signalName: "listEntriesFinished" }

    TestCase {
        id: testCase
        name: "RomManagerMove"
        when: windowShown

        // The mock's games: a NES game, a Mega Drive game, a two-disc PlayStation set; and the file that needs a system.
        readonly property string alpha: "a1000000000000000000000000000001"
        readonly property string beta: "b2000000000000000000000000000002"
        readonly property string gamma: "c3000000000000000000000000000003"
        readonly property string file: "e5000000000000000000000000000005"
        readonly property string one: "a".repeat(32)
        readonly property string two: "b".repeat(32)
        readonly property string three: "c".repeat(32)

        function init() {
            failOnWarning(/TypeError/)
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            hooks.setLanguage("en")
            hooks.setUiScale(1)
            Lifecycle.mockReset()
            RomsManage.mockReset()
            for (const spy of [registerSpy, moveSpy, entriesSpy])
                spy.clear()
        }

        function drive(over) {
            verify(RomsManage.mockFire("drive-location", Object.assign({ id: one, name: "SANDISK", state: "present", free: 44500000000 }, over)))
        }
        function check(over) {
            verify(RomsManage.mockFire("job-changed", Object.assign({
                id: "c1", kind: "rom-check", title: "Family disk", location: two, state: "running", status: "", reason: "", phase: "scan",
                percent: 12, bytes_done: 0, bytes_total: 0, rate_bps: 0, eta_s: 0, started: 1000, finished: 0, mine: true
            }, over)))
        }

        // `n` games of one file each, 1 GB or `size`.
        function shelf(n, size) {
            const games = []
            for (let i = 0; i < n; ++i)
                games.push(game(i, size === undefined ? {} : { members: [{ name: "Game " + i + ".chd", size: size, sha1: String(i).padStart(40, "0") }] }))
            RomsManage.mockPut(games)
            return games.map(g => g.id)
        }
        function game(i, over) {
            return Object.assign({ id: "f" + String(i).padStart(31, "0"), title: "Game " + String(i).padStart(4, "0"), system: "psx", discs: 1,
                                   members: [{ name: "Game " + i + ".chd", size: 1000000000, sha1: String(i).padStart(40, "0") }] }, over)
        }

        function makeApp(w, h) {
            const app = createTemporaryObject(appComponent, host, { width: w ?? 1920, height: h ?? 1080 })
            verify(app, "the app was created")
            tryVerify(() => app.page !== null, 2000, "the first page is made")
            tryCompare(registerSpy, "count", 1)
            tryVerify(() => app.page.library.games > 0)
            return app
        }
        function child(parent, name) {
            tryVerify(() => findChild(parent, name) !== null, 1000, name + " exists")
            return findChild(parent, name)
        }
        function hints(app) {
            return app.hints.map(h => h.text).join("|")
        }

        // The page that chooses, from "Move games…" of a place's or a system's page; it has everything the mock says.
        function moveFrom(app) {
            tryVerify(() => app.stack.length === 2 && app.page.ready && app.page.games.loaded)
            const button = child(app, "moveGames")
            tryVerify(() => button.visible && !button.dimmed)
            button.forceActiveFocus()
            keyClick(Qt.Key_Return)
            tryVerify(() => app.stack.length === 3 && app.page.choice !== undefined && app.page.games.loaded, 2000, "the choice opens")
            tryCompare(app.page.settings, "locationsLoaded", true)
            tryVerify(() => app.page.choice.list.activeFocus)
            return app.page
        }
        function fromPlace(app, id) {
            openPlace(app, id)
            return moveFrom(app)
        }
        function fromSystem(app, id) {
            app.page.pushRequested("system", { systemId: id, title: app.page.library.systemName(id) })
            return moveFrom(app)
        }
        // A place's page is opened from the Storage tab, which has read the places.
        function openPlace(app, id) {
            keyClick(Qt.Key_PageDown)
            tryCompare(app.page.settings, "locationsLoaded", true)
            child(app, "place_" + id).forceActiveFocus()
            keyClick(Qt.Key_Return)
            tryVerify(() => app.stack.length === 2 && app.page.games !== undefined && app.page.games.loaded, 2000, "the place opens")
        }
        // The row of `id` ("": All games).
        function rowOf(page, id) {
            const at = page.choice.rows.findIndex(r => r.id === id)
            verify(at >= 0, id + " has a row")
            page.choice.focusRow(at)
            return child(page, "moveRow_" + at)
        }
        function pick(page, id) {
            rowOf(page, id)
            keyClick(Qt.Key_Return)
        }
        // From the choice to the sheet, with the keys.
        function where(app, page) {
            keyClick(Qt.Key_Right)
            verify(child(page, "moveWhere").activeFocus)
            keyClick(Qt.Key_Return)
            tryVerify(() => page.target.shown && page.modal)
            return page.target
        }
        function rowsOf(sheet) {
            const said = []
            for (const id of sheet.ids) {
                const row = child(sheet, id === "" ? "moveAnother" : "moveTo_" + id)
                said.push([row.label, row.detail, row.dimmed].join("|"))
            }
            return said
        }
        function openAction() {
            tryVerify(() => RomsManage.mockOpenRequest() !== "", 1000, "the shell asks")
            return RomsManage.mockOpenAction()
        }
        function line(page) {
            return child(page, "moveLine").text
        }

        // ---- choose what moves -----------------------------------------------------------------------

        // A place: every entry it has, the file that needs a system too; the count and the size follow the choice, and the move names
        // the chosen ids alone.
        function test_games_of_a_place_one_by_one() {
            RomsManage.mockPut([{ id: alpha, title: "Alpha Quest", system: "nes", members: game(1).members }])
            drive({ ids: [alpha, beta, file] })
            const app = makeApp()
            const page = fromPlace(app, one)
            compare(page.title, "Move games from SANDISK")
            compare(page.total, 3)
            verify(rowOf(page, "").label === "All games" && rowOf(page, "").detail.startsWith("3 games · "), rowOf(page, "").detail)
            compare(rowOf(page, alpha).detail, "Nintendo Entertainment System · 1 GB")
            verify(rowOf(page, file).detail.startsWith("Needs a system · "))
            compare(child(page, "moveCount").text, "None chosen")
            compare(line(page), "Up to 500 at a time, or all of them with “All games”.")
            pick(page, file)
            pick(page, alpha)
            compare(page.choice.chosenCount, 2)
            verify(child(page, "moveCount").text.startsWith("2 of 3 chosen · 1 GB"), child(page, "moveCount").text)
            compare(hints(app), "Leave out|Jump|Back")
            const sheet = where(app, page)
            compare(sheet.title, "Move 2 games")
            compare(sheet.file, "1 GB, now on SANDISK")
            compare(rowsOf(sheet), ["This console|64 GB free|false".replace("64 GB", Format.bytes(64 * 1024 * 1024 * 1024)), "Another drive…||false"])
            compare(hints(app), "Select|Cancel")
            keyClick(Qt.Key_Return)
            const asked = openAction()
            compare(asked.action, "move")
            compare(asked.location, "internal")
            compare(Object.keys(asked.filter), ["ids"])
            compare(Array.from(asked.filter.ids).sort(), [alpha, file])
        }

        // "All games" is the place or the system itself, never ids; a row chosen after it is chosen alone.
        function test_all_games_is_a_filter_data() {
            return [{ tag: "a place", kind: "place", id: one, filter: { location: one }, title: "Move 12 games", tr: "12 oyunu taşı" },
                    { tag: "a system", kind: "system", id: "psx", filter: { system: "psx" }, title: "Move 13 PlayStation games", tr: "13 PlayStation oyununu taşı" }]
        }
        function test_all_games_is_a_filter(data) {
            const ids = shelf(12)
            drive({ ids: ids })
            const app = makeApp()
            const page = data.kind === "place" ? fromPlace(app, one) : fromSystem(app, "psx")
            pick(page, "")
            verify(page.choice.all && page.choice.isChosen(3))
            compare(page.choice.chosenCount, page.total)
            compare(hints(app), "Leave out|Jump|Back", "on All games itself")
            rowOf(page, ids[4])
            compare(hints(app), "Only this one|Jump|Back", "what A does at a game: the others are no longer chosen")
            hooks.setLanguage("tr")
            verify(hints(app).startsWith("Yalnızca bunu|"), hints(app))
            hooks.setLanguage("en")
            pick(page, ids[4])
            compare([page.choice.all, Object.keys(page.choice.chosen).join()], [false, ids[4]], "that row alone")
            pick(page, "")
            const sheet = where(app, page)
            compare(sheet.title, data.title)
            hooks.setLanguage("tr")
            compare(sheet.title, data.tr)
            compare(child(sheet, "moveTitle").text, data.tr)
            hooks.setLanguage("en")
            keyClick(Qt.Key_Return)
            compare(openAction().filter, data.filter)
        }

        // The number of all of them is the place's own, the files that need a system included, also before every page was read.
        function test_all_games_counts_what_was_not_read() {
            drive({ ids: shelf(540).concat([file]) })
            const app = makeApp()
            const page = fromPlace(app, one)
            compare(page.games.list.length, 500)
            compare(page.total, 541)
            compare(entriesSpy.count, 2, "one page for the place's page, one for this")
            pick(page, "")
            verify(child(page, "moveCount").text.startsWith("541 of 541 chosen · 540 GB"), child(page, "moveCount").text)
            page.choice.focusRow(page.choice.rows.length - 2)
            keyClick(Qt.Key_Down)
            tryCompare(page.games, "more", false)
            compare(page.games.list.length, 541, "the rest came with the focus near the end")
            verify(page.choice.all)
            compare(page.total, 541)
        }

        // 500 one by one, the most that Move takes; one more says so, and nothing changes.
        function test_five_hundred_and_one() {
            const ids = shelf(510, 1000000)
            drive({ ids: ids })
            const app = makeApp()
            const page = fromPlace(app, one)
            page.games.loadMore()
            tryCompare(page.choice, "files", 510)
            for (let i = 1; i <= 500; ++i)
                page.choice.toggle(i)
            compare(page.choice.chosenCount, 500)
            verify(line(page).startsWith("Up to 500"))
            pick(page, page.choice.rows[501].id)
            compare(page.choice.chosenCount, 500, "not one more")
            compare(line(page), "You can choose up to 500 games, or all of them.")
            hooks.setLanguage("tr")
            compare(line(page), "En çok 500 oyun ya da hepsini seçebilirsiniz.")
            hooks.setLanguage("en")
            pick(page, page.choice.rows[1].id)
            compare(page.choice.chosenCount, 499)
            verify(line(page).startsWith("Up to 500"), "the next choice clears it")
            pick(page, page.choice.rows[501].id)
            const sheet = where(app, page)
            compare(sheet.title, "Move 500 games")
            keyClick(Qt.Key_Return)
            compare(openAction().filter.ids.length, 500)
        }

        // A system's games on several places: one that is away can't be chosen, and one that goes away while it is chosen is left out, also
        // under the open sheet.
        function test_a_game_that_is_away() {
            RomsManage.mockPut([game(1), game(2), game(3)])
            const id = i => game(i).id
            drive({ ids: [id(1)] })
            drive({ id: two, name: "Family disk", state: "absent", ids: [id(2)] })
            const app = makeApp()
            const page = fromSystem(app, "psx")
            compare(page.title, "Move PlayStation games")
            const gone = rowOf(page, id(2))
            compare([gone.detail, gone.dimmed], ["Not on a connected drive.", true])
            compare(hints(app), "Jump|Back", "A does nothing there")
            keyClick(Qt.Key_Return)
            compare(page.choice.chosenCount, 0)
            compare(rowOf(page, id(1)).detail, "SANDISK · 1 GB")
            compare(rowOf(page, id(3)).detail, "This console · 1 GB")
            pick(page, id(1))
            pick(page, id(3))
            const sheet = where(app, page)
            compare(sheet.title, "Move 2 PlayStation games")
            drive({ state: "absent" })
            tryCompare(sheet, "title", "Move “Game 0003”")
            compare(page.choice.chosenCount, 1)
            verify(sheet.shown)
            compare(sheet.ids.includes("internal"), false, "the one that is left is on the console")
            verify(rowsOf(sheet)[0].endsWith("Not connected|true"), rowsOf(sheet)[0])
            RomsManage.mockRemove([id(3)])
            tryCompare(sheet, "shown", false, 2000, "nothing is chosen any more")
            tryVerify(() => page.choice.list.activeFocus)
            compare(sheet.title, "Move “Game 0003”", "it keeps its words while it goes")
        }

        // The drive of the page's games goes: none of them can be chosen, and "All games" neither.
        function test_a_place_that_goes_away_while_choosing() {
            const ids = shelf(3)
            drive({ ids: ids })
            const app = makeApp()
            const page = fromPlace(app, one)
            pick(page, "")
            drive({ state: "read-only" })
            tryVerify(() => !page.choice.all)
            compare(rowOf(page, "").detail, "Its drive is read-only.")
            verify(rowOf(page, ids[0]).dimmed && child(page, "moveWhere").dimmed)
            drive({ state: "none" })
            tryVerify(() => app.stack.length === 1 || app.page.placeId === undefined || app.page !== page, 2000, "the page goes with its place")
        }

        // ---- choose where ----------------------------------------------------------------------------

        // Every place but the one the games are on, each with its room or why it can't take them; the focus starts on the first that
        // can, and A on another does nothing.
        function test_every_reason_a_place_cannot_take_them() {
            const ids = shelf(2)
            drive({ free: 900000000 })
            drive({ id: two, name: "Family disk", state: "absent" })
            drive({ id: three, name: "Archive", state: "read-only" })
            drive({ id: "d".repeat(32), name: "", free: 5000000000 })
            const app = makeApp()
            const page = fromSystem(app, "psx")
            for (const id of ids)
                pick(page, id)
            const sheet = where(app, page)
            compare(sheet.file, "2 GB, now on this console")
            compare(rowsOf(sheet), ["SANDISK|Not enough room: 900 MB free|true", "Family disk|Not connected|true", "Archive|Read-only|true",
                                    "USB drive|5 GB free|false", "Another drive…||false"])
            verify(child(sheet, "moveTo_" + "d".repeat(32)).activeFocus, "the first that can")
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Up)
            verify(child(sheet, "moveTo_" + one).activeFocus)
            compare(hints(app), "Cancel")
            keyClick(Qt.Key_Return)
            wait(50)
            compare(RomsManage.mockOpenRequest(), "", "A does nothing there")
            hooks.setLanguage("tr")
            compare(sheet.title, "2 PlayStation oyununu taşı")
            compare(sheet.file, "2 GB, şu an bu konsolda")
            compare(child(sheet, "moveTo_" + one).detail, "Yeterli yer yok: 900 MB boş")
            hooks.setLanguage("en")
            keyClick(Qt.Key_Escape)
            tryCompare(sheet, "shown", false)
            tryVerify(() => child(page, "moveWhere").activeFocus, 2000, "Back lands on the button")
            compare(page.choice.chosenCount, 2, "the choice is kept")
        }

        // What is already at a place needs no room there.
        function test_room_is_counted_without_what_is_there() {
            const ids = shelf(2)
            drive({ free: 1500000000, ids: [ids[0]] })
            const app = makeApp()
            const page = fromSystem(app, "psx")
            for (const id of ids)
                pick(page, id)
            const sheet = where(app, page)
            compare(sheet.file, "2 GB", "they are at two places")
            compare(rowsOf(sheet).slice(0, 2).map(t => t.endsWith("|false")), [true, true])
        }

        // "Another drive…": the drive that was added has the focus, and the choice is as it was.
        function test_another_drive_is_added() {
            const ids = shelf(2)
            const app = makeApp()
            const page = fromSystem(app, "psx")
            pick(page, ids[1])
            const sheet = where(app, page)
            compare(rowsOf(sheet), ["Another drive…||false"], "no other place yet")
            keyClick(Qt.Key_Return)
            compare(openAction().action, "add-location")
            verify(sheet.working)
            verify(RomsManage.mockAnswer("ok"))
            tryVerify(() => sheet.ids.length === 2 && !sheet.working)
            const added = sheet.ids[0]
            tryVerify(() => child(sheet, "moveTo_" + added).activeFocus, 2000, "the new place")
            compare([page.choice.chosenCount, sheet.caption], [1, ""])
            // It is being searched: the line says that a move waits, no row offers one, and that goes when it is done.
            compare(hints(app), "Select|Cancel")
            check({ location: added, title: "Mock drive" })
            tryCompare(sheet, "caption", "Mock drive is being searched for games. Move them when that is done.")
            compare(rowsOf(sheet).map(r => r.endsWith("|true")), [true, true])
            compare(hints(app), "Cancel")
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Down)
            compare(hints(app), "Cancel")
            keyClick(Qt.Key_Return)
            wait(50)
            compare([RomsManage.mockOpenRequest(), sheet.working], ["", false], "A does nothing")
            keyClick(Qt.Key_Escape)
            tryCompare(sheet, "shown", false)
            tryVerify(() => child(page, "moveWhere").activeFocus)
            keyClick(Qt.Key_Return)
            tryVerify(() => sheet.shown && child(sheet, "moveTo_" + added).activeFocus, 2000, "it opens on the place that will take them")
            check({ location: added, title: "Mock drive", state: "finished", status: "ok" })
            tryCompare(sheet, "caption", "")
            compare(hints(app), "Select|Cancel")
            keyClick(Qt.Key_Return)
            const asked = openAction()
            compare([asked.action, asked.location, asked.filter.ids.join()], ["move", added, ids[1]])
        }

        function test_another_drive_is_not_added_data() {
            return [{ tag: "cancelled", status: "cancelled", text: "", tr: "" },
                    { tag: "failed", status: "failed", text: "No drive was added.", tr: "Sürücü eklenmedi." },
                    { tag: "a job runs", status: "busy", text: "The game library is busy with another job. Try again when it is done.", tr: "Oyun kitaplığı başka bir işle meşgul. Bitince yeniden deneyin." },
                    { tag: "another request", call: true, status: "busy", text: "The game library is busy. Try again in a moment.", tr: "Oyun kitaplığı meşgul. Biraz sonra yeniden deneyin." }]
        }
        function test_another_drive_is_not_added(data) {
            const ids = shelf(1)
            const app = makeApp()
            const page = fromSystem(app, "psx")
            pick(page, ids[0])
            const sheet = where(app, page)
            if (data.call)
                RomsManage.mockFail("AddLocation", data.status)
            keyClick(Qt.Key_Return)
            if (!data.call) {
                openAction()
                verify(RomsManage.mockAnswer(data.status))
            }
            tryCompare(sheet, "caption", data.text)
            tryCompare(sheet, "working", false)
            hooks.setLanguage("tr")
            compare(sheet.caption, data.tr)
            verify(sheet.shown && child(sheet, "moveAnother").activeFocus)
            compare(page.choice.chosenCount, 1)
        }

        // ---- what Move answers -----------------------------------------------------------------------

        // "ok" with a job: the sheet goes, nothing is chosen any more, and the line says where to see it while it runs.
        function test_a_move_that_starts() {
            const ids = shelf(3)
            drive({})
            const app = makeApp()
            const page = fromSystem(app, "psx")
            pick(page, ids[0])
            pick(page, ids[1])
            const sheet = where(app, page)
            keyClick(Qt.Key_Return)
            openAction()
            verify(RomsManage.mockAnswer("ok"))
            tryCompare(sheet, "shown", false)
            tryCompare(moveSpy, "count", 1)
            tryVerify(() => page.choice.list.activeFocus, 2000, "the focus is on the list")
            compare(page.choice.chosenCount, 0)
            tryVerify(() => line(page) === "The games are being moved. The Storage tab shows how far it is.")
            compare(sheet.title, "Move 2 PlayStation games", "it keeps its words while it goes")
            check({ id: sheet.job, kind: "rom-move", title: "SANDISK", location: one, state: "finished", status: "ok", finished: 2000 })
            tryVerify(() => line(page).startsWith("Up to 500"), 2000, "it is done")
            compare(app.stack.length, 3)
        }

        // "ok" without a job: all of them were there already, or are gone.
        function test_nothing_had_to_be_moved() {
            const ids = shelf(2)
            drive({ ids: [ids[0]] })
            const app = makeApp()
            const page = fromSystem(app, "psx")
            pick(page, ids[0])
            pick(page, ids[1])
            const sheet = where(app, page)
            sheet.focusRow(sheet.ids.indexOf(one))
            keyClick(Qt.Key_Return)
            openAction()
            drive({ ids: ids })             // the other one went there meanwhile
            tryVerify(() => sheet.subject.from === one)
            compare(sheet.ids, ["internal", ""], "their place is none to go to any more")
            verify(RomsManage.mockAnswer("ok"))
            tryCompare(sheet, "shown", false)
            compare(line(page), "Nothing had to be moved.")
            hooks.setLanguage("tr")
            compare(line(page), "Taşınacak bir şey yoktu.")
            hooks.setLanguage("en")
            pick(page, ids[0])
            verify(line(page).startsWith("Up to 500"))
        }

        // The places could not be read before the choice opened: they are read again by themselves, and Choose where has them.
        function test_places_that_could_not_be_read_are_read_again() {
            const ids = shelf(1)
            drive({})
            RomsManage.mockFail("ListLocations", "failed")
            const app = makeApp()
            app.page.pushRequested("move", { systemId: "psx" })
            tryVerify(() => app.stack.length === 2 && app.page.games.loaded && app.page.choice.list.activeFocus)
            const page = app.page
            tryCompare(page.settings, "locationsProblem", "failed")
            verify(!page.settings.locationsLoaded)
            pick(page, ids[0])
            const sheet = where(app, page)
            compare(sheet.ids, [""])
            RomsManage.mockFail("ListLocations", "")
            tryVerify(() => sheet.ids.includes(one), 5000, "without a signal or a press")
        }

        // A second move that starts nothing leaves the first one running, and the page still says so, once what came of the second has
        // been read.
        function test_a_second_move_leaves_the_first_running_data() {
            return [{ tag: "cancelled", status: "cancelled", text: "" }, { tag: "refused", status: "busy", text: "The game library is busy with another job. Try again when it is done." }]
        }
        function test_a_second_move_leaves_the_first_running(data) {
            const ids = shelf(3)
            drive({})
            const app = makeApp()
            const page = fromSystem(app, "psx")
            pick(page, ids[0])
            pick(page, ids[1])
            const sheet = where(app, page)
            keyClick(Qt.Key_Return)
            openAction()
            verify(RomsManage.mockAnswer("ok"))
            const running = "The games are being moved. The Storage tab shows how far it is."
            tryVerify(() => !sheet.shown && line(page) === running)
            const job = sheet.job
            pick(page, ids[2])
            where(app, page)
            keyClick(Qt.Key_Return)
            openAction()
            verify(RomsManage.mockAnswer(data.status))
            tryCompare(sheet, "working", false)
            compare([sheet.job, sheet.running], [job, true])
            keyClick(Qt.Key_Escape)
            tryCompare(sheet, "shown", false)
            compare(line(page), data.text !== "" ? data.text : running)
            pick(page, ids[2])
            compare(line(page), running, "two games: the first move's own words")
        }

        // Every other answer, of the call and of the request: its sentence in the sheet, which stays with the choice as it was.
        function test_a_refused_move_says_why_data() {
            const answered = [
                { status: "not-found", text: "That drive is no longer used for games.", tr: "Bu sürücü artık oyunlar için kullanılmıyor." },
                { status: "unavailable", text: "These games can't be moved now. Check that the drives are connected and not locked.",
                  tr: "Bu oyunlar şu anda taşınamıyor. Sürücülerin bağlı ve kilitsiz olduğundan emin olun." },
                { status: "read-only", text: "The drive is read-only.", tr: "Sürücü salt okunur." },
                { status: "busy", text: "The game library is busy with another job. Try again when it is done.", tr: "Oyun kitaplığı başka bir işle meşgul. Bitince yeniden deneyin." },
                { status: "failed", text: "The move could not start. Try again.", tr: "Taşıma başlatılamadı. Yeniden deneyin." },
                { status: "cancelled", text: "", tr: "" }]
            return answered.map(a => Object.assign({ tag: a.status, call: false }, a)).concat([
                Object.assign({ call: true }, answered[1], { tag: "call unavailable" }),
                Object.assign({ call: true }, answered[4], { tag: "call failed" })])
        }
        function test_a_refused_move_says_why(data) {
            const ids = shelf(1)
            drive({})
            const app = makeApp()
            const page = fromSystem(app, "psx")
            pick(page, ids[0])
            const sheet = where(app, page)
            if (data.call)
                RomsManage.mockFail("Move", data.status)
            keyClick(Qt.Key_Return)
            if (!data.call) {
                openAction()
                verify(sheet.working)
                verify(RomsManage.mockAnswer(data.status))
            }
            tryCompare(sheet, "caption", data.text)
            tryCompare(sheet, "working", false)
            hooks.setLanguage("tr")
            compare(sheet.caption, data.tr)
            hooks.setLanguage("en")
            verify(sheet.shown && child(sheet, "moveTo_" + one).activeFocus)
            compare(page.choice.chosenCount, 1)
            keyClick(Qt.Key_Escape)
            tryCompare(sheet, "shown", false)
            compare(line(page), data.text !== "" ? data.text : "Up to 500 at a time, or all of them with “All games”.", "it is still said on the page")
            pick(page, ids[0])
            verify(line(page).startsWith("Up to 500"), "until the next choice")
        }

        // "busy" from the call is this app's other request; from the request it is a job.
        function test_busy_is_two_things() {
            const ids = shelf(1)
            drive({})
            const app = makeApp()
            const page = fromSystem(app, "psx")
            pick(page, ids[0])
            const sheet = where(app, page)
            RomsManage.mockFail("Move", "busy")
            keyClick(Qt.Key_Return)
            tryVerify(() => sheet.caption !== "")
            compare(sheet.caption, page.refusalCaption("busy"))
            verify(sheet.caption !== "The game library is busy with another job. Try again when it is done.")
        }

        // A profile that is no admin: known once Move says it. The sheet goes, the rows are facts, and the pages under this one know.
        function test_no_admin() {
            const ids = shelf(1)
            drive({})
            const app = makeApp()
            const page = fromSystem(app, "psx")
            RomsManage.mockRole("standard")
            pick(page, ids[0])
            const sheet = where(app, page)
            keyClick(Qt.Key_Return)
            tryCompare(sheet, "shown", false)
            tryVerify(() => page.choice.list.activeFocus)
            verify(page.settings.notAdmin)
            compare([line(page), page.choice.chosenCount], ["This profile can't move games.", 0])
            compare(hints(app), "Jump|Back")
            hooks.setLanguage("tr")
            compare(line(page), "Bu profil oyun taşıyamaz.")
            hooks.setLanguage("en")
            keyClick(Qt.Key_Escape)
            tryVerify(() => app.stack.length === 2)
            const button = child(app, "moveGames")
            tryVerify(() => button.activeFocus && button.dimmed, 2000, "Back lands on the button")
            keyClick(Qt.Key_Return)
            compare(child(app, "defaultAppRefusal").text, "This profile can't move games.")
            compare(app.stack.length, 2)
        }

        // Known from another tab while the choice was open: the rows are facts, nothing is chosen, and the line says it.
        function test_no_admin_known_from_elsewhere() {
            const ids = shelf(1)
            const app = makeApp()
            const page = fromSystem(app, "psx")
            pick(page, ids[0])
            page.settings.notAdmin = true
            compare([line(page), page.choice.chosenCount], ["This profile can't move games.", 0])
            keyClick(Qt.Key_Return)
            compare(page.choice.chosenCount, 0, "A does nothing")
        }

        // ---- a place's and a system's page -----------------------------------------------------------

        // The button is there with something to move, and says why when nothing can leave.
        function test_the_button_of_a_place() {
            drive({ ids: [] })
            const app = makeApp()
            openPlace(app, one)
            const button = child(app, "moveGames")
            verify(!button.visible, "nothing is there")
            drive({ ids: [file] })
            tryVerify(() => button.visible && !button.dimmed, 2000, "something is there now")
            for (const state of ["absent", "read-only"]) {
                drive({ state: state, ids: [file] })
                tryVerify(() => button.dimmed, 2000, state)
                button.forceActiveFocus()
                keyClick(Qt.Key_Return)
                compare(app.stack.length, 2, state)
            }
            drive({ state: "present", ids: [file] })
            tryVerify(() => !button.dimmed, 2000, "it is back")
            keyClick(Qt.Key_Return)
            tryVerify(() => app.stack.length === 3 && app.page.choice.list.activeFocus, 2000, "the choice opens")
            keyClick(Qt.Key_Escape)
            tryVerify(() => app.stack.length === 2 && button.activeFocus, 2000, "Back lands on it")
        }

        // Beside the Default app row: Right and Left between the two.
        function test_the_button_of_a_system() {
            const app = makeApp()
            app.page.pushRequested("system", { systemId: "psx", title: "PlayStation" })
            tryVerify(() => app.stack.length === 2 && app.page.games.loaded && app.page.ready)
            const row = child(app, "defaultAppRow")
            const button = child(app, "moveGames")
            laidOut(app.page)
            verify(button.x >= row.width && button.x + button.width <= app.page.width)
            row.forceActiveFocus()
            keyClick(Qt.Key_Right)
            verify(button.activeFocus)
            keyClick(Qt.Key_Left)
            verify(row.activeFocus)
        }

        // ---- one game --------------------------------------------------------------------------------

        function openGame(app, id, title) {
            app.page.pushRequested("game", { entryId: id, title: title })
            tryVerify(() => app.stack.length === 2 && app.page.ready)
            tryCompare(app.page.settings, "locationsLoaded", true)
            return app.page
        }

        // From the game's page to the sheet, on "Stored on".
        function whereOne(app, page) {
            child(page, "gameFact_stored").forceActiveFocus()
            keyClick(Qt.Key_Return)
            const sheet = child(app, "moveSheet")
            tryVerify(() => sheet.shown && page.modal)
            return sheet
        }
        // What the page says under "Stored on", "" for nothing.
        function moveLine(page) {
            const line = child(page, "gameMoveLine")
            return line.visible ? line.text : ""
        }

        // "Stored on" moves this game; that it is being moved is a line under the row, and the header does not say it too.
        function test_one_game_from_stored_on() {
            RomsManage.mockPut([game(1)])
            drive({})
            const app = makeApp()
            const page = openGame(app, game(1).id, "Game 0001")
            const row = child(page, "gameFact_stored")
            compare([row.label, row.value, row.kind], ["Stored on", "This console", "page"])
            laidOut(page)
            fuzzyCompare(row.width, 1200 * page.u, 0.5)
            row.forceActiveFocus()
            compare(hints(app), "Move|Back|Tabs")
            keyClick(Qt.Key_Return)
            const sheet = child(app, "moveSheet")
            tryVerify(() => sheet.shown && page.modal)
            compare([sheet.title, sheet.file], ["Move “Game 0001”", "1 GB, now on this console"])
            compare(rowsOf(sheet), ["SANDISK|44.5 GB free|false", "Another drive…||false"])
            keyClick(Qt.Key_Return)
            const asked = openAction()
            compare([asked.location, asked.filter.ids.join()], [one, game(1).id])
            verify(RomsManage.mockAnswer("ok"))
            tryCompare(sheet, "shown", false)
            tryVerify(() => row.activeFocus, 2000, "the focus is back on the row")
            const running = "The game is being moved. The Storage tab shows how far it is."
            tryVerify(() => moveLine(page) === running)
            laidOut(page)
            verify(child(page, "gameMoveLine").y >= row.y + row.height && child(page, "gameFact_file").y >= child(page, "gameMoveLine").y + child(page, "gameMoveLine").height,
                   "between the row and the next facts")

            // Another one that the player leaves, or that is refused, starts nothing: the first still runs.
            whereOne(app, page)
            keyClick(Qt.Key_Return)
            openAction()
            verify(RomsManage.mockAnswer("cancelled"))
            tryCompare(sheet, "working", false)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !sheet.shown)
            compare(moveLine(page), running)
            check({ id: sheet.job, kind: "rom-move", title: "SANDISK", location: one, state: "finished", status: "ok", finished: 2000 })
            tryVerify(() => moveLine(page) === "", 2000, "it is done")
        }

        // The line is on the screen with the focus on its row, at every size, and whole.
        function test_the_line_of_stored_on_is_seen_data() {
            return test_geometry_data()
        }
        function test_the_line_of_stored_on_is_seen(data) {
            hooks.setUiScale(data.ui)
            hooks.setLanguage(data.lang)
            RomsManage.mockPut([game(1)])
            drive({})
            const app = makeApp(data.w, data.h)
            const page = openGame(app, game(1).id, "Game 0001")
            const sheet = whereOne(app, page)
            RomsManage.mockFail("Move", "unavailable")
            keyClick(Qt.Key_Return)
            tryVerify(() => sheet.caption !== "")
            const said = sheet.caption
            keyClick(Qt.Key_Escape)
            tryVerify(() => !sheet.shown && child(page, "gameFact_stored").activeFocus)
            compare(moveLine(page), said)
            const line = child(page, "gameMoveLine"), viewport = child(page, "gameViewport")
            tryVerify(() => Layout.settled(testCase, viewport), 2000, "the glide has landed")
            verify(!line.truncated)
            const top = line.mapToItem(viewport, 0, 0).y
            verify(top >= 0 && top + line.height <= viewport.viewHeight + 0.5, [top, line.height, viewport.viewHeight].join())
            const next = child(page, "gameFact_file")
            verify(next.y >= line.y + line.height, "clear of the next fact")
        }

        // Moved there, or gone, while the shell asked: the page says so, and the change of the library that it came with does not take
        // that away.
        function test_nothing_had_to_be_moved_for_one_game() {
            RomsManage.mockPut([game(1)])
            drive({})
            const app = makeApp()
            const page = openGame(app, game(1).id, "Game 0001")
            const sheet = whereOne(app, page)
            keyClick(Qt.Key_Return)
            openAction()
            drive({ ids: [game(1).id] })
            tryVerify(() => sheet.subject.from === one)
            verify(RomsManage.mockAnswer("ok"))
            tryCompare(sheet, "shown", false)
            compare(moveLine(page), "Nothing had to be moved.")
            entriesSpy.clear()
            RomsManage.mockPut([game(1, { region: "Europe" })])
            tryVerify(() => entriesSpy.count > 0, 2000, "the game is read again")
            hooks.setLanguage("tr")
            compare(moveLine(page), "Taşınacak bir şey yoktu.")
            hooks.setLanguage("en")
            whereOne(app, page)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !sheet.shown)
            compare(moveLine(page), "", "until the next try")
        }

        // A caption is of the last try: Play's, Delete's and Move's never stand side by side, and none hides a newer one.
        function test_the_last_try_has_the_word() {
            RomsManage.mockPut([game(1)])
            drive({})
            const app = makeApp()
            const page = openGame(app, game(1).id, "Game 0001")
            const refusal = () => child(page, "gameRefusal").visible ? child(page, "gameRefusal").text : ""
            const wrong = "Something went wrong. Try again."
            for (const button of [{ name: "gamePlay", member: "Play", text: "The console can't start this game now. Try again." },
                                  { name: "gameDelete", member: "Delete", text: wrong }]) {
                RomsManage.mockFail(button.member, "failed")
                child(page, button.name).forceActiveFocus()
                keyClick(Qt.Key_Return)
                tryVerify(() => refusal() === button.text, 2000, button.name)
                compare(moveLine(page), "", button.name + " clears what Move came to")
                const sheet = whereOne(app, page)
                RomsManage.mockFail("Move", "failed")
                keyClick(Qt.Key_Return)
                tryVerify(() => sheet.caption !== "")
                keyClick(Qt.Key_Escape)
                tryVerify(() => !sheet.shown)
                compare([refusal(), moveLine(page)], ["", "The move could not start. Try again."])
            }
        }

        // Refused: the reason in the sheet, and on the page when the sheet is closed.
        function test_one_game_refused() {
            RomsManage.mockPut([game(1)])
            drive({})
            const app = makeApp()
            const page = openGame(app, game(1).id, "Game 0001")
            child(page, "gameFact_stored").forceActiveFocus()
            keyClick(Qt.Key_Return)
            const sheet = child(app, "moveSheet")
            tryVerify(() => sheet.shown)
            keyClick(Qt.Key_Return)
            openAction()
            RomsManage.mockAnswer("read-only")
            tryCompare(sheet, "caption", "The drive is read-only.")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !sheet.shown && child(page, "gameFact_stored").activeFocus)
            compare(app.stack.length, 2)
            compare(moveLine(page), "The drive is read-only.")
            verify(Qt.colorEqual(child(page, "gameMoveLine").color, Theme.errorText))
            drive({ state: "read-only" })
            RomsManage.mockPut([game(1, { region: "Europe" })])
            tryVerify(() => moveLine(page) === "", 2000, "the library changed: it was of the state before")
        }

        // A page under another one reads nothing; when it is shown again it reads once and is current.
        function test_a_page_below_reads_when_it_is_shown_data() {
            return [{ tag: "a system", from: app => fromSystem(app, "psx") },
                    { tag: "a place", from: app => fromPlace(app, "internal") }]
        }
        function test_a_page_below_reads_when_it_is_shown(data) {
            shelf(3)
            drive({})
            const app = makeApp()
            const page = data.from(app)
            const below = app.stack[1]
            tryCompare(below.games, "call", 0)
            const had = below.games.list.length
            entriesSpy.clear()
            RomsManage.mockPut([game(7)])
            tryCompare(entriesSpy, "count", 1, 2000, "the page on top reads")
            tryVerify(() => page.games.list.length === had + 1)
            wait(3 * page.games.quiet)
            compare(entriesSpy.count, 1, "the page below does not")
            compare(below.games.list.length, had)
            keyClick(Qt.Key_Escape)
            tryVerify(() => app.page === below)
            tryCompare(entriesSpy, "count", 2)
            tryVerify(() => below.games.list.length === had + 1, 2000, "it is current")
            wait(3 * below.games.quiet)
            compare(entriesSpy.count, 2, "one read")
        }

        // LB and RB jump through the list and never leave the page: from letter to letter, back to "All games" and no
        // further, with games chosen and with none.
        function test_lb_and_rb_jump_and_keep_the_choice() {
            const titles = ["Alpha", "Another", "Bravo", "Charlie"]
            RomsManage.mockPut(titles.map((t, i) => game(i, { title: t })))
            drive({})
            const app = makeApp()
            const page = fromSystem(app, "psx")
            const list = page.choice.list
            const at = () => page.choice.rows[list.currentIndex].name
            const letters = ["All games"].concat(page.choice.rows.slice(1).map(r => r.name))
            verify(letters.indexOf("Alpha") > 0 && letters.indexOf("Charlie") > letters.indexOf("Bravo"), letters.join())
            page.choice.focusRow(0)
            compare(hints(app), "Choose|Jump|Back")
            keyClick(Qt.Key_PageUp)
            compare([app.stack.length, list.currentIndex], [3, 0], "LB on the first row does nothing")
            keyClick(Qt.Key_PageDown)
            compare(at(), page.choice.rows[1].name, "RB from All games: the first game")
            const first = list.currentIndex
            keyClick(Qt.Key_PageDown)
            verify(at().charAt(0) !== page.choice.rows[first].name.charAt(0), "the next letter: " + at())
            tryVerify(() => list.currentItem.activeFocus)
            keyClick(Qt.Key_Return)
            compare(page.choice.chosenCount, 1)
            for (let i = 0; i < 6; ++i)
                keyClick(Qt.Key_PageUp)
            compare([app.stack.length, list.currentIndex, page.choice.chosenCount], [3, 0, 1], "back at the top, the choice kept")
            // From a button too.
            keyClick(Qt.Key_Right)
            verify(child(page, "moveWhere").activeFocus)
            compare(hints(app), "Select|Jump|Back")
            keyClick(Qt.Key_PageDown)
            tryVerify(() => list.activeFocus)
            compare([list.currentIndex, page.choice.chosenCount], [1, 1])
            // The tab bar keeps the two keys for the tabs, and says so.
            page.choice.focusRow(0)
            keyClick(Qt.Key_Up)
            tryVerify(() => child(app, "tabBar").activeFocus)
            compare(hints(app), "Back|Tabs")
        }

        // At a place with several systems the two jump from system to system.
        function test_lb_and_rb_jump_by_system_at_a_place() {
            RomsManage.mockPut([game(1, { system: "nes" }), game(2, { system: "nes" }), game(3), game(4)])
            drive({})
            const app = makeApp()
            const page = fromPlace(app, "internal")
            const list = page.choice.list
            const group = () => page.choice.rows[list.currentIndex].group
            page.choice.focusRow(0)
            const seen = []
            let before = -1
            while (list.currentIndex !== before) {
                before = list.currentIndex
                keyClick(Qt.Key_PageDown)
                if (list.currentIndex !== before)
                    seen.push(group())
            }
            const groups = page.choice.rows.slice(1).map(r => r.group).filter((g, i, all) => i === 0 || all[i - 1] !== g)
            compare(seen.join(), groups.join(), "one press for each system")
            compare(app.stack.length, 3)
        }

        // Alpha, then Bravo over the first two reads of 500, then Charlie in the third.
        function letters() {
            RomsManage.mockClear()
            const games = []
            for (let i = 0; i < 1201; ++i)
                games.push(game(i, { title: (i < 300 ? "Alpha " : i < 1100 ? "Bravo " : "Charlie ") + String(i).padStart(4, "0") }))
            RomsManage.mockPut(games)
        }
        // On the first Bravo, the last group of the rows read.
        function onBravo() {
            letters()
            drive({})
            const app = makeApp()
            const page = fromSystem(app, "psx")
            page.choice.focusRow(1)
            keyClick(Qt.Key_PageDown)
            compare([page.choice.list.currentIndex, page.choice.rows.length], [301, 501])
            return page
        }
        function nameAt(page) {
            return page.choice.rows[page.choice.list.currentIndex].name
        }

        // RB stops only at the real end: the rows not read yet are asked for, over as many reads as it takes.
        function test_rb_goes_on_into_the_rows_not_read_yet() {
            const page = onBravo()
            keyClick(Qt.Key_PageDown)
            tryVerify(() => nameAt(page) === "Charlie 1100", 5000, nameAt(page))
            tryVerify(() => page.choice.list.currentItem.activeFocus)
            const at = page.choice.list.currentIndex
            keyClick(Qt.Key_PageDown)
            compare([page.choice.list.currentIndex, page.games.more], [at, false], "the end")
        }

        // What moves the player ends the wait: the rows come, and the focus stays where it is.
        function test_rb_waits_no_more_once_the_player_moved_data() {
            return [{ tag: "a row up", keys: [Qt.Key_Up], at: 300 },
                    { tag: "up and down again", keys: [Qt.Key_Up, Qt.Key_Down], at: 301 },
                    { tag: "a game chosen", keys: [Qt.Key_Return], at: 301 },
                    { tag: "to the buttons and back", keys: [Qt.Key_Return, Qt.Key_Right, Qt.Key_Up], at: 301 },
                    { tag: "the card from a button", before: [Qt.Key_Return, Qt.Key_Right], keys: [Qt.Key_Escape, Qt.Key_Return], at: 301 }]
        }
        function test_rb_waits_no_more_once_the_player_moved(data) {
            const page = onBravo()
            for (const key of data.before ?? [])
                keyClick(key)
            RomsManage.mockHold("ListEntries", true)
            keyClick(Qt.Key_PageDown)
            for (const key of data.keys)
                keyClick(key)
            tryVerify(() => page.choice.holdsFocus && !page.modal)
            RomsManage.mockHold("ListEntries", false)
            tryVerify(() => page.choice.rows.length > 501, 2000, "the next games are read")
            wait(100)
            compare(page.choice.list.currentIndex, data.at)
        }

        // A read that fails ends the wait too: rows that come later move nothing, and RB asks again.
        function test_rb_waits_no_more_after_a_failed_read() {
            const page = onBravo()
            RomsManage.mockFail("ListEntries", "failed")
            entriesSpy.clear()
            keyClick(Qt.Key_PageDown)
            tryCompare(entriesSpy, "count", 1)
            RomsManage.mockFail("ListEntries", "")
            page.games.reload()
            tryCompare(entriesSpy, "count", 2)
            wait(100)
            compare([page.choice.list.currentIndex, page.choice.rows.length], [301, 501])
            keyClick(Qt.Key_PageDown)
            tryVerify(() => nameAt(page) === "Charlie 1100", 5000, nameAt(page))
        }

        // A place whose first 500 games are all of one system, and which holds another: the two jump from system to system.
        function test_lb_and_rb_jump_by_system_past_the_first_rows() {
            RomsManage.mockClear()
            const games = []
            for (let i = 0; i < 610; ++i)
                games.push(game(i, { system: i < 600 ? "nes" : "psx", title: (i < 300 ? "Alpha " : "Bravo ") + String(i).padStart(4, "0") }))
            RomsManage.mockPut(games)
            drive({})
            const app = makeApp()
            const page = fromPlace(app, "internal")
            compare(page.choice.rows.length, 501)
            tryCompare(page, "last", "psx")
            page.choice.focusRow(1)
            keyClick(Qt.Key_PageDown)
            tryVerify(() => page.choice.rows[page.choice.list.currentIndex].id === game(600).id, 5000, nameAt(page))
        }

        // Leaving with games chosen by hand asks first; "Keep choosing" has the focus.
        function test_leaving_asks_only_with_games_chosen_by_hand_data() {
            return [{ tag: "none chosen", rows: [], asks: false },
                    { tag: "All games", rows: [0], asks: false },
                    { tag: "one game", rows: [1], asks: true },
                    { tag: "every game one by one", rows: [1, 2, 3], asks: true, detail: "3 games chosen. If you leave, this choice is lost." }]
        }
        function test_leaving_asks_only_with_games_chosen_by_hand(data) {
            shelf(3)
            drive({})
            const app = makeApp()
            const page = fromSystem(app, "psx")
            for (const row of data.rows) {
                page.choice.focusRow(row)
                keyClick(Qt.Key_Return)
            }
            keyClick(Qt.Key_Escape)
            const card = findChild(app, "moveLeave")
            if (!data.asks) {
                tryVerify(() => app.stack.length === 2, 1000, "left at once")
                return
            }
            tryCompare(card, "shown", true)
            compare([app.stack.length, card.title, card.detail], [3, "Leave this list?", data.detail ?? "1 game chosen. If you leave, this choice is lost."])
            verify(card.safeButton.activeFocus)
            compare([card.safeButton.text, card.confirmButton.text, hints(app)], ["Keep choosing", "Leave", "Select|Keep choosing"])
            // Keep choosing, by the button and by Back.
            for (const key of [Qt.Key_Return, Qt.Key_Escape]) {
                if (!card.shown)
                    keyClick(Qt.Key_Escape)
                tryCompare(card, "shown", true)
                keyClick(key)
                tryCompare(card, "shown", false)
                compare([app.stack.length, page.choice.chosenCount], [3, data.rows.length])
                tryVerify(() => page.choice.list.activeFocus)
            }
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Right)
            verify(card.confirmButton.activeFocus)
            keyClick(Qt.Key_Return)
            tryVerify(() => app.stack.length === 2, 1000, "Leave")
        }

        // Another tab, from the tab pill: the same question, and the pill stays until it is answered.
        function test_another_tab_asks_too_data() {
            return [{ tag: "Right", key: Qt.Key_Right }, { tag: "RB", key: Qt.Key_PageDown }, { tag: "Back", key: Qt.Key_Escape }]
        }
        function test_another_tab_asks_too(data) {
            shelf(3)
            drive({})
            const app = makeApp()
            const page = fromSystem(app, "psx")
            const tabs = child(app, "tabBar")
            pick(page, game(0).id)
            page.choice.focusRow(0)
            keyClick(Qt.Key_Up)
            tryVerify(() => tabs.activeFocus)
            keyClick(data.key)
            const card = findChild(app, "moveLeave")
            tryCompare(card, "shown", true)
            compare([app.stack.length, tabs.currentIndex, app.page === page], [3, 0, true])
            keyClick(Qt.Key_Return)
            tryVerify(() => tabs.activeFocus)
            compare([app.stack.length, tabs.currentIndex, page.choice.chosenCount], [3, 0, 1])
            keyClick(data.key)
            tryCompare(card, "shown", true)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            const back = data.key === Qt.Key_Escape
            tryVerify(() => app.stack.length === (back ? 2 : 1), 1000, "Leave")
            compare(tabs.currentIndex, back ? 0 : 1)
        }

        // What it asks about ends while it is open: it closes by itself.
        function test_the_question_closes_when_nothing_is_chosen_any_more() {
            const ids = shelf(3)
            drive({})
            const app = makeApp()
            const page = fromSystem(app, "psx")
            pick(page, ids[0])
            keyClick(Qt.Key_Escape)
            const card = findChild(app, "moveLeave")
            tryCompare(card, "shown", true)
            RomsManage.mockRemove([ids[0]])
            tryCompare(card, "shown", false)
            compare([page.choice.chosenCount, card.detail], [0, "1 game chosen. If you leave, this choice is lost."], "as it fades")
            compare(app.stack.length, 3)
            tryVerify(() => page.choice.list.activeFocus)
        }

        // A second move with nothing to do leaves the first one's line beside its own answer.
        function test_nothing_moved_keeps_the_running_line() {
            const ids = shelf(2)
            drive({})
            const app = makeApp()
            const page = fromSystem(app, "psx")
            pick(page, ids[0])
            const sheet = where(app, page)
            keyClick(Qt.Key_Return)
            openAction()
            verify(RomsManage.mockAnswer("ok"))
            tryCompare(sheet, "shown", false)
            const running = "The game is being moved. The Storage tab shows how far it is."
            tryCompare(sheet, "running", true)
            compare(line(page), running)
            pick(page, ids[1])
            where(app, page)
            keyClick(Qt.Key_Return)
            openAction()
            drive({ ids: [ids[1]] })
            tryVerify(() => sheet.subject.from === one)
            verify(RomsManage.mockAnswer("ok"))
            tryCompare(sheet, "shown", false)
            compare(line(page), "Nothing had to be moved. " + running)
        }

        // A search that fails, or whose drive leaves the list, gives the rows of Choose where back.
        function test_the_rows_come_back_after_a_search_data() {
            return [{ tag: "failed", end: () => check({ state: "finished", status: "failed", finished: 2000 }) },
                    // The door ends the search of a drive that left, after the list lost it.
                    { tag: "drive gone", end: () => { drive({ id: two, name: "Family disk", state: "none" })
                                                      check({ state: "finished", status: "unavailable", finished: 2000 }) } }]
        }
        function test_the_rows_come_back_after_a_search(data) {
            const ids = shelf(1)
            drive({})
            drive({ id: two, name: "Family disk" })
            const app = makeApp()
            const page = fromSystem(app, "psx")
            pick(page, ids[0])
            const sheet = where(app, page)
            const row = child(sheet, "moveTo_" + one)
            verify(!row.dimmed)
            check({})
            tryVerify(() => row.dimmed && sheet.caption !== "", 2000, "the search holds the rows")
            data.end()
            tryVerify(() => !row.dimmed && sheet.caption === "", 2000, "the rows are back")
            compare(sheet.modalHints.map(h => h.text).join("|"), "Select|Cancel")
        }

        // The line under a "Stored on" that is a fact stands between it and the facts under it.
        function test_the_line_under_a_fact_row() {
            RomsManage.mockPut([game(1)])
            drive({})
            const app = makeApp()
            const page = openGame(app, game(1).id, "Game 0001")
            const sheet = whereOne(app, page)
            keyClick(Qt.Key_Return)
            openAction()
            verify(RomsManage.mockAnswer("ok"))
            tryCompare(sheet, "shown", false)
            const row = child(page, "gameFact_stored"), said = child(page, "gameMoveLine")
            tryVerify(() => sheet.running && said.visible)
            page.settings.notAdmin = true           // Stored on is a fact now
            tryCompare(row, "kind", "info")
            verify(said.visible, "the move still runs")
            const next = child(page, "gameFact_file")
            tryVerify(() => said.y >= row.y + row.height && next.y >= said.y + said.height + Theme.spaceM * page.u - 0.5, 2000,
                      [row.y, row.height, said.y, said.height, next.y].join())
        }

        // The line fades with the facts around it when the column has scrolled it away.
        function test_the_line_fades_with_its_facts() {
            hooks.setUiScale(2)
            const members = []
            for (let i = 0; i < 12; ++i)            // enough files that the column scrolls far past Stored on
                members.push({ name: "Game 1 (Track " + i + ").bin", size: 1000, sha1: String(i).padStart(40, "0") })
            RomsManage.mockPut([game(1, { members: members })])
            drive({})
            const app = makeApp(1280, 720)
            const page = openGame(app, game(1).id, "Game 0001")
            const sheet = whereOne(app, page)
            RomsManage.mockFail("Move", "unavailable")
            keyClick(Qt.Key_Return)
            tryVerify(() => sheet.caption !== "")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !sheet.shown && child(page, "gameFact_stored").activeFocus)
            const said = child(page, "gameMoveLine"), row = child(page, "gameFact_stored")
            tryCompare(said, "opacity", 1)
            child(page, "gameFilesBlock").forceActiveFocus()
            tryCompare(row, "opacity", 0)
            tryCompare(said, "opacity", 0)
        }

        // A fact row, no more: with one place only, and for a game that can't leave its place.
        function test_stored_on_is_a_fact() {
            RomsManage.mockPut([game(1)])
            const app = makeApp()
            const page = openGame(app, game(1).id, "Game 0001")
            const row = child(page, "gameFact_stored")
            compare([row.value, row.kind], ["This console", "info"])
            row.forceActiveFocus()
            compare(hints(app), "Back|Tabs")
            drive({ ids: [game(1).id] })
            tryVerify(() => row.kind === "page" && row.value === "SANDISK")
            drive({ state: "read-only", ids: [game(1).id] })
            tryCompare(row, "kind", "info")
            drive({ state: "absent", ids: [game(1).id] })
            tryCompare(child(page, "gameMissing"), "text", "Connect SANDISK to play, move or delete this game.")
            compare(row.kind, "info")
            keyClick(Qt.Key_Return)
            compare(findChild(app, "moveSheet"), null, "A does nothing")
        }

        // ---- geometry --------------------------------------------------------------------------------

        function test_geometry_data() {
            const rows = []
            for (const lang of ["en", "tr"])
                for (const s of [{ w: 1920, h: 1080, ui: 1 }, { w: 1280, h: 720, ui: 1 }, { w: 1920, h: 1080, ui: 1.5 }, { w: 1920, h: 1080, ui: 2 }, { w: 1280, h: 720, ui: 2 }])
                    rows.push(Object.assign({ tag: [lang, s.h, s.ui].join(" "), lang: lang }, s))
            return rows
        }
        // Before anything of `item` is measured, after an answer or another state.
        function laidOut(item) {
            tryVerify(() => Layout.laidOut(testCase, item), 2000, "laid out: " + item.objectName)
        }
        function inside(item, box, what) {
            const at = item.mapToItem(box, 0, 0)
            verify(at.x >= -0.5 && at.y > -1 && at.x + item.width <= box.width + 0.5 && at.y + item.height < box.height + 1,
                   what + ": " + [at.x, at.y, item.width, item.height, box.width, box.height].map(n => n.toFixed(1)).join())
        }
        // The title is a sentence at every size: a name that is too long for the line gives way, not the words around it.
        function test_a_long_name_gives_way_in_the_title_data() {
            return test_geometry_data()
        }
        function test_a_long_name_gives_way_in_the_title(data) {
            hooks.setUiScale(data.ui)
            hooks.setLanguage(data.lang)
            RomsManage.mockPut([game(1, { title: longName })])
            drive({})
            const app = makeApp(data.w, data.h)
            const page = openGame(app, game(1).id, longName)
            const sheet = whereOne(app, page)
            const title = child(sheet, "moveTitle")
            laidOut(sheet)
            verify(!title.truncated, title.text)
            verify(title.contentWidth <= title.width + 0.5)
            const ends = data.lang === "en" ? ["Move “", "”"] : ["“", "” oyununu taşı"]
            verify(title.text.startsWith(ends[0] + longName.slice(0, 8)) && title.text.endsWith(ends[1]), title.text)
            compare(sheet.title, ends[0] + longName + ends[1], "a screen reader has it whole")
            verify(title.text.length < sheet.title.length, "it is too long at every size: " + title.text)
            verify(title.contentWidth > title.width - 2 * Theme.typeTitle * page.u, "no more of it is cut than has to be")
        }

        // The footer and the line stay on the page, the sheet's rows and its caption in the sheet, and the focused row is whole.
        function test_geometry(data) {
            hooks.setUiScale(data.ui)
            hooks.setLanguage(data.lang)
            const ids = shelf(30)
            drive({ free: 900000000 })
            drive({ id: two, name: "Family disk", state: "absent" })
            drive({ id: three, name: "Archive", state: "read-only" })
            drive({ id: "d".repeat(32), name: "", free: 5000000000 })
            const app = makeApp(data.w, data.h)
            const page = fromSystem(app, "psx")
            pick(page, ids[0])
            laidOut(page)
            inside(child(page, "moveFooter"), app, "the footer")
            inside(child(page, "moveLine"), app, "the line")
            verify(!child(page, "moveCount").truncated && !child(page, "moveLine").truncated, "whole words: " + child(page, "moveCount").text)
            const sheet = where(app, page)
            RomsManage.mockFail("Move", "unavailable")
            keyClick(Qt.Key_Return)
            tryVerify(() => sheet.caption !== "")
            tryVerify(() => child(sheet, "moveTo_" + "d".repeat(32)).activeFocus)
            laidOut(sheet)
            verify(!child(sheet, "moveCaption").truncated, "the refusal is whole")
            inside(child(sheet, "moveCaption"), child(sheet, "moveSheetPanel"), "the refusal")
            inside(child(sheet, "moveSheetPanel"), app, "the sheet")
            const caption = child(sheet, "moveCaption"), places = child(sheet, "movePlaces"), title = child(sheet, "moveTitle")
            const top = item => item.mapToItem(app, 0, 0).y
            verify(top(caption) >= top(title) + title.height - 0.5, "the refusal is clear of the title")
            verify(top(caption) >= top(places) + places.height - 0.5 || top(caption) + caption.height <= top(places) + 0.5, "and of the places")
            const list = child(sheet, "movePlaces")
            for (let i = 0; i < 5; ++i)
                keyClick(Qt.Key_Up)
            for (let i = 0; i < 5; ++i) {
                laidOut(sheet)
                inside(list.currentItem, list, "row " + i + " is whole")
                inside(list.currentItem, app, "row " + i + " is on the screen")
                keyClick(Qt.Key_Down)
            }
            verify(child(sheet, "moveAnother").activeFocus)
        }

        // ---- the shots -------------------------------------------------------------------------------

        // As long as a name gets here (30 letters).
        readonly property string longName: "Wanderers of the Molten Meadow"
        readonly property var names: ["Amber Coast", "Brass Orchard", "Cinder Vale", "Dune Runner", "Echo Harbor", "Frostline", "Glass Meridian", "Hollow Pines"]

        function seed() {
            const games = names.map((title, i) => game(i, { title: title, members: [{ name: title + ".chd", size: 380000000 + i * 90000000, sha1: String(i).padStart(40, "0") }] }))
            RomsManage.mockPut(games)
            const ids = games.map(g => g.id)
            drive({ ids: ids.slice(0, 5).concat([file]) })
            drive({ id: two, name: "Family disk", state: "absent", ids: [ids[6]] })
            drive({ id: three, name: "Archive", state: "read-only", free: 9000000000 })
            drive({ id: "d".repeat(32), name: "Travel", free: 300000000 })
        }
        // Two games are chosen, on SANDISK's page or on a system's.
        function openTwo(app, system) {
            const page = system ? fromSystem(app, system) : fromPlace(app, one)
            pick(page, game(1).id)
            pick(page, game(2).id)
            return page
        }
        function refuseTwo(app) {
            const sheet = where(app, openTwo(app))
            RomsManage.mockFail("Move", "unavailable")
            keyClick(Qt.Key_Return)
            tryVerify(() => sheet.caption !== "")
        }
        function startTwo(app) {
            const sheet = where(app, openTwo(app))
            keyClick(Qt.Key_Return)
            openAction()
            RomsManage.mockAnswer("ok")
            tryVerify(() => !sheet.shown)
        }

        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const setups = [
                { name: "place", act: app => openTwo(app) },
                { name: "all", act: app => pick(fromPlace(app, one), "") },
                { name: "system", act: app => openTwo(app, "psx") },
                { name: "limit", act: app => { openTwo(app).limited = true } },
                { name: "where", act: app => where(app, openTwo(app)) },
                { name: "where-refused", act: app => refuseTwo(app) },
                { name: "searched", act: app => {
                    check({ location: "d".repeat(32), title: "Travel" })
                    where(app, openTwo(app))
                } },
                { name: "started", act: app => startTwo(app) },
                { name: "from-system", act: app => {
                    app.page.pushRequested("system", { systemId: "psx", title: "PlayStation" })
                    tryVerify(() => app.stack.length === 2 && app.page.games.loaded && app.page.ready)
                    child(app, "moveGames").forceActiveFocus()
                } },
                { name: "game", act: app => child(openGame(app, game(1).id, names[1]), "gameFact_stored").forceActiveFocus() },
                { name: "game-where", act: app => {
                    child(openGame(app, game(1).id, names[1]), "gameFact_stored").forceActiveFocus()
                    keyClick(Qt.Key_Return)
                    tryVerify(() => child(app, "moveSheet").shown)
                } },
                { name: "game-long", sizes: ["1080-200"], act: app => {
                    RomsManage.mockPut([game(1, { title: longName })])
                    whereOne(app, openGame(app, game(1).id, longName))
                } },
                { name: "game-moving", act: app => {
                    whereOne(app, openGame(app, game(1).id, names[1]))
                    keyClick(Qt.Key_Return)
                    openAction()
                    RomsManage.mockAnswer("ok")
                    tryVerify(() => moveLine(app.page) !== "")
                } },
                { name: "game-away", act: app => child(openGame(app, game(6).id, names[6]), "gameFact_stored").forceActiveFocus() }
            ]
            for (const size of [{ w: 1920, h: 1080, tag: "1080", ui: 1 }, { w: 1920, h: 1080, tag: "1080-200", ui: 2 }, { w: 1280, h: 720, tag: "720", ui: 1 }]) {
                for (const setup of setups.filter(s => (s.sizes ?? [size.tag]).includes(size.tag))) {
                    init()
                    hooks.setUiScale(size.ui)
                    seed()
                    const app = makeApp(size.w, size.h)
                    setup.act(app)
                    for (const lang of ["en", "tr"]) {
                        hooks.setLanguage(lang)
                        wait(400)                                         // the focus glide, the sheet and the fills settle
                        grabImage(app).save(shotsDir + "/rommanager-move-" + setup.name + "-" + lang + "-" + size.tag + ".png")
                    }
                    app.destroy()
                    wait(50)
                }
            }
        }
    }
}
