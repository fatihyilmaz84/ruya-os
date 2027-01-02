import QtQuick
import RuyaKit

// Primary button (04 §5): the one main verb of a screen (Play, Open Store). A pill filled with
// `primaryFill`; focus is the white ring one `focusRingOffset` outside, so a dark gap separates
// it from the fill.
FocusScope {
    id: button

    property real u: 1
    property string text
    // Pixels: never narrower than this (the floor of a dialog's pills, DialogButton.cancelWidth).
    property real minWidth: 0
    // Its action is unavailable for now (a game still closing, T-458): the fill and label dim to
    // disabledOpacity, the focus ring does not, and Accept emits `blocked()` in place of `accepted()` (as
    // SecondaryButton does): the screen says why.
    property bool dimmed: false
    // Dimmed, and Accept says a reason that stands nowhere on the screen now: the hint bar keeps its A (ControlState.resolveHints).
    property bool answers: false
    // Its action runs and the label says so: the button stays at full contrast and keeps the focus, and Accept does nothing.
    property bool busy: false
    // Accept is handled by the owner (AcceptHold: on release, with a long press): the button then lets the
    // key through instead of acting on the press, dimmed or not (HeroBlock, RUY-16); the owner's tap calls
    // `ControlState.activate(button)`, which emits `accepted()`, or `blocked()` while dimmed.
    property bool acceptOnRelease: false
    // Its Options menu is open (04 §5): the button keeps its look and loses only the focus ring.
    property bool anchored: false
    // The Hold ring replaces the label while it shows (the owner feeds both).
    property bool holdShown: false
    property real holdProgress: 0

    signal accepted()
    signal blocked()

    implicitWidth: Math.max(minWidth, label.implicitWidth + 2 * Theme.spaceXl * u)
    implicitHeight: Theme.rowHeight * u

    Accessible.role: Accessible.Button
    Accessible.name: ControlState.accessibleName(text, dimmed)
    Accessible.focusable: true

    Rectangle {
        id: face
        anchors.fill: parent
        radius: height / 2
        color: Theme.primaryFill
        opacity: button.dimmed ? Theme.disabledOpacity : 1

        Text {
            id: label
            objectName: "buttonLabel"
            anchors.centerIn: parent
            textFormat: Text.PlainText
            text: button.text
            color: Theme.onPrimary
            font.pixelSize: Theme.typeHeadline * button.u
            font.weight: Theme.weightDemiBold
            visible: !holdRing.shown
        }
    }

    // Always visible while focused, never animated away mid-move (04 §4).
    Rectangle {
        objectName: "focusRing"
        anchors.fill: face
        anchors.margins: -Theme.focusRingOffset * button.u
        radius: height / 2
        color: "transparent"
        border.width: Theme.focusRingWidth * button.u
        border.color: Theme.focusRing
        opacity: button.activeFocus && !button.anchored ? 1 : 0
        Behavior on opacity { NumberAnimation { duration: Theme.focusMs } }
    }

    HoldRing {
        id: holdRing
        objectName: "buttonHoldRing"
        anchors.centerIn: parent
        u: button.u
        shown: button.holdShown
        progress: button.holdProgress
    }

    // The one accept path of both button kinds (ControlState.press, then activate): a dimmed button emits `blocked()`,
    // a busy one nothing.
    function press(event) {
        ControlState.press(button, event)
    }
    Keys.onReturnPressed: event => press(event)
    Keys.onEnterPressed: event => press(event)
}
