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
//   { key, label, kind: "toggle" | "choice" | "slider" | "info" | "action" | "custom",
//     value(): the text at the right (toggle, choice, slider) or under the label (info; none: the label alone),
//     icon: an icon name before an info row's text (optional),
//     fraction(): 0..1, how far a slider's bar is full (slider),
//     activate(): Accept (absent: Accept does nothing), verb: its hint,
//     adjust(delta): Left/Right, delta -1 or +1 (slider),
//     choices(): [{ id, name, current }] and select(id) (choice; `async` when the answer comes later),
//     options(item): the row has an Options menu (Menu, or A held; A then acts on its release); `item` is what it is placed at,
//     component (custom): what stands in the row's pill (HubRowContent), `button` and spoken() its accessible role and name; `bare`: the component
//       draws the ground, the ring and the marks itself,
//     resumes: Accept does what B does, so B's hint is left out }
// The hints, the delegate, Accept and Left/Right all derive from `kind`. Descriptors hold no texts that move: the delegate reads
// `value()` in a binding. No row is a slider today: the kind waits for a game's own settings (RUY-407).
FocusScope {
    id: box
    objectName: "hubListBox"

    property real u: 1
    property var rows: []
    // HubTab.focusAfter of the tab whose rows these are.
    property var focusAfter: null
    // HubTab.firstKey.
    property string firstKey: ""
    property string heading: ""
    // How far the list goes on under this item (a fixed foot stands at its bottom, and there it does not).
    property real overhang: 0
    // The focus is on the tab bar over the list: no row has it, and the list shows its top.
    property bool onBar: false
    onOnBarChanged: actions.reveal()
    // A last row that stands under the list and does not scroll with it (a descriptor, null: none). Where the height has no room
    // for it beside one row clear of both fades (the large UI sizes), it is the list's last row instead.
    property var foot: null
    readonly property bool footFixed: foot !== null && height >= 324 * u        // token-ok: the Hub, 04 §5.11
    onFootChanged: rebuild()
    onFootFixedChanged: rebuild()
    // The focus is on it while it is fixed. The two are one after the other in `box`, and one of them has its focus.
    property bool atFoot: false
    onAtFootChanged: (atFoot ? footLoader : actions).focus = true
    onActiveFocusChanged: if (!activeFocus) hold.cancel()
    // The row whose Options menu is open ("" for none).
    property string anchoredKey: ""
    // How high the heading stands over the rows, with its gap.
    readonly property real headingHeight: actions.headerItem ? (actions.headerItem as Item).height : 0

    signal upRequested()
    // HubTab.keyUsed.
    signal keyUsed()

    readonly property alias contentHeight: actions.contentHeight

    // Every row's key, the foot's last, and those of the rows in the list. Its model holds the keys alone and follows them
    // (IdModel), so that a row keeps its item, and an Options menu its place, when another one comes or goes.
    property var itemKeys: []
    property var listKeys: []
    // The row that has the focus ("" while there is none).
    readonly property string currentKey: (atFoot ? itemKeys[itemKeys.length - 1] : listKeys[actions.currentIndex]) ?? ""
    onCurrentKeyChanged: hold.cancel()
    onRowsChanged: {
        rebuild()
        settleChoices()
    }

    function rebuild() {
        const own = rows.map(r => r.key)
        const next = foot === null ? own : own.concat([foot.key])
        const inList = footFixed ? own : next
        if (JSON.stringify([next, inList]) === JSON.stringify([itemKeys, listKeys]))
            return
        const before = itemKeys
        const was = atFoot ? before.length - 1 : actions.currentIndex               // read before the model moves it
        const current = before[was] ?? ""
        rowIds.sync(inList)
        listKeys = inList
        itemKeys = next
        // A row that vanished (a pad unplugged, an app that ended) hands the focus to the row that took its place, which follows
        // the nearest row above it that is still there (others may go with it); else to the last one, unless its tab names
        // another. The foot never takes it over: it does something else than the rows.
        const kept = current === "" ? -1 : next.indexOf(current)
        if (kept < 0 && current !== "")
            acceptGuard.restart()
        const at = kept < 0 && current !== "" && focusAfter ? next.indexOf(focusAfter(current, was)) : kept
        const above = before.slice(0, Math.max(0, was)).reverse().find(key => own.includes(key))
        select(at >= 0 ? at : Math.max(0, Math.min(own.indexOf(above) + 1, own.length - 1)))
    }
    function select(at) {
        atFoot = footFixed && at === itemKeys.length - 1
        actions.currentIndex = Math.min(at, listKeys.length - 1)
    }
    // The row the player comes to: `firstKey`'s, else the first.
    readonly property int firstAt: Math.max(0, itemKeys.indexOf(firstKey))
    function toFirst() {
        acceptGuard.stop()
        select(firstAt)
        actions.positionViewAtBeginning()
        actions.reveal()
    }
    // To the row `key`, where there is one: the rows are about to go, and it stays (Clear all).
    function toRow(key) {
        const at = itemKeys.indexOf(key)
        if (at < 0)
            return
        acceptGuard.restart()
        select(at)
    }

    // ---- what a row does -----------------------------------------------------------------------------------------------
    function rowOf(key) { return rows.find(r => r.key === key) ?? (foot?.key === key ? foot : null) }
    readonly property var current: rowOf(currentKey)
    function activate(key) {
        const row = rowOf(key)
        if (row === null || (row.kind !== "choice" && !row.activate))
            return                          // a reading, or a pinned item with nothing to run: silent
        Sfx.select()
        if (row.kind === "choice")
            stepChoice(key, 1)
        else
            row.activate()
    }
    function openOptions() { current.options(actions.currentItem) }
    // Accept on a row with an Options menu acts on its release, as on every card (02 §1.7).
    AcceptHold {
        id: hold
        objectName: "hubHold"
        onTapped: box.activate(box.currentKey)
        onLongPressed: box.openOptions()
    }
    // Elsewhere a held A acts once: what it opened may have put another row under it (Power: Sleep).
    function accept(event) {
        keyUsed()
        if (acceptGuard.running)
            event.accepted = true
        else if (current?.options)
            event.accepted = hold.press(event)
        else
            ControlState.once(event, () => activate(currentKey))
    }

    AcceptGuard {
        id: acceptGuard
        objectName: "hubAcceptGuard"
    }

    // What the buttons do on the focused row (Back is the owner's). Left/Right is named where it changes a value.
    readonly property var hints: {
        const row = current
        if (row === null)
            return []
        const accept = verb => row.activate ? [{ action: "accept", text: row.verb ?? verb }] : []
        switch (row.kind) {
        case "slider": return [...accept(qsTr("Select")), { actions: ["left", "right"], text: qsTr("Adjust") }]
        case "choice": return row.choices().length < 2 ? []
                              : [{ action: "accept", text: qsTr("Next") }, { actions: ["left", "right"], text: qsTr("Change") }]
        case "toggle": return accept(qsTr("Toggle"))
        }
        return [...accept(qsTr("Open")), ...(row.options ? [{ action: "options", text: qsTr("Options") }] : [])]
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

    IdModel { id: rowIds }

    ListView {
        id: actions
        objectName: "hubRows"
        focus: true
        Accessible.role: Accessible.List
        Accessible.name: currentItem ? currentItem.Accessible.name : qsTr("Ruya Hub")

        anchors { left: parent.left; right: parent.right; top: parent.top }
        height: box.height + (box.footFixed ? -footLoader.height - Theme.spaceM * box.u : box.overhang)
        spacing: Theme.spaceS * box.u
        interactive: false
        keyNavigationEnabled: true
        clip: true
        cacheBuffer: 4000 * box.u           // the lists are short: with every row there the content's height is no estimate
        model: rowIds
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
        // rows (`spaceL` high, T-450): it is never drawn under a fade it could have been moved from. The first row, or the one
        // the player comes to, shows what stands over it when both have room; a row too high to clear both fades stands
        // `spaceXs` under the top, where the content goes on that far, so that the top of the next one shows. One that is
        // being read (`readOn`) stays where it is.
        function reveal() {
            const item = currentItem
            if (!item)
                return
            const fade = Theme.spaceL * box.u, span = readSpan(item)
            let y = contentY
            if (box.onBar)
                y = originY
            else if (currentIndex <= box.firstAt && item.y + item.height - originY <= height)
                y = originY
            else if (span)
                y = y < span.from - 0.5 || y > span.to + 0.5 ? span.from : y
            else if (item.height + 2 * fade > height)
                y = item.y - Theme.spaceXs * box.u
            else if (item.y - y < fade)
                y = item.y - fade
            else if (item.y + item.height - y > height - fade)
                y = item.y + item.height + fade - height
            contentY = Math.max(originY, Math.min(originY + contentHeight - height, y))
        }
        // A row higher than the list (a long notification) is read from its top to its end with Down and Up before they leave
        // it: where that starts and ends, as `contentY`; null for a row that fits.
        function readSpan(row) {
            const gap = Theme.spaceXs * box.u, end = Math.min(row.y + row.height + gap, originY + contentHeight)
            return row.height + gap <= height ? null : { from: row.y - gap, to: end - height }
        }
        // One step through it, a line less than what the two fades leave, so that no line is missed. False at its end.
        function readOn(step) {
            const span = currentItem ? readSpan(currentItem) : null
            if (!span)
                return false
            const line = Math.round(Theme.typeBody * Theme.lineFactor * box.u)
            const y = Math.max(span.from, Math.min(span.to, contentY + step * Math.max(line, height - 2 * Theme.spaceL * box.u - line)))
            if (Math.abs(y - contentY) < 1)
                return false
            contentY = y
            Sfx.navigate()
            return true
        }
        // The current row's place decides. A row is current before the view has laid it out, at 0 or at an estimate: its real
        // place comes with the layout, as a change of its y.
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
        Keys.onReturnPressed: event => box.accept(event)
        Keys.onEnterPressed: event => box.accept(event)
        Keys.onReleased: event => { event.accepted = hold.release(event) }
        Keys.onPressed: event => {
            // Accepting a key also skips the list's own key navigation, so Up/Down are handled here.
            const row = box.current
            const sideways = event.key === Qt.Key_Left || event.key === Qt.Key_Right
            const delta = event.key === (actions.LayoutMirroring.enabled ? Qt.Key_Left : Qt.Key_Right) ? 1 : -1
            const step = event.key === Qt.Key_Down ? 1 : event.key === Qt.Key_Up ? -1 : 0
            event.accepted = true
            if (step !== 0)
                acceptGuard.stop()
            if (step !== 0 && readOn(step)) {
                // it is still the current row
            } else if (event.key === Qt.Key_Down && box.footFixed && currentIndex === count - 1) {
                box.atFoot = true
                Sfx.navigate()
            } else if (event.key === Qt.Key_Down) {
                incrementCurrentIndex()
            } else if (event.key === Qt.Key_Up && currentIndex <= 0) {
                box.upRequested()
            } else if (event.key === Qt.Key_Up) {
                decrementCurrentIndex()
            } else if (sideways) {
                if (row?.kind === "slider")
                    row.adjust(delta)
                else if (row?.kind === "choice")
                    box.stepChoice(row.key, delta)
            } else if (event.key === Qt.Key_Menu && row?.options) {
                if (!event.isAutoRepeat)
                    box.openOptions()
            } else {
                event.accepted = false
            }
            if (event.accepted || event.key === Qt.Key_Menu)
                box.keyUsed()
        }

        delegate: HubRow {
            required property int index
            required property string itemId
            objectName: "quickMenuItem_" + itemId
            width: actions.width
            u: box.u
            row: box.rowOf(itemId)
            focused: ListView.isCurrentItem && !box.atFoot && actions.activeFocus
            anchored: box.anchoredKey === itemId
            holdShown: focused && hold.ringShown
            holdProgress: hold.ringProgress
        }
    }

    // Down from the last row leads here and Up back to it: the list stays on that row meanwhile. It is one button.
    Loader {
        id: footLoader
        active: box.footFixed
        visible: active
        anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
        height: Theme.buttonHeight * box.u
        Keys.onReturnPressed: event => box.accept(event)
        Keys.onEnterPressed: event => box.accept(event)
        Keys.onUpPressed: {
            acceptGuard.stop()
            if (actions.count > 0) {
                box.atFoot = false
                Sfx.navigate()
            } else {
                box.upRequested()
            }
        }
        Keys.onDownPressed: {}
        sourceComponent: HubRow {
            focus: true
            objectName: "quickMenuItem_" + (box.foot?.key ?? "")
            u: box.u
            row: box.foot
            focused: activeFocus
        }
    }

    // A fade's height: no more than the gap between the region's edge and the focused row, so that its ring is whole. Over a row
    // that goes on past that edge it is the whole fade.
    readonly property real gapAbove: (actions.currentItem?.y ?? 0) - actions.contentY
    readonly property real gapBelow: actions.height - gapAbove - (actions.currentItem?.height ?? 0)
    function fadeHeight(gap) {
        const full = Theme.spaceL * u
        return onBar || atFoot || gap < -1 ? full : Math.max(0, Math.min(full, gap))
    }
    Rectangle {
        objectName: "hubMoreAbove"
        readonly property bool needed: actions.contentY > actions.originY + 1
        visible: needed
        anchors { left: parent.left; right: parent.right; top: actions.top }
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
        anchors { left: parent.left; right: parent.right; bottom: actions.bottom }
        height: box.fadeHeight(box.gapBelow)
        gradient: Gradient {
            GradientStop { position: 0.0; color: Qt.alpha(Theme.glassOpaque, 0) }
            GradientStop { position: 1.0; color: Theme.glassOpaque }
        }
    }
}
