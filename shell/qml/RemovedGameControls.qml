pragma ComponentBehavior: Bound
import QtQuick

// RUY-2455 (06 §7.1): the controls of a removed game go, for every player. Input1 says what anybody has controls
// for (StoredItems), and what is gone is forgotten (ForgetItemControls with profile ""). Only an answer that proves
// it counts: an app is gone when InstalledApps answered "ok" without it, a ROM when ManageList of its id answered
// "ok" without it (it also lists the games of a drive that is out and those that need a system, and fails for one
// the service cannot read). Anything else removes nothing. A pass runs at the start and when apps or ROMs go; it
// costs one StoredItems, one ManageList per 500 ROMs and one call per game that is gone.
Item {
    id: sweep
    visible: false

    // What the next pass judges: the installed apps as InstalledApps last answered them (null: no app is judged; a
    // list serves one pass that judged it), and whether the ROMs are looked up.
    property var apps: null
    property bool roms: true
    // Something arrived since the last pass began.
    property bool due: false
    // The pass that runs, else null: `items` null until StoredItems answered; `waiting` the ManageList calls.
    property var pass: null

    property int pageSize: 500 // ManageList's cap (a test asks in smaller portions)

    function trigger() {
        due = true
        if (!pass)
            settle.restart()
    }

    function start() {
        if (!due || pass)
            return
        pass = { apps: apps, roms: roms, items: null, asked: [], found: ({}), waiting: ({}), failed: false }
        apps = null
        roms = false
        due = false
        Input.storedItems()
    }

    function forget(items) {
        for (const item of items) {
            console.info("ruya-shell: the controls of " + item + " are left from a game that is gone: removed")
            Input.forgetItemControls("", item)
        }
    }

    // `again`: the ROMs could not be judged, so the next pass looks at them.
    function end(again) {
        if (again)
            roms = true
        pass = null
        if (due)
            settle.restart()
    }

    function judge(status, items) {
        if (!pass || pass.items !== null)
            return
        if (status !== "ok") {
            // Nothing was judged: the list waits for the next pass, unless a newer one arrived.
            if (apps === null)
                apps = pass.apps
            end(pass.roms)
            return
        }
        pass.items = items
        if (pass.apps !== null)
            forget(items.filter(i => i.startsWith("flatpak:") && pass.apps.indexOf(i.slice("flatpak:".length)) < 0))
        if (pass.roms)
            pass.asked = items.filter(i => i.startsWith("rom:")).map(i => i.slice("rom:".length))
        for (let at = 0; at < pass.asked.length; at += pageSize) {
            const ids = pass.asked.slice(at, at + pageSize)
            pass.waiting[GameData.listManagedEntries({ ids: ids }, 0, ids.length)] = true
        }
        if (pass.asked.length === 0)
            end(false)
    }

    function heard(call, status, entries) {
        if (!pass || !pass.waiting[call])
            return
        delete pass.waiting[call]
        // A record without an id says nothing about which game is there.
        if (status !== "ok" || entries.some(e => !e.id))
            pass.failed = true
        for (const entry of entries)
            pass.found[entry.id] = true
        if (Object.keys(pass.waiting).length > 0)
            return
        // Every portion answered "ok", or none of them proves anything.
        if (!pass.failed)
            forget(pass.asked.filter(id => !pass.found[id]).map(id => "rom:" + id))
        end(pass.failed)
    }

    Component.onCompleted: trigger()

    // Several signals in a row give one pass.
    Timer {
        id: settle
        interval: 500 // token-ok: no motion, the signals of one change arrive together
        onTriggered: sweep.start()
    }

    Connections {
        target: Library
        function onInstalledAppsListed(appIds) {
            sweep.apps = appIds
            sweep.trigger()
        }
    }

    Connections {
        target: GameData
        function onEntriesMayBeGone() {
            sweep.roms = true
            sweep.trigger()
        }
        function onEntriesFinished(call, status, entries) {
            sweep.heard(call, status, entries)
        }
    }

    Connections {
        target: Input
        function onStoredItemsListed(status, items) {
            sweep.judge(status, items)
        }
    }
}
