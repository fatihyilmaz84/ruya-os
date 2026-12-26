import QtQuick
import RuyaKit
import RuyaPlatform

// What the app knows of the game library (RUY-1569, RM-0b), one object every page of the frame reads: what
// ListSystems says (the library size, whether there is any game, whether the door answers), whether a drive is
// plugged in (ImportAvailable) and the one import door, `startImport()`, which the first run's button and the
// Import tab (RM-3, RUY-1411) share. The pages read it; they never call these two members themselves.
//
// Every answer is matched to the call that asked for it: a reply to an older call than the newest one is
// dropped, so a slow answer never replaces a newer one (the late-reply guard of the shell's backends,
// RequestSequence, for QML: the number a call returned is the only reply taken). A signal of the door that
// says the same thing (ImportAvailableChanged) cancels the call it overtakes.
//
// ListSystems is read again once EntriesChanged has been quiet for a moment (RomEntries' rule: a move or an import sends one per
// batch). A read that is refused once the systems are known forgets nothing and covers no page: it is made again (RomAgain).
// Only "not-allowed" takes what is known away.
QtObject {
    id: library

    // The state of the door as ListSystems showed it: "loading" until the first answer, then "ready", "failed"
    // (any other word than ok and not-allowed: the door is not reachable, the app is no manager app, the
    // service is rate-limiting) or "not-allowed" (a guest, or roms.manage denied).
    // `phase` is written last: what the frame does when it changes reads the properties below, which a reply
    // writes first (a binding of theirs would update after a handler of `phaseChanged` had run).
    property string phase: "loading"
    // The status word of the last answer, as the service sent it (the details line of the failed state).
    property string status: ""
    // Every system the door lists, by entries descending, then name (04 §5.6 "Systems": the tab shows them all, the ones
    // that hold no game last and dimmed, so a player can see that a system is known with "0 games", RUY-1890). What needs the
    // systems that hold a game reads `entries > 0` from this list: it is the one place that says it.
    property var systems: []
    // Every system the door lists, held or not, by name (RUY-1876: the table has more than a hundred; the picker of the fix
    // sheet offers all of them, a file may belong to a system that holds no game yet) and the names of those a candidate or
    // an entry points at.
    property var allSystems: []
    // The systems that hold games, in the Systems tab's order: the first group of the system picker.
    readonly property var heldSystems: systems.filter(s => s.entries > 0)
    // The system the player chose last in the picker on this visit to the app, "" before the first: where it opens.
    property string lastSystem: ""
    // The page of the files that need a system closed because none is left: the system whose tile the Systems tab gives
    // the focus, "" for its first tile; null when there is nothing to say (RomSystemsPage takes it).
    property var landing: null
    // What they hold: entries (a set counts once) and bytes, summed from ListSystems.
    property int games: 0
    property real bytes: 0
    // ListSystems has been answered "ok" since the app started.
    property bool known: false
    // The library has answered and holds no game: the first run.
    property bool empty: false
    // "failed" (the first read) or "not-allowed" while the door does not let the app in, else "": what every page shows.
    property string problem: ""

    // A drive is plugged in, so an import can start (ImportAvailable, and its signal).
    property bool importAvailable: false
    // The status word of a refused StartImport, "" when there is none: the caption under the first run's button
    // and under the Import tab's drive row. A refusal is the call's own answer or, once the shell's sheet had
    // opened, the request's outcome on ManageResponse ("not-found", "busy", "failed": the player cancelling is none).
    // It is gone when a drive comes or goes and when the Import tab is entered again (RomImportPage), so a refusal on
    // screen is always the last drive's, just now.
    property alias importProblem: importRequest.problem

    // A ListSystems is on its way (the newest call has no answer yet): the failed state's Try again is busy meanwhile
    // (RomPage). Cleared last by the answer, after `problem` and `phase`, so a reader of it sees the state the answer left.
    property bool reloading: false

    // Asks the door again; the answer replaces `phase`, `systems`, `allSystems` and `status`. Called at start, by the failed
    // state's Try again and when EntriesChanged said that the collection changed.
    function reload() {
        library.settle.stop()       // a read made now covers the signals that are waiting, and the retry
        library.again.stop()
        reloading = true
        listCall = RomsManage.listSystems()
    }

    // Opens the shell's import sheet over the app (StartImport: the player chooses the drive and the systems
    // there; the job follows on ManageResponse and JobChanged, RomJobs). The location is the door's default.
    // A refusal is `importProblem`, a caption the page shows under the button; it never needs a toast.
    function startImport() {
        importing.begin(RomsManage.startImport({}))
    }

    // A drive came or went: what is plugged in now. A refusal belongs to the drive that was there.
    function setImportAvailable(available) {
        if (available !== importAvailable)
            importProblem = ""
        importAvailable = available
    }

    property int listCall: 0
    property int driveCall: 0

    // The last StartImport: its call, the request the shell's sheet is, and the outcome (RomRequest).
    property RomRequest importing: RomRequest { id: importRequest }

    function ofSystem(record) {
        return { id: record.id, name: record.name, entries: record.entries, bytes: record.bytes }
    }

    // What the system `id` is called: ListSystems names every one, the id while that has not come.
    function systemName(id) {
        return allSystems.find(s => s.id === id)?.name ?? id
    }

    function byName(a, b) {
        return Collator.compare(a.name, b.name)
    }

    function sortSystems(a, b) {
        return b.entries !== a.entries ? b.entries - a.entries : library.byName(a, b)
    }

    // Both lists, in the UI language's order.
    function arrange(all) {
        allSystems = all.slice().sort(library.byName)
        systems = all.slice().sort(library.sortSystems)
    }

    // The kit's LanguageLoader hears the change too: the lists wait until it has set the language's order.
    property Connections language: Connections {
        target: ThemeSource
        function onLanguageChanged() { Qt.callLater(() => library.arrange(library.allSystems)) }
    }

    property Connections door: Connections {
        target: RomsManage

        function onListSystemsFinished(call, status, systems) {
            if (call !== library.listCall)
                return
            library.status = status
            if (status !== "ok" && library.known)
                library.again.refused()
            if (status === "ok") {
                library.again.answered()
                const all = systems.map(library.ofSystem)
                // `empty` before `systems`: the Systems tab reads both when `systems` changes.
                library.games = all.reduce((sum, s) => sum + s.entries, 0)
                library.bytes = all.reduce((sum, s) => sum + s.bytes, 0)
                library.empty = library.games === 0
                library.arrange(all)
                library.known = true
                library.problem = ""
                library.phase = "ready"
            } else if (status === "not-allowed" || !library.known || library.problem !== "") {
                const phase = status === "not-allowed" ? "not-allowed" : "failed"
                library.allSystems = []
                library.systems = []
                library.games = 0
                library.bytes = 0
                library.empty = false
                library.problem = phase
                library.phase = phase
            }
            library.reloading = false
        }

        function onImportAvailableFinished(call, status, available) {
            if (call === library.driveCall && status === "ok")
                library.setImportAvailable(available)
        }

        function onImportAvailableChanged(available) {
            library.driveCall = 0     // the answer of a call still on its way is older than this
            library.setImportAvailable(available)
        }

        function onStartImportFinished(call, status, request) {
            library.importing.answer(call, status, request)
        }

        function onEntriesChanged() {
            library.settle.restart()
        }
    }

    property RomAgain again: RomAgain { onTriggered: library.reload() }

    property Timer settle: Timer {
        interval: 100
        onTriggered: library.reload()
    }

    Component.onCompleted: {
        reload()
        driveCall = RomsManage.importAvailable()
    }
}
