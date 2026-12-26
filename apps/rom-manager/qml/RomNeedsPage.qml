pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit

// The files that need a system, pushed over the Systems tab from its row (04 §5.6 "Files that need a system", "A copy of a game
// you have"; RUY-1872, RUY-2086; boards docs/design/rom-import-results): a list 1200 u wide of 112 u rows, first "All files", then
// every file (RomEntries, all pages); under it the footer: how many are chosen, Delete… and Choose a system, and one line: what
// the last answer said, else that not every file may be a game.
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
    firstStop: rows.length > 0 ? list : null           // while loading the tab pill has the focus
    onFirstStopChanged: focusStopChanged()
    reading: entries.call !== 0
    onRetried: entries.reload()
    headOpacity: titleGoes ? 0 : 1
    hintShade: false                // the line under the footer stands just over the hint bar
    modal: sheet.shown
    readyHints: {
        if (question.shown)
            return question.modalHints
        if (sheet.shown)
            return [{ action: "accept", text: qsTr("Select") },
                    { actions: ["tabPrev", "tabNext"], text: qsTr("Jump", "The hint for LB and RB in the list of systems: to the next group or letter") },
                    { action: "back", text: qsTr("Close") }]
        if (deleteButton.activeFocus || systemButton.activeFocus)
            return [{ action: "accept", text: qsTr("Select") }]
        if (!list.activeFocus || rows.length === 0 || settings.notAdmin || working)
            return []
        return [{ action: "accept", text: isChosen(list.currentIndex) ? qsTr("Leave out", "A hint: the file is no longer chosen")
                                                                      : qsTr("Choose", "A hint: choose the file") }]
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

    // One row for All files, then one for each file: { id, name, detail }.
    property var rows: []
    // The chosen files, by id.
    property var chosen: ({})
    readonly property int files: Math.max(0, rows.length - 1)
    readonly property int chosenCount: Object.keys(chosen).length
    readonly property bool canAct: chosenCount > 0 && !settings.notAdmin
    // The files the last answer kept: { reason, twin_title } by id, until the next system is chosen.
    property var notes: ({})

    function sizeOf(entry) {
        return entry.members.reduce((sum, m) => sum + m.size, 0)
    }

    function rowOf(entry) {
        const size = Format.bytes(sizeOf(entry))
        return {
            id: entry.id,
            name: entry.discs > 1 || entry.members.length === 0 ? entry.title : baseName(entry.members[0].name),
            detail: entry.discs > 1 ? qsTr("%1 · %2", "A file's second line: its discs, then its size")
                                          .arg(qsTr("%n disc(s)", "A game card's second line: how many discs the set has", entry.discs)).arg(size)
                                    : size
        }
    }

    function filesText(n) {
        return qsTr("%Ln file(s)", "How many files", n)
    }

    // The list changed: the rows follow it, what is gone is no longer chosen, and the focus stays on its row (the row that now
    // stands in its place, when it went). Not while a system is being given: the service changes the list call by call, before it
    // answers, and the page says it all at once when the answer is in (`filed`).
    function sync() {
        if (working)
            return
        const onList = list.activeFocus
        const onButton = deleteButton.activeFocus || systemButton.activeFocus
        const at = list.currentIndex
        const id = rows[at]?.id ?? ""
        const top = list.firstRow
        const first = rows.length === 0
        const all = entries.list
        const total = all.reduce((sum, e) => sum + sizeOf(e), 0)
        rows = all.length === 0 ? [] : [{
            id: "", name: qsTr("All files"),
            detail: qsTr("%1 · %2", "All files: how many, then their size").arg(filesText(all.length)).arg(Format.bytes(total))
        }].concat(all.map(rowOf))
        keepChosen(new Set(all.map(e => e.id)))
        if (rows.length === 0) {
            if (sheet.shown)
                followChoice()
            return
        }
        const wanted = first ? openOn : id
        const same = wanted === "" ? -1 : rows.findIndex(r => r.id === wanted)
        list.firstRow = first ? 0 : Math.min(top, rows.length - 1)
        list.currentIndex = same >= 0 ? same : first ? (titleGoes ? 0 : 1) : Math.min(at, rows.length - 1)
        list.keepInView()
        if (sheet.shown)
            followChoice()
        if (onList || (onButton && !canAct))
            focusRow(list.currentIndex)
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
        focusRow(list.currentIndex)
    }

    function pickingNow() {
        return { count: chosenCount, name: rows.find(r => chosen[r.id])?.name ?? "" }
    }

    function keepChosen(ids) {
        const left = {}
        for (const id of Object.keys(chosen)) {
            if (ids.has(id))
                left[id] = true
        }
        chosen = left
    }

    function isChosen(index) {
        return index === 0 ? files > 0 && chosenCount === files : chosen[rows[index]?.id] === true
    }

    function toggle(index) {
        if (settings.notAdmin || working)
            return
        const on = !isChosen(index)
        const next = index === 0 ? {} : Object.assign({}, chosen)
        if (index === 0 && on)
            rows.slice(1).forEach(r => { next[r.id] = true })
        else if (index > 0 && on)
            next[rows[index].id] = true
        else if (index > 0)
            delete next[rows[index].id]
        chosen = next
    }

    // ---- focus ----

    function focusRow(index) {
        list.currentIndex = index
        list.forceLayout()
        list.currentItem?.forceActiveFocus()
    }

    function focusButton(button) {
        Sfx.navigate()
        button.forceActiveFocus()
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
    // What the last answer said: { filed, failed, away, copies, name, refusal, deleted }; null when there is nothing to say.
    property var result: null

    readonly property string oneStays: qsTr("It can't be moved back to this list.")

    function openPicker() {
        if (removal.open) {
            Sfx.error()
            return
        }
        picking = pickingNow()
        sheet.show(systemButton)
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
        land(status !== "ok" || failed + away > 0 ? systemButton : copies > 0 ? deleteButton : null)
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
            return [refusalCaption(result.refusal)]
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

    // ---- geometry ----
    readonly property real gap: Theme.spaceS * u
    readonly property real rowHeight: 112 * u        // token-ok: a row with a second line, 04 §5 "Setting rows"
    readonly property real peek: 48 * u              // token-ok: component-local, 04 §5.6 (the ROM Manager's list peek)
    readonly property real underList: gap + footer.height + gap + line.height
    readonly property bool titleGoes: height - underList < rowHeight + peek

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
                page.result = { filed: 0, failed: 0, away: 0, copies: 0, name: "", deleted: page.deleted, refusal: refusal }
            page.land(status === "ok" ? null : deleteButton)
        }
    }

    Item {
        id: body
        // Little room: from just under the tab bar.
        y: page.titleGoes ? page.gap - page.headRoom : 0
        width: Math.min(1200 * page.u, parent.width)      // token-ok: component-local, 04 §5.6 "Files that need a system"
        height: parent.height - y

        WholeRowsList {
            id: list
            objectName: "needsList"
            Accessible.role: Accessible.List
            Accessible.name: page.title
            focus: true
            width: parent.width
            rowHeight: page.rowHeight
            spacing: page.gap
            peek: page.peek
            room: body.height - page.underList
            shown: true
            model: page.rows.length

            delegate: SettingRow {
                id: row

                required property int index
                readonly property var file: page.rows[index] ?? ({ id: "", name: "", detail: "" })
                readonly property string reason: page.notes[file.id]?.reason ?? ""

                objectName: "needsRow_" + index
                width: ListView.view.width
                height: page.rowHeight
                cornerRadius: Theme.rowHeight * page.u / 2
                u: page.u
                // Without an admin's rights a row is a fact: A does nothing. It keeps its look.
                kind: page.settings.notAdmin ? "info" : "item"
                flat: false
                current: page.isChosen(index)
                labelWeight: Font.Normal
                label: file.name
                labelElide: Text.ElideMiddle
                detail: reason === "" ? file.detail : reason === "duplicate" ? page.twinSentence(page.notes[file.id].twin_title ?? "")
                    : reason === "unavailable" ? qsTr("Not on a connected drive.") : page.wentWrong
                detailColor: reason === "" ? Theme.text : reason === "duplicate" || reason === "unavailable" ? Theme.warningText : Theme.errorText
                opacity: index === list.peekIndex && !activeFocus ? Theme.peekOpacity : 1
                onActivated: page.toggle(index)
                onActiveFocusChanged: {
                    if (activeFocus)
                        list.currentIndex = index
                }
            }

            // The room is known, or another one: the rows before the current one are shown as far as they fit.
            onFullRowsChanged: {
                firstRow = Math.max(0, currentIndex - fullRows + 1)
                keepInView()
            }
            // The page got the focus back (Try again was answered): it is the row's.
            onActiveFocusChanged: {
                if (activeFocus && currentItem && !currentItem.activeFocus)
                    currentItem.forceActiveFocus()
            }

            Keys.onPressed: event => {
                if (event.key === Qt.Key_Down) {
                    event.accepted = true
                    if (currentIndex < count - 1) {
                        Sfx.navigate()
                        page.focusRow(currentIndex + 1)
                    } else if (page.canAct) {
                        page.focusButton(systemButton)
                    }
                } else if (event.key === Qt.Key_Up && currentIndex > 0) {
                    event.accepted = true
                    Sfx.navigate()
                    page.focusRow(currentIndex - 1)
                } else if (event.key === Qt.Key_Right) {
                    event.accepted = true
                    if (page.canAct)
                        page.focusButton(systemButton)
                }
            }
        }

        Item {
            id: footer
            objectName: "needsFooter"
            visible: entries.loaded
            y: list.height + page.gap
            width: parent.width
            height: Theme.rowHeight * page.u

            readonly property real floorWidth: 300 * page.u       // token-ok: component-local, 04 §5.6 (the footer's buttons)
            readonly property real buttonGap: Theme.spaceM * page.u
            // What is left for the count, with the buttons at their floors and without.
            readonly property real roomy: width - countText.x - 2 * buttonGap - Math.max(floorWidth, deleteButton.implicitWidth) - Math.max(floorWidth, systemButton.implicitWidth)
            readonly property real tight: width - countText.x - 2 * buttonGap - deleteButton.implicitWidth - systemButton.implicitWidth
            readonly property bool little: roomy < longCount.advanceWidth
            readonly property string numbers: qsTr("%1 / %2", "How many files are chosen, of how many").arg(page.numberText(page.chosenCount)).arg(page.numberText(page.files))

            // Measured at its longest (every file chosen), so the footer keeps its layout while the player chooses.
            TextMetrics {
                id: longCount
                font: countText.font
                text: qsTr("%1 of %2 chosen", "How many files are chosen, of how many").arg(page.numberText(page.files)).arg(page.numberText(page.files))
            }
            TextMetrics {
                id: shortCount
                font: countText.font
                text: qsTr("Chosen: %1", "How many files are chosen: 0 / 22").arg(footer.numbers)
            }

            Text {
                id: countText
                objectName: "needsCount"
                x: Theme.spaceL * page.u
                width: Math.max(0, footer.little ? footer.tight : footer.roomy)
                height: parent.height
                verticalAlignment: Text.AlignVCenter
                elide: Text.ElideRight
                color: Theme.text
                font.pixelSize: Theme.typeBody * page.u
                text: footer.little ? (shortCount.advanceWidth <= footer.tight ? shortCount.text : footer.numbers)
                    : page.chosenCount === 0 ? qsTr("None chosen")
                    : qsTr("%1 of %2 chosen", "How many files are chosen, of how many").arg(page.numberText(page.chosenCount)).arg(page.numberText(page.files))
            }

            SecondaryButton {
                id: deleteButton
                objectName: "needsDelete"
                anchors.right: systemButton.left
                anchors.rightMargin: footer.buttonGap
                width: footer.little ? implicitWidth : Math.max(footer.floorWidth, implicitWidth)
                u: page.u
                text: qsTr("Delete…")
                dimmed: !page.canAct
                onAccepted: page.askDelete()
                Keys.onRightPressed: page.focusButton(systemButton)
                Keys.onUpPressed: { Sfx.navigate(); page.focusRow(list.currentIndex) }
            }

            PrimaryButton {
                id: systemButton
                objectName: "needsSystem"
                anchors.right: parent.right
                width: footer.little ? implicitWidth : Math.max(footer.floorWidth, implicitWidth)
                u: page.u
                text: qsTr("Choose a system")
                dimmed: !page.canAct
                onAccepted: page.openPicker()
                Keys.onLeftPressed: page.focusButton(deleteButton)
                Keys.onUpPressed: { Sfx.navigate(); page.focusRow(list.currentIndex) }
            }
        }

        Text {
            id: line
            objectName: "needsLine"
            visible: entries.loaded
            x: Theme.spaceL * page.u
            y: footer.y + footer.height + page.gap
            width: parent.width - 2 * x
            elide: Text.ElideRight
            maximumLineCount: 1
            textFormat: Text.PlainText
            color: page.lineColor
            font.pixelSize: Theme.typeCaption * page.u
            text: {
                const parts = page.lineParts
                for (let i = 0; i < parts.length - 1; ++i) {
                    const whole = parts.slice(i).join(" ")
                    if (lineMetrics.advanceWidth(whole) <= width)
                        return whole
                }
                return parts[parts.length - 1] ?? ""
            }
            Accessible.role: Accessible.StaticText
            Accessible.name: text

            FontMetrics {
                id: lineMetrics
                font: line.font
            }
        }
    }

    function numberText(n) {
        return Number(n).toLocaleString(Qt.locale(), "f", 0)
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
}
