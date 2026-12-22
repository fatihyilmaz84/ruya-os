import QtQuick
import RuyaKit

// Art card (04 §5): 16:9 art edge to edge with the title on a caption fade at the bottom. The state pill, the card focus,
// the pulse and the art itself are `CardBase`'s, shared with `CoverCard`. It is for what is not an item (a system's tile, a wide
// picture with its name on it): a game or an app is a `CoverCard` (04 §5.13). The shell's Apps grid still uses it (RUY-2083).
CardBase {
    id: card

    // The tile caption (SystemTile, 04 §5.6): the title as a `typeHeadline` name over a 150 u fade, `spaceM` from the
    // sides and 20 u above the foot, the `detail` line under it, and the letter of a card with no art `monogramTop` from
    // the top. The card, its focus layers, shadow, ring and pulse are the same ones: one card-focus implementation.
    property bool headlineCaption: false
    readonly property real captionSide: (headlineCaption ? Theme.spaceM : Theme.spaceS) * u
    // Its owner's cards have Options menus: the caption ends before the options mark's place, focused or not, so the title
    // does not change with the focus.
    property bool optionsPlace: false
    readonly property real captionEnd: optionsPlace ? (2 * Theme.spaceXs + Theme.iconM) * u : captionSide
    readonly property real captionFoot: (headlineCaption ? 20 : Theme.spaceS) * u // token-ok: component-local, DS-1 (04 §5.6)

    implicitWidth: Theme.cardWidthShelf * u
    implicitHeight: Theme.cardArtHeight(width)      // stays 16:9 when a grid or row sets the width
    monogramTop: headlineCaption ? 34 : -1 // token-ok: component-local, DS-1 (04 §5.6)

    artContent: [
        Rectangle {
            objectName: "artCaptionFade"
            anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
            height: card.headlineCaption ? 150 * card.u : parent.height * 0.5 // token-ok: component-local, 04 §5.6
            radius: card.artRadius
            gradient: Gradient {
                GradientStop { position: 0.0; color: Theme.artCaptionFadeClear }
                GradientStop { position: 1.0; color: Theme.artCaptionFade }
            }
        },
        Text {
            objectName: "artCardTitle"
            anchors { left: parent.left; right: parent.right; bottom: parent.bottom; leftMargin: card.captionSide; rightMargin: card.captionEnd }
            // Above the detail line when there is one.
            anchors.bottomMargin: card.captionFoot + (detailLine.visible ? detailLine.height : 0)
            textFormat: Text.PlainText
            text: card.title
            color: Theme.text
            font.pixelSize: (card.headlineCaption ? Theme.typeHeadline : Theme.typeCaption) * card.u
            font.weight: Theme.weightDemiBold
            elide: Text.ElideRight
        },
        Text {
            id: detailLine
            objectName: "artCardDetail"
            visible: card.detail.length > 0
            anchors { left: parent.left; right: parent.right; bottom: parent.bottom; leftMargin: card.captionSide; rightMargin: card.captionEnd; bottomMargin: card.captionFoot }
            textFormat: Text.PlainText
            text: card.detail
            color: Theme.text
            font.pixelSize: Theme.typeCaption * card.u
            elide: Text.ElideRight
        }
    ]
}
