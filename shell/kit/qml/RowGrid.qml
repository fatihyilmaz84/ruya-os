import QtQuick
import RuyaKit

// The grid of art cards and tiles that scrolls by whole rows (04 §5.2 "Art card, hero", §5.6; RUY-1409): the one home of
// the column rule, the glow room and the scroll rule that the shell's `ArtGrid` (the Games and Apps pages) and the
// kit's `CoverGrid` (an app's games, the ROM Manager's `RomGrid`) share. A subclass gives the place, the item size and the delegate and
// handles the keys; its parent is the place, whose top and height it sets.
//
//   columns    as many as fit `placeWidth` (4 at 1080p), from the place's left edge (04 §5.2 "Left edge"): the leftover
//              width is all at the right. Mirrored, they start at the right edge.
//   glow room  the grid is `glowPad` wider than its columns and `glowPadV` higher than its place on each side, so the glow of
//              an item at an edge is not cut off (04 §3.8); above and below the free gap is `spaceM` only (the heading, the
//              hint bar), so the glow is clipped there
//   rows       it scrolls by whole rows, just far enough that the focused item lies above the hint shade (`clearBottom`,
//              RUY-1336), and an item that is not whole in that clear zone, the row beyond the whole ones, is a peek item
//              (`peeks()`; the owner draws it at `opacityOf()`: `peekOpacity`, the scroll cue), never the focused one
//
// `itemWidth`, `itemHeight`, `gap` and `topPad` are design units; the grid scales them by `u`. The first row rests
// `topPad` below the glow room's top (0: the first row starts where the place does).
GridView {
    id: grid

    property real u: 1
    // The width of the place the grid fills: `columns` is what fits in it.
    property real placeWidth: 0
    property real itemWidth: Theme.cardWidthHero
    property real itemHeight: Theme.cardArtHeight(Theme.cardWidthHero)
    property real gap: Theme.cardGap
    property real topPad: 0

    readonly property real cellGap: gap * u
    readonly property real glowPad: Theme.glowPad * u
    readonly property real glowPadV: Math.min(Theme.glowPad, Theme.spaceM) * u
    readonly property int columns: Math.max(1, Math.floor((placeWidth + cellGap) / (itemWidth * u + cellGap)))
    // The fade of the hint shade: `spaceXxl` above the content's bottom (HintShade; `Shell.qml` reads the same token).
    readonly property real shadeReach: Theme.spaceXxl * u
    // The clear zone ends where the shade starts: an item the shade reaches is dim and its caption (at its foot) would sit
    // in the fade, so the grid scrolls until the focused item's foot is above it.
    readonly property real clearBottom: height - glowPadV - shadeReach
    // The rows that lie whole in the clear zone, from the top margin down (at least one).
    readonly property int wholeRows: Math.max(1, Math.floor((clearBottom - topMargin - itemHeight * u) / cellHeight) + 1)
    // A change of the list is under way (`changeList`): the cursor and the rows move with it, which is no step of the player's.
    property bool listChanging: false

    // The current item lies in the clear zone, so it never peeks. False while a grid rests where no whole item fits.
    property bool currentClear: true

    // An item the clip or the shade cuts, not the current one (the grid scrolls that into the clear zone).
    function peeks(itemY, itemH, current) {
        return !(current && currentClear) && (itemY - contentY < glowPadV - 1 || itemY + itemH - contentY > clearBottom + 1)
    }

    // The opacity an owner gives an item: `peekOpacity` for one that is not whole in the clear zone; 0 for the row above once
    // only its last bit reaches into the grid (`topPad` can be that high): half a line of a caption is no cue.
    function opacityOf(itemY, itemH, current) {
        if (itemY + itemH - contentY <= glowPadV + (topPad - gap) * u + 1)
            return 0
        return peeks(itemY, itemH, current) ? Theme.peekOpacity : 1
    }

    // Where the first row rests: `contentY` is always this plus a whole number of rows. A function, not a property: the view
    // moves its origin when cards change their place, and says so only after the change, so a binding is a step behind.
    function restY() {
        return originY - topMargin
    }
    // The whole rows that are scrolled away above.
    function rowsAbove() {
        return Math.round((contentY - restY()) / cellHeight)
    }

    // The one way to change the list while the grid keeps its cards: `change` updates the model (and may set the cursor), then
    // the grid shows the row it showed, or the nearest that has the current item in the clear zone. Nothing scrolls while
    // the view takes the change in: moving `contentY` then lays the cards out half way, and they stay in wrong places.
    function changeList(change) {
        const above = rowsAbove()
        listChanging = true
        change()
        forceLayout()
        listChanging = false
        scrollToCurrent(above)
    }

    // Scrolls by whole rows so the current item lies whole above the shade and below the top: the view moves only when
    // it must, never to a fraction of a row, and not past the last row. `above`: the rows scrolled away to start from.
    function scrollToCurrent(above) {
        if (listChanging || currentIndex < 0 || count === 0 || height <= 0)
            return
        const row = Math.floor(currentIndex / columns)
        const lastRow = Math.floor((count - 1) / columns)
        const shown = above ?? rowsAbove()
        const lowest = Math.max(0, lastRow - wholeRows + 1)
        const top = row < shown ? row : Math.max(shown, row - wholeRows + 1)
        contentY = restY() + Math.max(0, Math.min(top, lowest)) * cellHeight
    }

    // The first column stands on the place's edge, the glow room outside it.
    anchors.left: parent ? parent.left : undefined
    anchors.leftMargin: -glowPad
    width: columns * cellWidth - cellGap + 2 * glowPad
    clip: true
    // The glow room is a margin on the side the row starts at only (mirrored that cell ends with its gap). The other side has
    // none: a view exactly as wide as its cells loses a column to a rounding error.
    leftMargin: effectiveLayoutDirection === Qt.RightToLeft ? 0 : glowPad
    rightMargin: effectiveLayoutDirection === Qt.RightToLeft ? glowPad - cellGap : 0
    topMargin: glowPadV + topPad * u
    // The last whole row may rest at the top of the view's last page, so the view can scroll that far.
    bottomMargin: Math.max(0, height - topMargin - wholeRows * cellHeight)
    cellWidth: itemWidth * u + cellGap
    cellHeight: itemHeight * u + cellGap
    keyNavigationEnabled: true
    highlightMoveDuration: 0

    // Down from a column that the short last row does not reach goes to its last card (RUY-2167): the view's own Down
    // does nothing with no card straight below. Every other Down stays the view's own (and, on the last row, goes on to
    // whoever stands below). A subclass handles its other keys and leaves this one to the base.
    Keys.onDownPressed: event => {
        const below = currentIndex + columns
        const lastRowStart = count - 1 - (count - 1) % columns
        if (currentIndex >= 0 && below >= count && currentIndex < lastRowStart)
            currentIndex = count - 1
        else
            event.accepted = false
    }

    onCurrentIndexChanged: scrollToCurrent()
    // A change of the list or the room: after the bindings that derive from it (`wholeRows`) have settled.
    onCountChanged: Qt.callLater(scrollToCurrent)
    onHeightChanged: Qt.callLater(scrollToCurrent)
    onColumnsChanged: Qt.callLater(scrollToCurrent)
}
