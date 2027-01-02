import QtQuick
import RuyaKit

// Dialog button (04 §5 "Dialog buttons", RUY-1564): the pill of a `DialogCard`'s button row (`DialogButtonRow`), in two
// kinds. The card itself is buttonless.
//
//   kind        "neutral" (default): `glass`, `focusFill` while focused; the safe choice (Cancel), and a confirm that
//               destroys nothing (Suspend, Roll back, Move). "danger": `dangerFill`, only a confirm that destroys data
//   text        the label, and the accessible name (WCAG 2.5.3: the visible label is the name; it names the action,
//               "Delete Ada", never "Confirm"). Plain text, so a device's or a profile's own name draws as typed
//   size        as wide as its label plus `spaceL` each side, never narrower than `cancelWidth` (300 u), and
//               `buttonHeight` high. A label is never cut: a pill given less width than its words (a stacked pill with
//               a long name) wraps them and grows
//   dimmed      unavailable for now (the action runs): the label drops to `disabledOpacity`, the focus stays, Accept does
//               nothing. The hint bar's resolver then names no A (ControlState.resolveHints)
//   activated() Accept (Return, Enter, or the pad's A key): plays the select sound, then emits
//
// Focused, either kind draws the ring (`focusRingWidth`, `focusRing`); at rest the border is a hairline `glassBorder`.
// The label's `objectName` is the pill's with "Label" appended (`powerConfirm` -> `powerConfirmLabel`).
// Moving between pills is the row's; the Back key is the card's.
FocusScope {
    id: button

    property real u: 1
    property string text
    property string kind: "neutral"
    property bool dimmed: false

    readonly property bool danger: kind === "danger"
    readonly property real cancelWidth: 300 * u // token-ok: component-local, 04 §5 "Dialog buttons"
    readonly property real labelPad: Theme.spaceL * u
    readonly property alias face: face

    signal activated()

    implicitWidth: Math.max(cancelWidth, label.implicitWidth + 2 * labelPad)
    implicitHeight: Math.max(Theme.buttonHeight * u, label.height + 2 * Theme.spaceS * u)

    Accessible.role: Accessible.Button
    Accessible.name: text
    Accessible.focusable: true

    // The face carries the colour and the border, so an owner reads `color` off the pill itself.
    readonly property color color: face.color

    Rectangle {
        id: face
        anchors.fill: parent
        radius: Math.min(height, Theme.buttonHeight * button.u) / 2
        color: button.danger ? Theme.dangerFill : (button.activeFocus ? Theme.focusFill : Theme.glass)
        border.width: button.activeFocus ? Theme.focusRingWidth * button.u : Theme.hairlineAt(button.u)
        border.color: button.activeFocus ? Theme.focusRing : Theme.glassBorder

        Text {
            id: label
            objectName: button.objectName + "Label"
            anchors.centerIn: parent
            width: Math.min(implicitWidth, parent.width - 2 * button.labelPad)
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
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
