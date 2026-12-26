import QtQuick
import RuyaKit
import RuyaPlatform

// What the app knows of the manager's settings and of the places the games are at (RUY-1412, RM-4; RUY-2298), one object
// the pages read (the sibling of RomLibrary): GetSettings (the `artwork` switch), SetSetting, and ListLocations. A page never
// calls them itself.
//
// The places: `locations` are ListLocations' records as they were read last, `locationsProblem` says that the last read was
// refused (the records then stay, a failure is never "no drive", and while a page shows them they are read again: RomAgain; the
// first read too, as only the Storage tab has a state that says it failed). What a place is called and what is said of it is here, once,
// for every page that names one: `placeName`, `away`, `stuck`, `holds`, `room`, `cannotTake`.
//
// The switch is optimistic: `setArtwork(b)` shows `b` at once and asks the door; "ok" keeps it, any other word
// springs it back to what it was and is the page's caption (`problem`, the status word as the door sent it). One call
// at a time: a press while one is open is ignored (no queue). Every answer is matched to the call that asked for
// it, as RomLibrary does: a reply to another call than the open one is dropped. A refusal of "not-allowed" also
// reads the settings again: the profile's role may have changed, and the switch shows what the door holds.
//
// Delete downloaded artwork (RUY-1842): `deleteArtwork()` asks DeleteArtwork once the player confirmed (the page's card).
// One call at a time, the answer matched to the call that asked. `deleteResult` is the outcome until the next ask or
// the next time the tab opens: "ok", or the status word the door sent. The door answers "ok" whether or not an entry had
// art (it says no count), so "ok" is all the app can tell; "not-allowed" is also what `notAdmin` learns.
//
// Remove all (RUY-1907, ADR-048 A20 point 8): the entries that need a system (`needsSystem`, ListLocations' own count, A11.6)
// leave through Delete, the one door that deletes an entry. `removeNeedsSystem()` lists their ids (ListEntries with the state
// "needs-system", a page of 500 at a time while a page is full) and asks Delete for them (RomRemoval: one shell card for each
// 500). `removeResult` is the outcome until the next ask or the next
// time the tab opens: "ok", "cancelled" (the player said no: no error) or the status word that stopped it.
//
// The door serves no role. The app learns that this profile is no admin the only way the door tells it: SetSetting,
// DeleteArtwork or Delete answering "not-allowed", or CancelJob refusing another profile's job on the Import tab (`notAdmin`,
// kept for the life of the app; an "ok" of SetSetting clears it). Until then it does not guess.
QtObject {
    id: settings

    // The switch as shown: the door's value, or the one just asked for while the call is open. On by default (the
    // service's default; the door's answer replaces it).
    property bool artwork: true
    // The status word of the last refused SetSetting, "" when there is none.
    property string problem: ""
    readonly property bool pending: setCall !== 0
    // A call only an admin may make has answered "not-allowed" (see above): this profile is no admin.
    property bool notAdmin: false

    // ListLocations' records ({ id, name, present, read_only, entries, needs_system, bytes, free, ... }), "internal" first.
    // `entries` counts the games (the entries that have a system); `needs_system` the others; `bytes` is of both.
    property var locations: []
    // An answer "ok" has come, and the word of a refusal that came since ("failed" or "not-allowed", else "").
    property bool locationsLoaded: false
    property string locationsProblem: ""
    // How many entries need a system, on the console and on every drive: the pile RomNeedsPage and Remove all list.
    readonly property int needsSystem: locations.reduce((sum, l) => sum + (l.needs_system ?? 0), 0)

    property int getCall: 0
    property int setCall: 0
    property int locationsCall: 0
    property int deleteCall: 0
    // The value `artwork` springs back to.
    property bool artworkBefore: true

    // DeleteArtwork is open.
    readonly property bool deleting: deleteCall !== 0
    // The status word of the last DeleteArtwork ("ok", "not-allowed", "failed", ...), "" when none was asked since the
    // tab opened.
    property string deleteResult: ""

    // Remove all: the ids' list is being read (the call number, 0 when none) and the ids found so far.
    property int removeListCall: 0
    property var removeFound: []
    // The status word of the last removal ("ok", "cancelled", or what stopped it), "" when none was asked since the tab opened.
    property string removeResult: ""
    readonly property bool removing: removeListCall !== 0 || removal.open
    // The page ListEntries serves.
    readonly property int chunk: 500

    // The page on screen that shows something of the places, null when none does: only then do they follow the collection.
    property Item shownBy: null

    // `page` came on screen (`on`: the places are read) or left it.
    function follow(page, on) {
        if (on) {
            shownBy = page
            readStorage()
        } else if (shownBy === page) {
            shownBy = null
        }
    }

    // The record of the place `id`, null when there is none.
    function place(id) {
        return locations.find(l => l.id === id) ?? null
    }

    // What a place is called: `label` is a drive's own, "" when it has none.
    function nameOf(id, label) {
        return id === "internal" ? qsTr("This console") : label !== "" ? label : qsTr("USB drive")
    }
    function placeName(id) {
        return nameOf(id, place(id)?.name ?? "")
    }

    // The place is known, and its drive is not connected.
    function away(id) {
        return place(id)?.present === false
    }

    // Nothing can leave the place now: its drive is not connected, or nothing can be written to it.
    function stuck(id) {
        return away(id) || place(id)?.read_only === true
    }

    // Why the place can't take games of `bytes`, "" when it can: what is known here (the shell's card counts for itself).
    function cannotTake(record, bytes) {
        return !record.present || record.read_only ? room(record)
            : record.free < bytes ? qsTr("Not enough room: %1 free", "The free space at a place the chosen games do not fit in").arg(Format.bytes(record.free))
            : ""
    }

    // "214 games · 18.4 GB", and after it the files there that need a system, which are no games yet but take their room; "" with
    // nothing there.
    function holds(record) {
        if (record.entries + record.needs_system === 0)
            return ""
        const parts = [qsTr("%Ln game(s)", "How many games are at a place", record.entries), Format.bytes(record.bytes)]
        if (record.needs_system > 0)
            parts.push(qsTr("%Ln need(s) a system", "Files at a place, after its games and their size", record.needs_system))
        return parts.join(" · ")
    }

    // What there is to say of the room there.
    function room(record) {
        return !record.present ? qsTr("Not connected") : record.read_only ? qsTr("Read-only") : qsTr("%1 free", "The free space at a place").arg(Format.bytes(record.free))
    }

    // The Settings tab opens: it says nothing of what was done before, and reads the settings again.
    function reload() {
        deleteResult = ""
        removeResult = ""
        readSettings()
    }

    function readSettings() {
        getCall = RomsManage.getSettings()
    }

    function readStorage() {
        settings.settle.stop()       // a read made now covers the signals that are waiting, and the retry
        settings.again.stop()
        locationsCall = RomsManage.listLocations()
    }

    // The switch was flipped to `value`. Returns whether the call was made (false: one is open).
    function setArtwork(value) {
        if (pending)
            return false
        problem = ""
        artworkBefore = artwork
        artwork = value
        getCall = 0          // a read on its way is older than this change
        setCall = RomsManage.setSetting("artwork", value)
        return true
    }

    // Removes the downloaded artwork (DeleteArtwork). Returns whether the call was made (false: one is open).
    function deleteArtwork() {
        if (deleting)
            return false
        deleteResult = ""
        deleteCall = RomsManage.deleteArtwork()
        return true
    }

    // Removes every entry that needs a system. Returns whether it began (false: one removal is open).
    function removeNeedsSystem() {
        if (removing)
            return false
        removeResult = ""
        removeFound = []
        removeListCall = RomsManage.listEntries({ state: "needs-system" }, 0, chunk)
        return true
    }

    property RomRemoval removal: RomRemoval {
        onFinished: status => {
            if (status === "not-allowed")
                settings.notAdmin = true
            settings.removeResult = status
        }
    }

    property Connections door: Connections {
        target: RomsManage

        function onGetSettingsFinished(call, status, record) {
            if (call !== settings.getCall)
                return
            settings.getCall = 0
            if (status === "ok" && record.artwork !== undefined)
                settings.artwork = record.artwork
        }

        function onSetSettingFinished(call, status) {
            if (call !== settings.setCall)
                return
            settings.setCall = 0
            if (status === "ok") {
                settings.notAdmin = false
                return
            }
            settings.artwork = settings.artworkBefore
            settings.problem = status
            if (status === "not-allowed") {
                settings.notAdmin = true
                settings.readSettings()
            }
        }

        function onDeleteArtworkFinished(call, status) {
            if (call !== settings.deleteCall)
                return
            settings.deleteCall = 0
            settings.deleteResult = status
            if (status === "not-allowed")
                settings.notAdmin = true
        }

        function onListEntriesFinished(call, status, entries) {
            if (call !== settings.removeListCall)
                return
            settings.removeListCall = 0
            if (status !== "ok") {
                settings.removeResult = status
                return
            }
            const found = settings.removeFound.concat(entries.map(e => e.id))
            if (entries.length === settings.chunk) {
                settings.removeFound = found                // a full page: there may be more
                settings.removeListCall = RomsManage.listEntries({ state: "needs-system" }, found.length, settings.chunk)
                return
            }
            settings.removeFound = []
            settings.removal.begin(found)
        }

        function onListLocationsFinished(call, status, locations) {
            if (call !== settings.locationsCall)
                return
            settings.locationsCall = 0
            settings.locationsProblem = status === "ok" ? "" : status === "not-allowed" ? status : "failed"
            if (status !== "ok") {
                if (settings.shownBy)
                    settings.again.refused()
                return
            }
            settings.again.answered()
            settings.locationsLoaded = true
            settings.locations = locations
        }

        // The figures follow the collection and its locations while a page shows them.
        function onEntriesChanged() {
            if (settings.shownBy)
                settings.settle.restart()
        }

        function onLocationsChanged() {
            if (settings.shownBy)
                settings.settle.restart()
        }
    }

    property RomAgain again: RomAgain {
        onTriggered: {
            if (settings.shownBy)
                settings.readStorage()
        }
    }

    // One read for a burst of signals, once they have been quiet (RomEntries' rule).
    property Timer settle: Timer {
        interval: 100
        onTriggered: {
            if (settings.shownBy)
                settings.readStorage()
        }
    }
}
