pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit
import RuyaPlatform

// Fix match (04 §5.6 "Fix match", RUY-1614, RM-2b): the sheet the game page's Fix match… opens. A `GlassSheet` 996 wide, centred
// (x 462 of 1920), top 120, padding `spaceXl`, over the scrim; the title `typeTitle` DemiBold, the file's name `typeBody`, then two-line
// `SettingRow`s 900 wide `spaceS` apart, six visible, the rest scrolling by whole rows with the edge row at `peekOpacity`. Modal:
// it takes every key. Hosted in the frame's layer over everything (`RomPage.overlay`) and built on its first opening.
//
//   rows (match)   Search by title (A opens the platform's text entry, the kit's TextEntry; the value is the query), the candidates
//                  (title, "Europe · Super Nintendo"; `check_circle` filled on the entry's current match; the focus opens on the
//                  first), "Choose another system…", "Use my own title…". No candidate: the message "No game matches that. Try
//                  fewer words." in place of the candidates, and the focus on Search
//   rows (system)  one row per system (the current one marked), for an entry with no system ("Which system is it?" and why) and for
//                  Choose another system…
//
// Every choice is exactly one call: a candidate FixMatch `match`, an own title FixMatch `title`, a system SetSystem with this entry
// alone (an entry it kept is refused for that reason). A refused call (Candidates, FixMatch or SetSystem) is `problem`, the status word, and `caption` (the page's words for it: its one refusal table) is drawn under the
// rows; the sheet stays open. While a call is open the same line under the rows says "Working…" (the line is always reserved, so
// the sheet keeps its height: a second A on a row then does nothing, and the player sees why). `ok` closes it; the page reads the
// entry again when EntriesChanged names it. Back goes one level up: the system list that Choose another system… opened returns
// to the candidates (the focus on that row), anywhere else it closes the sheet and the focus returns to what had it (a choice's
// call that is open holds Back until it is answered). Only the newest call of each kind counts.
//
//   open()        opens it for the entry (the owner binds `entryId`, `record`, `systems`)
//   close()       closes it
//   shown, problem, mode, query, candidates   its state (tests and the owner read them)
//   modalHints    what the hint bar says while it is open (the keyboard's while the text entry is)
FocusScope {
    id: sheet

    property real u: 1
    property bool shown: false
    property Item returnTo: null

    required property string entryId
    // The entry's ManageEntry: its `system`, `match` and `title`.
    property var record: ({})
    // ListSystems' records: { id, name }.
    property var systems: []
    // A system's name for its id (the page's: ListSystems holds it), the id while unknown.
    property var systemName: id => id
    // The file the match is for, under the title.
    property string fileName: ""
    // The words of `problem`: the page's one refusal table, bound by the owner.
    property string caption: ""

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
    readonly property int visibleRows: 6
    readonly property alias entry: textEntry
    readonly property alias list: rowList
    readonly property real pad: Theme.spaceXl * u

    readonly property var rows: {
        if (mode === "system")
            return systems.length > 0 ? systems.map(s => ({ kind: "pick", id: s.id, name: s.name })) : [{ kind: "none" }]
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
        : [{ action: "accept", text: qsTr("Select") }, { action: "back", text: backGoesUp ? qsTr("Back") : qsTr("Close") }]

    function open() {
        returnTo = Window.activeFocusItem
        mode = needsSystem ? "system" : "match"
        query = ""
        candidates = []
        answered = false
        problem = ""
        moved = false
        landOn = ""
        shown = true
        sheet.forceActiveFocus()
        settle()
        Sfx.open()
        if (mode === "match")
            ask("")
    }

    function close() {
        if (!shown)
            return
        shown = false
        candidatesCall = 0
        fixCall = 0
        const target = returnTo
        returnTo = null
        if (target && target.visible && target.enabled)
            target.forceActiveFocus()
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
            moved = false
            landOn = ""
            settle()
        } else if (row.kind === "title") {
            openEntry("title")
        } else if (row.kind === "pick") {
            send({ system: row.id })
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

    // The row the focus opens on: the row the player came back from, else the first candidate (Search when there is none), the
    // entry's own system in the system list.
    function firstStop() {
        if (landOn !== "") {
            const at = rows.findIndex(r => r.kind === landOn)
            if (at >= 0)
                return at
        }
        if (mode === "system") {
            const own = rows.findIndex(r => r.id === record.system)
            return Math.max(0, own)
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
            if (shown && !moved && !textEntry.shown)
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
            sheet.answer(call, kept.length > 0 ? kept[0].reason : status)
        }
    }

    visible: opacity > 0
    opacity: shown ? 1 : 0
    enabled: shown
    Behavior on opacity { NumberAnimation { duration: Theme.overlayMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap } }

    Rectangle {
        anchors.fill: parent
        color: Theme.scrim
    }

    GlassSheet {
        id: panel
        objectName: "fixSheetPanel"
        x: (sheet.width - width) / 2
        y: 120 * sheet.u        // token-ok: component-local, 04 §5.6 "Fix match" (the sheet's top)
        width: 996 * sheet.u    // token-ok: component-local, 04 §5.6 "Fix match"
        height: content.height + 2 * sheet.pad
        u: sheet.u
        shown: sheet.shown
    }

    Column {
        id: content
        x: panel.x + sheet.pad
        y: panel.y + sheet.pad
        width: panel.width - 2 * sheet.pad
        spacing: Theme.spaceM * sheet.u

        Column {
            width: parent.width

            Text {
                objectName: "fixTitle"
                width: parent.width
                elide: Text.ElideRight
                maximumLineCount: 1
                text: sheet.mode === "system" ? qsTr("Which system is it?") : qsTr("Fix match")
                color: Theme.text
                font.pixelSize: Theme.typeTitle * sheet.u
                font.weight: Theme.weightDemiBold
            }
            Text {
                objectName: "fixFile"
                width: parent.width
                textFormat: Text.PlainText      // a file's own name
                elide: Text.ElideMiddle
                maximumLineCount: 1
                text: sheet.fileName
                color: Theme.text
                font.pixelSize: Theme.typeBody * sheet.u
            }
            Text {
                objectName: "fixSub"
                width: parent.width
                visible: sheet.needsSystem && sheet.mode === "system"
                topPadding: visible ? Theme.spaceXs * sheet.u : 0
                wrapMode: Text.Wrap
                text: qsTr("This file has no system yet. Pick the one it belongs to.")
                color: Theme.text        // on the sheet's glass: text, never textDim (04 §2)
                font.pixelSize: Theme.typeCaption * sheet.u
            }
        }

        ListView {
            id: rowList
            objectName: "fixList"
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
                kind: role === "candidate" || role === "pick" ? "item" : role === "none" ? "info" : "page"
                enabled: role !== "none"
                current: role === "candidate" ? (sheet.record.match ?? "") !== "" && modelData.c.match === sheet.record.match
                    : role === "pick" && modelData.id === sheet.record.system
                label: role === "search" ? qsTr("Search by title")
                    : role === "candidate" ? modelData.c.title
                    : role === "pick" ? modelData.name
                    : role === "none" ? (sheet.mode === "system" ? qsTr("No systems yet.") : qsTr("No game matches that. Try fewer words."))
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

        // One line under the rows, always reserved so the sheet keeps its height: "Working…" while a call is open, the refusal's
        // caption (which may wrap) when one was refused. Never both: a new call clears the refusal.
        Item {
            objectName: "fixStatus"
            width: parent.width
            height: Math.max(working.implicitHeight, caption.visible ? caption.implicitHeight : 0)

            Text {
                id: working
                objectName: "fixWorking"
                width: parent.width
                visible: sheet.busy && sheet.problem === ""
                elide: Text.ElideRight
                maximumLineCount: 1
                text: qsTr("Working…")
                color: Theme.text
                font.pixelSize: Theme.typeCaption * sheet.u
            }

            Text {
                id: caption
                objectName: "fixCaption"
                width: parent.width
                visible: sheet.caption !== "" && sheet.problem !== ""
                wrapMode: Text.Wrap
                text: sheet.caption
                color: Theme.errorText
                font.pixelSize: Theme.typeCaption * sheet.u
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
        if (event.key === Qt.Key_Down)
            sheet.step(1)
        else if (event.key === Qt.Key_Up)
            sheet.step(-1)
        event.accepted = true
    }
}
