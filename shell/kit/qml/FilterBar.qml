pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit

// The filter bar of a content page (RUY-1912, 04 §5.8, 02 §1.11): one row 76 u high (`buttonHeight`) across the
// page's place, its items `spaceS` apart. Left to right: the Search field, one chip per chosen filter value, "+N more"
// when the chips do not fit, Clear all with two or more filters on or with search words; at the right end
// the buttons (Filter, Sort & view), each opening its FilterSheet in `overlay` (the page's modal layer).
//
// Everything is data and names nothing of Games (the Store adopts it with other groups):
//   groups   [{ key, title, kind, label, values: [{ key, label, on }] }], kind "multi" | "single" | "choice"
//            (FilterSheet); the chosen values of the "multi" groups are the chips, in group and value order.
//   buttons  [{ title, icon, groupKeys }]: a button is there while at least one of its groups is shown (two or more
//            values), and its sheet holds those groups.
//   query    the search words ("" for none).
// The owner keeps the state and writes every change back into `groups` and `query`:
//   toggled(group, value)    a chip's Accept (the value goes off) or a "multi" row of a sheet
//   chosen(group, value)     a "single" or "choice" row of a sheet
//   cleared()                Clear all: every filter and the search words
//   searchRequested()        Accept on the Search field (the owner opens its TextEntry)
//   exitUp() / exitDown()    Up / Down from the bar (the nav above, the grid below)
// Left/Right move along the bar and stop at its ends. A held Up or Down stops at the bar: only a new press leaves it. Back, LB/RB and the rest bubble to the page; a held Back stops
// here (one level: the press that closed a sheet does not leave the page as well). Entering the bar (forceActiveFocus)
// lands on the item it last had, else on the first button.
FocusScope {
    id: bar

    property real u: 1
    property var groups: []
    property var buttons: []          // glyph-ok: the bar's Filter and Sort & view buttons, not a hint
    property string query: ""
    property Item overlay: null

    signal toggled(string group, string value)
    signal chosen(string group, string value)
    signal cleared()
    signal searchRequested()
    signal exitUp()
    signal exitDown()

    implicitHeight: Theme.buttonHeight * u
    height: implicitHeight

    readonly property real gap: Theme.spaceS * u
    readonly property bool sheetOpen: sheet.shown

    // ---- what the bar shows ----
    readonly property var shownGroupKeys: groups.filter(g => (g.values ?? []).length >= 2).map(g => g.key)
    // The chosen values of the "multi" groups, in the sheet's order.
    readonly property var chosenValues: {
        const out = []
        for (const g of groups) {
            if (g.kind !== "multi")
                continue
            for (const v of g.values ?? []) {
                if (v.on === true)
                    out.push({ id: "chip:" + g.key + ":" + v.key, kind: "chip", group: g.key, value: v.key, label: v.label })
            }
        }
        return out
    }
    readonly property int filterCount: chosenValues.length + (query !== "" ? 1 : 0)
    readonly property bool clearShown: filterCount >= 2 || query !== ""
    // Indexes into `buttons` of the buttons that are there.
    readonly property var shownButtons: {
        const out = []
        for (let i = 0; i < buttons.length; ++i) {
            if ((buttons[i].groupKeys ?? []).some(k => shownGroupKeys.indexOf(k) >= 0))
                out.push(i)
        }
        return out
    }

    // The fold (04 §5.8 "Order and fold"): the room for the chips is the bar's width less the Search field, the buttons
    // and a `spaceS` after each; when the chips and Clear all do not fit, the chips from the end fold into "+N more",
    // which stays before Clear all. Real text widths: a TextMetrics in the pill's own font measures a label exactly as
    // the pill lays it out, so the fold is a function (it sets the metrics' text), run at once on every change of what
    // it reads.
    property real room: 0
    function moreText(n) {
        return squeeze >= 2 ? "+" + n : qsTr("+%1 more").arg(n)
    }

    // What gives way where even the wholly folded bar is wider than its place (a large UI size, a wide overscan; 04 §5.8
    // "Room"), each step on top of the one before: 0 nothing; 1 the buttons are their icons; 2 so is the Search field, and
    // "+N more" is "+N"; 3 Clear all goes (the Search field and the sheets still clear each filter). The accessible names stay.
    property int squeeze: 0
    readonly property int squeezeMost: 3
    readonly property bool clearDrawn: clearShown && squeeze < 3

    function searchWidthAt(level) {
        if (level >= 2)
            return measureButton.iconOnlyWidth
        return measureButton.widthFor(query === "" ? textWidth(measureGhost, qsTr("Search"))
                                                   : Math.min(textWidth(measureButton, query), searchCap * u))
    }
    function buttonsWidthAt(level) {
        let sum = 0
        for (const i of shownButtons)
            sum += (level >= 1 ? measureButton.iconOnlyWidth : pillWidth(measureButton, buttons[i].title ?? "")) + gap
        return sum
    }
    function roomAt(level) {
        return width - searchWidthAt(level) - gap - buttonsWidthAt(level)
    }
    // The least the chips take at `level`: all of them folded, and Clear all.
    function leastWidthAt(level) {
        const n = chosenValues.length
        const parts = []
        if (n > 0)
            parts.push(pillWidth(measureGhost, level >= 2 ? "+" + n : qsTr("+%1 more").arg(n)))
        if (clearShown && level < 3)
            parts.push(pillWidth(measureGhost, qsTr("Clear all")))
        return parts.reduce((a, b) => a + b, 0) + Math.max(0, parts.length - 1) * gap
    }
    function squeezeNeeded() {
        let level = 0
        while (level < squeezeMost && width > 0 && leastWidthAt(level) > roomAt(level) + 0.5)
            ++level
        return level
    }
    TextMetrics { id: metrics }
    function textWidth(pill, words) {
        metrics.font = pill.labelFont
        metrics.text = words
        return metrics.advanceWidth
    }
    function pillWidth(pill, words) {
        return pill.widthFor(textWidth(pill, words))
    }
    // Measures only: never shown, never focused (the chip's and the plain pill's paddings and fonts).
    FilterChip { id: measureChip; visible: false; u: bar.u; removable: true; filterOn: true; maxTextWidth: bar.chipCap }
    FilterChip { id: measureGhost; visible: false; u: bar.u; weight: Font.Normal }
    FilterChip { id: measureButton; visible: false; u: bar.u; iconName: "sort" }
    readonly property real chipCap: 320            // token-ok: component-local, the chip's label cap (04 §5.8)
    readonly property real searchCap: 240          // token-ok: component-local, the search words' cap (04 §5.8)

    // { entries: [{ id, kind, group, value, label }] in bar order, xs: { id: x }, folded: N }
    property var plan: ({ entries: [], xs: ({}), folded: 0 })
    readonly property int foldedCount: plan.folded
    readonly property var foldInputs: [chosenValues, width, query, shownButtons, buttons, clearShown, qsTr("Clear all"), qsTr("Search"), qsTr("+%1 more"), u,
                                       measureChip.labelFont, measureChip.implicitWidth, measureGhost.labelFont, measureGhost.implicitWidth,
                                       measureButton.labelFont, measureButton.implicitWidth, measureButton.iconOnlyWidth]
    onFoldInputsChanged: relayout()
    Component.onCompleted: relayout()

    function relayout() {
        squeeze = squeezeNeeded()
        room = roomAt(squeeze)
        const chips = chosenValues
        const chipWidths = chips.map(c => pillWidth(measureChip, c.label))
        const clearW = clearDrawn ? pillWidth(measureGhost, qsTr("Clear all")) : 0
        let shown = chips.length
        let moreW = 0
        for (; shown > 0; --shown) {
            const folded = chips.length - shown
            moreW = folded > 0 ? pillWidth(measureGhost, moreText(folded)) : 0
            const widths = chipWidths.slice(0, shown).concat(folded > 0 ? [moreW] : [], clearDrawn ? [clearW] : [])
            const total = widths.reduce((a, b) => a + b, 0) + Math.max(0, widths.length - 1) * gap
            if (total <= room + 0.5)
                break
        }
        if (shown === 0 && chips.length > 0)
            moreW = pillWidth(measureGhost, moreText(chips.length))
        const entries = chips.slice(0, shown)
        const widths = chipWidths.slice(0, shown)
        if (shown < chips.length) {
            entries.push({ id: "more", kind: "more", group: "", value: "", label: "" })
            widths.push(moreW)
        }
        if (clearDrawn) {
            entries.push({ id: "clear", kind: "clear", group: "", value: "", label: "" })
            widths.push(clearW)
        }
        // Their x, from the Search field's right edge, `spaceS` apart.
        let x = searchWidthAt(squeeze) + gap
        const xs = {}
        for (let k = 0; k < entries.length; ++k) {
            xs[entries[k].id] = x
            x += widths[k] + gap
        }
        // Only a removal glides (04 §5.8 "Motion"): the others move into the room the removed chip leaves. Anything else
        // (the first layout, a longer search, a new chip) is a cut.
        const ids = entries.map(e => e.id)
        let removing = false
        for (let i = 0; i < chipModel.count; ++i) {
            if (!chipModel.get(i).leaving && ids.indexOf(chipModel.get(i).uid) < 0)
                removing = true
        }
        gliding = animated && removing
        if (gliding)
            glideEnd.restart()
        plan = { entries: entries, xs: xs, folded: chips.length - shown }
        sync()
    }

    // ---- the chips: a model kept in step with the plan, so a removed chip can fade while the others glide ----
    ListModel { id: chipModel }
    // A cut while a sheet is open (its changes apply behind it in one frame, 04 §5.8 "Live"); under reduced motion every
    // duration is 0, so a removed chip fades out at once and dropFaded() takes it.
    readonly property bool animated: !sheet.shown
    // The others glide while a removal moves them (relayout()).
    property bool gliding: false
    Timer {
        id: glideEnd
        interval: Math.max(Theme.glideMs, Theme.focusMs)
        onTriggered: bar.gliding = false
    }

    function sync() {
        const ids = plan.entries.map(e => e.id)
        for (let i = chipModel.count - 1; i >= 0; --i) {
            const e = chipModel.get(i)
            const wanted = ids.indexOf(e.uid) >= 0
            if (!wanted && !e.leaving) {
                const item = itemOf(e.uid)
                if (animated && item) {
                    chipModel.setProperty(i, "frozenX", item.x)
                    chipModel.setProperty(i, "leaving", true)
                } else {
                    chipModel.remove(i)
                }
            } else if (wanted && e.leaving) {
                chipModel.setProperty(i, "leaving", false)
            }
        }
        for (const e of plan.entries) {
            if (!modelHas(e.id))
                chipModel.append({ uid: e.id, kind: e.kind, group: e.group, value: e.value, caption: e.label, leaving: false, frozenX: 0 })
        }
        Qt.callLater(settleFocus)
    }
    function modelHas(id) {
        for (let i = 0; i < chipModel.count; ++i) {
            if (chipModel.get(i).uid === id)
                return true
        }
        return false
    }
    // The removed chips that have faded out (one call for all: Qt.callLater runs a function once per turn).
    function dropFaded() {
        for (let i = chipModel.count - 1; i >= 0; --i) {
            const item = chipRepeater.itemAt(i)
            if (chipModel.get(i).leaving && (!item || item.opacity === 0))
                chipModel.remove(i)
        }
    }
    // The Repeater's item i is the model's entry i.
    function itemOf(id) {
        for (let i = 0; i < chipModel.count; ++i) {
            if (chipModel.get(i).uid === id)
                return chipRepeater.itemAt(i)
        }
        return null
    }
    function labelOf(group, value) {
        const c = chosenValues.find(v => v.group === group && v.value === value)
        return c ? c.label : ""
    }

    // ---- focus ----
    // The bar's stops in order: Search, the chips, +N more, Clear all, the buttons.
    function stops() {
        const out = [searchChip]
        for (const e of plan.entries) {
            const item = itemOf(e.id)
            if (item)
                out.push(item)
        }
        for (const i of shownButtons) {
            const b = buttonRepeater.itemAt(i)
            if (b)
                out.push(b)
        }
        return out
    }
    function firstButton() {
        return shownButtons.length > 0 ? buttonRepeater.itemAt(shownButtons[0]) : searchChip
    }
    function chipItems() {
        return plan.entries.filter(e => e.kind === "chip").map(e => itemOf(e.id)).filter(i => i !== null)
    }

    // What the focus last rested on, to find its place when it goes (a chip removed, Clear all or a button gone).
    property string lastKind: ""
    property int lastChipIndex: -1
    function noteFocus(item) {
        lastKind = item === searchChip ? "search" : (item.kind ?? "button")
        lastChipIndex = lastKind === "chip" ? chipItems().indexOf(item) : -1
    }

    // When the bar has the focus but none of its stops does (the focused chip was removed or folded, Clear all or a
    // button went, or the bar is entered with nothing remembered): a removed chip's place goes to the next chip, else
    // the previous one, else the first button (Filter; Sort & view when Filter is not there); anything else to the
    // first button (04 §5.8 "Focus and keys").
    function settleFocus() {
        if (!bar.activeFocus || sheet.shown)
            return
        const list = stops()
        if (list.some(s => s.activeFocus))
            return
        let target = firstButton()
        if (lastKind === "chip") {
            const chips = chipItems()
            if (lastChipIndex >= 0 && lastChipIndex < chips.length)
                target = chips[lastChipIndex]
            else if (chips.length > 0 && lastChipIndex > 0)
                target = chips[Math.min(lastChipIndex - 1, chips.length - 1)]
        }
        target.forceActiveFocus()
    }
    onActiveFocusChanged: if (activeFocus) Qt.callLater(settleFocus)

    function step(delta) {
        const list = stops()
        const at = list.findIndex(s => s.activeFocus)
        const next = Math.max(0, Math.min(list.length - 1, (at < 0 ? 0 : at) + delta))
        if (next !== at) {
            list[next].forceActiveFocus()
            Sfx.navigate()
        }
    }

    // ---- the hint bar: the page shows these while the bar has the focus ----
    readonly property var hints: {
        const back = { action: "back", text: qsTr("Back") }
        const sections = { actions: ["tabPrev", "tabNext"], text: qsTr("Sections") }
        const kind = lastKind
        const verb = kind === "chip" ? qsTr("Remove") : kind === "clear" ? qsTr("Clear all") : qsTr("Open")
        return [{ action: "accept", text: verb }, back, sections]
    }

    // ---- the sheets ----
    property Item sheetOpener: null
    property int sheetButton: -1
    function openSheet(buttonIndex, startGroup, startValue, opener) {
        const b = buttons[buttonIndex]
        sheetOpener = opener
        sheetButton = buttonIndex
        sheet.title = b.title ?? ""
        sheet.groupKeys = b.groupKeys ?? []
        sheet.open(startGroup, startValue)
    }
    // "+N more": the sheet that holds the first value without a chip, on that value.
    function openMore(opener) {
        const first = chosenValues[chosenValues.length - foldedCount]
        const at = shownButtons.find(i => (buttons[i].groupKeys ?? []).indexOf(first.group) >= 0)
        if (at !== undefined)
            openSheet(at, first.group, first.value, opener)
    }
    function sheetClosed() {
        // The opener if it is still on the bar, else the sheet's button, else the first button.
        const list = stops()
        const own = sheetButton >= 0 ? buttonRepeater.itemAt(sheetButton) : null
        const target = list.indexOf(sheetOpener) >= 0 ? sheetOpener : list.indexOf(own) >= 0 ? own : firstButton()
        sheetOpener = null
        sheetButton = -1
        target.forceActiveFocus()
    }

    FilterSheet {
        id: sheet
        objectName: "filterSheet"
        property var groupKeys: []
        parent: bar.overlay ? bar.overlay : bar
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        u: bar.u
        groups: bar.groups.filter(g => groupKeys.indexOf(g.key) >= 0)
        onToggled: (group, value) => bar.toggled(group, value)
        onChosen: (group, value) => bar.chosen(group, value)
        onClosed: bar.sheetClosed()
    }

    // ---- the items ----
    FilterChip {
        id: searchChip
        objectName: "filterSearch"
        u: bar.u
        iconName: "search"
        text: bar.query !== "" ? bar.query : qsTr("Search")
        placeholder: bar.query === ""
        filterOn: bar.query !== ""
        iconOnly: bar.squeeze >= 2
        maxTextWidth: bar.query !== "" ? bar.searchCap : 0
        accessibleName: bar.query !== "" ? qsTr("Search: %1. Press %2 to change").arg(bar.query).arg(bar.acceptWord) : qsTr("Search")
        onActiveFocusChanged: if (activeFocus) bar.noteFocus(searchChip)
        onAccepted: bar.searchRequested()
    }

    // The accept button's word on the pad in use (Glyphs), for the accessible names.
    readonly property string acceptWord: Glyphs.glyphFor("accept", InputSource.activeFamily, InputSource.confirmButton).name

    Repeater {
        id: chipRepeater
        model: chipModel
        delegate: FilterChip {
            id: chipItem
            required property string uid
            required property string kind
            required property string group
            required property string value
            required property bool leaving
            required property real frozenX
            required property string caption
            readonly property string entryId: uid
            objectName: kind === "chip" ? "filterChip_" + group + "_" + value : kind === "more" ? "filterMore" : "filterClear"
            u: bar.u
            x: leaving ? frozenX : (bar.plan.xs[entryId] ?? frozenX)
            enabled: !leaving
            removable: kind === "chip"
            filterOn: kind === "chip"
            weight: kind === "chip" ? Theme.weightDemiBold : Font.Normal
            maxTextWidth: kind === "chip" ? bar.chipCap : 0
            text: kind === "chip" ? bar.labelOf(group, value) || caption
                : kind === "more" ? bar.moreText(bar.foldedCount) : qsTr("Clear all")
            accessibleName: kind === "chip" ? qsTr("%1, filter on. Press %2 to remove").arg(text).arg(bar.acceptWord)
                          : kind === "more" ? qsTr("%1 more filters").arg(bar.foldedCount) : text
            opacity: leaving ? 0 : 1
            Behavior on x { enabled: bar.gliding; NumberAnimation { duration: Theme.glideMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeGlide } }
            Behavior on opacity { enabled: bar.animated; NumberAnimation { duration: Theme.focusMs } }
            onOpacityChanged: if (leaving && opacity === 0) Qt.callLater(bar.dropFaded)
            onActiveFocusChanged: if (activeFocus) bar.noteFocus(chipItem)
            onAccepted: {
                if (kind === "chip") {
                    bar.toggled(group, value)
                } else if (kind === "more") {
                    bar.openMore(chipItem)
                } else {
                    bar.firstButton().forceActiveFocus()
                    bar.cleared()
                }
            }
        }
    }

    Row {
        id: buttonRow
        anchors.right: parent.right
        height: parent.height
        spacing: bar.gap
        Repeater {
            id: buttonRepeater
            model: bar.buttons
            delegate: FilterChip {
                id: button
                required property int index
                required property var modelData
                readonly property string kind: "button"
                objectName: "filterButton_" + index
                visible: bar.shownButtons.indexOf(index) >= 0
                u: bar.u
                iconName: modelData.icon ?? ""
                iconOnly: bar.squeeze >= 1
                text: modelData.title ?? ""
                accessibleName: bar.holdsFilters(index) && bar.filterCount > 0
                                ? qsTr("%1, %n filter(s) on", "", bar.filterCount).arg(text) : text
                onActiveFocusChanged: if (activeFocus) bar.noteFocus(button)
                onAccepted: bar.openSheet(index, "", "", button)
            }
        }
    }
    // Whether a button's sheet holds a "multi" group (its accessible name counts the filters on).
    function holdsFilters(index) {
        const keys = buttons[index].groupKeys ?? []
        return groups.some(g => g.kind === "multi" && keys.indexOf(g.key) >= 0)
    }

    Keys.onPressed: event => {
        switch (event.key) {
        case Qt.Key_Left:
            step(-1)
            break
        case Qt.Key_Right:
            step(1)
            break
        case Qt.Key_Up:
            if (!event.isAutoRepeat)
                exitUp()
            break
        case Qt.Key_Down:
            if (!event.isAutoRepeat)
                exitDown()
            break
        default:
            // A held Back that closed a sheet repeats here: one level, so the repeats do not leave the page too.
            if (!(BackKey.isBackOrBackspace(event.key) && event.isAutoRepeat))
                return
        }
        event.accepted = true
    }
}
