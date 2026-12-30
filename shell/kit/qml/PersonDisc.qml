import QtQuick
import RuyaKit

// A person (04 §5.19): the one disc of every place and size. The person's colour with the avatar's picture
// filling it, or the first letter of the name, or, before there is a name, the person glyph; a temporary guest is
// the grey disc with that glyph. The host gives the picture as a URL, so the kit knows no catalogue. The width is the size (px); the letter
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
    // A held seat: the colour, the picture and the ring at half strength; the letter and the glyph stay full, in
    // `heldInk`: the theme's text ink on the theme's own ground, so they read on light and dark themes. A host that
    // draws the disc over art gives the ink that reads over that art.
    property bool dimmed: false
    property color heldInk: Theme.text
    readonly property real strength: dimmed ? 0.5 : 1 // token-ok: 04 §5.19, a held seat
    readonly property bool bare: !guest && (picture.toString() === "" || image.status === Image.Error)     // no picture to draw
    readonly property string initial: CapsText.initial(name.trim())
    readonly property color ink: dimmed ? heldInk : Theme.inkLight

    height: width
    radius: width / 2
    color: {
        const base = guest ? Theme.guestGrey : fill
        return Qt.alpha(base, base.a * strength)
    }

    readonly property url wanted: guest || width <= 0 ? "" : picture
    onWantedChanged: showWanted()
    Component.onCompleted: showWanted()

    // Never another person's picture, not for one frame: a new source first clears the image (which
    // `retainWhileLoading` would keep), so while it loads the disc is the colour alone. Only the same source,
    // decoded again at another size, keeps its old picture meanwhile.
    function showWanted() {
        if (image.source.toString() === wanted.toString())
            return
        image.source = ""
        image.source = wanted
    }

    // Asynchronous, so the UI thread decodes nothing; decoded at the drawn size and kept in Qt's pixmap cache,
    // so the same picture shows at once while the cache still holds it.
    Image {
        id: image
        objectName: "personPicture"
        readonly property int decode: Math.ceil(disc.width * Theme.focusScale * Screen.devicePixelRatio)
        anchors.fill: parent
        opacity: disc.strength
        visible: !disc.guest && status !== Image.Error
        sourceSize: Qt.size(decode, decode)
        fillMode: Image.PreserveAspectFit
        asynchronous: true
        retainWhileLoading: true
    }

    Text {
        objectName: "personInitial"
        anchors { centerIn: parent; horizontalCenterOffset: -disc.contentShift; verticalCenterOffset: -disc.contentShift }
        visible: disc.bare && disc.initial !== ""
        textFormat: Text.PlainText
        text: disc.initial
        color: disc.ink
        font.pixelSize: Math.max(1, Math.round(disc.width * 0.48)) // token-ok: 04 §5.19, a share of the disc
        font.weight: Theme.weightLight
    }

    Icon {
        objectName: "personGlyph"
        anchors { centerIn: parent; horizontalCenterOffset: -disc.contentShift; verticalCenterOffset: -disc.contentShift }
        visible: disc.guest || (disc.bare && disc.initial === "")
        name: "person"
        filled: true
        size: disc.width * 0.6 // token-ok: 04 §5.19, a share of the disc
        color: disc.ink
    }

    Rectangle {
        objectName: "personRing"
        anchors.fill: parent
        opacity: disc.strength
        visible: disc.ringWidth > 0
        radius: disc.radius
        color: "transparent"
        border.width: disc.ringWidth
        border.color: disc.ringColor
    }
}
