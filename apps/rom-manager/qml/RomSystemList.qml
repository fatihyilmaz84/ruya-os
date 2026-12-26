pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit

// The systems to choose from (04 §5.6 "Which system is it?", RUY-1872), the list of the one system picker of the app: on the
// page of the files that need a system and in the Fix match sheet. Two groups, each under its `GroupLabel`, which scrolls with
// the rows: "On this console", the systems that hold games in the Systems tab's order, then "All systems", every system by
// name, those of the first group too. With no games there is only the second.
//
// Up and Down go row by row. LB and RB jump: from the first group RB goes to the first of All systems; there RB goes to the
// next initial letter and LB to the previous one (the digits are one group), and LB from the first of them back to the first
// row; at the ends nothing happens. The list scrolls by whole rows: a label, four rows and a 48 u peek of the next one at
// `peekOpacity`, fewer rows where `room` is less. It keeps its height, so the sheet does.
//
//   held, all       the systems with games ({ id, name }, the tab's order) and every system by name
//   own             the system the entry has now: its rows carry the mark
//   openAt(id)      puts the focus on that system (in the first group when it is there), else on the first row
//   picked(id, name)  A on a row
//   wanted, room    the height it wants at most, and what it may take (RomSheet's)
//   moved           the player moved the focus since `openAt`
FocusScope {
    id: root

    property real u: 1
    property var held: []
    property var all: []
    property string own: ""
    property real room: wanted
    property bool moved: false

    signal picked(string id, string name)

    readonly property var rows: {
        const group = (systems, head) => systems.map((s, i) => ({ id: s.id, name: s.name, head: i === 0 ? head : "" }))
        return group(held, qsTr("On this console")).concat(group(all, qsTr("All systems")))
    }
    readonly property int count: rows.length
    readonly property alias currentIndex: view.currentIndex

    // ---- geometry: a row that begins a group has the label over it ----
    readonly property real peek: 48 * u          // token-ok: component-local, 04 §5.6 (the ROM Manager's list peek)
    readonly property real rowHeight: Theme.rowHeight * u
    readonly property real rowStep: rowHeight + Theme.spaceS * u
    readonly property real labelSpan: labelMetrics.height + Theme.spaceS * u
    readonly property real wanted: labelSpan + 4 * rowStep + peek
    readonly property int wholeRows: Math.max(1, Math.min(4, Math.floor((room - labelSpan - peek) / rowStep)))
    readonly property real fullHeight: labelSpan + wholeRows * rowStep + peek
    readonly property real totalHeight: count * rowStep - Theme.spaceS * u + (held.length > 0 ? 2 : 1) * labelSpan

    property int firstRow: 0
    readonly property var span: spanFrom(firstRow)
    readonly property int peekIndex: firstRow + span.whole < count ? firstRow + span.whole : -1

    height: count === 0 ? rowHeight : Math.min(fullHeight, totalHeight)

    FontMetrics {
        id: labelMetrics
        font.pixelSize: Theme.typeHeadline * root.u
        font.weight: Theme.weightDemiBold
    }

    function heightOf(i) {
        return rowHeight + (rows[i].head !== "" ? labelSpan : 0)
    }

    // The rows that stand whole when `first` is on top, and the height they take, the peek of the next one (under its
    // group's label) included.
    function spanFrom(first) {
        let whole = 0
        let height = 0
        for (let i = first; i < count; ++i) {
            const next = height + heightOf(i)
            if (next + (i < count - 1 ? Theme.spaceS * u + peek : 0) > root.height + 0.5 && whole > 0)
                return { whole: whole, height: Math.min(root.height, height + heightOf(i) - rowHeight + peek) }
            height = next + Theme.spaceS * u
            ++whole
        }
        return { whole: whole, height: height - Theme.spaceS * u }
    }

    // Puts `first` on top, or an earlier row when the rows after it would not fill the list.
    function scrollTo(first) {
        let top = Math.max(0, first)
        while (top > 0 && top - 1 + spanFrom(top - 1).whole >= count)
            --top
        firstRow = top
        view.positionViewAtIndex(top, ListView.Beginning)
    }

    function keepInView() {
        let top = Math.min(firstRow, view.currentIndex)
        while (top + spanFrom(top).whole - 1 < view.currentIndex)
            ++top
        firstRow = top
        view.positionViewAtIndex(top, ListView.Beginning)
    }

    // ---- focus ----

    function focusRow(i) {
        view.currentIndex = i
        keepInView()
        view.forceLayout()
        view.currentItem?.forceActiveFocus()
    }

    function openAt(id) {
        moved = false
        const at = Math.max(0, rows.findIndex(r => r.id === id))
        if (count === 0) {
            root.forceActiveFocus()
            return
        }
        scrollTo(at - 1)         // the row before it shows that there is more above
        focusRow(at)
    }

    function goTo(i) {
        if (i < 0 || i >= count || i === view.currentIndex)
            return false
        moved = true
        Sfx.navigate()
        return true
    }

    function step(dir) {
        const i = view.currentIndex + dir
        if (goTo(i))
            focusRow(i)
    }

    function initialOf(i) {
        const first = rows[i].name.charAt(0)
        return first >= "0" && first <= "9" ? "0" : first.toLocaleUpperCase()
    }

    // Where LB (-1) and RB (1) go from row `at`.
    function jumpTarget(at, dir) {
        const start = held.length
        if (at < start)
            return dir > 0 ? start : 0
        const initial = initialOf(at)
        if (dir > 0) {
            for (let i = at + 1; i < count; ++i) {
                if (initialOf(i) !== initial)
                    return i
            }
            return at
        }
        let i = at
        while (i > start && initialOf(i - 1) === initial)
            --i
        if (i === start)
            return 0
        --i
        while (i > start && initialOf(i - 1) === initialOf(i))
            --i
        return i
    }

    function jump(dir) {
        if (count === 0)
            return
        const i = jumpTarget(view.currentIndex, dir)
        if (goTo(i)) {
            scrollTo(i)
            focusRow(i)
        }
    }

    // The systems changed under the open list (EntriesChanged): the focus stays on its system.
    property string focusedId: ""
    onRowsChanged: {
        if (activeFocus)
            Qt.callLater(() => {
                if (root?.activeFocus && root.count > 0)       // null: the page went before the call came
                    root.focusRow(Math.max(0, root.rows.findIndex(r => r.id === root.focusedId)))
            })
    }

    ListView {
        id: view
        objectName: "systemList"
        Accessible.role: Accessible.List
        Accessible.name: qsTr("Which system is it?")
        width: parent.width
        height: root.span.height
        visible: root.count > 0
        clip: true
        interactive: false
        keyNavigationEnabled: false
        highlightFollowsCurrentItem: false
        focus: true
        spacing: Theme.spaceS * root.u
        model: root.count
        // Room under the last row, so any row can stand on top.
        footer: Item { width: 1; height: root.height }

        delegate: FocusScope {
            id: item

            required property int index
            readonly property var row: root.rows[index] ?? ({ id: "", name: "", head: "" })

            width: ListView.view.width
            height: pill.y + pill.height

            GroupLabel {
                objectName: "systemGroup_" + item.index
                visible: item.row.head !== ""
                u: root.u
                headroom: 0
                text: item.row.head
            }

            SettingRow {
                id: pill
                objectName: "systemRow_" + item.index
                focus: true
                y: item.row.head !== "" ? root.labelSpan : 0
                width: parent.width
                height: root.rowHeight
                u: root.u
                kind: "item"
                current: root.own !== "" && item.row.id === root.own
                label: item.row.name
                opacity: item.index === root.peekIndex && !activeFocus ? Theme.peekOpacity : 1
                onActivated: root.picked(item.row.id, item.row.name)
                onActiveFocusChanged: {
                    if (activeFocus)
                        root.focusedId = item.row.id
                }
            }
        }
    }

    // No system at all: a message, no stop.
    SettingRow {
        objectName: "systemNone"
        visible: root.count === 0
        enabled: false
        width: parent.width
        height: root.rowHeight
        u: root.u
        kind: "info"
        label: qsTr("No systems yet.")
    }

    Keys.onPressed: event => {
        const page = event.key === Qt.Key_PageDown ? 1 : event.key === Qt.Key_PageUp ? -1 : 0
        const row = event.key === Qt.Key_Down ? 1 : event.key === Qt.Key_Up ? -1 : 0
        if (page !== 0)
            root.jump(page)
        else if (row !== 0)
            root.step(row)
        event.accepted = page !== 0 || row !== 0
    }
}
