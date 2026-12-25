import QtQuick
import RuyaShell

// What a finished job of GameData1 did, in words: the result view of the import sheet (04 §5.18 "Result of a move or a
// check", 02 §1.12; RUY-2296) shows it. Today a check's ("rom-check"); an import's (RUY-2058) and a move's get theirs here.
//
//   open(job, drive)   a Job record (GameData.jobs) and the drive's name; reads JobProblems once, and the systems' names
//                      once when a problem names a folder of a game, which is an id and no name
//   phase              "loading", "ok", "failed" (the files can't be listed now: open() again) or "gone" (no longer kept)
//   problems           JobProblems' records, at most 16; nameOf(record), reasonOf(record), detailsOf(record)
//   glyph, warns       the header's glyph, and whether it is drawn as a warning
//   title, lines       the header's title, and the lines under it: { text, warn }
//   listTitle          the label over the problems
QtObject {
    id: result

    property var job: null
    property string drive: ""
    property string phase: "loading"
    property var problems: []
    property var systems: ({})
    property double now: 0              // when it was opened, for "5 min ago"
    property real problemsCall: 0
    property real systemsCall: 0

    readonly property bool complete: job !== null && job.status === "ok"
    readonly property string glyph: complete ? (job.added > 0 ? "check_circle" : "info") : job !== null && job.status === "cancelled" ? "info" : "warning"
    readonly property bool warns: glyph === "warning"
    readonly property string title: job === null ? "" : !complete ? qsTr("The search did not finish")
        : job.added > 0 ? qsTr("%n game(s) added", "", job.added) : qsTr("No games added")
    readonly property var lines: {
        if (job === null)
            return []
        const out = []
        if (!complete)
            out.push({ text: GameDriveText.ended(job), warn: warns })
        const where = [drive]
        if (job.bytesAdded > 0)
            where.push(Storage.formatBytes(job.bytesAdded))
        where.push(Notifications.ageText(job.finished * 1000, now))
        // Little room (04 §5.6): the drive's line gives way first.
        if (Theme.uiScale < 2)
            out.push({ text: where.join(" · "), warn: false })
        const counts = []
        if (job.problems > 0)
            counts.push(qsTr("%n problem(s)", "", job.problems))
        if (job.duplicates > 0)
            counts.push(qsTr("%n already in the library", "Games a check found that the library has already", job.duplicates))
        if (counts.length > 0)
            out.push({ text: counts.join(" · "), warn: false })
        return out
    }
    readonly property int total: job === null ? 0 : job.problems + job.duplicates
    readonly property string listTitle: total > problems.length
        ? qsTr("Not added · showing %1 of %2", "%1 and %2 are numbers of files").arg(problems.length).arg(total) : qsTr("Not added")

    function open(record, name) {
        job = record
        drive = name
        now = Date.now()
        problems = []
        phase = "loading"
        problemsCall = GameData.jobProblems(record.id)
    }

    // A problem's `file` is a path from the drive's root, "RuyaOS/ROMs/<system>/<entry id>" and maybe a file in it. A game's
    // folder is an id (a "." before it: a change that was cut short), which says nothing to a player: its system does.
    readonly property var idName: /^\.?[0-9a-f]{32}$/
    function parts(record) {
        return (record.file ?? "").split("/").filter(p => p !== "")
    }
    function lastName(record) {
        return parts(record).pop() ?? ""
    }
    function nameOf(record) {
        const path = parts(record)
        const last = lastName(record)
        if (last === "")
            return qsTr("The drive")
        if (idName.test(last)) {
            const system = systems[path[path.length - 2]]
            return system === undefined ? qsTr("A game", "A folder whose system is not known") : qsTr("A %1 game", "%1 is a system, such as PlayStation").arg(system)
        }
        // Two files of one name are told apart by where they are.
        return problems.filter(p => lastName(p) === last).length > 1 ? path.join("/") : last
    }
    function reasonOf(record) {
        const words = GameDriveText.problem(record.code)
        return words !== "" ? words : qsTr("This game couldn't be added.")
    }
    function detailsOf(record) {
        return GameDriveText.problem(record.code) === "" ? record.code ?? "" : ""
    }

    property Connections answers: Connections {
        target: GameData
        function onJobProblemsFinished(call, status, problems) {
            if (call !== result.problemsCall)
                return
            result.problemsCall = 0
            result.problems = problems
            result.phase = status === "ok" ? "ok" : status === "not-found" ? "gone" : "failed"
            if (problems.some(p => result.idName.test(result.lastName(p))) && Object.keys(result.systems).length === 0)
                result.systemsCall = GameData.systemCounts()
        }
        function onSystemCountsFinished(call, status, systems) {
            if (call !== result.systemsCall)
                return
            result.systemsCall = 0
            const names = {}
            for (const s of systems)
                names[s.id] = s.name
            result.systems = names
        }
    }
}
