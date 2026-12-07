import QtQuick
import RuyaKit

// "Cancel this import?" (04 §5.6 "Import", RUY-1411): the Dialog card the Import tab opens on Accept over a job that
// runs. Two buttons, the safe one first and focused: **Keep importing** closes it, **Cancel import** asks the page to
// cancel the job (`confirmed(jobId)`, then it closes). Back is Keep importing. It fills `RomPage.overlay`, the
// frame's layer over everything, and takes every key (a modal), so the tabs and the page under it do not move; a held
// A is taken before a button sees it, so the card never answers itself.
//
//   open(jobId, driveName, returnTo)   opens it for the job (`driveName` is the drive's own label, "" when it has
//                                      none: the sentence then says "the drive"); the focus goes back to `returnTo`
//                                      when it closes
//   close()                            closes it with nothing asked (the job ended while it was open, or Back); says
//                                      whether the focus went back to `returnTo`
//   shown, jobId                       from DialogCard / this: whether it is open and for which job
//   confirmed(jobId)                   Cancel import was chosen
//   modalHints                         what the hint bar says while it is open
DialogCard {
    id: dialog

    property string jobId: ""
    property string driveName: ""
    property Item returnTo: null
    readonly property var modalHints: [{ action: "accept", text: qsTr("Select") }, { action: "back", text: qsTr("Back") }]
    readonly property alias keepButton: keep
    readonly property alias cancelButton: cancel

    signal confirmed(string jobId)

    function open(id, drive, from) {
        jobId = id
        driveName = drive
        returnTo = from
        shown = true
        keep.forceActiveFocus()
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
        const id = jobId
        close()
        if (confirm)
            confirmed(id)
    }

    fitToScreen: true

    Text {
        objectName: "cancelTitle"
        width: Math.min(implicitWidth, dialog.contentMax)
        anchors.horizontalCenter: parent.horizontalCenter
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.Wrap
        textFormat: Text.PlainText
        text: qsTr("Cancel this import?")
        color: Theme.text
        font.pixelSize: Theme.typeTitle * dialog.u
        font.weight: Theme.weightDemiBold
    }

    Text {
        objectName: "cancelDetail"
        width: Math.min(implicitWidth, dialog.textMax)
        anchors.horizontalCenter: parent.horizontalCenter
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.Wrap
        textFormat: Text.PlainText      // the drive's own label
        text: dialog.driveName !== "" ? qsTr("Copying from %1 stops.").arg(dialog.driveName) : qsTr("Copying from the drive stops.")
        color: Theme.textDim
        font.pixelSize: Theme.typeBody * dialog.u
    }

    // Takes a held A before a button sees it (Keys.forwardTo of the buttons).
    Item {
        id: repeatGuard
        objectName: "cancelRepeatGuard"
        Keys.onPressed: event => event.accepted = event.isAutoRepeat && (event.key === Qt.Key_Return || event.key === Qt.Key_Enter)
    }

    Row {
        anchors.horizontalCenter: parent.horizontalCenter
        spacing: Theme.spaceM * dialog.u

        DialogButton {
            id: keep
            objectName: "keepImporting"
            u: dialog.u
            text: qsTr("Keep importing")
            Keys.forwardTo: [repeatGuard]
            onActivated: dialog.choose(false)
            Keys.onRightPressed: { Sfx.navigate(); cancel.forceActiveFocus() }
        }
        DialogButton {
            id: cancel
            objectName: "cancelImport"
            u: dialog.u
            text: qsTr("Cancel import")
            Keys.forwardTo: [repeatGuard]
            onActivated: dialog.choose(true)
            Keys.onLeftPressed: { Sfx.navigate(); keep.forceActiveFocus() }
        }
    }

    // Back is the safe answer. The press is the card's first (a modal takes every key after).
    Keys.onPressed: event => {
        if (BackKey.isBackOrBackspace(event.key) && !event.isAutoRepeat) {
            Sfx.back()
            dialog.choose(false)
        }
    }
}
