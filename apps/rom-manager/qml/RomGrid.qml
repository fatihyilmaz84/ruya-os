pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit
import "modelSync.js" as ModelSync

// The grid of the Systems tab (tiles) and of one system (game cards), 04 §5.6 "Systems" and "One system" (RUY-1409): one
// GridView for both, which a page gives its place, the size of an item and the gap, and a delegate. What it owns:
//
//   columns   as many as fit the place (4 at 1080p); with `split` the leftover width goes half to the left and half to the
//             right of the columns (the cards, x 124), else the columns start at the place's left (the tiles, x 96)
//   rows      it scrolls by whole rows with the focus, just far enough that the focused item lies above the hint shade, and
//             a row that is not whole in that clear zone is drawn at `peekOpacity` (the scroll cue, ArtGrid's rule in the
//             shell, which an app cannot import); the first row rests at the top of the place, at y 258 at 1080p
//   model     `items` (a ListModel) is kept in step with the page's list by `apply()`: rows are matched by their key,
//             so a delegate and the focus on it survive an update, and the focus follows the key: a removed focused row
//             moves it to the next row, else the previous one
//   keys      Accept is one press (ControlState.once: a key held down opens nothing again), Up from the first row is the
//             page's `topReached()` (the frame takes the focus to the tab pill and Down brings it back to this item)
//   endNear() the focus is within one row of the last item: the page loads the next page of a long list
//
// The grid is `glowPad` wider than its place and `glowPadV` higher, so the glow of an item at an edge is not cut off
// (04 §3.8); the first row still rests where the place starts.
GridView {
    id: grid

    property real u: 1
    // The width of the place the grid fills.
    property real placeWidth: parent ? parent.width : 0
    // The size of one item and the gap between items, in design units (the grid scales them by `u`).
    property real itemWidth: Theme.cardWidthHero
    property real itemHeight: Theme.cardArtHeight(Theme.cardWidthHero)
    property real gap: Theme.cardGap
    // The leftover width is split left and right (else the columns start at the left of the place).
    property bool split: false
    // The rows of the grid; the page fills it with `apply()`.
    readonly property ListModel items: ListModel {}

    readonly property real cellGap: gap * u
    readonly property real glowPad: Theme.glowPad * u
    readonly property real glowPadV: Math.min(Theme.glowPad, Theme.spaceM) * u
    readonly property int columns: Math.max(1, Math.floor((placeWidth + cellGap) / (itemWidth * u + cellGap)))
    // The fade of the hint shade, `spaceXxl` over the content's bottom (HintShade): an item it reaches is a peek item.
    readonly property real shadeReach: Theme.spaceXxl * u
    readonly property real clearBottom: height - glowPadV - shadeReach
    // The rows that lie whole in the clear zone, from the top down (at least one).
    readonly property int wholeRows: Math.max(1, Math.floor((clearBottom - topMargin - itemHeight * u) / cellHeight) + 1)
    // Where the first row rests: `contentY` is always this plus a whole number of rows.
    readonly property real restY: originY - topMargin
    // Where the columns start inside the place.
    readonly property real inset: split ? Math.max(0, (placeWidth - (columns * cellWidth - cellGap)) / 2) : 0
    // A page change is under way (`apply()`): the cursor moves with the rows, which is no step of the player's.
    property bool applying: false

    // Accept on the current item, and Up from the first row.
    signal activated(int index)
    signal topReached()
    // The focus is within one row of the last item (or the list grew and it still is).
    signal endNear()

    // An item the clip or the shade cuts, at `peekOpacity`, never the focused one (the grid scrolls it into the clear zone).
    function peeks(itemY, itemH, current) {
        return !current && (itemY - contentY < glowPadV - 1 || itemY + itemH - contentY > clearBottom + 1)
    }

    // The key of the current row (`role` of the model), "" when none.
    function currentKey(role) {
        return currentIndex >= 0 && currentIndex < items.count ? items.get(currentIndex)[role] : ""
    }

    function indexOfKey(role, key) {
        for (let i = 0; i < items.count; ++i) {
            if (items.get(i)[role] === key)
                return i
        }
        return -1
    }

    // Makes `items` say `wanted` (rows with every role; `keyRole` names the one that tells rows apart). The cursor
    // follows the key it was on; when that row is gone the row that now stands in its place takes it (the next one),
    // else the last (the previous one); with no cursor yet it goes to the first row.
    function apply(wanted, keyRole) {
        const key = currentKey(keyRole)
        const was = currentIndex
        applying = true
        ModelSync.patch(items, wanted, (have, want) => have[keyRole] === want[keyRole])
        const at = key === "" ? -1 : indexOfKey(keyRole, key)
        currentIndex = items.count === 0 ? -1 : (at >= 0 ? at : (key === "" ? 0 : Math.min(Math.max(was, 0), items.count - 1)))
        applying = false
        Qt.callLater(scrollToCurrent)
    }

    // Scrolls by whole rows so the current item lies whole above the shade and below the top: the view moves only when
    // it must, never to a fraction of a row, and not past the last row.
    function scrollToCurrent() {
        if (currentIndex < 0 || count === 0 || height <= 0)
            return
        const row = Math.floor(currentIndex / columns)
        const lastRow = Math.floor((count - 1) / columns)
        const shown = Math.round((contentY - restY) / cellHeight)
        const lowest = Math.max(0, lastRow - wholeRows + 1)
        const top = row < shown ? row : Math.max(shown, row - wholeRows + 1)
        contentY = restY + Math.max(0, Math.min(top, lowest)) * cellHeight
    }

    function checkEnd() {
        if (count > 0 && currentIndex >= 0 && count - 1 - currentIndex <= columns)
            endNear()
    }

    x: inset - glowPad
    y: -glowPadV
    width: columns * cellWidth - cellGap + 2 * glowPad
    height: parent ? parent.height + 2 * glowPadV : 0
    clip: true
    focus: true
    model: items
    cellWidth: itemWidth * u + cellGap
    cellHeight: itemHeight * u + cellGap
    leftMargin: glowPad
    topMargin: glowPadV
    // The last whole row may rest at the top of the view's last page, so the view can scroll that far.
    bottomMargin: Math.max(0, height - topMargin - wholeRows * cellHeight)
    keyNavigationEnabled: true
    highlightMoveDuration: 0

    Accessible.role: Accessible.List
    Accessible.name: currentItem ? currentItem.Accessible.name : ""

    onCurrentIndexChanged: {
        scrollToCurrent()
        if (activeFocus && !applying)
            Sfx.navigate()
        checkEnd()
    }
    onCountChanged: {
        Qt.callLater(scrollToCurrent)
        checkEnd()
    }
    onHeightChanged: Qt.callLater(scrollToCurrent)
    onColumnsChanged: Qt.callLater(scrollToCurrent)

    // A press is one Accept; a key held down repeats nothing (ControlState.once).
    Keys.onReturnPressed: event => ControlState.once(event, grid.accept)
    Keys.onEnterPressed: event => ControlState.once(event, grid.accept)
    Keys.onUpPressed: event => {
        if (currentIndex < columns) {
            event.accepted = true
            grid.topReached()
        } else {
            moveCurrentIndexUp()
        }
    }

    function accept() {
        if (currentIndex < 0 || currentIndex >= count)
            return
        Sfx.select()
        (currentItem as ArtCard)?.pulse()
        activated(currentIndex)
    }
}
