pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// Home's column of rows (04 §5.7 "The column", 02 §1.10, RUY-1881). It takes the rows as plain data and has everything that
// is about moving among them: the keys, which row and card is the current one, the vertical scroll and where the focus goes
// when a card or a row leaves. The focus is the column's own, never a card's, so nothing that leaves can take it away.
//
// The current row's title always lies at the slot. The rows below wait a pitch lower each: the next one's title peeks over
// the hint shade, its cards are not drawn. The rows above have faded out. Where a whole row does not fit under the hero
// (a large UI size or overscan; measured, never a list of sizes), the slot moves up while the player is in the rows, and
// the owner fades the hero out meanwhile (`raised`). At the default size it never moves.
Item {
    id: column

    property real u: 1
    property real marginX: 0
    // The rows top to bottom: [{ id, title, ids }], `ids` the Library items' ids. A row with no ids is not shown.
    property var rows: []
    property real slotTop: 0            // the current row's title under the hero
    property real topLimit: 0           // the highest the slot may move up to
    property real clearBottom: height   // where the hint shade starts: a row must end above it
    property string optionsOpenFor      // the id whose Options menu is open on the current card, or ""
    property bool optionsOffered: false // the hint bar names Options for the current card: it shows the options mark
    property var runState: null         // Shell.itemRunState

    readonly property bool empty: rowIds.count === 0
    // The player is in the rows. It stays so while a page or a menu that opened from a card has the focus.
    property bool inRows: false
    property int currentRow: 0
    property HomeRow currentRowItem: null
    readonly property string currentRowId: currentRowItem ? currentRowItem.rowId : ""
    readonly property string currentId: currentRowItem ? currentRowItem.currentId : ""

    readonly property real rowHeight: currentRowItem ? currentRowItem.implicitHeight : 0
    readonly property real pitch: rowHeight + Theme.spaceS * u
    readonly property bool fits: slotTop + rowHeight <= clearBottom + 0.5
    readonly property bool raised: inRows && !fits
    readonly property real raisedTop: Math.min(slotTop, Math.max(topLimit, clearBottom - rowHeight))

    signal accepted()                   // Accept on the current card
    signal optionsRequested()           // the Options menu of the current card
    signal topReached()                 // Up from the first row
    signal lastRowGone()                // the current row left and none is below it: the hero takes the focus

    // The current row left with none below it while something else had the focus: told when the focus comes back.
    property bool lost: false

    // Down from the hero: the first row, at the card it last had.
    function enter() {
        lost = false
        forceActiveFocus()
    }
    // The focus is above the rows: the column counts as at its first row.
    function toTop() {
        lost = false
        inRows = false
        setRow(0)
    }
    // Back to the first card of the first row.
    function reset() {
        toTop()
        if (currentRowItem)
            currentRowItem.show(0)
    }
    // Makes the first card of item `id` the current one (the focus is the owner's to give); false when no row has it.
    function select(id) {
        for (let i = 0; i < rowIds.count; ++i) {
            const row = rowViews.itemAt(i) as HomeRow
            if (row.indexOf(id) < 0)
                continue
            lost = false
            inRows = true
            setRow(i)
            row.show(row.indexOf(id))
            return true
        }
        return false
    }
    function currentCard() {
        return currentRowItem ? currentRowItem.currentCard() : null
    }

    function setRow(index) {
        currentRow = index
        currentRowItem = rowViews.itemAt(index) as HomeRow
    }

    function moveTo(index) {
        hold.cancel()
        Sfx.navigate()
        setRow(index)
    }

    // The rows changed. The current row stays the current one wherever it is now, without a scroll. When it left, the row
    // that was below it takes its place; with none below, the player is sent back up to the hero.
    function sync() {
        const now = rows.filter(r => r.ids.length > 0).map(r => r.id)
        let to = 0
        let gone = false
        if (rowIds.count > 0) {
            to = -1
            for (let i = currentRow; i < rowIds.count && to < 0; ++i)
                to = now.indexOf(rowIds.get(i).itemId)
            gone = to < 0
        }
        rowIds.sync(now)
        scroll.enabled = false
        if (gone) {
            const wasIn = inRows
            toTop()
            lost = wasIn
        } else {
            setRow(inRows ? to : 0)     // above the rows: the first row, whichever it is now
        }
        scroll.enabled = true
        tellLost()
    }
    function tellLost() {
        if (!lost || !activeFocus)
            return
        lost = false
        lastRowGone()
    }

    onRowsChanged: sync()
    Component.onCompleted: sync()

    onActiveFocusChanged: {
        hold.cancel()
        if (!activeFocus)
            return
        if (lost)
            tellLost()
        else
            inRows = true
    }
    onCurrentIdChanged: hold.cancel()

    Accessible.role: Accessible.List
    Accessible.name: currentRowItem && currentRowItem.currentItem ? currentRowItem.currentItem.Accessible.name : ""

    Keys.onPressed: event => {
        // Left and Right are visual: under a mirrored layout the next card is on the left.
        const next = LayoutMirroring.enabled ? Qt.Key_Left : Qt.Key_Right
        if (hold.press(event)) {
            event.accepted = true
        } else if (event.key === Qt.Key_Menu) {
            if (!event.isAutoRepeat)
                column.optionsRequested()
            event.accepted = true
        } else if (event.key === Qt.Key_Left || event.key === Qt.Key_Right) {
            if (currentRowItem && currentRowItem.step(event.key === next ? 1 : -1))
                Sfx.navigate()
            event.accepted = true
        } else if (event.key === Qt.Key_Down) {
            // The same place along the next row; its own last card is for coming back up.
            if (currentRow + 1 < rowIds.count) {
                const at = currentRowItem.currentIndex
                moveTo(currentRow + 1)
                currentRowItem.show(at)
            }
            event.accepted = true
        } else if (event.key === Qt.Key_Up) {
            if (currentRow > 0)
                moveTo(currentRow - 1)
            else
                column.topReached()
            event.accepted = true
        }
    }
    Keys.onReleased: event => {
        if (hold.release(event))
            event.accepted = true
    }

    // Accept acts on release and a long press opens the Options menu (02 §1.7); Menu opens it at once.
    AcceptHold {
        id: hold
        objectName: "homeHold"
        active: !column.empty
        onTapped: column.accepted()
        onLongPressed: column.optionsRequested()
    }

    IdModel { id: rowIds }

    Item {
        id: content
        // Both in their own unit (rows, and the share of the way up), so a new screen size does not scroll.
        property real place: column.currentRow
        property real lift: column.raised ? 1 : 0

        width: parent.width
        y: column.slotTop + (column.raisedTop - column.slotTop) * lift - place * column.pitch

        Behavior on place {
            id: scroll
            NumberAnimation { duration: Theme.glideMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeGlide }
        }
        Behavior on lift {
            NumberAnimation { duration: Theme.glideMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeGlide }
        }

        Repeater {
            id: rowViews
            model: rowIds

            HomeRow {
                id: view

                required property int index
                required property string itemId
                readonly property var entry: column.rows.find(r => r.id === itemId) ?? ({ title: "", ids: [] })
                // How many rows it is below the slot now, while the column moves.
                readonly property real below: index - content.place

                objectName: "homeRow_" + itemId
                rowId: itemId
                title: entry.title
                ids: entry.ids
                u: column.u
                marginX: column.marginX
                width: content.width
                y: index * column.pitch
                focused: column.activeFocus && column.currentRow === index
                entered: column.inRows && column.currentRow === index
                optionsOpenFor: column.currentRow === index ? column.optionsOpenFor : ""
                holdShown: column.currentRow === index && hold.ringShown
                holdProgress: hold.ringProgress
                optionsOffered: column.optionsOffered
                runState: column.runState
                // Drawn are the current row and the next one's title, and on the way every row that is passing.
                cardsShown: below < 1 || column.currentRow === index
                visible: opacity > 0 && below < 2
                opacity: index < column.currentRow ? 0 : 1
                Behavior on opacity {
                    NumberAnimation { duration: Theme.glideMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeGlide }
                }
            }
        }
    }
}
