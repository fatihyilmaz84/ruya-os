import QtQuick
import RuyaKit

// The room rule of cover cards (04 §5.13 "Room", RUY-2082): how wide the covers of a page are and whether they rise over
// what stands above them. `CoverGrid` has one; a page with rows of covers (the shell's Store) has its own.
//
// The card keeps the size asked for. Where a whole focused one does not fit:
//   1  while the focus is on the cards, they rise by `rise` over what stands above them (the page's title and bar); the owner
//      draws that at `headOpacity`. It comes back when the focus leaves the cards.
//   2  where that is not enough either, the cards shrink to what fits, 2:3 kept, with the one-line name.
// The size follows from the room alone, not from where the focus is: a card never changes size under the player.
QtObject {
    id: room

    property real u: 1
    property string cardSize: "medium"      // or "small"
    // From the first cards' top to the hint shade at rest, and how far the cards can rise (px).
    property real restRoom: 0
    property real rise: 0
    // False while the page is not laid out: the size asked for stands.
    property bool known: true

    // The focus is on the cards; something over the page has taken it for a moment (a menu, the Hub). `live`: the cards are on
    // screen, in a window that has a focused item. Another page over them, or another window with the activation (one of the
    // app's own too), leaves things as they are.
    property bool active: false
    property bool keep: false
    property bool live: true

    readonly property real askedWidth: cardSize === "small" ? Theme.cardWidthCoverSmall : Theme.cardWidthCover
    readonly property bool rises: rise > 0 && known && !fits(restRoom)
    readonly property bool shrinks: known && !fits(restRoom + rise)
    readonly property int captionLines: shrinks ? 1 : 2
    readonly property real coverWidth: shrinks
        ? Math.max(1, Math.min(askedWidth, Math.floor(((restRoom + rise) / u / focusReach - Theme.cardCoverCaption(1)) * 2 / 3)))
        : askedWidth
    // A card with its caption, in design units.
    readonly property real cardHeight: Theme.cardCoverHeight(coverWidth) + Theme.cardCoverCaption(captionLines)
    // A focused card grows about its middle: half of the growth is downwards.
    readonly property real focusReach: (1 + Theme.focusScale) / 2

    property bool raised: false
    // How far the cards have risen, 0 to 1.
    property real risen: raised && rises ? 1 : 0
    Behavior on risen { NumberAnimation { duration: Theme.glideMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeGlide } }
    readonly property real headOpacity: 1 - risen

    function fits(height) {
        return (Theme.cardCoverHeight(askedWidth) + Theme.cardCoverCaption(2)) * focusReach * u <= height
    }

    // Asked once the change that moved the focus is over: a page that comes back is visible before it has the focus.
    function settle() {
        if (live)
            raised = active || (raised && keep)
    }
    onActiveChanged: Qt.callLater(settle)
    onKeepChanged: Qt.callLater(settle)
    onLiveChanged: Qt.callLater(settle)
}
