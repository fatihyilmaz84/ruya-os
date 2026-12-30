pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit

// Label plus a value text, in one of four kinds (RUY-512, 04 §5 "Setting row kinds"): what A does is
// drawn at the row's right end.
//  - "item": a glass pill, the value at the right; A acts on the thing (Connect, Select).
//    `current: true` marks the one in use: DemiBold label and a filled check at the right.
//  - "page": the value, then a chevron; A opens a page, a picker or the keyboard.
//  - "action": the label centred, DemiBold; a `value` (or `detail`) is the status line under it.
//    `emphasis: "primary"` makes it the one main verb of a flow (`primaryFill`).
//  - "info": a fact. No pill, no sound, no signal; A is silent.
// `kind` is required: a row that forgets it fails when it is created (RUY-575), it never silently looks like an item.
// A row that has an Options menu (RUY-1176, 02 §1.7 "What Accept does"; the menu itself is the pane's, through
// `optionsRequested()` and `Page.surfaceOptions`) is one of two kinds:
//  - `hasOptions`: A does the row's main action and Start opens the menu; so does holding A for `longPressMs`, with
//    the Hold ring at the row's right end (Accept then acts on release, a tap as before). Hint: A <verb>, Start Options.
//  - `hasOptions` and `acceptOpensOptions`: several actions and none main; A opens the menu on press (no hold, no
//    ring) and so does Start. Hint: A Options.
// Focused, either shows the options mark (OptionsMark) at its right end; its place is kept free at rest too, so nothing moves.
// While the menu is open the owner sets `anchored`: `selectedFill` and a DemiBold label, no ring.
// A row with `enabled: false` is a message: flat like a fact, never focused, with an info icon.
SettingControl {
    id: row

    property string value
    required property string kind
    // "" or "primary" (kind "action").
    property string emphasis: ""
    // The one in use, in a list where exactly one thing is (kind "item").
    property bool current: false
    // A message: disabled itself (`enabled` is false for a row under a disabled pane too, which is no message).
    readonly property bool isMessage: !enabled && (!parent || parent.enabled)
    readonly property bool isFact: kind === "info"
    readonly property bool isAction: kind === "action" && !isFact
    readonly property bool isPage: kind === "page" && !isFact
    readonly property bool isCurrent: current && kind === "item" && !isFact
    // The room the chevron or the current mark at the right end takes: its box plus the gap to the value.
    readonly property real markWidth: Theme.iconM + Theme.spaceXxs
    // The options mark lies `optionsMarkInset` from the right edge; what the row shows at its right end stops `endInset` from
    // that edge: `spaceS` before the mark's box, so its dots never read as an ellipsis of the value, or `spaceS` (a chevron, the current mark) or `spaceL` (the value) from the edge.
    readonly property real optionsMarkInset: 26 // token-ok: component-local, 04 §5
    readonly property bool hasEndMark: isPage || isCurrent
    // The room an item of the owner's own takes before the value (a bar), its gap to the value included.
    property real innerRoom: 0
    readonly property real endInset: hasOptions && !isFact ? optionsMarkInset + Theme.iconM + Theme.spaceS : hasEndMark ? Theme.spaceS : Theme.spaceL

    // The row has an Options menu; see above. `acceptOpensOptions` makes A open it.
    property bool hasOptions: false
    property bool acceptOpensOptions: false
    // The colour of the value: `warningText` for a state the player must fix (Not fully paired).
    property color valueColor: Theme.text
    readonly property bool holdsAccept: hasOptions && !acceptOpensOptions && !isFact

    signal activated()
    // Start, a long A, or A on a row that `acceptOpensOptions`: the pane asks the Shell to open the menu.
    signal optionsRequested()
    // A on a dimmed row that `acceptOpensOptions` (RUY-1719): A opens no menu and says so (a reason is its owner's); the
    // hint bar names no A (ControlState.resolveHints). Any other dimmed row emits `activated()`, and its owner says why.
    signal blocked()

    flat: isFact || isMessage
    primary: isAction && emphasis === "primary"
    centered: isAction
    labelWeight: isCurrent || anchored || isAction ? Theme.weightDemiBold : Font.Normal
    labelColor: primary ? Theme.onPrimary : Theme.text
    defaultIconName: isMessage ? "info" : ""
    hintKind: isFact ? "info" : hasOptions && acceptOpensOptions ? "options" : isPage ? "page" : "item"
    optionsHint: holdsAccept
    // A page or fact row whose name and value are not both whole puts the value under the name (04 §5.20).
    readonly property bool valueBelow: mayStack && (isPage || isFact) && value !== "" && detail === ""
        && (labelLeft + labelWanted + Theme.spaceS * u + valueMetrics.advanceWidth
            + (endInset + innerRoom + (hasEndMark ? markWidth : 0)) * u > width || valueMetrics.advanceWidth > width * 0.5)
    detailFallback: isAction || valueBelow ? value : ""
    detailColor: valueBelow ? valueColor : labelColor

    accessibleValue: value
    Accessible.role: isFact || isMessage ? Accessible.StaticText : Accessible.Button
    Accessible.checkable: isCurrent
    Accessible.checked: isCurrent
    // What the right end takes beyond the usual spaceL margin, for the label and detail to end before.
    trailingWidth: isAction ? 0
                   : (value !== "" && !valueBelow ? valueText.width + Theme.spaceS * u : 0)
                     + ((hasEndMark ? markWidth : 0) + innerRoom + endInset - Theme.spaceL) * u

    // How wide the value may be in a row this wide. It never takes more than half the row (04 §5), so the label always stays
    // readable; a longer one is elided. The label comes first (RUY-609): the value gets only what the label leaves (its whole
    // width, the gap and the mark), but at least a quarter of the row, and then the label elides instead.
    function valueRoom(rowWidth, inner = innerRoom) {
        const labelLeaves = rowWidth - labelLeft - labelWanted - Theme.spaceS * u - (endInset + inner + (hasEndMark ? markWidth : 0)) * u
        return Math.min(rowWidth * 0.5, Math.max(rowWidth * 0.25, labelLeaves))     // 0.5, 0.25: layout ratios, not design tokens
    }
    // The value would be whole in a row this wide: for a page that gives a row more room only then (internal).
    // `textWidth`: the value's, for a row that does not show it here now (it stands under the label).
    // `inner`: the `innerRoom` to reckon with, where it follows from the answer.
    function holdsValue(rowWidth, textWidth = valueText.implicitWidth, inner = innerRoom) {
        return textWidth <= valueRoom(rowWidth, inner)
    }

    TextMetrics {
        id: valueMetrics
        font: valueText.font
        text: row.value
    }

    Text {
        id: valueText
        objectName: "value"
        visible: !row.isAction && !row.valueBelow
        // The value ends `spaceXxs` before the chevron or the current mark, or `endInset` from the edge with neither.
        anchors {
            right: row.isPage ? chevron.left : row.isCurrent ? currentMark.left : parent.right
            rightMargin: (row.hasEndMark ? Theme.spaceXxs : row.endInset) * row.u
            verticalCenter: parent.verticalCenter
        }
        width: Math.min(implicitWidth, row.valueRoom(row.width))
        elide: Text.ElideRight
        horizontalAlignment: Text.AlignRight
        textFormat: Text.PlainText      // a value may be a name from a drive (a wallpaper): never markup
        text: row.value
        opacity: row.endOpacity
        color: row.valueColor
        font.pixelSize: Theme.typeBody * row.u
    }

    // Opens a page, a picker or the keyboard.
    Icon {
        id: chevron
        objectName: "chevron"
        visible: row.isPage
        opacity: row.endOpacity
        anchors { right: parent.right; rightMargin: row.endInset * row.u; verticalCenter: parent.verticalCenter }
        u: row.u
        name: "chevron_right"
        color: Qt.alpha(Theme.text, row.dimmed ? Theme.disabledOpacity : 1)
    }

    // The one in use.
    Icon {
        id: currentMark
        objectName: "currentMark"
        visible: row.isCurrent
        opacity: row.endOpacity
        anchors { right: parent.right; rightMargin: row.endInset * row.u; verticalCenter: parent.verticalCenter }
        u: row.u
        name: "check_circle"
        filled: true
        color: Qt.alpha(Theme.text, row.dimmed ? Theme.disabledOpacity : 1)
    }

    // The options mark, built only for a row that has a menu.
    Loader {
        anchors { right: parent.right; rightMargin: row.optionsMarkInset * row.u; verticalCenter: parent.verticalCenter }
        active: row.hasOptions && !row.isFact
        sourceComponent: OptionsMark {
            objectName: "rowOptionsMark"
            u: row.u
            shown: row.optionsOffered && row.activeFocus && !row.anchored && !(row.hold?.ringShown ?? false)
        }
    }

    // While the Hold ring shows, what the row shows at its right end (the value, the current mark, a chevron) gives way to
    // it: it fades to 0 over `focusMs` as the ring fades in, and comes back at once when the ring goes (a release, or the
    // menu opening), as the ring itself is cut. The layout never changes, no width is reserved for the ring (04 section 5).
    property real endOpacity: 1
    Connections {
        target: row.hold
        function onRingShownChanged() {
            if (row.hold.ringShown && Theme.focusMs > 0) {
                endFade.restart()
            } else {
                endFade.stop()
                row.endOpacity = row.hold.ringShown ? 0 : 1
            }
        }
        function onTapped() { row.accept() }
        function onLongPressed() { row.optionsRequested() }
    }
    NumberAnimation {
        id: endFade
        target: row
        property: "endOpacity"
        from: 1
        to: 0
        duration: Theme.focusMs
    }

    // The Hold ring of a row that has a menu and a main action, `spaceXs` inside the right end, and with it the
    // AcceptHold (a Timer and a NumberAnimation) that drives it: accept on release and a long press, as on the cards (a
    // tap does the main action, a hold opens the menu). Built only for a row that has one: most rows of a pane never hold.
    component HeldRing: HoldRing {
        readonly property AcceptHold hold: AcceptHold { objectName: "rowHold" }
        shown: hold.ringShown
        progress: hold.ringProgress
    }
    Loader {
        id: holdLoader
        anchors { right: parent.right; rightMargin: Theme.spaceXs * row.u; verticalCenter: parent.verticalCenter }
        active: row.holdsAccept
        sourceComponent: HeldRing {
            objectName: "rowHoldRing"
            u: row.u
        }
    }
    // The row's AcceptHold; null for a row that does not hold Accept (the one place that reads the loader).
    // Its tapped and long-pressed signals are handled by the Connections above.
    readonly property AcceptHold hold: (holdLoader.item as HeldRing)?.hold ?? null

    function accept() {
        if (isFact)
            return
        Sfx.select()
        activated()
    }

    onActiveFocusChanged: if (!activeFocus) hold?.cancel()

    function acceptPressed(event) {
        if (isFact)
            return
        if (acceptOpensOptions && hasOptions)
            ControlState.once(event, dimmed ? blocked : optionsRequested)      // the Shell plays the select sound
        else if (!(holdsAccept && hold.press(event)))
            ControlState.once(event, accept)
    }
    Keys.onReturnPressed: event => acceptPressed(event)
    Keys.onEnterPressed: event => acceptPressed(event)
    Keys.onReleased: event => {
        if (!(holdsAccept && hold.release(event)))
            event.accepted = false
    }
    // Start (the options button) opens the menu of a row that has one; on any other row it bubbles on.
    Keys.onMenuPressed: event => {
        if (!hasOptions || isFact) {
            event.accepted = false
            return
        }
        ControlState.once(event, optionsRequested)
    }
}
