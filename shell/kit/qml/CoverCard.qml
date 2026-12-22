import QtQuick
import RuyaKit

// Cover card (04 §5.9): 2:3 art that the picture always fills, and the name under it on the page's ground. The state pill,
// the card focus, the pulse and the art itself are `CardBase`'s, shared with `ArtCard`.
//
// It is the card of every item, a game or an app (04 §5.13). The owner hands it the item's `art` map and says whether it is a
// `game`; the card draws the first of: the picture `CoverArt` picks, the item's icon large on its own hue (the icon card),
// the id's tint with the title's first letter. `picture` and `icon` can also be set by themselves.
CardBase {
    id: card

    // The item's art roles ({ cover, tile, card, hero, icon, ... }: paths or URLs), null when it has none.
    property var art: facts ? facts.art : null
    property bool game: facts ? facts.game : false
    picture: CoverArt.pictureOf(art, game)
    icon: art?.icon ?? ""
    iconShare: 0.6 // token-ok: component-local, 04 §5.13 "Icon card"

    // The colour of the `detail` line, for a state that wants to be seen ("Update available").
    property color detailColor: Theme.textDim

    // 2: the Games grid's caption, `cardCaptionHeight` high: the title on up to two lines, or on one with the `detail` under it.
    // 1: the one-line name of Home's rows (04 §5.7), 30 u under the art; the detail is not drawn.
    property int captionLines: 2
    readonly property bool detailShown: captionLines > 1 && detail.length > 0
    // A fixed line box: the font's own metrics differ between hosts.
    readonly property real lineBox: Math.round(Theme.typeCaption * Theme.lineFactor * u)
    readonly property real captionHeight: Theme.cardCoverCaption(captionLines) * u

    implicitWidth: Theme.cardWidthCover * u
    implicitHeight: artHeight + captionHeight
    artHeight: Theme.cardCoverHeight(width)
    cropKeep: 0
    // Decoded at the size the focused card draws (not the animated scale): a cover file is several times larger.
    decodeSize: Qt.size(Math.max(1, Math.ceil(width * Theme.focusScale * Screen.devicePixelRatio)),
                        Math.max(1, Math.ceil(artHeight * Theme.focusScale * Screen.devicePixelRatio)))

    Text {
        id: titleText
        objectName: "artCardTitle"
        anchors { left: parent.left; right: parent.right; top: parent.top; topMargin: card.artHeight + Theme.spaceXs * card.u }
        textFormat: Text.PlainText
        text: card.title
        color: Theme.text
        font.pixelSize: Theme.typeCaption * card.u
        font.weight: Theme.weightDemiBold
        lineHeightMode: Text.FixedHeight
        lineHeight: card.lineBox
        wrapMode: Text.Wrap
        maximumLineCount: card.captionLines > 1 && !card.detailShown ? 2 : 1
        elide: Text.ElideRight
    }

    Text {
        objectName: "artCardDetail"
        visible: card.detailShown
        anchors { left: parent.left; right: parent.right; top: titleText.top; topMargin: card.lineBox }
        textFormat: Text.PlainText
        text: card.detail
        color: card.detailColor
        font.pixelSize: Theme.typeCaption * card.u
        lineHeightMode: Text.FixedHeight
        lineHeight: card.lineBox
        elide: Text.ElideRight
    }
}
