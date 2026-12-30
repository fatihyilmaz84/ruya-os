pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// Settings -> Controllers -> Controls in games (RUY-465, 02 §1.2, 06 §7): what games see of the
// signed-in console profile's controllers. Opened with params { id } from a controller page (that
// pad is the one shown), or {} from Settings > Controllers (the first connected pad). Left, not
// focusable: ControlsIntro. Right, a pane: Applies to (All controllers / <Family> controllers / This
// <pad>), Button layout (By position / Nintendo labels, with the games note: GlyphNote), Remap buttons (opens RemapPage; "%n changed" or
// "Default"), Left stick and Right stick (open StickPage; "Default" or "Changed"), Export to USB
// drive (the drive's label) and Import from USB drive (ControlsImportPicker), or "Plug in a USB
// drive first." without a drive, and Reset to default (a dialog). Every change saves at once
// (GameControls); an Applies to that would lose what its slot holds asks first (RUY-2500). Back (or Left) closes the page.
//
// For one game (params `item`, PadControlsPage; from its options page, RUY-2454, 06 §7.1) it is "Buttons and sticks": the
// intro names the game; a line under Applies to names the other connected controllers that changes here don't reach; Button
// layout starts with the layout below ("Same as all games" or "Same as <app>"), which is also the value of a row with
// nothing set; no Export and Import (RUY-688); Reset is there only while the game has a profile, and its question names
// what applies then.
PadControlsPage {
    id: page

    // The drive export and import use: the first mounted removable volume, a writable one first.
    readonly property var drive: Storage.volumes.find(v => v.removable && v.mounted && !v.readOnly)
                                 ?? Storage.volumes.find(v => v.removable && v.mounted) ?? null

    title: titleOf(ofGame ? qsTr("Buttons and sticks") : qsTr("Controls in games"))
    pane: body

    PadGone { page: page; padId: page.padId }

    // Applies to: the choices the pad allows, and the stored one when it is for another pad.
    readonly property var appliesOptions: {
        const out = [{ value: "all", label: qsTr("All controllers") }]
        const current = GameControls.appliesValue
        if (page.pad && GameControls.familyControllers(page.pad.family) !== "")
            out.push({ value: "family:" + page.pad.family, label: GameControls.familyControllers(page.pad.family) })
        if (page.pad)
            out.push({ value: "device:" + page.pad.id, label: qsTr("This %1").arg(GameControls.shortName(page.pad.nameBase, page.pad.nameTail)) })
        if (!out.some(o => o.value === current)) {
            const family = GameControls.familyControllers(GameControls.matchFamily)
            out.push({ value: current, label: current.startsWith("family:") && family !== "" ? family : qsTr("Another controller") })
        }
        return out
    }

    readonly property var layoutOptions: (ofGame ? [{ value: "", label: unsetText("layout") }] : [])
        .concat([{ value: "standard", label: qsTr("By position") }, { value: "nintendo", label: qsTr("Nintendo labels") }])

    function stickValue(side) {
        return GameControls.stickChanged(side) ? qsTr("Changed") : unsetText(side)
    }

    function askReset() {
        resetSlot.active = true
        const dialog = resetConfirm
        if (!ofGame) {
            dialog.customTitle = qsTr("Reset controls in games?")
            dialog.detail = qsTr("Every button, stick and curve goes back to the default.")
        } else if (runsGames) {
            dialog.customTitle = qsTr("Reset controls for %1?").arg(itemTitle)
            dialog.detail = qsTr("%1 and the games it runs then use your controls for all games. Games with their own controls keep them.").arg(itemTitle)
        } else {
            dialog.customTitle = qsTr("Reset controls for this game?")
            dialog.detail = GameControls.appHolds(pad, runBy, "")
                ? qsTr("This game then uses the controls of %1, on every controller.").arg(runByName)
                : qsTr("This game then uses your controls for all games, on every controller.")
        }
        dialog.customConfirmName = qsTr("Reset controls")
        dialog.asked = ""
        dialog.open("custom")
    }

    // The slot's name as Applies to lists it.
    function slotLabel(slot) {
        const value = slot === "" ? "all" : slot
        return appliesOptions.find(o => o.value === value)?.label ?? qsTr("Another controller")
    }

    // Applies to would replace what `slots` hold. Cancel has the focus; either way the row shows what is so.
    function askReplace(value, slots) {
        resetSlot.active = true
        const dialog = resetConfirm
        const names = slots.map(slotLabel)
        dialog.customTitle = qsTr("Replace the settings for %1?").arg(names.join(", "))
        dialog.detail = qsTr("What you see here takes their place. This can't be undone.")
        dialog.customConfirmName = qsTr("Replace")
        dialog.asked = value
        dialog.open("custom")
    }

    Connections {
        target: GameControls
        // Something laid over the page meanwhile (the Hub): no question there, and the row goes back to what is so.
        function onReplaceAsked(value, slots) {
            if (page.covered)
                appliesRow.value = GameControls.appliesValue
            else
                page.askReplace(value, slots)
        }
    }

    readonly property bool columnShown: keepsColumn(470, body)
    whoseInColumn: columnShown

    ControlsIntro {
        id: intro
        objectName: "controlsIntro"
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
        objectName: "controlsBody"
        anchors { left: parent.left; leftMargin: page.columnShown ? page.besideColumn(470) : 0; right: parent.right; top: parent.top; bottom: parent.bottom
                  topMargin: page.whoseHeight }
        u: page.u
        focus: true
        twoLineRows: true
        rowsHeld: !GameControls.ready
        onExitRequested: page.backRequested()

        SettingNote {
            objectName: "columnNote"
            u: page.u
            visible: !page.columnShown
            text: intro.note
        }
        ChoiceRow {
            id: appliesRow
            objectName: "rowAppliesTo"
            u: page.u
            label: qsTr("Applies to")
            options: page.appliesOptions
            onEdited: v => GameControls.setAppliesTo(v)
        }
        Binding { target: appliesRow; property: "value"; value: GameControls.appliesValue }
        SettingNote {
            objectName: "otherPadNote"
            u: page.u
            readonly property string names: GameControls.otherPads.join(", ")
            visible: GameControls.otherPads.length > 0
            // Under "All controllers" the reason is theirs: they have settings of their own.
            text: GameControls.appliesValue !== "all" ? qsTr("Changes here don't reach %1.").arg(names)
                : GameControls.otherPads.length === 1 ? qsTr("%1 has its own settings; changes here don't reach it.").arg(names)
                : qsTr("%1 have their own settings; changes here don't reach them.").arg(names)
        }

        ChoiceRow {
            id: layoutRow
            objectName: "rowLayout"
            u: page.u
            label: qsTr("Button layout")
            options: page.layoutOptions
            onEdited: v => GameControls.setLayout(v)
        }
        Binding { target: layoutRow; property: "value"; value: GameControls.layout }
        // What games see of this pad's buttons (06 §7), as on its controller page.
        GlyphNote {
            id: gamesNote
            objectName: "gamesNote"
            readonly property var buttons: GameControls.gamesButtons()
            visible: buttons !== null
            u: page.u
            text: GameControls.gamesNoteText(buttons ? buttons.unlike : false)
            family: page.family
            firstPosition: buttons ? buttons.a : ""
            secondPosition: buttons ? buttons.b : ""
            firstName: "gamesNoteA"
            secondName: "gamesNoteB"
        }

        SettingRow {
            objectName: "rowRemap"
            kind: "page"
            u: page.u
            label: qsTr("Remap buttons")
            value: GameControls.remapCount > 0 ? qsTr("%n changed", "", GameControls.remapCount) : page.unsetText("remap")
            onActivated: page.openRequested("controlsRemap", page.samePlace({}))
        }

        SettingRow {
            objectName: "rowLeftStick"
            kind: "page"
            u: page.u
            label: qsTr("Left stick")
            value: page.stickValue("left")
            onActivated: page.openRequested("controlsStick", page.samePlace({ side: "left" }))
        }

        SettingRow {
            objectName: "rowRightStick"
            kind: "page"
            u: page.u
            label: qsTr("Right stick")
            value: page.stickValue("right")
            onActivated: page.openRequested("controlsStick", page.samePlace({ side: "right" }))
        }

        SettingRow {
            objectName: "rowExport"
            kind: "action"
            visible: !page.ofGame && page.drive !== null
            u: page.u
            label: qsTr("Export to USB drive")
            value: page.drive ? page.drive.label : ""
            onActivated: GameControls.exportTo(page.drive.id)
        }

        SettingRow {
            objectName: "rowImport"
            kind: "action"
            visible: !page.ofGame && page.drive !== null
            u: page.u
            label: qsTr("Import from USB drive")
            onActivated: {
                importSlot.active = true
                page.importPicker.open(page.drive)
            }
        }

        SettingRow {
            objectName: "rowNoDrive"
            kind: "info"
            visible: !page.ofGame && page.drive === null
            enabled: false                       // an unavailable line (04 §5): its label is the message
            u: page.u
            label: qsTr("Plug in a USB drive first.")
        }

        SettingRow {
            objectName: "rowReset"
            kind: "action"
            u: page.u
            visible: !page.ofGame || GameControls.hasProfile
            label: page.ofGame ? qsTr("Reset these controls") : qsTr("Reset to default")
            onActivated: page.askReset()
        }
    }

    // Built on their first opening (T-349).
    Loader {
        id: importSlot
        parent: page.overlay
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        active: false
        sourceComponent: Component {
            ControlsImportPicker {
                objectName: "controlsImport"
                u: page.u
            }
        }
    }
    readonly property ControlsImportPicker importPicker: importSlot.item as ControlsImportPicker
    // The picker closes by itself when its drive goes: the Import row may have gone with it, and the
    // pane then takes the focus and settles it on the row nearest to it.
    Connections {
        target: page.importPicker
        function onClosed() {
            if (!body.activeFocus)
                page.focusContent()
        }
    }

    Loader {
        id: resetSlot
        parent: page.overlay
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        active: false
        sourceComponent: Component {
            PowerConfirm {
                objectName: "controlsResetConfirm"
                u: page.u
                // The Applies to value being asked about; "" the question is Reset's.
                property string asked: ""
                onConfirmed: asked === "" ? GameControls.resetAll() : GameControls.setAppliesTo(asked, true)
                onClosed: appliesRow.value = GameControls.appliesValue      // a step it refused is not shown
            }
        }
    }
    readonly property PowerConfirm resetConfirm: resetSlot.item as PowerConfirm
}
