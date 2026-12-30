pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit

// Modal on-screen keyboard, fully controller-driven. Use it for every text input; never a
// raw TextInput without it.
//
//   entry.open("Name", "", { maxLength: 24, mask: false, layout: "text", allowEmpty: false, note: "" })
//   onAccepted: text => ...      onCancelled: ...
//
// Controller (keys from ruya-inputd): D-pad moves over the keys (wraps within a row, moves
// to the nearest key by x-position between rows), Accept presses the focused key, Back
// deletes a character (and cancels when the field is empty), Start/Menu is Done, LB/RB jump
// to Backspace/Space. Physical keyboard: printable keys insert, Backspace deletes, Enter is
// Done. A controller's Accept/Back arrive as Return/Escape, the same keys a keyboard sends,
// so after the user has typed on a physical keyboard (until the next D-pad key) Return means
// Done and Escape means Cancel.
// The layout is data (layoutFor): rows of keys with a width in key units.
// When it closes, the item that opened it has the focus again. An opener that has gone meanwhile (its row left the list, its
// page has nothing left to search) hands it to what it stood in: the nearest focus scope around it that still shows, a pane
// or a page, which then settles as it does whenever it gets the focus back.
// At a large UI size the whole keyboard is drawn in a smaller unit, `du`, so it lies between the top safe edge and
// the hint bar and within the screen width less 96 u (04 §5.15, RUY-2126). The item must fill the window, not a box inside the safe
// margins, and `u` is the hint bar's.
FocusScope {
    id: entry

    property real u: 1

    property string title
    // The end of `title` that is never cut when the title is too long for one line: a device name that
    // carries the end of its address ("Wireless Controller (00:05)") is cut before " (00:05)" (T-359, 04 section 3).
    property string titleTail: ""
    property string text
    property bool mask: false
    property string layout: "text"        // "text" | "email" | "url"
    property int maxLength: 0             // 0 = unlimited
    // Done works on an empty field (a search whose empty answer is "everything": RUY-1634); a name or a value is never empty.
    property bool allowEmpty: false
    // One sentence under the field: what the text is for, or what an empty field means (04 §5.19). "" for none.
    property string note
    property bool shown: false
    // The keyboard's own scrim; off where the host already draws one (a FormSheet).
    property bool scrimShown: true

    property bool shift: false            // one-shot: applies to the next character
    property bool symbols: false          // symbols page instead of letters
    property int focusRow: 1
    property int focusCol: 0
    property bool keyboardMode: false     // last input came from a physical keyboard

    readonly property var rows: layoutFor(symbols, layout, ThemeSource.language)
    readonly property var focusedKey: rows[focusRow].keys[focusCol]
    readonly property string displayText: mask ? "•".repeat(text.length) : text
    readonly property bool canFinish: allowEmpty || text.length > 0

    // Focus stays on the entry itself; the focused key is part of its name.
    Accessible.role: Accessible.Dialog
    Accessible.name: {
        const key = focusedKey ? labelFor(focusedKey) : ""
        return title.length > 0 && key.length > 0 ? title + ", " + key : title + key
    }

    // What Back does right now (T-194): with text in the field a controller's Back deletes a
    // letter and only an empty field is cancelled; after typing on a physical keyboard Esc
    // cancels at once. Said to a screen reader and shown by the hint bar (Shell.hintList).
    readonly property bool backDeletes: text.length > 0 && !keyboardMode
    // A types the focused key and Start finishes (T-285); after typing on a physical keyboard
    // Return finishes, so A has no verb then.
    readonly property var entryHints: keyboardMode
        ? [{ action: "back", text: backDeletes ? qsTr("Delete") : qsTr("Cancel") },
           { action: "done", text: qsTr("Done") }]
        : [{ action: "accept", text: qsTr("Type") },
           { action: "back", text: backDeletes ? qsTr("Delete") : qsTr("Cancel") },
           { action: "done", text: qsTr("Done") }]
    Accessible.description: (note !== "" ? note + " " : "")
                            + (backDeletes ? qsTr("Press Back to delete, Back on an empty field to cancel")
                                           : qsTr("Press Back to cancel"))

    // Internal: geometry, in design px (times du), and the fit (`naturalHeight`, `fit`, `du`).
    readonly property real keyUnit: 98
    readonly property real keyGap: 10
    readonly property real keyHeight: 84
    readonly property int keyRows: 5
    readonly property real noteHeight: 30           // token-ok: the note's line, component-local, 04 §5.19
    readonly property real keysWidth: 10 * (keyUnit + keyGap) - keyGap

    // The keyboard's height at `u`, from the same numbers it is drawn with; `du` is `u` times what makes it fit.
    readonly property real naturalHeight: (title !== "" ? titleProbe.implicitHeight + Theme.spaceM * u : 0)
        + (Theme.rowHeight + Theme.spaceM + (note !== "" ? noteHeight + Theme.spaceM : 0) + keyRows * keyHeight + (keyRows - 1) * keyGap) * u
    readonly property real fit: Math.min(Theme.bandFit(height, u, naturalHeight),
                                         u > 0 && width > 0 ? Math.max(0, (width - 96 * u) / (keysWidth * u)) : 1) // token-ok: 04 §5.15
    readonly property real du: u * fit

    signal accepted(string text)
    signal cancelled()

    // The item that had the focus at the opening gets it back.
    FocusReturn { id: focusReturn; owner: entry }

    function open(title, initialText, options) {
        const o = options ?? {}
        entry.title = title ?? ""
        entry.titleTail = o.titleTail ?? ""
        entry.maxLength = o.maxLength ?? 0
        entry.allowEmpty = o.allowEmpty ?? false
        entry.note = o.note ?? ""
        entry.mask = o.mask ?? false
        entry.layout = ["text", "email", "url"].includes(o.layout) ? o.layout : "text"
        entry.text = maxLength > 0 ? (initialText ?? "").slice(0, maxLength) : (initialText ?? "")
        shift = false
        symbols = false
        keyboardMode = false
        focusRow = 1
        focusCol = 0
        focusReturn.note(Window.activeFocusItem)
        shown = true
        forceActiveFocus()
    }

    function close() {
        const had = activeFocus
        shown = false
        focusReturn.take(had)?.forceActiveFocus()
    }

    function finish() {
        if (!canFinish) {
            Sfx.back()
            return
        }
        Sfx.select()
        const result = text
        close()
        accepted(result)
    }

    function cancel() {
        Sfx.back()
        close()
        cancelled()
    }

    function insert(s) {
        if (maxLength > 0 && text.length + s.length > maxLength) {
            Sfx.back()
            return false
        }
        text += s
        return true
    }

    function backspace() {
        text = text.slice(0, -1)
    }

    // Rows of keys with geometry in key units: x (left edge) and cx (centre). The row
    // widths are 10 units on every page, so the columns line up across rows.
    //
    // Letters per language: a language is one data entry (add one for each in DeviceSettings.isValidLanguage).
    // Rows with more keys than fit are narrowed so every row stays 10 units. Shifted letters come
    // from CapsText (the one owner of caps text, RUY-804), so Turkish i and ı give İ and I.
    readonly property var letterSets: ({
        en: { top: "qwertyuiop", home: "asdfghjkl", bottom: "zxcvbnm" },
        tr: { top: "qwertyuıopğü", home: "asdfghjklşi", bottom: "zxcvbnmöç" },
    })

    function layoutFor(onSymbols, kind, lang) {
        const chr = (label, w) => ({ kind: "char", label: label, value: label, w: w ?? 1 })
        const chars = s => Array.from(s).map(c => chr(c))
        const act = (type, label, w) => ({ kind: type, label: label, value: type, w: w })
        const space = w => act("space", qsTr("Space"), w)
        const done = act("done", qsTr("Done"), 2)
        const back = act("back", qsTr("Del"), 1.5)
        const set = letterSets[lang] ?? letterSets.en
        // A row of letters filling 10 units: keys are 1 unit wide, narrower when there are more
        // than fit; a short row is centred. `sides` is the number of action keys around it.
        const fitted = (letters, sides, before, after) => {
            const n = letters.length
            const actW = n > 7 ? 1.25 : 1.5
            const w = Math.min(1, (10 - (sides ? 2 * actW : 0)) / n)
            const indent = sides ? 0 : (10 - n * w) / 2
            const keys = Array.from(letters).map(c => chr(c, w))
            return { indent: indent, keys: sides ? before(actW).concat(keys, after(actW)) : keys }
        }

        let bottom
        if (kind === "email")
            bottom = [act("symbols", onSymbols ? qsTr("ABC") : qsTr("#+="), 1.5), chr("@"), chr("."), chr(".com", 1.5), space(3), done]
        else if (kind === "url")
            bottom = [act("symbols", onSymbols ? qsTr("ABC") : qsTr("#+="), 1.5), chr("/"), chr("."), chr(".com", 1.5), space(3), done]
        else
            bottom = [act("symbols", onSymbols ? qsTr("ABC") : qsTr("#+="), 2), space(6), done]

        const spec = onSymbols ? [
            { indent: 0, keys: chars("1234567890") },
            { indent: 0, keys: chars("!@#$%^&*()") },
            { indent: 0, keys: chars("-_=+[]{};:") },
            { indent: 0, keys: [chr("'", 1.5)].concat(chars(",.?/|~\""), [back]) },
            { indent: 0, keys: bottom },
        ] : [
            { indent: 0, keys: chars("1234567890") },
            fitted(set.top, 0),
            fitted(set.home, 0),
            fitted(set.bottom, 2, w => [act("shift", qsTr("Shift"), w)], w => [act("back", qsTr("Del"), w)]),
            { indent: 0, keys: bottom },
        ]
        return spec.map(r => {
            let x = r.indent
            const keys = r.keys.map(k => {
                const placed = Object.assign({}, k, { x: x, cx: x + k.w / 2 })
                x += k.w
                return placed
            })
            return { keys: keys }
        })
    }

    function upper(c) { return CapsText.upper(c) }

    function labelFor(key) {
        return key.kind === "char" && shift && key.label.length === 1 ? upper(key.label) : key.label
    }

    function clampFocus() {
        focusRow = Math.min(rows.length - 1, Math.max(0, focusRow))
        focusCol = Math.min(rows[focusRow].keys.length - 1, Math.max(0, focusCol))
    }
    onRowsChanged: clampFocus()

    function focusKind(kind) {
        for (let r = 0; r < rows.length; ++r) {
            const c = rows[r].keys.findIndex(k => k.kind === kind)
            if (c >= 0) {
                focusRow = r
                focusCol = c
                Sfx.navigate()
                return
            }
        }
    }

    function moveHorizontal(delta) {
        const n = rows[focusRow].keys.length
        focusCol = (focusCol + delta + n) % n
        Sfx.navigate()
    }

    // Vertical moves land on the key whose centre is nearest in x (ties go left). No wrap.
    function moveVertical(delta) {
        const target = focusRow + delta
        if (target < 0 || target >= rows.length)
            return
        const cx = focusedKey.cx
        let best = 0
        let bestDistance = Infinity
        rows[target].keys.forEach((k, i) => {
            const d = Math.abs(k.cx - cx)
            if (d < bestDistance - 1e-9) {
                best = i
                bestDistance = d
            }
        })
        focusRow = target
        focusCol = best
        Sfx.navigate()
    }

    function pressKey(key) {
        pressedRow = focusRow
        pressedCol = focusCol
        pressTimer.restart()
        switch (key.kind) {
        case "char":
            Sfx.select()
            if (insert(labelFor(key)))
                shift = false
            break
        case "space":
            Sfx.select()
            insert(" ")
            break
        case "back":
            Sfx.select()
            backspace()
            break
        case "shift":
            Sfx.select()
            shift = !shift
            break
        case "symbols":
            Sfx.select()
            symbols = !symbols
            break
        case "done":
            finish()
            break
        }
    }

    // Back: delete one character; cancel when there is nothing left to delete.
    function back() {
        if (text.length > 0) {
            Sfx.back()
            backspace()
        } else {
            cancel()
        }
    }

    property int pressedRow: -1
    property int pressedCol: -1
    Timer {
        id: pressTimer
        interval: Math.max(1, Theme.focusMs)
        onTriggered: {
            entry.pressedRow = -1
            entry.pressedCol = -1
        }
    }

    visible: opacity > 0
    opacity: shown ? 1 : 0
    enabled: shown
    Behavior on opacity { NumberAnimation { duration: Theme.pageMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap } }

    Rectangle {
        objectName: "entryScrim"
        anchors.fill: parent
        visible: entry.scrimShown
        color: Theme.scrim
    }

    // The title's line at `u`: the drawn one is this times `fit` (a font's pixel size is whole, so its own height is not).
    Text {
        id: titleProbe
        visible: false
        text: "Ig"
        font.pixelSize: Theme.typeHeadline * entry.u
        font.weight: Theme.weightDemiBold
        Accessible.ignored: true
    }

    Column {
        id: content
        anchors.centerIn: parent
        anchors.verticalCenterOffset: Theme.bandShift(entry.height, entry.u, height)
        spacing: Theme.spaceM * entry.du

        // The title is often a name from outside (a device's): one line, as wide as the keys at most, the name cut
        // at its end and never inside `titleTail`. The full title is the accessible name of the entry.
        TailText {
            id: entryTitle
            objectName: "entryTitle"
            readonly property real cap: entry.keysWidth * entry.du
            readonly property bool hasTail: entry.titleTail !== "" && entry.title.endsWith(entry.titleTail)
            anchors.horizontalCenter: parent.horizontalCenter
            maxWidth: cap
            width: Math.min(implicitWidth, cap)
            height: titleProbe.implicitHeight * entry.fit
            verticalAlignment: Text.AlignVCenter
            name: hasTail ? entry.title.slice(0, entry.title.length - entry.titleTail.length) : entry.title
            tail: hasTail ? entry.titleTail : ""
            color: Theme.text
            font.pixelSize: Theme.typeHeadline * entry.du
            font.weight: Theme.weightDemiBold
        }

        // The text field: shows the end of the text, with a caret after it.
        Rectangle {
            id: field
            objectName: "entryField"
            anchors.horizontalCenter: parent.horizontalCenter
            width: entry.keysWidth * entry.du
            height: Theme.rowHeight * entry.du
            radius: Theme.radiusM * entry.du
            color: Theme.glass
            border.width: Theme.hairlineAt(entry.du)
            border.color: Theme.glassBorder
            clip: true

            Row {
                id: fieldRow
                anchors.verticalCenter: parent.verticalCenter
                x: Math.min(28 * entry.du, field.width - 28 * entry.du - width)
                Text {
                    objectName: "entryDisplay"
                    textFormat: Text.PlainText
                    text: entry.displayText
                    color: Theme.text
                    font.pixelSize: Theme.typeHeadline * entry.du
                    font.weight: Theme.weightDemiBold
                }
                Rectangle {
                    id: caret
                    objectName: "entryCaret"
                    anchors.verticalCenter: parent.verticalCenter
                    width: Math.max(2, 3 * entry.du)
                    height: 46 * entry.du
                    color: Theme.text
                    SequentialAnimation on opacity {
                        id: blink
                        onRunningChanged: if (!running) caret.opacity = 1
                        running: entry.shown && Theme.ambientMotion
                        loops: Animation.Infinite
                        NumberAnimation { to: 0; duration: Theme.caretMs }
                        NumberAnimation { to: 1; duration: Theme.caretMs }
                    }
                }
            }
        }

        Text {
            objectName: "entryNote"
            anchors.horizontalCenter: parent.horizontalCenter
            visible: entry.note !== ""
            width: field.width
            height: entry.noteHeight * entry.du
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
            textFormat: Text.PlainText
            text: entry.note
            color: Theme.text
            font.pixelSize: Theme.typeCaption * entry.du
            Accessible.ignored: true        // in the keyboard's own description
        }

        Column {
            id: grid
            objectName: "entryKeys"
            anchors.horizontalCenter: parent.horizontalCenter
            spacing: entry.keyGap * entry.du

            Repeater {
                model: entry.rows

                Item {
                    id: rowItem
                    required property int index
                    required property var modelData

                    width: field.width
                    height: entry.keyHeight * entry.du

                    Repeater {
                        model: rowItem.modelData.keys

                        Item {
                            id: keyItem
                            required property int index
                            required property var modelData

                            readonly property bool focused: entry.shown && entry.focusRow === rowItem.index && entry.focusCol === index
                            readonly property bool pressed: entry.pressedRow === rowItem.index && entry.pressedCol === index
                            readonly property bool dimmed: modelData.kind === "done" && !entry.canFinish
                            readonly property bool active: modelData.kind === "shift" && entry.shift

                            Accessible.role: Accessible.Button
                            Accessible.name: entry.labelFor(modelData)
                            Accessible.checkable: modelData.kind === "shift"
                            Accessible.checked: active

                            x: modelData.x * (entry.keyUnit + entry.keyGap) * entry.du
                            width: (modelData.w * (entry.keyUnit + entry.keyGap) - entry.keyGap) * entry.du
                            height: rowItem.height
                            z: focused ? 1 : 0
                            scale: pressed ? 0.92 : focused ? 1.06 : 1.0
                            Behavior on scale { NumberAnimation { duration: Theme.focusMs; easing.type: Easing.OutCubic } }

                            Rectangle {
                                anchors.fill: parent
                                radius: Theme.radiusS * entry.du
                                color: keyItem.focused ? Theme.entryKeyFocusFill
                                     : keyItem.active ? Theme.entryKeyActiveFill : Theme.glass
                                border.width: keyItem.focused ? Theme.focusRingWidth * entry.du : Theme.hairlineAt(entry.du)
                                border.color: keyItem.focused ? Theme.focusRing : Theme.glassBorder
                                opacity: keyItem.dimmed ? 0.4 : 1

                                Text {
                                    anchors.centerIn: parent
                                    text: entry.labelFor(keyItem.modelData)
                                    color: Theme.text
                                    font.pixelSize: (keyItem.modelData.kind === "char" && keyItem.modelData.label.length === 1 ? Theme.typeHeadline : Theme.typeBody) * entry.du
                                    font.weight: (keyItem.modelData.kind === "char" && keyItem.modelData.label.length === 1) ? Theme.weightDemiBold : Theme.weightRegular
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    Keys.onPressed: event => {
        if (BackKey.isBack(event.key)) {    // Back (B) -- or Esc on a physical keyboard
            if (keyboardMode)
                cancel()
            else
                back()
            event.accepted = true           // modal: nothing reaches the page underneath
            return
        }
        switch (event.key) {
        case Qt.Key_Left:
            keyboardMode = false
            moveHorizontal(-1)
            break
        case Qt.Key_Right:
            keyboardMode = false
            moveHorizontal(1)
            break
        case Qt.Key_Up:
            keyboardMode = false
            moveVertical(-1)
            break
        case Qt.Key_Down:
            keyboardMode = false
            moveVertical(1)
            break
        case Qt.Key_PageUp:             // LB
            keyboardMode = false
            focusKind("back")
            break
        case Qt.Key_PageDown:           // RB
            keyboardMode = false
            focusKind("space")
            break
        case Qt.Key_Return:             // Accept (A) -- or Enter on a physical keyboard
            // A held A that opened the keyboard acts once: its repeats type nothing (RUY-1592, RUY-1614).
            ControlState.once(event, () => keyboardMode ? finish() : pressKey(focusedKey))
            break
        case Qt.Key_Enter:
        case Qt.Key_Menu:               // Start
            finish()
            break
        case Qt.Key_Backspace:         // deletes here; it is Back everywhere else (BackKey)
            keyboardMode = true
            Sfx.back()
            backspace()
            break
        default:
            if (event.text.length === 1 && event.text.charCodeAt(0) >= 32 && event.text.charCodeAt(0) !== 127) {
                keyboardMode = true
                if (insert(event.text))
                    Sfx.select()
            }
        }
        event.accepted = true           // modal: nothing reaches the page underneath
    }
}
