pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// "Keep this resolution?" (T-198): shown by the shell, on top of everything, while the screen runs
// on a mode that is not confirmed yet (Display.confirming). The countdown runs from
// Display.confirmSeconds; when it reaches zero, or on Back, the previous mode is restored
// (Display.revert, which restarts the shell, whatever the service answers).
//
// A screen that cannot show the mode shows nothing, and the owner presses buttons blind. So the
// default focus is **Revert**: a blind Accept goes back to the old mode; Keep needs a Right and
// then Accept. Accept is ignored for the first `Display.acceptGraceMs` after the dialog appears (a
// double press on the picker's row must not keep a mode nobody has seen); Back and the countdown
// work at once. A Keep the service refuses shows a toast and the countdown goes on, so it still
// reverts. The hint bar's A names the focused button (`modalHints`).
// Modal: it accepts every key, so nothing leaks to the page underneath. RuyaKit's Dialog card, capped to the
// screen (`fitToScreen`): its texts wrap at `textMax` at a big UI size.
// `shown` is true while the shell runs on a mode nobody has confirmed; the Shell sets it (it first opens
// the page the owner made the change on, so that focus returns there).
DialogCard {
    id: dialog

    property int secondsLeft: Display.confirmSeconds
    property Item returnTo: null
    // Accept counts only once the grace time has passed since the dialog appeared.
    property bool acceptReady: false
    // A Keep is on its way to the service: the countdown must not revert under it.
    property bool keeping: false

    // What the buttons do while it is open (Shell.hintList): A follows the focused button.
    readonly property var modalHints: [{ action: "accept", text: keepButton.activeFocus ? qsTr("Keep") : qsTr("Revert") },
                                       { action: "back", text: qsTr("Revert") }]

    // The mode on trial, for the text: "3840 × 2160, 60 Hz".
    readonly property string modeText: DisplayText.modeLabel(Display.pendingWidth, Display.pendingHeight,
                                                              Display.pendingRefreshMhz)

    // `handed`: the item it opened over has the focus back; else the Shell finds what has it.
    signal closed(bool handed)

    function keep() {
        Sfx.select()
        keeping = true
        Display.keep()
    }

    function revert() {
        Sfx.back()
        countdown.stop()
        Display.revert()
    }

    // The Accept key on a button: ignored until the grace time has passed.
    function accept(button) {
        if (!acceptReady)
            return
        if (button === "keep")
            keep()
        else
            revert()
    }

    onShownChanged: {
        if (shown) {
            returnTo = Window.activeFocusItem
            secondsLeft = Display.confirmSeconds
            keeping = false
            acceptReady = false
            revertButton.forceActiveFocus()
            countdown.restart()
            grace.restart()
        } else {
            countdown.stop()
            grace.stop()
            const target = returnTo
            returnTo = null
            const handed = target !== null && target.visible && target.enabled
            if (handed)
                target.forceActiveFocus()
            closed(handed)
        }
    }

    Timer {
        id: grace
        objectName: "modeGrace"
        interval: Display.acceptGraceMs
        onTriggered: dialog.acceptReady = true
    }

    // One step per Display.countdownTickMs; the last one reverts (unless a Keep is being answered).
    Timer {
        id: countdown
        objectName: "modeCountdown"
        interval: Display.countdownTickMs
        repeat: true
        onTriggered: {
            dialog.secondsLeft = Math.max(0, dialog.secondsLeft - 1)
            if (dialog.secondsLeft === 0 && !dialog.keeping) {
                stop()
                dialog.revert()
            }
        }
    }

    Connections {
        target: Display
        function onKeepFinished(status) {
            if (!dialog.shown)
                return
            dialog.keeping = false
            if (status === "ok")
                return
            // The service did not take it: say so, and let the countdown revert.
            Notifications.show(qsTr("The setting could not be kept"), "error", "", "", qsTr("The previous one comes back when the time is up."))
            if (dialog.secondsLeft === 0)
                dialog.revert()
        }
    }

    fitToScreen: true
    panel.objectName: "modeConfirmPanel"

    Text {
        id: titleText
        objectName: "modeConfirmTitle"
        anchors.horizontalCenter: parent.horizontalCenter
        width: Math.min(implicitWidth, dialog.textMax)
        text: qsTr("Keep this resolution?")
        color: Theme.text
        font.pixelSize: Theme.typeTitle * dialog.u
        font.weight: Theme.weightDemiBold
        wrapMode: Text.Wrap
        horizontalAlignment: Text.AlignHCenter
    }

    Text {
        id: modeLine
        objectName: "modeConfirmMode"
        anchors.horizontalCenter: parent.horizontalCenter
        width: Math.min(implicitWidth, dialog.textMax)
        text: dialog.modeText
        color: Theme.text
        font.pixelSize: Theme.typeHeadline * dialog.u
        font.weight: Theme.weightDemiBold
        wrapMode: Text.Wrap
        horizontalAlignment: Text.AlignHCenter
    }

    Text {
        id: detailText
        objectName: "modeConfirmDetail"
        anchors.horizontalCenter: parent.horizontalCenter
        width: Math.min(implicitWidth, dialog.textMax)
        text: qsTr("If you do nothing, the previous setting comes back in %n second(s).", "", dialog.secondsLeft)
        color: Theme.textDim
        font.pixelSize: Theme.typeBody * dialog.u
        wrapMode: Text.Wrap
        horizontalAlignment: Text.AlignHCenter
    }

    Row {
        id: buttons
        anchors.horizontalCenter: parent.horizontalCenter
        spacing: Theme.spaceM * dialog.u

        SecondaryButton {
            id: revertButton
            objectName: "modeRevert"
            u: dialog.u
            text: qsTr("Revert")
            onAccepted: dialog.accept("revert")
            Keys.onRightPressed: { Sfx.navigate(); keepButton.forceActiveFocus() }
        }

        PrimaryButton {
            id: keepButton
            objectName: "modeKeep"
            u: dialog.u
            text: qsTr("Keep")
            onAccepted: dialog.accept("keep")
            Keys.onLeftPressed: { Sfx.navigate(); revertButton.forceActiveFocus() }
        }
    }

    Keys.onPressed: event => {
        if (BackKey.isBackOrBackspace(event.key))
            dialog.revert()
    }
}
