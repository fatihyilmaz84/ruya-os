import QtQuick

// The question before a job is stopped (04 §5.6 "Import", RUY-1411, and §5.18, RUY-2298): the confirm card RomJobRows opens on
// Accept over a job that can still be stopped (RomConfirmDialog has the buttons, the keys and the focus). The safe button closes
// it, the other asks for the job to be stopped (`cancelRequested(jobId)`, then it closes). Back is the safe answer. The words are
// the kind's: "Cancel this import?", "Stop moving games?" or "Stop looking for games?".
// The card is open only while the job can be stopped (RomJobs.stoppable; RomJobRows closes it when it can't be any more), so its
// one sentence says what ruya-gamedata does then: an import adds nothing, a move and a check keep what they did.
//
//   openFor(job, returnTo)    opens it for the job (RomJobs' record: a drive without a label is "the drive"); the focus goes
//                             back to `returnTo` when it closes
//   jobId                     the job it asks about
//   cancelRequested(jobId)    the job is to be stopped
RomConfirmDialog {
    id: dialog

    property string jobId: ""
    property string kind: ""
    property string driveName: ""
    property bool toConsole: false

    signal cancelRequested(string jobId)

    function openFor(job, from) {
        jobId = job.jobId
        kind = job.kind
        driveName = job.title
        toConsole = job.location === "internal"
        open(from)
    }

    readonly property var words: {
        switch (kind) {
        case "rom-move": return {
            title: qsTr("Stop moving games?"),
            detail: toConsole ? qsTr("Games that have arrived stay on this console. The others stay where they are.")
                : driveName !== "" ? qsTr("Games that have arrived stay on %1. The others stay where they are.").arg(driveName)
                : qsTr("Games that have arrived stay on the drive. The others stay where they are."),
            keep: qsTr("Keep moving"), stop: qsTr("Stop moving")
        }
        case "rom-check": return {
            title: qsTr("Stop looking for games?"),
            detail: qsTr("Games that were found stay in the library."),
            keep: qsTr("Keep looking"), stop: qsTr("Stop looking")
        }
        default: return {
            title: qsTr("Cancel this import?"),
            detail: driveName !== "" ? qsTr("If you cancel now, no game from %1 is added.").arg(driveName)
                : qsTr("If you cancel now, no game from the drive is added."),
            keep: qsTr("Keep importing"), stop: qsTr("Cancel import")
        }
        }
    }

    title: words.title
    detail: words.detail
    safeText: words.keep
    confirmText: words.stop
    titleItem.objectName: "cancelTitle"
    detailItem.objectName: "cancelDetail"
    safeButton.objectName: "keepImporting"
    confirmButton.objectName: "cancelImport"
    onConfirmed: cancelRequested(jobId)
}
