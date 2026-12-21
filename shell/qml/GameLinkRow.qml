import QtQuick
import RuyaShell

// A game row (04 §5.6, §5.10): the access picker's rows (1200 x 140), and on the game page a port's Your copy section (the
// ROM entries it plays) and a ROM entry's Games that use this copy section (its ports), at the page's half width, 852 x 140
// at 1080p. One component for all three, never copies. The owner sets `width`, `u`, `hintKind` and what Accept does.
//
// The art (192 x 108, `radiusM`) sits `spaceS` in from the left and is centred; then `spaceM`; then the title (`typeBody`,
// one line, elided) over a `typeCaption` line (`line`, one line, elided); the `trailing` icon `spaceL` from the right (its
// room is kept when there is none), and an absent drive's neutral Unavailable `Badge` before it. Focus is a Setting row's
// (`SettingControl`: `focusFill` and the ring). Accept emits `activated()`.
//
//   itemId      the linked item's id (its tint and initial when `picture` is empty)
//   title, line the two lines; lineTail ends the second one and is kept whole when the row is narrow (the size)
//   picture     the art's path or URL ("" for the tint and the initial)
//   unavailable the Unavailable badge before the trailing icon (the entry's drive is absent)
//   trailing    the trailing icon: "chevron_right" (opens a page), "check_circle" (chosen, drawn filled) or "" (none)
//   namePrefix, trailingName   the objectNames of the art, title and line (prefix + "Art", "Title", "Line") and of the icon
SettingControl {
    id: row

    property string itemId
    property string title
    property string line
    property string picture
    property bool unavailable: false
    property string lineTail: ""
    property string trailing: "chevron_right"
    property string namePrefix: "linkRow"
    property string trailingName: "linkRowChevron"

    signal activated()

    readonly property real artWidth: 192 * u // token-ok: the link row's art, 04 §5.10 (the picker row's)
    readonly property real artHeight: 108 * u // token-ok: the link row's art, 04 §5.10 (the picker row's)

    height: 140 * u // token-ok: the link row, 04 §5.10 (the picker row's height)
    cornerRadius: Theme.radiusL * u
    labelVisible: false
    label: title
    accessibleValue: [line, lineTail, unavailable ? qsTr("Unavailable", "A card's state pill: the game's files are not connected") : ""]
        .filter(t => t !== "").join(", ")

    AppArt {
        objectName: row.namePrefix + "Art"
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
        width: trailIcon.x - Theme.spaceS * row.u - x - (badge.visible ? badge.width + Theme.spaceS * row.u : 0)
        spacing: Theme.spaceXs * row.u

        Text {
            objectName: row.namePrefix + "Title"
            width: parent.width
            elide: Text.ElideRight
            textFormat: Text.PlainText       // a name from a file or a package
            text: row.title
            color: Theme.text
            font.pixelSize: Theme.typeBody * row.u
        }
        // The line; with a `lineTail` the tail is never cut: the line's own text gives way first, with an ellipsis.
        Row {
            width: parent.width
            visible: row.line !== "" || row.lineTail !== ""
            Text {
                objectName: row.namePrefix + "Line"
                width: Math.min(implicitWidth, parent.width - tail.width)
                elide: Text.ElideRight
                textFormat: Text.PlainText
                text: row.line
                color: Theme.text
                font.pixelSize: Theme.typeCaption * row.u
            }
            Text {
                id: tail
                objectName: row.namePrefix + "LineTail"
                visible: text !== ""
                textFormat: Text.PlainText
                text: row.lineTail !== "" ? (row.line !== "" ? " · " : "") + row.lineTail : ""
                color: Theme.text
                font.pixelSize: Theme.typeCaption * row.u
            }
        }
    }

    Badge {
        id: badge
        objectName: "linkRowUnavailable"
        visible: row.unavailable
        anchors { right: trailIcon.left; rightMargin: Theme.spaceS * row.u; verticalCenter: parent.verticalCenter }
        u: row.u
        solid: true
        text: qsTr("Unavailable", "A card's state pill: the game's files are not connected")
    }

    Icon {
        id: trailIcon
        objectName: row.trailingName
        visible: row.trailing !== ""
        anchors { right: parent.right; rightMargin: Theme.spaceL * row.u; verticalCenter: parent.verticalCenter }
        u: row.u
        name: row.trailing !== "" ? row.trailing : "chevron_right"
        filled: row.trailing === "check_circle"
    }

    Keys.onReturnPressed: event => ControlState.once(event, row.activated)
    Keys.onEnterPressed: event => ControlState.once(event, row.activated)
}
