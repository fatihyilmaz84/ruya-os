pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// Remap buttons -> the capture dialog (RUY-465, 06 §7): "Press the new button for <name>". A dialog
// card (04 §5) with the source's glyph at 80 u (`glyphSize` × 2, a literal of this dialog), an
// arrow and an 80 u empty slot ringed in `focusRing` with "?", a 480 u ProgressBar draining over
// 5 s, and "Any button on the <pad>.". Opened with `below` ("Same as all games"), a last line offers it: every
// button is a target, so a stick pushed far is the choice (belowChosen(); RUY-2500).
//
// It reads the pad's live test stream (PadTest, while it is open and `covered` is false; covered, the
// 5 s wait and start again on return), not the navigation keys: the first press of a remappable input (a trigger past a quarter) is the new
// target (captured(input)). Every key is taken while it is open. Esc or Backspace on a keyboard,
// 5 s without a press, the test ending or refused cancel it silently (cancelled()); a refused start
// also says "Controllers can't be read right now.". A pad's B sends Esc as well as its press on the
// stream: Esc waits `escGraceMs` for a press before it cancels. After a capture the dialog keeps the
// keys until that input is released (at least `guardMs`, at most `guardMaxMs`), so the key the same
// press sent (Enter for A) never reaches the row and opens the capture again. RuyaKit's Dialog card, at least
// 880 u wide where the screen has it, inside the safe area (`fitToScreen`): its texts wrap.
DialogCard {
    id: dialog

    property string padId: ""
    property string padName: ""         // the short name: "DualSense"
    property string family: ""
    property string source: ""          // the input being remapped
    property string below: ""           // what a stick offers instead of a button; "" offers nothing
    property Item returnTo: null
    // Something else has the keys: the Hub or a system dialog lies over this one. (Page.covered is true under this dialog too.)
    readonly property bool covered: !activeFocus

    readonly property int timeoutMs: 5000   // the capture's window (not a Theme duration: a time limit)
    readonly property int escGraceMs: 150
    readonly property int guardMs: 250
    readonly property int guardMaxMs: 1500
    readonly property int stickChoice: 24000    // how far a stick is pushed to choose `below` (of 32767)
    readonly property int stickRest: 8000
    // The stick axes already pushed when the wait began: they count once they have rested.
    property var heldAxes: []
    property double waitingSince: 0

    // The capture is over (captured or cancelled), the dialog fades out but may still hold the keys.
    property bool closing: false
    property string captured: ""
    property bool capturedReleased: false
    property double capturedAt: 0
    // The time left, 1 -> 0 over timeoutMs (the bar).
    property real remaining: 1

    // A keyboard cancels with Esc; a pad has no cancel button here (B is a capture too), so it is told
    // how: no glyph, one sentence (HintBar: `actions: []`). Before any press the input counts as a pad.
    readonly property var modalHints: Input.activeFamily === "keyboard"
        ? [{ action: "back", family: "keyboard", text: qsTr("Cancel") }]
        : [{ actions: [], text: qsTr("Any button counts. Wait 5 seconds to cancel.") }]

    signal capturedInput(string input)
    signal belowChosen()
    signal cancelled()
    signal closed()

    fitToScreen: true

    function open(source, padId, padName, family, below) {
        returnTo = Window.activeFocusItem
        dialog.below = below ?? ""
        dialog.source = source
        dialog.padId = padId
        dialog.padName = padName
        dialog.family = family
        captured = ""
        capturedReleased = false
        closing = false
        shown = true
        dialog.forceActiveFocus()
        wait()
    }

    // The whole 5 s window, from now.
    function wait() {
        remaining = 1
        heldAxes = []
        waitingSince = Date.now()
        drain.restart()
        timeout.restart()
    }
    onCoveredChanged: {
        if (!shown || closing)
            return
        if (covered) {
            timeout.stop()
            escTimer.stop()
            drain.stop()
        } else {
            wait()
        }
    }

    // The inputs that can be a target, and whether this event presses one.
    function pressOf(input, value) {
        if (!GameControls.sources.includes(input))
            return false
        return GameControls.isAxis(input) ? value >= 8192 : value !== 0
    }

    function isStick(input) {
        return ["left_x", "left_y", "right_x", "right_y"].includes(input)
    }
    // Whether this event is the choice of `below`.
    function choosesBelow(input, value) {
        if (below === "" || !isStick(input))
            return false
        const far = Math.abs(value)
        if (far <= stickRest) {
            heldAxes = heldAxes.filter(a => a !== input)
            return false
        }
        if (far < stickChoice)
            return false
        if (Date.now() - waitingSince < guardMs && !heldAxes.includes(input))
            heldAxes = heldAxes.concat([input])
        return !heldAxes.includes(input)
    }

    function capture(input) {
        if (closing)
            return
        closing = true
        captured = input
        capturedReleased = false
        capturedAt = Date.now()
        timeout.stop()
        escTimer.stop()
        drain.stop()
        shown = false
        guard.start()
        if (isStick(input))
            dialog.belowChosen()
        else
            dialog.capturedInput(input)
    }

    function cancel() {
        if (closing)
            return
        closing = true
        timeout.stop()
        escTimer.stop()
        drain.stop()
        shown = false
        finish()
        dialog.cancelled()
    }

    // The end of the dialog: the stream stops, the focus goes back.
    function finish() {
        guard.stop()
        closing = false
        const target = returnTo
        returnTo = null
        if (target && target.visible && target.enabled)
            target.forceActiveFocus()
        closed()
    }

    Timer {
        id: timeout
        interval: dialog.timeoutMs
        onTriggered: dialog.cancel()
    }
    Timer {
        id: escTimer
        interval: dialog.escGraceMs        // a pad's B press on the stream wins over its Esc key
        onTriggered: dialog.cancel()
    }
    Timer {
        id: guard
        interval: 50
        repeat: true
        onTriggered: {
            const held = Date.now() - dialog.capturedAt
            if ((dialog.capturedReleased && held >= dialog.guardMs) || held >= dialog.guardMaxMs)
                dialog.finish()
        }
    }
    NumberAnimation {
        id: drain
        target: dialog
        property: "remaining"
        from: 1
        to: 0
        duration: dialog.timeoutMs          // the time left, not a motion token
    }

    PadTest {
        padId: dialog.shown || dialog.closing ? dialog.padId : ""
        covered: dialog.covered
        holdLeftStick: dialog.below !== ""   // a stick pushed for `below` sends no navigation keys
        onInput: (input, value, source) => {
            if (dialog.closing) {
                if (dialog.captured === input && (dialog.isStick(input) ? Math.abs(value) <= dialog.stickRest
                                                                         : !dialog.pressOf(input, value)))
                    dialog.capturedReleased = true
                return
            }
            if (dialog.shown && (dialog.pressOf(input, value) || dialog.choosesBelow(input, value)))
                dialog.capture(input)
        }
        onRefused: {
            if (dialog.shown && !dialog.closing)
                dialog.cancel()
        }
        onEnded: {
            if (dialog.shown && !dialog.closing)
                dialog.cancel()
        }
    }

    // Still there (transparent) and taking the keys while it holds them after a capture.
    visible: opacity > 0 || closing
    enabled: shown || closing

    panel.objectName: "remapCapturePanel"
    // The texts get the room they may use, and the column follows what they fill of it.
    column.width: Math.min(dialog.contentMax, Math.max(880 * dialog.u - 2 * dialog.paddingX, title.contentWidth, detail.contentWidth))

    Text {
        id: title
        objectName: "remapCaptureTitle"
        anchors.horizontalCenter: parent.horizontalCenter
        width: dialog.textMax
        textFormat: Text.PlainText
        text: qsTr("Press the new button for %1").arg(GameControls.buttonName(dialog.source, dialog.family))
        color: Theme.text
        font.pixelSize: Theme.typeTitle * dialog.u
        font.weight: Theme.weightDemiBold
        wrapMode: Text.Wrap
        horizontalAlignment: Text.AlignHCenter
    }

    Row {
        anchors.horizontalCenter: parent.horizontalCenter
        spacing: Theme.spaceL * dialog.u

        ButtonGlyph {
            objectName: "remapCaptureSource"
            anchors.verticalCenter: parent.verticalCenter
            u: 2 * dialog.u                    // 80 u: glyphSize × 2, this dialog's literal (04 §5)
            position: dialog.source
            family: dialog.family
        }
        Text {
            anchors.verticalCenter: parent.verticalCenter
            text: "→"
            color: Theme.text
            font.pixelSize: Theme.typeTitle * dialog.u
            font.weight: Theme.weightLight
        }
        Rectangle {
            objectName: "remapCaptureSlot"
            anchors.verticalCenter: parent.verticalCenter
            width: 2 * Theme.glyphSize * dialog.u          // 80 u, as the source glyph
            height: width
            radius: width / 2
            color: "transparent"
            border.width: Theme.focusRingWidth * dialog.u
            border.color: Theme.focusRing
            Text {
                anchors.centerIn: parent
                text: "?"
                color: Theme.text
                font.pixelSize: Theme.typeTitle * dialog.u
                font.weight: Theme.weightLight
            }
        }
    }

    ProgressBar {
        objectName: "remapCaptureTimer"
        fillName: "remapCaptureTimerFill"
        anchors.horizontalCenter: parent.horizontalCenter
        width: 480 * dialog.u
        u: dialog.u
        animated: false                  // drained by `remaining`, frame by frame
        value: dialog.remaining
    }

    Text {
        id: detail
        objectName: "remapCaptureDetail"
        anchors.horizontalCenter: parent.horizontalCenter
        width: dialog.textMax
        textFormat: Text.PlainText          // a pad's own name
        text: qsTr("Any button on the %1.").arg(dialog.padName)
        color: Theme.textDim
        font.pixelSize: Theme.typeBody * dialog.u
        wrapMode: Text.Wrap
        horizontalAlignment: Text.AlignHCenter
    }

    Text {
        objectName: "remapCaptureBelow"
        anchors.horizontalCenter: parent.horizontalCenter
        width: dialog.textMax
        visible: dialog.below !== ""
        textFormat: Text.PlainText          // an app's own name
        text: qsTr("Move a stick for “%1”.").arg(dialog.below)
        color: Theme.text
        font.pixelSize: Theme.typeBody * dialog.u
        wrapMode: Text.Wrap
        horizontalAlignment: Text.AlignHCenter
    }

    // Modal: every key stops here (DialogCard takes the presses, the releases are taken here). Esc or Backspace
    // (a keyboard) cancels after the grace period.
    Keys.onPressed: event => {
        if (BackKey.isBackOrBackspace(event.key) && !event.isAutoRepeat && dialog.shown && !dialog.closing
                && !escTimer.running)
            escTimer.start()
    }
    Keys.onReleased: event => { event.accepted = true }
}
