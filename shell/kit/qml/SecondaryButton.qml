import QtQuick
import RuyaKit

// Secondary button (04 §5): a glass pill next to a primary one (Details). Row focus: fill
// `focusFill`, border 1 -> 4 px `focusRing`, no scale.
// With `iconName` it is an icon-only button (04 §5.6 "Gear button", RUY-1415): a circle `rowHeight` across with
// the glyph at `iconM` in the middle, filled while lit; `text` is then only its accessible name, never drawn.
FocusScope {
    id: button

    property real u: 1
    property string text
    property string iconName: ""
    readonly property bool iconOnly: iconName !== ""
    // Its action is unavailable for now (a non-admin on Fix match, 04 §5 "Buttons"): the label, fill and border drop to
    // disabledOpacity, the focus keeps its fill and ring, the accessible name says so, and Accept emits `blocked()`
    // in place of `accepted()` (as a dimmed row does): the screen's status line gives the reason.
    property bool dimmed: false
    // As PrimaryButton: Accept is the owner's (on release, with a long press), dimmed or not; `anchored` keeps the
    // focused fill while the Options menu is open and drops only the ring; the Hold ring replaces the label.
    property bool acceptOnRelease: false
    property bool anchored: false
    property bool holdShown: false
    property real holdProgress: 0
    readonly property bool lit: activeFocus || anchored

    signal accepted()
    signal blocked()

    // The fill or rim colour at `disabledOpacity` of its own alpha while dimmed.
    function faded(c) {
        return button.dimmed ? Qt.alpha(c, c.a * Theme.disabledOpacity) : c
    }

    implicitWidth: iconOnly ? Theme.rowHeight * u : label.implicitWidth + 2 * Theme.spaceXl * u
    implicitHeight: Theme.rowHeight * u

    Accessible.role: Accessible.Button
    Accessible.name: ControlState.accessibleName(text, dimmed)
    Accessible.focusable: true

    Rectangle {
        objectName: "buttonFace"
        anchors.fill: parent
        radius: height / 2
        // A dimmed button at rest fades its glass and rim; lit, the fill and the ring are the focus and stay.
        color: button.lit ? Theme.focusFill : button.faded(Theme.glass)
        border.width: button.activeFocus && !button.anchored ? Theme.focusRingWidth * button.u : Theme.hairlineAt(button.u)
        border.color: button.activeFocus && !button.anchored ? Theme.focusRing : button.faded(Theme.glassBorder)

        Text {
            id: label
            objectName: "buttonLabel"
            anchors.centerIn: parent
            textFormat: Text.PlainText
            text: button.text
            color: Theme.text
            opacity: button.dimmed ? Theme.disabledOpacity : 1
            font.pixelSize: Theme.typeHeadline * button.u
            font.weight: Theme.weightDemiBold
            visible: !holdRing.shown && !button.iconOnly
        }

        Icon {
            objectName: "buttonIcon"
            anchors.centerIn: parent
            visible: button.iconOnly && !holdRing.shown
            u: button.u
            name: button.iconName
            filled: button.lit
            opacity: button.dimmed ? Theme.disabledOpacity : 1
        }
    }

    HoldRing {
        id: holdRing
        objectName: "buttonHoldRing"
        anchors.centerIn: parent
        u: button.u
        shown: button.holdShown
        progress: button.holdProgress
    }

    // The one accept path of both button kinds (ControlState.press, then activate): a dimmed button emits `blocked()`.
    Keys.onReturnPressed: event => ControlState.press(button, event)
    Keys.onEnterPressed: event => ControlState.press(button, event)
}
