pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit
import RuyaPlatform

// Choose what moves: the games of a place or of a system, to move them somewhere else (04 §5.18, RUY-2334; board
// docs/design/rom-drives/Rm-choose). Pushed by "Move games…" with `placeId` or `systemId`. The list, the footer and the line are
// RomChoice's, the question where to is RomMoveSheet's.
//
//   All games    the place or the system itself, not its rows: the move is asked for by filter, so it has no limit, also takes what
//                has not been read yet, and what can't move simply stays (the shell's card says how many). Its number is what
//                ListLocations or ListSystems says, the files that need a system included, as the move takes them
//   a game       up to 500 one by one (Move's own limit). A game no connected drive has, or on a drive nothing can be written
//                to, can't be chosen: dimmed, with the reason; one that becomes such is no longer chosen
//
// The rows are RomEntries', 500 at a time, the next ones as the focus comes near. The page stays after a move has started: nothing is
// chosen any more, the line says where to see how far it is, and the games leave as they arrive. With none left the page goes.
RomPage {
    id: page

    required property RomSettings settings

    property string placeId: ""
    property string systemId: ""

    readonly property bool ofPlace: placeId !== ""
    readonly property var record: ofPlace ? settings.place(placeId) : library.systems.find(s => s.id === systemId) ?? null
    // The filter that names all of its games, for the list and for Move.
    readonly property var everything: {
        if (ofPlace)
            return { location: placeId }
        return { system: systemId }
    }
    readonly property RomEntries games: entries
    readonly property RomChoice choice: chooser
    readonly property RomMoveSheet target: sheet

    title: !ofPlace ? qsTr("Move %1 games", "%1 is a system").arg(library.systemName(systemId))
        : placeId === "internal" ? qsTr("Move games from this console")
        : (record?.name ?? "") === "" ? qsTr("Move games from the USB drive")
        : qsTr("Move games from %1", "%1 is a drive").arg(cappedName(record.name))
    condition: library.problem !== "" ? library.problem : entries.problem !== "" ? entries.problem : "ready"
    stateTexts: ({ failed: { sentence: qsTr("ROM Manager can't load these games."), detail: "" } })
    firstStop: chooser.rows.length > 0 ? chooser.list : null           // while loading the tab pill has the focus
    onFirstStopChanged: focusStopChanged()
    reading: entries.call !== 0
    onRetried: entries.reload()
    headOpacity: chooser.titleGoes ? 0 : 1
    hintShade: false                // the line under the footer stands just over the hint bar
    guard: leaveCard
    modal: sheet.shown || leaveCard.shown
    readyHints: leaveCard.shown ? leaveCard.modalHints : sheet.shown ? sheet.modalHints : chooser.hints

    // ---- what is there, and what is chosen ----

    readonly property int total: entries.more ? Math.max(entries.list.length, ofPlace ? (record?.entries ?? 0) + (record?.needs_system ?? 0) : record?.entries ?? 0)
                                              : entries.list.length
    readonly property real bytes: entries.more ? record?.bytes ?? 0 : sum(entries.list)
    readonly property var picked: chooser.all ? entries.list : entries.list.filter(e => chooser.chosen[e.id] === true)
    readonly property real pickedBytes: chooser.all ? bytes : sum(picked)

    readonly property var what: ({
        filter: chooser.all ? everything : { ids: picked.map(e => e.id) },
        count: chooser.chosenCount,
        name: picked.length === 1 ? nameOf(picked[0]) : "",
        system: ofPlace ? "" : library.systemName(systemId),
        bytes: pickedBytes,
        from: ofPlace ? placeId : chooser.all && entries.more ? "" : onePlace(picked)
    })

    function sum(list) {
        return list.reduce((total, e) => total + sizeOf(e), 0)
    }

    // The one place the entries are all at, "" for several.
    function onePlace(list) {
        const at = new Set(list.map(e => e.location))
        return at.size === 1 ? list[0].location : ""
    }

    readonly property string awayText: qsTr("Not on a connected drive.")
    readonly property string lockedText: qsTr("Its drive is read-only.")

    // Why an entry can't be moved now, "" when it can.
    function stays(entry) {
        if (!entry.available)
            return entry.location === "internal" ? qsTr("Some of its files are missing.") : awayText
        return settings.stuck(entry.location) ? lockedText : ""
    }

    // What has to go to the place `id` at least. With a longer list than was read: a place's own figure less what can't leave
    // it, of a system what has been read.
    function needFor(id) {
        if (chooser.all && entries.more && ofPlace)
            return bytes - sum(entries.list.filter(e => stays(e) !== ""))
        return sum(picked.filter(e => e.location !== id && stays(e) === ""))
    }

    function nameOf(entry) {
        return entry.system === "" ? fileName(entry) : entry.title
    }

    // `mixed`: the games are of several systems, and LB/RB jump from system to system; else from letter to letter.
    function rowOf(entry, mixed) {
        const first = !ofPlace ? (settings.locations.length > 1 ? settings.placeName(entry.location) : "")
            : entry.system === "" ? qsTr("Needs a system") : library.systemName(entry.system)
        return { id: entry.id, name: nameOf(entry), detail: [first, sizeText(entry)].filter(t => t !== "").join(" · "), reason: stays(entry),
                 group: mixed ? "system " + entry.system : undefined }
    }

    function sync() {
        if (!entries.loaded)
            return
        if (entries.list.length === 0) {
            popRequested()
            return
        }
        const systems = new Set(entries.list.map(e => e.system))
        askLast(systems)
        const mixed = systems.size > 1 || (entries.more && last !== null && !systems.has(last))
        chooser.setRows([{
            id: "", name: qsTr("All games"),
            detail: [qsTr("%Ln game(s)", "How many games there are to move", total), Format.bytes(bytes)].join(" · "),
            reason: !ofPlace ? "" : settings.away(placeId) ? awayText : settings.stuck(placeId) ? lockedText : ""
        }].concat(entries.list.map(e => rowOf(e, mixed))))
        if (sheet.shown && chooser.chosenCount === 0) {
            sheet.hide()
            chooser.focusRow(chooser.list.currentIndex)
        }
    }

    // At a place whose first rows are all of one system and are not all of them, they cannot say whether it holds several:
    // the list is ordered by system, so its last entry does. Asked once for each number of games there is.
    property var last: null             // the last entry's system; null: not asked, or not answered
    property int lastCall: 0
    property int lastOf: 0

    function askLast(systems) {
        if (!ofPlace || !entries.more || systems.size > 1 || lastOf === total)
            return
        lastOf = total
        lastCall = RomsManage.listEntries(everything, total - 1, 1)
    }

    // ---- the line under the footer ----

    // One more than can be chosen one by one was asked for.
    property bool limited: false

    readonly property var said: {
        if (settings.notAdmin)
            return { text: moveDenied, color: Theme.text }
        if (limited)
            return { text: qsTr("You can choose up to 500 games, or all of them."), color: Theme.warningText }
        return sheet.news ?? { text: qsTr("Up to 500 at a time, or all of them with “All games”."), color: Theme.text }
    }

    onVisibleChanged: settings?.follow(page, visible)       // the app's object may be gone first when the whole app is torn down
    Component.onCompleted: sync()

    Connections {
        target: page.settings
        function onLocationsChanged() { page.sync() }
        // The buttons have nothing to do any more.
        function onNotAdminChanged() {
            if (page.settings.notAdmin)
                chooser.clear()
        }
    }
    Connections {
        target: RomsManage
        function onListEntriesFinished(reply, status, records) {
            if (reply !== page.lastCall)
                return
            page.lastCall = 0
            if (status === "ok" && records.length > 0) {
                page.last = records[0].system
                page.sync()
            }
        }
    }
    Connections {
        target: page.library
        function onSystemsChanged() { page.sync() }
    }

    RomEntries {
        id: entries
        filter: page.everything
        onListChanged: page.sync()
        onRefused: chooser.stopJump()
    }

    RomChoice {
        id: chooser
        anchors.fill: parent
        u: page.u
        prefix: "move"
        listName: page.title
        headRoom: page.headRoom
        loaded: entries.loaded
        settled: page.settings.notAdmin
        allIsOne: true
        limit: 500
        total: page.total
        bytes: page.pickedBytes
        mainText: qsTr("Choose where")
        mainButton.objectName: "moveWhere"
        lineParts: page.said.parts ?? [page.said.text]
        lineColor: page.said.color
        onMainAccepted: sheet.open(chooser.mainButton)
        onLimitReached: page.limited = true
        onToggled: {
            page.limited = false
            sheet.forget()
        }
        moreRows: entries.more
        reading: entries.call !== 0
        onEndNear: entries.loadMore()
    }

    RomMoveSheet {
        id: sheet
        objectName: "moveSheet"
        parent: page.overlay ?? page
        anchors.fill: parent
        u: page.u
        host: page
        settings: page.settings
        what: page.what
        needFor: page.needFor
        onStarted: chooser.clear()
    }

    RomLeaveCard {
        id: leaveCard
        objectName: "moveLeave"
        parent: page.overlay ?? page
        anchors.fill: parent
        u: page.u
        list: chooser
        detail: qsTr("%Ln game(s) chosen. If you leave, this choice is lost.", "", said)
    }
}
