pragma Singleton
import QtQuick
import RuyaShell

// The drives that hold games (ADR-048 A42, 04 §5.18, 02 §1.12): GameData1's locations on drives joined with the drives
// that are plugged in, the calls that change them, and the check of a drive's games. It outlives the pane that shows it:
// AddLocation can take minutes (the drive is listed and flushed), so a call that is on its way is still known when Storage
// is opened again, is never sent twice, and an answer nobody waits for any more is a toast.
//
// Which drive holds which location is read once at the shell's start and again when a drive or a location changes, whoever is
// signed in: a pull (GameDriveAway) is noticed with no screen open. ListLocations and LocationDrives, two calls whatever the
// number of drives; one of each on its way at a time.
//
//   follow() / unfollow()   a screen that shows the numbers of the drives: both are read when it starts, and ListLocations
//                           again with every change of the library
//   changed()               something a row shows is another (not the jobs: GameData.jobs)
//   allowed                 the active profile sees all this (no guest)
//   locationOn(volume)      the id of the location on a volume, "" for none
//   holder(volume)          the same for the shell's own use, whoever is signed in
//   nameOf(location)        the drive's name in a sentence, with its size when another drive for games has the same one
//   driveOf(job)            the drive of a move or a check: { name, label }, also when it is no longer used for games
//   pulled(volume, location)  the drive of a location went without an eject
//   whoHas(held, games, profile)  which running apps have one of `games` open
//   record(location)        its ListLocations record, or undefined
//   away()                  the records of the locations whose drive is not connected
//   left(location)          its drive went, and the library may not know it yet
//   returning(location)     its drive is back, and the library does not have its games back yet
//   stateOf(volume)         LocationDrives' `state` of a volume; "failed" when the call failed, "" while it is not known
//   add(volume, name, how, held)  AddLocation, `how` "add" (the player uses the drive) or "look" (for new games). Answers the
//                           ask's token, 0 when one is on its way for the drive. `held`: a card waits for the answer
//   remove(location, name)  RemoveLocation for a card, as add(); removing(location)
//   move(filter, location)  Move for a card, as add()
//   asking(volume)          the ask that is on its way for the drive at `volume`, or undefined: its `how`, and `held`
//   answered(token, status, job)  the answer of an ask, for the card that holds its token; the status of an add is "not-found" when the
//                           drive went before it was "ok"; `job` is the job it started, else ""
//   reading                 a read of what is above is on its way
//   release(token)          its card is gone: the answer is a toast
//   sayRefusal(how, name, status)  the toast for a drive that was not set up ("add") or not searched ("look")
//   check(location)         the newest check of a location, a Job record, or null
//   result(location)        that check when it has something to tell the player: it failed, or did not add something. Until the
//                           drive is ejected or checked again, and only for the profile that started it and an admin
//   mayStop(job), stop(job, quiet)  `quiet`: whoever stops it says how it ended, and there is no toast for that
//   stopRefused(job)        CancelJob of the job with this id failed; the toast is shown here
//
// The end of a move and of a check is a notification for the profile that started it, once (02 §1.12): of each job this shell has
// seen running, whoever asked for it. When that profile is not signed in it waits until it is; GameData.jobs has it meanwhile. An
// end that no shell saw is not told, and one the player stopped has the toast of that alone.
//
// A volume's id is a place that the next drive can get (Storage.volumeGone): what is known by it is forgotten when its drive
// goes, so a location is then away, whatever is plugged in there. An answer is therefore told by its token, never by the
// volume's id, and an ask whose drive went has no volume any more. Toasts are for the profile that asked, and only while it
// is signed in.
QtObject {
    id: self

    readonly property bool allowed: Profiles.activeProfile !== "" && (Profiles.active.role ?? "") !== "guest"

    property var locations: []          // the drives' records of ListLocations, those that are away too
    property bool locationsKnown: false
    property var driveStates: ({})           // volume id -> LocationDrives' `state`
    property bool statesFailed: false
    property bool locationsFailed: false     // the last ListLocations failed: `locations` is what was known before
    property var volumeOf: ({})         // location id -> the volume it is on, "" once that went
    property var leftFrom: ({})         // volume id -> the location that was on it, until another drive is there
    // What is on its way: { token, how, name, by, held, volume, location, games }. `token` is GameData's number of the call, `how`
    // "add", "look", "remove" or "move"; `volume` is "" once that drive went. `location` and `games` are of a "remove".
    property var asks: []
    property var comingBack: []         // the locations of `returning`
    property var unsettled: []          // back before the library had said a word of the pull: a list that misses them is of then
    property var watched: []            // jobs somebody asked for or stopped here: { job, by, name, stop }, `stop` the CancelJob call or 0
    // The moves and checks seen running, by id: "runs", "quiet" (stopped by who says how it ends: no toast) or "told".
    property var seen: ({})
    property var settled: ({})          // ids of checks that have nothing more to tell

    signal changed()
    signal answered(real token, string status, string job)
    signal pulled(string volume, string location)
    signal stopRefused(string job)

    // ---- reading ----
    property int followers: 0
    property real locationsCall: 0
    property real drivesCall: 0
    readonly property bool reading: locationsCall !== 0 || drivesCall !== 0
    property bool locationsAgain: false
    property bool drivesAgain: false

    function follow() {
        followers += 1
        if (allowed)                        // a guest is shown no numbers
            refresh()
    }
    function unfollow() {
        followers -= 1
    }
    function refresh() {
        readLocations()
        readDrives()
    }
    function readLocations() {
        if (locationsCall !== 0)
            locationsAgain = true
        else
            locationsCall = GameData.listLocations()
    }
    function readDrives() {
        if (drivesCall !== 0)
            drivesAgain = true
        else
            drivesCall = GameData.locationDrives()
    }
    onAllowedChanged: {
        if (allowed && followers > 0)
            refresh()
    }
    Component.onCompleted: refresh()

    // ---- the join ----
    function record(location) {
        return locations.find(l => l.id === location)
    }
    function holder(volume) {
        return Object.keys(volumeOf).find(l => volumeOf[l] === volume) ?? ""
    }
    // Whether a location's drive is there: its volume is listed, mounted or not (an ejected card is still in its reader). By the
    // volume where that was known once: Devices1 says at once that a drive went, and the service only after it.
    function there(location) {
        const volume = volumeOf[location]
        return volume !== undefined ? Storage.volumes.some(v => v.id === volume) : record(location)?.present ?? false
    }
    function locationOn(volume) {
        const id = allowed && volume !== "" ? holder(volume) : ""
        return id !== "" && there(id) && (!locationsKnown || record(id)) ? id : ""
    }
    function away() {
        return allowed ? locations.filter(l => !there(l.id)) : []
    }
    // Who shows a game asks these two beside Library1's `available`, which follows a drive by some calls (ruya-library reads the
    // collection again): a card then says it at the pull, before the toast does, and nothing calls a game gone that is about to
    // be back. Without LocationDrives nobody here knows the volume of a drive that is back: the location's `present` counts.
    function left(location) {
        return volumeOf[location] === "" && !(statesFailed && (record(location)?.present ?? false))
    }
    function returning(location) {
        return comingBack.includes(location)
    }
    // The library's word on it may be older than its return: nothing is called gone from it yet.
    function settling(location) {
        return returning(location) || unsettled.includes(location)
    }
    function cameBack(locations) {
        const early = locations.filter(l => !unsettled.includes(l) && listedByLibrary(l) && !missedByLibrary(l))
        if (early.length > 0) {
            unsettled = unsettled.concat(early)
            settleWait.restart()
        }
        waitFor(locations)
    }
    function waitFor(locations) {
        const waiting = locations.filter(l => !comingBack.includes(l) && missedByLibrary(l))
        if (waiting.length === 0)
            return
        comingBack = comingBack.concat(waiting)
        backWait.restart()
    }
    function gamesOn(location) {
        return [].concat(...Library.items.map(i => (i.installations ?? []).filter(n => n.location === location)))
    }
    function listedByLibrary(location) {
        return gamesOn(location).length > 0
    }
    // The library lists games of this location, and not one of them can be played.
    function missedByLibrary(location) {
        return listedByLibrary(location) && gamesOn(location).every(n => n.available === false)
    }
    function askLibrary() {
        stillComing(comingBack.filter(missedByLibrary))
    }
    function stillComing(locations) {
        if (locations.length === comingBack.length)
            return
        comingBack = locations
        if (locations.length === 0)
            backWait.stop()
        changed()                           // the toast of a drive that is back waits for this
    }
    property Timer backWait: Timer {
        interval: 5000      // token-ok: how long the library is waited for, no animation
        onTriggered: self.stillComing([])
    }
    // The library may never have missed them: after the same wait its list is of now, and a game that is gone is called gone.
    property Timer settleWait: Timer {
        interval: self.backWait.interval
        onTriggered: self.unsettled = []
    }
    function stateOf(volume) {
        return statesFailed ? "failed" : driveStates[volume] ?? ""
    }
    function nameOf(location) {
        return GameDriveText.nameAmong(named(location), locations)
    }
    function sizeTailOf(location) {
        return GameDriveText.sizeTail(named(location), locations)
    }
    function driveOf(job) {
        const used = record(job.location) !== undefined
        return { name: used ? nameOf(job.location) : GameDriveText.driveName(job.title), label: used ? named(job.location).name : job.title }
    }
    function named(location) {
        const now = Storage.volumes.find(v => v.id === volumeOf[location])
        const known = record(location)
        return { id: location, name: now?.label ?? known?.name ?? "", size: known?.size ?? 0 }
    }
    // Of the running apps that have one of `games` open: `mine`, those of `profile` (HeldOpen's records), whether another
    // profile's app has one (`elsewhere`), and the app when it is one alone, else "".
    function whoHas(held, games, profile) {
        const holders = held.filter(h => games.some(g => h.ids.includes(g.id)))
        const mine = holders.filter(h => h.profile === profile)
        const one = holders.length === mine.length && new Set(mine.map(h => h.app)).size === 1
        return { mine: mine, elsewhere: mine.length < holders.length, app: one ? mine[0].app : "" }
    }
    // The drive at `volume` went.
    function forget(volume, ejected) {
        const location = holder(volume)
        if (location !== "") {
            volumeOf = Object.assign({}, volumeOf, { [location]: "" })
            leftFrom = Object.assign({}, leftFrom, { [volume]: location })
        }
        comingBack = comingBack.filter(l => l !== location)
        unsettled = unsettled.filter(l => l !== location)
        const states = Object.assign({}, driveStates)
        delete states[volume]
        driveStates = states
        asks = asks.map(a => a.volume === volume ? Object.assign({}, a, { volume: "" }) : a)
        drivesCall = 0                      // an answer that is on its way may still be of this drive
        drivesAgain = false
        if (location !== "" && !ejected)
            pulled(volume, location)
    }

    // ---- adding and removing ----
    function asking(volume) {
        return allowed && volume !== "" ? onItsWay(volume) : undefined
    }
    function onItsWay(volume) {
        return asks.find(a => a.volume === volume)
    }
    function removing(location) {
        return location !== "" && asks.some(a => a.location === location)
    }
    function add(volume, name, how, held) {
        return onItsWay(volume) ? 0 : ask(GameData.addLocation(volume), { how: how, name: name, held: held, volume: volume, location: "", games: -1 })
    }
    function remove(location, name) {
        return removing(location) ? 0 : ask(GameData.removeLocation(location),
            { how: "remove", name: name, held: true, volume: "", location: location, games: GameDriveText.gamesOn(record(location)) })
    }
    function move(filter, location) {
        return ask(GameData.move(filter, location), { how: "move", name: "", held: true, volume: "", location: "", games: -1 })
    }
    function ask(call, what) {
        asks = asks.concat([Object.assign({ token: call, by: Profiles.activeProfile }, what)])
        changed()
        return call
    }
    function release(token) {
        asks = asks.map(a => a.token === token ? Object.assign({}, a, { held: false }) : a)
        changed()
    }
    // The ask this call is of, taken out of `asks`; undefined for somebody else's call.
    function take(call) {
        const asked = asks.find(a => a.token === call)
        if (asked)
            asks = asks.filter(a => a !== asked)
        return asked
    }
    function added(call, status, location, job) {
        const asked = take(call)
        if (!asked)
            return
        const told = status !== "ok" && asked.volume === "" ? "not-found" : status
        if (status === "ok") {
            if (asked.volume !== "")
                volumeOf = Object.assign({}, volumeOf, { [location]: asked.volume })
            if (job !== "") {
                watched = watched.concat([{ job: job, by: asked.by, name: asked.name, stop: 0 }])
            } else {
                settle(location)            // nothing is on the drive that the library does not have
                if (asked.how === "look")
                    sayNothingNew(asked)
            }
        } else if (!asked.held && stillHere(asked)) {
            sayRefusal(asked.how, asked.name, told)
        }
        tellEnds()                          // it can be over by now
        changed()
        answered(call, told, job)
    }
    // Whether who asked for it is the one a toast would be read by now.
    function stillHere(asked) {
        return asked.by === Profiles.activeProfile
    }
    function sayNothingNew(asked) {
        if (stillHere(asked))
            Notifications.showNamed(NamedToasts.nothingNew, asked.name, "info", "", "usb", "", { answersPlayer: true })
    }
    function sayRefusal(how, name, status) {
        Notifications.showNamed(how === "look" ? NamedToasts.notSearched : NamedToasts.notSetUp, name, "warning", "", "",
                                GameDriveText.addRefusal(status).text, { answersPlayer: true })
    }
    function removed(call, status) {
        const asked = take(call)
        if (!asked)
            return
        const gone = status === "ok" || status === "not-found"
        if (gone) {
            readLocations()                 // "not-found": it was gone before, and no signal follows
            if (stillHere(asked))
                Notifications.showNamed(NamedToasts.noLongerUsed, asked.name, "success", "", "",
                                        asked.games > 0 ? qsTr("Its games are still on the drive.") : "", { answersPlayer: true })
        } else if (!asked.held && stillHere(asked)) {
            Notifications.showNamed(NamedToasts.notChanged, asked.name, "warning", "", "",
                                    GameDriveText.removeRefusal(status).text, { answersPlayer: true })
        }
        changed()
        answered(call, status, "")
    }
    function moved(call, status, job) {
        const asked = take(call)
        if (!asked)
            return
        if (status !== "ok" && !asked.held && stillHere(asked))
            Notifications.show(qsTr("The games were not moved"), "warning", "", "", GameDriveText.moveRefusal(status), { answersPlayer: true })
        changed()
        answered(call, status, job)
    }

    // ---- the check ----
    function check(location) {
        return GameData.jobs.filter(j => j.kind === "rom-check" && j.location === location).pop() ?? null
    }
    function mayStop(job) {
        return job.mine || (Profiles.active.role ?? "") === "admin"
    }
    function result(location) {
        const job = check(location)
        return job && job.state === "finished" && !settled[job.id] && mayStop(job)
               && (job.status === "failed" || job.problems > 0) ? job : null
    }
    function settle(location) {
        const job = check(location)
        if (job)
            settled = Object.assign({}, settled, { [job.id]: true })
    }
    function stop(job, quiet) {
        if (!watched.some(w => w.job === job.id && w.stop !== 0))       // asked already
            watched = watched.concat([{ job: job.id, by: Profiles.activeProfile, name: "", stop: GameData.cancelJob(job.id) }])
        if (quiet && seen[job.id] !== "told")
            mark(job.id, "quiet")
    }
    function mark(id, how) {
        seen = Object.assign({}, seen, { [id]: how })
    }
    function tellEnds() {
        const now = {}
        for (const job of GameData.jobs.filter(j => j.kind === "rom-move" || j.kind === "rom-check")) {
            if (job.state !== "finished" || seen[job.id] !== undefined)
                now[job.id] = seen[job.id] ?? "runs"
        }
        seen = now
        answerAskers()
        for (const job of GameData.jobs) {
            const how = seen[job.id]        // read here: telling one can come back into this function
            if (job.state !== "finished" || how === undefined || how === "told")
                continue
            if (job.status !== "cancelled" && !(job.mine && canTell()))
                continue
            mark(job.id, "told")
            if (job.status !== "cancelled")
                sayEnd(job, how === "quiet" || job.reason === "drive-gone")      // the pull has told that one (GameDriveAway)
        }
    }
    // The list is what the service says, the profile's notifications are read (its settings with them), and no answer is on its
    // way that may say the same.
    function canTell() {
        return GameData.known && NotificationCentre.loaded && NotificationCentre.profile === Profiles.activeProfile
               && !asks.some(a => a.how === "add" || a.how === "look")
    }
    function sayEnd(job, quietly) {
        const drive = driveOf(job)
        Notifications.show(GameDriveText.resultTitle(job), GameDriveText.resultKind(job), "", "usb", GameDriveText.resultNote(job, drive),
                           { source: "devices", actions: [{ id: "result:" + job.id, label: qsTr("Details") }], only: quietly ? "item" : "",
                             detailSubject: job.status === "ok" && job.location !== "internal" && drive.label !== "" ? drive.name : "" })
    }
    // Who asked for a search that brought nothing, or stopped a job, is told so at once, in a toast of its own.
    function answerAskers() {
        const over = watched.map(w => ({ told: w, job: GameData.job(w.job) })).filter(e => e.job.state === "finished")
        if (over.length === 0)
            return
        watched = watched.filter(w => !over.some(e => e.told === w))
        for (const { told, job } of over.filter(e => seen[e.job.id] !== "quiet")) {
            if (told.stop === 0 && job.status === "ok" && job.added === 0 && job.problems === 0 && stillHere(told)) {
                mark(job.id, "told")
                sayNothingNew(told)
            }
            if (told.stop !== 0 && job.status === "cancelled" && stillHere(told))
                Notifications.show(GameDriveText.ended(job), "info", "", "usb", "", { answersPlayer: true, only: "toast" })
        }
    }

    property Connections service: Connections {
        target: GameData
        function onLocationsFinished(call, status, list) {
            if (call !== self.locationsCall)
                return
            self.locationsCall = 0
            self.locationsFailed = status !== "ok"
            // A failed read leaves what was known: the rows of a drive don't come and go with one bad answer.
            if (status === "ok") {
                const before = self.locations
                self.locations = list.filter(l => l.kind === "drive")
                self.locationsKnown = true
                self.unsettled = self.unsettled.filter(id => self.record(id))       // else it is not used for games any more
                self.cameBack(self.locations.filter(l => l.present && before.some(b => b.id === l.id && !b.present)).map(l => l.id))
            }
            if (self.locationsAgain) {
                self.locationsAgain = false
                self.readLocations()
            }
            self.changed()                  // a failed one too: somebody waits for the end of `reading`
        }
        function onLocationDrivesFinished(call, status, drives) {
            if (call !== self.drivesCall)
                return
            self.drivesCall = 0
            self.statesFailed = status !== "ok"
            if (status === "ok") {
                const states = {}
                const at = Object.assign({}, self.volumeOf)
                for (const d of drives) {
                    states[d.volume] = d.state
                    for (const l of Object.keys(at)) {
                        if (at[l] === d.volume)
                            delete at[l]            // what this answer says of the volume counts
                    }
                }
                for (const d of drives) {
                    if (d.location !== "")      // the service may not know yet that the drive went
                        at[d.location] = self.leftFrom[d.volume] === undefined ? d.volume : ""
                }
                const back = Object.keys(at).filter(l => at[l] !== "" && self.volumeOf[l] === "")
                self.driveStates = states
                self.volumeOf = at
                self.cameBack(back)
            }
            if (self.drivesAgain) {
                self.drivesAgain = false
                self.readDrives()
            }
            self.changed()
        }
        function onLocationsChanged() { self.refresh() }
        function onEntriesChanged() {
            if (self.followers > 0)         // else who needs the numbers reads them then
                self.readLocations()
        }
        function onJobsChanged() { self.tellEnds() }
        function onKnownChanged() { self.tellEnds() }
        function onAddLocationFinished(call, status, location, job) { self.added(call, status, location, job) }
        function onRemoveLocationFinished(call, status) { self.removed(call, status) }
        function onMoveFinished(call, status, job) { self.moved(call, status, job) }
        function onCancelJobFinished(call, status) {
            const asked = self.watched.find(w => w.stop === call)
            if (!asked || status === "ok")
                return
            self.watched = self.watched.filter(w => w !== asked)
            if (self.seen[asked.job] === "quiet")
                self.mark(asked.job, "runs")
            if (status === "not-found") {   // it ended, and is no longer kept: the list says so
                GameData.refreshJobs()
                return
            }
            if (self.stillHere(asked))
                Notifications.show(GameData.job(asked.job).kind === "rom-move" ? qsTr("Could not stop moving") : qsTr("Could not stop looking"),
                                   "warning", "", "", NamedToasts.tryAgain, { answersPlayer: true })
            self.stopRefused(asked.job)
        }
    }
    property Connections centre: Connections {
        target: NotificationCentre
        function onItemsChanged() { self.tellEnds() }       // the first list of the profile that signed in
    }
    property Connections library: Connections {
        target: Library
        function onItemsChanged() {
            const late = self.unsettled.filter(self.missedByLibrary)
            if (late.length > 0) {
                self.waitFor(late)
                self.unsettled = self.unsettled.filter(l => !late.includes(l))
            }
            // After everybody who shows a game has read the new list: ended before that, a game that is back was "no longer" there.
            if (self.comingBack.length > 0)
                Qt.callLater(self.askLibrary)
        }
    }
    property Connections drives: Connections {
        target: Storage
        function onVolumeGone(id, ejected) { self.forget(id, ejected) }
        function onVolumesChanged() {
            const left = Object.assign({}, self.leftFrom)
            for (const v of Storage.volumes)
                delete left[v.id]
            self.leftFrom = left
            self.readDrives()
        }
        // The drive leaves the list before or after this answer.
        function onFinished(op, id, status) {
            const location = self.holder(id) !== "" ? self.holder(id) : self.leftFrom[id] ?? ""
            if (op === "eject" && status === "ok" && location !== "")
                self.settle(location)
        }
    }
}
