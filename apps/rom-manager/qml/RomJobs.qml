import QtQuick
import RuyaPlatform

// What the app knows of the collection's import jobs (RUY-1411, RM-3), one object beside RomLibrary that every page
// of the frame can read: ListJobs at start, then each JobChanged merged by id, so a job the first run's button
// started shows on the Import tab the moment the shell's sheet has started it. The Import tab reads `list` and
// asks `cancel()`; it never calls ListJobs or CancelJob itself.
//
// `list` is what the tab shows, in its order: the import jobs that run (queued, running, paused: they are one to
// the player), newest first, then the last `keptFinished` finished ones, newest first. The door also reports the
// collection's move jobs (kind "rom-move"): they are in no list of this tab. A record is the door's
// ManageJob in the names of QML, with the figures as numbers and `percent` worked out when the service does not
// know it (GameData1 sends 0 until a job ends; the bytes say how far it is).
//
// Every reply is matched to the call that asked for it (RomLibrary's rule): a ListJobs reply to an older call than
// the newest is dropped. A CancelJob reply is one per call: its job's id is kept with the call number, and the
// answer goes out as `cancelAnswered(jobId, status)` for the page to word (a refusal is the page's caption); the
// one status the object acts on itself is "not-found": the job is gone, so the list is read again.
QtObject {
    id: jobs

    // The finished jobs the list keeps (04 §5.6 "Import").
    readonly property int keptFinished: 5

    // False until the first ListJobs answered: the tab says nothing before that (no empty state for a list that is
    // not known yet). Any answer ends it; a refusal leaves the list empty and `failed` true.
    property bool loaded: false
    // The status word of the last ListJobs, as the service sent it (the details line of the failed state).
    property string status: ""
    readonly property bool failed: loaded && status !== "ok"
    // The jobs, running first, then the finished ones; see above.
    property var list: []
    // The clock the finished jobs' ages are read against (seconds since the epoch), ticked once a minute.
    property real now: Date.now() / 1000

    // The CancelJob call `call` answered `status` for the job `jobId`.
    signal cancelAnswered(string jobId, string status)

    property int listCall: 0
    // CancelJob calls without their reply yet: call number -> job id.
    property var cancelling: ({})

    // A ListJobs is on its way (the newest call has no answer yet); cleared last by the answer (RomLibrary.reloading).
    property bool refreshing: false

    function refresh() {
        refreshing = true
        listCall = RomsManage.listJobs()
    }

    // Asks the door to cancel the job (the owner rule is the door's: a refusal is `cancelAnswered`).
    function cancel(jobId) {
        const call = RomsManage.cancelJob(jobId)
        const pending = cancelling
        pending[call] = jobId
        cancelling = pending
    }

    // The job of that id, or null.
    function find(jobId) {
        return list.find(j => j.jobId === jobId) ?? null
    }

    // Whether CancelJob stops this job (null: no such job): it runs and the drive is still read. Once the files are
    // copied in (phase "copy") the call answers "ok" and changes nothing (Platform1.xml CancelJob).
    function stoppable(job) {
        return job !== null && job.state === "running" && job.phase === "scan"
    }

    // One ManageJob as the list keeps it. `state` is "running" for every state that has not ended: the player has
    // no use for the difference between queued, running and paused.
    function ofJob(record) {
        const done = Number(record.bytes_done ?? 0)
        const total = Number(record.bytes_total ?? 0)
        let percent = Number(record.percent ?? 0)
        if (percent <= 0 && total > 0)
            percent = Math.min(99, Math.floor(done * 100 / total))       // 100 is the service's word for ended ok
        return {
            jobId: String(record.id),
            kind: String(record.kind ?? ""),
            title: String(record.title ?? ""),
            state: record.state === "finished" ? "finished" : "running",
            status: String(record.status ?? ""),
            reason: String(record.reason ?? ""),
            phase: String(record.phase ?? ""),
            percent: percent,
            bytesDone: done,
            bytesTotal: total,
            rate: Number(record.rate_bps ?? 0),
            eta: Number(record.eta_s ?? 0),
            started: Number(record.started ?? 0),
            finished: Number(record.finished ?? 0),
            mine: record.mine === true
        }
    }

    // The order of the list: the imports that run, newest first, then the last finished ones, newest first. A job of
    // another kind (a move) is not an import: it has no place here.
    function order(all) {
        const records = all.filter(j => j.kind === "rom-import")
        const running = records.filter(j => j.state === "running").sort((a, b) => b.started - a.started)
        const ended = records.filter(j => j.state === "finished")
            .sort((a, b) => b.finished - a.finished || b.started - a.started)
            .slice(0, keptFinished)
        return running.concat(ended)
    }

    // The job `record` (a ManageJob) is new, or the list's copy of it is replaced.
    function merge(record) {
        const job = ofJob(record)
        list = order(list.filter(j => j.jobId !== job.jobId).concat([job]))
    }

    // A text for how long ago `seconds` was, read against `at` (seconds since the epoch): "just now", "5 min ago",
    // "2 h ago", "yesterday" (the day before, by the calendar of this console), "3 days ago". The clock is a
    // parameter so a test sets it.
    function ago(seconds, at) {
        const diff = Math.max(0, at - seconds)
        if (diff < 60)
            return qsTr("just now")
        if (diff < 3600)
            return qsTr("%n min ago", "How long ago a job ended, minutes", Math.floor(diff / 60))
        const then = new Date(seconds * 1000)
        const today = new Date(at * 1000)
        const midnight = new Date(today.getFullYear(), today.getMonth(), today.getDate()).getTime() / 1000
        if (seconds >= midnight)
            return qsTr("%n h ago", "How long ago a job ended, hours", Math.floor(diff / 3600))
        if (seconds >= midnight - 86400)
            return qsTr("yesterday")
        const days = Math.max(2, Math.round((midnight - new Date(then.getFullYear(), then.getMonth(), then.getDate()).getTime() / 1000) / 86400))
        return qsTr("%n days ago", "How long ago a job ended, days", days)
    }

    property Connections door: Connections {
        target: RomsManage

        function onListJobsFinished(call, status, records) {
            if (call !== jobs.listCall)
                return
            jobs.list = status === "ok" ? jobs.order(records.map(jobs.ofJob)) : []
            jobs.status = status
            jobs.loaded = true
            jobs.refreshing = false
        }

        function onJobChanged(record) {
            jobs.merge(record)
        }

        // The shell's sheet started the import: the job is on ListJobs and JobChanged already, unless this answer
        // is the first word of it.
        function onManageResponse(request, status, job) {
            if (job !== "" && jobs.find(job) === null)
                jobs.refresh()
        }

        function onCancelJobFinished(call, status) {
            const jobId = jobs.cancelling[call]
            if (jobId === undefined)
                return
            const pending = jobs.cancelling
            delete pending[call]
            jobs.cancelling = pending
            if (status === "not-found")
                jobs.refresh()
            jobs.cancelAnswered(jobId, status)
        }
    }

    property Timer clock: Timer {
        interval: 60000     // token-ok: not a visual duration: how often "5 min ago" is read again
        repeat: true
        running: true
        onTriggered: jobs.now = Date.now() / 1000
    }

    Component.onCompleted: refresh()
}
