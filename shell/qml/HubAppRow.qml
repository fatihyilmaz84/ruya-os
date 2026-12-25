import QtQuick
import QtQuick.Window
import RuyaShell

// What a running app's row of the Ruya Hub shows (04 §5.11 "Running app row"): the cover, and beside it the name, the state and
// how long it is open. The pill, the ring, the options mark and the Hold ring round it are HubRow's; the room the mark needs is
// kept free on every row, so that no name moves when the focus comes. `app`: one of `Shell.hubApps`.
Item {
    id: content

    property real u: 1
    property var app: null
    property string name: ""
    property string stateText: ""
    property string timeText: ""

    height: 152 * u                         // token-ok: component-local, 04 §5.11

    AppArt {
        id: cover
        objectName: "hubAppCover"
        x: Theme.spaceS * content.u
        anchors.verticalCenter: parent.verticalCenter
        u: content.u
        width: 80 * content.u               // token-ok: component-local, 04 §5.11
        height: Theme.cardCoverHeight(width)
        radius: Theme.radiusM * content.u
        appId: content.app?.appId ?? ""
        appName: content.name
        picture: CoverArt.pictureOf(content.app?.art, content.app?.game ?? false)
        icon: content.app?.art?.icon ?? ""
        iconShare: CoverArt.iconShare
        monogramSize: Theme.typeHeadline
        cropKeep: 0
        decodeSize: CoverArt.decodeSize(width, height, Screen.devicePixelRatio)
    }

    Column {
        anchors { left: cover.right; leftMargin: Theme.spaceM * content.u; verticalCenter: parent.verticalCenter }
        // Up to the options mark: 26 from the edge, the mark, and a gap.
        width: parent.width - x - (26 + Theme.iconM + Theme.spaceS) * content.u     // token-ok: component-local, 04 §5.11
        spacing: Theme.spaceXxs * content.u
        Text {
            objectName: "hubAppName"
            width: parent.width
            textFormat: Text.PlainText      // a game's words: never markup (T-286)
            text: content.name
            color: Theme.text
            font.pixelSize: Theme.typeHeadline * content.u
            font.weight: Theme.weightDemiBold
            elide: Text.ElideRight
        }
        Text {
            objectName: "hubAppState"
            width: parent.width
            text: content.stateText
            color: Theme.text
            font.pixelSize: Theme.typeBody * content.u
            elide: Text.ElideRight
        }
        Text {
            objectName: "hubAppTime"
            // The longest line: it runs on under the mark, to the row's padding.
            width: content.width - parent.x - Theme.spaceL * content.u
            text: content.timeText
            color: Theme.text
            font.pixelSize: Theme.typeCaption * content.u
            elide: Text.ElideRight
        }
    }
}
