pragma ComponentBehavior: Bound
import QtQuick
import QtQml.Models
import RuyaKit

// The sheet of a filter bar's button (RUY-1912, 04 §5.8 "The sheets"; the Options-menu family): a modal in its owner's
// modal layer (`FilterBar.overlay`, the page's), docked at the right safe-area edge, 640 u wide from y 170 (higher at a
// large UI size), as high as its rows and at most down to the hint shade's clear line. No scrim: the page stays visible and undimmed
// beside it. Fill `panel`, `radiusL`, `GlassLayers` and the `panel` shadow; the title `typeHeadline` DemiBold, then the
// groups in a grouped `SettingsPane` (whole-row scroll, the peek rows, a label only with its first row, LB/RB jump a
// group while it scrolls).
//
// The groups are data and name nothing of Games (the Store gives it others): a group is
//   { key, title, kind, values: [{ key, label, on }] } with kind
//     "multi"   a ToggleRow per value; Accept toggles it: toggled(group, value)
//     "single"  a SettingRow per value, the one `on` carries `check_circle`; Accept: chosen(group, value)
//     "choice"  one ChoiceRow named by the group's `label` (Left/Right change it, Accept steps): chosen(group, value)
// A group with fewer than two values is not shown (a filter of one value filters nothing). Every change is emitted at
// once; the owner writes it into `groups` and the rows follow (the sheet never keeps a copy). Modal: it takes every key.
// Back closes it (`closed()`); the owner puts the focus back where it belongs.
FocusScope {
    id: sheet

    property real u: 1
    property string title
    property var groups: []
    property bool shown: false

    readonly property var shownGroups: groups.filter(g => (g.values ?? []).length >= 2)

    signal toggled(string group, string value)
    signal chosen(string group, string value)
    signal closed()

    // ---- geometry (04 §5.8; design px times u) ----
    readonly property real panelWidth: 640 * u          // token-ok: component-local, the Quick menu's panel width (04 §5.8)
    // The hint shade's clear line (y 898 at 100 %).
    readonly property real panelBottom: Theme.shadeTop(height, u)
    // The Settings pane's top (y 170, at most 728 high). Where a large UI size leaves less above the shade, the panel starts
    // as much higher as it needs, at most at the safe edge.
    readonly property real panelTop: Math.max(Theme.bandTop(height), Math.min(170 * u, panelBottom - Math.min(naturalPanelHeight, 728 * u))) // token-ok: component-local, 04 §5.8
    readonly property real titleHeight: Math.round(Theme.typeHeadline * Theme.lineFactor * u)    // a fixed line box (41 u)
    // The column's top inside the sheet: `spaceM`, the title's line box, `spaceL` (101 u).
    readonly property real columnTop: Theme.spaceM * u + titleHeight + Theme.spaceL * u
    readonly property real naturalPanelHeight: columnTop + pane.naturalHeight + Theme.spaceL * u
    readonly property real panelHeight: Math.min(panelBottom - panelTop, naturalPanelHeight)
    // Where the panel rests (without the slide of its opening): its right edge on the right safe-area edge.
    readonly property real placedX: width - width * Theme.safeArea - panelWidth

    readonly property alias pane: pane

    // ---- the hint bar (Shell.modalHintsOf): by the focused row's kind ----
    readonly property var modalHints: {
        const close = { action: "back", text: qsTr("Close") }
        const groupsHint = pane.groupJumps ? [{ actions: ["tabPrev", "tabNext"], text: qsTr("Groups") }] : []
        if ((pane.focusedRow as ChoiceRow) !== null)
            return [{ actions: ["left", "right"], text: qsTr("Change") }, { action: "accept", text: qsTr("Next") }, close].concat(groupsHint)
        return [{ action: "accept", text: qsTr("Select") }, close].concat(groupsHint)
    }

    Accessible.role: Accessible.Dialog
    Accessible.name: title

    visible: shown || opacity > 0
    enabled: shown
    opacity: 0

    // ---- the data ----
    function groupOf(key) {
        return shownGroups.find(g => g.key === key) ?? ({ key: key, title: "", kind: "", values: [] })
    }
    function valueOf(group, value) {
        return (groupOf(group).values ?? []).find(v => v.key === value) ?? ({ key: value, label: "", on: false })
    }
    function onKey(group) {
        return ((groupOf(group).values ?? []).find(v => v.on === true) ?? { key: "" }).key
    }

    // The rows as keys only (PATTERNS "Translations": the model never changes with a label or a value): rebuilt when the
    // groups or their values come or go, never when a value is turned on or off.
    readonly property string signature: shownGroups.map(g => g.key + "\u001f" + g.kind + "\u001f"
                                                        + (g.values ?? []).map(v => v.key).join("\u001e")).join("\u001d")
    onSignatureChanged: rebuild()
    Component.onCompleted: rebuild()

    ListModel { id: rowModel }

    // The row that last had the focus, by its keys (a rebuild puts the focus back on it).
    property string focusGroup: ""
    property string focusEntry: ""
    function noteFocus(group, entry) {
        focusGroup = group
        focusEntry = entry
    }

    function rebuild() {
        const keep = pane.focusedRow ? { group: focusGroup, entry: focusEntry } : null
        rowModel.clear()
        for (const g of shownGroups) {
            rowModel.append({ kind: "label", group: g.key, entry: "" })
            if (g.kind === "choice")
                rowModel.append({ kind: "choice", group: g.key, entry: "" })
            else
                for (const v of g.values)
                    rowModel.append({ kind: g.kind === "single" ? "single" : "multi", group: g.key, entry: v.key })
        }
        pane.reflow()
        if (shown && keep && !focusRow(keep.group, keep.entry) && !focusRow(keep.group, ""))
            focusFirst("")
    }

    // The row of (group, value); a choice group's one row for any value.
    function rowOf(group, value) {
        for (const r of pane.settingRows()) {
            if (r.group === group && (value === "" || r.entry === value || r.entry === ""))
                return r
        }
        return null
    }
    function focusRow(group, value) {
        const row = rowOf(group, value)
        if (!row)
            return false
        row.forceActiveFocus()
        pane.ensureFocusedVisible()
        return true
    }
    // Where a group starts: a "single" one on the value that is on, any other on its first row.
    function focusStart(group) {
        return focusRow(group, groupOf(group).kind === "single" ? onKey(group) : "")
    }
    // The start of `group`, else of the first group.
    function focusFirst(group) {
        return (group !== "" && focusStart(group)) || (shownGroups.length > 0 && focusStart(shownGroups[0].key))
    }

    // ---- opening and closing ----
    // Opens with the focus on the row of `startValue` in `startGroup`; without them (or with one that is not shown) where the
    // group, else the first group, starts.
    function open(startGroup, startValue) {
        closeAnim.stop()
        openAnim.stop()
        shown = true
        pane.reflow()
        if (!((startValue ?? "") !== "" && focusRow(startGroup, startValue)) && !focusFirst(startGroup ?? ""))
            sheet.forceActiveFocus()
        slide = Theme.pageSlide * u
        openAnim.start()
    }

    // Closes at once (the owner moves the focus in `closed()`); the panel fades without moving.
    function close() {
        if (!shown)
            return
        shown = false
        openAnim.stop()
        slide = 0
        closeAnim.restart()
        closed()
    }

    // ---- motion (04 §5.8: in from the right over `overlayMs`, out as a fade over `focusMs`; reduced motion: cuts) ----
    property real slide: 0
    ParallelAnimation {
        id: openAnim
        NumberAnimation { target: sheet; property: "opacity"; from: 0; to: 1; duration: Theme.overlayMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap }
        NumberAnimation { target: sheet; property: "slide"; to: 0; duration: Theme.overlayMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap }
    }
    NumberAnimation {
        id: closeAnim
        target: sheet
        property: "opacity"
        to: 0
        duration: Theme.focusMs
    }

    // ---- the panel ----
    GlassShadow {
        objectName: "filterSheetShadow"
        x: panel.x
        y: panel.y
        width: panel.width
        height: panel.height
        u: sheet.u
        radius: panel.radius
        kind: "panel"
    }

    Rectangle {
        id: panel
        objectName: "filterSheetPanel"
        x: sheet.placedX + sheet.slide
        y: sheet.panelTop
        width: sheet.panelWidth
        height: sheet.panelHeight
        radius: Theme.radiusL * sheet.u
        color: Theme.panel                // it lies over art (the Options menu's `overArt`)

        GlassLayers {
            objectName: "filterSheetLayers"
            anchors.fill: parent
            u: sheet.u
            radius: parent.radius
            grain: false                  // nothing is blurred behind it
        }

        Text {
            objectName: "filterSheetTitle"
            x: Theme.spaceL * sheet.u
            y: Theme.spaceM * sheet.u
            width: Math.min(implicitWidth, sheet.panelWidth - 2 * Theme.spaceL * sheet.u)
            height: sheet.titleHeight
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
            maximumLineCount: 1
            textFormat: Text.PlainText
            text: sheet.title
            color: Theme.text
            font.pixelSize: Theme.typeHeadline * sheet.u
            font.weight: Theme.weightDemiBold
        }

        SettingsPane {
            id: pane
            objectName: "filterSheetPane"
            x: Theme.spaceL * sheet.u
            y: sheet.columnTop
            width: sheet.panelWidth - 2 * Theme.spaceL * sheet.u
            height: sheet.panelHeight - sheet.columnTop - Theme.spaceL * sheet.u
            underShade: 0                  // the panel ends above the hint shade (panelBottom)
            u: sheet.u
            grouped: true
            nextPeeks: Theme.uiScale > 1
            leftExits: false
            onExitRequested: sheet.close()

            Repeater {
                model: rowModel
                delegate: DelegateChooser {
                    role: "kind"
                    DelegateChoice {
                        roleValue: "label"
                        GroupLabel {
                            required property string group
                            objectName: "filterSheetLabel_" + group
                            u: sheet.u
                            // With the column's `spaceS` the groups are `spaceXl` apart (04 §5.8).
                            headroom: (Theme.spaceXl - Theme.spaceS) * sheet.u
                            text: sheet.groupOf(group).title ?? ""
                        }
                    }
                    DelegateChoice {
                        roleValue: "multi"
                        ToggleRow {
                            id: toggleRow
                            required property string group
                            required property string entry
                            objectName: "filterSheetRow_" + group + "_" + entry
                            u: sheet.u
                            label: sheet.valueOf(group, entry).label ?? ""
                            checked: sheet.valueOf(group, entry).on === true
                            accessibleValue: checked ? qsTr("on") : qsTr("off")
                            onActiveFocusChanged: if (activeFocus) sheet.noteFocus(group, entry)
                            // The owner holds the state: the switch shows the data again after its own flip.
                            onToggled: {
                                sheet.toggled(group, entry)
                                toggleRow.checked = Qt.binding(() => sheet.valueOf(toggleRow.group, toggleRow.entry).on === true)
                            }
                        }
                    }
                    DelegateChoice {
                        roleValue: "single"
                        SettingRow {
                            required property string group
                            required property string entry
                            objectName: "filterSheetRow_" + group + "_" + entry
                            kind: "item"
                            u: sheet.u
                            label: sheet.valueOf(group, entry).label ?? ""
                            current: sheet.valueOf(group, entry).on === true
                            Accessible.name: current ? qsTr("%1, selected").arg(label) : label
                            onActiveFocusChanged: if (activeFocus) sheet.noteFocus(group, entry)
                            onActivated: sheet.chosen(group, entry)
                        }
                    }
                    DelegateChoice {
                        roleValue: "choice"
                        ChoiceRow {
                            id: choiceRow
                            required property string group
                            required property string entry         // "": the row stands for the whole group
                            objectName: "filterSheetRow_" + group
                            u: sheet.u
                            label: sheet.groupOf(group).label ?? ""
                            options: (sheet.groupOf(group).values ?? []).map(v => ({ value: v.key, label: v.label }))
                            value: sheet.onKey(group)
                            onActiveFocusChanged: if (activeFocus) sheet.noteFocus(group, entry)
                            onEdited: picked => {
                                sheet.chosen(group, picked)
                                choiceRow.value = Qt.binding(() => sheet.onKey(choiceRow.group))
                            }
                        }
                    }
                }
            }
        }
    }

    // Modal: every key stops here (the rows and the pane took theirs first). LB/RB never reach the Shell's sections.
    Keys.onPressed: event => {
        event.accepted = true
    }
    Keys.onReleased: event => {
        event.accepted = true
    }
}
