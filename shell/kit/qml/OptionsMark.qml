import QtQuick
import RuyaKit

// The options mark (04 §5 "Options menu", RUY-2041): `more_horiz` on the focused item while the options button opens a menu
// on it. The item decides when it is `shown` (from the rule that names Options in the hint bar) and where it lies: on a
// card's art (`onArt`) the glyph has a disc behind it, at a row's right end it stands alone. Decoration: it takes no focus and
// has no name, the hint bar says which button it is.
Item {
    id: mark

    property real u: 1
    property bool shown: false
    property bool onArt: false

    width: Theme.iconM * u
    height: width
    visible: shown
    Accessible.ignored: true

    Rectangle {
        objectName: "optionsMarkDisc"
        anchors.fill: parent
        visible: mark.onArt
        radius: width / 2
        color: Theme.toastBackground
    }

    Icon {
        objectName: "optionsMarkGlyph"
        anchors.centerIn: parent
        u: mark.u
        size: mark.onArt ? 28 : Theme.iconM // token-ok: component-local, 04 §5
        name: "more_horiz"
        color: Theme.text
    }
}
