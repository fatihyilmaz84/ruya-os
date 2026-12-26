import QtQuick
import RuyaKit

// The caption of a refused call under a row of a SettingsPane (04 §5.6 "Import"): one line, `typeCaption` in `errorText`, 36 u
// high, its text in line with the row's. Never a toast; it takes no focus. The owner says when it shows.
Text {
    property real u: 1

    width: parent ? parent.width : 0
    height: 36 * u       // token-ok: component-local, 04 §5.6 "Import"
    leftPadding: Theme.spaceL * u
    rightPadding: Theme.spaceL * u
    verticalAlignment: Text.AlignVCenter
    elide: Text.ElideRight
    textFormat: Text.PlainText
    color: Theme.errorText
    font.pixelSize: Theme.typeCaption * u
}
