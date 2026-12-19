import QtQuick
import QtTest
import RuyaShell

// SettingsPane scrolling to the last stop (RUY-1907). Rows after the last row that can hold the focus (a group label and its
// note: the credits of an app's Settings) can be brought into view by nothing but that stop, so the pane shows all of them
// with it when they fit, with the row above first; when they do not fit, the focused row stays whole and in view.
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

    TestCase {
        id: tc
        name: "SettingsPaneTail"
        when: windowShown

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            pane.height = 360
            pane.forceActiveFocus()
        }

        function row(n) { return findChild(pane, "fact" + n) }

        // The bottom of an item in the pane's viewport, and whether it lies inside.
        function inView(item) {
            const top = item.mapToItem(pane.viewport, 0, 0).y
            const bottom = item.mapToItem(pane.viewport, 0, item.height).y
            return top >= -0.5 && bottom <= pane.viewport.height + 0.5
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
    }
}
