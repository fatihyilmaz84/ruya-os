pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// Controls in games -> Remap buttons (RUY-465, 06 §7). Opened with params { id } (the pad shown;
// none: the first connected one). Left: ControlsIntro. Right, one row per remappable input of the
// pad's family in GameControls.sources' order: the button's glyph in the icon slot, its name, and
// what it acts as now (a glyph and a name, DemiBold when it differs from the layout, for a game when it is set there). Accept opens
// RemapCapture; the first press on the pad becomes the target, the row updates in place and keeps
// the focus, and once the change is saved a toast says "<name> now acts as <target>". Pressing the
// button it already acts as changes nothing. No pad: the rows are dimmed and Accept says "Connect a
// controller first.". Back (or Left) closes the page.
PadControlsPage {
    id: page

    title: titleOf(qsTr("Remap buttons"))
    pane: body

    PadGone { page: page; padId: page.padId }

    // The toasts of the changes on their way, by GameControls' tag: { title, detail }.
    property var pendingToasts: ({})

    function startCapture(source) {
        if (!page.pad) {
            Sfx.back()
            Notifications.show(qsTr("Connect a controller first"), "info", "", "sports_esports")
            return
        }
        if (!GameControls.ready)
            return                  // the profile is still being read: no dialog whose press would be dropped
        captureSlot.active = true
        // A game that stores a mapping for this button offers to take it out (RUY-2500).
        const below = page.ofGame && GameControls.ownMapping(source) !== null
                      ? GameControls.belowText(page.pad, page.runBy, page.runByName, "remap") : ""
        page.capture.open(source, page.pad.id, GameControls.shortName(page.pad.nameBase, page.pad.nameTail), page.family, below)
    }

    // `input`: the pressed button, "" for what lies below the game.
    function applyCapture(source, input) {
        if (input === "" ? !GameControls.unsetTarget(source) : !GameControls.setTarget(source, input))
            return                              // the same button: no change
        const title = qsTr("%1 now acts as %2").arg(GameControls.buttonName(source, page.family))
                                              .arg(GameControls.buttonName(GameControls.targetOf(source), page.family))
        const next = Object.assign({}, pendingToasts)
        next["remap:" + source] = { title: title, detail: page.pad ? page.pad.name : "" }
        pendingToasts = next
    }

    Connections {
        target: GameControls
        function onSaved(tag) {
            const toast = page.pendingToasts[tag]
            if (!toast)
                return
            const next = Object.assign({}, page.pendingToasts)
            delete next[tag]
            page.pendingToasts = next
            Notifications.show(toast.title, "success", "", "", toast.detail)
        }
        function onFailed(tag) {
            page.pendingToasts = ({})
        }
    }

    readonly property var sourceNames: GameControls.sources.map(source => GameControls.buttonName(source, page.family))

    // A row of the list: the source's glyph and name, then what it acts as.
    component RemapRow: SettingControl {
        id: row
        property string targetPosition
        property string targetName
        property bool changed: false
        signal activated()

        // Every name a button could act as, so that a capture never changes the row's form.
        property var targetNames: []
        accessibleValue: targetName
        tailWanted: targetGlyph.width + Theme.spaceS * u + Theme.spaceL * u
                    + targetNames.reduce((widest, name) => Math.max(widest, targetFont.height > 0 ? targetFont.advanceWidth(name) : 0), 0)
        FontMetrics {
            id: targetFont
            font.pixelSize: Theme.typeBody * row.u
            font.weight: Theme.weightDemiBold
        }
        // Back only while the pad is gone (the row is dimmed, ControlState.resolveHints).
        hints: [{ action: "accept", text: qsTr("Change") }, { action: "back", text: qsTr("Back") }]
        trailingWidth: wraps ? 0 : valueRow.width + Theme.spaceS * u

        Row {
            id: valueRow
            anchors { right: parent.right; rightMargin: Theme.spaceL * row.u; verticalCenter: parent.top; verticalCenterOffset: row.trailingCenter }
            spacing: Theme.spaceS * row.u
            ButtonGlyph {
                id: targetGlyph
                objectName: "targetGlyph"
                anchors.verticalCenter: parent.verticalCenter
                u: row.u
                position: row.targetPosition
                family: page.family
                Accessible.ignored: true
            }
            Text {
                objectName: "value"
                anchors.verticalCenter: parent.verticalCenter
                text: row.targetName
                color: Theme.text
                font.pixelSize: Theme.typeBody * row.u
                font.weight: row.changed ? Theme.weightDemiBold : Theme.weightRegular
            }
        }

        function accept() {
            Sfx.select()
            activated()
        }
        Keys.onReturnPressed: event => ControlState.once(event, () => accept())
        Keys.onEnterPressed: event => ControlState.once(event, () => accept())
    }

    readonly property bool columnShown: keepsColumn(470, body)

    ControlsIntro {
        id: intro
        objectName: "remapIntro"
        visible: page.columnShown
        room: page.contentHeight
        u: page.u
        family: page.family
        model: page.pad ? page.pad.model : ""
        itemTitle: page.itemTitle
        runsGames: page.runsGames
    }

    SettingsPane {
        id: body
        objectName: "remapBody"
        anchors { left: parent.left; leftMargin: page.columnShown ? page.besideColumn(470) : 0; right: parent.right; top: parent.top; bottom: parent.bottom }
        u: page.u
        focus: true
        twoLineRows: true
        onExitRequested: page.backRequested()

        SettingNote {
            objectName: "columnNote"
            u: page.u
            visible: !page.columnShown
            text: intro.note
        }
        Repeater {
            model: GameControls.sources
            RemapRow {
                required property string modelData
                objectName: "remap_" + modelData
                u: page.u
                glyphPosition: modelData
                glyphFamily: page.family
                label: GameControls.buttonName(modelData, page.family)
                targetPosition: GameControls.targetOf(modelData)
                targetName: GameControls.buttonName(GameControls.targetOf(modelData), page.family)
                changed: GameControls.isChanged(modelData)
                targetNames: page.sourceNames
                dimmed: page.pad === null
                onActivated: page.startCapture(modelData)
            }
        }
    }

    // Built on its first opening (T-349).
    Loader {
        id: captureSlot
        parent: page.overlay
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        active: false
        sourceComponent: Component {
            RemapCapture {
                id: captureDialog
                objectName: "remapCapture"
                u: page.u
                onCapturedInput: input => page.applyCapture(captureDialog.source, input)
                onBelowChosen: page.applyCapture(captureDialog.source, "")
            }
        }
    }
    readonly property RemapCapture capture: captureSlot.item as RemapCapture
}
