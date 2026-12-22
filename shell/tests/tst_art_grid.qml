import QtQuick
import QtTest
import RuyaShell

// The scroll rule of the art grid of the Games and Apps pages (RUY-1336, 04 §5): the grid scrolls by whole rows, just far
// enough that the focused card (and so its caption, at its foot) lies above the Shell's hint shade; a card the clip or the
// shade cuts is drawn at `peekOpacity`, never the focused one. Measured on the real geometry (the card's, the caption's
// and the shade's rectangles in the Shell's coordinates) at 720p and 1080p, on both pages. And the cards of the two pages
// (RUY-1954, 04 §5.9): 2:3 covers on Games, 16:9 on Apps, their sizes and columns, and the cover that fits the room (else
// the 16:9 card). Signs in as "Ada" (p2).
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }
    // What Main.qml does under --reverse.
    Component {
        id: mirroredShellComponent
        Shell {
            anchors.fill: parent; version: "test"; focus: true
            LayoutMirroring.enabled: true
            LayoutMirroring.childrenInherit: true
        }
    }

    TestCase {
        id: tc
        name: "ArtGrid"
        when: windowShown

        property Shell shell: null

        function find(name) { return findChild(tc.shell, name) }

        function size(w, h) {
            host.width = w
            host.height = h
        }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
        }

        function cleanup() {
            size(1280, 720)
            DeviceSettings.theme = "dreamglass"
            DeviceSettings.overscan = 0.05
            DeviceSettings.language = "en"
            Display.setUiScale(0)
            Session.mockReset()
        }

        // Open the page of `section` ("games" or "apps") with the grid focused, in a library of `items` items.
        function start(scenario, items, section, component) {
            Library.resetMockForTests(scenario)
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(component ?? shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            tryVerify(() => find("profileList").activeFocus, 2000, "picker has focus on start")
            keyClick(tc.shell.LayoutMirroring.enabled ? Qt.Key_Left : Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(Profiles, "activeProfile", "p2")
            tryVerify(() => find("homePlay").activeFocus, 2000, "Play takes focus after sign-in")
            tryVerify(() => Library.available)
            tryVerify(() => Library.items.length === items)
            keyClick(Qt.Key_PageDown)
            tryCompare(tc.shell, "currentPage", "games")
            if (section === "apps") {
                keyClick(Qt.Key_PageDown)
                tryCompare(tc.shell, "currentPage", "apps")
            }
            const grid = find(section + "Grid")
            tryVerify(() => grid.activeFocus && grid.count > 0, 2000, "the grid has focus")
            return grid
        }

        // Where the hint shade starts, in the Shell's coordinates: the top of its fade.
        function shadeTop() { return find("hintShade").mapToItem(null, 0, 0).y }

        // How many whole rows the grid is scrolled by (an integer or the grid is not on a whole row).
        function rowsScrolled(grid) { return (grid.contentY - grid.originY + grid.topMargin) / grid.cellHeight }

        function onWholeRow(grid) {
            const rows = rowsScrolled(grid)
            return Math.abs(rows - Math.round(rows)) < 0.001
        }

        function checkScrolledByWholeRows(grid, label) {
            verify(onWholeRow(grid), label + ": scrolled by " + rowsScrolled(grid) + " rows")
        }

        // The foot of a card's title as drawn, in the Shell's coordinates.
        function captionFoot(card) {
            const caption = findChild(card, "artCardTitle")
            return caption.mapToItem(null, 0, caption.height).y
        }

        // The focused card: whole, at full opacity, its caption above the fade of the shade.
        function checkFocusedClear(grid, label) {
            const card = grid.currentItem
            tryVerify(() => card.opacity === 1, 2000, label + ": the focused card is never drawn at peekOpacity")
            const bottom = captionFoot(card)
            verify(bottom <= shadeTop() + 0.5, label + ": the caption's foot " + bottom + " lies in the shade, which starts at " + shadeTop())
            const cardTop = card.mapToItem(null, 0, 0).y
            const gridTop = grid.mapToItem(null, 0, 0).y
            // A cover's focus growth (19 u, 04 §5.9) reaches into the glow room; a 16:9 card's (9 u) stays below it.
            verify(cardTop >= gridTop + (grid.coversShown ? 0 : grid.glowPadV) - 0.5, label + ": the card, as large as it is focused, is cut by the clip above")
            verify(card.y - grid.contentY >= grid.glowPadV - 0.5, label + ": the card's row starts in the glow room")
        }

        // Every other card is dim exactly when the clip above or the shade below cuts it.
        function checkPeekCards(grid, label) {
            const gridTop = grid.mapToItem(null, 0, 0).y
            for (let i = 0; i < grid.count; ++i) {
                if (i === grid.currentIndex)
                    continue
                const card = findChild(grid, grid.cardPrefix + grid.ids[i])
                if (!card)
                    continue                            // a card outside the loaded range is not drawn
                const top = card.mapToItem(null, 0, 0).y
                const bottom = top + card.height
                const cut = top < gridTop + grid.glowPadV - 1 || bottom > shadeTop() + 1
                tryCompare(card, "opacity", cut ? Theme.peekOpacity : 1, 2000, label + ": card " + i + (cut ? " is cut" : " is whole"))
            }
        }

        // Down to the last row and back Up to the first, checking every step.
        function walk(grid, label, needsScroll) {
            const rows = Math.ceil(grid.count / grid.columns)
            verify(rows >= 3, label + ": the library has " + rows + " rows, the test needs three")
            checkFocusedClear(grid, label + " row 0")
            checkScrolledByWholeRows(grid, label + " row 0")
            for (let r = 1; r < rows; ++r) {
                keyClick(Qt.Key_Down)
                compare(grid.currentIndex, r * grid.columns, label + ": Down goes one row")
                verify(grid.activeFocus, label + ": the grid keeps focus")
                checkFocusedClear(grid, label + " down to row " + r)
                checkScrolledByWholeRows(grid, label + " down to row " + r)
                checkPeekCards(grid, label + " down to row " + r)
            }
            if (needsScroll)
                verify(rowsScrolled(grid) > 0.5, label + ": the last row needed a scroll")
            for (let r = rows - 2; r >= 0; --r) {
                keyClick(Qt.Key_Up)
                compare(grid.currentIndex, r * grid.columns, label + ": Up goes one row")
                checkFocusedClear(grid, label + " up to row " + r)
                checkScrolledByWholeRows(grid, label + " up to row " + r)
                checkPeekCards(grid, label + " up to row " + r)
            }
            compare(rowsScrolled(grid), 0, label + ": back on the first row the grid is at rest")
        }

        // ---- the cards of a page and their sizes (04 §5.8 "Card sizes", §5.9) -----------------------------------

        // What the grid shows: `width` design px wide cards, 2:3 covers (their caption under them) or 16:9 art.
        function checkCards(grid, cover, width, columns, label) {
            tryVerify(() => grid.currentItem && Math.abs(grid.currentItem.width - width * grid.u) < 0.01, 2000,
                      label + ": cards are " + width + " wide")
            compare(grid.coversShown, cover, label)
            compare(grid.columns, columns, label + ": columns")
            const art = findChild(grid.currentItem, "artMonogram").parent
            fuzzyCompare(art.height, (cover ? width * 3 / 2 : width * 9 / 16) * grid.u, 0.01, label + ": the art's height")
            fuzzyCompare(grid.currentItem.height, art.height + (cover ? 72 * grid.u : 0), 0.01, label + ": the card's height")
            fuzzyCompare(grid.cellHeight, grid.currentItem.height + 24 * grid.u, 0.01, label + ": the pitch")
            const row = Math.floor(grid.currentIndex / columns) * columns       // the cursor's row: it is always laid out
            const at = i => grid.itemAtIndex(i)
            tryVerify(() => at(row) && at(row + columns - 1) && Math.abs(at(row + columns - 1).y - at(row).y) < 0.01, 2000, label + ": " + columns + " cards stand in a row")
        }

        function test_card_sizes_data() {
            return [{ tag: "720p", w: 1280, h: 720 }, { tag: "1080p", w: 1920, h: 1080 }]
        }

        function test_card_sizes(data) {
            size(data.w, data.h)
            const games = start("manygames", 18, "games")
            compare(games.cardSize, "medium")
            checkCards(games, true, 264, 6, "Games, medium")
            games.cardSize = "small"
            checkCards(games, true, 224, 7, "Games, small")
            games.cardSize = "large"
            checkCards(games, true, 264, 6, "Games has no large: medium")
        }

        function test_card_sizes_apps_data() { return test_card_sizes_data() }
        function test_card_sizes_apps(data) {
            size(data.w, data.h)
            const apps = start("apps", 19, "apps")
            checkCards(apps, false, 400, 4, "Apps, medium")
            apps.cardSize = "small"
            checkCards(apps, false, 320, 5, "Apps, small")
            apps.cardSize = "large"
            checkCards(apps, false, 544, 3, "Apps, large")
        }

        // The title of the page a grid is on.
        function titleOf(grid) {
            let page = grid.parent
            while (!findChild(page, "pageTitle"))
                page = page.parent
            return findChild(page, "pageTitle")
        }

        // The first card starts where the title does, the leftover width at the other side, at every UI size, resolution and
        // overscan (04 §5.2 "Left edge"); mirrored, it starts at the safe area's right edge.
        function test_the_grid_starts_at_the_edge_data() {
            return [{ tag: "games", section: "games", scenario: "manygames", items: 18 },
                    { tag: "apps", section: "apps", scenario: "apps", items: 19 },
                    { tag: "games-mirrored", section: "games", scenario: "manygames", items: 18, mirrored: true },
                    { tag: "apps-mirrored", section: "apps", scenario: "apps", items: 19, mirrored: true }]
        }
        function test_the_grid_starts_at_the_edge(data) {
            const grid = start(data.scenario, data.items, data.section, data.mirrored ? mirroredShellComponent : shellComponent)
            compare(grid.currentIndex, 0)
            for (const [w, h] of [[1920, 1080], [1280, 720]]) {
                for (const overscan of [0, 0.05, 0.1]) {
                    for (const scale of [100, 125, 150, 200]) {
                        size(w, h)
                        DeviceSettings.overscan = overscan
                        Display.setUiScale(scale)
                        tryCompare(Theme, "uiScale", scale / 100)
                        const at = w + "x" + h + ", overscan " + overscan + ", " + scale + " %"
                        // The card's place in the row, not mapped: the focused card is scaled.
                        const cardX = () => grid.mapToItem(tc.shell, 0, 0).x + grid.currentItem.x - grid.contentX
                        if (data.mirrored) {
                            tryVerify(() => grid.currentItem && Math.abs(cardX() + grid.currentItem.width - w * (1 - overscan)) < 0.5, 2000, at)
                        } else {
                            const titleX = () => titleOf(grid).mapToItem(tc.shell, 0, 0).x
                            tryVerify(() => Math.abs(titleX() - w * overscan) < 0.5, 2000, at + ": the title")
                            tryVerify(() => grid.currentItem && Math.abs(cardX() - titleX()) < 0.5, 2000, at)
                        }
                        // Its glow has its room inside the grid's clip.
                        const x = grid.currentItem.x - grid.contentX
                        verify(x >= grid.glowPad - 0.5 && x + grid.currentItem.width <= grid.width - grid.glowPad + 0.5, at + ": the glow room")
                    }
                }
            }
        }

        function test_games_small_scrolls_by_whole_rows() {
            size(1920, 1080)
            const grid = start("manygames", 18, "games")
            grid.cardSize = "small"
            tryCompare(grid, "columns", 7)
            walk(grid, "games small 1080p", true)
        }

        // Down onto a short last row lands on its last card, and Up from there goes one row up.
        function test_a_short_last_row_takes_the_focus() {
            size(1920, 1080)
            const grid = start("manygames", 18, "games")            // 6, 6 and 4 games
            compare(grid.count, 16)
            for (let i = 0; i < 5; ++i)
                keyClick(Qt.Key_Right)
            compare(grid.currentIndex, 5)
            keyClick(Qt.Key_Down)
            compare(grid.currentIndex, 11)
            keyClick(Qt.Key_Left)
            keyClick(Qt.Key_Left)
            keyClick(Qt.Key_Down)
            compare(grid.currentIndex, 15)
            checkFocusedClear(grid, "the last game")
            grid.focusNear(15)                                      // the cursor's place after an uninstall
            verify(grid.activeFocus)
            compare(grid.currentIndex, 15)
            keyClick(Qt.Key_Up)
            compare(grid.currentIndex, 9)
            checkFocusedClear(grid, "one row up")
        }

        // ---- the cover that fits the room (04 §5.9) --------------------------------------------------------------

        // Sets the overscan so that the grid's room for a card is `wanted` design px high.
        function setRoom(grid, wanted) {
            const room = () => (grid.clearBottom - grid.topMargin) / grid.u
            DeviceSettings.overscan = DeviceSettings.overscan + (room() - wanted) * grid.u / (2 * host.height)
            tryVerify(() => Math.abs(room() - wanted) < 1, 2000, "the room is " + wanted + " high, not " + room())
        }

        function test_a_cover_that_does_not_fit_gives_way() {
            size(1920, 1080)
            const grid = start("manygames", 18, "games")
            keyClick(Qt.Key_Down)
            const id = grid.ids[grid.currentIndex]
            checkCards(grid, true, 264, 6, "the default size")
            // A focused medium card needs 468 x 1.04 = 486.7, a small one 408 x 1.04 = 424.3.
            // The overscan narrows the place too, so the small cover has six columns here and the 16:9 card three.
            for (const [room, cover, width, columns] of [[489, true, 264, 6], [484, true, 224, 6], [427, true, 224, 6],
                                                         [422, false, 400, 3], [489, true, 264, 6]]) {
                setRoom(grid, room)
                const label = "room " + room
                checkCards(grid, cover, width, columns, label)
                compare(grid.ids[grid.currentIndex], id, label + ": the cursor stays on its game")
                verify(grid.activeFocus, label + ": and the focus on the grid")
                verify(grid.currentItem.focused, label + ": its card shows it")
                tryVerify(() => onWholeRow(grid), 2000, label + ": at rest on a whole row")
                // The page's layout follows the new safe area on the next frame (as after a resize, below).
                tryVerify(() => captionFoot(grid.currentItem) <= shadeTop() + 0.5, 2000, label + ": the caption settles above the shade")
                checkFocusedClear(grid, label)
            }
        }

        function test_a_larger_ui_size_keeps_the_caption_above_the_shade() {
            size(1920, 1080)
            Display.setUiScale(125)
            tryCompare(Theme, "uiScale", 1.25)
            const grid = start("manygames", 18, "games")
            checkCards(grid, false, 400, 3, "125 %")
            checkFocusedClear(grid, "125 %, the first row")
            keyClick(Qt.Key_Down)
            compare(grid.currentIndex, 3)
            checkFocusedClear(grid, "125 %, the second row")
        }

        function test_apps_720() {
            size(1280, 720)
            walk(start("apps", 19, "apps"), "apps 720p", false)
        }

        function test_apps_1080() {
            size(1920, 1080)
            walk(start("apps", 19, "apps"), "apps 1080p", false)
        }

        function test_games_720() {
            size(1280, 720)
            walk(start("manygames", 18, "games"), "games 720p", true)
        }

        function test_games_1080() {
            size(1920, 1080)
            walk(start("manygames", 18, "games"), "games 1080p", true)
        }

        // The window grows or shrinks under the focused card (a size change, a safe-area change): it stays clear.
        function test_a_resize_keeps_the_focused_card_clear() {
            size(1920, 1080)
            const grid = start("apps", 19, "apps")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            checkFocusedClear(grid, "1080p row 2")
            size(1280, 720)
            tryVerify(() => grid.height < 700, 2000, "the grid follows the window")
            tryVerify(() => captionFoot(grid.currentItem) <= shadeTop() + 0.5, 2000,
                      "the grid scrolls the card back above the shade")
            // The grid re-aligns after the resize (`onHeightChanged` -> Qt.callLater(scrollToCurrent)): until it has run, the
            // old contentY is read against the new row height (RUY-1383: "scrolled by 1.42 rows" under load).
            tryVerify(() => onWholeRow(grid), 2000, "the grid comes to rest on a whole row after the resize")
            checkFocusedClear(grid, "resized to 720p")
            checkScrolledByWholeRows(grid, "resized to 720p")
        }

        // A row whole in the clip but reaching into the fade of the shade is a peek row too: the safe area is set so that
        // the third row of the Apps grid ends 30 design px above the content's bottom edge, inside the shade's reach.
        function test_a_row_that_reaches_into_the_shade_is_a_peek() {
            size(1920, 1080)
            const grid = start("apps", 19, "apps")
            const rowBottom = grid.topMargin - grid.glowPadV + 2 * grid.cellHeight + grid.cardHeight   // in the content area
            const wanted = rowBottom + 30 * grid.u
            const contentHeight = () => grid.height - 2 * grid.glowPadV
            DeviceSettings.overscan = DeviceSettings.overscan + (contentHeight() - wanted) / (2 * host.height)
            tryVerify(() => Math.abs(contentHeight() - wanted) < 1, 2000, "the content area is " + wanted + " high")
            const cardName = grid.cardPrefix + grid.ids[2 * grid.columns]
            tryVerify(() => findChild(grid, cardName) !== null, 2000, "the third row's card is created")
            const card = findChild(grid, cardName)
            const bottom = () => card.mapToItem(null, 0, card.height).y
            const contentBottom = () => grid.mapToItem(null, 0, grid.height - grid.glowPadV).y
            verify(bottom() < contentBottom() - 1, "the row is whole in the clip")
            verify(bottom() > shadeTop() + 1, "and reaches into the shade's fade")
            tryCompare(card, "opacity", Theme.peekOpacity, 2000)
            compare(grid.currentIndex, 0)
            tryCompare(findChild(grid, grid.cardPrefix + grid.ids[grid.columns]), "opacity", 1, 2000)
            checkFocusedClear(grid, "the first row")
        }

        // ---- screenshots (dev.ps1 shots): the focused card on the last row, the caption clear of the shade ----

        // Open the page at the size and walk down to the last row; the test function saves the picture.
        function prepareShot(scenario, items, section, w, h, name) {
            size(w, h)
            const grid = start(scenario, items, section)
            for (let r = 1; r < Math.ceil(grid.count / grid.columns); ++r)
                keyClick(Qt.Key_Down)
            wait(1500)                                  // the cards scrolled into view decode their pictures
            checkFocusedClear(grid, name)
            wait(900)
        }

        function test_zz_screenshots_games_last_row_1080() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            prepareShot("manygames", 18, "games", 1920, 1080, "artgrid-games-last-row-1080")
            grabImage(tc.shell).save(shotsDir + "/artgrid-games-last-row-1080.png")
        }

        function test_zz_screenshots_games_last_row_720() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            prepareShot("manygames", 18, "games", 1280, 720, "artgrid-games-last-row-720")
            grabImage(tc.shell).save(shotsDir + "/artgrid-games-last-row-720.png")
        }

        function test_zz_screenshots_apps_last_row_1080() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            prepareShot("apps", 19, "apps", 1920, 1080, "artgrid-apps-last-row-1080")
            grabImage(tc.shell).save(shotsDir + "/artgrid-apps-last-row-1080.png")
        }

        function test_zz_screenshots_apps_last_row_720() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            prepareShot("apps", 19, "apps", 1280, 720, "artgrid-apps-last-row-720")
            grabImage(tc.shell).save(shotsDir + "/artgrid-apps-last-row-720.png")
        }

        // The cover grid (04 §5.9) on every art shape, a two-line title, a running game and two unavailable ones; the test function saves the picture.
        function prepareCoverShot(w, h, lang, cardSize) {
            size(w, h)
            DeviceSettings.language = lang
            const grid = start("covers:" + artFixtures, 18, "games")
            grid.cardSize = cardSize
            Session.launch("org.example.Racer", "p2")
            keyClick(Qt.Key_Right)
            wait(2400)
        }

        function test_zz_screenshots_cover_grid_data() {
            const rows = []
            for (const [w, h] of [[1920, 1080], [1280, 720]])
                for (const lang of ["en", "tr"])
                    for (const cardSize of ["medium", "small"])
                        rows.push({ tag: cardSize + "-" + lang + "-" + h, w: w, h: h, lang: lang, cardSize: cardSize })
            return rows
        }

        function test_zz_screenshots_cover_grid(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            prepareCoverShot(data.w, data.h, data.lang, data.cardSize)
            grabImage(tc.shell).save(shotsDir + "/" + "covergrid-" + data.tag + ".png")
        }

        function test_zz_screenshots_cover_grid_daylight() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            DeviceSettings.theme = "daylight"
            prepareCoverShot(1920, 1080, "en", "medium")
            grabImage(tc.shell).save(shotsDir + "/" + "covergrid-medium-daylight-1080" + ".png")
        }

        function test_zz_screenshots_cover_grid_ui_125() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            Display.setUiScale(125)
            prepareCoverShot(1920, 1080, "en", "medium")
            grabImage(tc.shell).save(shotsDir + "/" + "covergrid-ui125-1080" + ".png")
        }

        function test_zz_screenshots_apps_ui_125() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            Display.setUiScale(125)
            size(1920, 1080)
            start("apps", 19, "apps")
            wait(2400)
            grabImage(tc.shell).save(shotsDir + "/artgrid-apps-ui125-1080.png")
        }

        function test_zz_screenshots_games_daylight_720() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            DeviceSettings.theme = "daylight"
            prepareShot("manygames", 18, "games", 1280, 720, "artgrid-games-last-row-daylight-720")
            grabImage(tc.shell).save(shotsDir + "/artgrid-games-last-row-daylight-720.png")
        }
    }
}
