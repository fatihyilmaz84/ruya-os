import QtQuick
import RuyaKit

// The one state panel of the ROM Manager (04 §5.6 "First run and errors", RUY-1569): what a page shows in place of
// its content when it has none to show, centred in the page, its parts `spaceL` apart: the first run (no game
// yet), the door not answering (failed) and a profile that may not use the app (not-allowed). One component for
// the three, on every page (RomPage fills it from the page's `condition`).
//
//   icon, iconColor   the glyph at `iconL` (the first run's `usb`, an error's `warning` in `warningText`)
//   sentence          what is the matter, `typeBody` `textDim` (a plain ground is opaque, 04 §7)
//   detail            a line under it, `typeCaption` `text`: the details line "Details: failed", or what to do
//   buttonText        the primary button; "" draws none and the panel has no focus stop
//   buttonDimmed      its action is unavailable now: it keeps the focus and Accept emits `blocked()`, the reason is
//                     `reason`, the line above the button (PrimaryButton, 04 §5 Buttons)
//   note              under the button, `typeCaption` `text` (the first run's artwork notice)
//   caption           under the button, `typeCaption` `errorText` (a refused call: a caption, never a toast)
//
// `stop` is the button when there is one: what the page gives the focus.
Item {
    id: panel

    property real u: 1
    property string icon
    property color iconColor: Theme.text
    property string sentence
    property string detail
    property string buttonText
    property bool buttonDimmed: false
    property string reason
    property string note
    property string caption

    readonly property Item stop: button.visible ? button : null
    // The height its parts take: a page with less room scrolls (RomPage).
    readonly property real contentHeight: column.height

    signal accepted()
    signal blocked()

    Column {
        id: column
        objectName: "statePanel"
        anchors.centerIn: parent
        width: panel.width
        spacing: Theme.spaceL * panel.u

        Icon {
            id: glyph
            objectName: "stateIcon"
            anchors.horizontalCenter: parent.horizontalCenter
            name: panel.icon
            size: Theme.iconL
            u: panel.u
            color: panel.iconColor
        }
        Text {
            objectName: "stateSentence"
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            text: panel.sentence
            textFormat: Text.PlainText
            color: Theme.textDim
            font.pixelSize: Theme.typeBody * panel.u
        }
        Text {
            objectName: "stateDetail"
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            visible: panel.detail !== ""
            text: panel.detail
            textFormat: Text.PlainText
            color: Theme.text
            font.pixelSize: Theme.typeCaption * panel.u
        }
        Text {
            objectName: "stateReason"
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            visible: panel.reason !== ""
            text: panel.reason
            textFormat: Text.PlainText
            color: Theme.text
            font.pixelSize: Theme.typeCaption * panel.u
        }
        PrimaryButton {
            id: button
            objectName: "stateButton"
            anchors.horizontalCenter: parent.horizontalCenter
            visible: panel.buttonText !== ""
            u: panel.u
            text: panel.buttonText
            dimmed: panel.buttonDimmed
            onAccepted: panel.accepted()
            onBlocked: panel.blocked()
        }
        Text {
            objectName: "stateNote"
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            visible: panel.note !== ""
            text: panel.note
            textFormat: Text.PlainText
            color: Theme.text
            font.pixelSize: Theme.typeCaption * panel.u
        }
        Text {
            objectName: "stateCaption"
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            visible: panel.caption !== ""
            text: panel.caption
            textFormat: Text.PlainText
            color: Theme.errorText
            font.pixelSize: Theme.typeCaption * panel.u
        }
    }
}
