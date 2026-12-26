pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit

// One job on the Import tab (04 §5.6 "Import", RUY-1411) or the Storage tab (§5.18, RUY-2298): a glass row 140 u high with the
// SettingControl's own fill, focus ring and rim (`cornerRadius` `radiusL`), drawn from one entry of RomJobRows' model:
//
//   left      the glyph (`usb` while it runs, `check_circle` filled for a job that ended ok, `warning` in
//             `warningText` for one that failed, `info` for one that was cancelled)
//   middle    the drive's label `typeBody` DemiBold ("USB drive" when the drive has none; a move's is the place the games go
//             to, "This console" too), the line `typeCaption`, and for a job that runs a `ProgressBar` (empty while an
//             import's drive is still looked at)
//   right     the percent `typeBody` DemiBold, while the job runs and its percent is known
//
// The line of a job that runs is the kit's ImportWords ("Copying · 1.2 GB of 3.2 GB · 38 MB/s · 1 min left", "Looking
// at the drive…" in the phase "scan", "Adding to your library…" in "add"), then " · another profile started it" for a
// job of another profile. A job that ended: "Done · 3.2 GB · 5 min ago" (the size of the games it added; none when it
// added nothing: what was refused or there already is no size of its own), "Cancelled · yesterday",
// or for one that failed the named problem in one sentence (`problemOf`: the service's `reason`; a word this app
// does not know reads as the stage that failed, never as the word itself).
// A move says "Moving games · ..." and ends "116 games moved · 4 stayed · 5 min ago"; a check says "Looking for games · ..." and
// ends "212 games added · 3 problems · 5 min ago". One that stopped says how much it did (`stoppedLine`).
//
// Accept emits `activated()` once per press (a key held down repeats nothing); what it means is the page's.
SettingControl {
    id: row

    // The entry of the row model: the job's record (RomJobs.ofJob).
    required property var model
    // The jobs object, for the clock the ages read against, and the settings, for what a place is called.
    required property RomJobs jobs
    required property RomSettings settings

    readonly property bool isImport: model.kind === "rom-import"
    readonly property bool running: model.state === "running"
    // An import's drive is still looked at: how much there is is not known.
    readonly property bool scanning: running && isImport && model.phase === "scan"
    readonly property bool failed: !running && model.status !== "ok" && model.status !== "cancelled"
    // What the drive is called (the dialog says it too).
    readonly property string driveName: settings.nameOf(isImport ? "" : model.location, model.title)
    readonly property string percentText: running && !scanning && model.bytesTotal > 0 ? qsTr("%1 %", "A job's progress in percent").arg(model.percent) : ""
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

    // What a move or a check that did not end well did, and why it ended (§5.18; `reason` as for an import).
    function stoppedLine() {
        const done = model.kind === "rom-move" ? qsTr("%Ln game(s) were moved.", "", model.moved) : qsTr("%Ln game(s) were added.", "", model.added)
        if (!failed)
            return [qsTr("Stopped.", "A move or a search was stopped by the player; how many games it did follows"), done].join(" ")
        switch (model.reason) {
        case "interrupted": return qsTr("The console was turned off before it was done.")
        case "drive-gone": return [qsTr("The drive was unplugged."), done].join(" ")
        case "drive-read-only": return qsTr("The drive can't be written to any more.")
        case "collection-failed": return qsTr("The game library couldn't be saved. Restart the console, then try again.")
        default: return model.kind === "rom-move" ? qsTr("The move stopped unexpectedly. Try again.") : qsTr("The search stopped unexpectedly. Try again.")
        }
    }

    function doneLine() {
        const parts = []
        if (model.kind === "rom-move") {
            parts.push(qsTr("%Ln game(s) moved", "", model.moved))
            if (model.problems > 0)
                parts.push(qsTr("%Ln stayed", "Games that a move left where they were", model.problems))
        } else {
            parts.push(model.added > 0 ? qsTr("%Ln game(s) added", "", model.added) : qsTr("No new games"))
            if (model.problems > 0)
                parts.push(qsTr("%Ln problem(s)", "What a search for games could not add", model.problems))
        }
        return parts
    }

    function runningLine() {
        const line = ImportWords.line(model.phase, model.bytesDone, model.bytesTotal, model.rate, model.eta, model.kind)
        return model.mine ? line : [line, qsTr("another profile started it")].join(" · ")
    }

    function endedLine() {
        if (!isImport && model.status !== "ok")
            return stoppedLine()
        if (failed)
            return problemOf(model.reason)
        const parts = !isImport ? doneLine() : [model.status === "ok" ? qsTr("Done") : qsTr("Cancelled")]
        if (isImport && model.status === "ok" && model.bytesAdded > 0)
            parts.push(Format.bytes(model.bytesAdded))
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

    // A press is one Accept; a key held down repeats nothing (ControlState.once).
    Keys.onReturnPressed: event => ControlState.once(event, () => row.activated())
    Keys.onEnterPressed: event => ControlState.once(event, () => row.activated())
}
