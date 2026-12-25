pragma Singleton
import QtQuick
import RuyaShell

// The drives that hold games (ADR-048 A42, 04 §5.18, 02 §1.12): GameData1's locations on drives joined with the drives
// that are plugged in, the calls that change them, and the check of a drive's games. It outlives the pane that shows it:
// AddLocation can take minutes (the drive is listed and flushed), so a call that is on its way is still known when Storage
// is opened again, is never sent twice, and an answer nobody waits for any more is a toast.
//
//   follow() / unfollow()   a screen that shows drives reads them: ListLocations and LocationDrives once when it starts,
//                           again when they change. Two calls whatever the number of drives; one of each on its way at a time
//   changed()               something a row shows is another (not the jobs: GameData.jobs)
//   allowed                 the active profile sees all this (no guest)
//   locationOn(volume)      the id of the location on a volume, "" for none
//   record(location)        its ListLocations record, or undefined
//   away()                  the records of the locations whose drive is not connected
//   stateOf(volume)         LocationDrives' `state` of a volume; "failed" when the call failed, "" while it is not known
//   add(volume, name, how)  AddLocation, `how` "add" (the player uses the drive) or "look" (for new games); false when one
//                           is on its way for the volume. pending(volume): that `how`, "" for none
//   remove(location, name)  RemoveLocation, as add(); removing(location)
//   answered(op, id, status)  "add" or "remove", the volume's or the location's id, the status
//   check(location)         the newest check of a location, a Job record, or null
//   result(location)        that check when it has something to tell the player: it failed, or did not add something. Until the
//                           drive is ejected or checked again, and only for the profile that started it and an admin
//   mayStop(job), stop(job)
//   shownFor                the volume or location a card is open for: it shows the answer itself
QtObject {
    id: self

    readonly property bool allowed: Profiles.activeProfile !== "" && (Profiles.active.role ?? "") !== "guest"

    property var locations: []          // the drives' records of ListLocations, those that are away too
    property bool locationsKnown: false
    property var driveStates: ({})           // volume id -> LocationDrives' `state`
    property bool statesFailed: false
    property var volumeOf: ({})         // location id -> the volume it was last seen on
    property var adding: ({})           // volume id -> { call, how, name }
    property var leaving: ({})          // location id -> { call, name }
    property var settled: ({})          // ids of checks that have nothing more to tell
    property string shownFor: ""

    signal changed()
    signal answered(string op, string id, string status)

    // ---- reading ----
    property int followers: 0
    property real locationsCall: 0
    property real drivesCall: 0
    property bool locationsAgain: false
    property bool drivesAgain: false

    function follow() {
        followers += 1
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
        if (followers === 0 || !allowed)
            return
        if (locationsCall !== 0)
            locationsAgain = true
        else
            locationsCall = GameData.listLocations()
    }
    function readDrives() {
        if (followers === 0 || !allowed)
            return
        if (drivesCall !== 0)
            drivesAgain = true
        else
            drivesCall = GameData.locationDrives()
    }
    onAllowedChanged: refresh()

    // ---- the join ----
    function connected(volume) {
        return Storage.volumes.some(v => v.id === volume && v.mounted)
    }
    function record(location) {
        return locations.find(l => l.id === location)
    }
    function locationOn(volume) {
        if (!allowed)
            return ""
        const id = Object.keys(volumeOf).find(l => volumeOf[l] === volume) ?? ""
        return id !== "" && (!locationsKnown || record(id)) ? id : ""
    }
    // By the volume it was last seen on where that is known: Devices1 says at once that a drive went or came, and the
    // service only after it.
    function away() {
        return allowed ? locations.filter(l => volumeOf[l.id] !== undefined ? !connected(volumeOf[l.id]) : !l.present) : []
    }
    function stateOf(volume) {
        return statesFailed ? "failed" : driveStates[volume] ?? ""
    }

    // ---- adding and removing ----
    function pending(volume) {
        return adding[volume]?.how ?? ""
    }
    function removing(location) {
        return leaving[location] !== undefined
    }
    function add(volume, name, how) {
        if (pending(volume) !== "")
            return false
        adding = Object.assign({}, adding, { [volume]: { call: GameData.addLocation(volume), how: how, name: name } })
        changed()
        return true
    }
    function remove(location, name) {
        if (removing(location))
            return false
        leaving = Object.assign({}, leaving, { [location]: { call: GameData.removeLocation(location), name: name } })
        changed()
        return true
    }
    // The entry of `calls` this call is of, taken out of it: [id, entry], or null for somebody else's call.
    function take(calls, call) {
        const id = Object.keys(self[calls]).find(k => self[calls][k].call === call)
        if (id === undefined)
            return null
        const entry = self[calls][id]
        const rest = Object.assign({}, self[calls])
        delete rest[id]
        self[calls] = rest
        return [id, entry]
    }
    function added(call, status, location, job) {
        const mine = take("adding", call)
        if (!mine)
            return
        const [volume, asked] = mine
        if (status === "ok") {
            volumeOf = Object.assign({}, volumeOf, { [location]: volume })
            if (job === "")
                settle(location)            // nothing is on the drive that the library does not have
            if (job === "" && asked.how === "look")
                Notifications.showNamed(NamedToasts.nothingNew, asked.name, "info", "", "usb", "", { answersPlayer: true })
        } else if (asked.how === "look" || shownFor !== volume) {
            Notifications.showNamed(asked.how === "look" ? NamedToasts.notSearched : NamedToasts.notSetUp, asked.name, "warning",
                                    "", "", GameDriveText.addRefusal(status).text, { answersPlayer: true })
        }
        changed()
        answered("add", volume, status)
    }
    function removed(call, status) {
        const mine = take("leaving", call)
        if (!mine)
            return
        const [location, asked] = mine
        const gone = status === "ok" || status === "not-found"
        if (gone) {
            readLocations()                 // "not-found": it was gone before, and no signal follows
            Notifications.showNamed(NamedToasts.noLongerUsed, asked.name, "success", "", "",
                                    qsTr("Its files stay on the drive."), { answersPlayer: true })
        } else if (shownFor !== location) {
            Notifications.showNamed(NamedToasts.notChanged, asked.name, "warning", "", "",
                                    GameDriveText.removeRefusal(status).text, { answersPlayer: true })
        }
        changed()
        answered("remove", location, gone ? "ok" : status)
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
    property real stopCall: 0
    function stop(job) {
        stopCall = GameData.cancelJob(job.id)
    }

    property Connections service: Connections {
        target: GameData
        function onLocationsFinished(call, status, list) {
            if (call !== self.locationsCall)
                return
            self.locationsCall = 0
            // A failed read leaves what was known: the rows of a drive don't come and go with one bad answer.
            if (status === "ok") {
                self.locations = list.filter(l => l.kind === "drive")
                self.locationsKnown = true
                self.changed()
            }
            if (self.locationsAgain) {
                self.locationsAgain = false
                self.readLocations()
            }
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
                    if (d.location !== "")
                        at[d.location] = d.volume
                }
                self.driveStates = states
                self.volumeOf = at
            }
            self.changed()
            if (self.drivesAgain) {
                self.drivesAgain = false
                self.readDrives()
            }
        }
        function onLocationsChanged() { self.refresh() }
        function onEntriesChanged() { self.readLocations() }
        function onAddLocationFinished(call, status, location, job) { self.added(call, status, location, job) }
        function onRemoveLocationFinished(call, status) { self.removed(call, status) }
        function onCancelJobFinished(call, status) {
            if (call !== self.stopCall)
                return
            self.stopCall = 0
            // "not-found": it ended, and is no longer kept.
            if (status !== "ok" && status !== "not-found")
                Notifications.show(qsTr("Could not stop looking"), "warning", "", "", NamedToasts.tryAgain, { answersPlayer: true })
        }
    }
    property Connections drives: Connections {
        target: Storage
        function onVolumesChanged() { self.readDrives() }
        function onFinished(op, id, status) {
            if (op === "eject" && status === "ok" && self.locationOn(id) !== "")
                self.settle(self.locationOn(id))
        }
    }
}
