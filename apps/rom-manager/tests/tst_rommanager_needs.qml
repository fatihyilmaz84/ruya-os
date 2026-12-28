import QtQuick
import QtTest
import RuyaKit
import RuyaPlatform
import RomManager

// The files that need a system (RUY-1872, RUY-2086; 04 §5.6; boards docs/design/rom-import-results), on the mock backends:
// RomFiling (SetSystem in calls of 500), the row over the Systems tab's tiles, the page, the system picker with its groups and
// jumps (RomSystemList), the question, the kept files and Delete…. The screenshots are `dev.ps1 shots`' (rommanager-needs-*).
Item {
    id: host
    width: 1920
    height: 1080

    Component { id: filingComponent; RomFiling {} }

    Component { id: appComponent; RomManagerApp { focus: true } }
    Component { id: listComponent; RomSystemList { width: 900 } }

    SignalSpy { id: registerSpy; target: Lifecycle; signalName: "registerInstanceFinished" }
    SignalSpy { id: entriesSpy; target: RomsManage; signalName: "listEntriesFinished" }
    SignalSpy { id: deleteSpy; target: RomsManage; signalName: "deleteEntriesFinished" }
    SignalSpy { id: locationsSpy; target: RomsManage; signalName: "listLocationsFinished" }
    SignalSpy { id: setSpy; target: RomsManage; signalName: "setSystemFinished" }

    TestCase {
        id: testCase
        name: "RomManagerNeeds"
        when: windowShown

        // The mock's games: two of the NES, one of the Mega Drive, a two-disc PlayStation set; and one file with no system.
        readonly property string gamma: "c3000000000000000000000000000003"
        readonly property string beta: "b2000000000000000000000000000002"
        readonly property string mystery: "e5000000000000000000000000000005"

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            failOnWarning(/TypeError/)          // a delayed call of a picker that went meanwhile
            hooks.setLanguage("en")
            hooks.setUiScale(1)
            hooks.setSafeArea(0.05)
            for (const spy of [registerSpy, entriesSpy, deleteSpy, locationsSpy])
                spy.clear()
            Lifecycle.mockReset()
            RomsManage.mockReset()
            setSpy.clear()
        }

        function idOf(i) {
            return "e" + String(i).padStart(31, "0")
        }

        function fileOf(i) {
            const name = "File " + String(i + 1).padStart(4, "0") + ".bin"
            return { id: idOf(i), system: "", title: name, identified: false, size: (i + 1) * 1000,
                     members: [{ name: name, size: (i + 1) * 1000, hashes: { sha1: String(i).padStart(40, "a") } }] }
        }

        // `n` files without a system, "File 0001.bin" of i KB each, each with its own sha1; the other files are gone, and with
        // `alone` the games too.
        function putFiles(n, alone) {
            if (alone)
                RomsManage.mockClear()
            else
                RomsManage.mockRemove([mystery])
            const files = Array.from({ length: n }, (_, i) => fileOf(i))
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

        // ---- helpers ----

        function child(parent, name) {
            let item = null
            tryVerify(() => { item = findChild(parent, name); return item !== null }, 2000, name + " exists")
            return item
        }

        function press(key, times) {
            for (let i = 0; i < (times ?? 1); ++i)
                keyClick(key)
        }

        function hintTexts(app) {
            return app.hints.map(h => h.text).join("|")
        }

        function makeApp(w, h) {
            const app = createTemporaryObject(appComponent, host, { width: w ?? 1920, height: h ?? 1080 })
            verify(app, "the app was created")
            tryVerify(() => app.page !== null, 2000, "the first page is made")
            tryCompare(registerSpy, "count", 1)      // the mock sends its signals to a registered app only
            return app
        }

        // The page, opened from its row, its files read.
        function openNeeds(w, h) {
            const app = makeApp(w, h)
            tryCompare(child(app, "needsRow"), "visible", true)
            child(app, "needsRow").forceActiveFocus()
            press(Qt.Key_Return)
            tryCompare(app, "pushed", true)
            tryVerify(() => app.page.rows.length > 0, 5000, "the files are read")
            return app
        }

        function row(app, i) {
            return child(app.page, "needsRow_" + i)
        }

        function line(app) {
            return child(app.page, "needsLine").text
        }

        // The picker's list with the focus on the first row of the system `name`.
        function onSystem(app, name) {
            const list = child(app, "needsSystems")
            list.focusRow(list.rows.findIndex(r => r.name === name))
            return list
        }

        function focusedSystem(app) {
            const list = child(app, "needsSystems")
            verify(list.activeFocus, "the picker has the focus")
            return list.rows[list.currentIndex].name
        }

        // The chosen files go under `name`, through the picker (and the question, for more than one).
        function fileUnder(app, name) {
            child(app.page, "needsSystem").forceActiveFocus()
            press(Qt.Key_Return)
            tryCompare(child(app, "needsSheet"), "opacity", 1)
            onSystem(app, name)
            press(Qt.Key_Return)
            if (child(app, "needsQuestion").shown) {
                press(Qt.Key_Right)
                press(Qt.Key_Return)
            }
        }

        // ---- the row over the tiles ----

        // Only while files need a system, with the door's own count; the first tile keeps the focus, Up reaches the row, Up again
        // the pill; the page's Back lands on the row.
        function test_the_row_over_the_tiles() {
            const app = makeApp()
            const grid = child(app, "systemsGrid"), way = child(app, "needsRow")
            tryCompare(way, "visible", true)
            compare(way.label, "1 file needs a system")
            compare(way.detail, "Choose its system so you can play it.")
            compare([way.mapToItem(app, 0, 0).x, way.mapToItem(app, 0, 0).y, way.width, way.height], [96, 258, 900, 112])
            fuzzyCompare(child(app, "systemTile_megadrive").mapToItem(app, 0, 0).y, 394, 0.5)      // not the focused one: that is larger
            verify(grid.activeFocus, "the focus starts on the first tile")
            RomsManage.mockPut([{ id: idOf(1), system: "" }])
            tryCompare(way, "label", "2 files need a system")
            compare(way.detail, "Choose a system for the games. Delete the rest.")
            hooks.setLanguage("tr")
            compare([way.label, way.detail], ["2 dosya için sistem gerekiyor", "Oyunlar için sistem seçin. Gerisini silin."])
            hooks.setLanguage("en")
            press(Qt.Key_Up)
            verify(way.activeFocus)
            compare(hintTexts(app), "Open|Tabs")
            press(Qt.Key_Up)
            verify(child(app, "tabBar").activeFocus)
            press(Qt.Key_Down)
            verify(way.activeFocus, "Down returns to it")
            press(Qt.Key_Down)
            verify(grid.activeFocus)
            press(Qt.Key_Up)
            press(Qt.Key_Return)
            tryCompare(app.page, "title", "Needs a system")
            press(Qt.Key_Escape)
            compare(app.stack.length, 1)
            verify(way.activeFocus, "Back lands on the row")
            press(Qt.Key_Down)
            press(Qt.Key_Return)
            tryCompare(app, "pushed", true)
            press(Qt.Key_Escape)
            verify(grid.activeFocus, "Back from a system lands on its tile")
            // The last file goes while the row has the focus.
            press(Qt.Key_Up)
            verify(way.activeFocus)
            RomsManage.mockRemove([mystery, idOf(1)])
            tryCompare(way, "visible", false)
            tryVerify(() => grid.activeFocus)
            fuzzyCompare(child(app, "systemTile_megadrive").mapToItem(app, 0, 0).y, 258, 0.5)
            press(Qt.Key_Up)
            verify(child(app, "tabBar").activeFocus)
        }

        // One ListLocations when the tab opens, one when the page over it goes, one for a burst of changes; none under that page.
        function test_the_row_reads_its_count_once() {
            const app = makeApp()
            tryCompare(child(app, "needsRow"), "visible", true)
            wait(200)
            compare(locationsSpy.count, 1, "the tab opened")
            for (let i = 1; i < 6; ++i) {
                RomsManage.mockPut([{ id: idOf(i), system: "" }])
                wait(20)
            }
            tryCompare(app.page.settings, "needsSystem", 6)
            wait(200)
            compare(locationsSpy.count, 2, "five changes, one after another")
            child(app, "needsRow").forceActiveFocus()
            press(Qt.Key_Return)
            tryVerify(() => app.page.rows.length > 0)
            RomsManage.mockPut([{ id: idOf(7), system: "" }])
            wait(200)
            compare(locationsSpy.count, 2, "nothing shows the count")
            press(Qt.Key_Escape)
            tryCompare(app.page.settings, "needsSystem", 7)
            wait(200)
            compare(locationsSpy.count, 3)
            RomsManage.mockPut([{ id: idOf(8), system: "" }])
            tryCompare(app.page.settings.settle, "running", true)
            app.page.settings.readStorage()
            tryCompare(app.page.settings, "needsSystem", 8)
            wait(200)
            compare(locationsSpy.count, 4, "a read made meanwhile covers the change")
        }

        // No game at all: the row stands over the first run's panel and has the focus.
        function test_the_row_without_games() {
            putFiles(3, true)
            const app = makeApp()
            const way = child(app, "needsRow")
            tryVerify(() => way.visible && way.activeFocus)
            compare(app.page.condition, "empty")
            compare(hintTexts(app), "Open|Tabs")
            const button = child(app.page, "stateButton")
            verify(way.mapToItem(app, 0, way.height).y < child(app.page, "stateIcon").mapToItem(app, 0, 0).y, "over the panel")
            press(Qt.Key_Down)
            verify(button.activeFocus)
            press(Qt.Key_Up)
            verify(way.activeFocus)
            press(Qt.Key_Up)
            verify(child(app, "tabBar").activeFocus)
            press(Qt.Key_Down)
            press(Qt.Key_Return)
            tryCompare(app.page, "title", "Needs a system")
        }

        // A large UI size: the glyph gives way, the panel starts under the row, and scrolls up to its button when that takes the
        // focus, with its sentence whole under the tab bar.
        function test_the_row_without_games_at_200_percent_data() {
            return [{ tag: "en" }, { tag: "tr" }]
        }
        function test_the_row_without_games_at_200_percent(data) {
            hooks.setLanguage(data.tag)
            hooks.setUiScale(2)
            putFiles(3, true)
            const app = makeApp()
            const way = child(app, "needsRow")
            tryVerify(() => way.visible && way.activeFocus)
            const sentence = child(app.page, "stateSentence"), button = child(app.page, "stateButton")
            const bottom = item => item.mapToItem(app, 0, item.height).y
            verify(!child(app.page, "stateIcon").visible, "the glyph gave way")
            verify(sentence.mapToItem(app, 0, 0).y >= bottom(way), "nothing of it lies on the row")
            compare(child(app, "pageTitle").opacity, 1)
            press(Qt.Key_Down)
            verify(button.activeFocus)
            tryVerify(() => app.page.lift > 0 && app.page.lift === app.page.liftTo)
            verify(bottom(button) <= child(app, "hintBar").y, "the button is in view")
            verify(sentence.mapToItem(app, 0, 0).y >= bottom(child(app, "tabBar")), "no line of the sentence is cut")
            verify(button.mapToItem(app, 0, 0).y >= bottom(child(app, "tabBar")))
            tryCompare(child(app, "pageTitle"), "opacity", 0)
            tryCompare(way, "opacity", 0)
            tryCompare(child(app, "hintShade"), "opacity", app.page.shadeShown ? 1 : 0)
            press(Qt.Key_Up)
            verify(way.activeFocus)
            tryCompare(way, "opacity", 1)
            tryCompare(child(app, "hintShade"), "opacity", 1)
        }

        // At 150 % the panel fits under the row without its glyph: no shade dims its last line.
        function test_a_panel_that_fits_is_not_dimmed() {
            hooks.setUiScale(1.5)
            putFiles(3, true)
            const app = makeApp()
            tryVerify(() => child(app, "needsRow").activeFocus)
            verify(!child(app.page, "stateIcon").visible)
            compare(app.page.panelOver, 0)
            const note = child(app.page, "stateNote")
            verify(note.mapToItem(app, 0, note.height).y <= child(app, "hintBar").y)
            tryCompare(child(app, "hintShade"), "opacity", 0)
        }

        // ---- the list ----

        function test_the_list_names_every_file() {
            RomsManage.mockPut([{ id: idOf(7), system: "", title: "Lanternfall", discs: 2, size: 0,
                                  members: [{ name: "Lanternfall.m3u", size: 100, hashes: {} }, { name: "a/Lanternfall (Disc 1).chd", size: 1300000000, hashes: {} }] },
                                { id: idOf(8), system: "", title: "zeta", members: [{ name: "roms/Zeta.iso", size: 640000000, hashes: {} }] }])
            RomsManage.mockRemove([mystery])
            const app = openNeeds()
            compare(app.page.rows.map(r => r.name + " / " + r.detail),
                    ["All files / 2 files · 1.9 GB", "Lanternfall / 2 discs · 1.3 GB", "Zeta.iso / 640 MB"])
            tryVerify(() => row(app, 1).activeFocus, 2000, "the focus starts on the first file")
            compare(hintTexts(app), "Choose|Jump|Back")
            compare([row(app, 1).width, row(app, 1).height], [1200, 112])
            compare(row(app, 1).mapToItem(app, 0, 0).y, 258 + 128)
            hooks.setLanguage("tr")
            compare(app.page.title, "Sistem gerekiyor")
            compare(row(app, 0).label === "Tüm dosyalar", false, "read with the list")
            press(Qt.Key_Escape)
            press(Qt.Key_Return)
            tryVerify(() => app.page.rows.length > 0)
            compare(app.page.rows.map(r => r.name + " / " + r.detail).slice(0, 2), ["Tüm dosyalar / 2 dosya · 1,9 GB", "Lanternfall / 2 disk · 1,3 GB"])
        }

        // A name too long is cut in its middle: its end tells it apart.
        function test_a_long_name_is_cut_in_the_middle() {
            const name = "Ironbark Knights - The Long Winter of the Northern Marches Special Edition (Europe) (En,Fr,De,Es,It) (Rev 2).iso"
            RomsManage.mockPut([{ id: mystery, members: [{ name: name, size: 5, hashes: {} }] }])
            const app = openNeeds()
            const label = findChild(row(app, 1), "label")
            compare(label.elide, Text.ElideMiddle)
            verify(label.truncated)
            compare(row(app, 1).Accessible.name, name + ", 5 bytes")
        }

        // A chooses and leaves out; All files is all of them; the buttons wake with the first and no key leads to them before.
        function test_choosing() {
            putFiles(3)
            const app = openNeeds()
            const count = child(app.page, "needsCount"), del = child(app.page, "needsDelete"), sys = child(app.page, "needsSystem")
            tryVerify(() => row(app, 1).activeFocus)
            compare(count.text, "None chosen")
            verify(del.dimmed && sys.dimmed)
            press(Qt.Key_Right)
            verify(row(app, 1).activeFocus, "the focus stays on the row")
            press(Qt.Key_Down, 3)
            verify(row(app, 3).activeFocus, "and at the last one")
            press(Qt.Key_Return)
            verify(row(app, 3).current)
            verify(findChild(row(app, 3), "currentMark").visible)
            compare([count.text, hintTexts(app)], ["1 of 3 chosen", "Leave out|Jump|Back"])
            verify(!del.dimmed && !sys.dimmed)
            press(Qt.Key_Down)
            verify(sys.activeFocus, "Down from the last row")
            compare(hintTexts(app), "Select|Jump|Back")
            press(Qt.Key_Left)
            verify(del.activeFocus)
            press(Qt.Key_Up)
            verify(row(app, 3).activeFocus, "back to the row it came from")
            press(Qt.Key_Up)
            press(Qt.Key_Right)
            verify(sys.activeFocus, "Right from any row")
            press(Qt.Key_Up)
            verify(row(app, 2).activeFocus)
            press(Qt.Key_Up, 2)
            verify(row(app, 0).activeFocus)
            verify(!row(app, 0).current)
            press(Qt.Key_Return)
            compare(count.text, "3 of 3 chosen")
            verify(row(app, 0).current && row(app, 1).current)
            hooks.setLanguage("tr")
            compare([count.text, hintTexts(app)], ["Seçilen: 3 / 3", "Çıkar|Atla|Geri"])
            hooks.setLanguage("en")
            press(Qt.Key_Return)
            compare(count.text, "None chosen")
            press(Qt.Key_Up)
            verify(child(app, "tabBar").activeFocus)
            press(Qt.Key_Down)
            verify(row(app, 0).activeFocus)
            press(Qt.Key_Escape)
            verify(child(app, "needsRow").activeFocus)
        }

        // The list scrolls by whole rows, the next one peeking, and its rows follow the collection: a file that goes elsewhere is no
        // longer chosen, and the focus stays on its file.
        function test_the_list_follows_the_collection() {
            const ids = putFiles(8)
            const app = openNeeds()
            const list = child(app.page, "needsList")
            tryVerify(() => row(app, 1).activeFocus)
            compare([list.fullRows, list.height], [4, 544])
            tryCompare(row(app, 4), "opacity", Theme.peekOpacity)
            press(Qt.Key_Down, 4)
            verify(row(app, 5).activeFocus)
            compare(list.firstRow, 2)
            press(Qt.Key_Return)
            press(Qt.Key_Up)
            press(Qt.Key_Return)
            compare(app.page.chosenCount, 2)
            RomsManage.mockRemove([ids[0], ids[4]])
            tryCompare(app.page, "files", 6)
            compare(app.page.rows[list.currentIndex].id, ids[3], "the focus stays on its file")
            tryVerify(() => row(app, list.currentIndex).activeFocus)
            compare(Object.keys(app.page.chosen), [ids[3]])
            RomsManage.mockRemove([ids[3]])
            tryCompare(app.page, "files", 5)
            compare(app.page.rows[list.currentIndex].id, ids[5], "the row that stands in its place")
            tryVerify(() => row(app, list.currentIndex).activeFocus)
        }

        // Nothing is chosen any more while a button has the focus: it goes back to a row.
        function test_the_focus_leaves_a_button_with_nothing_to_do() {
            const ids = putFiles(3)
            const app = openNeeds()
            tryVerify(() => row(app, 1).activeFocus)
            press(Qt.Key_Return)
            press(Qt.Key_Right)
            verify(child(app.page, "needsSystem").activeFocus)
            RomsManage.mockRemove([ids[0]])
            tryCompare(app.page, "files", 2)
            tryVerify(() => row(app, 1).activeFocus)
        }

        // What opening costs: one read for up to 500 files, nothing for a row, a choice or the picker.
        function test_what_opening_costs() {
            putFiles(40)
            const app = openNeeds()
            compare(entriesSpy.count, 1, "one ListEntries for 40 files")
            tryVerify(() => row(app, 1).activeFocus)
            press(Qt.Key_Up)
            press(Qt.Key_Return)
            press(Qt.Key_Right)
            press(Qt.Key_Return)
            tryCompare(child(app, "needsSheet"), "shown", true)
            wait(50)
            compare(entriesSpy.count, 1)
        }

        // ---- the system ----

        // One file: its name, no question; it leaves, the line says so and the focus is on the first file left.
        function test_one_file_is_filed_at_once() {
            const ids = putFiles(3)
            const app = openNeeds()
            tryVerify(() => row(app, 1).activeFocus)
            press(Qt.Key_Return)
            press(Qt.Key_Right)
            press(Qt.Key_Return)
            const sheet = child(app, "needsSheet")
            tryCompare(sheet, "opacity", 1)
            compare(child(sheet, "needsTitle").text, "Which system is it?")
            compare(child(sheet, "needsFile").text, "File 0001.bin")
            compare(child(sheet, "needsSub").text, "This file has no system yet. Pick the one it belongs to.")
            verify(child(sheet, "needsWarning").visible)
            compare(child(sheet, "needsWarning").text, "It can't be moved back to this list.", "no question says it")
            compare(hintTexts(app), "Select|Jump|Close")
            compare(focusedSystem(app), "Nintendo Entertainment System", "the first row")
            onSystem(app, "PlayStation")
            press(Qt.Key_Return)
            tryCompare(sheet, "shown", false)
            compare(setSpy.count, 1)
            tryCompare(app.page, "files", 2)
            verify(!child(app, "needsQuestion").shown)
            compare(line(app), "1 game added to PlayStation.")
            compare(child(app.page, "needsLine").color, Theme.text)
            compare(app.page.rows[1].id, ids[1])
            tryVerify(() => row(app, 1).activeFocus)
            compare(app.page.chosenCount, 0)
            hooks.setLanguage("tr")
            compare(line(app), "PlayStation: 1 oyun eklendi.")
        }

        // Two or more ask first, Cancel focused; B and Cancel go back to the picker on that system; Add files them. With none left
        // the page closes onto that system's tile. The picker opens on the system last chosen.
        function test_several_files_ask_first() {
            putFiles(3)
            const app = openNeeds()
            tryVerify(() => row(app, 1).activeFocus)
            press(Qt.Key_Up)
            press(Qt.Key_Return)
            press(Qt.Key_Right)
            press(Qt.Key_Return)
            const sheet = child(app, "needsSheet"), question = child(app, "needsQuestion")
            compare(child(sheet, "needsFile").text, "3 files")
            compare(child(sheet, "needsSub").text, "Pick the one these files all belong to.")
            verify(!child(sheet, "needsWarning").visible, "the question says it")
            onSystem(app, "Mega Drive")
            press(Qt.Key_Return)
            tryCompare(question, "shown", true)
            compare(question.titleItem.text, "Add 3 files to Mega Drive?")
            compare([question.safeButton.text, question.confirmButton.text], ["Cancel", "Add"])
            verify(question.safeButton.activeFocus)
            tryVerify(() => question.detailItem.visible)
            compare(question.detailItem.text, "They can't be moved back to this list.")
            verify(!child(sheet, "needsSheetPanel").visible, "in the picker's place")
            verify(question.z > sheet.z, "over the sheet's scrim")
            compare(hintTexts(app), "Select|Cancel")
            compare(setSpy.count, 0)
            press(Qt.Key_Escape)
            verify(!question.shown && sheet.shown)
            compare(focusedSystem(app), "Mega Drive")
            press(Qt.Key_Return)
            press(Qt.Key_Return)
            verify(!question.shown && sheet.shown, "Cancel does the same")
            press(Qt.Key_Escape)
            tryCompare(sheet, "shown", false)
            verify(child(app.page, "needsSystem").activeFocus, "B closes it onto the button")
            press(Qt.Key_Return)
            compare(focusedSystem(app), "Mega Drive", "the system last chosen")
            press(Qt.Key_Return)
            hooks.setLanguage("tr")
            compare(question.titleItem.text, "Mega Drive: 3 dosya eklensin\u00a0mi?")
            compare(question.detailItem.text, "Dosyalar bu listeye geri taşınamaz.")
            hooks.setLanguage("en")
            press(Qt.Key_Right)
            verify(question.confirmButton.activeFocus)
            press(Qt.Key_Return)
            tryVerify(() => app.stack.length === 1, 2000, "the page closed")
            compare(setSpy.count, 1)
            compare(setSpy.signalArguments[0][2], [])
            const grid = child(app, "systemsGrid")
            tryVerify(() => grid.activeFocus)
            tryVerify(() => grid.currentKey("systemId") === "megadrive", 2000, "on the tile of that system")
            tryCompare(child(app, "needsRow"), "visible", false)
            compare(grid.currentKey("systemId"), "megadrive", "also when its count moved it")
        }

        // With no game before, the first files that get a system bring the tiles: the focus lands on theirs.
        function test_the_first_games_land_on_their_tile() {
            putFiles(2, true)
            const app = openNeeds()
            tryVerify(() => row(app, 1).activeFocus)
            press(Qt.Key_Up)
            press(Qt.Key_Return)
            fileUnder(app, "PlayStation")
            tryVerify(() => app.stack.length === 1, 2000, "the page closed")
            const grid = child(app, "systemsGrid")
            tryVerify(() => grid.activeFocus && grid.currentKey("systemId") === "psx")
        }

        // All files means the ones beyond the first page too: 1203 files in three calls, one after another.
        function test_all_files_beyond_the_first_page() {
            const ids = putFiles(1203)
            const app = openNeeds()
            compare(entriesSpy.count, 3)
            tryVerify(() => row(app, 1).activeFocus)
            press(Qt.Key_Up)
            press(Qt.Key_Return)
            compare(child(app.page, "needsCount").text, "1,203 of 1,203 chosen")
            RomsManage.mockKeep([ids[1200]])
            fileUnder(app, "PlayStation")
            tryVerify(() => app.page.result !== null, 10000)
            compare(setSpy.count, 3)
            tryCompare(app.page, "files", 1)
            compare(line(app), "1,202 games added to PlayStation. 1 file was not added.")
        }

        // `busy` in the middle: the first 500 are filed, the rest stays chosen, the sentence says why, Choose a system has the focus.
        function test_busy_keeps_the_rest_chosen() {
            const ids = putFiles(700)
            const app = openNeeds()
            tryVerify(() => row(app, 1).activeFocus)
            press(Qt.Key_Up)
            press(Qt.Key_Return)
            RomsManage.mockHold("SetSystem", true)
            fileUnder(app, "PlayStation")
            RomsManage.mockFail("SetSystem", "busy")
            RomsManage.mockHold("SetSystem", false)
            tryVerify(() => app.page.result !== null, 5000)
            compare(line(app), "The game library is busy. Try again in a moment.")
            compare(child(app.page, "needsLine").color, Theme.errorText)
            tryCompare(app.page, "files", 200)
            compare(app.page.chosenCount, 200)
            verify(app.page.chosen[ids[500]] && app.page.chosen[ids[699]])
            verify(!child(app, "needsSheet").shown)
            tryVerify(() => child(app.page, "needsSystem").activeFocus)
            RomsManage.mockFail("SetSystem", "")
            press(Qt.Key_Return)
            compare(focusedSystem(app), "PlayStation", "the one just tried")
        }

        // A file that failed stays, chosen, with its reason, and has the way back to the picker; one that is gone leaves without a word.
        function test_failed_files_stay_and_gone_ones_leave() {
            const ids = putFiles(4)
            const app = openNeeds()
            tryVerify(() => row(app, 1).activeFocus)
            press(Qt.Key_Up)
            press(Qt.Key_Return)
            RomsManage.mockKeep([ids[2]])
            RomsManage.mockHold("SetSystem", true)
            fileUnder(app, "PlayStation")
            RomsManage.mockHold("SetSystem", false)
            tryVerify(() => app.page.result !== null)
            compare(line(app), "3 games added to PlayStation. 1 file was not added.")
            compare(child(app.page, "needsLine").color, Theme.errorText)
            tryCompare(app.page, "files", 1)
            compare(Object.keys(app.page.chosen), [ids[2]])
            compare(row(app, 1).detail, "Something went wrong. Try again.")
            compare(findChild(row(app, 1), "detail").color, Theme.errorText)
            tryVerify(() => child(app.page, "needsSystem").activeFocus)
            // The next answer says that it is gone.
            RomsManage.mockKeep([])
            press(Qt.Key_Return)
            onSystem(app, "Mega Drive")
            RomsManage.mockPut([{ id: idOf(90), system: "", title: "zz" }])
            tryCompare(app.page, "files", 2)
            RomsManage.setSystemFinished(12345, "ok", [])                 // an answer nobody asked for
            verify(child(app, "needsSheet").shown)
            RomsManage.mockHold("SetSystem", true)
            press(Qt.Key_Return)
            const call = app.page.filing.call
            RomsManage.setSystemFinished(call, "ok", [{ id: ids[2], reason: "not-found" }])
            tryVerify(() => app.page.rows.every(r => r.id !== ids[2]), 2000, "it left")
            compare(line(app), "Not every file here may be a game. Delete the ones you don't need.", "without a word")
            tryVerify(() => row(app, 1).activeFocus)
        }

        // RUY-2086: copies of games the system has stay, chosen, each naming the game; the focus is on Delete….
        function test_copies_stay_and_name_their_game() {
            const ids = putFiles(3)
            RomsManage.mockPut([{ id: beta, title: "Ironbark Knights: The Long Winter", members: [{ name: "x.md", size: 1, hashes: { sha1: String(0).padStart(40, "a") } }] },
                                { id: gamma, system: "megadrive", title: "Brass Harbor", members: [{ name: "y.md", size: 1, hashes: { sha1: String(1).padStart(40, "a") } }] }])
            const app = openNeeds()
            tryVerify(() => row(app, 1).activeFocus)
            press(Qt.Key_Up)
            press(Qt.Key_Return)
            fileUnder(app, "Mega Drive")
            tryVerify(() => app.page.result !== null)
            tryCompare(app.page, "files", 2)
            compare(line(app), "1 game added to Mega Drive. 2 files are copies of games you have.")
            compare(child(app.page, "needsLine").color, Theme.warningText)
            compare(row(app, 1).detail, "You already have this game: “Ironbark Knights: The Long Wi…”.")
            compare(row(app, 2).detail, "You already have this game: “Brass Harbor”.")
            compare(findChild(row(app, 1), "detail").color, Theme.warningText)
            verify(row(app, 1).current && row(app, 2).current, "still chosen")
            tryVerify(() => child(app.page, "needsDelete").activeFocus)
            hooks.setLanguage("tr")
            compare(row(app, 2).detail, "Bu oyun sizde zaten var: “Brass Harbor”.")
            compare(line(app), "Mega Drive: 1 oyun eklendi. 2 dosya, sizde olan oyunların kopyası.")
            hooks.setLanguage("en")
            verify(row(app, 1).current)
            // One of them left out: the other is tried again, alone, and its sentence is about one file.
            press(Qt.Key_Up)
            verify(row(app, 0).activeFocus, "the row it came from")
            press(Qt.Key_Down)
            press(Qt.Key_Return)
            fileUnder(app, "Mega Drive")
            tryVerify(() => app.page.result !== null && !child(app, "needsSheet").shown)
            compare(line(app), "This file is a copy of a game you have.")
            compare(row(app, 1).detail, "1 kB", "the last answer was not about it")
            // Another system takes it.
            RomsManage.mockKeep([ids[0]])
            press(Qt.Key_Up)
            press(Qt.Key_Up)
            press(Qt.Key_Return)
            verify(row(app, 0).current)
            fileUnder(app, "Mega Drive")
            tryVerify(() => app.page.result !== null && !child(app, "needsSheet").shown)
            tryVerify(() => child(app.page, "needsDelete").activeFocus)
        }

        // Failed files and copies together: Choose a system has the focus.
        function test_failed_and_copies_together() {
            const ids = putFiles(2)
            RomsManage.mockPut([{ id: beta, members: [{ name: "x.md", size: 1, hashes: { sha1: String(0).padStart(40, "a") } }] }])
            RomsManage.mockKeep([ids[1]])
            const app = openNeeds()
            tryVerify(() => row(app, 1).activeFocus)
            press(Qt.Key_Up)
            press(Qt.Key_Return)
            fileUnder(app, "Mega Drive")
            tryVerify(() => app.page.result !== null)
            compare(line(app), "1 file was not added. This file is a copy of a game you have.")
            tryVerify(() => child(app.page, "needsSystem").activeFocus)
        }

        // PlayStation for the chosen files, answered with `kept`: the mock keeps those files, but knows no reason except "failed".
        function answerKept(app, kept) {
            RomsManage.mockKeep(kept.map(k => k.id))
            RomsManage.mockHold("SetSystem", true)
            fileUnder(app, "PlayStation")
            RomsManage.setSystemFinished(app.page.filing.call, "ok", kept)
            RomsManage.mockHold("SetSystem", false)
            tryVerify(() => app.page.result !== null)
            tryCompare(child(app, "needsSheet"), "visible", false)
        }

        // One answer with every reason (RUY-2239): a file on a drive that is not there is no copy and did not fail. Each row says its
        // own, and the focus goes to Choose a system, also when nothing failed.
        function test_a_drive_that_is_away_is_no_copy() {
            const ids = putFiles(4)
            const app = openNeeds()
            tryVerify(() => row(app, 1).activeFocus)
            const answer = kept => {
                app.page.focusRow(0)
                if (app.page.chosenCount < app.page.files)
                    press(Qt.Key_Return)
                answerKept(app, kept)
            }
            answer([{ id: ids[0], reason: "failed" }, { id: ids[1], reason: "duplicate", twin: beta, twin_title: "Beta" }, { id: ids[2], reason: "unavailable" }])
            const r = app.page.result
            compare([r.filed, r.failed, r.away, r.copies], [1, 1, 1, 1])
            compare(app.page.lineParts, ["1 game added to PlayStation.", "1 file was not added.", "1 file is not on a connected drive.",
                                         "This file is a copy of a game you have."])
            compare(line(app), "1 file was not added. 1 file is not on a connected drive. This file is a copy of a game you have.", "the first sentence gives way")
            compare(child(app.page, "needsLine").color, Theme.errorText)
            const at = id => row(app, app.page.rows.findIndex(f => f.id === id))
            compare(at(ids[2]).detail, "Not on a connected drive.")
            compare(at(ids[2]).detailColor, Theme.warningText)
            compare(at(ids[1]).detail, "You already have this game: “Beta”.")
            compare(at(ids[0]).detailColor, Theme.errorText)
            tryVerify(() => child(app.page, "needsSystem").activeFocus)
            wait(150)                                      // the list was read again (EntriesChanged)
            compare([app.page.files, app.page.chosenCount], [3, 3], "the kept files stay, chosen")
            compare(at(ids[2]).detail, "Not on a connected drive.")

            answer([{ id: ids[0], reason: "unavailable" }, { id: ids[1], reason: "duplicate", twin: beta, twin_title: "Beta" }, { id: ids[2], reason: "unavailable" }])
            compare(line(app), "2 files are not on a connected drive. This file is a copy of a game you have.")
            compare(child(app.page, "needsLine").color, Theme.warningText)
            tryVerify(() => child(app.page, "needsSystem").activeFocus)
        }

        // A reason the page does not know is a file that was not added, never a copy.
        function test_a_reason_the_page_does_not_know_counts_as_failed() {
            const ids = putFiles(2)
            const app = openNeeds()
            tryVerify(() => row(app, 1).activeFocus)
            app.page.focusRow(0)
            press(Qt.Key_Return)
            answerKept(app, [{ id: ids[0], reason: "a-new-word" }])
            const r = app.page.result
            compare([r.failed, r.away, r.copies], [1, 0, 0])
            compare(app.page.lineParts[app.page.lineParts.length - 1], "1 file was not added.")
            const at = row(app, app.page.rows.findIndex(f => f.id === ids[0]))
            compare(at.detail, app.page.wentWrong)
            compare(at.detailColor, Theme.errorText)
            tryVerify(() => child(app.page, "needsSystem").activeFocus)
        }

        // While it works: the line in the sheet says so and A does nothing; B closes the picker, the page says it, and the answer
        // still comes there.
        function test_working_and_back() {
            putFiles(3)
            const app = openNeeds()
            tryVerify(() => row(app, 1).activeFocus)
            press(Qt.Key_Return)
            RomsManage.mockHold("SetSystem", true)
            fileUnder(app, "PlayStation")
            const sheet = child(app, "needsSheet")
            verify(child(sheet, "needsWorking").visible)
            tryVerify(() => focusedSystem(app) === "PlayStation", 2000, "the focus stays on its system when the groups change")
            wait(150)                                      // the service has filed it and said so (EntriesChanged): no answer yet
            compare([app.page.files, app.page.chosenCount], [3, 1], "the list waits for the answer")
            press(Qt.Key_Return)
            verify(!child(app, "needsQuestion").shown)
            press(Qt.Key_Escape)
            tryCompare(sheet, "shown", false)
            verify(app.pushed, "only the picker closed")
            compare(line(app), "Working…")
            verify(child(app.page, "needsSystem").activeFocus)
            press(Qt.Key_Return)
            verify(sheet.shown)
            tryVerify(() => child(sheet, "needsWorking").visible, 2000, "it opens on the same call")
            press(Qt.Key_Escape)
            press(Qt.Key_Left)
            press(Qt.Key_Return)
            compare(deleteSpy.count, 0, "Delete… waits")
            compare(RomsManage.mockOpenRequest(), "")
            RomsManage.mockHold("SetSystem", false)
            tryCompare(app.page, "files", 2)
            compare(line(app), "1 game added to PlayStation.")
            tryVerify(() => row(app, 1).activeFocus)
            compare(setSpy.count, 1)
        }

        // The player who is on the tab pill when the answer comes stays there.
        function test_an_answer_does_not_take_the_focus_from_the_tabs() {
            putFiles(3)
            const app = openNeeds()
            tryVerify(() => row(app, 1).activeFocus)
            press(Qt.Key_Return)
            RomsManage.mockHold("SetSystem", true)
            fileUnder(app, "PlayStation")
            press(Qt.Key_Escape)
            child(app, "tabBar").forceActiveFocus()
            RomsManage.mockHold("SetSystem", false)
            tryCompare(app.page, "files", 2)
            wait(50)
            verify(child(app, "tabBar").activeFocus)
        }

        // The same when it took the last file: the page closes and the pill keeps the focus. Nor does the tab take it.
        function test_the_last_answer_leaves_the_focus_on_the_tabs() {
            putFiles(2)
            const app = openNeeds()
            tryVerify(() => row(app, 1).activeFocus)
            press(Qt.Key_Up)
            press(Qt.Key_Return)
            RomsManage.mockHold("SetSystem", true)
            fileUnder(app, "PlayStation")
            press(Qt.Key_Escape)
            child(app, "tabBar").forceActiveFocus()
            RomsManage.mockHold("SetSystem", false)
            tryVerify(() => app.stack.length === 1, 2000, "the page closed")
            wait(150)
            verify(child(app, "tabBar").activeFocus)
            press(Qt.Key_Down)
            const grid = child(app, "systemsGrid")
            verify(grid.activeFocus)
            compare(grid.currentKey("systemId"), "psx", "the cursor waits on that system's tile")
        }

        // A while it works chooses nothing, on a row either.
        function test_no_choosing_while_it_works() {
            putFiles(3)
            const app = openNeeds()
            tryVerify(() => row(app, 1).activeFocus)
            press(Qt.Key_Return)
            RomsManage.mockHold("SetSystem", true)
            fileUnder(app, "PlayStation")
            press(Qt.Key_Escape)
            app.page.focusRow(2)
            press(Qt.Key_Return)
            compare(app.page.chosenCount, 1)
            verify(!row(app, 2).current)
            compare(hintTexts(app), "Jump|Back", "no Choose")
            RomsManage.mockHold("SetSystem", false)
            tryCompare(app.page, "files", 2)
        }

        // The chosen files go by something else while the picker or its question is up: with some left both speak of those, with
        // none both close, no call is made and the focus is on a row.
        function test_the_choice_goes_under_the_picker_data() {
            return [{ tag: "the picker", question: false, all: false }, { tag: "the question", question: true, all: false },
                    { tag: "the picker, no file left", question: false, all: true }, { tag: "the question, no file left", question: true, all: true }]
        }
        function test_the_choice_goes_under_the_picker(data) {
            const ids = putFiles(data.all ? 2 : 3)
            const app = openNeeds()
            const sheet = child(app, "needsSheet"), question = child(app, "needsQuestion")
            tryVerify(() => row(app, 1).activeFocus)
            press(Qt.Key_Return)
            press(Qt.Key_Down)
            press(Qt.Key_Return)
            press(Qt.Key_Right)
            press(Qt.Key_Return)
            tryCompare(sheet, "opacity", 1)
            if (data.question) {
                press(Qt.Key_Return)
                tryCompare(question, "shown", true)
            }
            RomsManage.mockRemove([ids[0]])
            tryCompare(app.page, "chosenCount", 1)
            verify(sheet.shown)
            compare(question.shown, data.question)
            compare(child(sheet, "needsFile").text, "File 0002.bin")
            compare(question.detailItem.text, "It can't be moved back to this list.")
            RomsManage.mockRemove([ids[1]])
            tryCompare(app.page, "chosenCount", 0)
            tryVerify(() => !sheet.shown && !question.shown)
            if (data.all)
                tryVerify(() => child(app, "tabBar").activeFocus)
            else
                tryVerify(() => row(app, 1).activeFocus)
            wait(50)
            compare(setSpy.count, 0)
            compare(app.page.result, null)
        }

        // Leaving with files chosen by hand asks first (RomLeaveCard, as in "Choose what moves").
        function test_leaving_with_files_chosen_asks_first() {
            putFiles(3)
            const app = openNeeds()
            tryVerify(() => row(app, 1).activeFocus)
            press(Qt.Key_Return)
            press(Qt.Key_Escape)
            const card = findChild(app, "needsLeave")
            tryCompare(card, "shown", true)
            compare([card.detail, hintTexts(app)], ["1 file chosen. If you leave, this choice is lost.", "Select|Keep choosing"])
            verify(card.safeButton.activeFocus)
            press(Qt.Key_Return)
            tryCompare(card, "shown", false)
            compare([app.pushed, app.page.chosenCount], [true, 1])
            tryVerify(() => row(app, 1).activeFocus)
            press(Qt.Key_Escape)
            press(Qt.Key_Right)
            press(Qt.Key_Return)
            tryVerify(() => !app.pushed, 1000, "Leave")
        }
        function test_leaving_with_all_files_chosen_asks_nothing() {
            putFiles(3)
            const app = openNeeds()
            tryVerify(() => row(app, 1).activeFocus)
            press(Qt.Key_Up)
            press(Qt.Key_Return)
            compare(app.page.chosenCount, 3)
            press(Qt.Key_Escape)
            tryVerify(() => !app.pushed, 1000, "left at once")
        }
        // Every file, one by one, is work done by hand: it asks.
        function test_leaving_with_every_file_chosen_one_by_one_asks() {
            putFiles(2)
            const app = openNeeds()
            tryVerify(() => row(app, 1).activeFocus)
            press(Qt.Key_Return)
            press(Qt.Key_Down)
            press(Qt.Key_Return)
            compare(app.page.chosenCount, 2)
            press(Qt.Key_Escape)
            tryCompare(findChild(app, "needsLeave"), "shown", true)
            compare(findChild(app, "needsLeave").detail, "2 files chosen. If you leave, this choice is lost.")
        }

        // Not an admin: known from the refusal; the rows are facts, the buttons dimmed, the line says why, from the start next time.
        function test_a_non_admin() {
            putFiles(3)
            RomsManage.mockRole("standard")
            const app = openNeeds()
            tryVerify(() => row(app, 1).activeFocus)
            press(Qt.Key_Return)
            fileUnder(app, "PlayStation")
            tryVerify(() => app.page.settings.notAdmin)
            const words = "Only an admin can choose a system or delete files."
            compare(line(app), words)
            compare(child(app.page, "needsLine").color, Theme.text)
            tryVerify(() => row(app, 1).activeFocus)
            verify(child(app.page, "needsSystem").dimmed && child(app.page, "needsDelete").dimmed)
            compare(hintTexts(app), "Jump|Back")
            press(Qt.Key_Escape)
            press(Qt.Key_Return)
            tryVerify(() => app.page.rows.length > 0 && row(app, 1).activeFocus)
            compare(line(app), words)
            press(Qt.Key_Return)
            compare(app.page.chosenCount, 0, "A does nothing")
            verify(!row(app, 1).flat, "the row keeps its look")
            hooks.setLanguage("tr")
            compare(line(app), "Sistem seçmeyi ya da dosya silmeyi yalnızca bir yönetici yapabilir.")
        }

        // ---- Delete… ----

        // The shell's card for exactly the chosen files; no keeps them and Delete… has the focus; yes takes them, and with none left
        // the page closes on the first tile.
        function test_delete_goes_through_the_shells_card() {
            const ids = putFiles(3)
            const app = openNeeds()
            const del = child(app.page, "needsDelete")
            tryVerify(() => row(app, 1).activeFocus)
            press(Qt.Key_Return)
            press(Qt.Key_Down)
            press(Qt.Key_Return)
            press(Qt.Key_Right)
            press(Qt.Key_Left)
            press(Qt.Key_Return)
            tryVerify(() => RomsManage.mockOpenRequest() !== "")
            compare(RomsManage.mockOpenAction().ids, [ids[0], ids[1]])
            press(Qt.Key_Return)
            RomsManage.mockAnswer("cancelled")
            tryVerify(() => !app.page.removal.open)
            compare([app.page.chosenCount, line(app)], [2, "Not every file here may be a game. Delete the ones you don't need."])
            verify(del.activeFocus)
            RomsManage.mockFail("Delete", "busy")
            press(Qt.Key_Return)
            tryVerify(() => line(app) === "The game library is busy. Try again in a moment.")
            verify(del.activeFocus)
            // Taken by the door and then refused: a job runs.
            RomsManage.mockFail("Delete", "")
            press(Qt.Key_Return)
            tryVerify(() => RomsManage.mockOpenRequest() !== "")
            RomsManage.mockAnswer("busy")
            tryVerify(() => line(app) === "The game library is busy with another job. Try again when it is done.")
            press(Qt.Key_Return)
            tryVerify(() => RomsManage.mockOpenRequest() !== "")
            RomsManage.mockAnswer("ok")
            tryCompare(app.page, "files", 1)
            tryVerify(() => row(app, 1).activeFocus)
            compare(line(app), "2 files deleted.")
            compare(child(app.page, "needsLine").color, Theme.text)
            hooks.setLanguage("tr")
            compare(line(app), "2 dosya silindi.")
            hooks.setLanguage("en")
            press(Qt.Key_Return)
            press(Qt.Key_Right)
            press(Qt.Key_Left)
            press(Qt.Key_Return)
            tryVerify(() => RomsManage.mockOpenRequest() !== "")
            RomsManage.mockAnswer("ok")
            tryVerify(() => app.stack.length === 1, 2000, "the page closed")
            const grid = child(app, "systemsGrid")
            tryVerify(() => grid.activeFocus)
            compare(grid.currentIndex, 0, "the first tile")
        }

        // Some files were filed first, then the last ones are deleted: the first tile, not the system's.
        function test_a_delete_forgets_where_files_were_filed() {
            putFiles(2)
            const app = openNeeds()
            tryVerify(() => row(app, 1).activeFocus)
            press(Qt.Key_Return)
            fileUnder(app, "PlayStation")
            tryCompare(app.page, "files", 1)
            tryVerify(() => row(app, 1).activeFocus)
            press(Qt.Key_Return)
            press(Qt.Key_Right)
            press(Qt.Key_Left)
            press(Qt.Key_Return)
            tryVerify(() => RomsManage.mockOpenRequest() !== "")
            RomsManage.mockAnswer("ok")
            tryVerify(() => app.stack.length === 1, 2000, "the page closed")
            const grid = child(app, "systemsGrid")
            tryVerify(() => grid.activeFocus)
            compare(grid.currentIndex, 0)
            verify(grid.currentKey("systemId") !== "psx")
        }

        // More than 500: one card for each 500; no to the second keeps the rest chosen.
        function test_delete_in_requests_of_500() {
            putFiles(700)
            const app = openNeeds()
            tryVerify(() => row(app, 1).activeFocus)
            press(Qt.Key_Up)
            press(Qt.Key_Return)
            press(Qt.Key_Right)
            press(Qt.Key_Left)
            press(Qt.Key_Return)
            tryVerify(() => RomsManage.mockOpenRequest() !== "")
            compare(RomsManage.mockOpenAction().ids.length, 500)
            const first = RomsManage.mockOpenRequest()
            RomsManage.mockAnswer("ok")
            tryVerify(() => RomsManage.mockOpenRequest() !== "" && RomsManage.mockOpenRequest() !== first)
            compare(RomsManage.mockOpenAction().ids.length, 200)
            RomsManage.mockAnswer("cancelled")
            tryVerify(() => !app.page.removal.open)
            compare([app.page.files, app.page.chosenCount], [200, 200])
            compare(line(app), "500 files deleted.", "what the first card took")
            verify(child(app.page, "needsDelete").activeFocus)
        }

        // ---- the page's states ----

        function test_loading_error_and_empty() {
            putFiles(2)
            const app = makeApp()
            RomsManage.mockHold("ListEntries", true)
            tryCompare(child(app, "needsRow"), "visible", true)
            child(app, "needsRow").forceActiveFocus()
            press(Qt.Key_Return)
            tryCompare(app, "pushed", true)
            compare([app.page.condition, app.page.rows.length], ["ready", 0])
            verify(!child(app.page, "needsFooter").visible && !child(app.page, "needsLine").visible, "nothing below the title")
            compare(hintTexts(app), "Back|Tabs")
            tryVerify(() => child(app, "tabBar").activeFocus, 2000, "the tab pill has the focus meanwhile")
            press(Qt.Key_Escape)
            verify(child(app, "needsRow").activeFocus, "B goes back")
            press(Qt.Key_Return)
            tryVerify(() => app.pushed && child(app, "tabBar").activeFocus)
            RomsManage.mockHold("ListEntries", false)
            tryVerify(() => app.page.rows.length === 2 + 1, 2000)
            tryVerify(() => row(app, 1).activeFocus, 2000, "the first file takes it when they come")
            press(Qt.Key_Escape)
            RomsManage.mockPut([{ id: idOf(50), system: "" }])
            RomsManage.mockFail("ListEntries", "failed")
            press(Qt.Key_Return)
            tryCompare(app.page, "condition", "failed")
            compare(child(app.page, "stateSentence").text, "ROM Manager can't load these files.")
            compare(child(app.page, "stateDetail").text, "Details: failed")
            tryVerify(() => child(app.page, "stateButton").activeFocus)
            RomsManage.mockFail("ListEntries", "")
            press(Qt.Key_Return)
            tryCompare(app.page, "condition", "ready")
            tryVerify(() => row(app, 1).activeFocus, 2000, "the first file has the focus")
            RomsManage.mockRemove([idOf(0), idOf(1), idOf(50)])
            tryCompare(app.page, "condition", "empty")
            verify(app.pushed, "the page stays: the last file went by something else")
            compare(child(app.page, "stateSentence").text, "No files need a system.")
            compare(child(app.page, "stateIcon").name, "check_circle")
            verify(!child(app.page, "stateButton").visible)
            tryVerify(() => child(app, "tabBar").activeFocus)
            compare(hintTexts(app), "Back|Tabs")
            hooks.setLanguage("tr")
            compare(child(app.page, "stateSentence").text, "Sistem gereken dosya yok.")
            press(Qt.Key_Escape)
            tryVerify(() => app.stack.length === 1, 2000, "the page closed")
        }

        // A player who left the pill and came back to it while the page was loading is there by choice: the files do not take it.
        function test_files_that_come_leave_the_player_on_the_tabs() {
            putFiles(2)
            const app = makeApp()
            RomsManage.mockHold("ListEntries", true)
            tryCompare(child(app, "needsRow"), "visible", true)
            child(app, "needsRow").forceActiveFocus()
            press(Qt.Key_Return)
            tryVerify(() => app.pushed && child(app, "tabBar").activeFocus)
            app.page.forceActiveFocus()
            child(app, "tabBar").forceActiveFocus()
            RomsManage.mockHold("ListEntries", false)
            tryVerify(() => app.page.rows.length === 2 + 1, 2000)
            wait(50)
            verify(child(app, "tabBar").activeFocus)
        }

        // ---- room ----

        // Where things stand at every size: the list, the footer and its line above the hint bar, nothing under anything.
        function test_geometry_data() {
            return [{ tag: "1080p", w: 1920, h: 1080, scale: 1, rows: 4 }, { tag: "720p", w: 1280, h: 720, scale: 1, rows: 4 },
                    { tag: "150 %", w: 1920, h: 1080, scale: 1.5, rows: 1 }, { tag: "200 %", w: 1920, h: 1080, scale: 2, rows: 1 },
                    { tag: "720p 200 %", w: 1280, h: 720, scale: 2, rows: 1 }]
        }
        function test_geometry(data) {
            hooks.setUiScale(data.scale)
            putFiles(22)
            const app = openNeeds(data.w, data.h)
            const u = app.u, page = app.page
            const list = child(page, "needsList"), footer = child(page, "needsFooter"), line = child(page, "needsLine")
            const count = child(page, "needsCount"), del = child(page, "needsDelete"), sys = child(page, "needsSystem")
            const at = item => item.mapToItem(app, 0, 0)
            // Where only one row fits, All files first: the way to do them all at once is seen.
            const from = data.scale === 2 ? 0 : 1
            tryVerify(() => row(app, from).activeFocus)
            compare(list.fullRows, data.rows)
            const tabs = child(app, "tabBar")
            verify(at(list).y >= tabs.y + tabs.height + Theme.spaceS * u - 0.5, "under the tab bar")
            compare(page.headOpacity, data.scale === 2 ? 0 : 1, "the title gives way only without room")
            fuzzyCompare(at(footer).y, at(list).y + list.height + Theme.spaceS * u, 0.5)
            verify(at(line).y + line.height <= child(app, "hintBar").y + 0.5, "the line ends over the hint bar")
            compare(child(app, "hintShade").opacity, 0, "and no shade dims it")
            for (const language of ["en", "tr"]) {
                hooks.setLanguage(language)
                verify(!count.truncated, count.text)
                verify(count.x + count.width <= del.x, "the count ends before the buttons")
                verify(del.x + del.width < sys.x && sys.x + sys.width <= footer.width + 0.5)
                if (!footer.little)
                    verify(del.width >= 300 * u && sys.width >= 300 * u, "the buttons at their floor")
            }
            verify(!line.truncated, line.text)
            hooks.setLanguage("en")
            verify(!line.truncated, line.text)
            // The numbers alone where "Chosen: 0 / 22" has no room beside the two buttons.
            compare(count.text, data.scale !== 2 ? "None chosen" : footer.tight >= count.implicitWidth * 2.3 ? "Chosen: 0 / 22" : "0 / 22")
            // The picker over it.
            press(Qt.Key_Up, from)
            press(Qt.Key_Return)
            verify(!count.truncated, count.text)
            press(Qt.Key_Right)
            press(Qt.Key_Return)
            tryCompare(child(app, "needsSheet"), "opacity", 1)
            const sheet = child(app, "needsSheet"), panel = child(sheet, "needsSheetPanel"), systems = child(sheet, "needsSystems")
            verify(panel.y + panel.height <= child(app, "hintBar").y, "the sheet ends over the hint bar")
            verify(panel.x >= app.marginX - 0.5 && panel.x + panel.width <= app.width - app.marginX + 0.5)
            verify(panel.y >= app.marginY - 0.5)
            compare(sheet.little, data.scale > 1)
            compare(systems.wholeRows, data.scale === 1 ? 4 : data.scale === 1.5 ? 2 : 1)
            compare(child(sheet, "needsSub").visible, data.scale === 1)
            RomsManage.mockHold("SetSystem", true)
            press(Qt.Key_Return)
            const question = child(app, "needsQuestion")
            verify(question.panel.height <= app.height && question.panel.width <= app.width)
            press(Qt.Key_Right)
            press(Qt.Key_Return)
            verify(child(sheet, "needsWorking").visible)
            compare(child(sheet, "needsFile").visible, data.scale === 1, "Working… takes the file's place in little room")
        }

        // One file: that it can't come back is said at every size, with a whole row of the list and its peek under it.
        function test_one_file_is_warned_at_every_size_data() {
            return [{ tag: "1080p", w: 1920, h: 1080, scale: 1 }, { tag: "720p", w: 1280, h: 720, scale: 1 },
                    { tag: "150 %", w: 1920, h: 1080, scale: 1.5 }, { tag: "200 %", w: 1920, h: 1080, scale: 2 },
                    { tag: "720p 200 %", w: 1280, h: 720, scale: 2 }]
        }
        function test_one_file_is_warned_at_every_size(data) {
            hooks.setUiScale(data.scale)
            putFiles(1)
            const app = openNeeds(data.w, data.h)
            tryVerify(() => child(app.page, "needsList").activeFocus)
            app.page.focusRow(1)
            press(Qt.Key_Return)
            press(Qt.Key_Right)
            press(Qt.Key_Return)
            const sheet = child(app, "needsSheet"), panel = child(sheet, "needsSheetPanel"), systems = child(sheet, "needsSystems")
            const warning = child(sheet, "needsWarning")
            tryCompare(sheet, "opacity", 1)
            compare(sheet.little, data.scale > 1)
            for (const language of ["en", "tr"]) {
                hooks.setLanguage(language)
                verify(warning.visible && warning.lineCount === 1)
                compare(child(sheet, "needsSub").visible, data.scale === 1)
                verify(warning.mapToItem(app, 0, warning.height).y <= systems.mapToItem(app, 0, 0).y)
                verify(systems.mapToItem(app, 0, systems.height).y <= panel.y + panel.height - sheet.pad + 0.5, "the list ends in the sheet")
                verify(systems.height <= sheet.room + 0.5, "a whole row and its peek fit")
                verify(panel.y + panel.height <= child(app, "hintBar").y, "the sheet ends over the hint bar")
            }
        }

        // Without the room for the whole line, its last sentence stays whole.
        function test_the_line_drops_its_first_sentence() {
            putFiles(3)
            const app = openNeeds(1280, 720)
            const line = child(app.page, "needsLine")
            app.page.result = { filed: 17, failed: 0, copies: 3, name: "PlayStation", refusal: "" }
            compare(line.text, "17 games added to PlayStation. 3 files are copies of games you have.")
            app.page.result = { filed: 17, failed: 0, copies: 3, name: "Super Nintendo Entertainment System and a very long name after it that goes on", refusal: "" }
            compare(line.text, "3 files are copies of games you have.")
            verify(!line.truncated)
        }

        // ---- the picker's list ----

        function systemsOf(names) {
            return names.map(n => ({ id: n.toLowerCase().replace(/[^a-z0-9]/g, ""), name: n }))
        }

        // LB and RB: by group, then by initial, the digits one group; at the ends nothing.
        function test_jump() {
            const all = systemsOf(["3DO", "64DD", "Amiga", "Arcade", "Mega Drive", "MSX", "PC Engine", "PlayStation"])
            const list = createTemporaryObject(listComponent, host, { all: all, held: [all[7], all[4]] })
            list.openAt("")
            const names = () => list.rows[list.currentIndex].name + " " + list.currentIndex
            const walk = key => { press(key); return names() }
            compare(names(), "PlayStation 0")
            press(Qt.Key_Down)
            compare(["3DO 2", "Amiga 4", "Mega Drive 6", "PC Engine 8", "PC Engine 8"].map(() => walk(Qt.Key_PageDown)),
                    ["3DO 2", "Amiga 4", "Mega Drive 6", "PC Engine 8", "PC Engine 8"])
            press(Qt.Key_Down)
            compare([0, 1, 2, 3, 4].map(() => walk(Qt.Key_PageUp)), ["Mega Drive 6", "Amiga 4", "3DO 2", "PlayStation 0", "PlayStation 0"])
            press(Qt.Key_Down)
            compare(walk(Qt.Key_PageUp), "PlayStation 0", "from inside the first group to its first row")
            verify(child(list, "systemRow_0").activeFocus)
            verify(child(list, "systemGroup_0").visible)
            compare([child(list, "systemGroup_0").text, child(list, "systemGroup_2").text], ["On this console", "All systems"])
            hooks.setLanguage("tr")
            compare([child(list, "systemGroup_0").text, child(list, "systemGroup_2").text], ["Bu konsolda", "Tüm sistemler"])
        }

        // The list on `held` and `all`, open on `id` in the group `group`, with a spy on what A picks.
        function openList(held, all, id, group) {
            const list = createTemporaryObject(listComponent, host, { held: held, all: all })
            list.openAt(id)
            list.focusRow(list.rows.findIndex((r, i) => r.id === id && (group === "held" ? i < held.length : i >= held.length)))
            return { list: list, picked: createTemporaryObject(spyComponent, host, { target: list, signalName: "picked" }) }
        }

        // What the list says is selected, what has the focus, and what A picks, all in this turn.
        function selection(open) {
            const list = open.list
            const at = list.currentIndex
            verify(child(list, "systemRow_" + at).activeFocus, "the row at " + at + " has the focus")
            const before = open.picked.count
            press(Qt.Key_Return)
            return [list.rows[at].id, child(list, "systemRow_" + at).label, open.picked.count > before ? open.picked.signalArguments[before][0] : ""]
        }

        function test_the_selection_stays_on_its_system_data() {
            return [
                { tag: "another order", group: "held", id: "playstation", held: ["PlayStation", "NES", "Mega Drive"], at: 0 },
                { tag: "a new row before it", group: "held", id: "playstation", held: ["Amiga", "NES", "Mega Drive", "PlayStation"], at: 3 },
                { tag: "a new row before the second group", group: "all", id: "msx", held: ["MSX", "NES", "Mega Drive", "PlayStation"], at: 7 },
                { tag: "it left the first group", group: "held", id: "playstation", held: ["NES", "Mega Drive"], at: 7 },
                { tag: "the first group is gone", group: "held", id: "megadrive", held: [], at: 2 },
            ]
        }

        // RUY-2463: the systems change under the open list (files were filed). The selection, the focus and what A picks are the
        // same system before anything else can happen, and stay it.
        function test_the_selection_stays_on_its_system(data) {
            const all = systemsOf(["3DO", "Amiga", "Mega Drive", "MSX", "NES", "PlayStation"])
            const open = openList(systemsOf(["NES", "Mega Drive", "PlayStation"]), all, data.id, data.group)
            const name = all.find(s => s.id === data.id).name
            open.list.held = systemsOf(data.held)
            compare(open.list.currentIndex, data.at)
            compare(selection(open), [data.id, name, data.id], "at once")
            wait(50)
            compare(open.list.currentIndex, data.at)
            compare(selection(open), [data.id, name, data.id], "and later")
        }

        // A list without the focus (its question is over it) keeps its system too.
        function test_the_selection_stays_without_the_focus() {
            const open = openList(systemsOf(["NES", "PlayStation"]), systemsOf(["NES", "PlayStation"]), "playstation", "held")
            host.forceActiveFocus()
            verify(!open.list.activeFocus)
            open.list.held = systemsOf(["PlayStation", "NES"])
            compare(open.list.currentIndex, 0)
            verify(!open.list.activeFocus, "it takes no focus")
        }

        // A system that left the list: the first row, and an A meant for the old one picks nothing.
        function test_a_system_that_left_is_not_picked_for() {
            const open = openList([], systemsOf(["Amiga", "MSX", "NES"]), "msx", "all")
            open.list.all = systemsOf(["Amiga", "NES"])
            compare(open.list.currentIndex, 0)
            open.list.all = systemsOf(["Amiga", "NES", "PlayStation"])
            compare(selection(open), ["amiga", "Amiga", ""], "not chosen by the player")
            compare(selection(open), ["amiga", "Amiga", "amiga"], "the next A is for this row")
            open.list.all = systemsOf(["NES", "PlayStation"])
            press(Qt.Key_Down)
            compare(selection(open), ["playstation", "PlayStation", "playstation"], "the player moved")
        }

        // Emptied (the library could not be read) and filled again; and opened before the systems are known.
        function test_the_selection_outlives_an_empty_list() {
            const all = systemsOf(["Amiga", "MSX", "NES"])
            const open = openList([], all, "msx", "all")
            open.list.all = []
            press(Qt.Key_Return)
            compare(open.picked.count, 0)
            open.list.all = all
            compare(selection(open), ["msx", "MSX", "msx"])
            open.list.all = []
            open.list.openAt("nes")
            open.list.all = all
            compare(selection(open), ["nes", "NES", "nes"])
        }

        // A row that comes or goes above does not scroll the selected one away: it stays where it is on the screen.
        function test_a_new_row_above_moves_nothing() {
            const all = Array.from({ length: 40 }, (_, i) => ({ id: "s" + i, name: "S " + i }))
            const open = openList([all[3]], all, "s20", "all")
            press(Qt.Key_Down)
            const y = () => child(open.list, "systemList").currentItem.mapToItem(open.list, 0, 0).y
            const before = y()
            open.list.held = [all[3], all[21]]
            compare(selection(open), ["s21", "S 21", "s21"])
            compare(y(), before)
            open.list.held = [all[21]]
            compare(selection(open), ["s21", "S 21", "s21"])
            compare(y(), before)
        }

        // The first row of the next group peeks with its label: the label alone would look like an empty group.
        function test_the_peek_shows_a_row_under_its_label() {
            const all = systemsOf(["3DO", "Amiga", "Mega Drive", "NES", "PlayStation"])
            const list = createTemporaryObject(listComponent, host, { all: all, held: [all[4], all[2], all[3]] })
            list.openAt("")
            compare(list.peekIndex, 3)
            const row = child(list, "systemRow_3")
            verify(child(list, "systemList").height >= row.mapToItem(list, 0, 0).y + 48 - 0.5, "48 u of the row")
        }

        function standsWhole(list, view) {
            const item = view.currentItem
            const y = item.mapToItem(list, 0, 0).y
            return item.activeFocus && y >= -0.5 && y + item.height <= view.height + 0.5
        }

        // With no games there is one group; the list opens on the system asked for, in the first group when it is there, and the
        // focused row always stands whole, with a peek of the next one.
        function test_the_list_opens_on_a_system_and_shows_it_whole() {
            const all = Array.from({ length: 60 }, (_, i) => ({ id: "s" + i, name: String.fromCharCode(65 + Math.floor(i / 3)) + " " + i }))
            const list = createTemporaryObject(listComponent, host, { all: all })
            list.openAt("s30")
            compare([list.currentIndex, list.rows.filter(r => r.head !== "").length], [30, 1])
            compare(list.height, list.wanted)
            const view = child(list, "systemList")
            const whole = () => standsWhole(list, view)
            for (const at of [0, 1, 4, 30, 57, 58, 59]) {
                list.openAt("s" + at)
                verify(whole(), "s" + at + " opened")
            }
            compare(list.peekIndex, -1, "the last rows fill the list")
            list.openAt("s0")
            for (let i = 0; i < 24; ++i) {
                press(Qt.Key_PageDown)
                verify(whole(), "jump " + i)
            }
            for (let i = 0; i < 59; ++i) {
                press(Qt.Key_Up)
                verify(whole(), "up " + i)
            }
            list.held = [all[30], all[2]]
            list.openAt("s30")
            compare(list.currentIndex, 0, "in the first group when it is there")
            list.openAt("gone")
            compare(list.currentIndex, 0)
            tryCompare(child(list, "systemRow_" + list.peekIndex), "opacity", Theme.peekOpacity)
        }

        // LB and RB belong to the picker while it is up: the tab does not change.
        function test_the_picker_keeps_the_tab_keys() {
            putFiles(1)
            const app = openNeeds()
            tryVerify(() => row(app, 1).activeFocus)
            press(Qt.Key_Return)
            press(Qt.Key_Right)
            press(Qt.Key_Return)
            press(Qt.Key_PageDown)
            compare(child(app, "needsSystems").currentIndex, 3, "the first of All systems")
            compare(child(app, "tabBar").currentIndex, 0)
            press(Qt.Key_Tab)
            verify(child(app, "needsSheet").activeFocus)
        }

        // ---- the shots -------------------------------------------------------------------------------

        readonly property var shotNames: ["Brass Harbor.iso", "Coastal Kingdoms.iso", "Dune Racers.bin", "Ember Vale (Europe) (En,Fr,De,Es,It) (Rev 2) - The Long Winter of the Northern Marches.iso",
            "Foxglove.iso", "Glass Orchard.bin", "Hollow Sun.iso", "Ironbark Knights.iso", "Juniper Lane.bin", "Kestrel.iso", "Last Lamp.iso",
            "Moonlit Court.bin", "Night Garden.iso", "Opal Coast.iso", "Paper Moon.bin", "Quiet Harbour.iso", "Rustbelt.iso", "Stone Ferry.bin",
            "Tin Parade.iso", "Umbra.iso", "Velvet Signal.bin", "Winter Copper.iso"]

        // `n` of them, and the systems of a player's console: three with games among a long table.
        function seedShot(n, alone) {
            putFiles(0, alone)
            const names = ["3DO", "Atari 2600", "Dreamcast", "Game Boy", "Mega Drive", "Neo Geo", "Nintendo 64", "PC Engine", "PlayStation",
                           "PlayStation 2", "PlayStation Portable", "Saturn", "Super Nintendo", "Virtual Boy"]
            RomsManage.mockSetSystems(names.map(name => ({ id: name === "PlayStation" ? "psx" : name === "Mega Drive" ? "megadrive" : name.toLowerCase().replace(/ /g, ""), name: name }))
                                           .concat([{ id: "nes", name: "Nintendo Entertainment System" }]))
            RomsManage.mockPut(shotNames.slice(0, n).map((name, i) => ({
                id: idOf(i), system: "", title: name.replace(/\.[a-z]+$/, ""), available: true, discs: i === 1 && n > 2 ? 2 : 1,
                members: [{ name: name, size: (80 + (i * 137) % 620) * 1e6, hashes: { sha1: String(i).padStart(40, "a") } }]
            })))
        }

        // The first `n` files chosen (all of them: "All files"), the focus on the last one.
        function choose(app, n, all) {
            if (all) {
                app.page.focusRow(0)
                press(Qt.Key_Return)
                return
            }
            app.page.focusRow(1)
            for (let i = 0; i < n; ++i) {
                if (i > 0)
                    press(Qt.Key_Down)
                press(Qt.Key_Return)
            }
        }

        function shotPicker(app) {
            press(Qt.Key_Right)
            press(Qt.Key_Return)
            tryCompare(child(app, "needsSheet"), "opacity", 1)
        }

        // The answer is in: `kept` and `twins` name the files it kept.
        function shotAnswered(app, all) {
            choose(app, 3, all)
            fileUnder(app, "PlayStation")
            tryVerify(() => app.page.result !== null)
            tryCompare(child(app, "needsSheet"), "visible", false)
        }

        function twins(at) {
            RomsManage.mockPut(at.map((n, i) => ({ id: idOf(800 + i), system: "psx", title: ["Ironbark Knights: The Long Winter", "Brass Harbor"][i],
                members: [{ name: "x.iso", size: 1, hashes: { sha1: String(n).padStart(40, "a") } }] })))
        }

        // Each: `n` files, `prepare` before the app, `finish` on the page (`tab`: on the Systems tab).
        function shotSetups() {
            const small = ["1080", "720", "ui150-1080", "ui200-1080"]
            return [
                { name: "row", n: 22, tab: true, sizes: small, finish: app => child(app, "needsRow").forceActiveFocus() },
                { name: "row-rest", n: 1, tab: true },
                { name: "row-only", n: 3, alone: true, tab: true, sizes: small, finish: app => tryVerify(() => child(app, "needsRow").activeFocus) },
                { name: "row-only-button", n: 3, alone: true, tab: true, sizes: small, finish: app => {
                      tryVerify(() => child(app, "needsRow").activeFocus); press(Qt.Key_Down); tryVerify(() => child(app, "stateButton").activeFocus)
                      tryVerify(() => app.page.lift === app.page.liftTo, 2000, "the panel has scrolled") } },
                { name: "list", n: 22, sizes: small },
                { name: "one", n: 1 },
                { name: "chosen", n: 22, sizes: small, finish: app => choose(app, 3) },
                { name: "all", n: 22, finish: app => choose(app, 22, true) },
                { name: "button", n: 22, sizes: small, finish: app => { choose(app, 3); press(Qt.Key_Right) } },
                { name: "end", n: 22, finish: app => { choose(app, 1); press(Qt.Key_Down, 21) } },
                { name: "pick-one", n: 22, sizes: small, finish: app => { choose(app, 1); shotPicker(app) } },
                { name: "pick-all", n: 22, sizes: small, finish: app => { choose(app, 22, true); shotPicker(app) } },
                { name: "pick-jump", n: 22, sizes: small, finish: app => { choose(app, 3); shotPicker(app); press(Qt.Key_PageDown, 5) } },
                { name: "confirm", n: 22, sizes: small, finish: app => {
                      choose(app, 22, true); shotPicker(app); onSystem(app, "PlayStation"); press(Qt.Key_Return)
                      tryCompare(child(app, "needsQuestion"), "opacity", 1) } },
                { name: "working", n: 22, sizes: small, prepare: () => RomsManage.mockHold("SetSystem", true),
                  finish: app => { choose(app, 22, true); fileUnder(app, "PlayStation") } },
                { name: "working-back", n: 22, prepare: () => RomsManage.mockHold("SetSystem", true),
                  finish: app => { choose(app, 22, true); fileUnder(app, "PlayStation"); press(Qt.Key_Escape)
                                   tryCompare(child(app, "needsSheet"), "visible", false) } },
                { name: "failed", n: 22, sizes: small, prepare: () => RomsManage.mockKeep([idOf(0), idOf(5)]), finish: app => shotAnswered(app, true) },
                { name: "copies", n: 22, sizes: small, prepare: () => twins([0, 1]), finish: app => shotAnswered(app, true) },
                { name: "copy", n: 1, prepare: () => twins([0]), finish: app => shotAnswered(app, true) },
                { name: "mixed", n: 22, prepare: () => { twins([0]); RomsManage.mockKeep([idOf(1)]) }, finish: app => shotAnswered(app, true) },
                { name: "away", n: 22, sizes: small, finish: app => {
                      choose(app, 22, true); answerKept(app, [0, 1, 2].map(i => ({ id: idOf(i), reason: "unavailable" }))) } },
                { name: "busy", n: 22, sizes: small, prepare: () => RomsManage.mockFail("SetSystem", "busy"), finish: app => shotAnswered(app) },
                { name: "deleted", n: 22, sizes: small, finish: app => {
                      choose(app, 3); press(Qt.Key_Right); press(Qt.Key_Left); press(Qt.Key_Return)
                      tryVerify(() => RomsManage.mockOpenRequest() !== ""); RomsManage.mockAnswer("ok"); tryCompare(app.page, "files", 19) } },
                { name: "std", n: 22, sizes: small, finish: app => { app.page.settings.notAdmin = true } },
                { name: "failed-read", n: 2, finish: app => {
                      press(Qt.Key_Escape); RomsManage.mockFail("ListEntries", "failed"); press(Qt.Key_Return); tryCompare(app.page, "condition", "failed") } },
                { name: "empty", n: 1, sizes: small, finish: app => { RomsManage.mockRemove([idOf(0)]); tryCompare(app.page, "condition", "empty") } }
            ]
        }

        // Each state in English and Turkish, one app per state, size and language.
        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            for (const size of [{ w: 1920, h: 1080, tag: "1080" }, { w: 1280, h: 720, tag: "720" },
                                { w: 1920, h: 1080, tag: "ui150-1080", scale: 1.5 }, { w: 1920, h: 1080, tag: "ui200-1080", scale: 2 }]) {
                for (const setup of shotSetups().filter(s => (s.sizes ?? ["1080", "720"]).includes(size.tag))) {
                    for (const lang of ["en", "tr"]) {
                        init()
                        hooks.setLanguage(lang)
                        hooks.setUiScale(size.scale ?? 1)
                        seedShot(setup.n, setup.alone === true)
                        if (setup.prepare)
                            setup.prepare()
                        const app = setup.tab ? makeApp(size.w, size.h) : openNeeds(size.w, size.h)
                        if (setup.tab)
                            tryCompare(child(app, "needsRow"), "visible", true)
                        else
                            tryVerify(() => child(app.page, "needsList").activeFocus)
                        if (setup.finish)
                            setup.finish(app)
                        wait(400)                                    // the focus ring and the fades settle
                        grabImage(app).save(shotsDir + "/rommanager-needs-" + setup.name + "-" + lang + "-" + size.tag + ".png")
                        app.destroy()
                        wait(50)
                    }
                }
            }
        }
    }

    Component { id: spyComponent; SignalSpy {} }
}
