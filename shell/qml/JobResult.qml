import QtQuick
import RuyaShell

// What a finished job of GameData1 did, in words: the result view of the import sheet (04 §5.18 "Result of a move or a
// check", 02 §1.12; RUY-2296, RUY-2331) shows it. A check's ("rom-check") and a move's ("rom-move"); an import's (RUY-2058) gets
// its here. The title and the reason of an early end are GameDriveText's, as the notification of that end has them.
//
//   open(id)           the id of a job of GameData.jobs; while that list is not known it is read first (a notification can be
//                      opened at any time). Reads JobProblems once, and the systems' names once when a problem names a folder of
//                      a game, which is an id and no name. A job that is not this profile's to see is "gone"
//   job                its record, null while it is not known
//   phase              "loading", "ok", "failed" (it can't be read now: open() again) or "gone" (no longer kept)
//   problems           JobProblems' records, at most 16; nameOf(record), reasonOf(record), detailsOf(record)
//   glyph, warns       the header's glyph, and whether it is drawn as a warning
//   title, lines       the header's title, and the lines under it: { text, warn, whole }; `whole`: never cut
//   listTitle          the label over the problems
//   rest               the line under them, "" for none: what a move that ended early says nothing of
QtObject {
    id: result

    property string jobId: ""
    property var job: null
    readonly property var drive: job === null ? { name: "", label: "" } : GameDrives.driveOf(job)
    property string phase: "loading"
    property var problems: []
    property var systems: ({})
    property double now: 0              // when it was opened, for "5 min ago"
    property real listCall: 0
    property real problemsCall: 0
    property real systemsCall: 0

    readonly property var told: phase === "gone" ? null : job      // what the header may say something of
    readonly property bool move: told !== null && GameDriveText.isMove(told)
    readonly property bool complete: told !== null && told.status === "ok"
    readonly property string glyph: Notifications.kindGlyph(told ? GameDriveText.resultKind(told) : "info")
    readonly property bool warns: glyph === "warning"
    readonly property string title: told ? GameDriveText.resultTitle(told) : qsTr("Result", "Title: what a move or a search for games did")
    readonly property var lines: {
        if (told === null)
            return []
        const small = Theme.uiScale >= 2        // little room (04 §5.6, §5.18)
        const out = []
        const where = [GameDriveText.resultPlace(told, drive)]
        if (!complete)      // with no room for the place's own line it names the drive too
            out.push({ text: (small ? where : []).concat(GameDriveText.ended(told)).join(" · "), warn: warns, whole: true })
        const bytes = move ? told.bytesMoved : told.bytesAdded
        if (bytes > 0)
            where.push(Storage.formatBytes(bytes))
        where.push(Notifications.ageText(told.finished * 1000, now))
        // The place gives way first; of a move that is done, how many stayed: the list under it says it too.
        if (!small || (move && complete))
            out.push({ text: where.join(" · "), warn: false, whole: false })
        if (move) {
            // After a stop or a failure the numbers are the least it can be: nothing is said of the games that stayed.
            if (complete && told.problems > 0 && !small)
                out.push({ text: qsTr("%n game(s) stay where they were", "", told.problems), warn: false, whole: false })
            return out
        }
        const counts = []
        if (told.problems > 0)
            counts.push(qsTr("%n problem(s)", "", told.problems))
        if (told.duplicates > 0)
            counts.push(qsTr("%n already in the library", "Games a check found that the library has already", told.duplicates))
        if (counts.length > 0)
            out.push({ text: counts.join(" · "), warn: false, whole: false })
        return out
    }
    readonly property int total: told ? told.problems + told.duplicates : 0
    readonly property bool more: complete && total > problems.length
    readonly property string listTitle: move
        ? (more ? qsTr("Not moved · showing %1 of %2", "%1 and %2 are numbers of games").arg(problems.length).arg(total) : qsTr("Not moved"))
        : more ? qsTr("Not added · showing %1 of %2", "%1 and %2 are numbers of files").arg(problems.length).arg(total) : qsTr("Not added")
    readonly property string rest: move && !complete ? qsTr("Other games may not have been moved either.") : ""

    function open(id) {
        jobId = id
        job = null
        now = Date.now()
        problems = []
        phase = "loading"
        listCall = 0
        problemsCall = 0
        look()
    }
    function look() {
        const record = GameData.job(jobId)
        if (record.id === undefined && !GameData.known) {
            listCall = GameData.refreshJobs()
        } else if (record.id === undefined || !GameDrives.mayStop(record)) {
            phase = "gone"
        } else {
            job = record
            problemsCall = GameData.jobProblems(jobId)
        }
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
        const words = wordsFor(record.code)
        return words !== "" ? words : move ? qsTr("This game couldn't be moved.") : qsTr("This game couldn't be added.")
    }
    function detailsOf(record) {
        return wordsFor(record.code) === "" ? record.code ?? "" : ""
    }
    function wordsFor(code) {
        return job !== null && GameDriveText.isMove(job) ? GameDriveText.notMoved(code, job, drive) : GameDriveText.problem(code)
    }

    property Connections answers: Connections {
        target: GameData
        function onRefreshJobsFinished(call, status) {
            if (call !== result.listCall)
                return
            result.listCall = 0
            if (status === "ok")
                result.look()       // asks again when a newer read is open
            else
                result.phase = "failed"
        }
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
