pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit

// Form sheet (04 §5.15, RUY-2128): a short task with a start, an end and a Cancel, in a popup. Fill the screen with it: it
// draws the `scrim`, then a `GlassSheet` 996 u wide, centred between the top safe edge and the hint bar, with a title, the
// rows (the default property: setting rows, `spaceS` apart), one line that is always reserved, and two buttons.
//
//   open(), close()  the focus goes to the first row, and back to the item that had it; closed() after either way out
//   accepted()       the main button (`acceptText`). While `acceptDimmed` it says refused() instead: the owner writes the
//                    reason in `line`
//   line             one sentence, an `error` glyph before it; nothing moves when they come or go
//   busy             the task runs: everything but the title and the main button is dimmed, that says `busyText` and has the
//                    focus, no key does anything. The owner ends it
//   above            items over the sheet, filling the screen: the keyboard and the PIN pad of the task. They draw no scrim of
//                    their own (`scrimShown: false`); the owner hides the sheet meanwhile with `cardShown`. A row in a hidden sheet
//                    cannot take the focus, so the owner sends it back when they close: focusRow(row), focusAfter(row)
//                    (the next row, or the main button) or focusAccept(). While something over the sheet has the focus (a
//                    notice) they only say where it is when it comes back
//
// Back and Cancel close it at once and ask nothing: what was typed is the owner's to keep. Where the rows do not all fit
// they scroll by whole rows, at least two in view; where two do not fit, the sheet is drawn in a smaller unit, `du`.
FocusScope {
    id: sheet

    property real u: 1
    property bool shown: false
    property bool cardShown: true
    property string title
    property string line
    property string acceptText
    property string busyText: acceptText
    property string cancelText: qsTr("Cancel")
    property bool acceptDimmed: false
    property bool busy: false

    default property alias rows: pane.rows
    property alias above: aboveLayer.data
    readonly property alias card: card
    readonly property alias pane: pane

    readonly property bool shadeOnBand: true    // Theme.qml, "Hint shade"
    // The hint bar (Shell.modalHintsOf): the focused row's own verbs, and B is Cancel.
    readonly property var modalHints: {
        if (busy)
            return []
        const cancel = { action: "back", text: cancelText }
        const row = pane.focusedRow as SettingControl
        return row ? row.hints.filter(h => h.action !== "back").concat([cancel])
                   : [{ action: "accept", text: qsTr("Select") }, cancel]
    }

    signal accepted()
    signal refused()
    signal closed()

    // ---- geometry (design px times du) ----
    readonly property real lineHeight: 30               // token-ok: component-local, 04 §5.15
    readonly property real lineGlyph: 28                // token-ok: component-local, 04 §5.15
    readonly property int leastRows: 2
    readonly property real titleHeight: Theme.typeTitle * Theme.lineFactor
    readonly property real chrome: 2 * Theme.spaceXl + titleHeight + Theme.spaceM + Theme.spaceS + lineHeight + Theme.spaceM + Theme.rowHeight
    readonly property real bandHeight: Math.max(0, Theme.bandBottom(height, u) - Theme.bandTop(height))
    readonly property real du: u * Theme.bandFit(height, u, (chrome + leastRows * Theme.rowHeight + (leastRows - 1) * Theme.spaceS) * u)
    readonly property real rowStep: (Theme.rowHeight + Theme.spaceS) * du
    readonly property real rowsRoom: bandHeight - chrome * du
    readonly property real rowsHeight: pane.naturalHeight <= rowsRoom + 0.5 ? pane.naturalHeight
        : Math.max(leastRows, Math.floor((rowsRoom + Theme.spaceS * du + 0.5) / rowStep)) * rowStep - Theme.spaceS * du

    Accessible.role: Accessible.Dialog
    Accessible.name: title

    FocusReturn { id: focusReturn; owner: sheet }

    function open() {
        focusReturn.note(Window.activeFocusItem)
        shown = true
        Sfx.open()
        pane.reflow()
        forceActiveFocus()
        focusRow(pane.focusableRows()[0])
    }

    function close() {
        if (!shown)
            return
        const had = activeFocus
        shown = false
        const back = focusReturn.take(had)
        if (had)
            back?.forceActiveFocus()
        closed()
    }

    function focusRow(row) {
        if (!row) {
            focusAccept()
            return
        }
        if (activeFocus) {
            row.forceActiveFocus()
        } else {
            pane.focus = true
            row.focus = true
        }
        pane.ensureFocusedVisible()
    }
    function focusAfter(row) {
        const list = pane.focusableRows()
        focusRow(list[list.indexOf(row) + 1])
    }
    function focusAccept() {
        if (activeFocus)
            acceptButton.forceActiveFocus()
        else
            acceptButton.focus = true
    }

    // The main button has the focus while the task runs, so no row gets a key.
    onBusyChanged: if (busy) focusAccept()

    visible: shown || opacity > 0
    opacity: shown ? 1 : 0
    enabled: shown
    Behavior on opacity { NumberAnimation { duration: Theme.pageMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap } }

    Rectangle {
        objectName: "formScrim"
        anchors.fill: parent
        color: Theme.scrim
    }

    GlassSheet {
        id: card
        objectName: "formCard"
        anchors.horizontalCenter: parent.horizontalCenter
        y: Theme.bandTop(sheet.height) + (sheet.bandHeight - height) / 2
        width: Math.min(996 * sheet.du, sheet.width - 96 * sheet.u)     // token-ok: component-local, 04 §5.15
        height: sheet.chrome * sheet.du + sheet.rowsHeight
        visible: sheet.cardShown
        u: sheet.du
        shown: sheet.shown

        Text {
            id: titleText
            objectName: "formTitle"
            x: Theme.spaceXl * sheet.du
            y: Theme.spaceXl * sheet.du
            width: parent.width - 2 * x
            height: sheet.titleHeight * sheet.du
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
            textFormat: Text.PlainText
            text: sheet.title
            color: Theme.text
            font.pixelSize: Theme.typeTitle * sheet.du
            font.weight: Theme.weightDemiBold
        }

        SettingsPane {
            id: pane
            objectName: "formRows"
            x: titleText.x
            y: titleText.y + titleText.height + Theme.spaceM * sheet.du
            width: titleText.width
            height: sheet.rowsHeight
            u: sheet.du
            opacity: sheet.busy ? Theme.disabledOpacity : 1
            focus: true
            leftExits: false
            below: acceptButton
            onExitRequested: sheet.close()
        }

        Icon {
            objectName: "formLineGlyph"
            x: titleText.x
            anchors.verticalCenter: lineText.verticalCenter
            visible: sheet.line !== ""
            name: "error"
            u: sheet.du
            size: sheet.lineGlyph
            color: Theme.errorText
        }
        Text {
            id: lineText
            objectName: "formLine"
            x: titleText.x + (sheet.lineGlyph + Theme.spaceS) * sheet.du
            y: pane.y + pane.height + Theme.spaceS * sheet.du
            width: titleText.x + titleText.width - x
            height: sheet.lineHeight * sheet.du
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
            textFormat: Text.PlainText
            Accessible.role: Accessible.StaticText
            Accessible.name: text
            text: sheet.line
            color: Theme.text
            font.pixelSize: Theme.typeCaption * sheet.du
        }

        Row {
            x: titleText.x
            y: lineText.y + lineText.height + Theme.spaceM * sheet.du
            spacing: Theme.spaceM * sheet.du

            PrimaryButton {
                id: acceptButton
                objectName: "formAccept"
                // As wide as the wider of its two labels, so Cancel stays where it is.
                width: Math.ceil(Math.max(idleLabel.advanceWidth, busyLabel.advanceWidth)) + 2 * Theme.spaceXl * sheet.du
                u: sheet.du
                text: sheet.busy ? sheet.busyText : sheet.acceptText
                busy: sheet.busy
                dimmed: !sheet.busy && sheet.acceptDimmed
                answers: sheet.line === ""     // the hint bar keeps its A until `line` has the reason
                onAccepted: sheet.accepted()
                onBlocked: sheet.refused()
            }
            SecondaryButton {
                id: cancelButton
                objectName: "formCancel"
                width: 300 * sheet.du       // token-ok: component-local, 04 §5.15
                u: sheet.du
                text: sheet.cancelText
                dimmed: sheet.busy
                onAccepted: sheet.close()
            }
        }
    }

    component LabelMetrics: TextMetrics {
        font.pixelSize: Theme.typeHeadline * sheet.du
        font.weight: Theme.weightDemiBold
    }
    LabelMetrics { id: idleLabel; text: sheet.acceptText }
    LabelMetrics { id: busyLabel; text: sheet.busyText }

    Item {
        id: aboveLayer
        anchors.fill: parent
    }

    function moveTo(item) {
        if (item.activeFocus)
            return
        item.forceActiveFocus()
        Sfx.navigate()
    }

    // The rows took their keys first; here come the buttons', and nothing leaves the modal.
    Keys.onPressed: event => {
        event.accepted = true
        if (busy || pane.activeFocus)
            return
        if (BackKey.isBackOrBackspace(event.key)) {
            ControlState.once(event, () => { Sfx.back(); close() })
        } else if (event.key === Qt.Key_Left) {
            moveTo(acceptButton)
        } else if (event.key === Qt.Key_Right) {
            moveTo(cancelButton)
        } else if (event.key === Qt.Key_Up) {
            const last = pane.focusableRows().slice(-1)[0]
            if (last) {
                focusRow(last)
                Sfx.navigate()
            }
        }
    }
    Keys.onReleased: event => { event.accepted = true }
}
