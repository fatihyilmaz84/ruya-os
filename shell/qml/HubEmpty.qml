import QtQuick
import RuyaShell

// What a tab of the Ruya Hub says when it has nothing to list (04 §5.11): a glyph and two lines, in the middle of `room` under
// `from`. No focus stop. Where they have no room the glyph goes first, then the second line.
Column {
    id: empty

    property real u: 1
    property real from: 0
    property real room: 0
    property alias icon: glyph.name
    property alias title: titleText.text
    property alias line: lineText.text

    readonly property real words: titleText.implicitHeight + spacing + lineText.implicitHeight

    y: from + Math.max(0, (room - height) / 2)
    spacing: Theme.spaceM * u

    Icon {
        id: glyph
        objectName: "hubEmptyIcon"
        visible: empty.words + empty.spacing + Theme.iconL * empty.u <= empty.room
        anchors.horizontalCenter: parent.horizontalCenter
        u: empty.u
        size: Theme.iconL
        color: Theme.textDim
    }
    Text {
        id: titleText
        objectName: "hubEmptyTitle"
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.WordWrap
        color: Theme.text
        font.pixelSize: Theme.typeBody * empty.u
        font.weight: Theme.weightDemiBold
    }
    Text {
        id: lineText
        objectName: "hubEmptyLine"
        visible: empty.words <= empty.room
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.WordWrap
        color: Theme.text
        font.pixelSize: Theme.typeCaption * empty.u
    }
}
