import QtQuick
import QtTest
import RuyaShell
import "LiveRows.js" as LiveRows

// Home's column of rows (RUY-1881, 04 §5.7, 02 §1.10) with made-up rows: the places of the rows and the cards at 1080p, the
// focus path, and where the player lands when a card or a row leaves. Home itself is in tst_home.
Item {
    id: host
    width: 1920
    height: 1080

    readonly property var a: ["a0", "a1", "a2", "a3", "a4", "a5", "a6", "a7"]
    readonly property var b: ["b0", "b1", "b2"]
    readonly property var c: ["c0", "c1", "c2", "c3", "c4", "a3", "c6", "c7", "c8", "c9", "c10", "c11"]

    Component { id: idModelComponent; IdModel {} }
    Component {
        id: columnComponent
        HomeColumn {
            anchors.fill: parent
            marginX: 96
            heroRoom: 242
            topLimit: 170
            clearBottom: 898
            titleStops: true
            onTopReached: above.forceActiveFocus()
            onLastRowGone: above.forceActiveFocus()
        }
    }

    // What stands for the hero: it takes the focus above the rows, as the Shell's does.
    Item {
        id: above
        property HomeColumn column: null
        onActiveFocusChanged: if (activeFocus && column) column.toTop()
    }
    Item { id: elsewhere }                       // a page or a menu over Home

    SignalSpy { id: acceptedSpy; signalName: "accepted" }
    SignalSpy { id: optionsSpy; signalName: "optionsRequested" }
    SignalSpy { id: titleSpy; signalName: "titleOptionsRequested" }
    SignalSpy { id: leftSpy; signalName: "lastRowGone" }

    TestCase {
        id: tc
        name: "HomeColumn"
        when: windowShown

        property HomeColumn column: null

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
        }
        function cleanup() {
            DeviceSettings.reducedMotion = false
            host.width = 1920
            above.column = null
        }

        function threeRows() {
            return [{ id: "one", title: "One", ids: host.a }, { id: "two", title: "Two", ids: host.b },
                    { id: "three", title: "Three", ids: host.c }]
        }
        function make(rows, props) {
            tc.column = createTemporaryObject(columnComponent, host, Object.assign({ rows: rows ?? threeRows() }, props ?? {}))
            verify(tc.column)
            above.column = tc.column
            for (const spy of [acceptedSpy, optionsSpy, titleSpy, leftSpy]) {
                spy.target = tc.column
                spy.clear()
            }
            tc.column.enter()
            verify(tc.column.activeFocus)
        }
        function row(id) { return findChild(tc.column, "homeRow_" + id) }
        function list(id) { return findChild(tc.column, "homeCards_" + id) }
        function card(rowId, id) {
            list(rowId).forceLayout()                  // its cards come with the next frame
            return findChild(tc.column, "homeCard_" + rowId + "_" + id)
        }
        function topOf(id) { return row(id).mapToItem(host, 0, 0).y }
        function rest(id, y) { tryVerify(() => Math.abs(topOf(id) - y) < 0.01, 2000, id + " rests at " + y + ", is at " + topOf(id)) }
        // The place of card `index` of a row when it rests: the scroll offset of 04 §5.7.
        function restOffset(rowId, offset, message) {
            tryVerify(() => Math.abs(scrolled(rowId) - offset) < 0.5, 2000,
                      message + ": offset " + scrolled(rowId) + ", expected " + offset)
        }
        // How far the row's first card is left of its place, from where the cards are drawn.
        function scrolled(rowId) {
            const l = list(rowId)
            l.forceLayout()
            return 96 + l.currentIndex * 248 - (l.currentItem.x - l.contentX)
        }
        function at() { return tc.column.currentRowId + ":" + tc.column.currentId }
        function press(key, times) {
            for (let i = 0; i < (times ?? 1); ++i)
                keyClick(key)
        }

        // Up from a row's cards, past its title: to the row above, or to the hero.
        function goUp() { press(Qt.Key_Up, 2) }

        // ---- the places ----

        function test_a_row_is_442_high_and_its_parts_lie_as_designed() {
            make()
            compare(row("one").implicitHeight, 442)
            compare(tc.column.pitch, 458)
            rest("one", 456)
            const title = findChild(tc.column, "homeRowTitle_one")
            compare(title.mapToItem(host, 0, 0), Qt.point(120, 456))
            compare(title.height, 60)
            const first = card("one", "a0")
            compare(list("one").mapToItem(host, 0, 0).y, 524)
            compare(first.width, 224)
            compare(first.artHeight, 336)
            compare(first.height, 374)
            compare(first.x - list("one").contentX, 96)
            compare(card("one", "a1").x - first.x, 248)
        }

        function test_the_focused_row_lies_at_the_slot_and_the_others_a_pitch_apart() {
            make()
            rest("one", 456)
            rest("two", 914)
            rest("three", 1372)
            keyClick(Qt.Key_Down)
            rest("two", 456)
            rest("one", -2)
            rest("three", 914)
            keyClick(Qt.Key_Down)
            rest("three", 456)
            rest("two", -2)
            goUp()
            rest("two", 456)
        }

        function test_only_the_focused_row_and_the_next_title_are_drawn_at_rest() {
            make()
            verify(row("one").cardsShown && list("one").visible)
            verify(row("two").visible, "its title peeks")
            verify(!list("two").visible, "its cards are not drawn")
            verify(!row("three").visible)
            keyClick(Qt.Key_Down)
            verify(list("two").visible, "drawn from the first step of the move")
            tryVerify(() => !row("one").visible, 2000, "the row above has faded out")
            rest("two", 456)
            verify(row("three").visible)
            verify(!list("three").visible)
            Theme.motionFactor = 4                      // a glide long enough to look into on a loaded machine
            goUp()
            verify(row("one").opacity < 1, "the row above fades in")
            tryCompare(row("one"), "opacity", 1)
            rest("one", 456)
            tryVerify(() => !list("two").visible, 2000)
        }

        function test_reduced_motion_moves_at_once() {
            DeviceSettings.reducedMotion = true
            make()
            keyClick(Qt.Key_Down)
            compare(topOf("two"), 456)
            compare(row("one").visible, false)
        }

        function test_the_row_scrolls_by_the_least_that_keeps_the_card_inside() {
            make()
            press(Qt.Key_Down, 2)
            press(Qt.Key_Left, 11)
            for (let i = 0; i < host.c.length; ++i) {
                restOffset("three", Math.max(0, 248 * i - 1504), "right to card " + i)
                keyClick(Qt.Key_Right)
            }
            const far = 248 * 11 - 1504
            for (let i = host.c.length - 1; i >= 0; --i) {
                restOffset("three", Math.min(far, 248 * i), "left to card " + i)
                keyClick(Qt.Key_Left)
            }
        }

        function test_a_card_the_safe_area_cuts_is_dimmed_but_never_the_focused_one() {
            make()
            tryCompare(card("one", "a7"), "opacity", Theme.peekOpacity)
            for (const id of host.a.slice(0, 7))
                compare(card("one", id).opacity, 1, id + " is whole")
            press(Qt.Key_Right, 7)
            tryCompare(card("one", "a7"), "opacity", 1)
            tryCompare(card("one", "a0"), "opacity", Theme.peekOpacity)
            restOffset("one", 232, "the last card")
        }

        function test_a_row_keeps_its_place_while_the_player_is_elsewhere() {
            make()
            press(Qt.Key_Right, 7)
            restOffset("one", 232, "the last card")
            keyClick(Qt.Key_Down)
            rest("two", 456)
            restOffset("one", 232, "from another row")
            goUp()
            compare(at(), "one:a7")
            restOffset("one", 232, "and back")
        }

        // Every step of a held key lands, and the view keeps up with it: a step is a card, the view is never two behind.
        function test_the_view_keeps_up_with_a_held_right() {
            Theme.motionFactor = 1.0                   // the subject is the list's motion against the key's repeat
            make()
            press(Qt.Key_Down, 2)
            press(Qt.Key_Left, 11)
            wait(Theme.glideMs * 2)
            let worst = 0
            for (let i = 1; i < host.c.length; ++i) {
                keyClick(Qt.Key_Right)
                wait(33)
                const c = list("three").currentItem
                worst = Math.max(worst, c.x + c.width - list("three").contentX)
            }
            compare(at(), "three:c11")
            verify(worst <= 1824 + 2 * 248, "the card's right edge got to " + worst)
        }

        function test_a_held_down_and_quick_turns_end_in_the_right_place() {
            Theme.motionFactor = 1.0                   // the subject is a move that is still running
            make()
            press(Qt.Key_Down, 6)
            compare(at(), "three:c0", "a held Down stops at the last row")
            wait(40)
            goUp()
            wait(40)
            keyClick(Qt.Key_Down)
            wait(40)
            goUp()
            compare(at(), "two:b0")
            rest("two", 456)
            tryCompare(row("two"), "opacity", 1)
            tryVerify(() => !row("one").visible && !list("three").visible)
            verify(tc.column.activeFocus)
        }

        // ---- the two places of the slot (RUY-2100) ----

        // Low while the player is above the rows, so high in the rows that a whole row ends where the shade starts.
        function test_the_slot_is_low_at_rest_and_up_in_the_rows() {
            make(undefined, { focus: false })
            above.forceActiveFocus()
            rest("one", 670)
            compare(tc.column.lift, 0)
            verify(!row("two").visible || topOf("two") > host.height, "the next title is not seen")
            tc.column.enter()
            rest("one", 456)
            compare(tc.column.lift, 1)
            verify(tc.column.heroFits)
            keyClick(Qt.Key_Down)
            rest("two", 456)
            press(Qt.Key_Up, 4)
            verify(above.activeFocus)
            rest("one", 670)
            compare(tc.column.lift, 0)
        }

        // Turned round half way it goes on from where it is.
        function test_a_turn_half_way_up() {
            Theme.motionFactor = 4                      // a glide long enough to look into on a loaded machine
            make()
            tryVerify(() => tc.column.lift > 0.2)
            const at = tc.column.lift
            verify(at < 1, "still on the way: " + at)
            above.forceActiveFocus()
            verify(Math.abs(tc.column.lift - at) < 0.2, "no jump: " + at + ", " + tc.column.lift)
            tryVerify(() => tc.column.lift === 0, 5000)
            compare(topOf("one"), 670)
        }

        function test_reduced_motion_has_no_glide_between_the_places() {
            DeviceSettings.reducedMotion = true
            make()
            compare(topOf("one"), 456)
            above.forceActiveFocus()
            compare(topOf("one"), 670)
        }

        // A little room, and the top of Home's content is the limit: there the covers shrink instead, 2:3 kept.
        function test_the_places_where_there_is_less_room() {
            make()
            rest("one", 456)
            tc.column.clearBottom = 897
            rest("one", 455)
            // rest() takes 0.01 px as standing still; the glide's last step still has to land on the edge.
            const bottom = () => row("one").mapToItem(host, 0, row("one").implicitHeight).y
            tryVerify(() => bottom() === 897, 2000, "its bottom is on the clear edge, is at " + bottom())
            tc.column.clearBottom = 854
            verify(tc.column.heroFits, "the hero is right under the top bar")
            tc.column.clearBottom = 853
            verify(!tc.column.heroFits)
            tc.column.clearBottom = 500
            rest("one", 170)
            compare(card("one", "a0").width, 149)
            compare(card("one", "a0").artHeight, 223.5)
            compare(row("one").implicitHeight, 329.5)
            compare(card("one", "a1").x - card("one", "a0").x, 173, "the gap stays")
            tc.column.clearBottom = 844
            rest("one", 402)
            compare(card("one", "a0").width, 224)
            goUp()
            verify(above.activeFocus)
            rest("one", 616)
            tc.column.clearBottom = 600                 // no room for the covers either: under the hero, never on it
            rest("one", 412)
        }

        // The hero with one line of reason under its title is all the room there is over the rows (04 §5.7): it stays, and one
        // pixel more does not fit.
        function test_the_hero_with_a_line_of_reason_just_fits_data() {
            return [{ tag: "1080p", u: 1 }, { tag: "720p", u: 2 / 3 }]
        }
        function test_the_hero_with_a_line_of_reason_just_fits(data) {
            const room = (218 + 8 + 36 + 24) * data.u       // the hero, `spaceXs`, the line box, `spaceM`
            make(undefined, { u: data.u, topLimit: 170 * data.u, clearBottom: 898 * data.u, heroRoom: room })
            verify(tc.column.heroFits, "the hero stays")
            tc.column.heroRoom = room + 1
            verify(!tc.column.heroFits, "one pixel more and it fades")
        }

        function test_it_stays_up_while_a_menu_has_the_focus() {
            make(undefined, { clearBottom: 844 })
            press(Qt.Key_Down)
            elsewhere.forceActiveFocus()
            rest("two", 402)
            compare(at(), "two:b0")
        }

        // ---- the focus path ----

        function test_the_focus_path() {
            make()
            compare(at(), "one:a0")
            verify(card("one", "a0").focused)
            press(Qt.Key_Right, 5)
            compare(at(), "one:a5")
            keyClick(Qt.Key_Down)
            compare(at(), "two:b2", "the same place, kept to the row's length")
            verify(!card("one", "a5").focused)
            verify(card("two", "b2").focused)
            keyClick(Qt.Key_Right)
            compare(at(), "two:b2", "clamped at the last card")
            keyClick(Qt.Key_Down)
            compare(at(), "three:c2")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Down)
            compare(at(), "three:c3", "nothing below")
            goUp()
            compare(at(), "two:b2", "Up: the card the row last had")
            goUp()
            compare(at(), "one:a5")
            goUp()
            verify(above.activeFocus, "Up from the first row")
            verify(!card("one", "a5").focused)
            tc.column.enter()
            compare(at(), "one:a5", "Down again: the card it last had")
        }

        function test_accept_and_options_act_on_the_current_card() {
            make()
            keyClick(Qt.Key_Return)
            compare(acceptedSpy.count, 1)
            keyClick(Qt.Key_Menu)
            compare(optionsSpy.count, 1)
            keyPress(Qt.Key_Return)
            tryCompare(optionsSpy, "count", 2, 2000)
            keyRelease(Qt.Key_Return)
            compare(acceptedSpy.count, 1, "the release of a long press is no tap")
        }

        // ---- the title as a stop (RUY-1882) ----

        function pill(id) { return findChild(tc.column, "homeRowPill_" + id) }
        // Exactly one thing is lit: this row's title.
        function verifyOnTitle(id) {
            verify(tc.column.activeFocus && tc.column.onTitle)
            compare(tc.column.currentRowId, id)
            compare(["one", "two", "three"].filter(r => row(r) && row(r).titleFocused), [id])
            verify(!list(id).currentItem.focused, "its card is not lit")
            compare(pill(id).border.width, Theme.focusRingWidth)
            tryCompare(pill(id), "color", Theme.focusFill)
        }

        function test_up_stops_at_the_title() {
            make()
            press(Qt.Key_Right, 3)
            keyClick(Qt.Key_Down)
            compare(at(), "two:b2")
            verify(!tc.column.onTitle, "the title is skipped on the way down")
            keyClick(Qt.Key_Up)
            verifyOnTitle("two")
            rest("two", 456)
            compare(at(), "two:b2", "the hero keeps the row's card")
            press(Qt.Key_Left)
            press(Qt.Key_Right)
            verifyOnTitle("two")
            compare(at(), "two:b2", "Left and Right do nothing")
            keyClick(Qt.Key_Down)
            compare(at(), "two:b2", "back to the card")
            verify(card("two", "b2").focused && !tc.column.onTitle)
            compare(pill("two").border.width, 0)
            press(Qt.Key_Up, 2)
            compare(at(), "one:a3")
            verify(card("one", "a3").focused, "the cards of the row above, at its own card")
            keyClick(Qt.Key_Up)
            verifyOnTitle("one")
            compare(tc.column.lift, 1, "the rows are up")
            keyClick(Qt.Key_Up)
            verify(above.activeFocus)
            verify(!tc.column.onTitle)
            rest("one", 670)
            tc.column.enter()
            verify(card("one", "a3").focused, "Down from the hero enters the cards")
        }

        function test_the_title_opens_its_menu_on_the_press() {
            make()
            keyClick(Qt.Key_Up)
            keyPress(Qt.Key_Return)
            compare(titleSpy.count, 1, "on the press")
            wait(Theme.longPressMs + 100)
            keyRelease(Qt.Key_Return)
            keyClick(Qt.Key_Menu)
            compare(titleSpy.count, 2)
            compare([acceptedSpy.count, optionsSpy.count], [0, 0], "nothing for the card")
            tc.column.titleOptionsOpenFor = "one"
            elsewhere.forceActiveFocus()                // the menu
            compare(pill("one").border.width, 0, "anchored: no ring")
            verify(!findChild(tc.column, "homeRowMark_one").visible, "and no mark")
            tryCompare(pill("one"), "color", Theme.selectedFill)
            tc.column.titleOptionsOpenFor = ""
            tc.column.forceActiveFocus()
            verifyOnTitle("one")
        }

        function test_a_title_without_a_menu_is_no_stop() {
            make(undefined, { titleStops: false })
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Up)
            compare(at(), "one:a0")
            verify(card("one", "a0").focused)
            keyClick(Qt.Key_Up)
            verify(above.activeFocus)
        }

        function test_the_pill_of_a_title() {
            make([{ id: "one", title: "One", ids: host.a }, { id: "two", title: "A very long title ".repeat(12), ids: host.b }])
            rest("one", 456)
            const title = findChild(tc.column, "homeRowTitle_one")
            const mark = findChild(tc.column, "homeRowMark_one")
            compare(pill("one").width, title.width + 48)
            const place = pill("one").mapToItem(host, 0, 0)     // the row rests to within 0.01 (rest)
            compare(place.x, 96)
            fuzzyCompare(place.y, 456, 0.01)
            compare(pill("one").height, 60)
            compare(pill("one").radius, 30)
            verify(!mark.visible)
            keyClick(Qt.Key_Up)
            verify(mark.visible, "the options mark, after the text")
            compare(mark.mapToItem(pill("one"), 0, 0).x, title.x + title.width + Theme.spaceS)
            compare(pill("one").width, title.width + 48 + Theme.spaceS + mark.width, "the pill holds it")
            compare(title.mapToItem(host, 0, 0).x, 120, "the text stays")
            compare(tc.column.Accessible.name, "One, row 1 of 2")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            verify(findChild(tc.column, "homeRowTitle_two").truncated)
            keyClick(Qt.Key_Up)
            compare(pill("two").width, 1728, "with the mark as wide as the safe area")
        }

        // The rows change while the player is on a title.
        function test_a_title_when_the_rows_change() {
            make()
            press(Qt.Key_Down)
            keyClick(Qt.Key_Up)
            without("two", "b0")
            verifyOnTitle("two")
            compare(at(), "two:b1", "the next card takes over under it")
            tc.column.rows = [tc.column.rows[1], tc.column.rows[0], tc.column.rows[2]]
            verifyOnTitle("two")
            tc.column.rows = tc.column.rows.slice(1)
            compare(at(), "one:a0", "the row below takes its place")
            verify(card("one", "a0").focused && !tc.column.onTitle, "on its cards, not on its title")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Up)
            verifyOnTitle("three")
            tc.column.rows = tc.column.rows.slice(0, 1)
            verify(above.activeFocus, "none below: the hero")
            verify(!tc.column.onTitle)
        }

        // Two rows may hold the same item: only the one the player is in lights up.
        function test_an_item_in_two_rows_is_lit_in_one() {
            make()
            press(Qt.Key_Right, 3)
            verify(card("one", "a3").focused)
            tc.column.optionsOpenFor = "a3"
            verify(card("one", "a3").anchored)
            tc.column.optionsOpenFor = ""
            press(Qt.Key_Down, 2)
            press(Qt.Key_Right, 3)
            compare(at(), "three:a3")
            tc.column.optionsOpenFor = "a3"
            verify(card("three", "a3").focused && card("three", "a3").anchored)
            verify(!card("one", "a3").focused && !card("one", "a3").anchored)
        }

        function test_select_takes_the_first_row_that_has_the_item() {
            make()
            verify(!tc.column.select("none"))
            verify(tc.column.select("c4"))
            compare(at(), "three:c4")
            verify(tc.column.select("a3"))
            compare(at(), "one:a3")
        }

        function test_with_the_focus_above_the_column_is_at_its_first_row() {
            make()
            press(Qt.Key_Down, 2)
            above.forceActiveFocus()                   // Home by the nav or LB, from row 3
            compare(tc.column.currentRowId, "one")
            rest("one", 670)
        }

        // ---- cards and rows that leave ----

        function without(rowId, id) {
            tc.column.rows = tc.column.rows.map(r => r.id === rowId ? { id: r.id, title: r.title, ids: r.ids.filter(i => i !== id) } : r)
        }

        function test_the_next_card_takes_over_else_the_previous() {
            make()
            press(Qt.Key_Right, 2)
            without("one", "a2")
            compare(at(), "one:a3")
            verify(card("one", "a3").focused)
            press(Qt.Key_Right, 5)
            compare(at(), "one:a7")
            without("one", "a7")
            compare(at(), "one:a6")
            verify(tc.column.activeFocus)
            restOffset("one", 0, "six cards fit")
        }

        // Only the row's end moved here: the current card keeps its number.
        function test_the_row_closes_up_when_cards_behind_the_current_one_leave() {
            make([{ id: "one", title: "One", ids: host.a.concat(["b1", "b2", "b3"]) }])
            tc.column.enter()
            press(Qt.Key_Right, 10)
            restOffset("one", 976, "the last card")
            press(Qt.Key_Left, 3)
            compare(at(), "one:a7")
            restOffset("one", 976, "a card inside scrolls nothing")
            tc.column.rows = [{ id: "one", title: "One", ids: host.a }]
            compare(at(), "one:a7")
            // The list pulls itself back too; the row's own number is where its next move starts.
            compare(findChild(tc.column, "homeRow_one").offset, 232)
            restOffset("one", 232, "no empty place behind the last card")
        }

        // The Shell makes the column before it has a size, and the cards come in two lists (Steam's after the sign-in).
        function test_the_first_card_lies_at_the_edge_however_the_row_came_to_be() {
            host.width = 0
            make([{ id: "one", title: "One", ids: host.a }])
            above.forceActiveFocus()
            host.width = 1920
            restOffset("one", 0, "sized after it was made")
            tc.column.rows = [{ id: "one", title: "One", ids: ["n0", "n1", "n2"].concat(host.a) }]
            compare(at(), "one:n0")
            restOffset("one", 0, "cards came in front")
            tc.column.enter()
            press(Qt.Key_Right, 10)
            restOffset("one", 976, "the last card")
            host.width = 1280
            restOffset("one", 10 * 248 - (1280 - 192 - 224), "a narrower screen keeps the card inside")
        }

        function test_the_focus_stays_on_its_item_when_the_row_changes() {
            make()
            press(Qt.Key_Right, 4)
            const held = LiveRows.track(card("one", "a4"))
            const other = LiveRows.track(card("two", "b1"))
            tc.column.rows = [{ id: "one", title: "One", ids: ["a4", "n0", "a0", "a1", "a2", "a3", "a5", "a6"] }, threeRows()[1], threeRows()[2]]
            compare(at(), "one:a4")
            compare(row("one").currentIndex, 0)
            LiveRows.verifySame(tc, held, "a card that moved")
            LiveRows.verifySame(tc, other, "a card of another row")
        }

        // What is wrong with a row at rest, "" when nothing: every place in sight holds its own card, nothing else is drawn
        // there, and the current card is the wanted one, whole inside the safe area.
        function rowFault(ids, currentId) {
            const l = list("one")
            const r = row("one")
            if (r.currentId !== currentId || l.currentItem?.itemId !== currentId)
                return "the current card is " + r.currentId + " / " + l.currentItem?.itemId + ", not " + currentId
            const x = card => card.x - l.contentX
            const cards = [...l.contentItem.children].filter(c => c.itemId !== undefined && c.visible)
            if (x(l.currentItem) < 95.5 || x(l.currentItem) + 224 > 1920 - 95.5)
                return currentId + " is at " + x(l.currentItem)
            const first = x(l.currentItem) - ids.indexOf(currentId) * 248       // where that puts the row's first card
            if (first > 96.5 || (ids.length > 7 && first + ids.length * 248 - 24 < 1920 - 96.5))
                return "the row starts at " + first
            for (let i = 0; i < ids.length; ++i) {
                const place = first + i * 248
                if (place + 224 <= 0 || place >= 1920)
                    continue
                const here = cards.filter(c => Math.abs(x(c) - place) < 124).map(c => c.itemId)
                if (here.join() !== ids[i] || Math.abs(x(cards.find(c => c.itemId === ids[i])) - place) > 0.5)
                    return "place " + i + " holds [" + here + "], not " + ids[i]
            }
            const strays = cards.filter(c => x(c) + 224 > 0 && x(c) < 1920
                                             && (x(c) < first - 1 || x(c) > first + (ids.length - 1) * 248 + 1))
            return strays.length > 0 ? "drawn outside the row: " + strays.map(c => c.itemId) : ""
        }
        function moved(ids, from, to) {
            const out = ids.slice()
            out.splice(to, 0, out.splice(from, 1)[0])
            return out
        }
        // A long row whose cards change places: the view takes the moves in one by one, and the scroll may not get between.
        function test_every_card_is_in_its_place_after_a_move_data() {
            return [{ tag: "first to the end", change: (ids, at) => moved(ids, 0, ids.length - 1) },
                    { tag: "current to the end", change: (ids, at) => moved(ids, at, ids.length - 1) },
                    { tag: "first to the middle", change: (ids, at) => moved(ids, 0, ids.length >> 1) },
                    { tag: "last to the front", change: (ids, at) => moved(ids, ids.length - 1, 0) },
                    { tag: "reverse", change: (ids, at) => ids.slice().reverse() },
                    { tag: "half of them leave", change: (ids, at) => ids.filter((id, i) => i === at || i % 2 === 1) },
                    { tag: "as many join between", change: (ids, at) => ids.reduce((out, id) => out.concat("new" + id, id), []) }]
        }
        function test_every_card_is_in_its_place_after_a_move(data) {
            const faults = []
            for (const n of [7, 8, 10, 24, 40]) {
                const ids = Array.from({ length: n }, (_, i) => "i" + i)
                // The current card, and last the row at its first card without the player: it stays at the first.
                for (const [at, inside] of [[0, true], [1, true], [n >> 1, true], [n - 2, true], [n - 1, true], [0, false]]) {
                    make([{ id: "one", title: "One", ids: ids }])
                    if (!inside)
                        above.forceActiveFocus()
                    compare(tc.column.inRows, inside)
                    row("one").show(at)
                    tryCompare(row("one"), "currentId", ids[at])
                    tryVerify(() => rowFault(ids, ids[at]) === "", 1000, "before: " + rowFault(ids, ids[at]))
                    const after = data.change(ids, at)
                    tc.column.rows = [{ id: "one", title: "One", ids: after }]
                    const wanted = inside ? ids[at] : after[0]
                    let fault = ""
                    for (let i = 0; i < 30 && (i < 3 || fault !== ""); ++i) {
                        wait(10)
                        fault = rowFault(after, wanted)
                    }
                    if (fault !== "")
                        faults.push(n + " cards, " + (inside ? "on " + at : "not in the row") + ": " + fault)
                    tc.column.destroy()
                }
            }
            compare(faults.join("; "), "")
        }

        // The current card stands where the scroll says at every moment, also when cards come and go at its front while it scrolls: the
        // list then moves its `originX`, and the place follows at once (RUY-2070).
        function test_the_scroll_keeps_its_place_when_the_cards_change_on_the_way() {
            const ids = Array.from({ length: 24 }, (_, i) => "i" + i)
            const faults = []
            for (let step = 0; step < 24; ++step) {
                make([{ id: "one", title: "One", ids: ids }])
                const list = findChild(tc.column, "homeCards_one")
                row("one").show(step % 2 ? 23 : 12)
                wait(step % 4 < 2 ? 0 : 300)
                row("one").show(step % 2 ? 2 : 20)
                wait(step * 6)
                tc.column.rows = [{ id: "one", title: "One", ids: moved(ids, 23, 0) }]
                for (let i = 0; i < 20; ++i) {
                    const card = row("one").currentCard()
                    const off = card.x - list.contentX - (row("one").marginX + list.currentIndex * 248 - list.shown)
                    if (Math.abs(off) > 0.5)
                        faults.push(step + "/" + i + ": " + off.toFixed(1))
                    wait(8)
                }
                tc.column.destroy()
            }
            compare(faults.join(", "), "")
        }

        // A new UI size lays the cards out later, in the next frame, and moves the list's origin when cards have come in front
        // of it since (its first card then lies at a negative x): the current card stands where the scroll says all the same.
        function test_the_scroll_keeps_its_place_at_a_new_size() {
            const ids = Array.from({ length: 24 }, (_, i) => "i" + i)
            const faults = []
            for (const at of [12, 23]) {
                make([{ id: "one", title: "One", ids: ids }])
                const list = findChild(tc.column, "homeCards_one")
                row("one").show(at)
                tryVerify(() => list.shown === row("one").offset, 1000)
                wait(50)
                tc.column.rows = [{ id: "one", title: "One", ids: ["n0", "n1", "n2"].concat(ids) }]
                tryVerify(() => list.originX < 0, 1000, "cards came in front")
                for (const u of [1.25, 1, 0.75, 1]) {
                    tc.column.u = u
                    tc.column.marginX = 96 * u
                    const off = () => list.currentItem.x - list.contentX - (row("one").marginX + list.currentIndex * row("one").cardStep - list.shown)
                    for (let i = 0; i < 12; ++i)
                        wait(16)
                    if (Math.abs(off()) > 0.5)
                        faults.push(at + " at " + u + ": " + off().toFixed(1))
                }
                tc.column.destroy()
            }
            compare(faults.join(", "), "")
        }

        // What arrives in front of the first card while the player is on the hero is what the hero shows.
        function test_a_row_at_its_first_card_stays_there_while_the_player_is_not_in_it() {
            make()
            const grown = [{ id: "one", title: "One", ids: ["n0"].concat(host.a) }, threeRows()[1], threeRows()[2]]
            above.forceActiveFocus()
            tc.column.rows = grown
            compare(at(), "one:n0")
            tc.column.rows = threeRows()
            tc.column.enter()
            tc.column.rows = grown
            compare(at(), "one:a0", "the player is on that card: it stays the current one")
            keyClick(Qt.Key_Right)
            above.forceActiveFocus()
            tc.column.rows = threeRows()
            compare(at(), "one:a1", "not at the first card: its item")
        }

        function test_the_row_below_takes_over_when_a_row_leaves() {
            make()
            press(Qt.Key_Down)
            rest("two", 456)
            const third = LiveRows.track(row("three"))
            tc.column.rows = threeRows().map(r => r.id === "two" ? { id: "two", title: "Two", ids: [] } : r)
            compare(at(), "three:c0")
            verify(tc.column.activeFocus)
            verify(card("three", "c0").focused)
            fuzzyCompare(topOf("three"), 456, 0.05, "in its place at once")
            compare(leftSpy.count, 0)
            LiveRows.verifySame(tc, third, "the row that stays")
        }

        // With the focus on the hero or the nav the column is at its first row (04 §5.7), whichever row that is now.
        function test_above_the_rows_the_column_stays_at_the_first_row_data() {
            return [{ tag: "a row arrives above", order: ["new", "one", "two", "three"] },
                    { tag: "two rows swap", order: ["two", "one", "three"] }]
        }
        function test_above_the_rows_the_column_stays_at_the_first_row(data) {
            make()
            above.forceActiveFocus()
            tc.column.toTop()
            const all = threeRows().concat([{ id: "new", title: "New", ids: ["n0", "n1"] }])
            tc.column.rows = data.order.map(id => all.find(r => r.id === id))
            compare(tc.column.currentRowId, data.order[0])
            rest(data.order[0], 670)
            verify(list(data.order[0]).visible, "its cards are drawn")
            tc.column.enter()
            compare(tc.column.currentRowId, data.order[0], "Down enters the first row")
        }

        // Back from a game the column stays with its card when the rows change, also into another row, until the player acts:
        // then the next card takes over as always (it is hidden from its Options menu).
        function test_the_card_of_the_game_is_followed_until_a_key_data() {
            return [{ tag: "no key", key: 0 }, { tag: "Menu", key: Qt.Key_Menu }, { tag: "Accept", key: Qt.Key_Return }]
        }
        function test_the_card_of_the_game_is_followed_until_a_key(data) {
            make()
            const id = threeRows()[0].ids[0]
            verify(tc.column.comeBack(id, "one"))
            tc.column.forceActiveFocus()
            if (data.key)
                keyClick(data.key)
            tc.column.rows = tc.column.rows.map(r => ({ id: r.id, title: r.title,
                                                       ids: r.id === "one" ? r.ids.slice(1) : r.id === "three" ? r.ids.concat([id]) : r.ids }))
            wait(0)
            compare([tc.column.currentRowId, tc.column.currentId], data.key ? ["one", threeRows()[0].ids[1]] : ["three", id])
            verify(tc.column.activeFocus)
        }
        function test_a_followed_game_in_no_row_gives_the_hero_the_focus() {
            make()
            const id = threeRows()[0].ids[0]
            verify(tc.column.comeBack(id, "one"))
            tc.column.forceActiveFocus()
            without("one", id)
            tryVerify(() => above.activeFocus)
            compare(leftSpy.count, 1)
        }

        function test_an_id_that_stood_twice_is_cut_to_the_list() {
            const model = createTemporaryObject(idModelComponent, host)
            const ids = () => Array.from({ length: model.count }, (_, i) => model.get(i).itemId)
            model.sync(["d", "b", "a", "a", "d", "a"])
            compare(ids(), ["d", "b", "a", "a", "d", "a"])
            model.sync(["d"])
            compare(ids(), ["d"])
        }

        function test_a_row_that_leaves_above_moves_nothing() {
            make()
            press(Qt.Key_Down, 2)
            keyClick(Qt.Key_Right)
            rest("three", 456)
            tc.column.rows = threeRows().slice(1)
            compare(topOf("three"), 456)
            compare(at(), "three:c1")
        }

        function test_the_last_row_leaving_sends_the_player_to_the_hero() {
            make()
            press(Qt.Key_Down, 2)
            tc.column.rows = threeRows().slice(0, 2)
            compare(leftSpy.count, 1)
            verify(above.activeFocus)
            compare(tc.column.currentRowId, "one")
            rest("one", 670)
        }

        function test_all_rows_leaving_sends_the_player_to_the_hero() {
            make()
            tc.column.rows = []
            verify(tc.column.empty)
            compare(tc.column.currentId, "")
            verify(above.activeFocus)
            tc.column.rows = threeRows()
            compare(at(), "one:a0")
        }

        // The game that was played out of the last row: Home learns it while the game or a page has the focus.
        function test_a_row_that_left_meanwhile_is_told_when_the_focus_comes_back() {
            make()
            press(Qt.Key_Down, 2)
            elsewhere.forceActiveFocus()
            tc.column.rows = threeRows().slice(0, 2)
            compare(leftSpy.count, 0)
            verify(elsewhere.activeFocus)
            tc.column.forceActiveFocus()
            compare(leftSpy.count, 1)
            verify(above.activeFocus)
        }
    }
}
