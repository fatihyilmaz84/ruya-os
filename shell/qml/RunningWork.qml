pragma Singleton
import QtQuick
import RuyaShell

// What runs now, and what a Restart, Turn off or Sleep would do to it (02 §1.4b, 04 §5.14): the one answer for every
// surface that offers them, and for the idle clock. It reads the lists the services keep current by themselves and asks
// nothing on its own; `refresh()` is for a surface that is about to offer the choices.
//
// `action`: "suspend" | "restart" | "poweroff" (PowerConfirm's); any other asks nothing.
QtObject {
    id: work

    // ---- what runs ----
    // The Session1 records of the open apps, of every profile, frozen ones too. One that is `stopping` is over
    // (ruya-session holds the shutdown for it), and Steam does not count beside the game it runs.
    readonly property var apps: {
        const open = Session.running.filter(r => r.state !== "stopping")
        return open.filter(r => !open.some(child => child.parent === r.instance))
    }
    // [{ service: "store" | "play" | "gamedata" | "update", kind }]: the jobs that run or wait for their turn (a restart
    // ends a queued one too). A paused job goes on after it, and a finished one is over.
    readonly property var jobs: [
        ...active("store", Store.queue),
        ...active("play", Play.queue),
        ...active("gamedata", GameData.jobs),
        ...active("update", Update.job.state !== undefined ? [Update.job] : [])
    ]
    // Whether the newest read of the list was answered. While one is false something may run that the list lacks.
    readonly property bool appsKnown: Session.known
    readonly property bool jobsKnown: Store.known && Play.known && GameData.known && Update.known

    // Reads the five lists once: a service that hangs but keeps its name is told by the answer that does not come.
    function refresh() {
        Session.refresh()
        Store.refreshJobs()
        Play.refreshJobs()
        GameData.refreshJobs()
        Update.refreshJob()
    }

    // ---- what it means ----
    // Whether `action` would stop or lose something, or may (a list that is not known).
    function asks(action) {
        if (action !== "suspend" && action !== "restart" && action !== "poweroff")
            return false
        // Apps sleep frozen and go on.
        return jobs.length > 0 || !jobsKnown || (action !== "suspend" && (apps.length > 0 || !appsKnown))
    }

    // The facts of the question, at most one sentence for the apps and one for the jobs. "Something may still be
    // running." stands once, for a side that is not known and has no sentence of its own; not while Session only catches
    // up with an app that just started or exited, whose answer is on its way: the words would flash.
    function sentences(action) {
        if (language === undefined || !asks(action))
            return []
        const sleep = action === "suspend"
        const app = sleep ? "" : appSentence()
        const job = jobSentence(sleep)
        const silent = (app === "" && !sleep && !appsKnown && !Session.catchingUp) || (job === "" && !jobsKnown)
        return [app, job, silent ? qsTr("Something may still be running.") : ""].filter(s => s !== "")
    }

    readonly property string language: DeviceSettings.language

    function active(service, list) {
        return list.filter(j => j.state === "running" || j.state === "queued").map(j => ({ service: service, kind: j.kind }))
    }

    function appSentence() {
        if (apps.length === 0)
            return ""
        if (apps.length > 1)
            return qsTr("%n apps are open. Unsaved progress may be lost.", "", apps.length)
        const app = apps[0]
        if (Profiles.activeProfile === "")
            return qsTr("An app is open. Unsaved progress may be lost.")
        if (app.profile !== Profiles.activeProfile)
            return qsTr("Another profile has an app open. Unsaved progress may be lost.")
        const name = PortCopy.itemHolding(app.item).title || (AppName.of(app.appId) || app.appId)
        return TextTemplate.fill(qsTr("%1 is open. Unsaved progress may be lost."), Notifications.named(name))
    }

    function jobSentence(sleep) {
        if (jobs.length === 0)
            return ""
        if (jobs.length > 1)
            return sleep ? qsTr("Several tasks are running. They wait until the console wakes.")
                         : qsTr("Several tasks are running and have to start again.")
        switch (jobs[0].service + ":" + jobs[0].kind) {
        case "store:install":
        case "store:update":
            return sleep ? qsTr("A download is running. It waits until the console wakes.")
                         : qsTr("A download is running and has to start again.")
        case "play:install":
            return sleep ? qsTr("An installation is running. It waits until the console wakes.")
                         : qsTr("An installation is running and has to start again.")
        case "gamedata:rom-import":
            return sleep ? qsTr("An import is running. It waits until the console wakes.")
                         : qsTr("An import is running and has to start again.")
        case "gamedata:rom-move":
            return sleep ? qsTr("A ROM move is running. It waits until the console wakes.")
                         : qsTr("A ROM move is running and has to start again.")
        case "gamedata:rom-check":
            return sleep ? qsTr("A ROM check is running. It waits until the console wakes.")
                         : qsTr("A ROM check is running and has to start again.")
        case "update:os":
            return sleep ? qsTr("An update is downloading. It waits until the console wakes.")
                         : qsTr("An update is downloading. It goes on later.")
        }
        return sleep ? qsTr("A task is running. It waits until the console wakes.")
                     : qsTr("A task is running and has to start again.")
    }
}
