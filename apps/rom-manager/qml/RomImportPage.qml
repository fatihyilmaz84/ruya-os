pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit

// The Import tab (04 §5.6 "Import", RUY-1411, RM-3): the way into the shell's import sheet and the jobs it started.
// A column 1200 u wide from the content area's top left, in the kit's SettingsPane (it scrolls by whole rows):
//
//   drive row   while a drive is plugged in (`library.importAvailable`): "Import from USB". A calls the app's one
//               import door, `library.startImport()`; the shell's sheet opens over the frozen app, and the job
//               shows here when it starts. A refusal is the caption under the row (`importProblem`, never a toast)
//   Imports     the group label, and under it a row for each job (RomJobs.list: what runs, newest first, then the last five that
//               ended), with "Cancel this import?" and a refused cancel's caption: RomJobRows
//   no drive, no job   the state panel with its own sentence (`stateTexts`), no button: the focus rests on the tab pill
//   ListJobs failed    the frame's failed state (sentence, the status word, Try again); until ListJobs has answered
//                      the list is not known and the tab shows no empty state
//
// Focus starts on the drive row, else the first job (what runs comes first). A drive plugged in or out while the
// tab is open adds or takes away its row without moving the focus off a job; when the focused drive row goes, the
// pane moves the focus to the first job, else the page's state panel has no stop and the pill takes it.
//
// Up from the first row goes to the tab pill (`leaveRequested`: the pane takes every Up itself). A held A is taken
// before the drive row sees it, so the sheet is asked for once.
RomPage {
    id: page

    shadeOnBand: true

    required property RomSettings settings

    title: qsTr("Import")
    readyHints: {
        if (cancelDialog.shown)
            return cancelDialog.modalHints
        const row = pane.focusedRow
        if (row === driveRow)
            return [{ action: "accept", text: qsTr("Import") }]
        const job = row as RomJobRow
        return job !== null && jobRows.stoppable(job.model) ? [{ action: "accept", text: qsTr("Cancel import") }] : []
    }
    modal: cancelDialog.shown

    // Nothing to show only when no drive is plugged in and no job is listed (the list is not known before ListJobs
    // answered: the tab does not flash its empty state).
    readonly property bool hasContent: library.importAvailable || jobs.list.length > 0 || !jobs.loaded
    condition: library.problem !== "" ? library.problem : jobs.failed ? "failed" : (hasContent ? "ready" : "empty")
    stateTexts: ({
        empty: {
            sentence: qsTr("Plug in a USB drive with your game files. Every folder on it is searched, and nothing on it is run."),
            detail: "", buttonText: "", reason: "", note: "", caption: ""
        }
    })

    // The item the page takes the focus on: the drive row, else the first job (what runs comes first).
    function updateFirstStop() {
        firstStop = driveRow.visible ? driveRow : jobRows.itemAt(0)
    }

    onFirstStopChanged: focusStopChanged()
    Component.onCompleted: {
        library.importProblem = ""      // a refusal of an earlier visit is not this one's
        updateFirstStop()
    }

    SettingsPane {
        id: pane
        objectName: "importPane"
        width: Math.min(1200 * page.u, parent.width)      // token-ok: component-local, 04 §5.6 "Import"
        height: parent.height
        u: page.u
        exitSound: false            // Back at a tab root is silent (04 §5.6): nothing is left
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
            Keys.onUpPressed: page.leaveRequested()
            onActivated: page.library.startImport()
            onVisibleChanged: page.updateFirstStop()
        }

        RomCaption {
            objectName: "driveCaption"
            u: page.u
            visible: driveRow.visible && page.library.importProblem !== ""
            text: page.importCaption(page.library.importing)
        }

        GroupLabel {
            objectName: "importsLabel"
            u: page.u
            visible: page.jobs.list.length > 0
            text: qsTr("Imports")
        }

        RomJobRows {
            id: jobRows
            objectName: "jobRepeater"
            host: page
            column: pane
            settings: page.settings
            dialog: cancelDialog
            list: page.jobs.list
            onSynced: page.updateFirstStop()
        }
    }

    RomCancelDialog {
        id: cancelDialog
        objectName: "cancelDialog"
        parent: page.overlay ?? page
        anchors.fill: parent
        u: page.u
    }
}
