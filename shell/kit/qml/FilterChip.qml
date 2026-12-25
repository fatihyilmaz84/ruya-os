import QtQuick
import RuyaKit

// One pill of a filter bar (RUY-1912, 04 §5.8 "The bar's parts"): 76 high (`buttonHeight`), radius half the height, the
// label `typeBody` on one line, plain text. Every part of the bar is one of these, by what it sets:
//  - a filter chip: `filterOn` and `removable` (`selectedFill` with no rim, `spaceL` before the label, `spaceM` after the
//    `close` icon, which follows the label `spaceXs` apart), `maxTextWidth` 320;
//  - the Search field: `iconName: "search"`; with no query `placeholder` (Regular in `textDim`), with one `filterOn`;
//  - Clear all and "+N more": the plain glass pill (`glass`, a `hairline` `glassBorder`), `weight` Regular;
//  - a button (Filter, Sort & view): an `iconName` and the label DemiBold.
// Focused, any of them: `focusFill` and the 4 u `focusRing` on the pill's edge. A press of Accept emits `accepted()`
// once (ControlState.once: a held key repeats nothing); the owner does what it means.
FocusScope {
    id: chip

    property real u: 1
    property string text
    property string iconName: ""          // before the label (the Search field, a button)
    property bool removable: false        // the `close` icon after the label (a filter chip)
    property bool filterOn: false         // the filter-on look: `selectedFill`, no rim
    property bool placeholder: false      // the words are a placeholder: Regular in `textDim`
    property int weight: Theme.weightDemiBold
    property real maxTextWidth: 0         // design px; 0: the label is never elided
    property bool iconOnly: false         // a bar too narrow for the words: the icon alone (the accessible name keeps them)
    // What a screen reader says (the whole label, also when it is elided on screen).
    property string accessibleName: text

    signal accepted()

    readonly property real padLeft: Theme.spaceL * u
    readonly property real padRight: (removable ? Theme.spaceM : Theme.spaceL) * u
    readonly property real leading: iconName !== "" ? (Theme.iconM + Theme.spaceS) * u : 0
    readonly property real trailing: removable ? (Theme.spaceXs + Theme.iconM) * u : 0

    // The pill's width around a label of `textWidth` (the label's own width, as a TextMetrics in `labelFont` measures
    // it): the one formula of the pill and of the bar's fold (04 §5.8).
    function widthFor(textWidth) {
        return padLeft + leading + labelWidthFor(textWidth) + trailing + padRight
    }
    // The room a label of `textWidth` gets: all of it, up to `maxTextWidth` (past it the label elides).
    function labelWidthFor(textWidth) {
        return maxTextWidth > 0 ? Math.min(textWidth, maxTextWidth * u) : textWidth
    }
    readonly property font labelFont: label.font
    readonly property real iconOnlyWidth: 2 * Theme.spaceL * u + Theme.iconM * u

    implicitWidth: iconOnly ? iconOnlyWidth : widthFor(label.implicitWidth)
    implicitHeight: Theme.buttonHeight * u
    width: implicitWidth
    height: implicitHeight

    Accessible.role: Accessible.Button
    Accessible.name: accessibleName
    Accessible.focusable: true

    Rectangle {
        objectName: "chipFace"
        anchors.fill: parent
        radius: height / 2
        // A pill lies on the page's blurred ground; with no blur (the Performance tier) its glass is opaque (T-434).
        color: chip.activeFocus ? Theme.focusFill
               : chip.filterOn ? Theme.selectedFill
               : (Theme.blurMax > 0 ? Theme.glass : Theme.glassOpaque)
        border.width: chip.activeFocus ? Theme.focusRingWidth * chip.u : chip.filterOn ? 0 : Theme.hairlineAt(chip.u)
        border.color: chip.activeFocus ? Theme.focusRing : Theme.glassBorder
        Behavior on color { ColorAnimation { duration: Theme.focusMs } }
    }

    Icon {
        objectName: "chipIcon"
        visible: chip.iconName !== ""
        anchors { left: parent.left; leftMargin: chip.padLeft; verticalCenter: parent.verticalCenter }
        u: chip.u
        name: chip.iconName
        color: Theme.text
    }

    Text {
        id: label
        objectName: "chipLabel"
        visible: !chip.iconOnly
        anchors { left: parent.left; leftMargin: chip.padLeft + chip.leading; verticalCenter: parent.verticalCenter }
        // Its own width, not what is left of the chip's (fractional paddings would leave it a hair short and elide it).
        width: chip.labelWidthFor(implicitWidth)
        elide: Text.ElideRight
        maximumLineCount: 1
        textFormat: Text.PlainText        // a value's own name (a system, a search): never markup
        text: chip.text
        color: chip.placeholder ? Theme.textDim : Theme.text
        font.pixelSize: Theme.typeBody * chip.u
        font.weight: chip.placeholder ? Font.Normal : chip.weight
    }

    Icon {
        objectName: "chipClose"
        visible: chip.removable
        anchors { right: parent.right; rightMargin: chip.padRight; verticalCenter: parent.verticalCenter }
        u: chip.u
        name: "close"
        color: Theme.text
    }

    Keys.onReturnPressed: event => ControlState.once(event, chip.activate)
    Keys.onEnterPressed: event => ControlState.once(event, chip.activate)
    function activate() {
        Sfx.select()
        accepted()
    }
}
