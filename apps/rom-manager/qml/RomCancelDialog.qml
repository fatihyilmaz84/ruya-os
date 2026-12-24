import QtQuick
import RuyaKit

// "Cancel this import?" (04 §5.6 "Import", RUY-1411): the confirm card the Import tab opens on Accept over a job that
// can still be stopped (RomConfirmDialog has the buttons, the keys and the focus). **Keep importing** is the safe one and closes it,
// **Cancel import** asks the page to cancel the job (`cancelRequested(jobId)`, then it closes). Back is Keep importing.
// The card is open only while the import can be stopped (RomJobs.stoppable; the page closes it when the games are being
// added), so its one sentence says what ruya-gamedata does then (import.rs "Cancel"): nothing is added.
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
        ? qsTr("If you cancel now, no game from %1 is added.").arg(driveName)
        : qsTr("If you cancel now, no game from the drive is added.")
    safeText: qsTr("Keep importing")
    confirmText: qsTr("Cancel import")
    titleItem.objectName: "cancelTitle"
    detailItem.objectName: "cancelDetail"
    safeButton.objectName: "keepImporting"
    confirmButton.objectName: "cancelImport"
    onConfirmed: cancelRequested(jobId)
}
