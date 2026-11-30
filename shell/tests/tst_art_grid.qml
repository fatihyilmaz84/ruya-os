import QtQuick
import QtTest
import RuyaShell

// The scroll rule of the art grid of the Games and Apps pages (RUY-1336, 04 §5): the grid scrolls by whole rows, just far
// enough that the focused card (and so its caption, at its foot) lies above the Shell's hint shade; a card the clip or the
// shade cuts is drawn at `peekOpacity`, never the focused one. Measured on the real geometry (the card's, the caption's
// and the shade's rectangles in the Shell's coordinates) at 720p and 1080p, on both pages. Signs in as "Ada" (p2).
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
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
        }

        // Open the page of `section` ("games" or "apps") with the grid focused, in a library of `items` items.
        function start(scenario, items, section) {
            Library.resetMockForTests(scenario)
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            tryVerify(() => find("profileList").activeFocus, 2000, "picker has focus on start")
            keyClick(Qt.Key_Right)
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

        // The focused card: whole, at full opacity, its caption above the fade of the shade.
        function checkFocusedClear(grid, label) {
            const card = grid.currentItem
            tryVerify(() => card.opacity === 1, 2000, label + ": the focused card is never drawn at peekOpacity")
            const caption = findChild(card, "artCardTitle")
            const bottom = caption.mapToItem(null, 0, caption.height).y
            verify(bottom <= shadeTop() + 0.5, label + ": the caption's foot " + bottom + " lies in the shade, which starts at " + shadeTop())
            const cardTop = card.mapToItem(null, 0, 0).y
            const gridTop = grid.mapToItem(null, 0, 0).y
            verify(cardTop >= gridTop + grid.glowPadV - 0.5, label + ": the card is cut by the clip above")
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
            const caption = findChild(grid.currentItem, "artCardTitle")
            tryVerify(() => caption.mapToItem(null, 0, caption.height).y <= shadeTop() + 0.5, 2000,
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

        function test_zz_screenshots_games_daylight_720() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            DeviceSettings.theme = "daylight"
            prepareShot("manygames", 18, "games", 1280, 720, "artgrid-games-last-row-daylight-720")
            grabImage(tc.shell).save(shotsDir + "/artgrid-games-last-row-daylight-720.png")
        }
    }
}
