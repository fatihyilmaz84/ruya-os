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
// The door serves no role. The app learns that this profile is no admin the only way the door tells it: SetSetting
// or DeleteArtwork answering "not-allowed" (`notAdmin`, kept for the life of the app; an "ok" of SetSetting clears it). Until then it does not guess.
QtObject {
    id: settings

    // The switch as shown: the door's value, or the one just asked for while the call is open. On by default (the
    // service's default; the door's answer replaces it).
    property bool artwork: true
    // The status word of the last refused SetSetting, "" when there is none.
    property string problem: ""
    readonly property bool pending: setCall !== 0
    // SetSetting or DeleteArtwork has answered "not-allowed": this profile is no admin.
    property bool notAdmin: false

    // ListLocations' `internal` record ({ entries, bytes, free }), null while it has not answered "ok" with it.
    property var internal: null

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

    // The Settings tab is open: only then do the figures follow the collection (the tab sets it).
    property bool shown: false

    // Reads both again each time the Settings tab opens.
    function reload() {
        deleteResult = ""
        readSettings()
        readStorage()
    }

    function readSettings() {
        getCall = RomsManage.getSettings()
    }

    function readStorage() {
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

    function internalOf(locations) {
        return locations.find(l => l.id === "internal") ?? null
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

        function onListLocationsFinished(call, status, locations) {
            if (call !== settings.locationsCall)
                return
            settings.locationsCall = 0
            settings.internal = status === "ok" ? settings.internalOf(locations) : null
        }

        // The figures follow the collection and its locations while the tab is open.
        function onEntriesChanged() {
            if (settings.shown)
                settings.readStorage()
        }

        function onLocationsChanged() {
            if (settings.shown)
                settings.readStorage()
        }
    }
}
