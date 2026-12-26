import QtQuick
import QtTest
import RuyaKit
import RuyaPlatform
import RomManager

// The ROM Manager's Systems tab and one system's grid (RUY-1409, RM-1; 04 §5.6 "Systems" and "One system"), on the mock
// backends. The cases are the ones the ticket and its review name: empty, one system, many systems and games, a set card,
// an incomplete set, a changed signal while a card is focused (the focus follows the id), paging at the door's 500, the
// failed and not-allowed states of the system page, held A and Back, and what the player pays for opening each (calls).
// The screenshots (EN and TR, 720p and 1080p) are `dev.ps1 shots`' (rommanager-systems-*, -grid-set-*, -grid-gone-*).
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

    // The full name's line by itself, in a page of any width.
    Component {
        id: nameComponent
        Item {
            property alias name: name
            HintBar { id: hints }
            FocusedName { id: name; hintBar: hints }
        }
    }

    SignalSpy {
        id: registerSpy
        target: Lifecycle
        signalName: "registerInstanceFinished"
    }
    SignalSpy {
        id: systemsSpy
        target: RomsManage
        signalName: "listSystemsFinished"
    }
    SignalSpy {
        id: entriesSpy
        target: RomsManage
        signalName: "listEntriesFinished"
    }
    SignalSpy {
        id: defaultSpy
        target: RomsManage
        signalName: "defaultAppFinished"
    }
    SignalSpy {
        id: chooseSpy
        target: RomsManage
        signalName: "chooseDefaultAppFinished"
    }
    SignalSpy {
        id: driveSpy
        target: RomsManage
        signalName: "importAvailableFinished"
    }

    Component {
        id: spyComponent
        SignalSpy {}
    }

    TestCase {
        id: testCase
        name: "RomManagerSystems"
        when: windowShown

        // The mock's entries (MockRomsManageBackend): a NES game and an unidentified dump, a Mega Drive game, a two-disc
        // PlayStation set and a file with no system.
        readonly property string alpha: "a1000000000000000000000000000001"
        readonly property string dump: "d4000000000000000000000000000004"
        readonly property string beta: "b2000000000000000000000000000002"
        readonly property string gamma: "c3000000000000000000000000000003"

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            hooks.setLanguage("en")
            hooks.setUiScale(1)
            hooks.setSafeArea(0.05)
            Lifecycle.mockReset()
            RomsManage.mockReset()
            // No file needs a system: the row over the tiles has its own tests (tst_rommanager_needs.qml).
            RomsManage.mockRemove(["e5000000000000000000000000000005"])
            for (const spy of [registerSpy, systemsSpy, entriesSpy, driveSpy, defaultSpy, chooseSpy])
                spy.clear()
        }

        function makeApp(w, h) {
            const app = createTemporaryObject(appComponent, host, { width: w ?? 1920, height: h ?? 1080 })
            verify(app, "the app was created")
            tryVerify(() => app.page !== null, 2000, "the first page is made")
            tryCompare(registerSpy, "count", 1)   // the mock sends its signals to a registered app only
            return app
        }

        function child(app, name) {
            const item = findChild(app, name)
            verify(item, name + " exists")
            return item
        }

        function press(key) {
            keyClick(key)
        }

        function hintTexts(app) {
            return app.hints.map(h => h.text)
        }

        // The 32-digit id of the n-th generated entry (decimal digits are hex digits too).
        function idOf(n) {
            return String(4096 + n).padStart(32, "0")
        }

        // The Systems tab with its grid focused.
        function systemsApp(w, h) {
            const app = makeApp(w, h)
            const grid = child(app, "systemsGrid")
            tryVerify(() => grid.activeFocus, 2000, "the grid has the focus")
            return app
        }

        // One system's page, pushed from its tile and with its grid focused.
        function openSystem(app, id) {
            const grid = child(app, "systemsGrid")
            grid.currentIndex = grid.indexOfKey("systemId", id)
            press(Qt.Key_Return)
            tryCompare(app, "pushed", true)
            const cards = child(app, "entriesGrid")
            tryVerify(() => cards.activeFocus && cards.count > 0, 2000, "the card grid has the focus")
            return cards
        }

        // Where an item of a grid lies in the app, its own scale left out (a focused card is scaled).
        function placeOf(app, grid, item) {
            const origin = grid.mapToItem(app, 0, 0)
            return { x: origin.x + item.x - grid.contentX, y: origin.y + item.y - grid.contentY }
        }

        function systemRecords(counts) {
            return counts.map((n, i) => ({ id: "sys" + i, name: "System " + String.fromCharCode(65 + i), entries: n, bytes: 1000 * n }))
        }

        // Replaces what the library knows of the systems (the door's ListSystems answer, as the frame's tests do).
        function answerSystems(app, records) {
            RomsManage.listSystemsFinished(app.page.library.listCall, "ok", records)
        }

        // ---- the Systems tab -----------------------------------------------------------------------

        // The mock's three systems with games, as the library orders them (entries descending, then name), the first
        // tile focused, the hints and the count words ("1 game", "2 games").
        function test_the_tiles_are_the_systems_with_games_in_order() {
            const app = systemsApp()
            const grid = child(app, "systemsGrid")
            compare(grid.count, 3)
            compare(grid.items.get(0).systemId, "nes")
            compare(grid.items.get(0).name, "Nintendo Entertainment System")
            compare(grid.items.get(1).systemId, "megadrive", "one game each: by name")
            compare(grid.items.get(2).systemId, "psx")
            compare(grid.currentIndex, 0, "the focus starts on the first tile")
            tryVerify(() => findChild(app, "systemTile_nes") !== null)
            compare(findChild(findChild(app, "systemTile_nes"), "artCardDetail").text, "2 games")
            compare(findChild(findChild(app, "systemTile_psx"), "artCardDetail").text, "1 game")
            compare(findChild(findChild(app, "systemTile_nes"), "artCardPill").visible, false, "the count only: no badge")
            compare(hintTexts(app).join("|"), "Open|Tabs")
            compare(app.page.title, "Systems")
        }

        // One system with one game: one tile, the focus on it; A opens the system, whose title is its name.
        function test_one_system_has_one_tile() {
            RomsManage.mockClear()
            RomsManage.mockPut([{ id: idOf(1), title: "Lone Game", system: "psx" }])
            const app = systemsApp()
            const grid = child(app, "systemsGrid")
            compare(grid.count, 3, "every system is a tile")
            compare(grid.items.get(0).systemId, "psx", "the one that holds the game first")
            compare(grid.items.get(1).count, 0)
            press(Qt.Key_Return)
            tryCompare(app, "pushed", true)
            compare(app.page.title, "PlayStation")
            compare(app.page.systemId, "psx")
        }

        // The numbers of the canvas (Rm-sys): tiles 400 x 260, 36 apart, 4 columns from x 96, rows at y 258 and 554, the
        // third row peeking and clipped at 962; at 720p the same at 2/3.
        function test_tile_geometry_data() {
            return [{ tag: "1080p", w: 1920, h: 1080 }, { tag: "720p", w: 1280, h: 720 }]
        }
        function test_tile_geometry(data) {
            const app = makeApp(data.w, data.h)
            const u = data.h / 1080
            const grid = child(app, "systemsGrid")
            answerSystems(app, systemRecords([30, 28, 26, 24, 22, 20, 18, 16, 14, 12]))
            tryCompare(grid, "count", 10)
            tryVerify(() => findChild(app, "systemTile_sys9") !== null, 2000, "the third row exists")
            compare(grid.columns, 4)
            compare(grid.wholeRows, 2)
            const at = (id) => placeOf(app, grid, child(app, "systemTile_" + id))
            fuzzyCompare(at("sys0").x, 96 * u, 0.5, "the first column starts at the safe area (x 96)")
            fuzzyCompare(at("sys0").y, 258 * u, 0.5, "the first row starts at y 258, no glow offset")
            fuzzyCompare(at("sys1").x - at("sys0").x, (400 + 36) * u, 0.5, "tiles 36 apart")
            fuzzyCompare(at("sys4").y, 554 * u, 0.5, "the second row at y 554")
            fuzzyCompare(at("sys8").y, 850 * u, 0.5, "the third row below it")
            const tile = child(app, "systemTile_sys1")
            fuzzyCompare(tile.width, 400 * u, 0.5)
            fuzzyCompare(tile.height, 260 * u, 0.5)
            compare(tile.opacity, 1)
            compare(child(app, "systemTile_sys0").opacity, 1)
            tryCompare(child(app, "systemTile_sys8"), "opacity", Theme.peekOpacity, 2000, "the third row peeks")
            tryCompare(child(app, "systemTile_sys5"), "opacity", 1, 2000, "the second row is whole")
        }

        // Down to the third row scrolls by whole rows; the focus stays on the tile the player moved to.
        function test_the_grid_scrolls_by_whole_rows() {
            const app = systemsApp()
            const grid = child(app, "systemsGrid")
            answerSystems(app, systemRecords([30, 28, 26, 24, 22, 20, 18, 16, 14, 12]))
            tryCompare(grid, "count", 10)
            const first = grid.contentY
            press(Qt.Key_Down)
            compare(grid.currentIndex, 4)
            compare(grid.contentY, first, "the second row is whole: no scroll")
            press(Qt.Key_Down)
            compare(grid.currentIndex, 8)
            tryVerify(() => grid.contentY > first, 2000, "the third row scrolled into view")
            compare(Math.round((grid.contentY - first) / grid.cellHeight), 1, "by one whole row")
            press(Qt.Key_Up)
            press(Qt.Key_Up)
            compare(grid.currentIndex, 0)
            tryCompare(grid, "contentY", first)
        }

        // Every system the door lists is a tile, the ones with no game last (RUY-1890): a tile whose count goes to 0 stays,
        // dimmed, behind the used ones, and loses the dim when a game comes; the order follows the counts (entries
        // descending); the focus stays on its tile by id when others move around it.
        function test_tiles_stay_with_their_counts_and_the_focus_follows_the_id() {
            const app = systemsApp()
            const grid = child(app, "systemsGrid")
            grid.currentIndex = 1                                   // Mega Drive, one game, before PlayStation
            compare(grid.currentKey("systemId"), "megadrive")
            RomsManage.mockRemove([gamma])                           // psx goes to 0: it stays, last
            tryVerify(() => grid.items.get(2).count === 0, 2000, "the count reached the tile")
            compare(grid.count, 3, "no tile left")
            compare(grid.items.get(2).systemId, "psx")
            compare(grid.currentKey("systemId"), "megadrive", "the focus did not move")
            tryCompare(child(app, "systemTile_psx"), "artOpacity", Theme.disabledOpacity, 2000, "psx is dimmed now")
            RomsManage.mockPut([{ id: gamma, system: "psx" }])       // and comes back
            tryVerify(() => grid.items.get(2).count === 1, 2000)
            tryCompare(child(app, "systemTile_psx"), "artOpacity", 1, 2000, "psx is lit again")
            compare(grid.currentKey("systemId"), "megadrive", "the focus did not move")
            compare(grid.items.get(2).systemId, "psx")

            RomsManage.mockPut([{ id: idOf(2), title: "M2", system: "megadrive" }, { id: idOf(3), title: "M3", system: "megadrive" }])
            tryVerify(() => grid.items.get(0).systemId === "megadrive", 2000, "3 games: the first tile now")
            compare(grid.currentKey("systemId"), "megadrive", "the tile moved up and took the focus with it")
            compare(grid.currentIndex, 0)
            compare(grid.items.get(1).systemId, "nes")
        }

        // Tiles that change places in a long grid: every cell in the view shows its own, the cursor stays on its system.
        function test_a_long_grid_shows_its_tiles_after_a_new_order() {
            const app = systemsApp()
            const grid = child(app, "systemsGrid")
            const counts = Array.from({ length: 40 }, (x, i) => 100 - i)
            for (const at of [0, 10, 20, 36, 39]) {
                answerSystems(app, systemRecords(counts))
                tryCompare(grid, "count", 40)
                tryVerify(() => grid.items.get(0).systemId === "sys0", 2000)
                grid.currentIndex = at
                const id = grid.currentKey("systemId")
                const next = counts.slice()
                next[0] = 1                                         // the first system is the last one now
                answerSystems(app, systemRecords(next))
                tryVerify(() => grid.items.get(39).systemId === "sys0", 2000)
                compare(grid.currentKey("systemId"), id)
                for (let i = 0; i < 40; ++i) {
                    const y = grid.originY + Math.floor(i / grid.columns) * grid.cellHeight
                    if (y + grid.cellHeight <= grid.contentY || y >= grid.contentY + grid.height)
                        continue
                    const tile = findChild(grid.contentItem, "systemTile_" + grid.items.get(i).systemId)
                    verify(tile, "cursor " + at + ": cell " + i + " is empty")
                    compare(Math.round(tile.x) + "," + Math.round(tile.y), Math.round((i % grid.columns) * grid.cellWidth) + "," + Math.round(y),
                            "cursor " + at + ": cell " + i)
                }
                const top = grid.currentItem.y - grid.contentY
                verify(top >= grid.glowPadV - 1 && top + grid.currentItem.height <= grid.clearBottom + 1, "cursor " + at + ": the focused tile is whole, at " + top)
            }
        }

        // The focused tile whose last game goes stays focused where it is: no tile leaves, it moves behind the used ones
        // (a re-sort) and takes the focus with it.
        function test_the_focused_tile_that_empties_keeps_the_focus_and_moves_last() {
            const app = systemsApp()
            const grid = child(app, "systemsGrid")
            grid.currentIndex = 1                                   // Mega Drive, between NES and PlayStation
            RomsManage.mockRemove([beta])
            tryVerify(() => grid.items.get(2).systemId === "megadrive", 2000, "Mega Drive moved behind PlayStation")
            compare(grid.count, 3)
            compare(grid.currentKey("systemId"), "megadrive", "the focus went with the tile")
            compare(grid.currentIndex, 2)
            verify(grid.activeFocus)
            tryCompare(child(app, "systemTile_megadrive"), "artOpacity", 1, 2000, "a focused tile has full strength")
            press(Qt.Key_Left)
            compare(grid.currentKey("systemId"), "psx")
            tryCompare(child(app, "systemTile_megadrive"), "artOpacity", Theme.disabledOpacity, 2000, "and is dimmed once the focus leaves it")
        }

        // A system with no game is a tile like the others (RUY-1890: a player sees "32X, 0 games" and knows it is supported):
        // the count line says "0 games" (Turkish "0 oyun"), the tile's art is dimmed at rest (not its words, RUY-1910), takes the
        // focus and A opens its page, which says it holds no game and offers the import.
        function test_a_system_with_no_game_is_a_focusable_tile_with_dimmed_art() {
            RomsManage.mockSetSystems([{ id: "nes", name: "Nintendo Entertainment System" }, { id: "megadrive", name: "Mega Drive" },
                                       { id: "psx", name: "PlayStation" }, { id: "x32", name: "32X" }])
            const app = systemsApp()
            const grid = child(app, "systemsGrid")
            tryCompare(grid, "count", 4)
            compare(grid.items.get(3).systemId, "x32", "last: the empty ones follow the used ones")
            const tile = child(app, "systemTile_x32")
            compare(findChild(tile, "artCardDetail").text, "0 games")
            tryCompare(tile, "artOpacity", Theme.disabledOpacity, 2000, "the art is dimmed at rest")
            compare(tile.opacity, 1, "the tile is not")
            const count = findChild(tile, "artCardDetail")
            compare(count.opacity, 1)
            verify(Qt.colorEqual(count.color, Theme.textDim), "the count in textDim")
            verify(Qt.colorEqual(findChild(tile, "artCardTitle").color, Theme.text), "the name in text")
            compare(findChild(tile, "artMonogram").opacity, 0.85 * Theme.disabledOpacity, "the letter is part of the art")
            compare(child(app, "systemTile_psx").artOpacity, 1, "a used tile is not")
            verify(Qt.colorEqual(findChild(child(app, "systemTile_psx"), "artCardDetail").color, Theme.text))
            grid.currentIndex = 3
            tryCompare(tile, "artOpacity", 1, 2000, "full strength while it has the focus")
            verify(Qt.colorEqual(count.color, Theme.text))
            verify(grid.activeFocus, "focusable")
            compare(grid.currentKey("systemId"), "x32")
            compare(hintTexts(app).join("|"), "Open|Tabs")
            hooks.setLanguage("tr")
            tryCompare(findChild(tile, "artCardDetail"), "text", "0 oyun")

            hooks.setLanguage("en")
            press(Qt.Key_Return)
            tryCompare(app, "pushed", true)
            compare(app.page.title, "32X")
            tryCompare(app.page, "condition", "empty")
            compare(findChild(app.page, "stateSentence").text, "No games in this system yet. Plug in a USB drive with your game files to add them.")
            tryVerify(() => findChild(app.page, "stateButton").activeFocus, 2000, "the Import button has the focus")
            compare(app.stack.length, 2, "the page stayed")
            compare(hintTexts(app).join("|"), "Back|Tabs", "no drive: Import is dimmed, so the bar has no A")
            press(Qt.Key_Escape)
            compare(app.stack.length, 1)
            tryVerify(() => grid.activeFocus, 2000)
            compare(grid.currentKey("systemId"), "x32", "Back lands on the tile")
        }

        // The empty system's page lights up when a game arrives: the grid takes the focus.
        function test_a_game_arriving_fills_the_empty_system_page() {
            RomsManage.mockSetSystems([{ id: "nes", name: "Nintendo Entertainment System" }, { id: "megadrive", name: "Mega Drive" },
                                       { id: "psx", name: "PlayStation" }, { id: "x32", name: "32X" }])
            const app = systemsApp()
            const grid = child(app, "systemsGrid")
            tryCompare(grid, "count", 4)
            grid.currentIndex = 3
            press(Qt.Key_Return)
            tryCompare(app, "pushed", true)
            tryCompare(app.page, "condition", "empty")
            RomsManage.mockPut([{ id: idOf(40), title: "Star Fox 2", system: "x32" }])
            tryCompare(app.page, "condition", "ready")
            const cards = child(app, "entriesGrid")
            tryVerify(() => cards.activeFocus && cards.count === 1, 2000, "the grid has the focus")
            compare(app.stack.length, 2)
        }

        // The last tile gone: the tab is the first run's panel and the focus is on its button, not on a hidden grid; the
        // first import ever brings the grid back with the focus on the first tile.
        function test_the_last_tile_gone_is_the_first_run_and_the_first_import_brings_the_grid_back() {
            const app = systemsApp()
            const grid = child(app, "systemsGrid")
            RomsManage.mockClear()
            tryCompare(app.page, "condition", "empty")
            tryVerify(() => findChild(app.page, "stateButton").activeFocus, 2000, "the panel's button has the focus")
            verify(!grid.visible)
            compare(grid.count, 0)
            verify(!child(app, "librarySize").visible)

            RomsManage.mockPut([{ id: idOf(1), title: "First", system: "psx" }, { id: idOf(2), title: "Second", system: "nes" }])
            tryCompare(app.page, "condition", "ready")
            tryCompare(grid, "count", 3, 2000, "every system is a tile again")
            tryVerify(() => grid.activeFocus, 2000, "the focus is on the grid")
            compare(grid.currentIndex, 0, "on the first tile")
            fuzzyCompare(placeOf(app, grid, child(app, "systemTile_nes")).y, 258, 0.5, "the first row is at y 258 again")
        }

        // An import finishing while the Systems tab is open and a tile is focused (the jobs, an import's and a move's, change
        // nothing by themselves, EntriesChanged does): the focus stays on that tile by id.
        function test_an_import_finishing_keeps_the_focus_on_the_tile() {
            const app = systemsApp()
            const grid = child(app, "systemsGrid")
            grid.currentIndex = 2                                   // psx
            verify(RomsManage.mockFire("job-changed", { id: "j1", kind: "rom-import", title: "SANDISK", state: "running", status: "", reason: "",
                                                         phase: "copy", percent: 38, bytes_done: 1200000000, bytes_total: 3200000000,
                                                         rate_bps: 38000000, eta_s: 60, started: 1, finished: 0, mine: true }))
            verify(RomsManage.mockFire("job-changed", { id: "m1", kind: "rom-move", title: "Move to the big disk", state: "running", status: "", reason: "",
                                                         phase: "copy", percent: 12, bytes_done: 400000000, bytes_total: 3200000000,
                                                         rate_bps: 38000000, eta_s: 70, started: 1, finished: 0, mine: true }))
            wait(50)
            compare(grid.count, 3, "a job changes no grid by itself")
            compare(grid.currentKey("systemId"), "psx")
            RomsManage.mockPut([{ id: idOf(10), title: "N1", system: "nes" }, { id: idOf(11), title: "N2", system: "nes" },
                                { id: idOf(12), title: "P1", system: "psx" }, { id: idOf(13), title: "P2", system: "psx" },
                                { id: idOf(14), title: "P3", system: "psx" }])    // psx: 4, nes: 4: by name nes ... psx
            tryVerify(() => grid.items.get(1).count === 4, 2000, "the counts arrived")
            compare(grid.currentKey("systemId"), "psx", "the focus stayed on the tile by id")
            verify(grid.activeFocus)
        }

        // A held A opens the system once; its repeats open nothing on the page that came (kit rule, ControlState.once).
        function test_a_held_a_opens_the_system_once() {
            const app = systemsApp()
            const grid = child(app, "systemsGrid")
            keySender.hold(host.Window.window, Qt.Key_Return, 6)
            tryCompare(app, "pushed", true)
            const cards = child(app, "entriesGrid")
            tryVerify(() => cards.activeFocus)
            wait(50)
            compare(app.stack.length, 2, "the repeats opened no game over the system")
            compare(app.page.title, "Nintendo Entertainment System")
            keySender.press(host.Window.window, Qt.Key_Return, true)    // a repeat alone, as of an earlier hold
            keySender.release(host.Window.window, Qt.Key_Return)
            wait(50)
            compare(app.stack.length, 2)
        }

        // A on a tile opens its system; B returns to the Systems tab with that tile focused; Down after Up to the pill
        // returns to the remembered tile, not the first stop.
        function test_back_returns_to_the_tile_and_down_returns_to_the_remembered_tile() {
            const app = systemsApp()
            const grid = child(app, "systemsGrid")
            const tabs = child(app, "tabBar")
            press(Qt.Key_Right)
            press(Qt.Key_Right)
            compare(grid.currentKey("systemId"), "psx")
            press(Qt.Key_Return)
            tryCompare(app, "pushed", true)
            compare(app.page.title, "PlayStation")
            compare(hintTexts(app).join("|"), "Details|Back|Tabs")
            const cards = child(app, "entriesGrid")
            tryVerify(() => cards.activeFocus && cards.count === 1)
            press(Qt.Key_Escape)
            compare(app.stack.length, 1)
            tryVerify(() => grid.activeFocus, 2000, "the tiles have the focus again")
            compare(grid.currentKey("systemId"), "psx", "on the tile the system was opened from")

            press(Qt.Key_Up)                                       // the first row: the tab pill
            verify(tabs.activeFocus)
            press(Qt.Key_Down)
            verify(grid.activeFocus, "Down returns to the tiles")
            compare(grid.currentKey("systemId"), "psx", "to the remembered tile, not the first")
            compare(grid.currentIndex, 2)
        }

        // The page's Down from a tile in the second row and Up from the first row to the pill.
        function test_up_from_the_first_row_goes_to_the_tab_pill_only_there() {
            const app = systemsApp()
            const grid = child(app, "systemsGrid")
            answerSystems(app, systemRecords([30, 28, 26, 24, 22, 20]))
            tryCompare(grid, "count", 6)
            press(Qt.Key_Down)
            compare(grid.currentIndex, 4)
            press(Qt.Key_Up)
            compare(grid.currentIndex, 0)
            verify(grid.activeFocus, "Up inside the grid stays in it")
            press(Qt.Key_Up)
            verify(child(app, "tabBar").activeFocus)
        }

        // ---- the calls ------------------------------------------------------------------------------

        // What opening costs: the tab is the library's one ListSystems and one ImportAvailable (no call per system,
        // none per tile, no art request); one system adds one ListEntries; an EntriesChanged adds one of each.
        function test_what_opening_costs() {
            const app = systemsApp()
            compare(systemsSpy.count, 1, "one ListSystems")
            compare(driveSpy.count, 1, "one ImportAvailable")
            compare(entriesSpy.count, 0, "no ListEntries for the tiles")
            press(Qt.Key_Return)
            tryCompare(app, "pushed", true)
            tryCompare(entriesSpy, "count", 1)
            wait(50)
            compare(entriesSpy.count, 1, "one system is one ListEntries")
            compare(systemsSpy.count, 1)
            RomsManage.mockPut([{ id: alpha, title: "Alpha Quest Redux" }])
            tryCompare(entriesSpy, "count", 2)
            tryCompare(systemsSpy, "count", 2)
            wait(50)
            compare(entriesSpy.count, 2, "a change is one ListEntries and one ListSystems")
            compare(systemsSpy.count, 2)
            compare(driveSpy.count, 1)
        }

        // ---- one system's grid ----------------------------------------------------------------------

        // Medium cover cards (04 §5.13), 24 apart, 6 columns from the safe area's left edge (x 96), from y 366 under the
        // "Default app" row (900 u wide at y 258); the focus on the first card.
        function test_card_geometry_data() {
            return [{ tag: "1080p", w: 1920, h: 1080 }, { tag: "720p", w: 1280, h: 720 }]
        }
        function test_card_geometry(data) {
            const many = []
            for (let i = 0; i < 12; ++i)
                many.push({ id: idOf(100 + i), title: "Game " + String.fromCharCode(65 + i), system: "nes" })
            RomsManage.mockPut(many)
            const app = makeApp(data.w, data.h)
            const u = data.h / 1080
            tryVerify(() => child(app, "systemsGrid").activeFocus, 2000)
            press(Qt.Key_Return)                                      // nes: the first tile
            tryCompare(app, "pushed", true)
            const grid = child(app, "entriesGrid")
            tryCompare(grid, "count", 14)
            tryVerify(() => grid.activeFocus)
            compare(grid.currentIndex, 0)
            compare(grid.columns, 6)
            compare(grid.wholeRows, 1)
            const card = (i) => child(app, "entryCard_" + grid.items.get(i).entryId)    // the i-th card of the grid
            const at = (i) => placeOf(app, grid, card(i))
            fuzzyCompare(at(1).x, (96 + 264 + 24) * u, 0.5, "x 96 for the first column, 24 apart")
            fuzzyCompare(at(1).y, 366 * u, 0.5, "from y 366")
            const row = child(app, "defaultAppRow"), rowAt = row.mapToItem(app, 0, 0)
            fuzzyCompare(rowAt.x, 96 * u, 0.5, "the row at the left edge")
            fuzzyCompare(rowAt.y, 258 * u, 0.5, "the row at y 258")
            fuzzyCompare(row.width, 900 * u, 0.5)
            fuzzyCompare(row.height, 84 * u, 0.5)
            compare(child(app, "defaultAppHead").opacity, 1)
            fuzzyCompare(at(2).x, (96 + 2 * (264 + 24)) * u, 0.5)
            fuzzyCompare(card(1).width, 264 * u, 0.5)
            fuzzyCompare(card(1).height, (396 + 72) * u, 0.5)
            fuzzyCompare(at(5).x, (96 + 5 * (264 + 24)) * u, 0.5, "six in a row")
            fuzzyCompare(at(6).y, (366 + 396 + 72 + 24) * u, 0.5, "the second row")
            fuzzyCompare(at(0).x, 96 * u, 0.5, "the first card is at x 96 (its scale left out)")
            // The fade-in animation ends at the peek opacity: wait for that end state, never read it mid-fade (RUY-1637).
            tryCompare(card(9), "opacity", Theme.peekOpacity, 2000, "the second row peeks")
            compare(card(5).opacity, 1)
            compare(child(app, "pageTitle").opacity, 1, "a whole card fits: the title stays")
        }

        // At 125 % a whole card does not fit under the title (04 §5.13 "Room"): the title gives way while the focus is in the
        // grid, Up from the first row brings it back, and a game page opened from there has its own title.
        function test_a_large_ui_size_takes_the_titles_place() {
            hooks.setUiScale(1.25)
            const app = systemsApp()
            const title = child(app, "pageTitle")
            const grid = openSystem(app, "psx")
            const y = () => placeOf(app, grid, grid.itemAtIndex(0)).y
            tryCompare(title, "opacity", 0)
            compare(grid.itemWidth, Theme.cardWidthCover, "the size is kept")
            fuzzyCompare(y(), 54 + (92 + 40) * 1.25, 0.5, "40 u under the tab bar")
            const row = child(app, "defaultAppRow"), head = child(app, "defaultAppHead")
            tryCompare(head, "opacity", 0, 2000, "the risen grid stands where the row was")
            compare(head.opacity, title.opacity, "gone with the title, not after it")
            press(Qt.Key_Up)
            verify(row.activeFocus)
            tryCompare(title, "opacity", 1)
            tryCompare(head, "opacity", 1)
            fuzzyCompare(y(), 54 + (204 + 84 + 24) * 1.25, 0.5)
            press(Qt.Key_Up)
            verify(child(app, "tabBar").activeFocus)
            press(Qt.Key_Down)
            verify(row.activeFocus, "Down from the pill returns to the row")
            press(Qt.Key_Down)
            tryCompare(title, "opacity", 0)
            press(Qt.Key_Return)
            tryVerify(() => app.stack.length === 3)
            compare(title.opacity, 1, "the game page's title")
            press(Qt.Key_Escape)
            tryVerify(() => grid.activeFocus)
            compare(title.opacity, 0, "back on the grid as it was left")
            RomsManage.mockFail("ListEntries", "not-allowed")
            RomsManage.mockPut([{ id: gamma, title: "Changed" }])
            tryCompare(app.page, "condition", "not-allowed")
            compare(title.opacity, 1, "a state panel has its title")
        }

        // ---- the "Default app" row (RUY-1819) --------------------------------------------------------

        // The nes page with the row's first answer in; `apps` and `chosen` are what the console says of the system.
        function openRow(apps, chosen) {
            if (apps !== undefined)
                verify(RomsManage.mockSetApps("system:nes", apps, chosen ?? ""))
            const app = systemsApp()
            openSystem(app, "nes")
            tryVerify(() => app.page.defaultApp.answer.status !== "")
            return app
        }

        function rowSays(app, value, detail, label) {
            const row = child(app, "defaultAppRow")
            tryCompare(row, "value", value, 2000, label)
            compare(row.detail, detail, label)
        }

        function test_the_default_app_row_says_each_state_data() {
            return [
                { tag: "chosen", apps: ["Snes9x", "Mesen"], chosen: "Mesen", en: ["Mesen", ""], tr: ["Mesen", ""] },
                { tag: "two, none chosen", apps: ["Snes9x", "Mesen"], en: ["Choose", "Not chosen yet"], tr: ["Seç", "Henüz seçilmedi"] },
                { tag: "the only app, not chosen", apps: ["Mesen"], en: ["Choose", "Not chosen yet"], tr: ["Seç", "Henüz seçilmedi"] },
                { tag: "none installed", apps: [], en: ["None installed", ""], tr: ["Kurulu uygulama yok", ""] }
            ]
        }
        function test_the_default_app_row_says_each_state(data) {
            const app = openRow(data.apps, data.chosen)
            rowSays(app, data.en[0], data.en[1], "English")
            hooks.setLanguage("tr")
            rowSays(app, data.tr[0], data.tr[1], "Turkish")
            compare(child(app, "defaultAppRow").label, "Varsayılan uygulama")
            compare(defaultSpy.count, 1, "one read for the page")
        }

        // Up from the grid's first row reaches the row and Up again the tab pill; the bar names the row's A. A card page over
        // it and Back read the answer once more, and only once.
        function test_the_default_app_row_is_read_again_when_the_page_is_shown() {
            const app = openRow(["Snes9x"], "Snes9x")
            const grid = child(app, "entriesGrid"), row = child(app, "defaultAppRow")
            verify(grid.activeFocus, "the page opens on the first card")
            press(Qt.Key_Up)
            verify(row.activeFocus)
            compare(hintTexts(app).join("|"), "Select|Back|Tabs")
            press(Qt.Key_Down)
            verify(grid.activeFocus)
            press(Qt.Key_Return)
            tryVerify(() => app.stack.length === 3)
            verify(RomsManage.mockSetApps("system:nes", ["Mesen"], "Mesen"))
            wait(30)
            compare(defaultSpy.count, 1, "no polling under another page")
            press(Qt.Key_Escape)
            rowSays(app, "Mesen", "", "read again")
            wait(30)
            compare(defaultSpy.count, 2)
        }

        // A on the row asks the shell's picker; whatever it answers, the row reads again and says what is stored. A second A
        // while the request is open asks nothing.
        function test_a_on_the_default_app_row_chooses_and_reads_again_data() {
            return [{ tag: "ok", answer: "ok" }, { tag: "cancelled", answer: "cancelled" }, { tag: "failed", answer: "failed" }]
        }
        function test_a_on_the_default_app_row_chooses_and_reads_again(data) {
            const app = openRow(["Snes9x", "Mesen"], "Snes9x")
            const page = app.page
            press(Qt.Key_Up)
            press(Qt.Key_Return)
            tryCompare(chooseSpy, "count", 1)
            compare(RomsManage.mockOpenAction(), { action: "choose-default-app", ids: [], system: "nes" })
            const refused = createTemporaryObject(spyComponent, host, { target: page, signalName: "refused" })
            press(Qt.Key_Return)
            wait(30)
            compare(chooseSpy.count, 1, "a second A asks nothing")
            compare(refused.count, 1, "and says so (the error cue)")
            // A choice stored before a "cancelled" or a "failed" is shown too.
            if (data.answer !== "ok")
                verify(RomsManage.mockSetApps("system:nes", ["Snes9x", "Mesen"], "Mesen"))
            verify(RomsManage.mockAnswer(data.answer))
            rowSays(app, "Mesen", "", data.answer)
            compare(defaultSpy.count, 2)
            const caption = child(app, "defaultAppRefusal")
            compare(caption.visible, data.answer === "failed")
            if (data.answer === "failed") {
                compare(caption.text, "Something went wrong. Try again.")
                press(Qt.Key_Return)
                tryVerify(() => !caption.visible, 2000, "the next try clears it")
                RomsManage.mockAnswer("cancelled")
            }
        }

        // While the answer is on its way the row is dimmed, names no A and asks nothing; a failed read says so and A reads
        // it again.
        function test_the_default_app_row_loading_and_failed() {
            RomsManage.mockHold("DefaultApp", true)
            RomsManage.mockFail("DefaultApp", "failed")       // the held answer is this one
            const app = systemsApp()
            openSystem(app, "nes")
            const row = child(app, "defaultAppRow")
            press(Qt.Key_Up)
            verify(row.activeFocus)
            compare(row.value, "Loading…")
            verify(row.dimmed)
            compare(hintTexts(app).join("|"), "Back|Tabs", "no A on a row with no answer")
            press(Qt.Key_Return)
            wait(30)
            compare(chooseSpy.count, 0)
            RomsManage.mockHold("DefaultApp", false)
            rowSays(app, "Not available", "Default app can't be read right now.", "failed")
            verify(!row.dimmed)
            compare(hintTexts(app).join("|"), "Try again|Back|Tabs")
            hooks.setLanguage("tr")
            rowSays(app, "Kullanılamıyor", "Varsayılan uygulama şu an okunamıyor.", "Turkish")
            hooks.setLanguage("en")
            RomsManage.mockFail("DefaultApp", "")
            press(Qt.Key_Return)
            rowSays(app, "Choose", "Not chosen yet", "read again")
            compare(chooseSpy.count, 0, "Try again chooses nothing")
            verify(row.activeFocus)
        }

        // A refused choice is said whole and on screen at every UI size: beside the row, which narrows for it, else under it.
        function test_a_refused_choice_has_room_at_every_ui_size_data() {
            const rows = []
            for (const scale of [1, 1.25, 1.5, 2]) {
                for (const status of ["busy", "failed", "rate-limited"])
                    rows.push({ tag: scale + " " + status, scale: scale, status: status })
            }
            return rows
        }
        function test_a_refused_choice_has_room_at_every_ui_size(data) {
            hooks.setUiScale(data.scale)
            RomsManage.mockFail("ChooseDefaultApp", data.status)
            const app = openRow(["Snes9x", "Mesen"], "Mesen")
            const row = child(app, "defaultAppRow"), head = child(app, "defaultAppHead"), grid = child(app, "entriesGrid")
            const caption = child(app, "defaultAppRefusal"), host = child(app, "pageHost")
            const right = item => item.mapToItem(host, item.width, 0).x
            press(Qt.Key_Up)
            tryVerify(() => row.activeFocus)
            tryCompare(head, "opacity", 1)
            verify(right(row) <= host.width + 0.5, "the row ends inside the content before a refusal")
            press(Qt.Key_Return)
            tryVerify(() => caption.visible, 2000)
            for (const lang of ["en", "tr"]) {
                hooks.setLanguage(lang)
                const at = lang + " at " + data.scale
                tryVerify(() => !caption.truncated && caption.contentHeight > 0, 2000, at + ": said whole: " + caption.text)
                verify(right(row) <= host.width + 0.5, at + ": the row ends inside the content")
                verify(caption.mapToItem(host, 0, 0).x >= 0 && right(caption) <= host.width + 0.5, at + ": the caption too")
                verify(caption.width >= 360 * data.scale - 0.5, at + ": at least 360 u")
                const beside = caption.x >= row.width
                if (!beside)
                    verify(caption.y >= row.height, at + ": else under the row")
                verify(head.height >= caption.y + caption.height - 0.5, at + ": the head holds it")
                // The cards start under the head, caption and all.
                tryVerify(() => grid.itemAtIndex(0).mapToItem(host, 0, 0).y >= caption.mapToItem(host, 0, caption.height).y, 2000, at + ": over the cards")
            }
        }

        // A name so long that the narrowed row could not hold it: the row keeps its width, "Move games…" stands under it, and the
        // refusal beside that.
        function test_a_refusal_goes_under_a_row_that_would_get_too_narrow() {
            const lengthy = "RetroArch Multi System Emulator Frontend"
            hooks.setUiScale(2)
            RomsManage.mockFail("ChooseDefaultApp", "busy")
            const app = openRow([lengthy, "Mesen"], lengthy)
            const row = child(app, "defaultAppRow"), head = child(app, "defaultAppHead"), grid = child(app, "entriesGrid")
            const caption = child(app, "defaultAppRefusal"), content = child(app, "pageHost"), button = child(app, "moveGames")
            press(Qt.Key_Up)
            tryVerify(() => button.activeFocus, 2000, "the lower of the two is the first above the games")
            press(Qt.Key_Up)
            tryVerify(() => row.activeFocus)
            const width = row.width
            press(Qt.Key_Return)
            tryVerify(() => caption.visible, 2000)
            verify(button.y >= row.height && button.x === 0, "the button has a line of its own")
            tryVerify(() => caption.y >= row.height && caption.x > button.width, 2000, "under the row, beside the button")
            compare(row.width, width, "the row keeps its width")
            verify(!caption.truncated)
            verify(head.height >= caption.y + caption.height - 0.5)
            tryVerify(() => grid.itemAtIndex(0).mapToItem(content, 0, 0).y >= caption.mapToItem(content, 0, caption.height).y,
                      2000, "the cards start under the caption")
        }

        // Two versions of one long name, and a title of the player's that names no region.
        function seedVersions() {
            RomsManage.mockPut([
                { id: idOf(600), title: longName + " (Europe) (Rev 1)", region: "Europe", system: "psx" },
                { id: idOf(601), title: longName + " (Europe) (Rev 2)", region: "Europe", system: "psx" },
                { id: idOf(602), title: longName + " and the Lighthouse Keeper's Daughter of the Northern Harbour (Europe) (En,Fr,De,Es,It) (Rev 2)", region: "Europe", system: "psx" },
                { id: idOf(603), title: "Tin Parade", region: "Japan", system: "psx" },
                { id: idOf(604), title: "Usagi Story", region: "USA", system: "psx" },
                { id: idOf(605), title: "Usagi Story (Europe, USA)", region: "USA", system: "psx" }])
        }
        readonly property string longName: "Harbour Lights Chronicles - The Long Winter"

        // The focus alone tells two versions of one long name apart (RUY-2166, 04 §5.13): the full name over the hint bar.
        function test_the_focused_games_full_name_data() {
            return [{ tag: "1080p", w: 1920, h: 1080, scale: 1 }, { tag: "720p", w: 1280, h: 720, scale: 1 },
                    { tag: "125 %", w: 1920, h: 1080, scale: 1.25 }, { tag: "150 %", w: 1920, h: 1080, scale: 1.5 },
                    { tag: "200 %", w: 1920, h: 1080, scale: 2 }, { tag: "200 %, 720p", w: 1280, h: 720, scale: 2 }]
        }
        function test_the_focused_games_full_name(data) {
            hooks.setUiScale(data.scale)
            seedVersions()
            const app = systemsApp(data.w, data.h)
            const name = child(app, "focusedName"), line = findChild(name, "focusedNameLine")
            verify(!name.visible, "a tile is no game")
            const grid = openSystem(app, "psx")
            const u = data.h / 1080 * data.scale
            const say = (n) => {
                grid.currentIndex = grid.indexOfKey("entryId", idOf(n))
                tryVerify(() => line.visible && line.fullText === grid.currentItem.fullName)
                verify(!line.truncated && line.contentWidth <= name.width + 1, "inside the safe area")
                return line.text
            }
            const first = say(600)
            verify(first.endsWith(" (Europe) (Rev 1)"), first)
            compare(say(601), first.replace("Rev 1", "Rev 2"))
            verify(findChild(grid.currentItem, "artCardTitle").truncated, "the card cuts it")
            verify(say(602).endsWith(" (Europe) (En,Fr,De,Es,It) (Rev 2)"), line.text)
            compare(say(604), "Usagi Story (USA)", "a word that holds the region does not name it")
            compare(say(605), "Usagi Story (Europe, USA)")
            compare(say(603), "Tin Parade (Japan)")
            compare(grid.currentItem.Accessible.name, "Tin Parade (Japan)", "a screen reader says it too")

            fuzzyCompare(name.x, data.w * 0.05, 0.5, "from the safe edge")
            fuzzyCompare(name.height, 30 * u, 1)
            fuzzyCompare(name.y + name.height, child(app, "hintBar").y - 16 * u, 0.5, "over the hints")
            const card = grid.currentItem
            tryCompare(card, "scale", Theme.focusScale)
            tryVerify(() => card.mapToItem(app, 0, card.height).y <= name.y, 2000, "under the focused card")

            press(Qt.Key_Return)
            tryVerify(() => app.stack.length === 3)
            verify(!line.visible, "the game page has its own title")
            press(Qt.Key_Escape)
            tryVerify(() => line.visible && line.text === "Tin Parade (Japan)", 2000, "back on the card")
            grid.currentIndex = 0
            press(Qt.Key_Up)
            verify(child(app, "defaultAppRow").activeFocus)
            verify(!line.visible, "no card has the focus")
        }

        // The cut line is as wide as the page allows and never wider: `Text` would cut it a second time, in its middle. With
        // the app's font, whose letters are no whole pixels wide.
        function test_a_long_name_is_cut_once() {
            const words = ["Harbour", "Lights", "Chronicles", "and", "the", "Will", "o'", "Wisp", "Keeper", "of", "North"]
            const tail = " (Europe) (Rev 1)"
            const page = createTemporaryObject(nameComponent, host)
            const line = findChild(page, "focusedNameLine")
            let cut = 0
            for (const [width, u] of [[1728, 1], [1728, 1.25], [1728, 1.5], [1728, 2], [1152, 2 / 3], [1152, 4 / 3], [701, 1]]) {
                page.width = width
                page.name.u = u
                for (let n = 0; n < 60; ++n) {
                    const full = Array.from({ length: 24 }, (_, i) => words[(n * 3 + i * (n % 5 + 1)) % words.length]).join(" ") + " " + n + tail
                    page.name.fullName = full
                    const label = width + " px, u " + u + ": " + line.text
                    verify(!line.truncated && line.implicitWidth <= width, label)
                    if (line.text === full)
                        continue
                    ++cut
                    verify(line.text.endsWith("…" + tail), label)
                    verify(line.implicitWidth > width - 2 * line.font.pixelSize, label + ": no more is cut than must be")
                }
            }
            verify(cut > 300, cut + " names were cut")
        }

        // The pill of a card in the row that peeks would stand in the focused name's way (04 §5.13): it comes with the row.
        function test_a_peeking_card_draws_no_state_pill() {
            const many = []
            for (let i = 0; i < 12; ++i)
                many.push({ id: idOf(700 + i), title: "Game " + String.fromCharCode(65 + i), system: "psx", available: false })
            RomsManage.mockPut(many)
            const app = systemsApp()
            const grid = openSystem(app, "psx")
            tryCompare(grid, "count", 13)
            const card = (i) => child(app, "entryCard_" + idOf(700 + i))
            const pill = (i) => findChild(card(i), "artCardPill")
            verify(pill(0).visible && pill(5).visible)
            verify(!pill(6).visible && !pill(11).visible, "the row under them peeks")
            compare(card(6).Accessible.name, "Game G, Unavailable", "its state is still said")
            press(Qt.Key_Down)
            tryVerify(() => pill(6).visible && pill(11).visible, 2000)
        }

        // Releases the held OpenArt call once all `cards` covers wait, and after their answers checks the calls (RUY-2188):
        // the first takes what had asked by then, one more for each 16 of the rest, and no cover twice. However slowly the
        // cards are made, the number follows from that rule. Returns the ids asked for.
        function releaseArtCall(cards) {
            tryVerify(() => RomsManage.mockArtState().waiting === cards, 20000,
                      cards + " covers asked for, waiting: " + RomsManage.mockArtState().waiting)
            RomsManage.mockHold("OpenArt", false)
            tryVerify(() => RomsManage.mockArtState().waiting === 0, 20000, "every cover is answered")
            const calls = RomsManage.mockArtState().calls
            compare(calls.length, 1 + Math.ceil((cards - calls[0].length) / 16), "calls of " + calls.map(ids => ids.length))
            const asked = calls.reduce((all, ids) => all.concat(ids), [])
            compare(asked.length, cards, "no cover is asked for twice")
            compare(new Set(asked).size, cards)
            return asked
        }

        function imageOf(card) {
            return findChild(card, "artImage")
        }

        // The card's AppArt.
        function artOf(card) {
            return imageOf(card).parent
        }

        // Waits until a card's picture has come (`shown`) or failed, and checks what the card draws.
        function verifyCover(card, shown, label) {
            tryCompare(imageOf(card), "status", shown ? Image.Ready : Image.Error, 5000, label)
            compare(findChild(card, "artMonogram").visible, !shown, label + ": the letter only without a cover")
        }

        // The entry's box art from the door's record (its `art` token), whatever its shape; an entry without one keeps the
        // letter and asks for nothing. The focused card's glow takes the picture's colour.
        function test_a_games_card_shows_its_box_art() {
            const token = "sys1"                                      // another one for each test: Qt Quick keeps the pictures of a URL
            // Four covers: with fewer, one call per card would look like the rule.
            const covers = [gamma, idOf(60), idOf(65), idOf(66)]
            RomsManage.mockPut([{ id: gamma, art: token }, { id: idOf(60), title: "Wide", system: "psx", art: token },
                                { id: idOf(65), title: "Third", system: "psx", art: token },
                                { id: idOf(66), title: "Fourth", system: "psx", art: token },
                                { id: idOf(61), title: "Bare", system: "psx" }])
            RomsManage.mockArt(idOf(60), "300x200")
            const app = systemsApp()
            RomsManage.mockHold("OpenArt", true)
            const grid = openSystem(app, "psx")
            tryCompare(grid, "count", 5)
            compare(releaseArtCall(4).slice().sort(), covers.slice().sort(), "none for the bare one")
            const wide = child(app, "entryCard_" + idOf(60))
            const card = child(app, "entryCard_" + gamma)
            verifyCover(card, true, "a cover")
            verifyCover(wide, true, "a wide cover")
            compare(artOf(wide).fitted, false, "it fills its card")
            const bare = child(app, "entryCard_" + idOf(61))
            compare(bare.picture, "")
            verify(findChild(bare, "artMonogram").visible)
            grid.currentIndex = grid.indexOfKey("entryId", gamma)
            tryVerify(() => card.focused && artOf(card).sampled, 5000, "the glow has the picture's colour")
        }

        // The cover comes from every reading of the list: a renamed game keeps it (the same URL, no second call), a new token
        // is the new picture, and the focus stays on its card.
        function test_a_cover_survives_the_next_reading() {
            RomsManage.mockPut([{ id: gamma, art: "sys2" }])
            const app = systemsApp()
            const grid = openSystem(app, "psx")
            const card = child(app, "entryCard_" + gamma)
            verifyCover(card, true, "opened")
            const url = card.picture
            entriesSpy.clear()
            RomsManage.mockPut([{ id: idOf(62), title: "Another", system: "psx" }])   // read again; gamma is not named
            tryCompare(grid, "count", 2)
            compare(card.picture, url)
            compare(imageOf(card).status, Image.Ready, "it never left the card")
            compare(RomsManage.mockArtState().calls.length, 1)
            RomsManage.mockPut([{ id: gamma, art: "sys2b" }])
            tryVerify(() => card.picture !== url && card.picture !== "")
            verifyCover(card, true, "the new cover")
            compare(child(app, "entryCard_" + gamma), card, "the same card")
            verify(grid.activeFocus)
        }

        // A cover the console could not give is asked for again when the page has read its list again, on the same card; a cover
        // that is there is not.
        function test_a_reading_in_place_asks_again_for_a_missing_cover() {
            RomsManage.mockPut([{ id: gamma, art: "sys3" }, { id: idOf(63), title: "There", system: "psx", art: "sys3" }])
            RomsManage.mockArt(gamma, "left-out")
            const app = systemsApp()
            openSystem(app, "psx")
            const card = child(app, "entryCard_" + gamma)
            const there = child(app, "entryCard_" + idOf(63))
            verifyCover(card, false, "left out")
            verifyCover(there, true, "there")
            const url = there.picture
            const asked = RomsManage.mockArtState().calls.length      // one or two: this test's rule is what comes after
            RomsManage.mockArt(gamma, "")
            RomsManage.mockPut([{ id: idOf(64), title: "Another", system: "psx" }])
            verifyCover(card, true, "after the reading")
            compare(child(app, "entryCard_" + gamma), card, "the same card")
            compare(there.picture, url)
            const calls = RomsManage.mockArtState().calls
            compare(calls.length, asked + 1)
            compare(calls[asked], [gamma])
        }

        // Delete downloaded artwork takes the covers off an open page (the entries stay, the focus too).
        function test_deleted_artwork_leaves_the_letters() {
            RomsManage.mockPut([{ id: gamma, art: "sys4" }])
            const app = systemsApp()
            const grid = openSystem(app, "psx")
            const card = child(app, "entryCard_" + gamma)
            verifyCover(card, true, "opened")
            RomsManage.deleteArtwork()
            tryCompare(card, "picture", "")
            verify(findChild(card, "artMonogram").visible)
            compare(grid.count, 1)
            verify(card.focused)
        }

        // What the covers of a system of 40 games cost: one ListEntries, and OpenArt calls of 16 ids for the cards that
        // exist, one after the other (releaseArtCall); the rest when the grid gets there.
        function test_what_the_covers_of_forty_games_cost() {
            seedMany("sys5")
            const app = systemsApp()
            RomsManage.mockHold("OpenArt", true)
            const grid = openSystem(app, "psx")
            compare(grid.count, 41)
            const cards = () => grid.contentItem.children.filter(c => c.objectName.startsWith("entryCard_"))
            releaseArtCall(17)     // the row in view, the one that peeks and Qt's spare one: 18 cards, Gamma Saga without art
            tryVerify(() => cards().length > 0 && cards().every(c => c.picture === "" || imageOf(c).status === Image.Ready), 5000)
            const made = cards().filter(c => c.picture !== "").length
            compare(made, 17, "each card once, no card that does not exist")
            compare(entriesSpy.count, 1)
        }

        function test_accept_pulses_the_card_data() { return [{ tag: "a tile", games: false }, { tag: "a game", games: true }] }
        function test_accept_pulses_the_card(data) {
            const app = systemsApp()
            const grid = data.games ? openSystem(app, "psx") : child(app, "systemsGrid")
            const pulse = findChild(grid.currentItem, "pulseAnimation")
            verify(!pulse.running)
            grid.accept()
            verify(pulse.running)
        }

        // The grid's first cell stands in line with the title, at every UI size, resolution and overscan.
        function verifyInLine(app, grid, label) {
            for (const [w, h] of [[1920, 1080], [1280, 720]]) {
                for (const area of [0, 0.05, 0.1]) {
                    for (const scale of [1, 1.25, 1.5, 2]) {
                        app.width = w
                        app.height = h
                        hooks.setSafeArea(area)
                        hooks.setUiScale(scale)
                        const title = child(app, "pageTitle").mapToItem(app, 0, 0).x
                        const at = label + " " + w + "x" + h + ", overscan " + area + ", scale " + scale
                        fuzzyCompare(title, w * area, 0.5, at + ": the title")
                        tryVerify(() => grid.itemAtIndex(0) && Math.abs(placeOf(app, grid, grid.itemAtIndex(0)).x - title) < 0.5, 2000, at)
                    }
                }
            }
            hooks.setUiScale(1)
            hooks.setSafeArea(0.05)
        }
        // Both grids start where the title does, at every UI size, resolution and overscan (04 §5.2 "Left edge").
        function test_the_grids_start_in_line_with_the_title() {
            const app = systemsApp()
            verifyInLine(app, child(app, "systemsGrid"), "systems")
            verifyInLine(app, openSystem(app, "psx"), "one system")
        }

        // A card: the title and, for a set, "2 discs" under it (the record's `discs`; in Turkish "2 disk"); never the
        // system's name, the page is titled with it; a one-disc game has no second line. A set is one card.
        function test_cards_say_the_discs_only() {
            const app = systemsApp()
            const grid = openSystem(app, "psx")
            compare(grid.count, 1, "a set is one card")
            const card = child(app, "entryCard_" + gamma)
            const detail = findChild(card, "artCardDetail")
            compare(findChild(card, "artCardTitle").text, "Gamma Saga")
            compare(detail.text, "2 discs")
            verify(detail.visible)
            hooks.setLanguage("tr")
            tryCompare(detail, "text", "2 disk")
            hooks.setLanguage("en")
            tryCompare(detail, "text", "2 discs")
            RomsManage.mockPut([{ id: gamma, discs: 1 }])
            tryCompare(detail, "text", "")
            verify(!detail.visible, "a one-disc game has no second line")
            RomsManage.mockPut([{ id: gamma, discs: 3 }])
            tryCompare(detail, "text", "3 discs")
        }

        // The pills: Unavailable (neutral) on an entry that is not available, Not identified (warning) on one that is not
        // identified, Unavailable wins; a set is one card and the incomplete set shows nothing of the missing member (that
        // is the game page's); no pill on a good entry.
        function test_the_pills() {
            const app = systemsApp()
            RomsManage.mockPut([{ id: gamma, available: false, missing: ["Gamma Saga (Disc 2).cue"] },
                                { id: idOf(21), title: "Pale Ghost", system: "psx", identified: false },
                                { id: idOf(22), title: "Both", system: "psx", identified: false, available: false },
                                { id: idOf(23), title: "Fine", system: "psx" }])
            const grid = openSystem(app, "psx")
            tryCompare(grid, "count", 4)
            const pill = (id) => findChild(child(app, "entryCard_" + id), "artCardPill")
            tryVerify(() => pill(gamma).visible, 2000)
            compare(pill(gamma).text, "Unavailable")
            compare(pill(gamma).kind, "neutral")
            compare(pill(idOf(21)).text, "Not identified")
            compare(pill(idOf(21)).kind, "warning")
            compare(pill(idOf(22)).text, "Unavailable", "unavailable wins over not identified")
            verify(!pill(idOf(23)).visible, "a good game has no pill")
            const detail = findChild(child(app, "entryCard_" + gamma), "artCardDetail").text
            verify(detail.indexOf("Disc 2") < 0 && detail.indexOf(".cue") < 0, "the card does not name the missing member")
            hooks.setLanguage("tr")
            tryCompare(pill(gamma), "text", "Erişilemiyor")
            compare(pill(idOf(21)).text, "Tanınmadı")
        }

        // A changed signal while a card is focused: the card of the id stays focused when entries come, change and go
        // around it; a removed focused card hands the focus to the next one, else the previous; the last entry gone
        // takes the page away and the Systems tab has the focus.
        function test_the_focus_follows_the_entry_through_changes() {
            RomsManage.mockPut([{ id: idOf(31), title: "Nes B", system: "nes" }, { id: idOf(32), title: "Nes C", system: "nes" }])
            const app = systemsApp()
            const grid = openSystem(app, "nes")                       // Alpha Quest, Nes B, Nes C, unknown-dump
            compare(grid.count, 4)
            grid.currentIndex = 1
            compare(grid.currentKey("entryId"), idOf(31))
            const card = child(app, "entryCard_" + idOf(31))

            RomsManage.mockPut([{ id: idOf(33), title: "AAA first", system: "nes" }])    // sorts before everything
            tryCompare(grid, "count", 5)
            compare(grid.currentKey("entryId"), idOf(31), "an entry added before it did not take the focus")
            compare(grid.currentIndex, 2)
            verify(grid.activeFocus)
            compare(child(app, "entryCard_" + idOf(31)), card, "the card was not rebuilt")

            RomsManage.mockPut([{ id: idOf(31), title: "Nes B renamed" }])
            tryCompare(findChild(card, "artCardTitle"), "text", "Nes B renamed")
            compare(grid.currentKey("entryId"), idOf(31))
            compare(child(app, "entryCard_" + idOf(31)), card, "a changed entry keeps its card")

            RomsManage.mockRemove([idOf(31)])                        // the focused card goes: the next takes the focus
            tryCompare(grid, "count", 4)
            compare(grid.currentKey("entryId"), idOf(32))
            compare(grid.currentIndex, 2)

            grid.currentIndex = 3
            compare(grid.currentKey("entryId"), dump)
            RomsManage.mockRemove([dump])                            // the last card goes: the previous one
            tryCompare(grid, "count", 3)
            compare(grid.currentKey("entryId"), idOf(32))
            compare(grid.currentIndex, 2)

            RomsManage.mockRemove([idOf(32), idOf(33), alpha])        // the last entry gone
            tryCompare(app, "pushed", false)
            tryVerify(() => child(app, "systemsGrid").activeFocus, 2000, "the Systems tab has the focus")
            compare(child(app, "systemsGrid").currentKey("systemId"), "nes", "the tile of the emptied system stays, focused")
            compare(child(app, "systemsGrid").currentIndex, 2, "behind the systems that hold a game")
        }

        // The last entry of a system gone: the tab has its focus on the system's tile (it stays, "0 games", behind the
        // used ones), and the page is gone, with the game page over it too.
        function test_the_last_entry_gone_takes_pages_over_it_away() {
            const app = systemsApp()
            openSystem(app, "psx")
            press(Qt.Key_Return)                                      // the game page over the system
            tryVerify(() => app.stack.length === 3)
            RomsManage.mockRemove([gamma])
            tryVerify(() => app.stack.length === 1, 2000, "the system page and the game over it are gone")
            compare(app.page.title, "Systems")
            tryVerify(() => child(app, "systemsGrid").activeFocus, 2000)
            compare(child(app, "systemsGrid").count, 3, "no tile left")
            compare(child(app, "systemsGrid").currentKey("systemId"), "psx")
            tryCompare(child(app, "systemsGrid").items.get(2), "count", 0)
        }

        // Accept on a card opens the game page over the system with the entry's id and title; a held A opens it once; B
        // returns to the same card.
        function test_a_opens_the_game_and_back_returns_to_the_card() {
            const app = systemsApp()
            const grid = openSystem(app, "nes")
            press(Qt.Key_Right)
            const id = grid.currentKey("entryId")
            keySender.hold(host.Window.window, Qt.Key_Return, 6)
            tryVerify(() => app.stack.length === 3)
            wait(50)
            compare(app.stack.length, 3, "the repeats opened nothing more")
            compare(app.page.entryId, id)
            compare(app.page.title, "unknown-dump")
            press(Qt.Key_Escape)
            compare(app.stack.length, 2)
            tryVerify(() => grid.activeFocus)
            compare(grid.currentKey("entryId"), id, "B returns to the card the game was opened from")
        }

        // ---- before the first answer (RUY-1609) --------------------------------------------------------

        // The Nintendo system's page pushed while the door's ListEntries reply is held: the page is there, no answer yet.
        function openHeld(app) {
            RomsManage.mockHold("ListEntries", true)
            press(Qt.Key_Return)
            tryCompare(app, "pushed", true)
            verify(!app.page.games.loaded, "no answer has come")
            return child(app, "entriesGrid")
        }

        function release() {
            RomsManage.mockHold("ListEntries", false)
        }

        // The hint bar has no A before the first answer (there is no card to open) and has it after.
        function test_the_hint_bar_has_no_a_before_the_first_answer() {
            const app = systemsApp()
            openHeld(app)
            compare(hintTexts(app).join("|"), "Back|Tabs")
            compare(app.page.condition, "ready", "the page is no state panel: the cards come")
            release()
            tryCompare(app.page.games, "loaded", true)
            compare(hintTexts(app).join("|"), "Details|Back|Tabs")
        }

        // A before the first answer opens nothing, now or when the answer comes.
        function test_a_before_the_first_answer_opens_nothing() {
            const app = systemsApp()
            const grid = openHeld(app)
            press(Qt.Key_Return)
            compare(app.stack.length, 2)
            release()
            tryCompare(grid, "count", 2)
            compare(app.stack.length, 2, "no game was opened, now or by the late answer")
            tryVerify(() => grid.activeFocus)
            press(Qt.Key_Return)
            tryCompare(app.stack, "length", 3)
        }

        // The player waited on the page: the first card takes the focus when the answer comes.
        function test_the_focus_lands_on_the_first_card_when_the_answer_comes() {
            const app = systemsApp()
            const grid = openHeld(app)
            release()
            tryCompare(grid, "count", 2)
            tryVerify(() => grid.activeFocus, 2000, "the grid has the focus")
            compare(grid.currentIndex, 0)
            compare(grid.currentKey("entryId"), alpha)
        }

        // The player went up to the tab pill during the wait: the answer leaves the focus there; Down brings it to the
        // first card.
        function test_the_pill_keeps_the_focus_when_the_answer_comes() {
            const app = systemsApp()
            const grid = openHeld(app)
            const pill = child(app, "tabBar")
            tryVerify(() => grid.activeFocus, 2000, "the page waits with the focus on its (empty) grid")
            press(Qt.Key_Up)
            press(Qt.Key_Up)
            tryVerify(() => pill.activeFocus, 2000, "Up goes to the row, then to the pill")
            release()
            tryCompare(grid, "count", 2)
            wait(50)
            verify(pill.activeFocus, "the answer took no focus from the pill")
            verify(!grid.activeFocus)
            press(Qt.Key_Down)
            verify(child(app, "defaultAppRow").activeFocus, "back where the focus left")
            press(Qt.Key_Down)
            tryVerify(() => grid.activeFocus, 2000)
            compare(grid.currentKey("entryId"), alpha)
        }

        // The system's last game went before its first answer came: the held answer still has it (a card), and the reload
        // the signal asks for is empty, so the page takes itself away as it does for a later change (the frame lands on the
        // Systems tab, the tile of the system stays, "0 games", last, and keeps the focus).
        function test_a_system_emptied_before_its_first_answer_takes_the_page_away() {
            const app = systemsApp()
            const tiles = child(app, "systemsGrid")
            tiles.currentIndex = tiles.indexOfKey("systemId", "psx")
            openHeld(app)
            RomsManage.mockRemove([gamma])                            // the reload it asks for answers empty
            release()
            tryVerify(() => app.stack.length === 1, 2000, "the empty page is gone")
            compare(app.page.title, "Systems")
            tryVerify(() => tiles.activeFocus, 2000, "the tiles have the focus")
            tryCompare(tiles, "count", 3, 2000, "no tile left")
            compare(tiles.currentKey("systemId"), "psx", "the tile of the emptied system keeps the focus")
            tryCompare(tiles.items.get(2), "count", 0)
        }

        // A failing answer is the failed state as ever, hints and Try again included.
        function test_a_failed_first_answer_is_the_failed_state() {
            const app = systemsApp()
            RomsManage.mockFail("ListEntries", "failed")             // the call fails; its answer is held
            openHeld(app)
            release()
            tryCompare(app.page, "condition", "failed")
            tryVerify(() => findChild(app.page, "stateButton").activeFocus, 2000, "Try again is focused")
            compare(hintTexts(app).join("|"), "Try again|Back|Tabs")
            compare(findChild(app.page, "stateSentence").text, "ROM Manager can't load these games.")
        }

        // ---- paging at the door's 500 ----------------------------------------------------------------

        // 702 games in one system: the first page is 500, the next is read when the focus is within a row of the end, no
        // card twice, the order the door's (title, id).
        function test_paging_at_the_door_limit() {
            const many = []
            for (let i = 0; i < 700; ++i)
                many.push({ id: idOf(1000 + i), title: "Bulk " + String(i).padStart(4, "0"), system: "nes" })
            RomsManage.mockPut(many)
            const app = systemsApp()
            const grid = openSystem(app, "nes")
            compare(grid.count, 500, "the first page")
            compare(entriesSpy.count, 1)
            compare(entriesSpy.signalArguments[0][2].length, 500)
            grid.currentIndex = 400
            wait(50)
            compare(entriesSpy.count, 1, "the focus is far from the end: no second page")
            grid.currentIndex = 492                                   // more than a row of 6 from the end: 7 left
            wait(50)
            compare(entriesSpy.count, 1)
            grid.currentIndex = 497                                   // within a row of the end
            tryCompare(entriesSpy, "count", 2)
            tryCompare(grid, "count", 702)
            const ids = []
            for (let i = 0; i < grid.count; ++i)
                ids.push(grid.items.get(i).entryId)
            compare(new Set(ids).size, 702, "no card twice")
            compare(grid.items.get(0).title, "Alpha Quest")
            compare(grid.items.get(499).title, "Bulk 0498")
            compare(grid.items.get(500).title, "Bulk 0499", "the next page continues in the door's order")
            compare(grid.currentKey("entryId"), ids[497], "the focus stayed on its card")
            wait(50)
            compare(entriesSpy.count, 2, "the last page was short: nothing more is asked")
            grid.currentIndex = 701
            wait(50)
            compare(entriesSpy.count, 2)

            // A change reads the whole loaded range again, page by page (the door answers 500 at most): two calls.
            RomsManage.mockPut([{ id: idOf(1000), title: "Bulk 0000 renamed" }])
            tryCompare(entriesSpy, "count", 4)
            compare(entriesSpy.signalArguments[2][2].length, 500)
            compare(entriesSpy.signalArguments[3][2].length, 202, "all of it again")
            wait(50)
            compare(entriesSpy.count, 4)
            compare(grid.count, 702)
            compare(grid.currentKey("entryId"), ids[701], "the focus stayed on its card through the reload")
        }

        // A game added while the next page is on its way shifts the pages by one: the cards the first page ended with come again
        // in the reply, and no card is made twice.
        function test_a_page_that_overlaps_the_loaded_ones_makes_no_card_twice() {
            const many = []
            for (let i = 0; i < 700; ++i)
                many.push({ id: idOf(1000 + i), title: "Bulk " + String(i).padStart(4, "0"), system: "nes" })
            RomsManage.mockPut(many)
            const app = systemsApp()
            const grid = openSystem(app, "nes")
            compare(grid.count, 500)
            const games = app.page.games
            grid.currentIndex = 497
            verify(games.call !== 0, "the next page is asked")
            const row = (i) => ({ id: grid.items.get(i).entryId, title: grid.items.get(i).title, discs: 1, available: true, identified: true })
            RomsManage.listEntriesFinished(games.call, "ok", [row(498), row(499),
                { id: idOf(5000), title: "Zzz new", discs: 1, available: true, identified: true }])
            tryCompare(grid, "count", 501)
            const ids = []
            for (let i = 0; i < grid.count; ++i)
                ids.push(grid.items.get(i).entryId)
            compare(new Set(ids).size, 501, "no card twice")
            compare(ids[500], idOf(5000))
        }

        // A burst of EntriesChanged (an import, then the identification's passes one after the other) is one read, made when
        // the signals have been quiet; the reply of the call that was open when the burst began is taken, not superseded
        // by a read per signal.
        function test_a_burst_of_changes_is_one_read_and_a_reply_in_it_is_taken() {
            const app = systemsApp()
            openHeld(app)                                             // the first ListEntries is on its way, held
            const games = app.page.games
            const first = games.call
            verify(first !== 0)
            for (let i = 0; i < 25; ++i)
                RomsManage.entriesChanged([], [], [])
            compare(games.call, first, "no read was made for the signals")
            release()                                                 // the reply comes in the middle of the burst
            tryCompare(games, "loaded", true, 2000, "the reply to the call before the burst was taken")
            compare(games.list.length, 2)
            for (let i = 0; i < 25; ++i)
                RomsManage.entriesChanged([], [], [])
            compare(games.call, 0, "still no read: the signals have not been quiet")
            tryCompare(entriesSpy, "count", 2, 2000, "one read after the quiet")
            wait(3 * games.quiet)
            compare(entriesSpy.count, 2, "one read for all 50 signals")
        }

        // A reply for an older call than the newest is dropped, whatever it says.
        function test_a_late_page_reply_is_dropped() {
            const app = systemsApp()
            const grid = openSystem(app, "nes")
            compare(grid.count, 2)
            const old = entriesSpy.signalArguments[0][0]
            RomsManage.mockPut([{ id: idOf(41), title: "Newest", system: "nes" }])
            tryCompare(grid, "count", 3)
            RomsManage.listEntriesFinished(old, "ok", [])             // the first answer arrives again, late
            compare(grid.count, 3, "an old answer replaced nothing")
            RomsManage.listEntriesFinished(old, "failed", [])
            compare(app.page.condition, "ready", "and an old failure changed nothing")
        }

        // ---- the system page's errors ----------------------------------------------------------------

        // ListEntries failing: this page's sentence, the status word, Try again focused; Try again reads again and a good
        // answer brings the cards back with the focus on the first; B returns to the Systems tab.
        function test_failed_entries_show_the_pages_own_sentence_and_try_again() {
            const app = systemsApp()
            RomsManage.mockFail("ListEntries", "failed")
            press(Qt.Key_Return)
            tryCompare(app, "pushed", true)
            tryCompare(app.page, "condition", "failed")
            const button = findChild(app.page, "stateButton")
            tryVerify(() => button.activeFocus, 2000, "Try again is focused")
            compare(findChild(app.page, "stateSentence").text, "ROM Manager can't load these games.")
            compare(findChild(app.page, "stateDetail").text, "Details: failed")
            compare(button.text, "Try again")
            compare(hintTexts(app).join("|"), "Try again|Back|Tabs")
            hooks.setLanguage("tr")
            tryCompare(findChild(app.page, "stateSentence"), "text", "ROM Yöneticisi bu oyunları yükleyemiyor.")
            hooks.setLanguage("en")

            const asked = entriesSpy.count
            const listed = systemsSpy.count
            press(Qt.Key_Return)                                      // still failing
            tryCompare(entriesSpy, "count", asked + 1)
            compare(systemsSpy.count, listed + 1, "Try again reads the library again too")
            compare(app.page.condition, "failed")
            RomsManage.mockFail("ListEntries", "")
            press(Qt.Key_Return)
            tryCompare(app.page, "condition", "ready")
            const grid = child(app, "entriesGrid")
            tryVerify(() => grid.activeFocus, 2000)
            compare(grid.currentIndex, 0)
            compare(grid.count, 2)

            RomsManage.mockFail("ListEntries", "failed")
            press(Qt.Key_Escape)
            compare(app.stack.length, 1)
            compare(app.page.condition, "ready", "the Systems tab is no failed state: it needs no ListEntries")
        }

        // A re-read that is refused covers no game and gives the next page's read up until it is made again, by itself.
        function test_a_refused_re_read_keeps_the_games_data() {
            return [{ tag: "rate-limited" }, { tag: "failed" }]
        }
        function test_a_refused_re_read_keeps_the_games(data) {
            const app = systemsApp()
            const grid = openSystem(app, "nes")
            compare(grid.count, 2)
            const games = app.page.games
            RomsManage.mockFail("ListEntries", data.tag)
            RomsManage.mockPut([{ id: idOf(61), title: "New one", system: "nes" }])
            tryCompare(games, "status", data.tag)
            compare([app.page.condition, grid.count], ["ready", 2])
            verify(grid.activeFocus)
            games.more = true
            games.loadMore()
            compare(games.call, 0, "nothing is asked before the retry")
            RomsManage.mockFail("ListEntries", "")
            tryCompare(grid, "count", 3, 5000, "the retry")
            verify(grid.activeFocus)
        }

        // The tab roots keep their own sentence.
        function test_the_tab_roots_keep_the_library_sentence() {
            RomsManage.mockFail("ListSystems", "failed")
            const app = makeApp()
            compare(child(app, "stateSentence").text, "ROM Manager can't reach your game library.")
        }

        // The door turning the profile away mid-session: the page is the not-allowed panel and the focus rests on the pill.
        function test_not_allowed_mid_session_returns_the_page_to_the_panel() {
            const app = systemsApp()
            const grid = openSystem(app, "nes")
            RomsManage.mockFail("ListEntries", "not-allowed")
            RomsManage.mockPut([{ id: idOf(51), title: "Another", system: "nes" }])
            tryCompare(app.page, "condition", "not-allowed")
            compare(findChild(app.page, "stateSentence").text, "This profile can't use ROM Manager.")
            tryVerify(() => child(app, "tabBar").activeFocus, 2000, "no stop: the focus rests on the pill")
            verify(!grid.visible)
        }

        // ---- Turkish --------------------------------------------------------------------------------

        function test_the_tab_speaks_turkish() {
            const app = systemsApp()
            hooks.setLanguage("tr")
            tryCompare(app.page, "title", "Sistemler")
            tryVerify(() => findChild(app, "systemTile_nes") !== null)
            compare(findChild(findChild(app, "systemTile_nes"), "artCardDetail").text, "2 oyun")
            compare(findChild(findChild(app, "systemTile_psx"), "artCardDetail").text, "1 oyun")
            compare(hintTexts(app).join("|"), "Aç|Sekmeler")
        }

        // ---- the shots -------------------------------------------------------------------------------

        // A PlayStation shelf with a two-disc set among single games and a set with a disc on a drive that is away: its card
        // says Unavailable (the shots' Rm-grid-set).
        function seedSet() {
            const titles = ["Super Mario Land", "Ridge Racer", "Tetris", "Metroid", "Zelda", "Sonic", "Doom", "Pilotwings", "Contra"]
            RomsManage.mockPut(titles.map((title, i) => ({ id: idOf(200 + i), title: title, system: "psx" }))
                .concat([{ id: gamma, title: "Lanternfall", discs: 2 },
                         { id: idOf(209), title: "Moonlit Court", system: "psx", discs: 2, available: false, missing: ["Moonlit Court (Disc 2).cue"] }]))
        }

        // A system of 40 games: the shot scrolled to its second row.
        function seedMany(art) {
            const words = ["Harbour", "Lantern", "Orchard", "Meridian", "Copper", "Winter", "Signal", "Velvet"]
            const many = []
            for (let i = 0; i < 40; ++i)
                many.push({ id: idOf(400 + i), title: words[i % 8] + " " + words[(i * 3 + 1) % 8] + " " + (i + 1), system: "psx", art: art ?? "" })
            RomsManage.mockPut(many)
        }

        // A shelf with box art of the shapes the catalogues have (a jewel case, a cartridge box lying and standing, a tall one),
        // a game without any and an incomplete set.
        function seedCovers() {
            const shapes = ["600x900", "600x600", "600x420", "420x600", "300x600", "-", "560x640", "600x400", "600x900", "600x340"]
            const titles = ["Night Garden", "Rustbelt", "Hollow Sun", "Quiet Harbour", "Paper Moon", "Glass Orchard", "Stone Ferry", "Last Lamp", "Amber Tide", "Tin Parade"]
            RomsManage.mockPut(titles.map((title, i) => ({ id: idOf(500 + i), title: title, system: "psx", art: shapes[i] === "-" ? "" : "shot" + i }))
                .concat([{ id: gamma, title: "Lanternfall", discs: 2, art: "shot10", available: false, missing: ["Lanternfall (Disc 2).cue"] }]))
            shapes.forEach((shape, i) => RomsManage.mockArt(idOf(500 + i), shape))
        }

        // The same with an incomplete set and a game with no match (Rm-grid-gone).
        function seedGone() {
            const titles = ["Night Garden", "Rustbelt", "Hollow Sun", "Quiet Harbour", "Paper Moon", "Glass Orchard", "Stone Ferry", "Last Lamp"]
            RomsManage.mockPut(titles.map((title, i) => ({ id: idOf(300 + i), title: title, system: "psx" })).concat([
                { id: gamma, title: "Lanternfall", available: false, discs: 2, missing: ["Lanternfall (Disc 2).cue"] },
                { id: idOf(308), title: "Pale Ghost", system: "psx", identified: false }]))
        }

        // Ten systems for the Systems shot (a library of the size a player has).
        function shotSystems() {
            const names = ["PlayStation", "Super Nintendo", "Mega Drive", "Game Boy", "Nintendo 64", "Saturn", "Dreamcast", "NES", "Atari 2600", "Neo Geo"]
            return names.map((name, i) => ({ id: "sys" + i, name: name, entries: 214 - i * 19, bytes: 1e9 }))
        }

        // Seven systems, three of them with no game (RUY-1890): the tab's second row has a used tile and the dimmed empty ones.
        function shotEmptySystems() {
            const names = [["PlayStation", 214], ["Super Nintendo", 195], ["Mega Drive", 176], ["Game Boy", 157], ["Saturn", 138],
                           ["32X", 0], ["Atari Jaguar", 0], ["Vectrex", 0]]
            return names.map((n, i) => ({ id: "sys" + i, name: n[0], entries: n[1], bytes: 1e9 * (n[1] > 0 ? 1 : 0) }))
        }

        // The Systems tab (Rm-sys) and with systems that hold no game (Rm-sys-empty), the page of a system with no game
        // (Rm-grid-empty), a set card in a grid beside an incomplete set (Rm-grid-set), one with box art (Rm-grid-covers), one with two versions of a long name (grid-versions), a grid with an incomplete
        // set and an unidentified game (Rm-grid-gone) and a system page whose ListEntries failed (Rm-grid-failed), EN and TR
        // at 1080p and 720p. One app per size and setup, the language switched
        // under it.
        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const setups = [
                { name: "systems", prepare: () => {} },
                { name: "systems-empty", prepare: () => {} },
                { name: "grid-empty", prepare: () => RomsManage.mockSetSystems([{ id: "psx", name: "PlayStation" }, { id: "x32", name: "32X" }]) },
                { name: "grid-set", prepare: () => seedSet() },
                { name: "grid-gone", prepare: () => seedGone() },
                { name: "grid-many", prepare: () => seedMany() },
                { name: "grid-covers", prepare: () => seedCovers() },
                { name: "grid-versions", prepare: () => { seedCovers(); seedVersions() } },
                { name: "grid-failed", prepare: () => RomsManage.mockFail("ListEntries", "failed") },
                // The "Default app" row's states, the focus on it.
                { name: "row-app", prepare: () => { seedSet(); RomsManage.mockSetApps("system:psx", ["DuckStation", "Beetle PSX"], "DuckStation") } },
                { name: "row-choose", prepare: () => { seedSet(); RomsManage.mockSetApps("system:psx", ["DuckStation", "Beetle PSX"]) } },
                { name: "row-none", prepare: () => { seedSet(); RomsManage.mockSetApps("system:psx", []) } },
                { name: "row-failed", prepare: () => { seedSet(); RomsManage.mockFail("DefaultApp", "failed") } },
                { name: "row-refused", prepare: () => { seedSet(); RomsManage.mockFail("ChooseDefaultApp", "busy") } }
            ]
            for (const size of [{ w: 1920, h: 1080, tag: "1080" }, { w: 1280, h: 720, tag: "720" },
                                { w: 1920, h: 1080, tag: "ui125-1080", scale: 1.25, only: ["systems", "grid-set", "grid-many", "grid-covers", "grid-versions", "row-app", "row-none", "row-refused"] },
                                { w: 1920, h: 1080, tag: "ui150-1080", scale: 1.5, only: ["grid-versions", "row-refused"] },
                                { w: 1920, h: 1080, tag: "ui200-1080", scale: 2, only: ["grid-versions", "row-refused"] }]) {
                for (const setup of setups.filter(s => !size.only || size.only.includes(s.name))) {
                    init()
                    hooks.setUiScale(size.scale ?? 1)
                    setup.prepare()
                    const app = makeApp(size.w, size.h)
                    const grid = child(app, "systemsGrid")
                    tryVerify(() => grid.activeFocus, 2000, setup.name + ": the tiles have the focus")
                    if (setup.name === "systems") {
                        answerSystems(app, shotSystems())
                        tryCompare(grid, "count", 10)
                        grid.currentIndex = 1
                    } else if (setup.name === "systems-empty") {
                        answerSystems(app, shotEmptySystems())
                        tryCompare(grid, "count", 8)
                        grid.currentIndex = 1
                    } else if (setup.name === "grid-empty") {
                        grid.currentIndex = grid.indexOfKey("systemId", "x32")
                        press(Qt.Key_Return)
                        tryCompare(app.page, "condition", "empty")
                        tryVerify(() => findChild(app.page, "stateButton").activeFocus, 2000, "the Import button is focused")
                    } else if (setup.name === "grid-failed") {
                        press(Qt.Key_Return)
                        tryCompare(app.page, "condition", "failed")
                        tryVerify(() => findChild(app.page, "stateButton").activeFocus, 2000, "Try again is focused")
                    } else {
                        openSystem(app, "psx")
                        tryVerify(() => child(app, "entriesGrid").count >= 2)
                        if (setup.name.startsWith("row-")) {
                            tryVerify(() => app.page.defaultApp.answer.status !== "")
                            press(Qt.Key_Up)
                            verify(child(app, "defaultAppRow").activeFocus)
                            if (setup.name === "row-refused") {
                                press(Qt.Key_Return)
                                tryVerify(() => child(app, "defaultAppRefusal").visible)
                            }
                        } else if (setup.name === "grid-set")
                            child(app, "entriesGrid").currentIndex = child(app, "entriesGrid").indexOfKey("entryId", gamma)
                        else if (setup.name === "grid-versions")
                            child(app, "entriesGrid").currentIndex = child(app, "entriesGrid").indexOfKey("entryId", idOf(size.scale === 1.5 ? 601 : 602))
                        else if (setup.name === "grid-many")
                            child(app, "entriesGrid").currentIndex = 8
                        else if (setup.name === "grid-covers") {
                            const grid = child(app, "entriesGrid")
                            const cards = () => grid.contentItem.children.filter(c => c.objectName.startsWith("entryCard_"))
                            tryVerify(() => cards().every(c => c.picture === "" || imageOf(c).status === Image.Ready), 5000, "the covers are there")
                            grid.currentIndex = grid.indexOfKey("entryId", idOf(502))
                            tryVerify(() => artOf(grid.currentItem).sampled, 5000)
                        }
                    }
                    for (const lang of ["en", "tr"]) {
                        hooks.setLanguage(lang)
                        wait(250)                                    // the card glide and the focus ring settle
                        grabImage(app).save(shotsDir + "/rommanager-" + setup.name + "-" + lang + "-" + size.tag + ".png")
                    }
                    app.destroy()
                    wait(50)
                }
            }
        }
    }
}
