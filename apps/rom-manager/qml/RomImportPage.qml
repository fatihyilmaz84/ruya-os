pragma ComponentBehavior: Bound
import QtQuick
import QtQml.Models
import RuyaKit

// The Import tab (04 §5.6 "Import", RUY-1411, RM-3): the way into the shell's import sheet and the jobs it started.
// A column 1200 u wide from the content area's top left, in the kit's SettingsPane (it scrolls by whole rows):
//
//   drive row   while a drive is plugged in (`library.importAvailable`): "Import from USB". A calls the app's one
//               import door, `library.startImport()`; the shell's sheet opens over the frozen app, and the job
//               shows here when it starts. A refusal is the caption under the row (`importProblem`, never a toast)
//   Imports     the group label, and under it a row for each job (RomJobs.list: what runs, newest first, then the
//               last five that ended): RomJobRow. A on a job that runs opens "Cancel this import?" (RomCancelDialog);
//               only Cancel import asks the door (`jobs.cancel`). A on a job that ended does nothing, and the hint
//               bar says nothing of it. A refused CancelJob is the caption under that job's row
//   no drive, no job   the state panel with its own sentence (`stateTexts`), no button: the focus rests on the tab pill
//
// Focus starts on the drive row, else the first job (what runs comes first). A drive plugged in or out while the
// tab is open adds or takes away its row without moving the focus off a job; when the focused drive row goes, the
// pane moves the focus to the first job, else the page's state panel has no stop and the pill takes it. The job rows
// are one entry of `rowModel` each, kept in step with the list by key (not rebuilt), so a job's progress never costs
// the focus; the caption of a refused cancel is an entry of its own under its job, chosen by a DelegateChooser.
//
// Up from the first row goes to the tab pill (`leaveRequested`: the pane takes every Up itself). A held A is taken
// before the drive row sees it, so the sheet is asked for once.
RomPage {
    id: page

    title: qsTr("Import")
    readyHints: {
        if (cancelDialog.shown)
            return cancelDialog.modalHints
        const row = pane.focusedRow
        if (row === driveRow)
            return [{ action: "accept", text: qsTr("Import") }]
        const job = row as RomJobRow
        return job !== null && job.running ? [{ action: "accept", text: qsTr("Cancel import") }] : []
    }
    modal: cancelDialog.shown

    // Nothing to show only when no drive is plugged in and no job is listed (the list is not known before ListJobs
    // answered: the tab does not flash its empty state).
    readonly property bool hasContent: library.importAvailable || rowModel.count > 0 || !jobs.loaded
    condition: library.problem !== "" ? library.problem : (hasContent ? "ready" : "empty")
    stateTexts: ({
        empty: {
            sentence: qsTr("Plug in a USB drive with your game files. Every folder on it is searched, and nothing on it is run."),
            detail: "", buttonText: "", reason: "", note: "", caption: ""
        }
    })

    // The job whose CancelJob was refused and the word of the refusal: its caption stands under its row.
    property var refusal: ({ jobId: "", status: "" })

    // The caption under a job whose cancel was refused: the owner rule, else the frame's "went wrong" words.
    function refusalText(status) {
        return status === "not-allowed" ? qsTr("Only the profile that started this import, or an admin, can cancel it.") : wentWrong
    }

    // One entry of the row model: every role every time (a ListModel takes its roles from what it is given); a
    // caption carries the job's record too, and the word of the refusal.
    function entry(kind, job, problem) {
        return Object.assign({ kind: kind, problem: problem }, job)
    }

    // The entries the list asks for, in order: a job, and under a job that runs its refusal.
    function entries() {
        const out = []
        for (const job of jobs.list) {
            out.push(entry("job", job, ""))
            if (job.state === "running" && refusal.jobId === job.jobId)
                out.push(entry("caption", job, refusal.status))
        }
        return out
    }

    // Makes the row model say `wanted`: entries that are there move to their place and are updated, new ones are
    // inserted, the rest go. An entry is kept by its kind and job, so a delegate (and its focus) outlives an update.
    function sync() {
        const wanted = entries()
        for (let i = 0; i < wanted.length; ++i) {
            const want = wanted[i]
            let at = -1
            for (let k = i; k < rowModel.count; ++k) {
                const have = rowModel.get(k)
                if (have.kind === want.kind && have.jobId === want.jobId) {
                    at = k
                    break
                }
            }
            if (at < 0) {
                rowModel.insert(i, want)
            } else {
                if (at !== i)
                    rowModel.move(at, i, 1)
                // Only what changed: a role the chooser reads (`kind`) written again would make a new delegate.
                const have = rowModel.get(i)
                for (const role of Object.keys(want)) {
                    if (have[role] !== want[role])
                        rowModel.setProperty(i, role, want[role])
                }
            }
        }
        while (rowModel.count > wanted.length)
            rowModel.remove(rowModel.count - 1)
        updateFirstStop()
        Qt.callLater(pane.reflow)
    }

    // The item the page takes the focus on: the drive row, else the first job (what runs comes first).
    function updateFirstStop() {
        firstStop = driveRow.visible ? driveRow : repeater.itemAt(0)
    }

    // Accept on a job: one that runs asks first, one that ended does nothing.
    function accept(row) {
        if (!row.running)
            return
        Sfx.select()
        cancelDialog.open(row.model.jobId, row.driveName, row)
    }

    // Cancel import was chosen: ask the door; the answer is `cancelAnswered`.
    function cancelJob(jobId) {
        refusal = ({ jobId: "", status: "" })
        sync()
        jobs.cancel(jobId)
    }

    // The job of the dialog ended (or went) while it was open: close it, nothing is asked, and the focus lands on the
    // job's row.
    function closeEnded() {
        if (!cancelDialog.shown || jobs.isRunning(cancelDialog.jobId))
            return
        if (!cancelDialog.close())
            focusFirst()
    }

    // A held A repeats: the drive row takes the first press only.
    function isHeldAccept(event) {
        return event.isAutoRepeat && (event.key === Qt.Key_Return || event.key === Qt.Key_Enter)
    }

    onFirstStopChanged: focusStopChanged()
    Component.onCompleted: sync()

    Connections {
        target: page.jobs

        function onListChanged() {
            page.sync()
            page.closeEnded()
        }

        // A refusal of CancelJob is the caption under the job (no toast); "ok" and "not-found" say nothing.
        function onCancelAnswered(jobId, status) {
            if (status === "ok" || status === "not-found")
                return
            Sfx.error()
            page.refusal = ({ jobId: jobId, status: status })
            page.sync()
        }
    }

    ListModel { id: rowModel }

    // Takes a held A before the drive row sees it (Keys.forwardTo of the row).
    Item {
        id: repeatGuard
        objectName: "repeatGuard"
        Keys.onPressed: event => event.accepted = page.isHeldAccept(event)
    }

    SettingsPane {
        id: pane
        objectName: "importPane"
        width: Math.min(1200 * page.u, parent.width)      // token-ok: component-local, 04 §5.6 "Import"
        height: parent.height
        u: page.u
        onExitRequested: {}         // Back at a tab root does nothing (the frame's rule)

        SettingRow {
            id: driveRow
            objectName: "driveRow"
            kind: "page"
            u: page.u
            visible: page.library.importAvailable
            iconName: "usb"
            label: qsTr("Import from USB")
            detail: qsTr("A drive is plugged in. You choose what to copy.")
            Keys.forwardTo: [repeatGuard]
            Keys.onUpPressed: page.leaveRequested()
            onActivated: page.library.startImport()
            onVisibleChanged: page.updateFirstStop()
        }

        Text {
            objectName: "driveCaption"
            width: parent.width
            height: 36 * page.u       // token-ok: component-local, 04 §5.6 "Import"
            leftPadding: Theme.spaceL * page.u
            rightPadding: Theme.spaceL * page.u
            visible: page.library.importProblem !== ""
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
            textFormat: Text.PlainText
            color: Theme.errorText
            font.pixelSize: Theme.typeCaption * page.u
            text: page.importCaption(page.library.importProblem)
        }

        Text {
            objectName: "importsLabel"
            width: parent.width
            height: 36 * page.u       // token-ok: component-local, 04 §5.6 "Import"
            leftPadding: Theme.spaceL * page.u
            visible: rowModel.count > 0
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
            textFormat: Text.PlainText
            color: Theme.text
            font.pixelSize: Theme.typeCaption * page.u
            font.weight: Theme.weightDemiBold
            text: qsTr("Imports")
        }

        Repeater {
            id: repeater
            objectName: "jobRepeater"
            model: rowModel
            delegate: DelegateChooser {
                role: "kind"

                DelegateChoice {
                    roleValue: "job"

                    RomJobRow {
                        id: jobRow
                        objectName: "jobRow"
                        u: page.u
                        jobs: page.jobs
                        onActivated: page.accept(jobRow)
                        Keys.onUpPressed: event => {
                            if (page.firstStop === jobRow)
                                page.leaveRequested()
                            else
                                event.accepted = false
                        }
                    }
                }

                DelegateChoice {
                    roleValue: "caption"

                    Text {
                        id: caption
                        required property var model
                        objectName: "jobCaption"
                        width: parent.width
                        height: 36 * page.u       // token-ok: component-local, 04 §5.6 "Import"
                        leftPadding: Theme.spaceL * page.u
                        rightPadding: Theme.spaceL * page.u
                        verticalAlignment: Text.AlignVCenter
                        elide: Text.ElideRight
                        textFormat: Text.PlainText
                        color: Theme.errorText
                        font.pixelSize: Theme.typeCaption * page.u
                        text: page.refusalText(caption.model.problem)
                    }
                }
            }
        }
    }

    RomCancelDialog {
        id: cancelDialog
        objectName: "cancelDialog"
        parent: page.overlay ?? page
        anchors.fill: parent
        u: page.u
        onConfirmed: jobId => page.cancelJob(jobId)
    }
}
