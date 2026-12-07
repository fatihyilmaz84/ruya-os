pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit

// One import job on the Import tab (04 §5.6 "Import", RUY-1411): a glass row 140 u high with the SettingControl's
// own fill, focus ring and rim (`cornerRadius` `radiusL`), drawn from one entry of the page's row model:
//
//   left      the glyph (`usb` while it runs, `check_circle` filled for a job that ended ok, `warning` in
//             `warningText` for one that failed, `info` for one that was cancelled)
//   middle    the drive's label `typeBody` DemiBold ("USB drive" when the drive has none), the line `typeCaption`, and
//             for a job that runs a `ProgressBar` (empty while the drive is still looked at)
//   right     the percent `typeBody` DemiBold, while the job runs and its percent is known
//
// The line of a job that runs: "Copying · 1.2 GB of 3.2 GB · 38 MB/s · 1 min left" (rate and time left only when
// the service knows them), "Looking at the drive…" while it scans or has copied nothing, then " · another profile
// started it" for a job of another profile. A job that ended: "Done · 3.2 GB · 5 min ago", "Cancelled · yesterday",
// or for one that failed the named problem in one sentence (`problemOf`: the service's `reason`; a word this app
// does not know reads as the stage that failed, never as the word itself).
//
// Accept emits `activated()` once per press (a key held down repeats nothing); what it means is the page's.
SettingControl {
    id: row

    // The entry of the page's row model: jobId, title, state, status, reason, phase, percent, bytesDone, bytesTotal,
    // rate, eta, started, finished, mine (RomJobs.ofJob).
    required property var model
    // The jobs object, for the clock the ages read against.
    required property RomJobs jobs

    readonly property bool running: model.state === "running"
    // The drive is still looked at: the scan, or nothing copied yet (the service says 0 until it knows).
    readonly property bool scanning: running && (model.phase === "scan" || model.percent <= 0)
    readonly property bool failed: !running && model.status !== "ok" && model.status !== "cancelled"
    // What the drive is called (the dialog says it too).
    readonly property string driveName: model.title !== "" ? model.title : qsTr("USB drive")
    readonly property string percentText: running && !scanning ? qsTr("%1 %", "A job's progress in percent").arg(model.percent) : ""
    readonly property string line: running ? runningLine() : endedLine()
    readonly property string glyph: running ? "usb" : failed ? "warning" : model.status === "ok" ? "check_circle" : "info"

    signal activated()

    // The words of a failed job (04 §5.6 "Import": named problems, from `reason`).
    function problemOf(reason) {
        switch (reason) {
        case "interrupted": return qsTr("The import was interrupted. Start it again.")
        case "no-space": return qsTr("There is not enough space on this console.")
        case "bad-archive": return qsTr("A zip or 7z file on the drive is damaged.")
        case "drive-unreadable": return qsTr("The drive could not be read. Check it and try again.")
        case "helper-failed":
        case "collection-failed": return qsTr("The game library had a problem. Try again.")
        default: return qsTr("Some files could not be copied. Try again.")      // stage-failed, and any word not known here
        }
    }

    // How long a job has left, in the largest unit that keeps it a small number.
    function leftText(seconds) {
        if (seconds < 60)
            return qsTr("%n s left", "Time left of a job, seconds", seconds)
        if (seconds < 3600)
            return qsTr("%n min left", "Time left of a job, minutes", Math.ceil(seconds / 60))
        return qsTr("%n h left", "Time left of a job, hours", Math.ceil(seconds / 3600))
    }

    function runningLine() {
        const parts = []
        if (scanning) {
            parts.push(qsTr("Looking at the drive…"))
        } else {
            parts.push(qsTr("Copying"))
            if (model.bytesTotal > 0)
                parts.push(qsTr("%1 of %2", "Copy progress: the size copied, then the size of everything").arg(Format.bytes(model.bytesDone)).arg(Format.bytes(model.bytesTotal)))
            if (model.rate > 0)
                parts.push(qsTr("%1/s", "A copy rate: a size per second").arg(Format.bytes(model.rate)))
            if (model.eta > 0)
                parts.push(leftText(model.eta))
        }
        if (!model.mine)
            parts.push(qsTr("another profile started it"))
        return parts.join(" · ")
    }

    function endedLine() {
        if (failed)
            return problemOf(model.reason)
        const parts = [model.status === "ok" ? qsTr("Done") : qsTr("Cancelled")]
        const size = model.bytesTotal > 0 ? model.bytesTotal : model.bytesDone
        if (model.status === "ok" && size > 0)
            parts.push(Format.bytes(size))
        if (model.finished > 0)
            parts.push(jobs.ago(model.finished, jobs.now))
        return parts.join(" · ")
    }

    height: 140 * u // token-ok: component-local, 04 §5.6 "Import"
    cornerRadius: Theme.radiusL * u
    labelVisible: false
    label: driveName
    detail: line
    accessibleValue: percentText

    Icon {
        id: glyphIcon
        objectName: "jobGlyph"
        anchors { left: parent.left; leftMargin: Theme.spaceL * row.u; verticalCenter: parent.verticalCenter }
        u: row.u
        name: row.glyph
        filled: row.glyph === "check_circle"
        color: row.failed ? Theme.warningText : Theme.text
    }

    // The room the percent takes at the right end: the widest it reads ("100 %") and the gap before it.
    TextMetrics {
        id: widest
        font: percent.font
        text: qsTr("%1 %", "A job's progress in percent").arg(100)
    }

    Column {
        id: texts
        anchors {
            left: glyphIcon.right
            leftMargin: Theme.spaceS * row.u
            right: parent.right
            rightMargin: Theme.spaceL * row.u + widest.advanceWidth + Theme.spaceS * row.u
            verticalCenter: parent.verticalCenter
        }
        spacing: Theme.spaceXxs * row.u

        Text {
            objectName: "jobTitle"
            width: parent.width
            elide: Text.ElideRight
            textFormat: Text.PlainText      // a drive's own label: never markup
            text: row.driveName
            color: Theme.text
            font.pixelSize: Theme.typeBody * row.u
            font.weight: Theme.weightDemiBold
        }
        Text {
            objectName: "jobLine"
            width: parent.width
            elide: Text.ElideRight
            textFormat: Text.PlainText
            text: row.line
            color: Theme.text
            font.pixelSize: Theme.typeCaption * row.u
        }
        Item {
            width: parent.width
            height: row.running ? Theme.spaceXs * row.u + bar.height : 0
            visible: row.running

            ProgressBar {
                id: bar
                objectName: "jobBar"
                anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
                u: row.u
                value: row.scanning ? 0 : row.model.percent / 100
            }
        }
    }

    Text {
        id: percent
        objectName: "jobPercent"
        anchors { right: parent.right; rightMargin: Theme.spaceL * row.u; verticalCenter: parent.verticalCenter }
        visible: row.percentText !== ""
        text: row.percentText
        color: Theme.text
        font.pixelSize: Theme.typeBody * row.u
        font.weight: Theme.weightDemiBold
    }

    // A press is one Accept; a key held down repeats nothing (shell/CLAUDE.md "A held key repeats").
    Keys.onReturnPressed: event => {
        event.accepted = true
        if (!event.isAutoRepeat)
            row.activated()
    }
    Keys.onEnterPressed: event => {
        event.accepted = true
        if (!event.isAutoRepeat)
            row.activated()
    }
}
