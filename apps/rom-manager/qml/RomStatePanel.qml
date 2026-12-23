import QtQuick
import RuyaKit

// The one state panel of the ROM Manager (04 §5.6 "First run and errors", RUY-1569): what a page shows in place of
// its content when it has none to show, centred in the page, its parts `spaceL` apart (less
// `room` than they need: the glyph goes first, then they stand `spaceS` apart): the first run (no game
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

    readonly property Item stop: button.shown ? button : null
    // The height the page has for it, and the height its parts take: a page with less room than that scrolls (RomPage).
    property real room: height
    readonly property real contentHeight: glyph.visible ? looseHeight + glyphSpan : crowded ? textHeight + (parts.length - 1) * Theme.spaceS * u : looseHeight

    readonly property var parts: [sentenceText, detailText, reasonText, button, noteText, captionText].filter(p => p.shown)
    readonly property real textHeight: parts.reduce((sum, p) => sum + p.implicitHeight, 0)
    readonly property real looseHeight: textHeight + (parts.length - 1) * Theme.spaceL * u
    readonly property real glyphSpan: (Theme.iconL + Theme.spaceL) * u
    readonly property bool crowded: looseHeight > room

    signal accepted()
    signal blocked()

    Column {
        id: column
        objectName: "statePanel"
        anchors.centerIn: parent
        width: panel.width
        spacing: (panel.crowded ? Theme.spaceS : Theme.spaceL) * panel.u

        Icon {
            id: glyph
            objectName: "stateIcon"
            visible: panel.looseHeight + panel.glyphSpan <= panel.room
            anchors.horizontalCenter: parent.horizontalCenter
            name: panel.icon
            size: Theme.iconL
            u: panel.u
            color: panel.iconColor
        }
        Text {
            id: sentenceText
            objectName: "stateSentence"
            readonly property bool shown: true
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            text: panel.sentence
            textFormat: Text.PlainText
            color: Theme.textDim
            font.pixelSize: Theme.typeBody * panel.u
        }
        Text {
            id: detailText
            objectName: "stateDetail"
            readonly property bool shown: text !== ""
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            visible: shown
            text: panel.detail
            textFormat: Text.PlainText
            color: Theme.text
            font.pixelSize: Theme.typeCaption * panel.u
        }
        Text {
            id: reasonText
            objectName: "stateReason"
            readonly property bool shown: text !== ""
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            visible: shown
            text: panel.reason
            textFormat: Text.PlainText
            color: Theme.text
            font.pixelSize: Theme.typeCaption * panel.u
        }
        PrimaryButton {
            id: button
            objectName: "stateButton"
            readonly property bool shown: panel.buttonText !== ""
            anchors.horizontalCenter: parent.horizontalCenter
            visible: shown
            u: panel.u
            text: panel.buttonText
            dimmed: panel.buttonDimmed
            onAccepted: panel.accepted()
            onBlocked: panel.blocked()
        }
        Text {
            id: noteText
            objectName: "stateNote"
            readonly property bool shown: text !== ""
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            visible: shown
            text: panel.note
            textFormat: Text.PlainText
            color: Theme.text
            font.pixelSize: Theme.typeCaption * panel.u
        }
        Text {
            id: captionText
            objectName: "stateCaption"
            readonly property bool shown: text !== ""
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            visible: shown
            text: panel.caption
            textFormat: Text.PlainText
            color: Theme.errorText
            font.pixelSize: Theme.typeCaption * panel.u
        }
    }
}
