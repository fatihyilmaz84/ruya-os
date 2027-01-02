import QtQuick
import RuyaKit

// Body of one Settings category: a vertical stack of settings rows. Up/Down move between the
// rows (clamped; so do Tab / Shift+Tab), Left/Back hand focus back to the category list
// (exitRequested). Rows keep the keys they use (Left/Right on a ChoiceRow or SliderRow never reach this pane).
// Being a FocusScope, the pane remembers its last focused row: forceActiveFocus() on it
// re-enters at that row. Rows live in a Flickable that follows focus, so a pane may have
// more rows than fit on the screen.
FocusScope {
    id: pane

    property real u: 1

    // No room for a long name beside what a row draws at its right (a pane at a UI size of 200 %): such a row gives the name a
    // line of its own (`SettingControl.trailingLine`). Internal (RUY-2318).
    readonly property bool narrow: width < minWidth
    // The least a pane beside a fixed column gets (04 §5.20); under it a row is `narrow`.
    readonly property real minWidth: 480 * u            // token-ok: component-local, 04 §5.7, §5.20

    // Rows whose name does not fit beside what they draw at their right change their form (04 §5.20).
    property bool twoLineRows: false
    // Steps and toggles do nothing while the setting behind the rows is still being read (RUY-2499).
    property bool rowsHeld: false

    // What the buttons do while this pane has focus (the hint bar, T-158): a list of
    // { button, text }. By default the focused row's own (`SettingControl.hints`, by kind, RUY-512); a pane that sets
    // `hints:` itself still wins (a pane with nothing to select sets `hints: [{ action: "back", text: qsTr("Back") }]`).
    // A dimmed row names no A: the hint bar's resolver drops it (ControlState.resolveHints, ADR-054), so a pane never filters.
    property var hints: ownHints
    // The pane's own hints: a pane that overrides `hints` for one row of its own falls back to these.
    readonly property var ownHints: focusedRow ? focusedRow.hints
                       : focusableCount > 0 && !isNote(focusedItem) ? [{ action: "accept", text: qsTr("Select") }, { action: "back", text: qsTr("Back") }]
                       : [{ action: "back", text: qsTr("Back") }]

    // The item of the column that holds the active focus now, or null. Read from the window, so it
    // follows every move without a handler per row.
    readonly property Item focusedItem: {
        let item = Window.window ? Window.window.activeFocusItem : null
        while (item && item.parent !== column)
            item = item.parent
        return item
    }
    readonly property Item focusedRow: focusedItem as SettingControl

    function isNote(item) {
        return (item as SettingNote) !== null || (item as GlyphNote) !== null
    }
    function isStop(item) {
        return ((item as SettingNote)?.stop ?? (item as GlyphNote)?.stop) === true
    }
    // The row the note at `list[k]` is about: the one over it, or for a note that stands first (in the column or under
    // a heading) the one under it (04 §5.20). `k` itself for a row, and for a note with no row at all.
    function ownerIndex(list, k) {
        if (!isNote(list[k]))
            return k
        let j = k - 1
        while (j >= 0 && isNote(list[j]))
            --j
        if (j >= 0 && (list[j] as SettingControl))
            return j
        j = k + 1
        while (j < list.length && isNote(list[j]))
            ++j
        return j < list.length ? j : k
    }
    // A note may stand on top of the view only with its row in the view too, so not under it. An alert may: it is news
    // of its own, and two refused rows are read together (RUY-2360).
    function mayLead(list, k) {
        return ownerIndex(list, k) >= k || isAlert(list[k])
    }
    // What the items lo..hi of the column take, from where `lo` is scrolled to (`topOf`), the notes at their height
    // without what a stop adds.
    function spanOf(list, lo, hi) {
        let span = -column.spacing - headroomOf(list[lo])
        for (let j = lo; j <= hi; ++j)
            span += column.spacing + (isNote(list[j]) ? list[j].naturalHeight : list[j].height)
        return span
    }
    // What stands over the first stop (a title, dots, a picture, a message) comes with it, from `top` up, as far as
    // `row` stays whole: going up ends there, so nothing else would bring it back (04 §5.20). Never a note without its
    // row on top.
    function overFirst(list, top, row) {
        for (let t = top - 1; t >= 0 && spanOf(list, t, row) <= pane.height + 0.5; --t) {
            if (mayLead(list, t))
                top = t
        }
        return top
    }
    // The row at `list[row]` and what is seen with it, `top` to `bottom`. What stands over it (a row's notes and their
    // heading, over the first row everything) keeps its place from the row up while it fits with it: a page or a group
    // opens with it. The note right under a heading counts with its heading, so that the two are read together where the
    // row is too much. A note under the row then counts from the topmost of those down to itself.
    // `k`, or the heading right over it.
    function headed(list, k) {
        return k > 0 && (list[k - 1] as GroupLabel) ? k - 1 : k
    }
    function rowRange(list, row) {
        const fits = (lo, hi) => spanOf(list, lo, hi) <= pane.height + 0.5
        const own = k => k >= 0 && k < list.length && isNote(list[k]) && ownerIndex(list, k) === row
        let top = row
        while (own(top - 1) && fits(headed(list, top - 1), row))
            --top
        if (headed(list, top) < top && fits(headed(list, top), row))
            top = headed(list, top)
        if (row === list.findIndex(r => (r as SettingControl) && r.enabled))
            top = overFirst(list, top, row)
        let bottom = row
        for (let k = row + 1; own(k); ++k) {
            if (fits(top, k))
                bottom = k
        }
        return { top: top, bottom: bottom }
    }
    // A note that is not seen with its row (`rowRange`) is a stop of its own (04 §5.20). One that the pane does not
    // hold by itself is none: a stop would show no more of it.
    function updateStops(list) {
        for (let k = 0; k < list.length; ++k) {
            if (!isNote(list[k]))
                continue
            const note = list[k]
            const owner = ownerIndex(list, k)
            const row = list[owner]
            const range = rowRange(list, owner)
            const stop = row !== note && (k < range.top || k > range.bottom)
                         && note.naturalHeight + 2 * Theme.spaceXs * u <= pane.height + 0.5
            if (!stop && note.focus)
                takeFocus(row)         // its row's, also while the pane is away (04 T-356)
            note.stop = stop
        }
    }

    default property alias rows: column.data
    // Between two rows. Internal (RUY-2482): a step of first setup gives it the step's own gap.
    property real rowSpacing: Theme.spaceS * u

    signal exitRequested()

    // Rows with an Options menu (RUY-1176, 02 §1.7): a pane whose rows have one sets `surfaceOptions` (the
    // contract of `Page.surfaceOptions`; SettingsPage hands the shown pane's to the Shell) and answers a row's
    // `optionsRequested` with the pane's own `optionsRequested(surface, itemId, row)`. `optionsOpenFor` is the
    // item id whose menu is open (the page feeds it): that row is `anchored`.
    property var surfaceOptions: null
    property string optionsOpenFor: ""
    signal optionsRequested(string surface, string itemId, Item anchor)

    // Grouped rows (RUY-1912, 04 §5.8 "the sheets"): a column of `GroupLabel`s, each over its rows. Off by default, so a
    // Settings pane keeps its look. On:
    //  - a label is drawn only together with its first row: the clip never ends on a label alone;
    //  - a label on top of the view sits flush: the view starts at its text, its `headroom` is scrolled past (the
    //    column's first label too);
    //  - the scroll cue (the peek rows) is on rows, never on a label;
    //  - LB/RB jump to the previous / next group's first row while the pane scrolls and holds two groups (`groupJumps`);
    //    otherwise they bubble on.
    property bool grouped: false
    // A grouped pane so low that few rows fit (a sheet at a large UI size, 04 §5.8 "Room"): the next row peeks, cut, into what
    // is left under the last whole one, and is the scroll cue. A label peeks only with some of its first row.
    // A pane lower than three rows does that by itself (04 §5.20).
    property bool nextPeeks: height > 0 && height < 3 * Theme.rowHeight * u + 2 * Theme.spaceS * u
    onNextPeeksChanged: updateView()
    // Left hands the focus back as Back does (a Settings pane returns to its category list). A pane with nothing on its
    // left (a sheet, where Left and Right act only on a row that uses them) sets it false: Left then does nothing.
    property bool leftExits: true
    // Down on the last row goes to this item (a sheet's buttons under its rows); null: it stays on the row.
    property Item below: null
    // Handing the focus back plays the back cue. A pane that is a tab's root sets it false: nothing is left, so Back and
    // Left are silent (the ROM Manager, 04 §5.6).
    property bool exitSound: true
    // The headroom of the column's first item when it is a label of a grouped pane: the view never shows it.
    readonly property real leadingHeadroom: {
        if (!grouped)
            return 0                   // an ungrouped pane (a 1000-row Activity list) never walks its rows here
        column.height                  // read again after every layout
        const list = laidOutRows()
        return list.length > 0 ? headroomOf(list[0]) : 0
    }
    // The height the rows want: the view's height with nothing scrolled away (a sheet sizes itself by it).
    readonly property real naturalHeight: Math.max(0, column.height - leadingHeadroom)
    readonly property bool groupJumps: {
        column.height
        return grouped && naturalHeight > pane.height + 0.5 && laidOutRows().filter(isLabel).length >= 2
    }

    function isLabel(item) {
        return grouped && (item as GroupLabel) !== null
    }
    // A heading on top of the view sits flush, its headroom scrolled past, in every pane: with it, a heading and its
    // first row may not both fit a low one (RUY-2542). The first item of an ungrouped pane keeps it: that is the top.
    function headroomOf(item) {
        const label = item as GroupLabel
        return label && (grouped || label.y > 0.5) ? label.headroom : 0
    }
    // Where an item's top is for the scroll: a label's text, else its own top.
    function topOf(item) {
        return item.y + headroomOf(item)
    }

    // The first focusable row of each group, in column order.
    function groupStarts() {
        const starts = []
        let afterLabel = false
        for (const r of laidOutRows()) {
            if (isLabel(r))
                afterLabel = true
            else if (afterLabel && (r as SettingControl) && r.enabled) {
                starts.push(r)
                afterLabel = false
            }
        }
        return starts
    }

    // LB/RB: the first row of the group `step` groups away from the focused row's (clamped).
    function jumpGroup(step) {
        const row = focusableRows().find(r => r.activeFocus)
        const starts = groupStarts()
        if (!row || starts.length === 0)
            return
        let at = 0
        for (let g = 0; g < starts.length; ++g) {
            if (starts[g].y <= row.y + 0.5)
                at = g
        }
        const next = Math.max(0, Math.min(starts.length - 1, at + step))
        if (next === at)
            return
        starts[next].forceActiveFocus()
        Sfx.navigate()
        ensureFocusedVisible()
    }

    // The visible part of the pane (Flickable plus clip). Rows are never drawn cut: scrolling
    // moves in whole rows (the top edge is always the top of a row) and the viewport ends at the
    // bottom of the last row that fits. Its height is therefore at most the pane's.
    readonly property Item viewport: view
    readonly property real scrollY: flick.contentY
    // Scroll cue (T-185): while rows exist beyond the first / last visible row, that row (the peek
    // row) is drawn at Theme.peekOpacity. Never the focused row or an alert note. Set by updatePeek().
    property Item peekAbove: null
    property Item peekBelow: null
    // The one row that stands out (picked up to be moved, HomePane): every other one is drawn at Theme.peekOpacity, and
    // what this one draws outside itself (it is raised, with a shadow) is not cut at the view's edge. Internal (RUY-2077):
    // the owner raises the row, keeps the focus in it, scrolls to it when the rows change places, and sets null again.
    property Item soloRow: null
    onSoloRowChanged: updatePeek()

    // The facts of the column get their hairline (RUY-512): a fact whose next visible item is a fact too
    // draws `ruleBelow`; the last fact of a run, a message and anything else never does. Called after
    // every layout of the column.
    function updateRules() {
        let prev = null
        for (let i = 0; i < column.children.length; ++i) {
            const c = column.children[i]
            if (!c || !c.visible || c.height <= 0)
                continue
            const row = c as SettingControl
            const fact = row !== null && row.flat && row.enabled
            if (prev)
                prev.ruleBelow = fact
            prev = fact ? row : null
            if (row)
                row.ruleBelow = false
        }
    }

    // What decides the hairlines, per child: visible, height > 0, flat, enabled. A row that changes one in
    // place (a kind, `enabled`, `flat`) may not change the column's height, so no relayout follows: this
    // binding re-evaluates on any of them and the rules are recomputed (RUY-542).
    readonly property string ruleKey: {
        let k = ""
        for (let i = 0; i < column.children.length; ++i) {
            const c = column.children[i]
            const row = c as SettingControl
            k += (c && c.visible && c.height > 0 ? "1" : "0") + (row && row.flat ? "f" : "-") + (row && row.enabled ? "e" : "-") + ","
        }
        return k
    }
    onRuleKeyChanged: Qt.callLater(updateRules)

    // Visible rows (and spacers) of the column in order, with a height.
    function laidOutRows() {
        const found = []
        for (let i = 0; i < column.children.length; ++i) {
            const r = column.children[i]
            if (r && r.visible && r.height > 0)
                found.push(r)
        }
        return found.sort((a, b) => a.y - b.y)
    }

    // Height of the viewport for the current scroll position: down to the bottom of the last row
    // that fits whole below the top edge (grouped: a label only with its first row).
    function updateView() {
        const fits = r => topOf(r) >= flick.contentY - 0.5 && r.y + r.height <= flick.contentY + pane.height + 0.5
        const list = laidOutRows()
        let best = 0
        let last = -1
        for (let k = 0; k < list.length; ++k) {
            const r = list[k]
            if (fits(r) && !(isLabel(r) && !(k + 1 < list.length && fits(list[k + 1])))) {
                best = Math.max(best, r.y + r.height - flick.contentY)
                last = k
            }
        }
        const next = nextPeeks && last >= 0 ? list.slice(last + 1).find(r => !isLabel(r)) : undefined
        const nextShows = next !== undefined && !isNote(next) && flick.contentY + pane.height - next.y >= Theme.spaceS * u
        view.height = best > 0 && !nextShows ? best : pane.height
        updatePeek()
    }

    // The first / last visible row is the peek row when rows exist beyond it; a row that is not
    // a peek row, or holds focus, is drawn whole. Rows ease their opacity (SettingControl).
    function updatePeek() {
        const list = laidOutRows()
        if (grouped) {
            // On rows only: the first and the last row in the view, while anything lies above / below the view.
            const top = flick.contentY
            const bottom = flick.contentY + view.height
            const shown = list.filter(r => !isLabel(r) && topOf(r) >= top - 0.5 && r.y + r.height <= bottom + 0.5)
            const first = shown.length > 0 ? shown[0] : null
            const last = shown.length > 0 ? shown[shown.length - 1] : null
            const above = list.length > 0 && top > topOf(list[0]) + 0.5 ? first : null
            const cut = list.find(r => !isLabel(r) && r.y < bottom - 0.5 && r.y + r.height > bottom + 0.5) ?? null
            const below = cut ?? (list.some(r => r.y + r.height > bottom + 0.5) ? last : null)
            setPeek(list, above, below)
            return
        }
        let first = -1
        let last = -1
        for (let k = 0; k < list.length; ++k) {
            const r = list[k]
            if (r.y + r.height > flick.contentY + 0.5 && first < 0)
                first = k
            if (r.y + r.height <= flick.contentY + view.height + 0.5)
                last = k
        }
        // The row that peeks, cut, is the cue itself; else the last whole one is.
        const bottom = flick.contentY + view.height
        const cut = nextPeeks ? list.find(r => !isNote(r) && r.y < bottom - 0.5 && r.y + r.height > bottom + 0.5) : undefined
        setPeek(list, first > 0 ? list[first] : null, cut ?? (last >= 0 && last < list.length - 1 ? list[last] : null))
    }

    // A note is dimmed with its row, never alone and never while its row has the focus: the row of `item`. An alert
    // note is never dimmed, also where its row is (04 §5 "Note under a row").
    function rowOf(list, item) {
        return item ? list[ownerIndex(list, list.indexOf(item))] : null
    }
    function isAlert(item) {
        return (item as SettingNote)?.alert === true
    }

    function setPeek(list, above, below) {
        const dims = item => {
            const r = rowOf(list, item)
            return r && !r.activeFocus ? r : null
        }
        peekAbove = dims(above)
        peekBelow = dims(below)
        for (let i = 0; i < column.children.length; ++i) {
            const c = column.children[i]
            if (!c || c.opacity === undefined)
                continue
            const row = isNote(c) && list.indexOf(c) >= 0 ? rowOf(list, c) : c
            const peeks = !c.activeFocus && !isAlert(c) && (row === peekAbove || row === peekBelow)
            c.opacity = (peeks || (soloRow && c !== soloRow)) ? Theme.peekOpacity : 1
        }
    }

    // After the rows or the pane size changed: put the top edge on a row's top again.
    function relayout() {
        const list = laidOutRows()
        updateStops(list)
        let top = grouped && list.length > 0 ? topOf(list[0]) : 0
        for (let k = 0; k < list.length; ++k) {
            if (topOf(list[k]) <= flick.contentY + 0.5 && (list[k].activeFocus || mayLead(list, k)))
                top = topOf(list[k])
        }
        if (Math.abs(flick.contentY - top) > 0.5)
            flick.contentY = top
        updateView()
        // Rows inserted or removed, a message appearing, the pane resized: with focus in the pane
        // look ahead again, so the focused row is not left as the last visible one with rows
        // beyond it (T-190), and if the focused row was hidden, move to the nearest one (settleFocus,
        // T-356). Without focus the pane keeps the view the snap above gave it.
        if (activeFocus)
            settleFocus()
    }

    // Scrolls so the focused row is fully visible and, when there is room, so is the row above
    // and the row below it (look-ahead, T-185): a focused row touches the pane edge only when it
    // is the first or last row, so the peek row (dimmed by updatePeek) is never the focused one.
    // On the last stop, everything below it that fits (RUY-1907).
    // Scrolls in whole rows and as little as possible. Called after every move and when the pane
    // gains focus; call it after changing focus from code.
    function ensureFocusedVisible() {
        const row = focusableRows().find(r => r.activeFocus)
        if (!row)
            return
        const list = laidOutRows()
        const i = list.indexOf(row)
        if (i < 0)
            return
        let cur = 0                                // the row on top now
        for (let k = 0; k < list.length; ++k) {
            if (topOf(list[k]) <= flick.contentY + 0.5)
                cur = k
        }
        // The last row that fits whole when row t is on top.
        const lastFit = t => {
            let b = t
            for (let k = t; k < list.length && list[k].y + list[k].height <= topOf(list[t]) + pane.height + 0.5; ++k)
                b = k
            return b
        }
        // The top row nearest to the current one that shows rows lo..hi whole, or -1. Never a note without its row
        // on top, but for the focused one itself.
        const leads = k => k === i || mayLead(list, k)
        const place = (lo, hi) => {
            for (let t = 0; t <= lo; ++t) {
                if (lastFit(t) < hi)
                    continue
                const near = Math.max(t, Math.min(cur, lo))
                for (let k = near; k >= t; --k) {
                    if (leads(k))
                        return k
                }
                for (let k = near + 1; k <= lo; ++k) {
                    if (leads(k))
                        return k
                }
            }
            return -1
        }
        const stops = focusableRows()
        const firstStop = stops[0] === row
        // The notes of the focused row come with it: all of them that are seen with it (the others are stops).
        // A focused note (a stop) comes with its heading.
        const range = !isNote(list[i]) ? rowRange(list, i)
                    : { top: spanOf(list, headed(list, i), i) <= pane.height + 0.5 ? headed(list, i) : i, bottom: i }
        if (firstStop && isNote(list[i]))
            range.top = overFirst(list, range.top, i)
        // What stands over the row: its own notes or heading, else the item above; a note there brings its own row.
        let up = range.top
        if (up === i && i > 0)
            up = Math.min(i - 1, ownerIndex(list, i - 1))
        // The last stop shows what lies under it (a group label and its note, such as the credits of an app's Settings:
        // nothing else can bring them into view) when that fits, with the row above first, else without it.
        // A pane with one stop opens at its top all the same: there Down shows the tail (`move`).
        const lastStop = stops[stops.length - 1] === row
        const tail = list.length - 1
        let top = -1
        if (lastStop && i < tail) {
            top = place(up, tail)
            if (top < 0 && (!firstStop || flick.contentY > topOf(list[0]) + 0.5))
                top = place(i, tail)
        }
        // The look-ahead row; grouped, past a label to its first row (a label is never shown alone).
        let ahead = Math.min(list.length - 1, i + 1)
        if (isLabel(list[ahead]))
            ahead = Math.min(list.length - 1, ahead + 1)
        ahead = Math.max(ahead, range.bottom)
        if (top < 0)
            top = place(up, ahead)
        // No room for the look-ahead: the row still comes with its heading and its notes.
        if (top < 0)
            top = place(range.top, range.bottom)
        // Nor for the row above: what lies under the row and is no row (its note) still comes with it. A heading,
        // in any pane, is of the rows after it.
        if (top < 0 && !(list[ahead] as SettingControl) && !(list[ahead] as GroupLabel))
            top = place(i, ahead)
        if (top < 0)
            top = place(i, i)
        flick.contentY = topOf(list[top < 0 ? i : top])
        updateView()
    }
    // The focus goes to `row` for a change that came by itself (an answer, a list): the pane moves the focus only while it
    // has it (04 section 4). Else the row is where it goes when the pane gets it back.
    function takeFocus(row) {
        if (!row)
            return
        if (activeFocus)
            row.forceActiveFocus()
        else
            row.focus = true
    }

    // On entering the pane, and whenever rows appear or hide: if no row that can hold the focus
    // holds it (the remembered row is hidden or disabled, or there is none yet), take the visible
    // row nearest to the remembered one; with no such row the pane holds the focus itself, never a
    // hidden row (T-356). Then scroll the focused row into view.
    function settleFocus() {
        if (!activeFocus)
            return                     // focus moved on meanwhile (e.g. to a modal opened by a row)
        const list = focusableRows()
        if (!list.some(r => r.activeFocus)) {
            const stale = staleRow()
            if (list.length > 0)
                nearestRow(list, stale).forceActiveFocus()
            else if (stale)
                stale.focus = false    // the active focus falls back to the pane
        }
        ensureFocusedVisible()
    }
    onActiveFocusChanged: if (activeFocus) Qt.callLater(settleFocus)

    // A list that rows come and go in (a device or network that leaves, Forget): take `focusedRowIndex()` BEFORE the model
    // changes and call `Qt.callLater(refocusNear, index)` after it. If the focused row vanished, the focus goes to the row
    // now at its place, else the last one (02 section 1.7), not to the first row as `settleFocus` would.
    // `focusedRowIndex()` also covers an open Options menu, which holds the focus while its row is the pane's `focus`,
    // and a pane that does not have the focus (a page covers Settings, RUY-1230): its `focus` row is the one that counts,
    // and `refocusNear` then moves only that (04 T-356), `settleFocus` takes it from there when the pane is back.
    function focusedRowIndex() {
        const held = activeFocus && optionsOpenFor === ""
        return restingRows().findIndex(r => held ? r.activeFocus : r.focus)
    }

    function refocusNear(index) {
        if (index < 0)
            return
        const rows = restingRows()
        if (activeFocus) {
            if (rows.length > 0 && !rows.some(r => r.activeFocus))
                rows[Math.min(index, rows.length - 1)].forceActiveFocus()
            ensureFocusedVisible()
        } else if (rows.length > 0 && !rows.some(r => r.focus)) {
            rows[Math.min(index, rows.length - 1)].focus = true
        }
    }

    // The pane's focused row: when it hides or is disabled, settle at once. relayout() also settles,
    // but it waits for the column's height to change, which needs a polish (a frame) first.
    readonly property Item focusedChild: {
        for (let i = 0; i < column.children.length; ++i) {
            if (column.children[i].focus)
                return column.children[i]
        }
        return null
    }
    Connections {
        target: pane.focusedChild
        // `pane &&`: the rows outlive the pane's id while the page is torn down.
        function onVisibleChanged() { if (pane && pane.activeFocus) Qt.callLater(pane.settleFocus) }
        function onEnabledChanged() { if (pane && pane.activeFocus) Qt.callLater(pane.settleFocus) }
    }

    // How many rows can hold the focus now. When the first one appears while the pane has the focus
    // (it held it itself because no row could), settle at once: waiting for the column's height to
    // change needs a frame, and a hidden row swapped for a shown one of the same height never
    // changes it (T-429). Only 0 -> more: while rows come and go otherwise, settling early would
    // pick the first row instead of the neighbour of the one that went.
    readonly property int focusableCount: focusableRows().length
    property int countBefore: 0
    onFocusableCountChanged: {
        const was = countBefore
        countBefore = focusableCount
        if (was === 0 && focusableCount > 0 && activeFocus)
            Qt.callLater(settleFocus)
    }

    // The row that is the pane's focused item although it cannot hold the focus (hidden or
    // disabled), or null.
    function staleRow() {
        return settingRows().find(r => r.focus && !(r.visible && r.enabled)) ?? null
    }

    // Of `list` (focusable rows), the last one before `from` in the column (as the profile panes
    // always did), else the first one after it; the first of the list without `from`.
    function nearestRow(list, from) {
        let before = null
        let passed = false
        for (let i = 0; i < column.children.length; ++i) {
            const c = column.children[i]
            if (c === from) {
                if (before)
                    return before
                passed = true
            } else if (list.indexOf(c) >= 0) {
                if (passed)
                    return c
                before = c
            }
        }
        return list[0]
    }

    // Every row of the column (a SettingControl) and every note that is a stop, in column order, whatever its state.
    function settingRows() {
        const found = []
        for (let i = 0; i < column.children.length; ++i) {
            const c = column.children[i]
            if ((c as SettingControl) || isStop(c))
                found.push(c)
        }
        return found
    }

    function focusableRows() {
        return settingRows().filter(r => r.visible && r.enabled)
    }

    // The rows the pane's `focus` can rest on: `focusableRows`, but while a page covers Settings the pane is neither
    // visible nor enabled, so no row is, and a row's own `visible` and `enabled` cannot be read: every row counts.
    // `settleFocus` moves the focus on when it is back, if the row chosen from this list cannot hold it.
    function restingRows() {
        return visible && enabled ? focusableRows() : settingRows()
    }

    // The view back at the pane's top, for a pane that is shown afresh and may have no row of its own to place it
    // (a step of first setup entered again with the focus on the button under the pane). Whoever shows it asks:
    // a hidden pane's deferred relayout also ends at the top, but only if the event loop turns before it is shown
    // again. Internal (RUY-2542).
    function showTop() {
        const list = laidOutRows()
        flick.contentY = list.length > 0 ? topOf(list[0]) : 0
        updateView()
    }

    // Lays the rows out now. A Column lays out when its window next polishes it, and a pane whose
    // rows are created after the page opened (a Repeater over data, T-226) was seen to stay unlaid
    // (every row at y 0, the viewport one row high) in a real window until the next repaint:
    // such a pane calls this after changing its rows. Resizing follows through the Column's height.
    function reflow() {
        column.forceLayout()
        Qt.callLater(relayout)
    }

    function move(delta) {
        const list = focusableRows()
        if (list.length === 0)
            return
        let current = list.findIndex(r => r.activeFocus)
        if (current < 0)
            current = 0
        if (below && list[current].activeFocus && current + delta >= list.length) {
            below.forceActiveFocus()
            Sfx.navigate()
            return
        }
        const next = Math.min(list.length - 1, Math.max(0, current + delta))
        if (next !== current || !list[next].activeFocus) {
            list[next].forceActiveFocus()
            if (next !== current)
                Sfx.navigate()
            ensureFocusedVisible()
        } else {
            // At an end the view still answers: Up on the first stop brings the top back. A pane with one stop shows
            // what lies over it on Up and under it on Down.
            if (list.length === 1)
                flick.contentY = delta < 0 ? 0 : Math.max(0, column.height - pane.height)
            ensureFocusedVisible()
        }
    }

    Item {
        id: view
        anchors { left: parent.left; right: parent.right; top: parent.top }
        height: pane.height

        Item {
            id: clipper
            // Past the view's edge while a row stands out, and until it is down again: as far as its shadow reaches at the
            // sides and past the first and the last row, only the gap between two rows where another row lies there.
            property real open: pane.soloRow ? 1 : 0
            Behavior on open { NumberAnimation { duration: Theme.focusMs } }
            readonly property real far: open > 0 ? Theme.spaceXxl * pane.u : 0
            readonly property real near: open > 0 ? Theme.spaceS * pane.u : 0
            readonly property real above: flick.contentY <= 0.5 ? far : near
            readonly property real below: flick.contentY + view.height >= flick.contentHeight - 0.5 ? far : near
            x: -far
            y: -above
            width: view.width + 2 * far
            height: view.height + above + below
            clip: true

            Flickable {
                id: flick
                x: clipper.far
                y: clipper.above
                width: view.width
                height: pane.height
                contentWidth: width
                contentHeight: column.height
                interactive: false                 // focus drives the scrolling, not touch
                boundsBehavior: Flickable.StopAtBounds
                onContentYChanged: pane.updateView()

                RowColumn {
                    id: column
                    width: flick.width
                    spacing: pane.rowSpacing
                    twoLine: pane.twoLineRows
                    held: pane.rowsHeld
                    sliderText: {
                        let longest = 0
                        for (let i = 0; i < children.length; ++i)
                            longest = Math.max(longest, (children[i] as SliderRow)?.textWanted ?? 0)
                        return longest
                    }
                    onHeightChanged: Qt.callLater(pane.relayout)
                    // Also when the height stays: one note stops being a stop as another becomes one.
                    onPositioningComplete: {
                        pane.updateRules()
                        Qt.callLater(pane.relayout)
                    }
                }
            }
        }
    }
    onHeightChanged: Qt.callLater(relayout)

    Component.onCompleted: {
        // Start from the rows the pane was built with, so only a real 0 -> more settles (T-429 review).
        countBefore = focusableCount
        // Where focus lands the first time the pane is entered. The pane is usually still
        // hidden here, so don't filter on visibility.
        const first = settingRows()[0]
        if (first)
            first.focus = true
    }

    Keys.onPressed: event => {
        // A hidden row keeps the active focus (Qt does not move it): if no row that can hold it does, repair it first.
        if (!focusableRows().some(r => r.activeFocus))
            settleFocus()
        switch (event.key) {
        case Qt.Key_Up:
            move(-1)
            break
        case Qt.Key_Down:
            move(1)
            break
        case Qt.Key_Tab:                   // a keyboard (a controller never sends Tab); rows are not in the window's tab chain
            move(event.modifiers & Qt.ShiftModifier ? -1 : 1)
            break
        case Qt.Key_Backtab:
            move(-1)
            break
        case Qt.Key_Right:
            break                      // nothing to the right of a row; stay put
        case Qt.Key_PageUp:            // LB / RB: a grouped pane that scrolls jumps a group; else they bubble on
        case Qt.Key_PageDown:
            if (!groupJumps)
                return
            jumpGroup(event.key === Qt.Key_PageDown ? 1 : -1)
            break
        case Qt.Key_Left:
            if (leftExits)
                exit()
            break
        default:
            if (!BackKey.isBackOrBackspace(event.key))
                return                 // Guide/Menu and the rest bubble up
            ControlState.once(event, exit)      // a held Back leaves one level (Page.qml)
        }
        event.accepted = true
    }

    // Hands the focus back (Back, or Left where `leftExits`).
    function exit() {
        if (exitSound)
            Sfx.back()
        exitRequested()
    }
}
