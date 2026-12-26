pragma Singleton
import QtQuick
import RuyaShell

// A drive goes away and comes back (02 §1.12 "Eject" and "Pull", 04 §5.18, RUY-2297). Whatever screen is open, one place decides
// what the player is told: a card or a toast, never both. GameDrives knows which drive holds which games.
//
//   eject(volume)        the player wants the drive out. One without games for this console goes at once. Else the apps that have a
//                        game of it open are looked up, and the running move or check: a card asks, and Eject is sent only
//                        when what was in the way has ended and a second look finds nothing else
//   leaving(volume)      an eject was asked for and nothing has to be answered: its row is a fact
//   question             the card that is to be up, the oldest first, or null: { id, about }, `about` is GameDriveText.leaveWords'
//                        map (`app` still the app's id). DriveLeaveCard shows it and calls answer(id, go)
//   closeAsked(instances)  the player closes these apps on a card (the Shell does, with its closing screen)
//   gaveUp(instance)     closing one was given up, as it did not stop: nothing is ejected later, unasked
//   waitChosen(instance)  the same, by the player (Wait at Home), who is told
//   arrived(drive, label, volumeCount)   Storage.driveAdded, for the one toast about it
//
// Eject is asked for one drive, all its volumes included, as it powers the drive off. What was asked ends when the drive goes, when
// another profile is there, and when the game or the job of its card ends by itself: nothing is ejected unasked.
//
// A pull is Storage's volumeGone without an eject (GameDrives.pulled). This profile's app with a game of the drive open: the card,
// also when that app is behind Home. Anything else, another profile's game and an app that is closing included: the toast.
//
// Cost: an eject of a drive with games is one HeldOpen, and one ManageList for each location on it when something is open; a pull is the
// same and one ListLocations.
QtObject {
    id: self

    // { id, volume, volumes, name, locations, step, about, instances, job }. `step`: "look", "ask" (its card), "close" or "stop"
    // (waits for the end of `instances` or of `job`), "sent".
    property var ejects: []
    property var pulls: []              // { id, drive, name, locations, open, about, instances }: `open` is what openOn() found, undefined before
    property var arrivals: []           // { drive, label, count }: drives with games whose location is not there yet
    property var lookups: []            // { locations, held, calls, games, done }
    property int made: 0
    property var driveOf: ({})          // volume id -> its drive's, of the last list

    signal closeAsked(var instances)

    readonly property var question: pulls.concat(ejects).filter(q => q.about !== null).sort((a, b) => a.id - b.id)[0] ?? null

    function newId() {
        made += 1
        return made
    }
    function put(list, item, change) {
        return list.map(i => i.id === item.id ? Object.assign({}, i, change) : i)
    }
    function without(list, item) {
        return list.filter(i => i.id !== item.id)
    }
    function runs(instance) {
        return Session.running.some(r => r.instance === instance)
    }

    // ---- which games of these locations are open: done({ held, games }), or done(null) when it can't be read ----
    function openOn(locations, done) {
        lookups = lookups.concat([{ id: newId(), locations: locations, held: null, calls: [], games: [], done: done }])
        Platform.readHeldOpen()
    }
    function heldRead(status, held) {
        const waiting = lookups.filter(l => l.held === null)
        for (const l of waiting) {
            // An app that has ended may still be listed for a moment.
            const running = held.filter(h => runs(h.instance))
            const ids = Array.from(new Set([].concat(...running.map(h => h.ids))))
            const calls = []
            for (const location of l.locations) {
                for (let at = 0; at < ids.length; at += 500)        // as many as one ManageList takes
                    calls.push(GameData.listManagedEntries({ ids: ids.slice(at, at + 500), location: location }, 0, 500))
            }
            lookups = put(lookups, l, { held: running, calls: calls })
            if (status !== "ok" || calls.length === 0)
                lookedUp(l, status === "ok")
        }
    }
    function entriesRead(call, status, entries) {
        const asked = lookups.find(l => l.calls.includes(call))
        if (!asked)
            return
        const calls = asked.calls.filter(c => c !== call)
        lookups = put(lookups, asked, { calls: calls, games: asked.games.concat(entries) })
        if (status !== "ok" || calls.length === 0)
            lookedUp(asked, status === "ok")
    }
    function lookedUp(asked, known) {
        const found = lookups.find(l => l.id === asked.id)
        lookups = without(lookups, asked)
        found.done(known ? { held: found.held, games: found.games } : null)
    }

    // ---- eject ----
    function leaving(volume) {
        return ejects.some(e => e.volumes.includes(volume) && ["close", "stop", "sent"].includes(e.step))
    }
    function eject(volume) {
        const v = Storage.volumes.find(x => x.id === volume)
        if (!v || ejects.some(e => e.volumes.includes(volume)))
            return
        const volumes = Storage.volumesOfDrive(volume)
        const locations = volumes.map(id => GameDrives.holder(id)).filter(l => l !== "")
        const asked = { id: newId(), volume: volume, volumes: volumes, locations: locations, step: "look", about: null, instances: [], job: "",
                        name: locations.length > 0 ? GameDrives.nameOf(locations[0]) : GameDriveText.driveName(v.label) }
        ejects = ejects.concat([asked])
        look(asked)
    }
    function look(asked) {
        ejects = put(ejects, asked, { step: "look", about: null, instances: [], job: "" })
        if (asked.locations.length === 0)
            send(asked)
        else
            openOn(asked.locations, open => looked(asked, open))
    }
    // What the player can't change here is said first: nobody closes a game and then learns that the drive stays.
    function looked(asked, open) {
        if (!ejects.some(e => e.id === asked.id))
            return
        const by = GameDrives.whoHas(open?.held ?? [], open?.games ?? [], Profiles.activeProfile)
        const job = GameData.jobs.find(j => j.state !== "finished" && uses(j, asked.locations)) ?? null
        const aboutJob = job ? { state: "job", drive: asked.name, check: job.kind === "rom-check", mayStop: GameDrives.mayStop(job),
                                 way: asked.locations.includes(job.location) ? "to" : job.from !== "" ? "from" : "" } : null
        if (by.elsewhere) {
            const others = open.held.filter(h => !by.mine.includes(h) && open.games.some(g => h.ids.includes(g.id)))
            ask(asked, aboutGames("elsewhere", asked.name, open.games, others, ""), others.map(h => h.instance), "")
        } else if (job && !aboutJob.mayStop) {
            ask(asked, aboutJob, [], job.id)
        } else if (by.mine.length > 0) {
            ask(asked, aboutGames("game", asked.name, open.games, by.mine, by.app), by.mine.map(h => h.instance), "")
        } else if (job) {
            ask(asked, aboutJob, [], job.id)
        } else {
            send(asked)
        }
    }
    // A move that takes games from several places may take some from this drive.
    function uses(job, locations) {
        return ["rom-move", "rom-check"].includes(job.kind)
            && (locations.includes(job.location) || locations.includes(job.from) || (job.kind === "rom-move" && job.from === ""))
    }
    function aboutGames(state, drive, games, holders, app) {
        const theirs = games.filter(g => holders.some(h => h.ids.includes(g.id)))
        return { state: state, drive: drive, count: theirs.length, titles: theirs.map(g => g.title), app: app }
    }
    function ask(asked, about, instances, job) {
        // A question of its own each time: the card must not take the second one for the one that was answered.
        ejects = put(ejects, asked, { id: newId(), step: "ask", about: about, instances: instances, job: job })
    }
    function send(asked) {
        ejects = put(ejects, asked, { step: "sent" })
        for (const id of asked.volumes)
            Storage.cancelScan(id)          // a walk of the drive must not keep it busy
        Storage.eject(asked.volume)
    }
    function sentAnswered(volume, status) {
        const asked = ejects.find(e => e.volume === volume && e.step === "sent")
        if (!asked)
            return
        ejects = without(ejects, asked)
        if (status !== "ok")
            Notifications.show(GameDriveText.ejectRefusal(status, asked.name), "warning")
    }

    // ---- the answers ----
    function answer(id, go) {
        const pull = pulls.find(p => p.id === id)
        if (pull) {
            pulls = without(pulls, pull)
            if (go)
                closeAsked(pull.instances)
            return
        }
        const asked = ejects.find(e => e.id === id && e.step === "ask")
        if (!asked)
            return
        if (!go) {
            ejects = without(ejects, asked)
        } else if (asked.about.state === "game") {
            ejects = put(ejects, asked, { step: "close", about: null })
            closeAsked(asked.instances)
        } else {
            ejects = put(ejects, asked, { step: "stop", about: null })
            GameDrives.stop(GameData.job(asked.job), true)
        }
    }
    function gaveUp(instance) {
        const dropped = ejects.filter(e => e.step === "close" && e.instances.includes(instance))
        ejects = ejects.filter(e => !dropped.includes(e))
        return dropped
    }
    function waitChosen(instance) {
        for (const e of gaveUp(instance))
            Notifications.showNamed(NamedToasts.notEjected, e.name, "info", "", "usb", "", { source: "devices" })
    }

    // ---- what a card is about, or an eject waits for, ends ----
    function follow() {
        pulls = pulls.filter(p => p.about === null || p.instances.some(runs))
        ejects = ejects.filter(e => e.step !== "ask" || (e.job !== "" ? jobRuns(e.job) : e.instances.some(runs)))
        for (const e of ejects.filter(e => (e.step === "close" && !e.instances.some(runs)) || (e.step === "stop" && !jobRuns(e.job))))
            look(e)
    }
    function jobRuns(id) {
        const job = GameData.job(id)
        return job.id !== undefined && job.state !== "finished"
    }

    // ---- pull ----
    function pulled(volume, location) {
        const drive = driveOf[volume] ?? volume
        const same = pulls.find(p => p.drive === drive && p.about === null)      // another location of that drive
        if (same) {
            pulls = put(pulls, same, { locations: same.locations.concat([location]), open: undefined })
        } else {
            pulls = pulls.concat([{ id: newId(), drive: drive, name: GameDrives.nameOf(location), locations: [location], open: undefined, about: null, instances: [] }])
        }
        Qt.callLater(self.lookAtPulls)      // the drive's other volumes go in the same turn
    }
    function lookAtPulls() {
        for (const p of pulls.filter(p => p.open === undefined && p.about === null)) {
            const locations = p.locations
            openOn(locations, open => {
                if (pulls.some(q => q.id === p.id && q.locations === locations)) {      // else it is looked at again
                    pulls = put(pulls, p, { open: open })
                    tellPulls()
                }
            })
        }
        GameDrives.readLocations()          // the numbers of now
    }
    function tellPulls() {
        for (const p of pulls.filter(p => p.open !== undefined && p.about === null)) {
            if (pulls.some(q => q.drive === p.drive && q.about !== null)) {     // pulled again under its card, which says it
                pulls = without(pulls, p)
                continue
            }
            const by = GameDrives.whoHas(p.open?.held ?? [], p.open?.games ?? [], Profiles.activeProfile)
            const mine = by.mine.filter(h => Session.running.some(r => r.instance === h.instance && r.state !== "stopping"))
            if (mine.length > 0) {
                pulls = put(pulls, p, { about: aboutGames("pulled", p.name, p.open.games, mine, ""), instances: mine.map(h => h.instance) })
            } else if (GameDrives.locationsCall === 0) {
                pulls = without(pulls, p)
                const records = p.locations.map(l => GameDrives.record(l)).filter(r => r !== undefined)
                if (records.length > 0)     // else it was no longer used for games
                    Notifications.showNamed(NamedToasts.unplugged, p.name, "warning", "", "usb",
                                            GameDrives.locationsFailed ? "" : GameDriveText.goneWith(gamesOf(records)), { source: "devices" })
            }
        }
    }
    function gamesOf(records) {
        return records.reduce((sum, r) => sum + GameDriveText.gamesOn(r), 0)
    }

    // ---- a drive is plugged in ----
    // The games are back when the service has the location again, a moment after the drive is listed, and the library has them:
    // the toast never says so beside cards that still say Unavailable.
    property Timer backWait: Timer {
        interval: 5000      // token-ok: how long the toast of a drive waits for the service, no animation
        onTriggered: self.tellArrivals(true)
    }
    function arrived(drive, label, volumeCount) {
        arrivals = arrivals.filter(a => a.drive !== drive).concat([{ drive: drive, label: label, count: volumeCount }])
        backWait.restart()
        tellArrivals(false)
    }
    function tellArrivals(late) {
        if (GameDrives.reading && !late)
            return
        const waiting = []
        for (const a of arrivals) {
            const volumes = Storage.volumes.filter(v => v.drive === a.drive || v.id === a.drive)
            const records = volumes.map(v => GameDrives.record(GameDrives.holder(v.id))).filter(r => r !== undefined && GameDriveText.gamesOn(r) > 0)
            const back = records.filter(r => r.present && (late || !GameDrives.returning(r.id)))
            if (volumes.length === 0)
                continue                    // pulled again
            if (back.length < records.length && !late)
                waiting.push(a)
            else
                Notifications.show(qsTr("Drive inserted"), "info", "", "usb",
                                   back.length > 0 ? GameDriveText.areBack(GameDrives.nameOf(back[0].id), gamesOf(back))
                                       : a.count > 1 ? qsTr("%1 (and %n more)", "", a.count - 1).arg(a.label) : a.label,
                                   { source: "devices", actions: [{ id: "settings:storage", label: qsTr("Open Settings") }] })
        }
        arrivals = waiting
        if (waiting.length === 0)
            backWait.stop()
    }

    property Connections drives: Connections {
        target: GameDrives
        function onPulled(volume, location) { self.pulled(volume, location) }
        function onChanged() {
            self.tellPulls()
            self.tellArrivals(false)
        }
        function onStopRefused(job) { self.ejects = self.ejects.filter(e => e.step !== "stop" || e.job !== job) }
    }
    property Connections storage: Connections {
        target: Storage
        function onVolumeGone(id) {         // the next drive can get this id
            self.ejects = self.ejects.filter(e => e.step === "sent" || !e.volumes.includes(id))
        }
        function onVolumesChanged() { self.noteDrives() }
        function onFinished(op, id, status) {
            if (op === "eject")
                self.sentAnswered(id, status)
        }
    }
    function noteDrives() {
        const of = {}
        for (const v of Storage.volumes)
            of[v.id] = v.drive !== "" ? v.drive : v.id
        driveOf = of
    }
    Component.onCompleted: noteDrives()
    property Connections platform: Connections {
        target: Platform
        function onHeldOpenListed(status, held) { self.heldRead(status, held) }
    }
    property Connections entries: Connections {
        target: GameData
        function onEntriesFinished(call, status, entries) { self.entriesRead(call, status, entries) }
        function onJobsChanged() { self.follow() }
    }
    property Connections session: Connections {
        target: Session
        function onRunningChanged() { self.follow() }
    }
    property Connections profiles: Connections {
        target: Profiles
        function onActiveProfileChanged() {
            self.ejects = self.ejects.filter(e => e.step === "sent")
            self.pulls = self.pulls.filter(p => p.about === null)
        }
    }
}
