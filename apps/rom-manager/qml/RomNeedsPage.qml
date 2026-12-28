pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit

// The files that need a system, pushed over the Systems tab from its row (04 §5.6 "Files that need a system", "A copy of a game
// you have"; RUY-1872, RUY-2086; boards docs/design/rom-import-results): a list 1200 u wide of 112 u rows, first "All files", then
// every file (RomEntries, all pages); under it the footer: how many are chosen, Delete… and Choose a system, and one line: what
// the last answer said, else that not every file may be a game. List, footer and line are RomChoice's.
//
//   choosing       A chooses a row or leaves it out, on All files all of them. The buttons are dimmed while none is chosen, and
//                  then no key leads to them; else Right from any row, or Down from the last, goes to Choose a system, Left from
//                  there to Delete…, Up from either back to the row
//   a system       the app's one picker (RomSystemList) in a RomSheet; two or more files ask first (RomConfirmDialog, in the
//                  sheet's place, Cancel focused). RomFiling files them in calls of 500. B closes the picker while it works; the
//                  answer still comes to the page
//   after it       the filed files leave, and those that were gone. A "failed" one stays, chosen, with its reason; so do a copy
//                  of a game the system has ("duplicate") and a file that is not on a connected drive ("unavailable"). The focus goes
//                  to Choose a system when a file failed or was not there, or the call was refused, to Delete… when only copies are left over, else to the first file. A refusal ("busy") keeps what was
//                  not asked for chosen
//   Delete…        the shell's confirm card (RomRemoval, one for each 500 files)
//   none left      the page closes (`popRequested`), on the tile of the system the files went to (`library.landing`). When the
//                  last file went by something else, the page says that none is left
//
// Not an admin (`settings.notAdmin`, known only after a refusal): the rows are facts, both buttons are dimmed and the line says why.
// Little room (a large UI size, where not even one whole row and its peek fit under the title): the title gives way.
RomPage {
    id: page

    required property RomSettings settings

    title: qsTr("Needs a system")
    condition: library.problem !== "" ? library.problem : entries.problem !== "" ? entries.problem
        : entries.loaded && entries.list.length === 0 && !working && !removal.open ? "empty" : "ready"
    firstStop: rows.length > 0 ? choice.list : null           // while loading the tab pill has the focus
    onFirstStopChanged: focusStopChanged()
    reading: entries.call !== 0
    onRetried: entries.reload()
    headOpacity: choice.titleGoes ? 0 : 1
    hintShade: false                // the line under the footer stands just over the hint bar
    guard: leaveCard
    modal: sheet.shown || leaveCard.shown
    readyHints: {
        if (leaveCard.shown)
            return leaveCard.modalHints
        if (question.shown)
            return question.modalHints
        if (sheet.shown)
            return [{ action: "accept", text: qsTr("Select") },
                    systems.jumpHint,
                    { action: "back", text: qsTr("Close") }]
        return choice.hints
    }
    stateTexts: ({
        empty: { icon: "check_circle", sentence: qsTr("No files need a system."), buttonText: "", reason: "", note: "", caption: "" },
        failed: {
            sentence: qsTr("ROM Manager can't load these files."),
            detail: qsTr("Details: %1").arg(entries.problem !== "" ? entries.status : library.status)
        }
    })

    // ---- the files ----

    // The file the page opens on, by id ("" or one that is not there: the first).
    property string openOn: ""

    // The rows and the choice are RomChoice's: one row for All files, then one for each file ({ id, name, detail }), and the chosen
    // files by id.
    readonly property alias rows: choice.rows
    readonly property alias chosen: choice.chosen
    readonly property alias files: choice.files
    readonly property alias chosenCount: choice.chosenCount
    readonly property alias canAct: choice.canAct
    // The files the last answer kept: { reason, twin_title } by id, until the next system is chosen.
    property var notes: ({})

    function rowOf(entry) {
        return { id: entry.id, name: fileName(entry), detail: sizeText(entry) }
    }

    function filesText(n) {
        return qsTr("%Ln file(s)", "How many files", n)
    }

    // The list changed: the rows follow it (RomChoice). Not while a system is being given: the service changes the list call by call,
    // before it answers, and the page says it all at once when the answer is in (`filed`).
    function sync() {
        if (working)
            return
        const all = entries.list
        const total = all.reduce((sum, e) => sum + sizeOf(e), 0)
        choice.setRows(all.length === 0 ? [] : [{
            id: "", name: qsTr("All files"),
            detail: qsTr("%1 · %2", "All files: how many, then their size").arg(filesText(all.length)).arg(Format.bytes(total))
        }].concat(all.map(rowOf)))
        if (sheet.shown)
            followChoice()
    }

    // The chosen files changed under the open picker or its question (deleted or filed by something else): both speak of what is
    // left, and close when that is nothing.
    function followChoice() {
        if (chosenCount > 0) {
            picking = pickingNow()
            return
        }
        question.close()
        sheet.hide()
        choice.focusRow(choice.list.currentIndex)
    }

    function pickingNow() {
        return { count: chosenCount, name: rows.find(r => chosen[r.id])?.name ?? "" }
    }

    // What a file that was not filed says in place of its size.
    function noteOf(id) {
        const note = notes[id]
        switch (note?.reason) {
        case undefined: return null
        case "duplicate": return { text: twinSentence(note.twin_title ?? ""), color: Theme.warningText }
        case "unavailable": return { text: qsTr("Not on a connected drive."), color: Theme.warningText }
        default: return { text: wentWrong, color: Theme.errorText }
        }
    }

    // ---- focus ----

    function focusRow(index) {
        choice.focusRow(index)
    }

    // Where the focus goes when a system or Delete… was answered: `button`, or the first file. Not when the player left the page
    // for the tabs meanwhile.
    function land(button) {
        if (files === 0) {
            library.landing = filedUnder
            popRequested()
            return
        }
        if (!page.activeFocus)
            return
        if (button && canAct)
            button.forceActiveFocus()
        else
            focusRow(1)
    }

    // ---- a system for the chosen files ----

    readonly property bool working: filing.open
    // What the picker was opened for: how many files, and the name of the one.
    property var picking: ({ count: 0, name: "" })
    // The system the player picked, and the one files went to last.
    property var target: ({ id: "", name: "" })
    property string filedUnder: ""
    // What the last answer said: { filed, failed, away, copies, name, refusal, taken, deleted }; null when there is nothing to
    // say (`taken`: the refusal is what became of a Delete the door had taken).
    property var result: null

    readonly property string oneStays: qsTr("It can't be moved back to this list.")

    function openPicker() {
        if (removal.open) {
            Sfx.error()
            return
        }
        picking = pickingNow()
        sheet.show(choice.mainButton)
        Sfx.open()
        systems.openAt(library.lastSystem)
    }

    function pick(id, name) {
        if (working || chosenCount === 0)
            return
        target = { id: id, name: name }
        library.lastSystem = id
        if (picking.count > 1)
            question.open(null)
        else
            file()
    }

    function file() {
        notes = {}
        result = null
        filedUnder = ""
        asked = Object.keys(chosen)
        filing.begin(asked, target.id)
    }
    property var asked: []

    function filed(status) {
        const kept = {}
        for (const k of filing.kept) {
            if (k.reason !== "not-found")
                kept[k.id] = k
        }
        const open = new Set(filing.waiting)
        const reasons = Object.values(kept).map(k => k.reason)
        const copies = reasons.filter(r => r === "duplicate").length
        const away = reasons.filter(r => r === "unavailable").length
        const failed = reasons.length - copies - away
        if (filing.filed > 0)
            filedUnder = target.id
        notes = kept
        result = { filed: filing.filed, failed: failed, away: away, copies: copies, name: target.name, deleted: 0, refusal: status === "ok" ? "" : status }
        if (status === "not-allowed")
            settings.notAdmin = true
        sheet.hide()
        entries.drop(asked.filter(id => kept[id] === undefined && !open.has(id)))
        land(status !== "ok" || failed + away > 0 ? choice.mainButton : copies > 0 ? choice.secondButton : null)
    }

    // ---- deleting ----

    // How many files the running Delete… has taken, over its requests.
    property int deleted: 0

    function askDelete() {
        if (removal.open || working) {
            Sfx.error()
            return
        }
        result = null
        filedUnder = ""
        deleted = 0
        removal.begin(Object.keys(chosen))
    }

    // ---- the line under the footer ----

    // What it says, the parts in order: with too little room for all of them the first ones give way.
    readonly property var lineParts: {
        if (working)
            return [qsTr("Working…")]
        if (settings.notAdmin)
            return [qsTr("Only an admin can choose a system or delete files.")]
        if (result === null)
            return [resting]
        if (result.refusal !== "")
            return [requestCaption({ problem: result.refusal, taken: result.taken })]
        if (result.deleted > 0)
            return [qsTr("%Ln file(s) deleted.", "", result.deleted)]
        const parts = []
        if (result.filed > 0)
            parts.push(qsTr("%Ln game(s) added to %1.", "%1 is a system", result.filed).arg(result.name))
        if (result.failed > 0)
            parts.push(qsTr("%Ln file(s) were not added.", "", result.failed))
        if (result.away > 0)
            parts.push(qsTr("%Ln file(s) are not on a connected drive.", "", result.away))
        if (result.copies > 0)
            parts.push(result.copies === 1 ? qsTr("This file is a copy of a game you have.") : qsTr("%Ln file(s) are copies of games you have.", "", result.copies))
        return parts.length > 0 ? parts : [resting]
    }
    readonly property string resting: qsTr("Not every file here may be a game. Delete the ones you don't need.")
    readonly property color lineColor: working || settings.notAdmin || result === null ? Theme.text
        : result.refusal !== "" || result.failed > 0 ? Theme.errorText
        : result.away + result.copies > 0 ? Theme.warningText : Theme.text

    readonly property alias filing: filing
    readonly property alias removal: removal

    Component.onCompleted: sync()

    RomEntries {
        id: entries
        filter: ({ state: "needs-system" })
        all: true
        onListChanged: page.sync()
    }

    RomFiling {
        id: filing
        onFinished: status => page.filed(status)
    }

    RomRemoval {
        id: removal
        onRemoved: ids => {
            page.deleted += ids.length
            entries.drop(ids)
        }
        onFinished: status => {
            if (status === "not-allowed")
                page.settings.notAdmin = true
            const refusal = status === "ok" || status === "cancelled" ? "" : status
            if (refusal !== "" || page.deleted > 0)
                page.result = { filed: 0, failed: 0, away: 0, copies: 0, name: "", deleted: page.deleted, refusal: refusal, taken: removal.request.taken }
            page.land(status === "ok" ? null : choice.secondButton)
        }
    }

    RomChoice {
        id: choice
        anchors.fill: parent
        u: page.u
        prefix: "needs"
        listName: page.title
        headRoom: page.headRoom
        loaded: entries.loaded
        settled: page.settings.notAdmin
        busy: page.working
        openOn: page.openOn
        noteOf: page.noteOf
        secondText: qsTr("Delete…")
        secondButton.objectName: "needsDelete"
        mainText: qsTr("Choose a system")
        mainButton.objectName: "needsSystem"
        lineParts: page.lineParts
        lineColor: page.lineColor
        onSecondAccepted: page.askDelete()
        onMainAccepted: page.openPicker()
    }

    // ---- the picker and its question, in the frame's layer over everything ----

    RomSheet {
        id: sheet
        objectName: "needsSheet"
        parent: page.overlay ?? page
        anchors.fill: parent
        u: page.u
        prefix: "needs"
        covered: question.shown
        title: qsTr("Which system is it?")
        file: page.picking.count === 1 ? page.picking.name : page.filesText(page.picking.count)
        sub: page.picking.count === 1 ? qsTr("This file has no system yet. Pick the one it belongs to.") : qsTr("Pick the one these files all belong to.")
        // Two files or more are asked first, and the question says it.
        warning: page.picking.count === 1 ? page.oneStays : ""
        working: page.working
        wanted: systems.wanted
        listHeight: systems.height

        RomSystemList {
            id: systems
            objectName: "needsSystems"
            width: parent.width
            u: page.u
            room: sheet.room
            held: page.library.heldSystems
            all: page.library.allSystems
            onPicked: (id, name) => page.pick(id, name)
        }

        Keys.onPressed: event => {
            if (BackKey.isBackOrBackspace(event.key)) {
                ControlState.once(event, () => {
                    Sfx.back()
                    sheet.hide()
                })
            }
        }
    }

    RomConfirmDialog {
        id: question
        objectName: "needsQuestion"
        parent: page.overlay ?? page
        anchors.fill: parent
        u: page.u
        z: 1
        scrimShown: false               // the sheet's own stays
        primary: true
        detail: page.picking.count === 1 ? page.oneStays : qsTr("They can't be moved back to this list.")
        title: qsTr("Add %Ln file(s) to %1?", "%1 is a system", page.picking.count).arg(page.target.name)
        safeText: qsTr("Cancel")
        backText: qsTr("Cancel")
        confirmText: qsTr("Add", "Adds the chosen files to a system")
        onDeclined: systems.openAt(page.target.id)
        onConfirmed: {
            systems.openAt(page.target.id)
            page.file()
        }
    }

    RomLeaveCard {
        id: leaveCard
        objectName: "needsLeave"
        parent: page.overlay ?? page
        anchors.fill: parent
        u: page.u
        list: choice
        detail: qsTr("%Ln file(s) chosen. If you leave, this choice is lost.", "", said)
    }
}
