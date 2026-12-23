import QtQuick
import RuyaKit

// "Cancel this import?" (04 §5.6 "Import", RUY-1411): the confirm card the Import tab opens on Accept over a job that
// runs (RomConfirmDialog has the buttons, the keys and the focus). **Keep importing** is the safe one and closes it,
// **Cancel import** asks the page to cancel the job (`cancelRequested(jobId)`, then it closes). Back is Keep importing.
// The sentence says what ruya-gamedata does (import.rs "Cancel"): while the drive is looked at nothing is added; once
// the mover runs ("Copying") the job ends as it would.
//
//   openFor(jobId, driveName, returnTo)   opens it for the job (`driveName` is the drive's own label, "" when it has
//                                      none: the sentence then says "the drive"); the focus goes back to `returnTo`
//                                      when it closes
//   jobId                              the job it asks about
//   cancelRequested(jobId)             Cancel import was chosen
RomConfirmDialog {
    id: dialog

    property string jobId: ""
    property string driveName: ""

    signal cancelRequested(string jobId)

    function openFor(id, drive, from) {
        jobId = id
        driveName = drive
        open(from)
    }

    title: qsTr("Cancel this import?")
    detail: driveName !== ""
        ? qsTr("While %1 is being looked at, cancelling adds nothing. Once copying has started, the import still finishes.").arg(driveName)
        : qsTr("While the drive is being looked at, cancelling adds nothing. Once copying has started, the import still finishes.")
    safeText: qsTr("Keep importing")
    confirmText: qsTr("Cancel import")
    titleItem.objectName: "cancelTitle"
    detailItem.objectName: "cancelDetail"
    safeButton.objectName: "keepImporting"
    confirmButton.objectName: "cancelImport"
    onConfirmed: cancelRequested(jobId)
}
