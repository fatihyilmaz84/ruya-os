pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The Ruya Hub's list of rows (04 §5 "Quick menu", 02 §1.6): it shows `rows`, has the focus, and acts on the keys of a row
// (Up/Down between rows, Left/Right inside one, Accept, Start). Every other key goes on to its owner; Up on the first row is
// `upRequested()`. It fills the height it gets: rows that do not fit scroll, the current row stays in view and clear of the
// fades, and a fade at the edge that hides rows says there are more. `heading` is a line over the rows that scrolls with them
// and never has the focus (the tab's name at large UI sizes, "" for none).
//
// A row is a descriptor, the one place its behaviour is written:
//   { key, label, kind: "toggle" | "choice" | "slider" | "info" | "action" | "item" | "custom",
//     value(): the text at the right (toggle, choice, slider) or under the label (info; none: the label alone; item: the detail
//       line under the title),
//     item (item, a notification): the centre's item; clear() clears it (Start; absent on a pinned one),
//     icon: an icon name before an info row's text (optional),
//     fraction(): 0..1, how far a slider's bar is full (slider),
//     activate(): Accept (absent: Accept does nothing), verb: its hint,
//     adjust(delta): Left/Right, delta -1 or +1 (slider),
//     choices(): [{ id, name, current }] and select(id) (choice; `async` when the answer comes later),
//     component (custom): what draws the row, `button` and spoken() its accessible role and name; a row of several controls, one
//       focus stop, has controls(): [{ key, label, verb, activate }], column() and setColumn(at), and leftUp(), called before Up
//       leaves it }
// The hints, the delegate, Accept and Left/Right all derive from `kind`. Descriptors hold no texts that move: the delegate reads
// `value()` in a binding. No row is a slider today: the kind waits for a game's own settings (RUY-407).
FocusScope {
    id: box
    objectName: "hubListBox"

    property real u: 1
    property var rows: []
    // HubTab.focusAfter of the tab whose rows these are.
    property var focusAfter: null
    property string heading: ""
    // The focus is on the tab bar over the list: no row has it, and the list shows its top.
    property bool onBar: false
    onOnBarChanged: actions.reveal()
    // How high the heading stands over the rows, with its gap.
    readonly property real headingHeight: actions.headerItem ? (actions.headerItem as Item).height : 0

    signal upRequested()
    // Other rows are there, and the current one is chosen.
    signal rebuilt()

    readonly property alias contentHeight: actions.contentHeight

    // The list's model holds the keys alone. Assigning a new array resets the current index, so it is replaced only when the keys
    // changed (an app that exits while the Hub is open) and the current key is found again.
    property var itemKeys: []
    readonly property string currentRow: itemKeys[actions.currentIndex] ?? ""
    // The control that has the focus ("" while the list is empty).
    readonly property string currentKey: controlsOf(currentRow)[columnIn(currentRow)] ?? ""
    onRowsChanged: {
        rebuild()
        settleChoices()
    }

    function rebuild() {
        const next = rows.map(r => r.key)
        if (JSON.stringify(next) === JSON.stringify(itemKeys))
            return
        const was = actions.currentIndex             // read before the new model resets it
        const current = was >= 0 && was < itemKeys.length ? itemKeys[was] : ""
        itemKeys = next
        // A row that vanished (a pad unplugged, the last other app) hands the focus to the row that took its place, unless its
        // tab names another.
        const kept = next.indexOf(current)
        const at = kept < 0 && current !== "" && focusAfter ? next.indexOf(focusAfter(current, was)) : kept
        actions.currentIndex = at >= 0 ? at : Math.min(Math.max(0, was), next.length - 1)
        rebuilt()
    }
    function toFirst() {
        actions.currentIndex = 0
        actions.positionViewAtBeginning()
        actions.reveal()
    }
    // The rows as if new, on the first one.
    function restart() {
        itemKeys = []
        rebuild()
        toFirst()
    }
    // To the row `key`, where there is one.
    function toRow(key) {
        const at = itemKeys.indexOf(key)
        if (at >= 0)
            actions.currentIndex = at
    }

    // ---- rows and their controls ---------------------------------------------------------------------------------------
    function rowOf(key) { return rows.find(r => r.key === key) ?? null }
    function controlsOf(rowKey) {
        const row = rowOf(rowKey)
        return row === null ? [] : row.controls ? row.controls().map(c => c.key) : [rowKey]
    }
    function columnIn(rowKey) { return rowOf(rowKey)?.column?.() ?? 0 }
    // The row that a control sits in.
    function rowKeyOf(key) { return rows.find(r => r.key === key || controlsOf(r.key).includes(key))?.key ?? key }
    function controlOf(key) {
        const row = rowOf(rowKeyOf(key))
        return row !== null && row.controls ? (row.controls().find(c => c.key === key) ?? null) : row
    }
    // Left/Right in a row of several controls: the next one, stopping at the ends.
    function stepColumn(row, delta) {
        const at = row.column()
        const next = Math.max(0, Math.min(row.controls().length - 1, at + delta))
        if (next === at)
            return
        row.setColumn(next)
        Sfx.navigate()
    }
    function activate(key) {
        const control = controlOf(key)
        if (control === null || (control.kind !== "choice" && !control.activate))
            return                          // a reading, or a pinned item with nothing to run: silent
        Sfx.select()
        if (control.kind === "choice")
            stepChoice(key, 1)
        else
            control.activate()
    }

    // What the buttons do on the focused control (Back is the owner's). Left/Right is named where it changes a value.
    readonly property var hints: {
        const control = controlOf(currentKey)
        if (control === null)
            return []
        const accept = verb => control.activate ? [{ action: "accept", text: control.verb ?? verb }] : []
        switch (control.kind) {
        case "slider": return [...accept(qsTr("Select")), { actions: ["left", "right"], text: qsTr("Adjust") }]
        case "choice": return control.choices().length < 2 ? []
                              : [{ action: "accept", text: qsTr("Next") }, { actions: ["left", "right"], text: qsTr("Change") }]
        case "toggle": return accept(qsTr("Toggle"))
        case "item": return [...accept(qsTr("Open")), ...(control.clear ? [{ action: "options", text: qsTr("Clear") }] : [])]
        }
        return accept(qsTr("Open"))
    }

    // ---- choice rows ---------------------------------------------------------------------------------------------------
    // A choice that asks the service (`async`) changes the row only with the answer, so presses that come
    // before it would all step from the old value. The target of the last press is kept until the answer
    // lands (`answerChoice`, then the list shows it): the next press steps from there.
    // key -> { target, answered }
    property var pendingChoice: ({})
    function forgetChoices() { pendingChoice = ({}) }
    function answerChoice(key, id, status) {
        const pending = pendingChoice[key]
        if (!pending || pending.target !== id)
            return                       // an older press's answer: the newer one is still on its way
        if (status !== "ok")
            delete pendingChoice[key]    // refused: the row shows what the service has
        else
            pending.answered = true
        settleChoices()
    }
    function settleChoices() {
        for (const key of Object.keys(pendingChoice)) {
            const pending = pendingChoice[key]
            const row = rowOf(key)
            const now = row ? row.choices().find(o => o.current) : undefined
            if (!row || (pending.answered && now && now.id === pending.target))
                delete pendingChoice[key]
        }
    }
    // Left/Right on a choice row: the next or previous *usable* choice (in the service's order, wrapping).
    function stepChoice(key, delta) {
        const row = rowOf(key)
        if (!row || row.kind !== "choice")
            return
        const options = row.choices()
        if (options.length < 2)
            return
        const pending = pendingChoice[key]
        let at = pending ? options.findIndex(o => o.id === pending.target) : -1
        if (at < 0)
            at = options.findIndex(o => o.current)
        const next = options[at < 0 ? 0 : (at + delta + options.length) % options.length]
        Sfx.navigate()
        if (row.async)
            pendingChoice[key] = { target: next.id, answered: false }
        row.select(next.id)
    }

    ListView {
        id: actions
        objectName: "hubRows"
        focus: true
        Accessible.role: Accessible.List
        Accessible.name: currentItem ? currentItem.Accessible.name : qsTr("Ruya Hub")

        anchors.fill: parent
        spacing: Theme.spaceS * box.u
        interactive: false
        keyNavigationEnabled: true
        clip: true
        cacheBuffer: 4000 * box.u           // the lists are short: with every row there the content's height is no estimate
        model: box.itemKeys
        header: Item {
            width: actions.width
            height: box.heading !== "" ? name.height + Theme.spaceS * box.u : 0
            HubTabName {
                id: name
                objectName: "hubPanelTitleInRegion"
                // Whole or not at all: the first row may need its room.
                visible: box.heading !== "" && actions.contentY <= actions.originY + 0.5
                width: parent.width
                u: box.u
                text: box.heading
            }
        }

        // Brings the current row into view and keeps it clear of the fade at the edge that hides
        // rows (`spaceL` high, T-450): it is never drawn under a fade it could have been moved from. The first row
        // shows what stands over it when both have room; a row too high to clear both fades stands in the middle,
        // one higher than the region shows its end (the running strip: its name is there, over it only room for the ring).
        function reveal() {
            const item = currentItem
            if (!item)
                return
            const fade = Theme.spaceL * box.u
            let y = contentY
            if (box.onBar)
                y = originY
            else if (currentIndex === 0 && item.y + item.height - originY <= height)
                y = originY
            else if (item.height + 2 * fade > height)
                y = item.y + Math.max(item.height - height, (item.height - height) / 2)
            else if (item.y - y < fade)
                y = item.y - fade
            else if (item.y + item.height - y > height - fade)
                y = item.y + item.height + fade - height
            contentY = Math.max(originY, Math.min(originY + contentHeight - height, y))
        }
        // The current row's place decides. A row is current before the view has laid it out, at 0 or at an estimate: its real
        // place comes with the layout, as a change of its y. A row may grow, too (the game card when "Paused" arrives).
        onCurrentItemChanged: reveal()
        Connections {
            target: actions.currentItem
            function onYChanged() { actions.reveal() }
            function onHeightChanged() { actions.reveal() }
        }
        onHeightChanged: reveal()
        onContentHeightChanged: reveal()
        onOriginYChanged: reveal()
        // Not while the Hub is closed, nor for a list that is only being built.
        onCurrentIndexChanged: if (activeFocus) Sfx.navigate()
        // A held A acts once: what it opened may have put another row under it (Power: Sleep).
        Keys.onReturnPressed: event => ControlState.once(event, () => box.activate(box.currentKey))
        Keys.onEnterPressed: event => ControlState.once(event, () => box.activate(box.currentKey))
        Keys.onPressed: event => {
            // Accepting a key also skips the list's own key navigation, so Up/Down are handled here.
            const row = box.rowOf(box.currentRow)
            const sideways = event.key === Qt.Key_Left || event.key === Qt.Key_Right
            const delta = event.key === (actions.LayoutMirroring.enabled ? Qt.Key_Left : Qt.Key_Right) ? 1 : -1
            event.accepted = true
            if (event.key === Qt.Key_Down) {
                incrementCurrentIndex()
            } else if (event.key === Qt.Key_Up && currentIndex <= 0) {
                box.upRequested()
            } else if (event.key === Qt.Key_Up) {
                if (row?.leftUp)
                    row.leftUp()
                decrementCurrentIndex()
            } else if (sideways) {
                if (row?.kind === "slider")
                    row.adjust(delta)
                else if (row?.kind === "choice")
                    box.stepChoice(row.key, delta)
                else if (row?.controls)
                    box.stepColumn(row, delta)
            } else if ((event.key === Qt.Key_Menu || event.key === Qt.Key_Delete) && row?.kind === "item") {
                // Start clears the item, as in the centre sheet; a pinned one has no clear().
                if (row.clear && !event.isAutoRepeat) {
                    Sfx.select()
                    row.clear()
                }
            } else {
                event.accepted = false
            }
        }

        delegate: HubRow {
            required property int index
            required property string modelData
            objectName: "quickMenuItem_" + modelData
            width: actions.width
            u: box.u
            row: box.rowOf(modelData)
            focused: ListView.isCurrentItem && actions.activeFocus
        }
    }

    // A fade's height: no more than the gap between the region's edge and the focused row, so that its ring is whole.
    readonly property real gapAbove: (actions.currentItem?.y ?? 0) - actions.contentY
    readonly property real gapBelow: actions.height - gapAbove - (actions.currentItem?.height ?? 0)
    function fadeHeight(gap) {
        const full = Theme.spaceL * u
        return onBar ? full : Math.max(0, Math.min(full, gap))
    }
    Rectangle {
        objectName: "hubMoreAbove"
        readonly property bool needed: actions.contentY > actions.originY + 1
        visible: needed
        anchors { left: parent.left; right: parent.right; top: parent.top }
        height: box.fadeHeight(box.gapAbove)
        gradient: Gradient {
            GradientStop { position: 0.0; color: Theme.glassOpaque }
            GradientStop { position: 1.0; color: Qt.alpha(Theme.glassOpaque, 0) }
        }
    }
    Rectangle {
        objectName: "hubMoreBelow"
        readonly property bool needed: actions.contentY + actions.height < actions.originY + actions.contentHeight - 1
        visible: needed
        anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
        height: box.fadeHeight(box.gapBelow)
        gradient: Gradient {
            GradientStop { position: 0.0; color: Qt.alpha(Theme.glassOpaque, 0) }
            GradientStop { position: 1.0; color: Theme.glassOpaque }
        }
    }
}
