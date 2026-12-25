pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// Home's column of rows (04 §5.7 "The column", 02 §1.10, RUY-1881). It takes the rows as plain data and has everything that
// is about moving among them: the keys, which row and card is the current one, the vertical scroll and where the focus goes
// when a card or a row leaves. The focus is the column's own, never a card's, so nothing that leaves can take it away.
//
// The current row's title always lies at the slot. The slot has two places (RUY-2100): at rest, with the player above the
// rows, it is low, and only the top of the covers shows over the hint shade; in the rows it is as high as a whole row
// needs. `lift` runs between the two, and the owner's hero hangs from `slot`, so they move as one piece. The rows below
// wait a pitch lower each: the next one's title peeks over the hint shade, its cards are not drawn. The rows above have
// faded out. One rule for every UI size and overscan.
Item {
    id: column

    property real u: 1
    property real marginX: 0
    // The rows top to bottom: [{ id, title, ids }], `ids` the Library items' ids. A row with no ids is not shown.
    property var rows: []
    property real heroRoom: 0           // what stands above the slot: the owner's hero and the gap under it
    property real topLimit: 0           // the top of Home's content: the highest the slot goes, and the hero at rest
    property real clearBottom: height   // where the hint shade starts: in the rows a row ends above it
    property string optionsOpenFor      // the id whose Options menu is open on the current card, or ""
    property bool optionsOffered: false // the hint bar names Options for the current card: it shows the options mark
    property bool titleStops: false     // a row's title has a menu, so Up from its cards stops there
    property string titleOptionsOpenFor // the row whose title's menu is open, or ""
    property var runState: null         // Shell.itemRunState
    // The Library's own lists behind the rows, for a move (HomeReorder): every row's id and every pinned game's, with those
    // that Home does not show.
    property var storedRows: []
    property var storedPins: []

    // The rows as they are drawn: without the empty ones, and with what the player moves at its new place.
    readonly property var shownRows: {
        const shown = rows.filter(r => r.ids.length > 0)
        return rowOrder.arrange(shown.map(r => r.id)).map(id => shown.find(r => r.id === id))
            .map(r => r.id === "pinned" ? Object.assign({}, r, { ids: pinOrder.arrange(r.ids) }) : r)
    }
    // Reorder mode (02 §1.10): the player has picked up the current row, or the current card of Pinned. It ends with a drop
    // or a cancel, and is cancelled when the focus leaves the column or the list changes under it.
    property HomeReorder rowOrder: HomeReorder {
        ids: column.rows.filter(r => r.ids.length > 0).map(r => r.id)
        stored: column.storedRows
    }
    property HomeReorder pinOrder: HomeReorder {
        pins: true
        ids: column.rows.find(r => r.id === "pinned")?.ids ?? []
        stored: column.storedPins
        previousKey: column.LayoutMirroring.enabled ? Qt.Key_Right : Qt.Key_Left
        nextKey: column.LayoutMirroring.enabled ? Qt.Key_Left : Qt.Key_Right
    }
    // The one that has something lifted, or null.
    readonly property HomeReorder reorder: rowOrder.lifted !== "" ? rowOrder : pinOrder.lifted !== "" ? pinOrder : null
    // The current card can be moved: a pinned one, in the Pinned row, that is not alone there. And the current row.
    readonly property bool cardMoves: currentRowId === "pinned" && pinOrder.canLift(currentId)
    readonly property bool rowMoves: rowOrder.canLift(currentRowId)

    readonly property bool empty: rowIds.count === 0
    // The player is in the rows. It stays so while a page or a menu that opened from a card has the focus.
    property bool inRows: false
    // On the current row's title, not on its card. Its card stays the current one: the hero shows it, and Down goes back to it.
    property bool onTitle: false
    property int currentRow: 0
    property HomeRow currentRowItem: null
    readonly property string currentRowId: currentRowItem ? currentRowItem.rowId : ""
    readonly property string currentId: currentRowItem ? currentRowItem.currentId : ""

    // A whole row is 442 u high (04 §5.7). Where even the highest place is too low for it (150 %), its covers shrink.
    readonly property real cardsTop: (60 + Theme.spaceXs) * u // token-ok: the title's height, component-local, 04 §5.7
    readonly property real nameHeight: Theme.cardCoverCaption(1) * u
    // Nothing before the shell has a size (`u` 0).
    readonly property real cardWidth: u <= 0 ? 0 : Math.max(1, Math.min(Theme.cardWidthCoverSmall,
        Math.floor((clearBottom - topLimit - cardsTop - nameHeight) / u / Theme.cardCoverHeight(1)))) * u
    readonly property real rowHeight: cardsTop + Theme.cardCoverHeight(cardWidth) + nameHeight
    readonly property real wholeRowHeight: cardsTop + Theme.cardCoverHeight(Theme.cardWidthCoverSmall * u) + nameHeight
    readonly property real pitch: rowHeight + Theme.spaceS * u

    readonly property real restTop: Math.max(clearBottom - 160 * u - cardsTop, topLimit + heroRoom) // token-ok: the cover's part that shows at rest, component-local, 04 §5.7
    readonly property real rowsTop: Math.max(topLimit, clearBottom - wholeRowHeight)
    // How far the column is up, 0 at rest and 1 in the rows. A share, so a new screen size does not move anything.
    property real lift: inRows ? 1 : 0
    Behavior on lift {
        NumberAnimation { duration: Theme.glideMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeGlide }
    }
    readonly property real slot: slotAt(lift)
    // Where the slot is, and how much of the owner's hero shows, with the column `lift` of the way up.
    function slotAt(lift) { return restTop + (rowsTop - restTop) * lift }
    function heroOpacityAt(lift) { return heroFits ? 1 : 1 - lift }
    // The hero still stands under the top bar while the rows are up; else the owner fades it out with `lift`.
    readonly property bool heroFits: rowsTop - heroRoom >= topLimit - 0.5

    signal accepted()                   // Accept on the current card
    signal optionsRequested()           // the Options menu of the current card
    signal titleOptionsRequested()      // the Options menu of the current row, on its title
    signal topReached()                 // Up from the first row
    signal lastRowGone()                // the current row left and none is below it: the hero takes the focus

    // The current row left with none below it while something else had the focus: told when the focus comes back.
    property bool lost: false

    // The game the player came back from, { id, row } (`comeBack`). The rows change once more when it has ended (it was first
    // in Continue playing, or not yet in Recently added), so the column stays with it until the player acts in the rows.
    property var followed: null

    // Back from game `id`: on its card, in row `rowId` when it has one there, else in the first row that has it; false when
    // no row has it. "" for `rowId`: at rest, the first row at that card if it has one. The focus is the owner's to give.
    function comeBack(id, rowId) {
        let found = true
        if (rowId !== "")
            found = select(id, rowId)
        else if (currentRowItem && currentRowItem.indexOf(id) >= 0)
            currentRowItem.show(currentRowItem.indexOf(id))
        followed = found ? { id: id, row: rowId } : null
        return found
    }
    function follow() {
        if (!followed || comeBack(followed.id, followed.row))
            return
        toTop()
        lost = true                 // in no row any more: the hero
        tellLost()
    }

    // Down from the hero: the first row, at the card it last had.
    function enter() {
        lost = false
        followed = null
        forceActiveFocus()
    }
    // The focus is above the rows: the column counts as at its first row.
    function toTop() {
        lost = false
        followed = null
        inRows = false
        onTitle = false
        setRow(0)
    }
    // Back to the first card of the first row.
    function reset() {
        toTop()
        if (currentRowItem)
            currentRowItem.show(0)
    }
    // Makes a card of item `id` the current one (the focus is the owner's to give): the one in row `rowId` when it has one,
    // else the first; false when no row has it.
    function select(id, rowId) {
        let to = -1
        for (let i = 0; i < rowIds.count; ++i) {
            if ((rowViews.itemAt(i) as HomeRow).indexOf(id) < 0)
                continue
            if (to < 0 || rowIds.get(i).itemId === rowId)
                to = i
        }
        if (to < 0)
            return false
        lost = false
        followed = null
        inRows = true
        onTitle = false
        setRow(to)
        currentRowItem.show(currentRowItem.indexOf(id))
        return true
    }
    function currentCard() {
        return currentRowItem ? currentRowItem.currentCard() : null
    }

    // Pick up the current card, or the current row by its title.
    function liftCard() {
        followed = null
        if (cardMoves)
            pinOrder.lift(currentId)
    }
    function liftRow() {
        followed = null
        rowOrder.lift(currentRowId)
    }

    function setRow(index) {
        currentRow = index
        currentRowItem = rowViews.itemAt(index) as HomeRow
    }

    // To row `index`: on its title, or on its card.
    function moveTo(index, title) {
        followed = null
        hold.cancel()
        Sfx.navigate()
        onTitle = title
        setRow(index)
    }

    // The rows changed. The current row stays the current one wherever it is now, without a scroll. When it left, the row
    // that was below it takes its place; with none below, the player is sent back up to the hero. While the player moves a
    // row the column glides with it instead: the row stays at the slot and the others pass behind it.
    function sync() {
        const now = shownRows.map(r => r.id)
        let to = 0
        let gone = false
        if (rowIds.count > 0) {
            to = -1
            for (let i = currentRow; i < rowIds.count && to < 0; ++i)
                to = now.indexOf(rowIds.get(i).itemId)
            gone = to < 0
            if (now[to] !== rowIds.get(currentRow).itemId)
                onTitle = false     // the title left with its row
        }
        rowIds.sync(now)
        scroll.enabled = rowOrder.gliding
        if (followed) {
            setRow(inRows && !gone ? to : 0)
            Qt.callLater(follow)        // once every row has its new cards
        } else if (gone) {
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

    onShownRowsChanged: sync()
    Component.onCompleted: sync()

    onActiveFocusChanged: {
        hold.cancel()
        if (!activeFocus) {
            reorder?.cancel()
            return
        }
        if (lost)
            tellLost()
        else
            inRows = true
    }
    onCurrentIdChanged: hold.cancel()

    Accessible.role: Accessible.List
    Accessible.name: !currentRowItem ? ""
        : reorder ? reorder.spoken(reorder === rowOrder ? currentRowItem.title : (currentRowItem.currentItem as CardBase)?.fullName ?? "")
        : onTitle ? qsTr("%1, row %2 of %3", "The title of a row on Home; %1 is the title").arg(currentRowItem.title).arg(currentRow + 1).arg(rowIds.count)
        : currentRowItem.currentItem ? currentRowItem.currentItem.Accessible.name : ""

    Keys.onPressed: event => {
        if (rowOrder.press(event) || pinOrder.press(event))
            return
        // Left and Right are visual: under a mirrored layout the next card is on the left.
        const next = LayoutMirroring.enabled ? Qt.Key_Left : Qt.Key_Right
        if (onTitle && (hold.isAcceptKey(event.key) || event.key === Qt.Key_Menu)) {
            // It has nothing but its menu: Accept opens it on the press (02 §1.7).
            followed = null
            if (!event.isAutoRepeat)
                column.titleOptionsRequested()
            event.accepted = true
        } else if (hold.press(event)) {
            followed = null
            event.accepted = true
        } else if (event.key === Qt.Key_Menu) {
            followed = null
            if (!event.isAutoRepeat)
                column.optionsRequested()
            event.accepted = true
        } else if (event.key === Qt.Key_Left || event.key === Qt.Key_Right) {
            followed = null
            if (!onTitle && currentRowItem && currentRowItem.step(event.key === next ? 1 : -1))
                Sfx.navigate()
            event.accepted = true
        } else if (event.key === Qt.Key_Down) {
            // From the title to the row's own card. From a card to the same place along the next row (its title is only on the
            // way up); that row's own last card is for coming back up.
            if (onTitle) {
                moveTo(currentRow, false)
            } else if (currentRow + 1 < rowIds.count) {
                const at = currentRowItem.currentIndex
                moveTo(currentRow + 1, false)
                currentRowItem.show(at)
            }
            event.accepted = true
        } else if (event.key === Qt.Key_Up) {
            if (titleStops && !onTitle && currentRowItem)
                moveTo(currentRow, true)
            else if (currentRow > 0)
                moveTo(currentRow - 1, false)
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
        // In rows, so a new screen size does not scroll.
        property real place: column.currentRow

        width: parent.width
        y: column.slot - place * column.pitch

        Behavior on place {
            id: scroll
            NumberAnimation { duration: Theme.glideMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeGlide }
        }

        Repeater {
            id: rowViews
            model: rowIds

            HomeRow {
                id: view

                required property int index
                required property string itemId
                readonly property var entry: column.shownRows.find(r => r.id === itemId) ?? ({ title: "", ids: [] })
                // Its place in the column, in rows; it glides with a move of the player's (RUY-2077), and only then.
                property real place: index
                Behavior on place {
                    enabled: column.rowOrder.gliding
                    NumberAnimation { duration: Theme.glideMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeGlide }
                }
                // How many rows it is below the slot now, while the column moves.
                readonly property real below: place - content.place

                objectName: "homeRow_" + itemId
                rowId: itemId
                title: entry.title
                ids: entry.ids
                u: column.u
                marginX: column.marginX
                cardsTop: column.cardsTop
                nameHeight: column.nameHeight
                cardWidth: column.cardWidth
                width: content.width
                y: place * column.pitch
                z: lifted ? 1 : 0
                lifted: column.rowOrder.lifted === itemId
                liftedId: itemId === "pinned" ? column.pinOrder.lifted : ""
                dimmed: column.reorder !== null && !lifted && liftedId === ""
                gliding: column.pinOrder.gliding
                movePlace: column.reorder?.place ?? 0
                moveCount: column.reorder?.count ?? 0
                focused: column.activeFocus && column.currentRow === index && !column.onTitle
                titleFocused: column.activeFocus && column.currentRow === index && column.onTitle
                titleAnchored: column.titleOptionsOpenFor === itemId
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
