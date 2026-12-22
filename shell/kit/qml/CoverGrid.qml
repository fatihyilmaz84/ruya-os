import QtQuick
import RuyaKit

// The grid of cover cards (04 §5.9, §5.13, RUY-2082), for the games and apps of a page: `RowGrid` with the size of a
// `CoverCard` and the rule for a place too low for one. Its parent is its place: the first row rests `topPad` under the
// place's top. The owner gives `u`, a `model` and a delegate, a CoverCard that takes `width` (`itemWidth` x `u`) and
// `captionLines` from the grid.
//
// Room. The card keeps the size asked for. Where a whole focused one does not fit the place:
//   1  while the focus is in the grid, the grid rises over what stands above it (the page's title and bar, `headRoom` px
//      high) until the first row is 40 u under the top bar; the owner draws the title and the bar at `headOpacity`. They
//      come back when the focus leaves the grid (Up from the first row).
//   2  where that is not enough either, the cards shrink to what fits, 2:3 kept, with the one-line name.
// The size follows from the room alone, not from where the focus is: a card never changes size under the player.
RowGrid {
    id: grid

    property string cardSize: "medium"      // or "small"
    // The free height (px) above the place, from the top bar's foot down: the title and the bar stand in it. 0: the grid
    // never rises.
    property real headRoom: 0
    // Set it before a menu or dialog over the grid takes the focus: the grid then stays as it is.
    property bool keepRaised: false

    readonly property real askedWidth: cardSize === "small" ? Theme.cardWidthCoverSmall : Theme.cardWidthCover
    // From the first row's top to the hint shade, at rest and risen (px).
    readonly property real restRoom: parent ? parent.height - shadeReach - topPad * u : 0
    readonly property real rise: Math.max(0, headRoom + (topPad - 40) * u) // token-ok: component-local, 04 §5.13 "Room"
    // No height yet: the page is not laid out, and the size asked for stands.
    readonly property bool roomKnown: parent !== null && parent.height > 0
    readonly property bool rises: rise > 0 && roomKnown && !fits(restRoom)
    readonly property bool shrinks: roomKnown && !fits(restRoom + rise)
    readonly property int captionLines: shrinks ? 1 : 2
    readonly property real coverWidth: shrinks
        ? Math.max(1, Math.min(askedWidth, Math.floor(((restRoom + rise) / u / focusReach - Theme.cardCoverCaption(1)) * 2 / 3)))
        : askedWidth
    // A focused card grows about its middle: half of the growth is downwards.
    readonly property real focusReach: (1 + Theme.focusScale) / 2

    // The focus is in the grid (or was, when a menu or another page covered it).
    readonly property bool raised: head.raised
    // How much of the title and the bar the owner draws: 1 at rest, 0 while the grid is risen.
    readonly property real headOpacity: 1 - head.risen

    function fits(room) {
        return (Theme.cardCoverHeight(askedWidth) + Theme.cardCoverCaption(2)) * focusReach * u <= room
    }

    // Asked once the change that moved the focus is over: a page that comes back is visible before it has the focus. A grid
    // that is not on screen (another page lies over it) or whose window has lost the activation
    // (another window lies over it, a window of the app's own too: then no item here has the focus) keeps what it was.
    readonly property bool windowActive: Window.activeFocusItem !== null
    function settleRaised() {
        if (visible && windowActive)
            head.raised = count > 0 && (activeFocus || (raised && keepRaised))
    }

    QtObject {
        id: head
        property bool raised: false
        property real risen: raised && grid.rises ? 1 : 0
        Behavior on risen { NumberAnimation { duration: Theme.glideMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeGlide } }
    }

    y: -glowPadV - head.risen * rise
    height: parent ? parent.height + 2 * glowPadV + head.risen * rise : 0
    placeWidth: parent ? parent.width : 0
    itemWidth: coverWidth
    itemHeight: Theme.cardCoverHeight(coverWidth) + Theme.cardCoverCaption(captionLines)
    currentClear: raised || !rises

    onActiveFocusChanged: Qt.callLater(settleRaised)
    onVisibleChanged: Qt.callLater(settleRaised)
    onWindowActiveChanged: Qt.callLater(settleRaised)
    onKeepRaisedChanged: Qt.callLater(settleRaised)
    onCountChanged: Qt.callLater(settleRaised)
}
