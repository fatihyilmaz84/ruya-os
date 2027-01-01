import QtQuick
import QtTest
import RuyaShell

// SettingsPane scrolling to the last stop (RUY-1907). Rows after the last row that can hold the focus (a group label and its
// note: the credits of an app's Settings) can be brought into view by nothing but that stop, so the pane shows all of them
// with it when they fit, with the row above first; when they do not fit, the focused row stays whole and in view.
// And a pane too low for the row above, the focused row and what lies under it (RUY-2454): a note comes with its row before the
// row above does, the heading of the next rows does not.
// Several notes under one row (RUY-2499, 04 §5.20): each that the pane holds is seen whole on the way down and on the way
// up, and a focused note that stops being a stop while the pane is away leaves the focus on its own row.
Item {
    id: host
    width: 800
    height: 700

    SettingsPane {
        id: pane
        objectName: "pane"
        width: 800
        height: 360
        u: 1

        Repeater {
            model: 9
            SettingRow {
                required property int index
                objectName: "fact" + index
                kind: "info"
                label: "Fact " + index
                value: String(index)
            }
        }
        GroupLabel {
            objectName: "tailLabel"
            text: "Credits"
        }
        SettingNote {
            objectName: "tailNote"
            text: "Names come from the database."
        }
    }

    SettingsPane {
        id: lowPane
        width: 800
        height: 360
        u: 1

        SettingRow { objectName: "above"; kind: "info"; label: "Above"; value: "1" }
        SettingRow { objectName: "beforeHeading"; kind: "info"; label: "Before the heading"; value: "2" }
        GroupLabel { objectName: "heading"; text: "Heading" }
        SettingRow { objectName: "underHeading"; kind: "info"; label: "Under the heading"; value: "3" }
        SettingRow { objectName: "noted"; kind: "info"; label: "Noted"; value: "4" }
        SettingNote { objectName: "note"; text: "What the row above it means." }
        SettingRow { objectName: "last"; kind: "info"; label: "Last"; value: "5" }
    }

    SettingsPane {
        id: notesPane
        width: 800
        height: 360
        u: 1

        SettingRow { id: rowA; objectName: "rowA"; kind: "info"; label: "A"; value: "1" }
        GroupLabel { id: headingB; visible: false; text: "Heading" }
        SettingNote {
            id: upper
            objectName: "upperNote"
            visible: false
            text: "What stands over B when it is the first row, or the first under a heading."
        }
        SettingRow { objectName: "rowB"; kind: "info"; label: "B"; value: "2" }
        SettingNote {
            objectName: "note1"
            text: "The first note under B, long enough to take two lines of a pane this wide, so that it and the ones under it do not all come with their row in a low pane."
        }
        SettingNote { objectName: "note2"; text: "The second note under B." }
        SettingNote { id: third; objectName: "note3"; text: "The third note under B." }
        SettingRow { objectName: "rowC"; kind: "info"; label: "C"; value: "3" }
        SettingRow { objectName: "rowD"; kind: "info"; label: "D"; value: "4" }
    }

    // Rows, headings and notes as pages mix them: a note over the first row and over the first under a heading, rows
    // with none, one, two and three notes under them.
    SettingsPane {
        id: mixedPane
        width: 800
        height: 360
        u: 1

        SettingNote { text: "Over the first row: what this pane is about, long enough to take two lines of a pane this wide, or nearly so." }
        SettingRow { objectName: "m1"; kind: "info"; label: "One"; value: "1" }
        SettingNote { text: "Under the first." }
        SettingRow { kind: "info"; label: "Two"; value: "2" }
        GroupLabel { text: "A group" }
        SettingNote { text: "Over the first row of the group." }
        SettingRow { kind: "info"; label: "Three"; value: "3" }
        SettingNote { text: "Under the third." }
        SettingRow { kind: "info"; label: "Four"; value: "4" }
        SettingNote { text: "The first under the fourth, long enough to take two lines of a pane this wide, so that three do not all come with the row." }
        SettingNote { text: "The second under the fourth." }
        SettingNote { text: "The third under the fourth." }
        GroupLabel { text: "Another" }
        SettingRow { kind: "info"; label: "Five"; value: "5" }
        SettingNote { text: "Under the fifth." }
        GroupLabel { text: "The last" }
        SettingNote { text: "Over the sixth." }
        SettingRow { kind: "info"; label: "Six"; value: "6" }
        SettingNote { text: "The first under the sixth." }
        SettingNote { text: "The second under the sixth, long enough to take two lines of a pane this wide, as the others do." }
        SettingRow { objectName: "m7"; kind: "info"; label: "Seven"; value: "7" }
    }

    // What stands over the first stop and takes no focus (dots, a title): nothing but that stop brings it back (RUY-2542).
    SettingsPane {
        id: headPane
        width: 800
        height: 360
        u: 1

        Rectangle { objectName: "dots"; width: 100; height: 40 }
        Rectangle { objectName: "title"; width: 400; height: 60 }
        SettingRow { objectName: "h1"; kind: "info"; label: "One"; value: "1" }
        SettingRow { objectName: "h2"; kind: "info"; label: "Two"; value: "2" }
        SettingRow { objectName: "h3"; kind: "info"; label: "Three"; value: "3" }
    }

    // A pane with one stop, something over it and under it that takes no focus.
    SettingsPane {
        id: onePane
        width: 800
        height: 360
        u: 1

        Rectangle { objectName: "over"; width: 100; height: 120 }
        SettingRow { objectName: "only"; kind: "action"; label: "Try again" }
        SettingRow { objectName: "message"; kind: "info"; enabled: false; label: "Nothing here." }
    }

    // A note over the first row that is too long to be seen with it: the note is the first stop.
    SettingsPane {
        id: notedHeadPane
        width: 800
        height: 360
        u: 1

        Rectangle { objectName: "nTitle"; width: 400; height: 60 }
        SettingNote {
            objectName: "nNote"
            text: "What this pane is about, long enough to take two lines of a pane this wide, so that it and the row do not both fit under the title."
        }
        SettingRow { objectName: "n1"; kind: "info"; label: "One"; value: "1" }
    }

    // An ungrouped pane with a heading: on top of the view it sits flush, its headroom scrolled past (RUY-2542).
    SettingsPane {
        id: flushPane
        width: 800
        height: 360
        u: 1

        SettingRow { objectName: "f1"; kind: "info"; label: "One"; value: "1" }
        SettingRow { objectName: "f2"; kind: "info"; label: "Two"; value: "2" }
        GroupLabel { objectName: "flushHeading"; text: "What it can do" }
        SettingRow { objectName: "f3"; kind: "info"; label: "Three"; value: "3" }
        SettingRow { objectName: "f4"; kind: "info"; label: "Four"; value: "4" }
    }

    TestCase {
        id: tc
        name: "SettingsPaneTail"
        when: windowShown

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            pane.height = 360
            pane.forceActiveFocus()
        }

        function part(body, name) { return findChild(body, name) }
        // `body` as high as `names` need, from the first one's top to the last one's bottom, and its focus on `on`, at the
        // pane's top.
        function lay(body, from, to, on) {
            const a = part(body, from)
            const b = part(body, to)
            body.height = 500
            tryVerify(() => a.height > 0 && b.height > 0 && b.y >= a.y)
            body.height = b.y + b.height - a.y + 2
            body.forceActiveFocus()
            part(body, on).forceActiveFocus()
            body.showTop()
            body.ensureFocusedVisible()
            wait(20)                // the stops are decided
        }

        function test_the_first_row_brings_back_what_stands_over_it() {
            lay(headPane, "dots", "h1", "h1")
            const dots = part(headPane, "dots")
            const title = part(headPane, "title")
            const first = part(headPane, "h1")
            verify(inView(dots, headPane) && inView(title, headPane) && inView(first, headPane), "opened at the top")
            keyClick(Qt.Key_Down)
            verify(part(headPane, "h2").activeFocus)
            verify(!inView(dots, headPane), "the dots went up with the scroll")
            keyClick(Qt.Key_Up)
            verify(first.activeFocus)
            tryVerify(() => inView(dots, headPane) && inView(title, headPane), 2000, "the dots and the title are back")
            verify(inView(first, headPane), "the row is whole")
            keyClick(Qt.Key_Up)
            verify(first.activeFocus)
            verify(inView(dots, headPane) && inView(first, headPane), "Up on the first row stays there")
        }

        // The view was left elsewhere while the first row has the focus: Up brings the top back.
        function test_up_on_the_first_row_scrolls_to_the_top() {
            lay(headPane, "dots", "h1", "h1")
            headPane.height = 500
            wait(20)
            const first = part(headPane, "h1")
            headPane.height = part(headPane, "h1").y + first.height + 2
            wait(20)
            const dots = part(headPane, "dots")
            part(headPane, "h2").forceActiveFocus()
            headPane.ensureFocusedVisible()
            first.forceActiveFocus()            // by code, with no scroll
            verify(!inView(dots, headPane))
            keyClick(Qt.Key_Up)
            verify(first.activeFocus)
            tryVerify(() => inView(dots, headPane) && inView(first, headPane), 2000, "the top is back")
        }

        // The row and everything over it are taller than the pane: the view starts as high as the row stays whole.
        function test_the_first_row_stays_whole_where_the_top_does_not_fit() {
            lay(headPane, "title", "h1", "h1")
            const first = part(headPane, "h1")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Up)
            verify(first.activeFocus)
            tryVerify(() => inView(part(headPane, "title"), headPane), 2000, "as high as the title")
            verify(inView(first, headPane), "the row is whole")
            verify(!inView(part(headPane, "dots"), headPane), "the dots do not fit")
        }

        function test_a_pane_with_one_stop_opens_at_its_top_and_shows_both_ends() {
            lay(onePane, "over", "only", "only")
            const over = part(onePane, "over")
            const row = part(onePane, "only")
            const message = part(onePane, "message")
            verify(inView(over, onePane) && inView(row, onePane), "opened at the top")
            verify(!inView(message, onePane))
            keyClick(Qt.Key_Down)
            verify(row.activeFocus)
            tryVerify(() => inView(message, onePane), 2000, "Down shows what lies under it")
            verify(inView(row, onePane), "the row is whole")
            onePane.reflow()
            wait(20)
            verify(inView(message, onePane), "and a new layout keeps it")
            keyClick(Qt.Key_Up)
            tryVerify(() => inView(over, onePane), 2000, "Up brings the top back")
            verify(inView(row, onePane))
        }

        function test_a_first_stop_that_is_a_note_brings_back_what_stands_over_it() {
            const note = part(notedHeadPane, "nNote")
            const title = part(notedHeadPane, "nTitle")
            const first = part(notedHeadPane, "n1")
            notedHeadPane.height = 500
            tryVerify(() => note.height > 0 && first.y > note.y)
            notedHeadPane.height = note.y + note.naturalHeight + 2 * Theme.spaceXs + 2
            notedHeadPane.forceActiveFocus()
            tryVerify(() => note.stop, 2000, "the note is a stop")
            first.forceActiveFocus()
            notedHeadPane.ensureFocusedVisible()
            verify(!inView(title, notedHeadPane))
            keyClick(Qt.Key_Up)
            verify(note.activeFocus, "the note has the focus")
            tryVerify(() => inView(title, notedHeadPane), 2000, "with the title over it")
            verify(inView(note, notedHeadPane))
        }

        // "What it can do" (RUY-2499's review): a heading whose headroom and first row do not fit together.
        function test_a_heading_of_an_ungrouped_pane_sits_flush_on_top() {
            const heading = part(flushPane, "flushHeading")
            const third = part(flushPane, "f3")
            flushPane.height = 500
            tryVerify(() => heading.height > 0 && third.y > heading.y)
            flushPane.height = third.y + third.height - heading.y - heading.headroom + 2
            verify(third.y + third.height - heading.y > flushPane.height, "not with its headroom")
            flushPane.forceActiveFocus()
            part(flushPane, "f1").forceActiveFocus()
            flushPane.ensureFocusedVisible()
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            verify(third.activeFocus)
            const words = findChild(heading, "groupLabelText")
            const at = words.mapToItem(flushPane.viewport, 0, 0).y
            verify(at >= -0.5, "the heading's words are in view: " + at)
            verify(inView(third, flushPane), "with its first row")
        }

        function row(n) { return findChild(pane, "fact" + n) }

        // The bottom of an item in the pane's viewport, and whether it lies inside.
        // A label is read from its text: on top of the view its headroom is scrolled past (RUY-1912, RUY-2542).
        function inView(item, within) {
            const view = (within ?? pane).viewport
            const top = item.mapToItem(view, 0, (within ?? pane).headroomOf(item)).y
            const bottom = item.mapToItem(view, 0, item.height).y
            return top >= -0.5 && bottom <= view.height + 0.5
        }

        // A pane that holds exactly fact 4 to the label under the last fact: the one-row look-ahead puts the label last in view and
        // cuts the note, so only the last stop's own rule can show it.
        function sizeToHold(first) {
            const label = findChild(pane, "tailLabel")
            tryVerify(() => label.height > 0 && row(8).height > 0)
            pane.height = label.y + label.height - row(first).y + 2
            tryVerify(() => pane.viewport.height > 0)
        }

        function walkToTheEnd() {
            tryVerify(() => row(8) !== null && findChild(pane, "tailNote").height > 0)
            row(0).forceActiveFocus()
            pane.ensureFocusedVisible()
            for (let i = 0; i < 8; ++i)
                keyClick(Qt.Key_Down)
            verify(row(8).activeFocus, "the last fact has the focus")
        }

        // The pane is shorter than its rows: the note is out of sight until the last stop has the focus.
        function test_the_last_stop_shows_what_lies_under_it() {
            sizeToHold(4)
            walkToTheEnd()
            const note = findChild(pane, "tailNote")
            tryVerify(() => inView(note), 2000, "the whole note is in view")
            verify(inView(findChild(pane, "tailLabel")), "and its label")
            verify(inView(row(8)), "with the last fact")
        }

        // A stop before the last one keeps the one-row look-ahead: the note is not pulled in.
        function test_a_stop_before_the_last_keeps_the_one_row_look_ahead() {
            sizeToHold(4)
            walkToTheEnd()
            keyClick(Qt.Key_Up)
            verify(row(7).activeFocus)
            tryVerify(() => inView(row(7)), 2000, "the focused fact is whole in view")
            verify(inView(row(8)), "the row below it is in view")
        }

        // Too short to hold the last fact and what lies under it: the fact itself is in view.
        function test_a_pane_too_short_for_the_tail_keeps_the_last_fact_in_view() {
            pane.height = 150
            walkToTheEnd()
            tryVerify(() => inView(row(8)), 2000, "the last fact is in view")
        }

        // Down from `above` to `row` in a pane that holds `row` with either neighbour and not with both.
        function stepInALowPane(above, row, under) {
            const a = findChild(lowPane, above)
            const r = findChild(lowPane, row)
            const n = findChild(lowPane, under)
            tryVerify(() => a.height > 0 && r.y > a.y && n.y > r.y)
            lowPane.height = Math.max(r.y + r.height - a.y, n.y + n.height - r.y) + 2
            verify(n.y + n.height - a.y > lowPane.height, "all three do not fit")
            lowPane.forceActiveFocus()
            a.forceActiveFocus()
            lowPane.ensureFocusedVisible()
            keyClick(Qt.Key_Down)
            verify(r.activeFocus)
            verify(inView(r, lowPane), "the focused row is whole in view")
        }

        function test_a_low_pane_shows_the_note_of_the_focused_row() {
            stepInALowPane("underHeading", "noted", "note")
            verify(inView(findChild(lowPane, "note"), lowPane), "with its note")
        }

        function note(n) { return findChild(notesPane, "note" + n) }
        function noteSeen(body, seen) {
            for (const item of body.laidOutRows()) {
                if (inView(item, body))
                    seen.add(item)
            }
        }
        // Walks `body` with `key` from the end it starts at (the row `from`, or a note that is a stop past it) to the other,
        // and notes every item that is whole in view on the way.
        function walk(body, key, from, seen) {
            from.forceActiveFocus()
            body.ensureFocusedVisible()
            for (let step = 0; step < 3; ++step)
                keyClick(key === Qt.Key_Down ? Qt.Key_Up : Qt.Key_Down)
            for (let step = 0; step < 40; ++step) {
                noteSeen(body, seen)
                keyClick(key)
            }
        }
        // Every item of `body` that the pane holds by itself has been whole on the way down and on the way up.
        function verifyEverythingWasSeen(body, first, last) {
            for (const [key, from, way] of [[Qt.Key_Down, first, "down"], [Qt.Key_Up, last, "up"]]) {
                const seen = new Set()
                walk(body, key, from, seen)
                const list = body.laidOutRows()
                for (let k = 0; k < list.length; ++k) {
                    const item = list[k]
                    let needs = body.isNote(item) ? item.naturalHeight + 2 * Theme.spaceXs : item.height
                    // A heading is read with what stands under it (in a grouped pane it is never shown alone): from its
                    // text to the end of that item's box, which a stop's frame makes higher than its words.
                    if ((item as GroupLabel) !== null)
                        needs = list[k + 1].y + list[k + 1].height - body.topOf(item)
                    if (needs <= body.height)
                        verify(seen.has(item), "'" + (item.text ?? item.label) + "' was whole on the way " + way)
                }
            }
        }

        function test_every_note_under_a_row_is_seen_whole_data() {
            const rows = []
            for (const [notes, heading, over] of [[2, false, false], [3, false, false], [3, true, false],
                                                  [1, false, true], [2, false, true], [1, true, true], [2, true, true]]) {
                for (let h = 130; h <= (over ? 300 : 470); h += 10)
                    rows.push({ tag: (over ? "a note over, " : "") + notes + " under" + (heading ? ", a heading, " : ", ") + h,
                                notes: notes, heading: heading, over: over, h: h })
            }
            return rows
        }
        function test_every_note_under_a_row_is_seen_whole(data) {
            headingB.visible = data.heading
            upper.visible = data.over
            rowA.visible = !(data.over && !data.heading)      // else the note would be under A
            findChild(notesPane, "note2").visible = data.notes > 1
            third.visible = data.notes > 2
            notesPane.grouped = data.heading
            notesPane.height = data.h
            notesPane.forceActiveFocus()
            tryVerify(() => note(1).height > 0 && findChild(notesPane, "rowD").y > note(data.notes).y)
            wait(50)                // the column is laid out and the stops are decided
            verifyEverythingWasSeen(notesPane, rowA.visible ? rowA : findChild(notesPane, "rowB"), findChild(notesPane, "rowD"))
        }

        function test_every_text_of_a_mixed_pane_is_seen_whole_data() {
            const rows = []
            for (const grouped of [false, true]) {
                for (let h = 100; h <= 460; h += 10)
                    rows.push({ tag: (grouped ? "grouped, " : "plain, ") + h, grouped: grouped, h: h })
            }
            return rows
        }
        function test_every_text_of_a_mixed_pane_is_seen_whole(data) {
            mixedPane.grouped = data.grouped
            mixedPane.height = data.h
            mixedPane.forceActiveFocus()
            tryVerify(() => findChild(mixedPane, "m7").y > 0)
            wait(50)
            verifyEverythingWasSeen(mixedPane, findChild(mixedPane, "m1"), findChild(mixedPane, "m7"))
        }

        function test_a_note_that_is_no_stop_any_more_leaves_the_focus_on_its_row() {
            third.visible = false
            headingB.visible = false
            upper.visible = false
            rowA.visible = true
            findChild(notesPane, "note2").visible = true
            notesPane.grouped = false
            notesPane.height = 130
            notesPane.forceActiveFocus()
            findChild(notesPane, "rowB").forceActiveFocus()
            tryVerify(() => note(1).stop, 2000, "too long for the pane with its row")
            keyClick(Qt.Key_Down)
            verify(note(1).activeFocus, "the note has the focus")
            pane.forceActiveFocus()                 // the pane is away
            notesPane.height = 470
            tryVerify(() => !note(1).stop)
            verify(!notesPane.activeFocus)
            notesPane.forceActiveFocus()
            tryVerify(() => findChild(notesPane, "rowB").activeFocus, 2000, "its row, not the first one")
        }

        function test_a_low_pane_keeps_the_row_above_over_the_next_heading() {
            stepInALowPane("above", "beforeHeading", "heading")
            verify(inView(findChild(lowPane, "above"), lowPane), "with the row above")
        }
    }
}
