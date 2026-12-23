import QtQuick
import RuyaKit

// The grid of cover cards (04 §5.9, §5.13, RUY-2082), for the games and apps of a page: `RowGrid` with the size of a
// `CoverCard` and the rule for a place too low for one (`CoverRoom`): the grid rises over what stands above it (the page's
// title and bar, `headRoom` px high) until the first row is 40 u under the top bar, then the cards shrink. Its parent is its
// place: the first row rests `topPad` under the place's top. The owner gives `u`, a `model` and a delegate, a CoverCard that
// takes `width` (`itemWidth` x `u`) and `captionLines` from the grid.
RowGrid {
    id: grid

    property string cardSize: "medium"      // or "small"
    // The free height (px) above the place, from the top bar's foot down: the title and the bar stand in it. 0: the grid
    // never rises.
    property real headRoom: 0
    // Set it before a menu or dialog over the grid takes the focus: the grid then stays as it is.
    property bool keepRaised: false

    readonly property bool rises: room.rises
    readonly property bool shrinks: room.shrinks
    readonly property int captionLines: room.captionLines
    readonly property real coverWidth: room.coverWidth
    // The focus is in the grid (or was, when a menu or another page covered it).
    readonly property bool raised: room.raised
    // How much of the title and the bar the owner draws: 1 at rest, 0 while the grid is risen.
    readonly property real headOpacity: room.headOpacity

    CoverRoom {
        id: room
        u: grid.u
        cardSize: grid.cardSize
        restRoom: grid.parent ? grid.parent.height - grid.shadeReach - grid.topPad * grid.u : 0
        rise: Math.max(0, grid.headRoom + (grid.topPad - 40) * grid.u) // token-ok: component-local, 04 §5.13 "Room"
        known: grid.parent !== null && grid.parent.height > 0
        active: grid.count > 0 && grid.activeFocus
        keep: grid.count > 0 && grid.keepRaised
        // An empty grid is never held up: its owner may hide it in the same step, and the title has to come back.
        live: grid.count === 0 || (grid.visible && grid.Window.activeFocusItem !== null)
    }

    // The full name of the card that has the focus, for the page's FocusedName (04 §5.13); "" while none has it.
    readonly property string focusedName: activeFocus && currentItem ? (currentItem as CardBase)?.fullName ?? "" : ""

    y: -glowPadV - room.risen * room.rise
    height: parent ? parent.height + 2 * glowPadV + room.risen * room.rise : 0
    placeWidth: parent ? parent.width : 0
    itemWidth: room.coverWidth
    itemHeight: room.cardHeight
    currentClear: raised || !rises
}
