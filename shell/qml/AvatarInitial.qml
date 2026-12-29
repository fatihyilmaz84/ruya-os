import QtQuick
import RuyaShell

// The first letter of a person's name on their round avatar (04 §5.19): the light ink on the person's colour, on
// every theme, for the ten colours are made for it; the theme's text on glass (no person, the Guest card).
Text {
    id: initial

    property string name
    property bool onColor: true

    anchors.centerIn: parent
    textFormat: Text.PlainText
    text: name.length > 0 ? CapsText.initial(name) : ""
    color: onColor ? Theme.inkLight : Theme.text
    font.weight: Theme.weightLight
}
