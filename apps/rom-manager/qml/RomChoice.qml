pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit

// Choosing many entries and doing one thing with them (04 §5.6 "Files that need a system", §5.18 "Choose what moves"; RUY-1872, a
// part of its own since RUY-2334): the list, the footer and the line under it of the pages that do it (RomNeedsPage,
// RomMovePage). It fills the page's content area.
//
//   list     1200 u wide, 112 u rows, whole rows and a peek: first the row for all of them, then one for each entry. A chooses a
//            row or leaves it out; a chosen one has the check mark. A row with a `reason` can't be chosen: it is dimmed and says why
//   footer   how many are chosen (and with `bytes` how large they are), then the buttons, dimmed while nothing is chosen. No key leads to them
//            then; else Right from any row, or Down from the last, goes to the main one, Left from there to the second, Up from
//            either back to the row
//   line     one line under it: `lineParts`; with too little room for all of them the first ones give way
//
// LB and RB, from a row or a button, jump through the list (RomJumps; the row for all is its own group, then each run of rows
// with the same `group`, or else the same first letter) and never leave the page: what is chosen stays. The frame's tabs
// have the two keys only while the focus is on the tab bar (RUY-2344). The ends are the real ones: in the last group read, with
// more rows to come (`moreRows`), RB asks for them and goes on when they are here, unless the player has moved or left.
//
//   setRows(rows)     the rows ({ id, name, detail, reason, group }, the one for all first with the id ""): what is gone, or can't be
//                     chosen any more, is no longer chosen, and the focus stays on its row (the row that now stands in its place,
//                     when it went). The first time it goes to `openOn`, else to the first entry
//   chosen, all       the chosen ids; "all" is every id, or with `allIsOne` one choice of its own (`all`): the caller then acts
//                     on the whole set and names no id, and A on one row ends it and chooses that row alone
//   limit             the most ids that can be chosen one by one, 0 for any number; one more is `limitReached()`
//   byHand            what is chosen was put together row by row: not by the one press on the row for all of them
//   total             how many there are in all: the rows that have been read, or what the page knows of a longer list
//   noteOf(id)        { text, color } in place of a row's detail, or null
//   clear()           nothing is chosen any more
//   settled           the page shows facts: A does nothing (a profile that is no admin). `busy`: A does nothing now
//   moreRows          the page holds rows it has not read; `reading`: a read of them is on its way
//   endNear()         the focus is near the last row: the page reads more
//   stopJump()        RB waits for no rows any more (the page: the read failed)
//
// Little room (a large UI size, where not even one whole row and its peek fit under the title): `titleGoes`, and the list takes
// the title's place.
Item {
    id: choice

    property real u: 1
    // The first part of the parts' object names, and the list's name for a screen reader.
    property string prefix: "choice"
    property string listName: ""
    property real headRoom: 0
    // The first answer has come: the footer and the line show.
    property bool loaded: false
    property bool settled: false
    property bool busy: false
    property bool allIsOne: false
    property int limit: 0
    property int total: files
    property bool moreRows: false
    property bool reading: false
    property string openOn: ""
    property var noteOf: id => null
    // How large the chosen ones are, said after the count; -1: it says no size.
    property real bytes: -1
    property string secondText: ""
    property string mainText: ""
    property var lineParts: []
    property color lineColor: Theme.text

    property var rows: []
    property var chosen: ({})
    property bool all: false
    property bool byHand: false
    readonly property int files: Math.max(0, rows.length - 1)
    readonly property int chosenCount: all ? total : Object.keys(chosen).length
    readonly property bool canAct: chosenCount > 0 && !settled
    readonly property alias list: view
    readonly property alias secondButton: second
    readonly property alias mainButton: main
    readonly property bool buttonFocused: second.activeFocus || main.activeFocus

    // What the hint bar says for the row or the button with the focus.
    readonly property var hints: {
        if (!view.activeFocus && !buttonFocused)
            return []
        const jump = [jumps.hint]
        if (buttonFocused)
            return [{ action: "accept", text: qsTr("Select") }].concat(jump)
        if (rows.length === 0 || settled || busy || (rows[view.currentIndex]?.reason ?? "") !== "")
            return jump
        return [{ action: "accept", text: all && view.currentIndex > 0 ? qsTr("Only this one", "A hint: all are chosen, and A keeps this one alone")
            : isChosen(view.currentIndex) ? qsTr("Leave out", "A hint: it is no longer chosen")
            : qsTr("Choose", "A hint: choose it") }].concat(jump)
    }

    RomJumps { id: jumps }

    // The id of the row RB was pressed on, while it waits for the next rows; null: it waits for none. Whatever moves the player
    // (a key on a row or a button, A, the focus gone to a sheet, the tabs or another page) ends the wait.
    property var waiting: null
    readonly property bool holdsFocus: view.activeFocus || buttonFocused
    onHoldsFocusChanged: {
        if (!holdsFocus)
            stopJump()
    }

    function stopJump() {
        waiting = null
    }

    // LB (-1) and RB (1).
    function jump(dir) {
        stopJump()
        if (rows.length === 0)
            return
        const to = jumps.target(view.currentIndex, dir, rows.length, 1, i => rows[i].group ?? jumps.initial(rows[i].name))
        if (to === view.currentIndex) {
            if (dir > 0 && moreRows) {      // the last group read is not the last one
                waiting = rows[to].id
                endNear()
                if (!reading)
                    stopJump()
            }
            return
        }
        Sfx.navigate()
        focusRow(to)
        checkEnd()
    }

    Keys.onPressed: event => {
        if (event.key === Qt.Key_PageDown || event.key === Qt.Key_PageUp) {
            event.accepted = true
            jump(event.key === Qt.Key_PageDown ? 1 : -1)
        }
    }

    signal secondAccepted()
    signal mainAccepted()
    signal limitReached()
    signal toggled()
    signal endNear()

    // ---- the choice ----

    function setRows(next) {
        const onList = view.activeFocus
        const onButton = buttonFocused
        const at = view.currentIndex
        const id = rows[at]?.id ?? ""
        const top = view.firstRow
        const first = rows.length === 0
        const on = waiting                  // read first: the focus may leave the list while its rows are rebuilt
        stopJump()
        rows = next
        const left = {}
        for (const row of next) {
            if (chosen[row.id] === true && (row.reason ?? "") === "")
                left[row.id] = true
        }
        chosen = left
        if (rows.length === 0 || (rows[0].reason ?? "") !== "")
            all = false
        if (rows.length === 0)
            return
        const wanted = first ? openOn : id
        const same = wanted === "" ? -1 : rows.findIndex(r => r.id === wanted)
        view.firstRow = first ? 0 : Math.min(top, rows.length - 1)
        view.currentIndex = same >= 0 ? same : first ? (titleGoes ? 0 : 1) : Math.min(at, rows.length - 1)
        view.keepInView()
        if (onList || (onButton && !canAct))
            focusRow(view.currentIndex)
        checkEnd()
        if (on !== null && rows[view.currentIndex]?.id === on)
            jump(1)
    }

    function isChosen(index) {
        if (index === 0)
            return allIsOne ? all : files > 0 && chosenCount === files
        const row = rows[index]
        return all ? (row?.reason ?? "") === "" : chosen[row?.id] === true
    }

    function toggle(index) {
        stopJump()
        if (settled || busy)
            return
        if ((rows[index].reason ?? "") !== "") {
            Sfx.error()
            return
        }
        const on = !isChosen(index)
        const next = index === 0 || all ? {} : Object.assign({}, chosen)
        if (index === 0 && !allIsOne && on)
            rows.slice(1).forEach(r => { next[r.id] = true })
        else if (index > 0 && (on || all))
            next[rows[index].id] = true
        else if (index > 0)
            delete next[rows[index].id]
        if (limit > 0 && Object.keys(next).length > limit) {
            Sfx.error()
            limitReached()
            return
        }
        all = index === 0 && allIsOne && on
        byHand = index > 0
        chosen = next
        toggled()
    }

    // Nothing is chosen any more.
    function clear() {
        byHand = false
        all = false
        chosen = {}
        if (buttonFocused)
            focusRow(view.currentIndex)
    }

    // ---- focus ----

    function focusRow(index) {
        view.currentIndex = index
        view.forceLayout()
        view.currentItem?.forceActiveFocus()
    }

    function focusButton(button) {
        stopJump()
        Sfx.navigate()
        button.forceActiveFocus()
    }

    function backToRow() {
        stopJump()
        Sfx.navigate()
        focusRow(view.currentIndex)
    }

    function checkEnd() {
        if (rows.length > 0 && view.currentIndex >= rows.length - 10)
            endNear()
    }

    function numberText(n) {
        return Number(n).toLocaleString(Qt.locale(), "f", 0)
    }

    // ---- geometry ----
    readonly property real gap: Theme.spaceS * u
    readonly property real rowHeight: 112 * u        // token-ok: a row with a second line, 04 §5 "Setting rows"
    readonly property real peek: 48 * u              // token-ok: component-local, 04 §5.6 (the ROM Manager's list peek)
    readonly property real underList: gap + footer.height + gap + line.height
    readonly property bool titleGoes: height - underList < rowHeight + peek

    Item {
        id: body
        // Little room: from just under the tab bar.
        y: choice.titleGoes ? choice.gap - choice.headRoom : 0
        width: Math.min(1200 * choice.u, parent.width)      // token-ok: component-local, 04 §5.6 "Files that need a system"
        height: parent.height - y

        WholeRowsList {
            id: view
            objectName: choice.prefix + "List"
            Accessible.role: Accessible.List
            Accessible.name: choice.listName
            focus: true
            width: parent.width
            rowHeight: choice.rowHeight
            spacing: choice.gap
            peek: choice.peek
            room: body.height - choice.underList
            shown: true
            model: choice.rows.length

            delegate: SettingRow {
                id: row

                required property int index
                readonly property var file: choice.rows[index] ?? ({ id: "", name: "", detail: "" })
                readonly property string reason: file.reason ?? ""
                readonly property var note: choice.noteOf(file.id)

                objectName: choice.prefix + "Row_" + index
                width: ListView.view.width
                height: choice.rowHeight
                cornerRadius: Theme.rowHeight * choice.u / 2
                u: choice.u
                // Without an admin's rights a row is a fact: A does nothing. It keeps its look.
                kind: choice.settled ? "info" : "item"
                flat: false
                current: choice.isChosen(index)
                dimmed: reason !== ""
                detailExplains: reason !== ""
                labelWeight: Font.Normal
                label: file.name
                labelElide: Text.ElideMiddle
                detail: note ? note.text : reason !== "" ? reason : file.detail
                detailColor: note ? note.color : Theme.text
                opacity: index === view.peekIndex && !activeFocus ? Theme.peekOpacity : 1
                onActivated: choice.toggle(index)
                onActiveFocusChanged: {
                    if (activeFocus)
                        view.currentIndex = index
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
                choice.stopJump()
                if (event.key === Qt.Key_Down) {
                    event.accepted = true
                    if (currentIndex < count - 1) {
                        Sfx.navigate()
                        choice.focusRow(currentIndex + 1)
                        choice.checkEnd()
                    } else if (choice.canAct) {
                        choice.focusButton(main)
                    }
                } else if (event.key === Qt.Key_Up && currentIndex > 0) {
                    event.accepted = true
                    Sfx.navigate()
                    choice.focusRow(currentIndex - 1)
                } else if (event.key === Qt.Key_Right) {
                    event.accepted = true
                    if (choice.canAct)
                        choice.focusButton(main)
                }
            }
        }

        Item {
            id: footer
            objectName: choice.prefix + "Footer"
            visible: choice.loaded
            y: view.height + choice.gap
            width: parent.width
            height: Theme.rowHeight * choice.u

            readonly property real floorWidth: 300 * choice.u       // token-ok: component-local, 04 §5.6 (the footer's buttons)
            readonly property real buttonGap: Theme.spaceM * choice.u
            // What is left for the count, with the buttons at their floors and without.
            readonly property real roomy: width - countText.x - span(b => Math.max(floorWidth, b.implicitWidth))
            readonly property real tight: width - countText.x - span(b => b.implicitWidth)
            readonly property bool little: roomy < longCount.advanceWidth

            function span(widthOf) {
                return buttonGap + widthOf(main) + (second.visible ? buttonGap + widthOf(second) : 0)
            }

            function withSize(text, bytes) {
                return bytes <= 0 ? text : qsTr("%1 · %2", "How many are chosen, then how large they are").arg(text).arg(Format.bytes(bytes))
            }

            function whole(n, bytes) {
                return withSize(qsTr("%1 of %2 chosen", "How many are chosen, of how many").arg(choice.numberText(n)).arg(choice.numberText(choice.total)), bytes)
            }

            // The short words, longest first: the first that fits, else the last.
            function brief(room) {
                const numbers = qsTr("%1 / %2", "How many are chosen, of how many").arg(choice.numberText(choice.chosenCount)).arg(choice.numberText(choice.total))
                const words = [withSize(qsTr("Chosen: %1", "How many are chosen: 0 / 22").arg(numbers), choice.bytes)]
                if (choice.bytes > 0)
                    words.push(withSize(qsTr("Chosen: %1", "How many are chosen: 0 / 22").arg(choice.numberText(choice.chosenCount)), choice.bytes))
                words.push(numbers)
                return words.find(w => countMetrics.advanceWidth(w) <= room) ?? numbers
            }

            // Measured at its longest (every one chosen), so the footer keeps its layout while the player chooses.
            TextMetrics {
                id: longCount
                font: countText.font
                text: footer.whole(choice.total, choice.bytes < 0 ? 0 : 888800000)      // the widest a size gets
            }
            FontMetrics {
                id: countMetrics
                font: countText.font
            }

            Text {
                id: countText
                objectName: choice.prefix + "Count"
                x: Theme.spaceL * choice.u
                width: Math.max(0, footer.little ? footer.tight : footer.roomy)
                height: parent.height
                verticalAlignment: Text.AlignVCenter
                elide: Text.ElideRight
                color: Theme.text
                font.pixelSize: Theme.typeBody * choice.u
                text: footer.little ? footer.brief(footer.tight)
                    : choice.chosenCount === 0 ? qsTr("None chosen")
                    : footer.whole(choice.chosenCount, choice.bytes)
            }

            SecondaryButton {
                id: second
                visible: choice.secondText !== ""
                anchors.right: main.left
                anchors.rightMargin: footer.buttonGap
                width: footer.little ? implicitWidth : Math.max(footer.floorWidth, implicitWidth)
                u: choice.u
                text: choice.secondText
                dimmed: !choice.canAct
                onAccepted: choice.secondAccepted()
                Keys.onRightPressed: choice.focusButton(main)
                Keys.onUpPressed: choice.backToRow()
            }

            PrimaryButton {
                id: main
                anchors.right: parent.right
                width: footer.little ? implicitWidth : Math.max(footer.floorWidth, implicitWidth)
                u: choice.u
                text: choice.mainText
                dimmed: !choice.canAct
                onAccepted: choice.mainAccepted()
                Keys.onLeftPressed: {
                    if (second.visible)
                        choice.focusButton(second)
                }
                Keys.onUpPressed: choice.backToRow()
            }
        }

        Text {
            id: line
            objectName: choice.prefix + "Line"
            visible: choice.loaded
            x: Theme.spaceL * choice.u
            y: footer.y + footer.height + choice.gap
            width: parent.width - 2 * x
            elide: Text.ElideRight
            maximumLineCount: 1
            textFormat: Text.PlainText
            color: choice.lineColor
            font.pixelSize: Theme.typeCaption * choice.u
            text: {
                const parts = choice.lineParts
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
}
