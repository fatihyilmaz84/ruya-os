pragma ComponentBehavior: Bound
import QtQuick
import QtQml.Models
import RuyaKit
import "modelSync.js" as ModelSync

// The rows of a list of jobs in a page's SettingsPane, and the way to stop one (RUY-1411; a part of its own since RUY-2298: the
// Import tab has its imports in it, the Storage tab what runs and what has ended).
//
//   host       the page, and `column` its pane
//   list       the jobs to show, in order (of RomJobs' `list` or `moves`). A row for each (RomJobRow), kept by the job's id and
//              not rebuilt, so a job's progress never costs the focus; when the focused job leaves the list, the row that then
//              stands in its place takes the focus
//   A          on a job this profile can stop (`stoppable`) asks first (RomCancelDialog, the page's `dialog`); only its answer
//              asks the door (`jobs.cancel`). On any other job it does nothing, and the page's hint bar says nothing of it
//   refusal    a refused CancelJob is the caption under that job's row, and gone with the next try
//   the card   closes by itself when its job can't be stopped any more (it ended, or its games are being added), before the
//              job's row moves or goes
//
// A job another profile started offers nothing to a profile that is no admin (`settings.notAdmin`), as CancelJob would refuse it.
Repeater {
    id: rows

    required property RomPage host
    required property SettingsPane column
    required property RomSettings settings
    required property RomCancelDialog dialog
    property var list: []

    // The job whose CancelJob was refused and the word of the refusal.
    property var refusal: ({ jobId: "", status: "" })

    // The rows were brought in step with the list.
    signal synced()

    // The caption under a job whose cancel was refused: the owner rule, else the frame's "went wrong" words.
    function refusalText(kind, status) {
        if (status !== "not-allowed")
            return host.wentWrong
        return kind === "rom-import" ? qsTr("Only the profile that started this import, or an admin, can cancel it.")
                                     : qsTr("Only the profile that started this, or an admin, can stop it.")
    }

    // Whether A on the row of `job` (the entry of the row model) asks to stop it.
    function stoppable(job) {
        return host.jobs.stoppable(job) && (job.mine || !settings.notAdmin)
    }

    // The entries the list asks for, in order: a job, and under a job that runs its refusal. Every role every time (a ListModel
    // takes its roles from what it is given); a caption carries the job's record too, and the word of the refusal.
    function entries() {
        const out = []
        for (const job of list) {
            out.push(Object.assign({}, job, { entry: "job", problem: "" }))
            if (job.state === "running" && refusal.jobId === job.jobId)
                out.push(Object.assign({}, job, { entry: "caption", problem: refusal.status }))
        }
        return out
    }

    // Makes the row model say the entries the list asks for (ModelSync.patch): an entry is kept by its kind and job.
    function sync() {
        closeEnded()
        const at = column.focusedRowIndex()
        ModelSync.patch(rowModel, entries(), (have, want) => have.entry === want.entry && have.jobId === want.jobId)
        column.refocusNear(at)
        synced()
        Qt.callLater(column.reflow)
    }

    function accept(row) {
        if (!stoppable(row.model))
            return
        Sfx.select()
        dialog.openFor(row.model, row)
    }

    function closeEnded() {
        if (dialog.shown && !host.jobs.stoppable(host.jobs.find(dialog.jobId)) && !dialog.close())
            host.focusFirst()
    }

    onListChanged: sync()

    readonly property ListModel rowModel: ListModel {}
    model: rowModel

    delegate: DelegateChooser {
        role: "entry"

        DelegateChoice {
            roleValue: "job"

            RomJobRow {
                id: jobRow
                objectName: "jobRow"
                u: rows.host.u
                jobs: rows.host.jobs
                settings: rows.settings
                onActivated: rows.accept(jobRow)
                Keys.onUpPressed: event => {
                    if (rows.column.focusableRows()[0] === jobRow)
                        rows.host.leaveRequested()
                    else
                        event.accepted = false
                }
            }
        }

        DelegateChoice {
            roleValue: "caption"

            RomCaption {
                id: caption
                required property var model
                objectName: "jobCaption"
                u: rows.host.u
                text: rows.refusalText(caption.model.kind, caption.model.problem)
            }
        }
    }

    property Connections asked: Connections {
        target: rows.dialog

        // Stop was chosen: ask the door; the answer is `cancelAnswered`.
        function onCancelRequested(jobId) {
            if (!rows.list.some(j => j.jobId === jobId))
                return
            rows.refusal = ({ jobId: "", status: "" })
            rows.sync()
            rows.host.jobs.cancel(jobId)
        }
    }

    property Connections answered: Connections {
        target: rows.host.jobs

        // A refusal of CancelJob is the caption under the job (no toast); "ok" and "not-found" say nothing.
        function onCancelAnswered(jobId, status) {
            const job = rows.list.find(j => j.jobId === jobId)
            if (job === undefined || status === "ok" || status === "not-found")
                return
            // Another profile's job refused: this profile is no admin.
            if (status === "not-allowed" && !job.mine)
                rows.settings.notAdmin = true
            Sfx.error()
            rows.refusal = ({ jobId: jobId, status: status })
            rows.sync()
        }
    }
}
