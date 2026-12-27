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
    iconShare: CoverArt.iconShare

    // The colour of the `detail` line, for a state that wants to be seen ("Update available").
    property color detailColor: Theme.textDim

    // 2: the Games grid's caption, `cardCaptionHeight` high: the title on up to two lines, or on one with the `detail` under it.
    // 1: the one-line name of Home's rows (04 §5.7), 30 u under the art; the detail is not drawn.
    property int captionLines: 2
    readonly property bool detailShown: captionLines > 1 && (detail.length > 0 || detailLeaving)
    // A line that ended with Unavailable: it is drawn until the pill's fade is over. One that ended before (the drive is there and
    // the game is not) goes at once, and no later fade brings it back.
    property string lastDetail
    property string lastTail
    readonly property bool detailLeaving: detail === "" && lastDetail !== "" && awayFade.leaving
    onDetailChanged: {
        if (detail !== "")
            lastDetail = detail
        else
            Qt.callLater(forgetDetail)      // the pill's own change may come just after this one
    }
    onDetailTailChanged: if (detailTail !== "") lastTail = detailTail
    function forgetDetail() {
        if (detail !== "" || awayFade.leaving)
            return
        lastDetail = ""
        lastTail = ""
    }
    Connections {
        target: card.awayFade
        function onLeavingChanged() {
            if (!card.awayFade.leaving)
                Qt.callLater(card.forgetDetail)
        }
    }
    // A fixed line box: the font's own metrics differ between hosts.
    readonly property real lineBox: Math.round(Theme.typeCaption * Theme.lineFactor * u)
    readonly property real captionHeight: Theme.cardCoverCaption(captionLines) * u

    implicitWidth: Theme.cardWidthCover * u
    implicitHeight: artHeight + captionHeight
    artHeight: Theme.cardCoverHeight(width)
    cropKeep: 0
    decodeSize: CoverArt.decodeSize(width, artHeight, Screen.devicePixelRatio)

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

    TailText {
        objectName: "artCardDetail"
        readonly property string line: card.detailLeaving ? card.lastDetail : card.detail
        readonly property string end: card.detailLeaving ? card.lastTail : card.detailTail
        visible: card.detailShown
        anchors { left: parent.left; right: parent.right; top: titleText.top; topMargin: card.lineBox }
        maxWidth: card.width
        name: line.endsWith(end) ? line.slice(0, line.length - end.length) : line
        tail: line.endsWith(end) ? end : ""
        opacity: card.detailLeaving ? card.awayFade.shown : 1
        color: card.detailColor
        font.pixelSize: Theme.typeCaption * card.u
        lineHeightMode: Text.FixedHeight
        lineHeight: card.lineBox
    }
}
