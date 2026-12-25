import QtQuick
import RuyaKit

// Dialog button (04 §5 "Dialog buttons", RUY-1564): the pill of a `DialogCard`'s button row, `buttonHeight` high, in
// two kinds. The card itself is buttonless: the owner puts these in its row (or, stacked, its column).
//
//   kind        "neutral" (default): `glass`, `focusFill` while focused; the safe choice (Cancel), and a confirm that
//               destroys nothing (Suspend, Roll back, Move). "danger": `dangerFill`, only a confirm that destroys data
//   text        the label, and the accessible name (WCAG 2.5.3: the visible label is the name; it names the action,
//               "Delete Ada", never "Confirm"). Plain text, so a device's or a profile's own name draws as typed
//   fixedWidth  a Cancel: the pill is `cancelWidth` (300 u) whatever its label. Otherwise it is as wide as its label
//               plus `spaceL` each side, never narrower than `cancelWidth` (`naturalWidth`)
//   maxWidth    pixels (not design units: an owner passes a width it measured). The pill stops there and the label
//               elides on the right, the full text stays the accessible name. An owner that stacks its pills sets
//               `width` to the full content width instead
//   dimmed      unavailable for now (the action runs): the label drops to `disabledOpacity`, the focus stays, Accept does
//               nothing. The hint bar's resolver then names no A (ControlState.resolveHints)
//   activated() Accept (Return, Enter, or the pad's A key): plays the select sound, then emits
//
// Focused, either kind draws the ring (`focusRingWidth`, `focusRing`); at rest the border is a hairline `glassBorder`.
// The label's `objectName` is the pill's with "Label" appended (`powerConfirm` -> `powerConfirmLabel`).
// Moving between pills is the owner's: Left/Right (a row) or Up/Down (stacked) and the Back key are its keys.
FocusScope {
    id: button

    property real u: 1
    property string text
    property string kind: "neutral"
    property bool fixedWidth: false
    property bool dimmed: false
    property real maxWidth: Infinity

    readonly property bool danger: kind === "danger"
    readonly property real cancelWidth: 300 * u // token-ok: component-local, 04 §5 "Dialog buttons"
    readonly property real labelPad: Theme.spaceL * u
    // The width the label asks for, whatever the room.
    readonly property real naturalWidth: fixedWidth ? cancelWidth : Math.max(cancelWidth, label.implicitWidth + 2 * labelPad)
    readonly property alias face: face

    signal activated()

    implicitWidth: Math.min(maxWidth, naturalWidth)
    implicitHeight: Theme.buttonHeight * u

    Accessible.role: Accessible.Button
    Accessible.name: text
    Accessible.focusable: true

    // The face carries the colour and the border, so an owner reads `color` off the pill itself.
    readonly property color color: face.color

    Rectangle {
        id: face
        anchors.fill: parent
        radius: height / 2
        color: button.danger ? Theme.dangerFill : (button.activeFocus ? Theme.focusFill : Theme.glass)
        border.width: button.activeFocus ? Theme.focusRingWidth * button.u : Theme.hairlineAt(button.u)
        border.color: button.activeFocus ? Theme.focusRing : Theme.glassBorder

        Text {
            id: label
            objectName: button.objectName + "Label"
            anchors.centerIn: parent
            width: Math.min(implicitWidth, parent.width - 2 * button.labelPad)
            horizontalAlignment: Text.AlignHCenter
            elide: Text.ElideRight
            textFormat: Text.PlainText
            text: button.text
            color: Qt.alpha(Theme.text, button.dimmed ? Theme.disabledOpacity : 1)
            font.pixelSize: Theme.typeHeadline * button.u
            font.weight: Theme.weightDemiBold
        }
    }

    function accept() {
        if (dimmed)
            return
        Sfx.select()
        activated()
    }

    // Once per press: a held key repeats nothing (ControlState.once).
    Keys.onReturnPressed: event => ControlState.once(event, button.accept)
    Keys.onEnterPressed: event => ControlState.once(event, button.accept)
}
