import QtQuick
import RuyaKit

// The ROM Manager's confirm card (04 §5.6, RUY-1411 "Cancel this import?", RUY-1842 "Delete downloaded artwork?"): a
// DialogCard with a title, a detail and two buttons, the safe one first and focused. **The safe button** closes it;
// **the confirm button** closes it and says `confirmed()`; Back is the safe answer. A page makes it the root of a
// card for one question (RomCancelDialog, and the artwork card in RomSettingsPage) and puts it on `RomPage.overlay`, the frame's layer over
// everything. It takes every key (a modal), so the tabs and the page under it do not move; a held A is taken before a
// button sees it, so the card never answers itself.
//
//   title, detail    the question and what it does; plain text (a drive's own label may be in the detail)
//   safeText         the safe button's words (Keep importing, Cancel); confirmText the other's (Cancel import, Delete)
//   primary          the confirm button is the kit's PrimaryButton (a card whose confirm is the thing to do: Add)
//   danger           the confirm button is a `danger` pill: only a confirm that destroys data (DialogButton)
//   backText         the hint bar's word for Back while it is open ("Back", or "Cancel" where the safe button says so)
//   open(from)       opens it on the safe button; the focus goes back to `from` when it closes
//   close()          closes it with nothing asked (the thing it asks about ended while it was open, or Back); says
//                    whether the focus went back to `from`
//   shown            from DialogCard: whether it is open
//   confirmed()      the confirm button was chosen (the card has closed)
//   declined()       the safe button or Back was (the card has closed)
//   modalHints       what the hint bar says while it is open
//   titleItem, detailItem, safeButton, confirmButton   the parts, for a card that names them (`objectName`)
DialogCard {
    id: dialog

    property string title
    property string detail
    property string safeText
    property string confirmText
    property bool danger: false
    property bool primary: false
    property string backText: qsTr("Back")
    property Item returnTo: null
    readonly property var modalHints: [{ action: "accept", text: qsTr("Select") }, { action: "back", text: backText }]
    readonly property alias titleItem: titleText
    readonly property alias detailItem: detailText
    readonly property alias safeButton: safe
    readonly property Item confirmButton: primary ? primaryConfirm : confirm

    signal confirmed()
    signal declined()

    function open(from) {
        returnTo = from
        shown = true
        safe.forceActiveFocus()
    }

    // Closes it and gives the focus back; nothing is asked. False when there was nowhere to give it.
    function close() {
        shown = false
        const target = returnTo
        returnTo = null
        if (!target || !target.visible || !target.enabled)
            return false
        target.forceActiveFocus()
        return true
    }

    function choose(confirm) {
        close()
        if (confirm)
            confirmed()
        else
            declined()
    }

    fitToScreen: true
    fitAboveHints: true

    Text {
        id: titleText
        width: Math.min(implicitWidth, dialog.contentMax)
        anchors.horizontalCenter: parent.horizontalCenter
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.Wrap
        textFormat: Text.PlainText
        text: dialog.title
        color: Theme.text
        font.pixelSize: Theme.typeTitle * dialog.u
        font.weight: Theme.weightDemiBold
    }

    Text {
        id: detailText
        width: Math.min(implicitWidth, dialog.textMax)
        anchors.horizontalCenter: parent.horizontalCenter
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.Wrap
        textFormat: Text.PlainText      // a drive's own label may be in it
        text: dialog.detail
        visible: text !== ""
        color: Theme.textDim
        font.pixelSize: Theme.typeBody * dialog.u
    }

    Row {
        anchors.horizontalCenter: parent.horizontalCenter
        spacing: Theme.spaceM * dialog.u

        DialogButton {
            id: safe
            u: dialog.u
            text: dialog.safeText
            onActivated: dialog.choose(false)
            Keys.onRightPressed: { Sfx.navigate(); dialog.confirmButton.forceActiveFocus() }
        }
        DialogButton {
            id: confirm
            visible: !dialog.primary
            u: dialog.u
            kind: dialog.danger ? "danger" : "neutral"
            text: dialog.confirmText
            onActivated: dialog.choose(true)
            Keys.onLeftPressed: { Sfx.navigate(); safe.forceActiveFocus() }
        }
        PrimaryButton {
            id: primaryConfirm
            visible: dialog.primary
            u: dialog.u
            width: Math.max(safe.cancelWidth, implicitWidth)
            height: safe.height
            text: dialog.confirmText
            onAccepted: dialog.choose(true)
            Keys.onLeftPressed: { Sfx.navigate(); safe.forceActiveFocus() }
        }
    }

    // Back is the safe answer, once per press (a modal takes every key after).
    Keys.onPressed: event => {
        if (BackKey.isBackOrBackspace(event.key)) {
            ControlState.once(event, () => {
                Sfx.back()
                dialog.choose(false)
            })
        }
    }
}
