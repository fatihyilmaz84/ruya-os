import QtQuick
import QtTest
import RuyaShell

// The scroll rule of the art grid of the Games and Apps pages (RUY-1336, 04 §5): the grid scrolls by whole rows, just far
// enough that the focused card (and so its caption, at its foot) lies above the Shell's hint shade; a card the clip or the
// shade cuts is drawn at `peekOpacity`, never the focused one. Measured on the real geometry (the card's, the caption's
// and the shade's rectangles in the Shell's coordinates) at 720p and 1080p, on both pages. And the 2:3 covers
// of the two pages (RUY-1954, RUY-2083, 04 §5.9, §5.13): their sizes and columns, and the room they take at a large UI size.
// Signs in as "Ada" (p2).
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: gridComponent
        ArtGrid { objectName: "aloneGrid"; placeWidth: 1200; height: 600; ids: ["a", "b", "c"]; focus: false }
    }
    SignalSpy { id: tappedSpy; signalName: "tapped" }
    // `most`: the most of the title that showed since this was made.
    Component {
        id: watchComponent
        QtObject {
            id: watch
            property ArtGrid target: null
            property real most: 0
            readonly property real shown: target ? target.headOpacity : 0
            onShownChanged: watch.most = Math.max(watch.most, shown)
        }
    }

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

        // The grid has come to rest after a change of its room or size: the title done moving (a grid that just got the focus
        // has yet to begin), the cursor's card in its cell, and
        // the view on a whole row with that row among the whole ones, not past the last. "On a whole row, caption above the
        // shade" is not enough: a layout pass before the grid's deferred scroll leaves it so with the card above the clip.
        function atRest(grid) {
            const rows = rowsScrolled(grid)
            const top = Math.round(rows)
            const row = Math.floor(grid.currentIndex / grid.columns)
            const lowest = Math.max(0, Math.floor((grid.count - 1) / grid.columns) - grid.wholeRows + 1)
            const risen = grid.raised && grid.rises
            return (grid.raised || !grid.activeFocus) && grid.headOpacity === (risen ? 0 : 1) && onWholeRow(grid)
                && top <= lowest && row >= top && row < top + grid.wholeRows
                && Math.abs(grid.currentItem.y - grid.originY - row * grid.cellHeight) < 0.5
        }
        function tryRest(grid, label) {
            // Not tryVerify: its message is built before the wait, so it would name the rows at the start.
            for (let waited = 0; !atRest(grid) && waited < 2000; waited += 10)
                wait(10)
            verify(atRest(grid), label + ": the grid comes to rest; it ended scrolled by " + rowsScrolled(grid)
                + " rows, the cursor in row " + Math.floor(grid.currentIndex / grid.columns))
        }

        // The focused card: whole, at full opacity, its caption above the fade of the shade.
        function checkFocusedClear(grid, label) {
            const card = grid.currentItem
            tryVerify(() => card.opacity === 1, 2000, label + ": the focused card is never drawn at peekOpacity")
            const bottom = captionFoot(card)
            verify(bottom <= shadeTop() + 0.5, label + ": the caption's foot " + bottom + " lies in the shade, which starts at " + shadeTop())
            const cardTop = card.mapToItem(null, 0, 0).y
            const gridTop = grid.mapToItem(null, 0, 0).y
            verify(cardTop >= gridTop - 0.5, label + ": the card, as large as it is focused, is cut by the clip above")
            verify(card.y - grid.contentY >= grid.glowPadV - 0.5, label + ": the card's row starts in the glow room")
        }

        // Every other card is dim exactly when the clip above or the shade below cuts it. The row above is gone: only a strip of
        // its caption would reach into the grid (RUY-2083).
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
                const above = bottom < grid.currentItem.mapToItem(null, 0, 0).y && Math.floor(i / grid.columns) < Math.floor(grid.currentIndex / grid.columns)
                    && top < gridTop
                tryCompare(card, "opacity", above ? 0 : cut ? Theme.peekOpacity : 1, 2000, label + ": card " + i + (above ? " is above" : cut ? " is cut" : " is whole"))
            }
        }

        // Down to the last of `rows` rows and back Up to the first, checking every step.
        function walk(grid, label, rows) {
            compare(Math.ceil(grid.count / grid.columns), rows, label + ": rows")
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
            fuzzyCompare(rowsScrolled(grid), rows - 1, 0.001, label + ": one whole row fits, so the last one is a scroll away")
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

        // What the grid shows: covers `width` design px wide, their caption (72, or 38 on one line) under them.
        function checkCards(grid, width, columns, label, caption) {
            tryVerify(() => grid.currentItem && Math.abs(grid.currentItem.width - width * grid.u) < 0.01, 2000,
                      label + ": cards are " + width + " wide")
            verify(grid.currentItem instanceof CoverCard, label)
            compare(grid.columns, columns, label + ": columns")
            const art = findChild(grid.currentItem, "artMonogram").parent
            fuzzyCompare(art.height, width * 3 / 2 * grid.u, 0.01, label + ": the art's height")
            fuzzyCompare(grid.currentItem.height, art.height + (caption ?? 72) * grid.u, 0.01, label + ": the card's height")
            fuzzyCompare(grid.cellHeight, grid.currentItem.height + 24 * grid.u, 0.01, label + ": the pitch")
            const row = Math.floor(grid.currentIndex / columns) * columns       // the cursor's row: it is always laid out
            const at = i => grid.itemAtIndex(i)
            tryVerify(() => at(row) && at(row + columns - 1) && Math.abs(at(row + columns - 1).y - at(row).y) < 0.01, 2000, label + ": " + columns + " cards stand in a row")
        }

        function test_card_sizes_data() {
            const rows = []
            for (const [scenario, items, section] of [["manygames", 18, "games"], ["apps", 19, "apps"]])
                for (const [w, h] of [[1280, 720], [1920, 1080]])
                    rows.push({ tag: section + " " + h + "p", scenario: scenario, items: items, section: section, w: w, h: h })
            return rows
        }

        function test_card_sizes(data) {
            size(data.w, data.h)
            const grid = start(data.scenario, data.items, data.section)
            compare(grid.cardSize, "medium")
            checkCards(grid, 264, 6, "medium")
            grid.cardSize = "small"
            checkCards(grid, 224, 7, "small")
            grid.cardSize = "large"
            checkCards(grid, 264, 6, "there is no large: medium")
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
            walk(grid, "games small 1080p", 3)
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
            keyClick(Qt.Key_Up)
            compare(grid.currentIndex, 9)
            checkFocusedClear(grid, "one row up")
        }

        // ---- the focused card's full name (04 §5.13, RUY-2182) -----------------------------------------------------

        // The focus alone tells two versions of a long name apart, at every UI size; the line lies between the focused card and
        // the hints.
        function test_the_focused_games_full_name_data() {
            const rows = []
            for (const h of [1080, 720])
                for (const scale of [100, 125, 150, 200])
                    rows.push({ tag: h + "p, " + scale + " %", h: h, scale: scale, lang: scale === 125 ? "tr" : "en" })
            return rows
        }
        function test_the_focused_games_full_name(data) {
            size(data.h * 16 / 9, data.h)
            DeviceSettings.language = data.lang
            Display.setUiScale(data.scale)
            tryCompare(Theme, "uiScale", data.scale / 100)
            const grid = start("versions", 22, "games")
            const name = find("focusedName"), line = findChild(name, "focusedNameLine")
            const say = entry => {
                grid.currentIndex = grid.ids.indexOf("rom:7a00000000000000000000000000000" + entry)
                tryCompare(line, "fullText", grid.currentItem.fullName)
                verify(name.visible && !line.truncated && line.contentWidth <= host.width * 0.9 + 1, "inside the safe area: " + line.text)
                tryRest(grid, line.text)
                checkFocusedClear(grid, line.text)
                tryVerify(() => grid.currentItem.mapToItem(tc.shell, 0, grid.currentItem.height).y <= name.y, 2000, "under the focused card")
                return line.text
            }
            const first = say("a")
            verify(first.startsWith("Harbour Lights") && first.endsWith(" (Europe) (Rev 1)"), first)
            // The start and the brackets, not the whole line: a "1" is narrower than a "2", so the cut may fall a letter apart.
            const second = say("b")
            verify(second.startsWith("Harbour Lights") && second.endsWith(" (Europe) (Rev 2)"), second)
            verify(findChild(grid.currentItem, "artCardTitle").truncated, "the card cuts it")
            compare(say("c"), "Usagi Story (USA)")
            compare(grid.currentItem.Accessible.name, "Usagi Story (USA)", "a screen reader says it too")
            fuzzyCompare(name.x, host.width * 0.05, 0.5, "from the safe edge")
            fuzzyCompare(name.y + name.height, find("hintBar").y - 16 * tc.shell.u, 0.5, "over the hints")

            // What takes the focus takes the line with it; the risen grid stays.
            keyClick(Qt.Key_Menu)
            tryVerify(() => find("optionsMenu").opacity === 1 && !grid.activeFocus, 2000, "the card's menu")
            verify(!name.visible, "a menu has the focus")
            keyClick(Qt.Key_Escape)
            tryVerify(() => name.visible && line.text === "Usagi Story (USA)", 2000, "back on the card")
            tc.shell.openPage("appDetail", { id: grid.ids[grid.currentIndex] })
            tryVerify(() => !name.visible, 2000, "the game page has its own title")
            keyClick(Qt.Key_Escape)
            tryVerify(() => name.visible && line.text === "Usagi Story (USA)", 2000, "back on the card")
            grid.currentIndex = 0
            keyClick(Qt.Key_Up)
            verify(find("gamesBar").activeFocus)
            verify(!name.visible, "no card has the focus")
        }

        function test_an_apps_name_stands_there_too() {
            size(1920, 1080)
            const grid = start("apps", 19, "apps")
            const line = findChild(find("focusedName"), "focusedNameLine")
            tryVerify(() => find("focusedName").visible && line.text === grid.currentItem.title)
            keyClick(Qt.Key_Right)
            tryVerify(() => line.text === grid.currentItem.title && grid.currentIndex === 1)
        }

        function test_no_name_line_under_the_launch_splash() {
            size(1920, 1080)
            const grid = start("versions", 22, "games")
            const name = find("focusedName")
            tryVerify(() => name.visible)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("launchSplash").activeFocus, 2000, "the launch splash")
            verify(!name.visible)
        }

        // The pill of a card in the row that peeks would stand in the line's way: it comes with the row.
        function test_a_peeking_card_draws_no_state_pill() {
            size(1920, 1080)
            const grid = start("versions", 22, "games")
            const at = grid.ids.indexOf("rom:7a00000000000000000000000000000d")
            verify(at >= grid.columns, "not in the first row")
            grid.currentIndex = at - grid.columns
            tryVerify(() => grid.itemAtIndex(at) !== null)
            const card = grid.itemAtIndex(at)
            compare(card.Accessible.name, "Tin Parade (Japan), Unavailable")
            tryVerify(() => !findChild(card, "artCardPill").visible, 2000, "its row peeks")
            keyClick(Qt.Key_Down)
            compare(grid.currentIndex, at)
            tryVerify(() => findChild(card, "artCardPill").visible, 2000, "its row has the focus")
        }

        // ---- the room (04 §5.13 "Room") ---------------------------------------------------------------------------

        // Where a whole card does not fit, the grid takes the title's room (and the filter row's) while it has the focus; then
        // the cards shrink. The numbers are 5 % overscan's.
        function test_a_large_ui_size_gives_the_grid_the_room_data() {
            const rows = []
            for (const [scenario, items, section] of [["manygames", 18, "games"], ["apps", 19, "apps"]])
                for (const h of [1080, 720])
                    rows.push({ tag: section + " " + h + "p", scenario: scenario, items: items, section: section, h: h })
            return rows
        }
        function test_a_large_ui_size_gives_the_grid_the_room(data) {
            size(data.h * 16 / 9, data.h)
            const grid = start(data.scenario, data.items, data.section)
            const nav = find("sectionNav")
            const heads = [titleOf(grid), find(data.section + "Bar")]
            const headsAt = opacity => heads.every(head => head.opacity === opacity)
            const cardTop = () => grid.mapToItem(tc.shell, 0, 0).y + grid.currentItem.y - grid.contentY
            for (const [scale, width, columns, caption, room] of [[100, 264, 6, 72, false], [125, 264, 4, 72, true], [150, 223, 4, 38, true], [200, 119, 6, 38, true]]) {
                const at = scale + " %"
                Display.setUiScale(scale)
                tryCompare(Theme, "uiScale", scale / 100)
                checkCards(grid, width, columns, at, caption)
                tryVerify(() => headsAt(room ? 0 : 1), 2000, at + ": the title and the bar give way")
                if (room)
                    tryVerify(() => Math.abs(cardTop() - nav.y - nav.height - 40 * grid.u) < 1, 2000, at + ": the first row stands 40 under the top bar")
                tryRest(grid, at)
                checkFocusedClear(grid, at)
                keyClick(Qt.Key_Down)
                compare(grid.currentIndex, columns)
                checkFocusedClear(grid, at + ", the second row")
                verify(headsAt(room ? 0 : 1))
                keyClick(Qt.Key_Up)
                keyClick(Qt.Key_Up)
                verify(!grid.activeFocus, at + ": Up from the first row leaves the grid")
                tryVerify(() => headsAt(1), 2000, at + ": and they come back")
                compare(grid.currentItem.width, width * grid.u, at + ": a card never changes its size with the focus")
                keyClick(Qt.Key_Down)
                verify(grid.activeFocus)
            }
        }

        // The room changes under the cursor (the UI size): it stays on its game, whole and at rest on a whole row.
        function test_the_cursor_stays_on_its_game_when_the_room_changes() {
            size(1920, 1080)
            const grid = start("manygames", 18, "games")
            keyClick(Qt.Key_Down)
            for (let i = 0; i < 3; ++i)
                keyClick(Qt.Key_Right)
            compare(grid.currentIndex, 9)
            const id = grid.ids[9]
            for (const [scale, columns] of [[125, 4], [150, 4], [200, 6], [100, 6], [125, 4]]) {
                const at = scale + " %"
                Display.setUiScale(scale)
                tryCompare(Theme, "uiScale", scale / 100)
                tryCompare(grid, "columns", columns)
                tryCompare(grid, "headOpacity", scale === 100 ? 1 : 0)
                // What a rendered frame may do before the grid's deferred scroll (Linux, train 13): here on every run.
                grid.forceLayout()
                compare(grid.ids[grid.currentIndex], id, at)
                verify(grid.activeFocus && grid.currentItem.focused, at + ": its card shows the focus")
                tryRest(grid, at)
                checkFocusedClear(grid, at)
            }
        }

        // The last game or app goes while the grid stands over the title: the title comes back.
        function test_an_emptied_page_has_its_title_data() {
            return [{ tag: "games", scenario: "manygames", items: 18 }, { tag: "apps", scenario: "apps", items: 19 }]
        }
        function test_an_emptied_page_has_its_title(data) {
            size(1920, 1080)
            Display.setUiScale(125)
            const grid = start(data.scenario, data.items, data.tag)
            const title = titleOf(grid)
            tryCompare(title, "opacity", 0)
            tryVerify(() => find("focusedName").visible, 2000, "the focused card's name")
            Library.resetMockForTests("empty")
            tryVerify(() => find(data.tag + "OpenStore").activeFocus, 2000, "Open Store has the focus")
            verify(!find("focusedName").visible, "an empty grid has no name line")
            tryCompare(title, "opacity", 1)
        }

        // The page must not move under what lies over it for a moment, nor behind a page that is opened from it.
        function test_the_grid_stays_up_under_a_menu_the_hub_and_a_page() {
            size(1920, 1080)
            Display.setUiScale(125)
            const grid = start("manygames", 18, "games")
            tryCompare(grid, "headOpacity", 0)
            const moved = createTemporaryObject(watchComponent, host, { target: grid })
            keyClick(Qt.Key_Menu)
            tryVerify(() => find("optionsMenu").opacity === 1 && !grid.activeFocus, 2000, "the card's menu")
            keyClick(Qt.Key_Escape)
            tryVerify(() => grid.activeFocus, 2000, "back on the card")
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemPanel").open && find("systemActions").activeFocus, 2000, "the Hub")
            keyClick(Qt.Key_Escape)
            tryVerify(() => grid.activeFocus, 2000, "back on the card")
            tc.shell.openPage("appDetail", { id: grid.ids[0] })
            tryVerify(() => !grid.visible, 2000, "a page over it")
            keyClick(Qt.Key_Escape)
            tryVerify(() => grid.activeFocus, 2000, "back on the card")
            wait(50)
            compare(moved.most, 0, "the title never showed")
        }

        function test_apps_720() {
            size(1280, 720)
            walk(start("apps", 19, "apps"), "apps 720p", 2)
        }

        function test_apps_1080() {
            size(1920, 1080)
            walk(start("apps", 19, "apps"), "apps 1080p", 2)
        }

        // Four columns, so three rows, over the page's title.
        function test_apps_at_125() {
            size(1920, 1080)
            Display.setUiScale(125)
            tryCompare(Theme, "uiScale", 1.25)
            const grid = start("apps", 19, "apps")
            tryCompare(grid, "headOpacity", 0)
            walk(grid, "apps 125 %", 3)
        }

        function test_games_720() {
            size(1280, 720)
            walk(start("manygames", 18, "games"), "games 720p", 3)
        }

        function test_games_1080() {
            size(1920, 1080)
            walk(start("manygames", 18, "games"), "games 1080p", 3)
        }

        // The window grows or shrinks under the focused card (a size change, a safe-area change): it stays clear.
        function test_a_resize_keeps_the_focused_card_clear() {
            size(1920, 1080)
            const grid = start("apps", 19, "apps")
            keyClick(Qt.Key_Down)
            checkFocusedClear(grid, "1080p row 1")
            size(1280, 720)
            tryVerify(() => grid.height < 700, 2000, "the grid follows the window")
            // The grid re-aligns after the resize (`onHeightChanged` -> Qt.callLater(scrollToCurrent)): until it has run, the
            // old contentY is read against the new row height (RUY-1383: "scrolled by 1.42 rows" under load).
            tryRest(grid, "resized to 720p")
            checkFocusedClear(grid, "resized to 720p")
            checkScrolledByWholeRows(grid, "resized to 720p")
        }

        // A row whole in the clip but reaching into the fade of the shade is a peek row too.
        function test_a_row_that_reaches_into_the_shade_is_a_peek() {
            const grid = createTemporaryObject(gridComponent, host, { u: 0.5, placeWidth: 900, ids: Array.from({ length: 12 }, (x, i) => "item" + i) })
            compare(grid.columns, 6)
            const second = 2 * grid.glowPadV + grid.topPad * grid.u + grid.cellHeight + grid.cardHeight     // its foot, the glow room included
            grid.height = second + 30 * grid.u
            tryVerify(() => grid.itemAtIndex(6) !== null, 2000, "the second row is there")
            tryCompare(grid.itemAtIndex(6), "opacity", Theme.peekOpacity)
            tryCompare(grid.itemAtIndex(0), "opacity", 1)
            grid.height = second + grid.shadeReach
            tryCompare(grid.itemAtIndex(6), "opacity", 1, 2000, "clear of the shade")
        }

        // RUY-2167: the grid has keys of its own, and takes the base's Down for a short last row.
        function test_down_reaches_the_last_card_of_a_short_last_row() {
            const grid = createTemporaryObject(gridComponent, host, { u: 0.5, placeWidth: 900, ids: Array.from({ length: 600 }, (x, i) => "item" + i) })
            compare(grid.columns, 6)
            grid.ids = grid.ids.slice(0, 599)                  // the last row: 594 to 598
            grid.forceActiveFocus()
            grid.currentIndex = 593                            // above the empty place
            keyClick(Qt.Key_Down)
            compare(grid.currentIndex, 598)
            verify(onWholeRow(grid))
            keyClick(Qt.Key_Down)
            compare(grid.currentIndex, 598)
        }

        // ---- a change of the list ----

        // Before the player has been in the grid the cursor stays at the first place; then it follows its item.
        function test_the_cursor_follows_its_item_once_entered() {
            const grid = createTemporaryObject(gridComponent, host)
            compare(grid.currentItem.itemId, "a")
            grid.ids = ["new", "a", "b", "c"]
            compare(grid.currentIndex, 0)
            compare(grid.currentItem.itemId, "new", "what arrives in front is shown first")
            grid.forceActiveFocus()
            const card = grid.currentItem
            grid.ids = ["newer", "a", "new", "b", "c"]
            compare(grid.currentIndex, 2)
            compare(grid.currentItem, card, "the same card, at its new place")
            grid.ids = ["newer", "a", "b", "c"]
            compare(grid.currentItem.itemId, "b", "the next one when its item left")
            grid.ids = ["newer", "a"]
            compare(grid.currentItem.itemId, "a", "else the last one")
        }

        // The list moved the cursor, not the player: no move sound. A key of the player has one.
        function test_a_change_of_the_list_makes_no_move_sound() {
            const grid = createTemporaryObject(gridComponent, host)
            grid.forceActiveFocus()
            const heard = SoundPlayer.navigateCount
            grid.ids = ["new", "a", "b", "c"]
            compare(grid.currentIndex, 1)
            compare(SoundPlayer.navigateCount, heard)
            keyClick(Qt.Key_Right)
            compare(SoundPlayer.navigateCount, heard + 1)
        }

        // What a long grid shows after cards changed their place: every cell in the view has its own item, on whole rows, and
        // the current card is in the clear zone with only the cut ones at the cue's opacity. "" or what is wrong.
        function wrongCells(grid) {
            const cards = {}
            for (const c of grid.contentItem.children) {
                if (c instanceof CardBase && c.visible)
                    cards[c.itemId] = c
            }
            let wrong = onWholeRow(grid) ? "" : " not on a whole row"
            for (let i = 0; i < grid.ids.length; ++i) {
                const x = (i % grid.columns) * grid.cellWidth
                const y = grid.originY + Math.floor(i / grid.columns) * grid.cellHeight
                if (y + grid.cardHeight <= grid.contentY || y >= grid.contentY + grid.height)
                    continue
                const card = cards[grid.ids[i]]
                if (!card)
                    wrong += " empty:" + i
                else if (Math.abs(card.x - x) > 0.5 || Math.abs(card.y - y) > 0.5)
                    wrong += " elsewhere:" + i
            }
            const at = grid.currentItem ? grid.currentItem.y - grid.contentY : -1
            if (at < grid.glowPadV - 1 || at + grid.cardHeight > grid.clearBottom + 1)
                wrong += " current card at " + at
            return wrong
        }
        function moved(list, from, to) {
            const out = list.slice()
            out.splice(to, 0, out.splice(from, 1)[0])
            return out
        }

        function test_cards_that_change_place_data() {
            const out = []
            for (const small of [false, true]) {
                for (const count of [6, 14, 24, 40]) {
                    // The sizes of 1080p and of 720p: a wrong origin shows with whole margins only, so at 1080p.
                    for (const u of [1, 2 / 3])
                        out.push({ tag: (small ? "small " : "medium ") + count + (u === 1 ? ", 1080p" : ", 720p"), small: small, count: count, u: u })
                }
            }
            return out
        }
        function test_cards_that_change_place(data) {
            const n = data.count
            const changes = {
                "first to the end": (l, at) => moved(l, 0, n - 1),
                "current to the end": (l, at) => moved(l, at, n - 1),
                "first to the middle": (l, at) => moved(l, 0, n >> 1),
                "current to the front": (l, at) => moved(l, at, 0),
                "reversed": (l, at) => l.slice().reverse(),
                "a third stays": (l, at) => l.filter((id, i) => i % 3 === at % 3)
            }
            const list = Array.from({ length: n }, (x, i) => "item" + i)
            for (const name in changes) {
                for (let at = 0; at < n; at += 3) {                 // what the view shifts depends on where it is scrolled
                    const grid = createTemporaryObject(gridComponent, host, { u: data.u, placeWidth: 1728 * data.u, height: 960 * data.u, cardSize: data.small ? "small" : "medium", ids: list })
                    compare(grid.columns, data.small ? 7 : 6)
                    grid.forceActiveFocus()
                    grid.currentIndex = at
                    const above = grid.rowsAbove()
                    grid.ids = changes[name](list, at)
                    const what = name + ", cursor " + at + ":"
                    compare(what + wrongCells(grid), what, "at once")
                    compare(grid.currentItem.itemId, list[at])
                    // The row that was the first in view still is, when the current card is in the clear zone from there.
                    const row = Math.floor(grid.currentIndex / grid.columns)
                    const lowest = Math.max(0, Math.floor((grid.count - 1) / grid.columns) - grid.wholeRows + 1)
                    if (above <= lowest && row >= above && row < above + grid.wholeRows)
                        compare(grid.rowsAbove(), above, what + " the same rows in view")
                    wait(0)
                    compare(what + wrongCells(grid), what, "and after the turn")
                    keyClick(Qt.Key_Up)
                    compare(what + wrongCells(grid), what, "and after Up")
                    grid.destroy()
                }
            }
        }

        // A held A belongs to the item it was pressed on, wherever that goes.
        function test_a_held_accept_stays_with_its_item() {
            const grid = createTemporaryObject(gridComponent, host)
            tappedSpy.target = findChild(grid, "aloneHold")
            tappedSpy.clear()
            grid.forceActiveFocus()
            keyPress(Qt.Key_Return)
            grid.ids = ["new", "a", "b", "c"]
            compare(grid.currentItem.itemId, "a")
            keyRelease(Qt.Key_Return)
            compare(tappedSpy.count, 1, "it only moved")
            tappedSpy.target = null
        }
        function test_a_held_accept_ends_when_its_item_leaves() {
            const grid = createTemporaryObject(gridComponent, host)
            tappedSpy.target = findChild(grid, "aloneHold")
            tappedSpy.clear()
            grid.forceActiveFocus()
            keyPress(Qt.Key_Return)
            grid.ids = ["b", "c"]
            keyRelease(Qt.Key_Return)
            compare(tappedSpy.count, 0, "it does not start the next one")
            tappedSpy.target = null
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
            prepareShot("apps:" + artFixtures, 19, "apps", 1920, 1080, "artgrid-apps-last-row-1080")
            grabImage(tc.shell).save(shotsDir + "/artgrid-apps-last-row-1080.png")
        }

        function test_zz_screenshots_apps_last_row_720() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            prepareShot("apps:" + artFixtures, 19, "apps", 1280, 720, "artgrid-apps-last-row-720")
            grabImage(tc.shell).save(shotsDir + "/artgrid-apps-last-row-720.png")
        }

        // The cover grid (04 §5.9) on every art shape, a two-line title, a running game and two unavailable ones; the test function saves the picture.
        function prepareCoverShot(w, h, lang, cardSize) {
            size(w, h)
            DeviceSettings.language = lang
            const grid = start("covers:" + artFixtures, 18, "games")
            const page = find("page_games") as LibraryPage
            page.choose(LibraryQuery.changed(page.choice, "size", cardSize))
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
            start("apps:" + artFixtures, 19, "apps")
            wait(2400)
            grabImage(tc.shell).save(shotsDir + "/artgrid-apps-ui125-1080.png")
        }

        function test_zz_screenshots_full_name_data() {
            return [{ tag: "en-1080", h: 1080, lang: "en", scale: 100 }, { tag: "tr-720", h: 720, lang: "tr", scale: 100 },
                    { tag: "tr-1080-125", h: 1080, lang: "tr", scale: 125 }, { tag: "en-1080-150", h: 1080, lang: "en", scale: 150 },
                    { tag: "tr-1080-200", h: 1080, lang: "tr", scale: 200 }, { tag: "en-720-200", h: 720, lang: "en", scale: 200 }]
        }
        function test_zz_screenshots_full_name(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            DeviceSettings.language = data.lang
            Display.setUiScale(data.scale)
            size(data.h * 16 / 9, data.h)
            const grid = start("versions", 22, "games")
            grid.currentIndex = grid.ids.indexOf("rom:7a00000000000000000000000000000b")
            wait(1500)
            grabImage(tc.shell).save(shotsDir + "/artgrid-games-full-name-" + data.tag + ".png")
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
