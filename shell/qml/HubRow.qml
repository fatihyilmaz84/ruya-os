import QtQuick
import RuyaShell

// One row of the Ruya Hub's list (04 §5 "Quick menu"): a pill drawn from its descriptor (`row`, HubRowList); a row of the kind
// "custom" has its own component in it. The owner's list has the focus and the keys.
Rectangle {
    id: action

    property real u: 1
    property var row: null
    property bool focused: false            // the list has the focus and stands on this row
    // Its Options menu is open: selected, without the ring (the focus is in the menu). A is held for that menu: the Hold ring.
    property bool anchored: false
    property bool holdShown: false
    property real holdProgress: 0
    readonly property bool ringed: focused && !anchored

    readonly property bool special: row !== null && row.kind === "custom"
    readonly property bool isChoice: row !== null && row.kind === "choice"
    readonly property bool isInfo: row !== null && row.kind === "info"
    readonly property bool isSlider: row !== null && row.kind === "slider"
    readonly property bool isAction: row !== null && row.kind === "action"
    readonly property bool isItem: row !== null && row.kind === "item"
    // (each reads `row` itself: the flags above may not have followed a changed `row` yet)
    readonly property string rowText: row !== null && row.kind !== "slider" && row.value ? row.value() : ""
    readonly property string sliderText: row !== null && row.kind === "slider" && row.value ? row.value() : ""
    readonly property string label: row === null ? "" : row.label

    Accessible.role: row !== null && row.button === true ? Accessible.Button : Accessible.MenuItem
    Accessible.name: row !== null && row.spoken ? row.spoken()
                     : isSlider ? qsTr("%1, %2").arg(label).arg(sliderText)
                     : rowText !== "" ? qsTr("%1, %2").arg(label).arg(rowText) : label
    height: special ? (content.item ? (content.item as Item).height : 0) : Theme.buttonHeight * u
    radius: special ? Theme.radiusL * u : height / 2
    color: anchored ? Theme.selectedFill : focused ? Theme.focusFill : Theme.glass
    border.width: ringed ? Theme.focusRingWidth * u : 1
    border.color: ringed ? Theme.focusRing : Theme.glassBorder

    HubRowContent {
        id: content
        width: parent.width
        row: action.row
        active: action.special
        sourceComponent: action.special ? action.row.component : null
    }
    OptionsMark {
        objectName: "hubOptionsMark"
        anchors { right: parent.right; rightMargin: 26 * action.u; verticalCenter: parent.verticalCenter }    // token-ok: 04 §5.11
        u: action.u
        shown: action.ringed && !!action.row?.options && !holdRing.shown
    }
    HoldRing {
        id: holdRing
        objectName: "hubHoldRing"
        anchors { right: parent.right; rightMargin: Theme.spaceXs * action.u; verticalCenter: parent.verticalCenter }
        u: action.u
        shown: action.holdShown
        progress: action.holdProgress
    }

    // An action's glyph stands before its words, the two centred together (Home).
    Icon {
        id: actionIcon
        objectName: "hubActionIcon"
        visible: action.isAction && action.row.icon !== undefined
        x: itemLabel.x - width - Theme.spaceS * action.u
        anchors.verticalCenter: parent.verticalCenter
        u: action.u
        name: visible ? action.row.icon : ""
        color: Theme.text
    }

    Text {
        id: itemLabel
        visible: !action.special && !action.isInfo && !action.isItem
        readonly property real leftEdge: Theme.spaceL * action.u
        // An action's words are centred; every other row starts at the left edge.
        x: !action.isAction ? leftEdge : (action.width - width + iconRoom) / 2
        readonly property real iconRoom: actionIcon.visible ? actionIcon.width + Theme.spaceS * action.u : 0
        anchors.verticalCenter: parent.verticalCenter
        width: Math.min(implicitWidth, action.width - leftEdge - iconRoom - Theme.spaceL * action.u
                        - (!action.isSlider ? panelValue.width + Theme.spaceM * action.u : 0))
        textFormat: Text.PlainText
        text: action.label
        color: Theme.text
        font.pixelSize: Theme.typeHeadline * action.u
        font.weight: Theme.weightDemiBold
        elide: Text.ElideRight
    }
    // A slider row: a bar and the number (the same as the volume OSD).
    Rectangle {
        id: track
        objectName: "quickMenuSliderTrack"
        visible: action.isSlider
        anchors { left: itemLabel.right; leftMargin: Theme.spaceM * action.u; right: valueText.left; rightMargin: Theme.spaceM * action.u; verticalCenter: parent.verticalCenter }
        height: 12 * action.u
        radius: height / 2
        color: Theme.glass
        Rectangle {
            objectName: "quickMenuSliderFill"
            width: parent.width * (action.row !== null && action.row.fraction ? action.row.fraction() : 0)
            height: parent.height
            radius: parent.radius
            color: Theme.text
        }
    }
    Text {
        id: valueText
        objectName: "quickMenuSliderValue"
        visible: action.isSlider
        anchors { right: parent.right; rightMargin: Theme.spaceL * action.u; verticalCenter: parent.verticalCenter }
        width: 70 * action.u
        horizontalAlignment: Text.AlignRight
        text: action.sliderText
        color: Theme.text
        font.pixelSize: Theme.typeBody * action.u
    }
    // A panel row's value at the right ("On", the chosen output). A choice with a neighbour to
    // step to has its arrows, as Settings' choice rows do; only the name is elided.
    Row {
        id: panelValue
        objectName: "hubRowValue"
        visible: !action.special && !action.isInfo && !action.isSlider && !action.isItem
        anchors { right: parent.right; rightMargin: Theme.spaceL * action.u; verticalCenter: parent.verticalCenter }
        spacing: Theme.spaceXs * action.u
        readonly property bool arrows: action.isChoice && action.row.choices().length > 1
        readonly property real circle: 48 * action.u      // token-ok: ChoiceRow.circle, one arrow look
        // What the label leaves, less a little slack (rounding): a device's name
        // elides before the label does.
        readonly property real room: action.width - 2 * Theme.spaceL * action.u - Theme.spaceM * action.u - Theme.spaceXs * action.u - itemLabel.implicitWidth
        Rectangle {
            id: leftArrow
            objectName: "hubArrowLeft"
            visible: panelValue.arrows
            anchors.verticalCenter: parent.verticalCenter
            width: panelValue.circle
            height: width
            radius: width / 2
            color: Theme.selectedFill
            Icon { anchors.centerIn: parent; u: action.u; name: "chevron_left"; color: Theme.text }
        }
        Text {
            id: valueName
            objectName: "hubValueText"
            anchors.verticalCenter: parent.verticalCenter
            width: Math.min(implicitWidth, panelValue.room - (panelValue.arrows ? 2 * (panelValue.circle + panelValue.spacing) : 0))
            textFormat: Text.PlainText      // a device's name comes from outside
            text: action.rowText
            color: Theme.text
            font.pixelSize: Theme.typeBody * action.u
            elide: Text.ElideRight
        }
        Rectangle {
            objectName: "hubArrowRight"
            visible: panelValue.arrows
            anchors.verticalCenter: parent.verticalCenter
            width: panelValue.circle
            height: width
            radius: width / 2
            color: Theme.selectedFill
            Icon { anchors.centerIn: parent; u: action.u; name: "chevron_right"; color: Theme.text }
        }
    }
    // A notification (an item row, RUY-414): the kind's 48 u badge, the title and under it the age and
    // the detail, compact enough for four of them without a scroll.
    Rectangle {
        id: itemBadge
        objectName: "hubItemBadge"
        visible: action.isItem
        x: (action.height - width) / 2
        anchors.verticalCenter: parent.verticalCenter
        width: 48 * action.u              // token-ok: compact notification badge, 04 §5
        height: width
        radius: width / 2
        color: Theme.toastBadgeFill(action.isItem ? (action.row.item.kind ?? "info") : "info")
        Icon {
            anchors.centerIn: parent
            u: action.u
            size: 28            // token-ok: glyph of the compact badge
            color: Theme.toastColor(action.isItem ? (action.row.item.kind ?? "info") : "info")
            name: {
                if (!action.isItem)
                    return ""
                const it = action.row.item
                return (it.icon ?? "") !== "" ? it.icon : Notifications.kindGlyph(it.kind)
            }
        }
    }
    // A pinned item wears the pin, as in the centre sheet (RUY-638).
    Icon {
        id: hubItemPin
        objectName: "hubItemPin"
        visible: action.isItem && action.row.item.pinned === true
        anchors.verticalCenter: parent.verticalCenter
        x: action.width - width - Theme.spaceL * action.u
        u: action.u
        size: 32            // token-ok: as the sheet's pin
        name: "push_pin"
        filled: true
        color: Theme.toastWarning
    }
    Column {
        id: itemTexts
        visible: action.isItem
        x: itemBadge.x + itemBadge.width + Theme.spaceS * action.u
        anchors.verticalCenter: parent.verticalCenter
        width: action.width - x - Theme.spaceL * action.u - (hubItemPin.visible ? hubItemPin.width + Theme.spaceS * action.u : 0)
        Text {
            objectName: "hubItemTitle"
            width: parent.width
            textFormat: Text.PlainText      // an app's words: never markup (T-286)
            text: action.label
            color: Theme.text
            font.pixelSize: Theme.typeBody * action.u
            font.weight: Theme.weightDemiBold
            elide: Text.ElideRight
        }
        Text {
            objectName: "hubItemDetail"
            width: parent.width
            textFormat: Text.PlainText
            text: action.rowText
            color: Theme.text
            font.pixelSize: Theme.typeCaption * action.u
            elide: Text.ElideRight
        }
    }
    // A reading (an info row, T-452): the label small above, the value under it at the full width, so
    // "Not available on this console" is never cut off. The value is always `text` (contrast, 04 §7):
    // the words carry the state.
    // An info row's glyph (a pad's family, T-453).
    Icon {
        id: infoIcon
        objectName: "hubInfoIcon"
        visible: action.isInfo && action.row.icon !== undefined
        x: Theme.spaceL * action.u
        anchors.verticalCenter: parent.verticalCenter
        u: action.u
        name: action.isInfo && action.row.icon ? action.row.icon : ""
    }
    Column {
        id: infoRow
        visible: action.isInfo
        x: Theme.spaceL * action.u + (infoIcon.visible ? infoIcon.width + Theme.spaceS * action.u : 0)
        anchors.verticalCenter: parent.verticalCenter
        width: action.width - x - Theme.spaceL * action.u
        Text {
            objectName: "hubInfoLabel"
            width: parent.width
            textFormat: Text.PlainText      // a device's name comes from outside
            text: action.label
            color: Theme.text
            // A row with no value is one line of body text ("No controllers connected.").
            font.pixelSize: (action.rowText === "" ? Theme.typeBody : Theme.typeCaption) * action.u
            font.weight: Theme.weightDemiBold
            elide: Text.ElideRight
        }
        Text {
            objectName: "hubInfoValue"
            visible: action.rowText !== ""
            width: parent.width
            textFormat: Text.PlainText
            text: action.rowText
            color: Theme.text
            font.pixelSize: Theme.typeBody * action.u
            elide: Text.ElideRight
        }
    }
}
