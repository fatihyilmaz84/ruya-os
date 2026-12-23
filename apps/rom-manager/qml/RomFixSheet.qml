pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit
import RuyaPlatform

// Fix match (04 §5.6 "Fix match", RUY-1614, RM-2b): the sheet the game page's Fix match… opens (RomSheet: the glass sheet, its
// texts, the line under the list). Its rows are two-line `SettingRow`s `spaceS` apart, six visible at most, the rest scrolling by
// whole rows with the edge row at `peekOpacity`. Hosted in the frame's layer over everything (`RomPage.overlay`) and built on
// its first opening.
//
//   match          Search by title (A opens the platform's text entry, the kit's TextEntry; the value is the query), the candidates
//                  (title, "Europe · Super Nintendo"; `check_circle` filled on the entry's current match; the focus opens on the
//                  first), "Choose another system…", "Use my own title…". No candidate: the message "No game matches that. Try
//                  fewer words." in place of the candidates, and the focus on Search
//   system         the app's system picker (RomSystemList), for an entry with no system ("Which system is it?" and why) and for
//                  Choose another system…; the focus starts on the system last chosen on this visit to the app
//
// Every choice is exactly one call: a candidate FixMatch `match`, an own title FixMatch `title`, a system SetSystem with this entry
// alone (an entry it kept is refused for that reason; a "duplicate" names the game the player has, `twinTitle`). A refused call
// (Candidates, FixMatch or SetSystem) is `problem`, the status word, and `refusal` (the page's words for it: its one refusal table)
// is drawn under the rows; the sheet stays open. While a call is open the same line says "Working…": a second A on a row then does
// nothing, and the player sees why. `ok` closes it; the page reads the entry again when EntriesChanged names it. Back goes one
// level up: the system list that Choose another system… opened returns to the candidates (the focus on that row), anywhere else
// it closes the sheet and the focus returns to what had it (a choice's call that is open holds Back until it is answered). Only
// the newest call of each kind counts.
//
//   open()        opens it for the entry (the owner binds `entryId`, `record`, `library`)
//   close()       closes it
//   shown, problem, mode, query, candidates   its state (tests and the owner read them)
//   modalHints    what the hint bar says while it is open (the keyboard's while the text entry is)
RomSheet {
    id: sheet

    required property string entryId
    // The entry's ManageEntry: its `system`, `match` and `title`.
    property var record: ({})
    // The app's library: its systems, and the one last chosen.
    required property RomLibrary library
    // A system's name for its id (the page's: ListSystems holds it), the id while unknown.
    property var systemName: id => id
    // The file the match is for, under the title.
    property string fileName: ""
    // The words of `problem`: the page's one refusal table, bound by the owner.
    property string refusal: ""
    // The game this file is a copy of, while `problem` is "duplicate".
    property string twinTitle: ""

    // "match" or "system".
    property string mode: "match"
    // The last query asked ("" = the best guesses).
    property string query: ""
    // The last answer of Candidates, and whether one has come: the empty message waits for it.
    property var candidates: []
    property bool answered: false
    // The status word of the last refused call, "" when none.
    property string problem: ""
    // The newest call of each kind, 0 while none is open.
    property int candidatesCall: 0
    property int fixCall: 0
    // The last choice: { match }, { system } or { title } (the tests read it).
    property var lastFix: ({})
    // What the text entry is for: "search" or "title".
    property string entryFor: "search"
    // The player moved the focus: an answer coming late no longer takes it away.
    property bool moved: false
    // The kind of row the focus lands on when the list is settled (Back from the system list: the row that opened it), else "".
    property string landOn: ""

    readonly property bool needsSystem: (record.system ?? "") === ""
    readonly property int mostRows: 6
    readonly property int visibleRows: Math.max(1, Math.min(mostRows, Math.floor((room + Theme.spaceS * u) / rowList.rowStep)))
    readonly property alias entry: textEntry
    readonly property alias list: rowList
    readonly property alias systemList: systemPicker

    prefix: "fix"
    title: mode === "system" ? qsTr("Which system is it?") : qsTr("Fix match")
    file: fileName
    sub: needsSystem && mode === "system" ? qsTr("This file has no system yet. Pick the one it belongs to.") : ""
    working: busy && problem === ""
    caption: problem !== "" ? refusal : ""
    wanted: mode === "system" ? systemPicker.wanted : mostRows * rowList.rowStep - Theme.spaceS * u
    listHeight: mode === "system" ? systemPicker.height : rowList.height

    readonly property var rows: {
        const out = [{ kind: "search" }]
        for (const c of candidates)
            out.push({ kind: "candidate", c: c })
        if (candidates.length === 0 && answered)
            out.push({ kind: "none" })
        out.push({ kind: "system" }, { kind: "title" })
        return out
    }

    // Back from this list returns to the candidates (the system list Choose another system… opened) instead of closing.
    readonly property bool backGoesUp: mode === "system" && !needsSystem
    readonly property bool busy: candidatesCall !== 0 || fixCall !== 0

    readonly property var modalHints: textEntry.shown ? textEntry.entryHints
        : [{ action: "accept", text: qsTr("Select") }].concat(
            mode === "system" ? [{ actions: ["tabPrev", "tabNext"], text: qsTr("Jump", "The hint for LB and RB in the list of systems: to the next group or letter") }] : [],
            [{ action: "back", text: backGoesUp ? qsTr("Back") : qsTr("Close") }])

    function open() {
        mode = needsSystem ? "system" : "match"
        query = ""
        candidates = []
        answered = false
        problem = ""
        moved = false
        landOn = ""
        show(Window.activeFocusItem)
        Sfx.open()
        if (mode === "match") {
            settle()
            ask("")
        } else {
            systemPicker.openAt(library.lastSystem)
        }
    }

    function close() {
        if (!shown)
            return
        candidatesCall = 0
        fixCall = 0
        hide()
    }

    function ask(text) {
        query = text
        problem = ""
        moved = false
        landOn = ""
        candidatesCall = RomsManage.candidates(entryId, text)
    }

    // One choice: `fix` is { match }, { system } or { title } and nothing else. One call at a time.
    function send(fix) {
        if (fixCall !== 0)
            return
        problem = ""
        twinTitle = ""
        lastFix = fix
        fixCall = fix.system !== undefined ? RomsManage.setSystem([entryId], fix.system) : RomsManage.fixMatch(entryId, fix)
    }

    // The answer to the choice's call.
    function answer(call, status) {
        if (call !== fixCall)
            return
        fixCall = 0
        if (status === "ok")
            close()
        else
            problem = status
    }

    function choose(row) {
        if (row.kind === "search") {
            openEntry("search")
        } else if (row.kind === "candidate") {
            send({ match: row.c.match })
        } else if (row.kind === "system") {
            mode = "system"
            problem = ""
            systemPicker.openAt(library.lastSystem)
        } else if (row.kind === "title") {
            openEntry("title")
        }
    }

    // Back: one level up. A choice's call that is open holds it (closing now would lose its refusal).
    function back() {
        if (fixCall !== 0)
            return
        Sfx.back()
        if (!backGoesUp) {
            close()
            return
        }
        mode = "match"
        problem = ""
        moved = false
        landOn = "system"
        settle()
    }

    // An empty search is allowed: it asks for the best guesses again (the only way back to them after a search).
    function openEntry(which) {
        entryFor = which
        textEntry.open(which === "search" ? qsTr("Search by title") : qsTr("Your own title"),
                       which === "search" ? query : (record.title ?? ""),
                       { maxLength: 64, allowEmpty: which === "search" })     // 64 characters stay under the door's 256 bytes
    }

    // The row the focus opens on: the row the player came back from, else the first candidate (Search when there is none).
    function firstStop() {
        if (landOn !== "") {
            const at = rows.findIndex(r => r.kind === landOn)
            if (at >= 0)
                return at
        }
        return candidates.length > 0 ? 1 : 0
    }

    function focusRow(i) {
        rowList.currentIndex = i
        rowList.positionViewAtIndex(i, ListView.Contain)
        rowList.currentItem?.forceActiveFocus()
    }

    // The list was filled or changed: the focus goes to its first stop unless the player has moved it.
    function settle() {
        Qt.callLater(() => {
            if (shown && mode === "match" && !moved && !textEntry.shown)
                focusRow(firstStop())
        })
    }
    onRowsChanged: settle()

    // Up and Down over the rows, never onto the message.
    function step(dir) {
        let i = rowList.currentIndex + dir
        while (i >= 0 && i < rows.length && rows[i].kind === "none")
            i += dir
        if (i < 0 || i >= rows.length)
            return
        moved = true
        Sfx.navigate()
        focusRow(i)
    }

    Connections {
        target: RomsManage

        function onCandidatesFinished(call, status, list) {
            if (call !== sheet.candidatesCall)
                return
            sheet.candidatesCall = 0
            if (status === "ok") {
                sheet.candidates = list
                sheet.answered = true
            } else {
                sheet.problem = status
            }
        }

        function onFixMatchFinished(call, status) {
            sheet.answer(call, status)
        }

        function onSetSystemFinished(call, status, kept) {
            if (call === sheet.fixCall && kept.length > 0)
                sheet.twinTitle = kept[0].twin_title ?? ""
            sheet.answer(call, kept.length > 0 ? kept[0].reason : status)
        }
    }

    RomSystemList {
        id: systemPicker
        objectName: "fixSystems"
        visible: sheet.mode === "system"
        enabled: visible
        width: parent.width
        u: sheet.u
        room: sheet.room
        held: sheet.library.heldSystems
        all: sheet.library.allSystems
        own: sheet.record.system ?? ""
        onPicked: id => {
            if (sheet.fixCall !== 0)
                return
            sheet.library.lastSystem = id
            sheet.send({ system: id })
        }
    }

    ListView {
        id: rowList
        objectName: "fixList"
        visible: sheet.mode === "match"
        Accessible.role: Accessible.List
        Accessible.name: qsTr("Fix match")
        width: parent.width
        readonly property real rowStep: (Theme.rowHeight + Theme.spaceS) * sheet.u
        // The first and the last row in view: the edge rows with more beyond them are drawn at `peekOpacity`.
        readonly property int firstShown: Math.round(contentY / rowStep)
        readonly property int lastShown: Math.min(count - 1, firstShown + sheet.visibleRows - 1)
        height: Math.max(1, Math.min(count, sheet.visibleRows)) * rowStep - Theme.spaceS * sheet.u
        clip: true
        interactive: false
        spacing: Theme.spaceS * sheet.u
        model: sheet.rows
        currentIndex: 0

        delegate: SettingRow {
            id: row
            required property int index
            required property var modelData
            readonly property string role: modelData.kind
            readonly property bool peeks: !activeFocus
                && ((rowList.firstShown > 0 && index === rowList.firstShown) || (rowList.lastShown < rowList.count - 1 && index === rowList.lastShown))
            objectName: "fixRow_" + index
            width: rowList.width
            height: Theme.rowHeight * sheet.u
            opacity: peeks ? Theme.peekOpacity : 1
            u: sheet.u
            kind: role === "candidate" ? "item" : role === "none" ? "info" : "page"
            enabled: role !== "none"
            current: role === "candidate" && (sheet.record.match ?? "") !== "" && modelData.c.match === sheet.record.match
            label: role === "search" ? qsTr("Search by title")
                : role === "candidate" ? modelData.c.title
                : role === "none" ? qsTr("No game matches that. Try fewer words.")
                : role === "system" ? qsTr("Choose another system…")
                : qsTr("Use my own title…")
            detail: role === "search" ? qsTr("Type part of the game's name")
                : role === "candidate" ? sheet.candidateDetail(modelData.c)
                : ""
            value: role === "search" ? sheet.query : ""
            onActivated: {
                rowList.currentIndex = row.index
                sheet.choose(row.modelData)
            }
            onActiveFocusChanged: {
                if (activeFocus)
                    rowList.currentIndex = row.index
            }
        }
    }

    // "Europe · Super Nintendo": the candidate's region (when known) and its system's name.
    function candidateDetail(c) {
        const system = systemName(c.system)
        const region = c.region ?? ""
        return region !== "" ? qsTr("%1 · %2", "A candidate's second line: its region, then its system").arg(region).arg(system) : system
    }

    TextEntry {
        id: textEntry
        parent: sheet
        objectName: "fixEntry"
        anchors.fill: parent
        u: sheet.u
        onAccepted: text => {
            if (sheet.entryFor === "search")
                sheet.ask(text)
            else
                sheet.send({ title: text })
        }
    }

    // Modal: every key stops here (a row takes its own Accept first).
    Keys.onPressed: event => {
        if (BackKey.isBackOrBackspace(event.key)) {
            ControlState.once(event, sheet.back)
            return
        }
        if (mode === "match" && event.key === Qt.Key_Down)
            sheet.step(1)
        else if (mode === "match" && event.key === Qt.Key_Up)
            sheet.step(-1)
        event.accepted = true
    }
}
