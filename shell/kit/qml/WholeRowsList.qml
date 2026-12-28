import QtQuick

// A list the keys scroll by whole rows (04 §5.6, the import sheet's lists; RUY-1898 shares what the groups' list
// had): `wantedRows` rows are in view, plus a `peek` of the next one when the rest scrolls; fewer when even that does
// not fit `room` (the height the sheet leaves it), and with room for one row alone as much of the peek as is left,
// none when less than `leastPeek` of that row would show (`peeks`). The owner sets the rows' geometry, the model and the delegate; the
// delegate dims the row at `peekIndex` (`Theme.peekOpacity`, unless it has the focus). `interactive` is off: the
// owner moves `currentIndex` with the keys (a modal list handles Up and Down itself), and the focus follows it while
// the list has it. Without a peek above: after scrolling the first row is reached with Up.
ListView {
    id: list

    property real rowHeight: 0
    property real peek: 0
    property real leastPeek: 0
    property real room: 0
    property int wantedRows: count
    property bool shown: false

    readonly property real rowStep: rowHeight + spacing
    readonly property int fullRows: {
        const fit = Math.max(1, Math.floor((room - peek + spacing) / rowStep))
        return count * rowStep - spacing <= room && wantedRows === count ? count : Math.min(wantedRows, fit)
    }
    readonly property bool scrolls: fullRows < count
    readonly property real wholeHeight: (scrolls ? fullRows : count) * rowStep - spacing
    readonly property real peekRoom: Math.min(peek, room - wholeHeight)
    readonly property bool peeks: scrolls && peekRoom - spacing >= leastPeek
    height: count === 0 ? 0 : peeks ? wholeHeight + peekRoom : wholeHeight
    property int firstRow: 0
    readonly property int peekIndex: scrolls && firstRow + fullRows < count ? firstRow + fullRows : -1
    // Not while the list is made: the view changes its content's height as `spacing` arrives, and the numbers read here are
    // then still being worked out (a binding loop, RUY-2310).
    property bool made: false
    Component.onCompleted: {
        made = true
        keepInView()
    }
    function keepInView() {
        if (!made)
            return
        if (currentIndex < firstRow)
            firstRow = currentIndex
        else if (currentIndex > firstRow + fullRows - 1)
            firstRow = currentIndex - fullRows + 1
        contentY = originY + firstRow * rowStep
    }

    clip: true
    interactive: false
    keyNavigationEnabled: false
    currentIndex: 0
    onCountChanged: {
        firstRow = 0
        currentIndex = 0
        keepInView()
    }
    onCurrentIndexChanged: {
        keepInView()
        if (currentItem && shown && activeFocus)
            currentItem.forceActiveFocus()
    }
    onHeightChanged: keepInView()
    onContentHeightChanged: keepInView()    // rows of another height: the view has put itself within the old ones
}
