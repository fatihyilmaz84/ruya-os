pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// "Restart now?" with Cancel and a button that names the action ("Restart now"). The one gate of Sleep, Restart and Turn off,
// for the power card, the Hub and the Power page (02 §1.4b):
//
//   request(action)   asks when the action would stop or lose something, or may (RunningWork), else does it at once
//   open(action)      always asks ("Restart now" of an update, and every "custom" question)
//
// The question says what would be stopped, as it changes; nothing but Confirm acts from there.
// Cancel has focus when it opens, so a stray Accept never powers the machine off. Confirm
// calls the Power singleton; Cancel and Back call nothing. Modal: it accepts every key.
// Focus returns to the item that had it before open() (checked for still being usable). RuyaKit's Dialog card and
// Dialog buttons (the Confirm pill plays the select sound).
DialogCard {
    id: dialog

    property string action: ""         // "suspend" | "restart" | "poweroff" | "custom"
    // For action "custom" (e.g. deleting a profile): the caller's own title and explanation;
    // Confirm then only emits confirmed("custom") and the caller does the work.
    property string customTitle: ""
    property string detail: ""
    // For action "custom": whether the confirm is destructive (danger-red, the default). A dialog
    // whose action is not (pairing a keyboard, RUY-411) sets false and gets the neutral pill, like Sleep.
    property bool customDestructive: true
    // Label and accessible name of the Confirm button for action "custom" (e.g. "Delete Ada").
    // Empty falls back to the generic "Confirm".
    property string customConfirmName: ""
    property Item returnTo: null
    // What the hint bar says while this is open (Shell.modalHintsOf).
    readonly property var modalHints: [{ action: "accept", text: qsTr("Select") }, { action: "back", text: qsTr("Cancel") }]

    // The action is already requested: emitted after the dialog closed because of Confirm, or by a request() that did not ask.
    signal confirmed(string action)
    signal closed()

    readonly property var titles: ({
        suspend: qsTr("Sleep now?"),
        restart: qsTr("Restart now?"),
        poweroff: qsTr("Turn off now?")
    })

    // The Confirm button's visible label and its accessible name (T-194): the action, not the
    // word "Confirm" (WCAG 2.5.3: the visible label is the name).
    readonly property string confirmName: {
        if (action === "suspend")
            return qsTr("Sleep now")
        if (action === "restart")
            return qsTr("Restart now")
        if (action === "poweroff")
            return qsTr("Turn off now")
        if (action === "custom" && customConfirmName.length > 0)
            return customConfirmName
        return qsTr("Confirm")
    }

    // What the action would stop, a sentence a line: it follows what runs while the question is open, and stays as it was
    // while it fades.
    property string facts: ""
    Binding {
        target: dialog
        property: "facts"
        value: RunningWork.sentences(dialog.action).join("\n")
        when: dialog.shown
        restoreMode: Binding.RestoreNone
    }

    function request(which) {
        if (shown)
            return
        if (RunningWork.asks(which))
            open(which)
        else if (act(which))
            confirmed(which)
    }

    // Does the action; false when one is under way already (a second press).
    function act(which) {
        if (which === "custom")
            return true
        if (Power.busy)
            return false
        if (which === "suspend")
            Power.suspend()
        else if (which === "restart")
            Power.restart()
        else if (which === "poweroff")
            Power.powerOff()
        return true
    }

    function open(which) {
        returnTo = Window.activeFocusItem
        action = which
        shown = true
        cancelButton.forceActiveFocus()
    }

    function close() {
        shown = false
        const target = returnTo
        returnTo = null
        if (target && target.visible && target.enabled)
            target.forceActiveFocus()
        closed()
    }

    function confirm() {
        const done = action
        if (!act(done))
            return
        close()
        confirmed(done)
    }

    function cancel() {
        Sfx.back()
        close()
    }

    fitToScreen: true
    fitAboveHints: true                     // its buttons are never under the hint bar's shade
    panel.objectName: "powerConfirmPanel"

    Text {
        id: titleText
        objectName: "powerConfirmTitle"
        anchors.horizontalCenter: parent.horizontalCenter
        width: Math.min(implicitWidth, dialog.textMax)
        textFormat: Text.PlainText
        text: dialog.action === "custom" ? dialog.customTitle : (dialog.titles[dialog.action] ?? "")
        color: Theme.text
        font.pixelSize: Theme.typeTitle * dialog.u
        font.weight: Theme.weightDemiBold
        wrapMode: Text.Wrap
        horizontalAlignment: Text.AlignHCenter
    }

    Text {
        objectName: "powerConfirmDetail"
        anchors.horizontalCenter: parent.horizontalCenter
        visible: text.length > 0
        width: Math.min(implicitWidth, dialog.textMax)
        textFormat: Text.PlainText
        text: dialog.action === "custom" ? dialog.detail : dialog.facts
        color: Theme.textDim
        font.pixelSize: Theme.typeBody * dialog.u
        wrapMode: Text.Wrap
        horizontalAlignment: Text.AlignHCenter
    }

    Row {
        id: buttons
        anchors.horizontalCenter: parent.horizontalCenter
        spacing: Theme.spaceM * dialog.u

        DialogButton {
            id: cancelButton
            objectName: "powerCancel"
            u: dialog.u
            fixedWidth: true
            text: qsTr("Cancel")
            onActivated: dialog.cancel()
            Keys.onRightPressed: { Sfx.navigate(); confirmButton.forceActiveFocus() }
        }

        // The action pill grows with its label and stops where the card's room (minus its padding) stops; beyond that
        // the label elides on the right, the full text stays in the accessible name.
        DialogButton {
            id: confirmButton
            objectName: "powerConfirm"
            u: dialog.u
            kind: dialog.action === "suspend" || (dialog.action === "custom" && !dialog.customDestructive) ? "neutral" : "danger"
            maxWidth: Math.max(cancelButton.cancelWidth, dialog.room - 2 * dialog.paddingX - cancelButton.cancelWidth - Theme.spaceM * dialog.u)
            text: dialog.confirmName
            onActivated: dialog.confirm()
            Keys.onLeftPressed: { Sfx.navigate(); cancelButton.forceActiveFocus() }
        }
    }

    Keys.onPressed: event => {
        if (BackKey.isBackOrBackspace(event.key))
            dialog.cancel()
    }
}
