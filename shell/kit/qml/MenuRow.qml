import QtQuick
import RuyaKit

// One row of a menu's sheet (04 §5 "Options menu", §5.14): a pill with a glyph and a label. The Options menu and the power
// card draw it. The owner keeps the focus, the keys and the place (MenuRowPlaces); a row is a picture of them.
//
//   focused   the menu's focus is on this row: the ring is on it at once, the glyph is filled
//   reveal    how much of the glyph and the label is there (1: all): a row that grows out of something shows them as it does
//   glided    the owner's FocusGlide draws the fill of the focused row; else the row draws it itself
Item {
    id: row

    property real u: 1
    property string label
    property string icon
    property bool focused: false
    property bool glided: false
    property real reveal: 1

    height: Theme.buttonHeight * u

    Accessible.role: Accessible.MenuItem
    Accessible.name: label
    Accessible.focusable: true
    Accessible.focused: focused

    Rectangle {
        objectName: "menuRowFill"
        anchors.fill: parent
        radius: height / 2
        color: row.focused && !row.glided ? Theme.focusFill : "transparent"
    }
    Rectangle {
        objectName: "menuRowRing"
        anchors.fill: parent
        radius: height / 2
        color: "transparent"
        border.width: row.focused ? Theme.focusRingWidth * row.u : 0
        border.color: Theme.focusRing
    }
    Icon {
        id: glyph
        objectName: "menuRowIcon"
        // In the middle of a row that is still as narrow as a disc.
        x: Math.min(Theme.spaceL * row.u, (row.width - width) / 2)
        opacity: row.reveal
        anchors.verticalCenter: parent.verticalCenter
        u: row.u
        name: row.icon
        filled: row.focused
        color: Theme.text
    }
    Text {
        objectName: "menuRowLabel"
        opacity: row.reveal
        anchors.verticalCenter: parent.verticalCenter
        x: glyph.x + Theme.iconM * row.u + Theme.spaceS * row.u
        width: Math.max(0, parent.width - x - Theme.spaceL * row.u)
        textFormat: Text.PlainText
        maximumLineCount: 1
        elide: Text.ElideRight
        text: row.label
        color: Theme.text
        font.pixelSize: Theme.typeBody * row.u
    }
}
