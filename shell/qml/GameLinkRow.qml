import QtQuick
import RuyaShell

// A game that is linked to the one on this page (04 §5.10, RUY-1986): a port's Your copy section lists the ROM entries it
// plays, and a ROM entry's Games that use this copy section lists its ports. One component for both, never two copies:
// the access picker's game row (04 §5.6, 1200 x 140) at the game page's half width, 852 x 140 at 1080p.
//
// The art (192 x 108, `radiusM`) sits `spaceS` in from the left and is centred; then `spaceM`; then the title (`typeBody`,
// one line, elided) over a `typeCaption` line (`text`, one line, elided); `chevron_right` `spaceL` from the right, and an
// absent drive's neutral Unavailable `Badge` before it. Focus is a Setting row's (`SettingControl`: `focusFill` and the
// ring). Accept emits `activated()`; the owner opens the other page.
//
//   itemId      the linked item's id (its tint and initial when `picture` is empty)
//   title, line the two lines
//   picture     the art's path or URL ("" for the tint and the initial)
//   unavailable the Unavailable badge before the chevron (the entry's drive is absent)
SettingControl {
    id: row

    property string itemId
    property string title
    property string line
    property string picture
    property bool unavailable: false

    signal activated()

    readonly property real artWidth: 192 * u // token-ok: the link row's art, 04 §5.10 (the picker row's)
    readonly property real artHeight: 108 * u // token-ok: the link row's art, 04 §5.10 (the picker row's)

    height: 140 * u // token-ok: the link row, 04 §5.10 (the picker row's height)
    cornerRadius: Theme.radiusL * u
    labelVisible: false
    hintKind: "page"
    label: title
    accessibleValue: [line, unavailable ? qsTr("Unavailable", "A card's state pill: the game's files are not connected") : ""]
        .filter(t => t !== "").join(", ")

    AppArt {
        objectName: "linkRowArt"
        x: Theme.spaceS * row.u
        anchors.verticalCenter: parent.verticalCenter
        width: row.artWidth
        height: row.artHeight
        radius: Theme.radiusM * row.u
        u: row.u
        appId: row.itemId
        appName: row.title
        picture: row.picture
        monogramSize: Theme.typeTitle
        shimmer: false
    }

    Column {
        x: Theme.spaceS * row.u + row.artWidth + Theme.spaceM * row.u
        anchors.verticalCenter: parent.verticalCenter
        width: chevron.x - Theme.spaceS * row.u - x - (badge.visible ? badge.width + Theme.spaceS * row.u : 0)
        spacing: Theme.spaceXs * row.u

        Text {
            objectName: "linkRowTitle"
            width: parent.width
            elide: Text.ElideRight
            textFormat: Text.PlainText       // a name from a file or a package
            text: row.title
            color: Theme.text
            font.pixelSize: Theme.typeBody * row.u
        }
        Text {
            objectName: "linkRowLine"
            width: parent.width
            visible: text !== ""
            elide: Text.ElideRight
            textFormat: Text.PlainText
            text: row.line
            color: Theme.text
            font.pixelSize: Theme.typeCaption * row.u
        }
    }

    Badge {
        id: badge
        objectName: "linkRowUnavailable"
        visible: row.unavailable
        anchors { right: chevron.left; rightMargin: Theme.spaceS * row.u; verticalCenter: parent.verticalCenter }
        u: row.u
        solid: true
        text: qsTr("Unavailable", "A card's state pill: the game's files are not connected")
    }

    Icon {
        id: chevron
        objectName: "linkRowChevron"
        anchors { right: parent.right; rightMargin: Theme.spaceL * row.u; verticalCenter: parent.verticalCenter }
        u: row.u
        name: "chevron_right"
    }

    Keys.onReturnPressed: event => ControlState.once(event, row.activated)
    Keys.onEnterPressed: event => ControlState.once(event, row.activated)
}
