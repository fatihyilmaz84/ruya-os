pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit
import "modelSync.js" as ModelSync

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
// The selection is a system (`selectedId`, in the group `selectedGroup`), never a position: when `held` or `all` change (games
// were filed, the language's order) the row, its delegate and the focus move with it in the same turn (RUY-2463). A system that
// left the group is selected in the other one; one that left the list gives way to the first row, and the first A there only
// says so (the error sound): the player had not chosen that row. Moving, or that A, makes it the player's.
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

    // What the list should say, and what it says: `apply` takes the one over into the other.
    readonly property var wantedRows: {
        const rowsOf = (systems, group, head) => systems.map((s, i) => ({ id: s.id, name: s.name, group: group, head: i === 0 ? head : "" }))
        return rowsOf(held, "held", qsTr("On this console")).concat(rowsOf(all, "all", qsTr("All systems")))
    }
    property var rows: []
    onWantedRowsChanged: apply(wantedRows)

    property string selectedId: ""
    property string selectedGroup: ""
    // The selected system left the list, and the player has not answered to the row that took its place.
    property bool replaced: false

    readonly property int count: rows.length
    readonly property alias currentIndex: view.currentIndex
    readonly property alias jumpHint: jumps.hint

    RomJumps { id: jumps }

    // ---- geometry: a row that begins a group has the label over it ----
    readonly property real peek: 48 * u          // token-ok: component-local, 04 §5.6 (the ROM Manager's list peek)
    readonly property real rowHeight: Theme.rowHeight * u
    readonly property real rowStep: rowHeight + Theme.spaceS * u
    // Whole pixels: the view scrolls to whole ones only, and a font's height need not be one (57.125 on Linux).
    readonly property real labelSpan: Math.ceil(labelMetrics.height) + Theme.spaceS * u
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

    function select(i) {
        selectedId = rows[i].id
        selectedGroup = rows[i].group
        replaced = false
        view.currentIndex = i
        keepInView()
        view.forceLayout()
    }

    function focusRow(i) {
        select(i)
        view.currentItem?.forceActiveFocus()
    }

    // The row of the selected system: in its group, else in the other one, -1 when it is in neither.
    function selectedRow() {
        const same = rows.findIndex(r => r.id === selectedId && r.group === selectedGroup)
        return same >= 0 ? same : rows.findIndex(r => r.id === selectedId)
    }

    // The list says `next`. The selected row keeps its place on the screen as far as the list can scroll. An emptied list
    // keeps the selection for when the systems are back.
    function apply(next) {
        const had = activeFocus             // read first: a row that goes takes the focus with it
        const was = view.currentIndex
        rows = next
        ModelSync.patch(items, next.map(r => ({ systemId: r.id, name: r.name, group: r.group, head: r.head })),
                        (have, want) => have.systemId === want.systemId && have.group === want.group)
        view.forceLayout()
        if (count === 0)
            return
        const at = selectedRow()
        const gone = replaced || (at < 0 && selectedId !== "")
        const to = Math.max(0, at)
        scrollTo(was < 0 ? to - 1 : firstRow + to - was)
        if (had)
            focusRow(to)
        else
            select(to)
        replaced = gone
    }

    // A on the row of a system.
    function pick(id, name) {
        if (replaced) {
            replaced = false
            Sfx.error()
            return
        }
        picked(id, name)
    }

    function openAt(id) {
        moved = false
        const at = Math.max(0, rows.findIndex(r => r.id === id))
        if (count === 0) {
            selectedId = id
            selectedGroup = ""
            replaced = false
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

    function jump(dir) {
        if (count === 0)
            return
        const i = jumps.target(view.currentIndex, dir, count, held.length, at => jumps.initial(rows[at].name))
        if (goTo(i)) {
            scrollTo(i)
            focusRow(i)
        }
    }

    ListModel { id: items }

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
        model: items
        // Room under the last row, so any row can stand on top.
        footer: Item { width: 1; height: root.height }

        delegate: FocusScope {
            id: item

            required property int index
            required property string systemId
            required property string name
            required property string head

            width: ListView.view.width
            height: pill.y + pill.height

            GroupLabel {
                objectName: "systemGroup_" + item.index
                visible: item.head !== ""
                u: root.u
                headroom: 0
                text: item.head
            }

            SettingRow {
                id: pill
                objectName: "systemRow_" + item.index
                focus: true
                y: item.head !== "" ? root.labelSpan : 0
                width: parent.width
                height: root.rowHeight
                u: root.u
                kind: "item"
                current: root.own !== "" && item.systemId === root.own
                label: item.name
                opacity: item.index === root.peekIndex && !activeFocus ? Theme.peekOpacity : 1
                onActivated: root.pick(item.systemId, item.name)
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
