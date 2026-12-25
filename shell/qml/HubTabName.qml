import QtQuick
import RuyaShell

// The name of the Ruya Hub's tab on screen (04 §5.11): the frame's heading, or at a large UI size the region's first line.
Text {
    property real u: 1

    height: 58 * u // token-ok: the title's line box, 04 §5.11
    verticalAlignment: Text.AlignVCenter
    textFormat: Text.PlainText
    elide: Text.ElideRight
    color: Theme.text
    font.pixelSize: Theme.typeTitle * u
    font.weight: Theme.weightDemiBold
    Accessible.role: Accessible.Heading
    Accessible.name: text
}
