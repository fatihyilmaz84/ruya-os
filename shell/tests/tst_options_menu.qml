import QtQuick
import QtTest
import RuyaShell

// The Options menu component (04 §5, 02 §1.7, RUY-16) on its own: the sheet's numbers at 1080p (u = 1:
// the menu is a 1920 x 1080 item, the window only shows part of it), placement beside a card or a pill,
// the screen-edge fallback, the keys, the empty and error sheets, rows rebuilt in place; with the Hold
// ring, `ArtCard.anchored` and the input times (04 §3.4). The surfaces that use it are tst_options_shell.
Item {
    id: host
    width: 1280
    height: 720

    // A menu with a parent that records the keys it does not take (Guide goes on to the Shell).
    Component {
        id: wrapComponent
        Item {
            id: wrap
            property alias menu: m
            property var leaked: []
            property var focusTarget: target
            property bool shownAtActivation: true
            property bool focusAtActivation: false
            width: 1920
            height: 1080
            Keys.onPressed: event => { wrap.leaked.push(event.key) }
            FocusScope {
                id: target
                objectName: "returnTarget"
                focus: true
                width: 10
                height: 10
            }
            OptionsMenu {
                id: m
                width: 1920
                height: 1080
                marginX: 96
                marginY: 54
                guideKey: key => key === Qt.Key_HomePage
            }
        }
    }

    Component { id: anchorComponent; Rectangle { color: "red" } }
    Component { id: cardComponent; ArtCard { itemId: "x"; title: "Card" } }
    Component { id: coverComponent; CoverCard { itemId: "x"; title: "Card" } }
    Component { id: ringComponent; HoldRing { } }
    Component { id: holdComponent; AcceptHold { } }

    SignalSpy { id: activatedSpy; signalName: "activated" }
    SignalSpy { id: closedSpy; signalName: "closed" }
    SignalSpy { id: tapSpy; signalName: "tapped" }
    SignalSpy { id: longSpy; signalName: "longPressed" }

    TestCase {
        id: tc
        name: "OptionsMenu"
        when: windowShown

        property var wrap: null

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.reducedMotion = false
        }

        function menuOf(u) {
            const w = createTemporaryObject(wrapComponent, host)
            verify(w)
            w.menu.u = u ?? 1
            tc.wrap = w
            return w.menu
        }

        function anchorAt(x, y, w, h) {
            return createTemporaryObject(anchorComponent, tc.wrap, { x: x, y: y, width: w, height: h })
        }

        function rowsOf(n, withDivider) {
            const out = []
            for (let i = 0; i < n; ++i)
                out.push({ id: "r" + i, label: "Row " + i, icon: "info", divider: withDivider === true && i === n - 1 })
            return out
        }

        function sheetOf(menu) { return findChild(menu, "optionsSheet") }
        function rowOf(menu, id) { return findChild(menu, "optionsRow_" + id) }

        // RUY-583: one journal line per opening (the VM check `vm-input-check.sh start` greps it), none for
        // a second open() of a menu that is already up (a row rebuilt in place), and none per key.
        function test_one_log_line_per_opening() {
            const menu = menuOf(1)
            const lines = []
            menu.log = text => lines.push(text)
            menu.open(anchorAt(548, 300, 400, 225), "card", "Turbo Racer", rowsOf(3, false), "")
            compare(lines, ["ruya-shell: options menu open (card)"])
            keyClick(Qt.Key_Down)
            menu.open(anchorAt(548, 300, 400, 225), "card", "Turbo Racer", rowsOf(3, false), "")
            compare(lines.length, 1)
            keyClick(Qt.Key_Menu)
            tryVerify(() => !menu.shown)
            menu.open(anchorAt(96, 782, 320, 180), "pill", "Filter", rowsOf(2, false), "")
            compare(lines.length, 2)
            compare(lines[1], "ruya-shell: options menu open (pill)")
        }

        // ---- a menu that is too high for the screen (RUY-1882) ----

        // Functions of the TestCase, not arrows in the test: qmllint stops checking a file with a local in a nested function.
        function wholeInView(menu, id) {
            const view = findChild(menu, "optionsView")
            const y = rowOf(menu, id).mapToItem(view, 0, 0).y
            return y >= -0.5 && y + menu.rowHeight <= view.height + 0.5
        }
        // The menu with the focus on row `i`: it and its neighbours are whole in view, the cue, the divider, the sheet's size.
        function checkScrolled(menu, data, i, height) {
            const view = findChild(menu, "optionsView")
            compare(menu.current, i)
            verify(wholeInView(menu, "r" + i), "row " + i + " is whole in view")
            for (const id of ["r" + (i - 1), "r" + (i + 1)])
                verify(data.visible < 3 || !rowOf(menu, id) || wholeInView(menu, id), "and its neighbour " + id)
            compare(sheetOf(menu).height, height, "the sheet keeps its size")
            for (let k = 0; k < data.n; ++k) {
                const cue = k !== i && ((k === menu.firstRow && k > 0) || (k === menu.lastRow && k < data.n - 1))
                tryCompare(rowOf(menu, "r" + k), "opacity", cue ? Theme.peekOpacity : 1)
            }
            // The divider belongs to the row under it: no line at the edge of the view while that row is out of it.
            compare(findChild(menu, "optionsDivider_r" + (data.n - 1)).visible, menu.lastRow === data.n - 1)
            if (data.note)
                verify(findChild(menu, "optionsNote").y >= view.y + view.height)
        }

        function test_a_menu_too_high_for_the_screen_scrolls_data() {
            return [{ tag: "200 %, 6 rows", u: 2, h: 1080, n: 6, visible: 3 }, { tag: "150 %, 8 rows", u: 1.5, h: 1080, n: 8, visible: 5 },
                    { tag: "720p, 200 %, 6 rows", u: 4 / 3, h: 720, n: 6, visible: 3 },
                    { tag: "with a note", u: 2, h: 1080, n: 6, visible: 3, note: "Store options are unavailable right now." },
                    { tag: "room for two rows", u: 2.6, h: 1080, n: 4, visible: 2 }]
        }
        function test_a_menu_too_high_for_the_screen_scrolls(data) {
            const menu = menuOf(data.u)
            menu.width = data.h * 16 / 9
            menu.height = data.h
            menu.marginX = data.h * 0.09
            menu.marginY = data.h * 0.05
            menu.open(anchorAt(96, 300, 220, 84), "pill", "Turbo Racer", rowsOf(data.n, true), data.note ?? "")
            compare(menu.visibleRows, data.visible)
            compare(menu.firstRow, 0)
            const height = sheetOf(menu).height
            verify(menu.placedY >= menu.marginY - 0.5 && menu.placedY + height <= menu.bottomLimit + 0.5, "between the top edge and the hint bar")
            checkScrolled(menu, data, 0, height)
            for (let i = 1; i < data.n; ++i) {
                keyClick(Qt.Key_Down)
                checkScrolled(menu, data, i, height)
            }
            for (let i = data.n - 2; i >= 0; --i) {
                keyClick(Qt.Key_Up)
                checkScrolled(menu, data, i, height)
            }
            // Accept does the row that is seen, after a scroll too.
            for (let i = 1; i < data.n; ++i)
                keyClick(Qt.Key_Down)
            activatedSpy.target = menu
            activatedSpy.clear()
            keyClick(Qt.Key_Return)
            compare(activatedSpy.signalArguments[0][0], "r" + (data.n - 1))
        }

        function test_a_menu_that_fits_does_not_scroll() {
            const menu = menuOf(1)
            menu.open(anchorAt(548, 300, 400, 225), "card", "Turbo Racer", rowsOf(8, true), "")
            compare(menu.visibleRows, 8)
            verify(!findChild(menu, "optionsView").clip)
            for (let i = 0; i < 7; ++i)
                keyClick(Qt.Key_Down)
            compare(menu.firstRow, 0)
            for (let i = 0; i < 8; ++i)
                compare(rowOf(menu, "r" + i).opacity, 1)
            verify(findChild(menu, "optionsDivider_r7").visible)
        }

        // Rows go while the menu is scrolled to its end; opened again it starts at the top.
        function test_a_scrolled_menu_follows_its_rows() {
            const menu = menuOf(2)
            const anchor = anchorAt(96, 300, 220, 84)
            menu.open(anchor, "pill", "Turbo Racer", rowsOf(8, false), "")
            for (let i = 0; i < 7; ++i)
                keyClick(Qt.Key_Down)
            compare([menu.firstRow, menu.visibleRows], [5, 3])
            menu.rows = rowsOf(6, false)
            compare([menu.current, menu.firstRow], [5, 3], "no empty place under the last row")
            menu.rows = rowsOf(2, false)
            compare([menu.current, menu.firstRow, menu.visibleRows], [1, 0, 2])
            menu.dismiss()
            menu.rows = rowsOf(8, false)
            menu.open(anchor, "pill", "Turbo Racer", rowsOf(8, false), "")
            compare([menu.current, menu.firstRow], [0, 0])
        }

        // ---- the sheet's numbers ----

        // 7 rows + 1 divider = 698 u at 1080p; the divider delta is computed from the tokens, never 9.
        function test_seven_rows_and_a_divider_are_698_high() {
            const menu = menuOf(1)
            menu.open(anchorAt(548, 300, 400, 225), "card", "Turbo Racer", rowsOf(7, true), "")
            const sheet = sheetOf(menu)
            compare(menu.dividerDelta, 2 * Theme.spaceXs - Theme.spaceXs + Theme.hairlineAt(1))
            compare(menu.dividerDelta, 9)
            // the part that does not depend on the title's font: padding, gap, 7 rows, 6 gaps, the divider
            compare(sheet.height - menu.titleHeight, Theme.spaceL + Theme.spaceS + 7 * Theme.buttonHeight + 6 * Theme.spaceXs + 9 + Theme.spaceS)
            compare(sheet.height, 698)
            compare(sheet.width, 560)
            compare(menu.rowsHeight, 7 * 76 + 6 * 8 + 9)
        }

        function test_six_rows_are_605_high() {
            const menu = menuOf(1)
            menu.open(anchorAt(96, 782, 320, 180), "card", "Turbo Racer", rowsOf(6, false), "")
            compare(sheetOf(menu).height, 605)
        }

        function test_rows_divider_and_title_geometry() {
            const menu = menuOf(1)
            menu.open(anchorAt(548, 300, 400, 225), "card", "Turbo Racer", rowsOf(3, true), "")
            const sheet = sheetOf(menu)
            const title = findChild(menu, "optionsTitle")
            compare(title.x, 52, "inset spaceL from the content edge: 52 u from the sheet's edge")
            compare(title.y, 36)
            compare(title.font.pixelSize, Theme.typeHeadline)
            compare(title.text, "Turbo Racer")
            const first = rowOf(menu, "r0")
            const last = rowOf(menu, "r2")
            compare(first.height, 76)
            compare(first.width, 528)
            compare(first.mapToItem(sheet, 0, 0).x, 16, "spaceS at the sides")
            compare(first.mapToItem(sheet, 0, 0).y, 36 + title.height + 16, "spaceS under the title")
            compare(rowOf(menu, "r1").y - first.y, 76 + 8, "spaceXs apart")
            compare(last.y - rowOf(menu, "r1").y, 76 + 8 + 9, "the divider adds its delta")
            const divider = findChild(menu, "optionsDivider_r2")
            verify(divider.visible)
            compare(divider.height, Theme.hairlineAt(1))
            compare(divider.x, 36, "inset spaceL at both ends")
            compare(divider.width, 528 - 72)
            compare(divider.color, Theme.glassBorder)
            // spaceXs above it and below it
            compare(divider.y - (rowOf(menu, "r1").y + 76), 8)
            compare(last.y - (divider.y + divider.height), 8)
            verify(!findChild(menu, "optionsDivider_r1").visible, "only the flagged row has one")
            compare(sheet.radius, Theme.radiusL)
            compare(sheet.color, Theme.glassOpaque)
            verify(findChild(menu, "optionsLayers"), "sheen and lit rim")
            compare(findChild(menu, "optionsLayers").grain, false)
            compare(findChild(menu, "optionsShadow").kind, "panel")
        }

        function test_a_row_has_an_icon_a_label_and_a_ring_only_while_focused() {
            const menu = menuOf(1)
            menu.open(anchorAt(548, 300, 400, 225), "card", "Turbo Racer", rowsOf(3, false), "")
            const first = rowOf(menu, "r0")
            const second = rowOf(menu, "r1")
            compare(first.Accessible.role, Accessible.MenuItem)
            compare(first.Accessible.name, "Row 0")
            compare(menu.Accessible.role, Accessible.PopupMenu)
            compare(menu.Accessible.name, "Options for Turbo Racer")
            compare(findChild(first, "optionsRing").border.width, Theme.focusRingWidth)
            compare(findChild(second, "optionsRing").border.width, 0)
            compare(findChild(first, "optionsRing").border.color, Theme.focusRing)
            keyClick(Qt.Key_Down)
            compare(findChild(first, "optionsRing").border.width, 0)
            compare(findChild(second, "optionsRing").border.width, Theme.focusRingWidth)
            compare(findChild(second, "optionsLabel").font.pixelSize, Theme.typeBody)
            tryVerify(() => findChild(menu, "optionsGlide").targetY === second.y, 2000, "the fill glides to the focused row")
        }

        // ---- placement ----

        // Games, column 2 (x 548): beside the card. A 7-row sheet clamps above the hint bar band.
        function test_beside_a_card_in_column_2() {
            const menu = menuOf(1)
            menu.open(anchorAt(548, 300, 400, 225), "card", "Turbo Racer", rowsOf(7, true), "")
            compare(menu.placedSide, "right")
            compare(Math.round(menu.placedX), 999)
            compare(Math.round(menu.placedY), 264, "bottom <= 962 (1080 - 54 - 40 - 24)")
        }

        // Column 4 (x 1396): the sheet would pass the right safe-area edge, so it flips to the card's left.
        function test_flips_left_of_a_card_in_the_last_column() {
            const menu = menuOf(1)
            menu.open(anchorAt(1396, 300, 400, 225), "card", "Turbo Racer", rowsOf(7, true), "")
            compare(menu.placedSide, "left")
            compare(Math.round(menu.placedX), 785)
            compare(Math.round(menu.placedY), 264)
        }

        // Home's Recent card 1: x 464, the 6-row sheet is moved up to end at 962.
        function test_home_recent_card_is_clamped_above_the_hint_bar() {
            const menu = menuOf(1)
            menu.open(anchorAt(96, 782, 320, 180), "card", "Turbo Racer", rowsOf(6, false), "")
            compare(menu.placedSide, "right")
            compare(Math.round(menu.placedX), 464)
            compare(Math.round(menu.placedY), 357)
            compare(Math.round(menu.placedY + sheetOf(menu).height), 962)
        }

        // The top follows the card's scaled top (4 % of its height up) when it fits.
        function test_top_follows_the_scaled_card_top() {
            const menu = menuOf(1)
            menu.open(anchorAt(548, 300, 400, 200), "card", "Turbo Racer", rowsOf(3, false), "")
            compare(Math.round(menu.placedY * 10) / 10, 300 - 0.04 * 200)
        }

        function test_never_above_the_top_safe_area() {
            const menu = menuOf(1)
            menu.open(anchorAt(548, 0, 400, 225), "card", "Turbo Racer", rowsOf(3, false), "")
            compare(menu.placedY, 54)
        }

        // RUY-694: a pill's menu opens above it, left-aligned to the pill (a pill does not scale: no 4 % term).
        function test_above_a_hero_pill() {
            const menu = menuOf(1)
            menu.open(anchorAt(96, 700, 220, 84), "pill", "Turbo Racer", rowsOf(3, false), "")
            const gap = Theme.focusRingOffset + Theme.focusRingWidth + Theme.spaceM
            compare(menu.placedSide, "above")
            compare(menu.placedX, 96, "the pill's left edge")
            compare(menu.placedY + sheetOf(menu).height + gap, 700, "its bottom a gap above the pill")
        }

        function test_a_pill_in_the_right_half_is_clamped_to_the_safe_area() {
            const menu = menuOf(1)
            menu.open(anchorAt(1800, 700, 220, 84), "pill", "Turbo Racer", rowsOf(3, false), "")
            compare(menu.placedSide, "above")
            compare(menu.placedX, 1920 - 96 - 560, "clamped to the right safe-area edge")
        }

        function test_below_a_pill_when_there_is_no_room_above() {
            const menu = menuOf(1)
            menu.open(anchorAt(96, 200, 220, 84), "pill", "Turbo Racer", rowsOf(3, false), "")
            const gap = Theme.focusRingOffset + Theme.focusRingWidth + Theme.spaceM
            compare(menu.placedSide, "below")
            compare(menu.placedX, 96)
            compare(menu.placedY, 200 + 84 + gap)
        }

        function test_beside_a_pill_when_neither_above_nor_below_fits() {
            const menu = menuOf(1)
            menu.open(anchorAt(96, 400, 220, 84), "pill", "Turbo Racer", rowsOf(8, true), "")
            compare(menu.placedSide, "right")
            compare(menu.placedX, 96 + 220 + Theme.focusRingOffset + Theme.focusRingWidth + Theme.spaceM)
            const bottomLimit = 1080 - 54 - (Theme.glyphSize + Theme.spaceM)
            compare(menu.placedY, Math.max(54, Math.min(400, bottomLimit - sheetOf(menu).height)), "the pill's top, kept above the hint bar band")
        }

        // Home's hero: clear of all it draws, else against the safe-area edge; not when the sheet fits above.
        function test_beside_what_the_pill_belongs_to() {
            const menu = menuOf(1)
            menu.besideItem = anchorAt(96, 266, 700, 218)
            menu.open(anchorAt(96, 400, 220, 84), "pill", "Turbo Racer", rowsOf(8, true), "")
            compare(menu.placedSide, "right")
            compare(menu.placedX, 96 + 700 + Theme.spaceM)
            const bottomLimit = 1080 - 54 - (Theme.glyphSize + Theme.spaceM)
            compare(menu.placedY, Math.max(54, Math.min(400, bottomLimit - sheetOf(menu).height)), "its top as beside a card")
            menu.besideItem.width = 1300
            tryCompare(menu, "placedX", 1920 - 96 - 560, 2000, "never past the safe-area edge")
            compare(menu.placedSide, "right")
            menu.dismiss()
            menu.open(anchorAt(96, 700, 220, 84), "pill", "Turbo Racer", rowsOf(3, false), "")
            compare(menu.placedSide, "above")
            compare(menu.placedX, 96)
        }

        // Home's hero with one, two and three pills: right of the last one, its bottom on theirs, up to the top of the content.
        function test_beside_the_row_of_pills_data() {
            const rows = []
            for (const [name, w, h, u] of [["1080p", 1920, 1080, 1], ["720p", 1280, 720, 2 / 3], ["125 %", 1920, 1080, 1.25]])
                for (const [pills, width] of [[1, 166], [2, 398], [3, 640]])
                    rows.push({ tag: name + ", " + pills, w: w, h: h, u: u, width: width })
            return rows
        }
        function test_beside_the_row_of_pills(data) {
            const menu = menuOf(data.u), u = data.u
            menu.width = data.w
            menu.height = data.h
            menu.marginX = data.w * 0.05
            menu.marginY = data.h * 0.05
            menu.pillRow = anchorAt(menu.marginX, 562 * u, data.width * u, 84 * u)
            const pill = anchorAt(menu.marginX, 562 * u, 166 * u, 84 * u)
            menu.open(pill, "pill", "Turbo Racer", rowsOf(3, false), "")
            const height = sheetOf(menu).height
            menu.contentTop = 646 * u - height
            menu.place()
            compare(menu.placedSide, "right")
            verify(!menu.slideVertical)
            fuzzyCompare(menu.placedX, menu.marginX + (data.width + 24) * u, 0.01)
            fuzzyCompare(menu.placedY + height, 646 * u, 0.01, "its bottom on the pills' bottom")
            // A pixel less room and the order of a pill applies: above it.
            menu.contentTop += 1
            menu.place()
            compare(menu.placedSide, "above")
            fuzzyCompare(menu.placedY + height, (562 - 7 - 4 - 24) * u, 0.01)
        }

        // The title over the pills: the sheet keeps clear of it too, unless that would push it past the safe area.
        function test_beside_the_title_over_the_pills_data() {
            const last = 1920 - 96 - 560 - Theme.spaceM - 96         // the longest title it fits beside
            return [{ tag: "short", title: 120, clear: 398 }, { tag: "longer than the pills", title: 700, clear: 700 },
                    { tag: "it just fits", title: last, clear: last }, { tag: "too long", title: last + 1, clear: 398 }]
        }
        function test_beside_the_title_over_the_pills(data) {
            const menu = menuOf(1)
            menu.contentTop = 170
            menu.pillRow = anchorAt(96, 562, 398, 84)
            menu.pillTitle = anchorAt(96, 428, data.title, 110)
            menu.open(anchorAt(96, 562, 166, 84), "pill", "Turbo Racer", rowsOf(3, false), "")
            compare(menu.placedSide, "right")
            compare(menu.placedX, 96 + data.clear + Theme.spaceM)
            compare(menu.placedY + sheetOf(menu).height, 646)
        }

        function test_not_beside_the_row_of_pills_past_the_safe_area() {
            const menu = menuOf(1)
            const pill = anchorAt(96, 700, 220, 84)
            menu.pillRow = anchorAt(96, 700, 1920 - 96 - 96 - 560 - Theme.spaceM, 84)
            menu.open(pill, "pill", "Turbo Racer", rowsOf(3, false), "")
            compare(menu.placedSide, "right")
            compare(menu.placedX + 560, 1920 - 96, "it just fits")
            menu.pillRow.width += 1
            menu.place()
            compare(menu.placedSide, "above")
        }

        function test_above_and_below_slide_vertically() {
            const menu = menuOf(1)
            menu.open(anchorAt(96, 700, 220, 84), "pill", "Turbo Racer", rowsOf(3, false), "")
            verify(menu.slideVertical)
            menu.close()
            menu.open(anchorAt(96, 300, 220, 84), "card", "Turbo Racer", rowsOf(3, false), "")
            verify(!menu.slideVertical, "a card keeps the horizontal slide")
        }

        function test_the_fill_is_panel_over_art_and_glass_opaque_elsewhere() {
            const menu = menuOf(1)
            menu.open(anchorAt(96, 700, 220, 84), "pill", "Turbo Racer", rowsOf(3, false), "")
            compare(sheetOf(menu).color, Theme.glassOpaque, "the default")
            menu.close()
            menu.overArt = true
            menu.open(anchorAt(96, 700, 220, 84), "pill", "Turbo Racer", rowsOf(3, false), "")
            compare(sheetOf(menu).color, Theme.panel)
        }

        // A large UI size: neither side has room, so the sheet sits on the right safe-area edge, centred.
        function test_edge_fallback_at_ui_size_200() {
            const menu = menuOf(2)
            menu.open(anchorAt(548, 300, 800, 450), "card", "Turbo Racer", rowsOf(3, false), "")
            compare(menu.placedSide, "edge")
            const sheet = sheetOf(menu)
            compare(sheet.width, 1120)
            compare(menu.placedX + sheet.width, 1920 - 96, "right edge on the right safe-area edge")
            const bottomLimit = 1080 - 54 - (Theme.glyphSize + Theme.spaceM) * 2
            compare(Math.round(menu.placedY + sheet.height / 2), Math.round((54 + bottomLimit) / 2))
        }

        function test_a_row_always_uses_the_edge() {
            const menu = menuOf(1)
            menu.open(anchorAt(548, 300, 400, 80), "row", "Controller", rowsOf(3, false), "")
            compare(menu.placedSide, "edge")
            compare(menu.placedX + 560, 1920 - 96)
        }

        // A list that is still scrolling to the card when the menu opens: the sheet goes where the card ends up.
        function test_the_sheet_follows_a_moving_anchor() {
            const menu = menuOf(1)
            const anchor = anchorAt(548, 300, 400, 225)
            menu.open(anchor, "card", "T", rowsOf(3, false), "")
            compare(Math.round(menu.placedX), 999)
            anchor.x = 96
            tryVerify(() => Math.round(menu.placedX) === 96 + 400 + 16 + 35, 2000, "it follows the card")
            anchor.x = 1396
            tryVerify(() => menu.placedSide === "left", 2000, "and flips when the card reaches the last column")
        }

        // ---- motion ----

        function test_it_fades_in_and_out() {
            const menu = menuOf(1)
            verify(!menu.visible)
            menu.open(anchorAt(548, 300, 400, 225), "card", "T", rowsOf(2, false), "")
            verify(menu.visible)
            tryVerify(() => menu.opacity >= 1, 2000)
            compare(menu.slide, 0)
            menu.close()
            verify(!menu.shown, "closed at once for the keys")
            tryVerify(() => !menu.visible, 2000, "faded out")
        }

        function test_reduced_motion_cuts() {
            DeviceSettings.reducedMotion = true
            const menu = menuOf(1)
            menu.open(anchorAt(548, 300, 400, 225), "card", "T", rowsOf(2, false), "")
            compare(menu.opacity, 1)
            compare(menu.slide, 0)
            menu.close()
            verify(!menu.visible)
            DeviceSettings.reducedMotion = false
        }

        // ---- keys ----

        function test_up_and_down_stop_at_the_ends() {
            const menu = menuOf(1)
            menu.open(anchorAt(548, 300, 400, 225), "card", "T", rowsOf(3, false), "")
            compare(menu.current, 0)
            keyClick(Qt.Key_Up)
            compare(menu.current, 0, "no wrap at the top")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            compare(menu.current, 2)
            keyClick(Qt.Key_Down)
            compare(menu.current, 2, "no wrap at the bottom")
            keyClick(Qt.Key_Up)
            compare(menu.current, 1)
        }

        function test_auto_repeat_moves() {
            const menu = menuOf(1)
            menu.open(anchorAt(548, 300, 400, 225), "card", "T", rowsOf(4, false), "")
            keyPress(Qt.Key_Down)
            keyPress(Qt.Key_Down)
            keyRelease(Qt.Key_Down)
            compare(menu.current, 2)
        }

        // Accept: the menu has closed (and the focus is back) when the row's action is told.
        function test_accept_closes_first_and_runs_the_row() {
            const menu = menuOf(1)
            activatedSpy.target = menu
            activatedSpy.clear()
            menu.open(anchorAt(548, 300, 400, 225), "card", "T", rowsOf(3, false), "")
            menu.activated.connect(id => { tc.wrap.shownAtActivation = menu.shown; tc.wrap.focusAtActivation = tc.wrap.focusTarget.activeFocus })
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            compare(activatedSpy.count, 1)
            compare(activatedSpy.signalArguments[0][0], "r1")
            compare(tc.wrap.shownAtActivation, false)
            compare(tc.wrap.focusAtActivation, true)
        }

        function test_back_and_menu_close_with_the_focus_on_the_item() {
            const menu = menuOf(1)
            closedSpy.target = menu
            for (const key of [Qt.Key_Escape, Qt.Key_Menu, Qt.Key_Backspace]) {
                closedSpy.clear()
                tc.wrap.focusTarget.forceActiveFocus()
                menu.open(anchorAt(548, 300, 400, 225), "card", "T", rowsOf(3, false), "")
                verify(menu.activeFocus, "the menu has the focus")
                keyClick(key)
                compare(closedSpy.count, 1)
                verify(!menu.shown)
                verify(tc.wrap.focusTarget.activeFocus, "the focus is back on the item at once")
            }
        }

        function test_every_other_key_is_taken_but_guide() {
            const menu = menuOf(1)
            menu.open(anchorAt(548, 300, 400, 225), "card", "T", rowsOf(3, false), "")
            keyClick(Qt.Key_Left)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_PageDown)
            keyClick(Qt.Key_X)
            compare(tc.wrap.leaked, [], "nothing reaches the Shell")
            verify(menu.shown)
            keyClick(Qt.Key_HomePage)
            compare(tc.wrap.leaked, [Qt.Key_HomePage], "Guide is not taken: the Shell opens the Hub")
        }

        function test_dismiss_leaves_a_focus_that_moved() {
            const menu = menuOf(1)
            menu.open(anchorAt(548, 300, 400, 225), "card", "T", rowsOf(3, false), "")
            const other = createTemporaryObject(anchorComponent, tc.wrap, { focus: true, activeFocusOnTab: true })
            other.forceActiveFocus()
            menu.dismiss()
            verify(!menu.shown)
            verify(other.activeFocus, "the Hub's (here: another item's) focus is kept")
        }

        // ---- empty, error ----

        function test_empty_menu() {
            const menu = menuOf(1)
            menu.open(anchorAt(548, 300, 400, 225), "card", "Counter Strike", [], "")
            const empty = findChild(menu, "optionsEmpty")
            verify(empty.visible)
            compare(empty.text, "No options for this yet.")
            compare(empty.font.pixelSize, Theme.typeBody)
            compare(empty.y, 36 + menu.titleHeight + 16)
            compare(sheetOf(menu).height, 36 + menu.titleHeight + 16 + 36 + 36)
            compare(menu.modalHints.length, 1)
            compare(menu.modalHints[0].action, "back")
            verify(menu.activeFocus, "the sheet holds the focus itself")
            keyClick(Qt.Key_Return)
            verify(menu.shown, "Accept does nothing on an empty menu")
            keyClick(Qt.Key_Escape)
            verify(!menu.shown)
        }

        function test_rows_hint_is_select_and_close() {
            const menu = menuOf(1)
            menu.open(anchorAt(548, 300, 400, 225), "card", "T", rowsOf(2, false), "")
            compare(menu.modalHints.map(h => (h.action ?? h.actions.join("_")) + " " + h.text).join("|"), "accept Select|back Close")
        }

        function test_the_error_note_ends_the_menu() {
            const menu = menuOf(1)
            menu.open(anchorAt(548, 300, 400, 225), "card", "Turbo Racer", rowsOf(2, false), "Store options are unavailable right now.")
            const note = findChild(menu, "optionsNote")
            verify(note.visible)
            compare(note.font.pixelSize, Theme.typeCaption)
            compare(note.x, 52, "inset spaceL")
            compare(note.y, menu.bodyTop + menu.rowsHeight + Theme.spaceS, "spaceS under the last row")
            verify(!findChild(menu, "optionsEmpty").visible)
            compare(sheetOf(menu).height, menu.bodyTop + menu.rowsHeight + Theme.spaceS + 29 + Theme.spaceS)
        }

        function test_empty_state_height_is_a_fixed_line_box() {
            const menu = menuOf(1)
            menu.open(anchorAt(548, 300, 400, 225), "card", "T", [], "")
            const empty = findChild(menu, "optionsEmpty")
            compare(empty.lineHeightMode, Text.FixedHeight)
            compare(empty.lineHeight, Math.round(Theme.typeBody * Theme.lineFactor))
            compare(empty.lineCount, 1)
            compare(sheetOf(menu).height, 36 + Math.round(Theme.typeHeadline * Theme.lineFactor) + 16 + 1 * 36 + 36)
        }

        function test_note_height_is_a_fixed_line_box() {
            const menu = menuOf(1)
            const note = findChild(menu, "optionsNote")
            const box = Math.round(Theme.typeCaption * Theme.lineFactor)
            menu.open(anchorAt(548, 300, 400, 225), "card", "T", rowsOf(2, false), "Store options are unavailable right now.")
            compare(note.lineHeightMode, Text.FixedHeight)
            compare(note.lineHeight, box)
            compare(note.lineCount, 1)
            compare(sheetOf(menu).height, menu.bodyTop + menu.rowsHeight + Theme.spaceS + 1 * box + Theme.spaceS)
            menu.dismiss()
            menu.open(anchorAt(548, 300, 400, 225), "card", "T", rowsOf(2, false),
                      "Store options are unavailable right now, so only some options are shown.")
            compare(note.lineCount, 2)
            compare(sheetOf(menu).height, menu.bodyTop + menu.rowsHeight + Theme.spaceS + 2 * box + Theme.spaceS)
        }

        // No row left: the title, the note and B Close only, without the "No options for this yet." line.
        function test_the_note_without_a_row_has_no_empty_line() {
            const menu = menuOf(1)
            menu.open(anchorAt(548, 300, 400, 225), "card", "Turbo Racer", [], "Store options are unavailable right now.")
            verify(findChild(menu, "optionsNote").visible)
            verify(!findChild(menu, "optionsEmpty").visible)
            compare(findChild(menu, "optionsNote").y, menu.bodyTop)
            compare(menu.modalHints.map(h => h.action).join(""), "back")
        }

        function test_a_long_title_is_cut_at_the_end_on_one_line() {
            const menu = menuOf(1)
            const name = "A game whose title is much too long to fit in the 456 wide line of the sheet"
            menu.open(anchorAt(548, 300, 400, 225), "card", name, rowsOf(2, false), "")
            const title = findChild(menu, "optionsTitle")
            verify(title.width <= 456)
            verify(title.text.endsWith("…"))
            compare(title.maximumLineCount, 1)
            compare(title.Accessible.name, name, "the full name is the accessible one")
            compare(title.textFormat, Text.PlainText)
        }

        // ---- rows rebuilt in place ----

        function test_rows_change_keeps_the_focus_on_the_same_action() {
            const menu = menuOf(1)
            menu.open(anchorAt(548, 300, 400, 225), "card", "T", [{ id: "play", label: "Play", icon: "play_arrow" },
                { id: "details", label: "Details", icon: "info" }, { id: "activity", label: "Your activity", icon: "bar_chart" }], "")
            keyClick(Qt.Key_Down)
            compare(menu.current, 1)
            // the game started: Play is gone, Resume and Close come first; Details is still there
            menu.rows = [{ id: "resume", label: "Resume", icon: "play_arrow" }, { id: "close", label: "Close game", icon: "close" },
                { id: "details", label: "Details", icon: "info" }, { id: "activity", label: "Your activity", icon: "bar_chart" }]
            compare(menu.current, 2)
            compare(menu.rows[menu.current].id, "details")
        }

        function test_rows_change_without_the_action_focuses_the_row_now_at_that_place() {
            const menu = menuOf(1)
            menu.open(anchorAt(548, 300, 400, 225), "card", "T", rowsOf(3, false), "")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            compare(menu.current, 2)
            menu.rows = rowsOf(2, false)
            compare(menu.current, 1, "the last row is the one now at that place")
            menu.rows = [{ id: "z", label: "Z", icon: "info" }]
            compare(menu.current, 0)
            verify(rowOf(menu, "z"))
        }

        function test_every_opening_starts_on_the_first_row() {
            const menu = menuOf(1)
            menu.open(anchorAt(548, 300, 400, 225), "card", "T", rowsOf(3, false), "")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Escape)
            menu.open(anchorAt(548, 300, 400, 225), "card", "T", rowsOf(3, false), "")
            compare(menu.current, 0)
        }

        // ---- the Hold ring and the anchored card ----

        function test_hold_ring_geometry_and_cut() {
            const ring = createTemporaryObject(ringComponent, host, { u: 1 })
            compare(ring.width, Theme.buttonHeight)
            compare(ring.height, Theme.buttonHeight)
            verify(!ring.visible)
            compare(ring.Accessible.ignored, true)
            compare(ring.glyph, "more_horiz")
            verify(Qt.colorEqual(ring.ground, Theme.glassOpaque))
            ring.shown = true
            tryVerify(() => ring.opacity >= 1, 2000, "it fades in")
            ring.progress = 0.5
            const arc = findChild(ring, "holdRingArc")
            compare(arc.strokeWidth, Theme.focusRingWidth)
            compare(arc.strokeColor, Theme.focusRing)
            compare(findChild(ring, "holdRingTrack").strokeColor, Theme.glassBorder)
            ring.shown = false
            compare(ring.opacity, 0, "a release cuts it")
            verify(!ring.visible)
        }

        function test_an_anchored_card_keeps_its_lift_but_not_its_ring() {
            const card = createTemporaryObject(cardComponent, host, { focused: true })
            compare(findChild(card, "cardRing").border.width, Theme.focusRingWidth)
            card.anchored = true
            compare(findChild(card, "cardRing").border.width, 0, "no ring")
            tryCompare(card, "scale", Theme.focusScale)
            compare(findChild(card, "cardLiftShadow").active, true, "the lift stays")
            compare(findChild(card, "cardFocusLayers").focused, true, "and the sheen")
            // the menu took the focus: the card is anchored only
            card.focused = false
            compare(card.scale, Theme.focusScale)
            compare(findChild(card, "cardRing").border.width, 0)
            card.anchored = false
            tryCompare(card, "scale", 1.0)
        }

        // ---- the options mark on a card (RUY-2041) ----

        function test_a_cards_mark_data() { return [{ tag: "art", make: cardComponent }, { tag: "cover", make: coverComponent }] }
        function test_a_cards_mark(data) {
            const card = createTemporaryObject(data.make, host, { optionsOffered: true })
            const mark = findChild(card, "cardOptionsMark")
            const art = findChild(card, "cardFocusLayers")
            verify(!mark.visible, "none at rest")
            card.focused = true
            verify(mark.visible)
            compare(mark.width, 40)
            compare(mark.height, 40)
            const end = mark.mapToItem(art, 40, 40)
            compare(Math.round(art.width - end.x), 8, "8 u in from the art's right")
            compare(Math.round(art.height - end.y), 8, "and from its foot")
            const disc = findChild(mark, "optionsMarkDisc")
            verify(disc.visible)
            compare(disc.color, Theme.toastBackground)
            compare(findChild(mark, "optionsMarkGlyph").size, 28)
            compare(findChild(mark, "optionsMarkGlyph").name, "more_horiz")
            compare(mark.Accessible.ignored, true)
            compare(mark.activeFocusOnTab, false)
            card.holdShown = true
            verify(!mark.visible, "the Hold ring has the same glyph")
            card.holdShown = false
            card.anchored = true
            verify(!mark.visible, "its menu is open")
            card.anchored = false
            verify(mark.visible)
            card.optionsOffered = false
            verify(!mark.visible, "no menu, no mark")
        }

        // The 16:9 card has its title on the art: it ends before the mark's place, and the focus does not change it.
        // ---- the dim's hole (RUY-2041) ----

        // A white page with the anchor on it; the menu dims it. `at(x, y)`: the red of the pixel, 255 bright, 178 dimmed.
        function dimmedPage(make, props, kind) {
            DeviceSettings.reducedMotion = true
            const menu = menuOf(1)
            const page = createTemporaryObject(anchorComponent, tc.wrap, { width: 1920, height: 1080, z: -2, color: "white" })
            verify(page)
            const anchor = createTemporaryObject(make, tc.wrap, Object.assign({ z: -1 }, props))
            menu.open(anchor, kind, "T", rowsOf(1, false), "")
            compare(menu.opacity, 1)
            return { menu: menu, anchor: anchor }
        }
        function shades() {
            const image = grabImage(host)
            return (x, y) => image.red(x, y)
        }

        // Cut by the left and the top edge of the screen: what is on the screen is bright, up to the edge, and the edge is dim.
        function test_an_anchor_cut_by_the_screens_edge() {
            dimmedPage(anchorComponent, { x: -100, y: -40, width: 300, height: 200, color: "white" }, "row")
            const at = shades()
            compare(at(0, 60), 255)
            compare(at(60, 0), 255)
            compare(at(120, 60), 255)
            compare(at(240, 60), 178, "beside it")
            compare(at(0, 300), 178, "the screen's edge")
            compare(at(600, 0), 178)
        }

        // A cover card: its art alone, round at all four corners, at the focus scale; the caption under it is dimmed.
        function test_the_hole_is_the_arts_outline() {
            const it = dimmedPage(coverComponent, { x: 60, y: 60, focused: true, anchored: true, title: "" }, "card")
            verify(it.anchor.artHeight < it.anchor.height, "it has a caption")
            tryCompare(it.anchor, "scale", Theme.focusScale)
            it.menu.trackAnchor()
            const w = it.anchor.width
            const h = it.anchor.height
            const hole = it.menu.hole
            fuzzyCompare(hole.x, 60 - w * 0.04, 0.01)
            fuzzyCompare(hole.y, 60 - h * 0.04, 0.01)
            fuzzyCompare(hole.width, w * 1.08, 0.01)
            fuzzyCompare(hole.height, it.anchor.artHeight * 1.08, 0.01)
            fuzzyCompare(it.menu.holeRadius, it.anchor.artRadius * 1.08, 0.01)
            const at = shades()
            const foot = Math.floor(hole.y + hole.height) - 2
            const dimmed = (x, y, what) => verify(at(x, y) < 200, what + ": " + at(x, y))
            dimmed(Math.ceil(hole.x) + 1, Math.ceil(hole.y) + 1, "the art's corner above is round")
            dimmed(Math.ceil(hole.x) + 1, foot, "and below")
            dimmed(Math.floor(hole.x + hole.width) - 2, foot, "on both sides")
            compare(at(Math.ceil(hole.x) + 2, Math.round(60 + h * 1.04) - 4), 178, "the caption")
        }

        function test_the_hole_follows_a_moving_anchor() {
            const it = dimmedPage(anchorComponent, { x: 60, y: 60, width: 300, height: 80, color: "white" }, "row")
            compare(it.menu.hole, Qt.rect(60, 60, 300, 80))
            it.anchor.y = 200
            tryCompare(it.menu, "hole", Qt.rect(60, 200, 300, 80))
        }

        // Until the sheet has faded out: a row that opens a page slides away under it.
        function test_the_hole_follows_while_the_sheet_fades() {
            const it = dimmedPage(anchorComponent, { x: 60, y: 60, width: 300, height: 80, color: "white" }, "row")
            DeviceSettings.reducedMotion = false
            it.menu.close()
            const follow = findChild(it.menu, "optionsFollow")
            verify(it.menu.visible && follow.running, "still on the screen, still following")
            it.anchor.y = 200
            follow.triggered()
            compare(it.menu.hole, Qt.rect(60, 200, 300, 80))
        }

        // The menu of an item that is not on the screen does not start with the last menu's hole.
        function test_a_hidden_anchor_has_no_hole() {
            const it = dimmedPage(anchorComponent, { x: 60, y: 60, width: 300, height: 80, color: "white" }, "row")
            it.menu.close()
            it.anchor.visible = false
            it.menu.open(it.anchor, "row", "T", rowsOf(1, false), "")
            compare(it.menu.hole, Qt.rect(0, 0, 0, 0))
        }

        // The item's view is gone: the menu and its dim go with it.
        function test_the_menu_closes_when_its_anchor_is_gone() {
            const it = dimmedPage(anchorComponent, { x: 60, y: 60, width: 300, height: 80, color: "white" }, "row")
            it.anchor.destroy()
            tryCompare(it.menu, "anchor", null)
            verify(!it.menu.shown)
            tryVerify(() => !findChild(it.menu, "optionsDim").visible, 2000)
            compare(findChild(it.menu, "optionsFollow").running, false, "and there is nothing to follow")
        }

        // The dim fades with the sheet, and nothing runs once it is gone.
        function test_the_dim_fades_with_the_sheet() {
            const menu = menuOf(1)
            const dim = findChild(menu, "optionsDim")
            const follow = findChild(menu, "optionsFollow")
            verify(!dim.visible && !follow.running)
            menu.open(anchorAt(548, 300, 400, 225), "card", "T", rowsOf(2, false), "")
            verify(dim.visible)
            verify(menu.opacity < 1, "it does not come at once")
            tryCompare(menu, "opacity", 1)
            menu.close()
            verify(dim.visible, "it fades out")
            tryVerify(() => !dim.visible, 2000)
            verify(!follow.running)
        }

        function test_the_dim_is_the_same_in_every_theme() {
            for (const theme of ["dreamglass", "daylight"]) {
                DeviceSettings.theme = theme
                tryCompare(Theme, "themeKey", theme)
                fuzzyCompare(Theme.menuDim.a, 0.3, 0.01)
                compare(Theme.menuDim.r + Theme.menuDim.g + Theme.menuDim.b, 0)
            }
            DeviceSettings.theme = "dreamglass"
        }

        // ---- the input times (04 §3.4) ----

        function test_input_times_are_not_scaled_by_motion() {
            compare(Theme.longPressMs, 500)
            compare(Theme.holdRingDelayMs, 200)
            DeviceSettings.reducedMotion = true
            compare(Theme.motionScale, 0)
            compare(Theme.longPressMs, 500, "reduced motion")
            compare(Theme.holdRingDelayMs, 200)
            DeviceSettings.reducedMotion = false
            Theme.motionFactor = 0.1
            compare(Theme.longPressMs, 500, "motionFactor 0.1")
            compare(Theme.holdRingDelayMs, 200)
            compare(Theme.guideHoldMs, 800)
            verify(Theme.holdRingDelayMs < Theme.longPressMs)
        }

        // ---- AcceptHold ----

        function press(hold, key, repeat) { return hold.press({ key: key ?? Qt.Key_Return, isAutoRepeat: repeat === true }) }
        function release(hold, key, repeat) { return hold.release({ key: key ?? Qt.Key_Return, isAutoRepeat: repeat === true }) }

        function test_a_tap_acts_on_release_and_shows_no_ring() {
            const hold = createTemporaryObject(holdComponent, host)
            tapSpy.target = hold
            longSpy.target = hold
            tapSpy.clear()
            longSpy.clear()
            verify(press(hold))
            verify(hold.pressing)
            compare(tapSpy.count, 0, "nothing on the press")
            verify(!hold.ringShown, "no ring before holdRingDelayMs")
            verify(release(hold))
            compare(tapSpy.count, 1)
            compare(longSpy.count, 0)
            verify(!hold.pressing)
            wait(Theme.holdRingDelayMs + 100)
            verify(!hold.ringShown, "and the ring does not come after a release")
            compare(longSpy.count, 0, "the timer was cancelled")
        }

        function test_a_hold_shows_the_ring_then_opens_and_its_release_does_nothing() {
            const hold = createTemporaryObject(holdComponent, host)
            tapSpy.target = hold
            longSpy.target = hold
            tapSpy.clear()
            longSpy.clear()
            press(hold)
            tryVerify(() => hold.ringShown, 2000, "the ring shows after holdRingDelayMs")
            verify(hold.heldMs >= Theme.holdRingDelayMs)
            verify(hold.ringProgress >= 0 && hold.ringProgress < 1)
            tryCompare(longSpy, "count", 1, 3000)
            verify(!hold.ringShown, "the disc goes when the menu opens")
            release(hold)
            compare(tapSpy.count, 0, "its release does nothing")
        }

        function test_the_arc_runs_linearly_from_the_ring_to_the_long_press() {
            const hold = createTemporaryObject(holdComponent, host)
            longSpy.target = hold
            longSpy.clear()
            press(hold)
            tryVerify(() => hold.ringShown, 2000)
            const early = hold.ringProgress
            tryVerify(() => hold.ringProgress > early + 0.2, 2000, "it grows")
            tryCompare(longSpy, "count", 1, 3000)
            compare(hold.ringProgress, 0)
        }

        // The press must have been seen on this item.
        function test_a_stray_release_does_nothing() {
            const hold = createTemporaryObject(holdComponent, host)
            tapSpy.target = hold
            longSpy.target = hold
            tapSpy.clear()
            longSpy.clear()
            verify(release(hold), "an Accept key is consumed")
            compare(tapSpy.count, 0)
            wait(Theme.longPressMs + 100)
            compare(longSpy.count, 0, "and starts no hold")
        }

        function test_auto_repeat_is_ignored() {
            const hold = createTemporaryObject(holdComponent, host)
            tapSpy.target = hold
            tapSpy.clear()
            press(hold)
            const held = hold.heldMs
            verify(press(hold, Qt.Key_Return, true), "a repeat is consumed")
            verify(hold.pressing)
            release(hold, Qt.Key_Return, true)
            verify(hold.pressing, "a repeat's release is not the release")
            compare(tapSpy.count, 0)
            release(hold)
            compare(tapSpy.count, 1)
            verify(held >= 0)
        }

        function test_cancel_drops_the_hold() {
            const hold = createTemporaryObject(holdComponent, host)
            tapSpy.target = hold
            longSpy.target = hold
            tapSpy.clear()
            longSpy.clear()
            press(hold)
            hold.cancel()
            verify(!hold.pressing)
            release(hold)
            compare(tapSpy.count, 0)
            wait(Theme.longPressMs + 100)
            compare(longSpy.count, 0)
        }

        function test_other_keys_and_an_inactive_hold_are_not_handled() {
            const hold = createTemporaryObject(holdComponent, host)
            verify(!press(hold, Qt.Key_Left))
            verify(!release(hold, Qt.Key_Left))
            hold.active = false
            verify(!press(hold))
            verify(!hold.pressing)
        }

        function test_the_hold_times_are_the_same_under_reduced_motion() {
            DeviceSettings.reducedMotion = true
            const hold = createTemporaryObject(holdComponent, host)
            longSpy.target = hold
            longSpy.clear()
            press(hold)
            verify(!hold.ringShown, "not at once")
            tryVerify(() => hold.ringShown, 2000, "the ring still waits holdRingDelayMs")
            verify(hold.heldMs >= Theme.holdRingDelayMs)
            compare(longSpy.count, 0, "and the menu longPressMs")
            tryCompare(longSpy, "count", 1, 3000)
            DeviceSettings.reducedMotion = false
        }
    }
}
