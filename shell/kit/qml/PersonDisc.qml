import QtQuick
import RuyaKit

// A person (04 §5.19): the one disc of every place and size. The person's colour with the avatar's picture
// filling it, or the first letter of the name; a temporary guest is the grey disc with the person glyph. The
// host gives the picture as a URL, so the kit knows no catalogue. The width is the size (px); the letter
// and the glyph follow it.
Rectangle {
    id: disc

    property string name                    // its first letter is drawn when there is no picture
    property color fill                     // the person's colour
    property url picture                    // "" for the letter
    property bool guest: false
    property real ringWidth: 0              // a ring over the edge: the focus ring, the top bar's hairline
    property color ringColor: "transparent"
    property real contentShift: 0           // the letter and the glyph move up and left (clear of a dot)

    height: width
    radius: width / 2
    color: guest ? Theme.guestGrey : fill

    // Asynchronous, so the UI thread decodes nothing; decoded at the drawn size and kept in Qt's pixmap cache,
    // so the same picture shows at once the next time. While it loads there is the colour alone.
    Image {
        id: image
        objectName: "personPicture"
        readonly property int decode: Math.ceil(disc.width * Theme.focusScale * Screen.devicePixelRatio)
        anchors.fill: parent
        visible: !disc.guest && status !== Image.Error
        source: disc.guest || disc.width <= 0 ? "" : disc.picture
        sourceSize: Qt.size(decode, decode)
        fillMode: Image.PreserveAspectFit
        asynchronous: true
        retainWhileLoading: true
    }

    Text {
        objectName: "personInitial"
        anchors { centerIn: parent; horizontalCenterOffset: -disc.contentShift; verticalCenterOffset: -disc.contentShift }
        visible: !disc.guest && (disc.picture.toString() === "" || image.status === Image.Error)
        textFormat: Text.PlainText
        text: disc.name.length > 0 ? CapsText.initial(disc.name) : ""
        color: Theme.inkLight
        font.pixelSize: Math.max(1, Math.round(disc.width * 0.48)) // token-ok: 04 §5.19, a share of the disc
        font.weight: Theme.weightLight
    }

    Icon {
        objectName: "personGlyph"
        anchors { centerIn: parent; horizontalCenterOffset: -disc.contentShift; verticalCenterOffset: -disc.contentShift }
        visible: disc.guest
        name: "person"
        filled: true
        size: disc.width * 0.6 // token-ok: 04 §5.19, a share of the disc
        color: Theme.inkLight
    }

    Rectangle {
        objectName: "personRing"
        anchors.fill: parent
        visible: disc.ringWidth > 0
        radius: disc.radius
        color: "transparent"
        border.width: disc.ringWidth
        border.color: disc.ringColor
    }
}
