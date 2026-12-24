pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The power card (02 §1.4b, 04 §5.14): what a held Guide opens, over whatever is on the screen. Sleep, Restart, Turn off, a
// divider, Switch profile: the choices of PowerChoices that this console allows. It takes every key; Guide goes to the Shell
// before any item. The focus is on Sleep; without Sleep on Turn off, never on Restart while there is another row.
//
//   open()          takes the focus; the sheet and its rows grow out of the Hold ring, which stood where the focused row is
//   chosen(id)      a row was pressed; the card stays, the Shell closes it when the choice is made
//   covered         the question ("Turn off now?") is over it: the card gives way and comes back on the same row
//   close(), closed(target)   `target` had the focus before; the Shell gives it back (Shell.giveBack)
FocusScope {
    id: card

    property real u: 1
    property real marginX: 0
    property bool canSwitch: false      // a profile is signed in: Switch profile is offered
    property bool covered: false
    property bool overApp: false        // Back resumes the app under it

    property bool shown: false
    // What had the focus. The Shell changes it when something else comes to the front meanwhile; null: whatever is on top.
    property Item returnTo: null

    readonly property var rows: [...PowerChoices.allowed, ...(canSwitch ? ["switch"] : [])].map((id, i) => (
        { id: id, label: PowerChoices.label(id), icon: PowerChoices.icon(id), divider: id === "switch" && i > 0 }))
    // The focused row, by position and by action (kept when the rows change).
    property int current: 0
    property string currentId: ""

    readonly property var modalHints: [{ action: "accept", text: qsTr("Select") },
                                       { action: "back", text: overApp ? qsTr("Resume") : qsTr("Back") }]

    signal chosen(string id)
    signal closed(Item target)
    // Nothing is left to choose: the Shell closes the card, with the question that may lie over it.
    signal emptied()

    // ---- geometry (pixels) ----
    readonly property MenuRowPlaces places: MenuRowPlaces {
        rows: card.rows
        u: card.u
    }
    readonly property real pad: Theme.spaceS * u
    readonly property real sheetWidth: 560 * u          // a literal of this component, the Options menu's (04 §5.14)
    readonly property real sheetHeight: places.height + 2 * pad
    readonly property real sheetY: Math.round((height - sheetHeight) / 2)
    // Where the rows begin.
    readonly property real rowsX: marginX + pad
    readonly property real rowsY: sheetY + pad
    // The row that has the focus when the card opens, and the Hold ring that stands at its left end before that.
    readonly property int startRow: Math.max(0, rows.findIndex(r => r.id === ["suspend", "poweroff", "switch"].find(id => rows.some(o => o.id === id))))
    readonly property real ringY: rowsY + (places.tops[startRow] ?? 0)
    // The ring's place when the card opened, which it grows from: the rows and the focus can change meanwhile.
    property real grownFromY: 0

    // 0: the ring's own place and size; 1: the card's.
    property real grown: 1
    function between(ring, own) { return ring + (own - ring) * grown }
    NumberAnimation {
        id: growth
        target: card
        property: "grown"
        from: 0
        to: 1
        duration: Theme.overlayMs
        easing.type: Easing.Bezier
        easing.bezierCurve: Theme.easeSnap
    }

    // It is there at once (it continues the ring), and fades when it goes or gives way.
    property bool appearing: false
    visible: (shown && !covered) || opacity > 0
    enabled: shown
    opacity: shown && !covered ? 1 : 0
    Behavior on opacity {
        enabled: !card.appearing
        NumberAnimation { duration: Theme.overlayMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap }
    }

    Accessible.role: Accessible.PopupMenu
    Accessible.name: qsTr("Power")

    function open() {
        returnTo = Window.activeFocusItem
        current = startRow
        currentId = rows[current]?.id ?? ""
        grownFromY = ringY
        appearing = true
        grown = 0                       // now, not at the animation's first step
        shown = true
        appearing = false
        growth.restart()
        forceActiveFocus()
        Sfx.navigate()
    }

    function close() {
        if (!shown)
            return
        const target = returnTo
        shown = false
        returnTo = null
        closed(target)
    }

    // B, and a short press of Guide.
    function back() {
        Sfx.back()
        close()
    }

    function move(step) {
        const next = Math.max(0, Math.min(rows.length - 1, current + step))
        if (next === current)
            return
        current = next
        currentId = rows[next].id
        Sfx.navigate()
    }

    // logind changed its mind: the focus stays on the same action, else on the row now at that place, but not on Restart
    // while there is another.
    onRowsChanged: {
        if (!shown)
            return
        if (rows.length === 0) {
            emptied()
            return
        }
        const at = rows.findIndex(r => r.id === currentId)
        let next = at >= 0 ? at : Math.min(current, rows.length - 1)
        if (at < 0 && rows[next].id === "restart" && rows.length > 1)
            next = next + 1 < rows.length ? next + 1 : next - 1
        current = next
        currentId = rows[next].id
    }

    GlassShadow {
        objectName: "powerCardShadow"
        anchors.fill: sheet
        u: card.u
        radius: sheet.radius
        kind: "panel"
    }

    Rectangle {
        id: sheet
        objectName: "powerCardSheet"
        x: card.between(card.rowsX, card.marginX)
        y: card.between(card.grownFromY, card.sheetY)
        width: card.between(card.places.rowHeight, card.sheetWidth)
        height: card.between(card.places.rowHeight, card.sheetHeight)
        radius: card.between(card.places.rowHeight / 2, Theme.radiusL * card.u)
        color: Theme.panel

        GlassLayers {
            anchors.fill: parent
            u: card.u
            radius: parent.radius
            grain: false                // nothing is blurred behind it
        }
    }

    // The rows and the glide share one coordinate space, which does not move while the sheet grows.
    Item {
        id: list

        readonly property real ringY: card.grownFromY - y

        x: card.rowsX
        y: card.rowsY

        FocusGlide {
            id: glide
            objectName: "powerCardGlide"
            u: card.u
            orientation: Qt.Vertical
            shown: card.shown && card.rows.length > 0
            following: growth.running       // the last step too, which `grown < 1` would let it glide
        }

        Repeater {
            model: card.rows

            delegate: MenuRow {
                id: row

                required property int index
                required property var modelData

                objectName: "powerCard_" + modelData.id
                y: card.between(list.ringY, card.places.tops[index] ?? 0)
                width: card.between(card.places.rowHeight, card.sheetWidth - 2 * card.pad)
                u: card.u
                label: modelData.label
                icon: modelData.icon
                focused: card.current === index && card.shown
                glided: glide.active
                reveal: card.grown

                onFocusedChanged: if (focused) glide.target = row
                Component.onCompleted: if (focused) glide.target = row
            }
        }

        // The ring's glyph gives way to the focused row's.
        Icon {
            objectName: "powerCardRingGlyph"
            visible: card.grown < 1
            opacity: 1 - card.grown
            x: (card.places.rowHeight - Theme.iconM * card.u) / 2
            y: list.ringY + x
            u: card.u
            name: PowerChoices.icon("poweroff")
            color: Theme.text
        }

        Rectangle {
            objectName: "powerCardDivider"
            readonly property int index: card.rows.findIndex(r => r.divider)
            visible: index > 0
            opacity: card.grown
            x: Theme.spaceL * card.u
            y: card.between(list.ringY, card.places.dividerY(index))
            width: Math.max(0, card.between(card.places.rowHeight, card.sheetWidth - 2 * card.pad) - 2 * x)
            height: Theme.hairlineAt(card.u)
            color: Theme.glassBorder
        }
    }

    // A modal: every key is taken. A held key repeats: that is no second press, nor an A that was down before the card came.
    Keys.onPressed: event => {
        if (event.key === Qt.Key_Up) {
            card.move(-1)
        } else if (event.key === Qt.Key_Down) {
            card.move(1)
        } else if (BackKey.isBackOrBackspace(event.key)) {
            ControlState.once(event, card.back)
        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            ControlState.once(event, () => {
                Sfx.select()
                card.chosen(card.currentId)
            })
        }
        event.accepted = true
    }
    Keys.onReleased: event => { event.accepted = true }
}
