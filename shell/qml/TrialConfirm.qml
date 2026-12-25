pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// A question about a change that is already in use and goes back by itself ("Keep this resolution?", T-198; "Do you hear
// the sound?", RUY-1626): a title, a line, what happens without an answer, and two buttons. It never counts on being seen or
// understood: the default focus is on the button that goes back, so a blind Accept is safe; keeping needs a Right and then
// Accept. The button that goes back and Back can mean different things (`backText`, `revertRequested(answered)`): the
// button is an answer, Back is none. Accept is ignored for the first `graceMs` after the dialog appears (a double press on the row that made the change must
// not answer a question nobody has seen); Back and the countdown work at once. The countdown is drawn here from `seconds`;
// `countdownEnded` says it reached zero, and what that means is the owner's.
// Modal: it accepts every key, so nothing leaks to what lies underneath. RuyaKit's Dialog card, capped to the
// screen (`fitToScreen`): its texts wrap at `textMax` at a big UI size.
// `shown` is set by the Shell.
DialogCard {
    id: dialog

    // The object names start with it: "mode" gives modeConfirmTitle, modeKeep, ...
    required property string namePrefix
    property string title
    property string line
    property string detail
    property string keepText: qsTr("Keep")
    property string revertText
    property string backText: revertText
    // How long the change waits, told anew whenever it is known better.
    property int seconds: 0
    property int tickMs: 1000
    property int graceMs: 1000

    property int secondsLeft: seconds
    onSecondsChanged: if (shown) secondsLeft = seconds
    property Item returnTo: null
    // Accept counts only once the grace time has passed since the dialog appeared.
    property bool acceptReady: false
    // A Keep is on its way to the service: the countdown must not revert under it.
    property bool keeping: false

    // What the buttons do while it is open (Shell.hintList): A follows the focused button.
    readonly property var modalHints: [{ action: "accept", text: keepButton.activeFocus ? keepText : revertText },
                                       { action: "back", text: backText }]

    // `target`: the item it opened over, or what the Shell put there since; the Shell gives the focus back (Shell.giveBack).
    signal closed(Item target)
    signal keepRequested()
    // `answered`: with the button, not with Back or because the time is up.
    signal revertRequested(bool answered)
    signal countdownEnded()

    function keep() {
        Sfx.select()
        keeping = true
        keepRequested()
    }

    function revert(answered = false) {
        Sfx.back()
        countdown.stop()
        revertRequested(answered)
    }

    // The Accept key on a button: ignored until the grace time has passed.
    function accept(button) {
        if (!acceptReady)
            return
        if (button === "keep")
            keep()
        else
            revert(true)
    }

    onShownChanged: {
        if (shown) {
            returnTo = Window.activeFocusItem
            secondsLeft = dialog.seconds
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
            closed(target)
        }
    }

    Timer {
        id: grace
        objectName: dialog.namePrefix + "Grace"
        interval: dialog.graceMs
        onTriggered: dialog.acceptReady = true
    }

    // One step per `tickMs`; the last one ends it (unless a Keep is being answered).
    Timer {
        id: countdown
        objectName: dialog.namePrefix + "Countdown"
        interval: dialog.tickMs
        repeat: true
        onTriggered: {
            dialog.secondsLeft = Math.max(0, dialog.secondsLeft - 1)
            if (dialog.secondsLeft === 0 && !dialog.keeping) {
                stop()
                dialog.countdownEnded()
            }
        }
    }

    fitToScreen: true
    panel.objectName: namePrefix + "ConfirmPanel"

    Text {
        id: titleText
        objectName: dialog.namePrefix + "ConfirmTitle"
        anchors.horizontalCenter: parent.horizontalCenter
        width: Math.min(implicitWidth, dialog.textMax)
        text: dialog.title
        color: Theme.text
        font.pixelSize: Theme.typeTitle * dialog.u
        font.weight: Theme.weightDemiBold
        wrapMode: Text.Wrap
        horizontalAlignment: Text.AlignHCenter
    }

    Text {
        id: modeLine
        objectName: dialog.namePrefix + "ConfirmLine"
        anchors.horizontalCenter: parent.horizontalCenter
        width: Math.min(implicitWidth, dialog.textMax)
        text: dialog.line
        color: Theme.text
        font.pixelSize: Theme.typeHeadline * dialog.u
        font.weight: Theme.weightDemiBold
        wrapMode: Text.Wrap
        horizontalAlignment: Text.AlignHCenter
    }

    Text {
        id: detailText
        objectName: dialog.namePrefix + "ConfirmDetail"
        anchors.horizontalCenter: parent.horizontalCenter
        width: Math.min(implicitWidth, dialog.textMax)
        text: dialog.detail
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
            objectName: dialog.namePrefix + "Revert"
            u: dialog.u
            text: dialog.revertText
            onAccepted: dialog.accept("revert")
            Keys.onRightPressed: { Sfx.navigate(); keepButton.forceActiveFocus() }
        }

        PrimaryButton {
            id: keepButton
            objectName: dialog.namePrefix + "Keep"
            u: dialog.u
            text: dialog.keepText
            onAccepted: dialog.accept("keep")
            Keys.onLeftPressed: { Sfx.navigate(); revertButton.forceActiveFocus() }
        }
    }

    Keys.onPressed: event => {
        if (BackKey.isBackOrBackspace(event.key))
            dialog.revert()
    }
}
