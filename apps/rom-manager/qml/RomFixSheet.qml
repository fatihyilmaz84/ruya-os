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
// Every choice is exactly one `FixMatch` key: a candidate `match`, a system `system`, an own title `title`. A refused call (Candidates
// or FixMatch) is `problem`, the status word, and `caption` (the page's words for it: its one refusal table) is drawn under the
// rows; the sheet stays open. `ok` closes it; the page reads the entry again when EntriesChanged names it. Back closes it and the
// focus returns to what had it. Only the newest call of each kind counts.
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
    // The `fix` map of the last FixMatch call: one key, as the door takes it (the tests read it).
    property var lastFix: ({})
    // What the text entry is for: "search" or "title".
    property string entryFor: "search"
    // The player moved the focus: an answer coming late no longer takes it away.
    property bool moved: false

    readonly property bool needsSystem: (record.system ?? "") === ""
    readonly property int visibleRows: 6
    readonly property alias entry: textEntry
    readonly property alias list: rowList
    readonly property real pad: Theme.spaceXl * u

    readonly property var rows: {
        if (mode === "system")
            return systems.map(s => ({ kind: "pick", id: s.id, name: s.name }))
        const out = [{ kind: "search" }]
        for (const c of candidates)
            out.push({ kind: "candidate", c: c })
        if (candidates.length === 0 && answered)
            out.push({ kind: "none" })
        out.push({ kind: "system" }, { kind: "title" })
        return out
    }

    readonly property var modalHints: textEntry.shown ? textEntry.entryHints
        : [{ action: "accept", text: qsTr("Select") }, { action: "back", text: qsTr("Close") }]

    function open() {
        returnTo = Window.activeFocusItem
        mode = needsSystem ? "system" : "match"
        query = ""
        candidates = []
        answered = false
        problem = ""
        moved = false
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
        candidatesCall = RomsManage.candidates(entryId, text)
    }

    // One FixMatch key: `fix` is { match }, { system } or { title } and nothing else. One call at a time.
    function send(fix) {
        if (fixCall !== 0)
            return
        problem = ""
        lastFix = fix
        fixCall = RomsManage.fixMatch(entryId, fix)
    }

    function choose(row) {
        if (row.kind === "search") {
            openEntry("search")
        } else if (row.kind === "candidate") {
            send({ match: row.c.match })
        } else if (row.kind === "system") {
            mode = "system"
            moved = false
            settle()
        } else if (row.kind === "title") {
            openEntry("title")
        } else if (row.kind === "pick") {
            send({ system: row.id })
        }
    }

    function openEntry(which) {
        entryFor = which
        textEntry.open(which === "search" ? qsTr("Search by title") : qsTr("Your own title"),
                       which === "search" ? query : (record.title ?? ""), { maxLength: 64 })     // 64 characters stay under the door's 256 bytes
    }

    // The row the focus opens on: the first candidate (Search when there is none), the entry's own system in the system list.
    function firstStop() {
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
            if (call !== sheet.fixCall)
                return
            sheet.fixCall = 0
            if (status === "ok")
                sheet.close()
            else
                sheet.problem = status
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

        Text {
            objectName: "fixCaption"
            width: parent.width
            visible: sheet.caption !== "" && sheet.problem !== ""
            wrapMode: Text.Wrap
            text: sheet.caption
            color: Theme.errorText
            font.pixelSize: Theme.typeCaption * sheet.u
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
            ControlState.once(event, () => {
                if (sheet.fixCall !== 0)        // a FixMatch call is open: closing now would lose its refusal
                    return
                Sfx.back()
                sheet.close()
            })
            return
        }
        if (event.key === Qt.Key_Down)
            sheet.step(1)
        else if (event.key === Qt.Key_Up)
            sheet.step(-1)
        event.accepted = true
    }
}
