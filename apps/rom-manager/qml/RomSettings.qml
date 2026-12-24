import QtQuick
import RuyaPlatform

// What the app knows of the manager's settings and the storage figures (RUY-1412, RM-4), one object the Settings tab
// reads (the sibling of RomLibrary): GetSettings (the `artwork` switch), SetSetting, and ListLocations' `internal`
// record (entries, bytes, free). The page never calls the door itself.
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

    // ListLocations' records ({ id, entries, needs_system, bytes, free, ... }), none while it has not answered "ok".
    // `entries` counts the games (the entries that have a system); `needs_system` the others.
    property var locations: []
    // The console's own storage, null while no answer has it: the storage figures.
    readonly property var internal: locations.find(l => l.id === "internal") ?? null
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

    // The page on screen that shows the figures (the Settings tab, the Systems tab with its row), null when none does: only then
    // do they follow the collection. A page sets it when it shows, and clears it when it goes and it is still the one.
    property Item shownBy: null

    // Reads both again each time the Settings tab opens.
    function reload() {
        deleteResult = ""
        removeResult = ""
        readSettings()
        readStorage()
    }

    function readSettings() {
        getCall = RomsManage.getSettings()
    }

    function readStorage() {
        settings.settle.stop()       // a read made now covers the signals that are waiting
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
            settings.locations = status === "ok" ? locations : []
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

    // One read for a burst of signals, once they have been quiet (RomEntries' rule).
    property Timer settle: Timer {
        interval: 100
        onTriggered: {
            if (settings.shownBy)
                settings.readStorage()
        }
    }
}
