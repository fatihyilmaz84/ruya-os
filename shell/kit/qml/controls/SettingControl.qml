import QtQuick
import RuyaKit

// Base of every settings row: a rounded bar with the label on the left and a visible focus
// ring. Subtypes add their own content on the right. Rows handle only the keys they use;
// Up/Down and anything else bubble to the pane, which moves between rows.
FocusScope {
    id: control

    property real u: 1
    property string label
    // The end of a device's address that follows the label, " (00:05)" (DeviceIcons.shownParts, RUY-21): when the
    // label is too long, it is cut before this tail, which stays whole (04 section 3, "Names from outside").
    property string labelTail: ""
    // A row about a person (04 §5.19): their disc before the label, decorative (the label names them). A
    // `personColor` with no alpha is no disc; the name gives the letter, `personPicture` the avatar.
    property string personName
    property color personColor: "transparent"
    property url personPicture
    readonly property bool hasPerson: personColor.a > 0
    // Optional icon before the label (a name from Icon.qml, e.g. a device's kind, T-199). Decorative:
    // what it shows is also in the label or the accessible value. Not together with a person.
    property string iconName
    // The icon a kind brings when the row sets none (the message row's `info`, RUY-512).
    property string defaultIconName
    readonly property string shownIconName: iconName !== "" ? iconName : defaultIconName
    readonly property bool hasIcon: (shownIconName !== "" || iconSource !== "") && !hasPerson
    // A picture in the icon slot (RUY-48: a game's own icon on the Activity page): a path or URL. While
    // it loads, and when it fails, the glyph of `iconName` shows (set one as the fallback).
    property string iconSource
    readonly property bool hasPicture: iconSource !== "" && iconPicture.status === Image.Ready
    // Optional controller button in the icon slot (RUY-465, 04 §5): a `ButtonGlyph` at `glyphSize`
    // (the size of `iconM`) for a row about one button (Remap buttons): the glyph of that button
    // position on a pad of `glyphFamily` (RUY-41). The button's name is the label, so the glyph is
    // decorative too. Not together with a person or an icon.
    property string glyphPosition
    property string glyphFamily
    readonly property bool hasGlyph: glyphPosition !== "" && !hasPerson && !hasIcon

    // The row is there but cannot be used now (an audio output that is not connected, T-348): its label
    // and icon are drawn at Theme.disabledOpacity (a value text, e.g. the reason, stays whole). It still takes
    // focus, so the reason can be read. Accept on it says why (the owner's toast) and never acts, so its hint bar names
    // no A (the hint bar's resolver, ControlState.resolveHints, ADR-054).
    property bool dimmed: false

    // A tall row (a chart, T-247) rounds its corners with a token instead of height / 2, and may
    // draw its own text in place of the label.
    property real cornerRadius: (trailingLine > 0 ? Theme.rowHeight * u : height) / 2
    property bool labelVisible: true
    // An action's label that is wider than the row takes a second line and is not cut (RUY-2318); where two do not do it
    // (200 % with a wide screen edge) a third, and the row is higher for it. Not with a status line under it.
    readonly property bool labelWraps: centered && !hasDetail && labelTail === ""

    // Where the label ends, so a subtype can place text after it (SliderRow's caption, T-312).
    readonly property real labelRight: labelText.x + labelText.width
    // How far from the row's leading edge the label starts (an action's is centred instead) and how wide it wants to be, whole
    // (SettingRow gives the value what is left, RUY-609). Not `labelText.x`: in a mirrored layout that follows from the
    // label's width, which is made from this (a binding loop, RUY-2070).
    readonly property real labelLeft: (hasPerson ? Theme.spaceXxxl
                                       : hasIcon || hasGlyph ? Theme.spaceL + Theme.iconM + Theme.spaceS
                                       : Theme.spaceL) * u
    // From metrics that never cut, not from `labelText.implicitWidth` (the width of the text after the tail cut) and not
    // from the metrics that cut it: the cut is made from the room the value leaves, which is made from this (a binding
    // loop; a TextMetrics notifies all its values when its `elideWidth` changes).
    readonly property real labelWanted: wholeMetrics.advanceWidth + tailMetrics.advanceWidth

    // Optional second line under the label (RUY-39, 04 §5): `typeCaption` Regular in `text`, `spaceXxs`
    // under the label, both centred in the row together; one line, elided; appended to the accessible
    // name. With a detail the label is one line and elided too. `trailingWidth` is what a subtype draws
    // on the right (SettingRow's value), so the two lines end before it.
    property string detail
    // The second line's colour, for a row whose detail is its state (`warningText`, `errorText`); the label's by default.
    property color detailColor: labelColor
    // The detail says why the row is dimmed (04 §8): it is not dimmed with it, and takes two lines where it must. Internal
    // (RUY-2290): the row's owner gives it the height.
    property bool detailExplains: false
    // The second line takes two where one does not hold it, and the row is higher for it: a size is never cut.
    // Internal (RUY-2318).
    property bool detailWraps: detailExplains
    // Where a label that is too long is cut: at its end, or in its middle for a file's own name, whose end tells it apart
    // (04 §5.6). A label with a `labelTail` is always cut before the tail.
    property int labelElide: Text.ElideRight
    // A second line a kind supplies when `detail` is empty (an action's status, RUY-512).
    property string detailFallback
    readonly property string detailShown: detail !== "" ? detail : detailFallback
    property real trailingWidth: 0
    readonly property bool hasDetail: detailShown !== ""

    // The row's look by kind (RUY-512, 04 §5 "Setting row kinds"). `flat`: a fact or a message, with no
    // fill and no GlassLayers at rest (focus is the normal row focus). `ruleBelow`: a hairline along the
    // bottom edge, set by the pane when the next visible row is a fact too. `centered`: label (and
    // detail) centred in the row, the icon `spaceS` before the label (an action). `primary`: the
    // `primaryFill` pill with its ring `focusRingOffset` outside. `labelWeight`: DemiBold for an action
    // and the current item.
    property bool flat: false
    property bool ruleBelow: false
    property bool centered: false
    property bool primary: false
    property int labelWeight: Font.Normal
    // Its Options menu is open (04 §5, anchor look): `selectedFill` while the menu holds the focus, the way a
    // category list shows its selection without focus. The owner (SettingRow) also sets the label's weight.
    property bool anchored: false
    // The focus is on a part of the row that draws it itself (HomePane's Move chip): the row has neither the fill nor the
    // ring of the focus, and the hint bar shows `partHints` when set.
    // Internal (RUY-2077): the owner moves the focus to the part and back, and draws the part's own ring.
    property bool partFocused: false
    property var partHints: null
    readonly property bool ringed: activeFocus && !partFocused
    // It is picked up to be moved (04 §5.7): opaque under its ring. The owner raises it.
    property bool lifted: false
    // What the pane's column says to its rows (RowColumn): see SettingsPane.twoLineRows and rowsHeld.
    readonly property RowColumn paneColumn: parent as RowColumn
    // A step or a toggle does nothing and is not shown: the setting is still being read.
    property bool held: paneColumn?.held ?? false
    // The row may change its form when its name does not fit (04 §5.20).
    readonly property bool mayStack: paneColumn?.twoLine ?? false
    // What a kind draws at its right, whole and with the widest of its values, and its gap to the edge: 0 for a kind
    // that does not take two lines. The details its second line may show, when they change with the value.
    property real tailWanted: 0
    property var otherDetails: []
    readonly property real detailWanted: otherDetails.reduce((widest, text) => Math.max(widest, detailFont.advanceWidth(text)),
                                                            detailFont.height > 0 ? detailFont.advanceWidth(detailShown) : 0)
    // It took the two lines by itself: the label over the whole width, what stands at the right under it.
    readonly property bool wraps: mayStack && tailWanted > 0
                                  && labelLeft + Math.max(labelWanted, detailWanted) + Theme.spaceS * u + tailWanted > width
    // The detail then stands left of what is at the right. Where it is not whole there it stands under the label and the
    // row is higher for it (RUY-2542); only a pane too low for that row leaves it out (the accessible name keeps it).
    readonly property real detailRoom: width - labelLeft - tailWanted - Theme.spaceS * u
    readonly property bool detailBesideTail: detailWanted <= detailRoom
    // The label's part of a row whose detail stands under the label: the two lines and their air.
    readonly property real labelAndDetail: labelText.height + detailFont.height + 3 * Theme.spaceXxs * u
    readonly property bool detailUnderLabel: wraps && hasDetail && !detailBesideTail
                                             && nameLine + labelAndDetail <= (paneColumn?.room ?? 0)
    readonly property real labelPart: detailUnderLabel ? labelAndDetail : nameLine
    // Where the label's and the detail's lines are, for what a kind lays beside them.
    readonly property real labelCenter: labelText.y + labelText.height / 2
    readonly property real detailCenter: detailText.y + detailText.height / 2

    // A row with two lines (HomePane at a large UI size): what the subtype draws at the right stands in the bottom
    // `trailingLine` px, and the label, with its detail, has the rest over the whole width. 0: one line. Internal (RUY-2077):
    // the `height` is for both, and only a ToggleRow and a ChoiceRow know how.
    property real trailingLine: wraps ? nameLine : 0
    readonly property real nameLine: 56 * u         // token-ok: the label's line above it, component-local, 04 §5.7
    readonly property real trailingCenter: trailingLine > 0 ? height - trailingLine / 2 : height / 2
    // The label's colour (onPrimary on a primary action).
    property color labelColor: Theme.text

    // What the hint bar shows while this row has the focus (SettingsPane, 04 §5): a list of
    // { button, text }. `hintKind` picks the default; a row names its own verb with `hints:`.
    property string hintKind: "item"
    // The row has an Options menu that Start opens beside its own verb on A (02 §1.7): the hint says so.
    property bool optionsHint: false
    // The hint bar names Options while this row has the focus: on Start, or on A where A opens the menu (a dimmed row's A
    // is not named, ControlState.resolveHints). The options mark follows it.
    readonly property bool optionsOffered: optionsHint || (hintKind === "options" && !dimmed)
    // The verb on A of an item row ("Connect" for a network) when it is not "Select"; the Options hint is still added.
    property string acceptVerb: ""
    property var hints: {
        const back = { action: "back", text: qsTr("Back") }
        const options = { action: "options", text: qsTr("Options") }
        if (partHints)
            return partHints
        switch (hintKind) {
        case "info":
            return [back]
        case "options":                    // A opens the menu: it is the row's verb (a device with several actions)
            return [{ action: "accept", text: options.text }, back]
        case "page":
            return [{ action: "accept", text: qsTr("Open") }, ...(optionsHint ? [options] : []), back]
        case "toggle":
            return [{ action: "accept", text: qsTr("Toggle") }, back]
        case "choice":
            return [{ actions: ["left", "right"], text: qsTr("Change") }, { action: "accept", text: qsTr("Next") }, back]
        case "slider":
            return [{ actions: ["left", "right"], text: qsTr("Adjust") }, back]
        default:
            return [{ action: "accept", text: acceptVerb !== "" ? acceptVerb : qsTr("Select") }, ...(optionsHint ? [options] : []), back]
        }
    }

    // The pane navigates over children that set this.
    readonly property bool focusable: true

    width: parent ? parent.width : 900 * u
    height: trailingLine > 0 ? trailingLine + labelPart
          : Math.max(Theme.rowHeight * u, labelWraps ? labelText.implicitHeight + 2 * Theme.spaceXs * u : 0,
                     detailWraps && hasDetail ? labelText.height + detailText.height + (Theme.spaceXxs + 2 * Theme.spaceXs) * u : 0)
    // No activeFocusOnTab (T-190): the window's tab chain would move focus without the pane scrolling;
    // SettingsPane handles Tab / Shift+Tab itself, like Down / Up.
    Behavior on opacity { NumberAnimation { duration: Theme.focusMs } }   // the pane's peek-row cue (T-185); instant under reduced motion

    // What a screen reader says after the label: the subtype sets it (a value, "on"/"off").
    property string accessibleValue
    Accessible.role: Accessible.Button
    Accessible.name: (accessibleValue.length > 0 ? label + labelTail + ", " + accessibleValue : label + labelTail)
                     + (detail !== "" ? ", " + detail : "")
    Accessible.focusable: true

    Rectangle {
        id: background
        objectName: "rowFill"
        anchors.fill: parent
        radius: control.cornerRadius
        // A row lies straight on L0, which is blurred on pages (04 §3.6); with no blur (the Performance
        // tier) translucent glass would show the sharp blobs or picture through, so it is opaque (T-434).
        // A flat row (a fact, a message) has no fill at rest: the clear colour is focusFill's own, at alpha 0,
        // so the focus fade does not pass through black. A primary action keeps its fill when focused.
        color: control.primary ? Theme.primaryFill
               : control.lifted ? Theme.glassOpaque
               : control.anchored ? Theme.selectedFill
               : control.ringed ? Theme.focusFill
               : control.flat ? Qt.alpha(Theme.focusFill, 0)
               : (Theme.blurMax > 0 ? Theme.glass : Theme.glassOpaque)
        border.width: control.ringed && !control.primary ? Theme.focusRingWidth * control.u : 0     // unfocused: the lit rim below
        border.color: Theme.focusRing
        Behavior on color { ColorAnimation { duration: Theme.focusMs } }
    }
    GlassLayers {
        objectName: "rowLayers"
        anchors.fill: parent
        u: control.u
        radius: control.cornerRadius
        visible: !control.primary && (!control.flat || control.ringed)
        grain: false                // a row is not blurred
        rim: !control.ringed   // the focus ring replaces the rim
    }

    // The focus ring of a primary action: outside the pill, a dark gap between (as PrimaryButton).
    Rectangle {
        objectName: "rowRingOutside"
        visible: control.primary && control.ringed
        anchors.fill: parent
        anchors.margins: -Theme.focusRingOffset * control.u
        radius: height / 2
        color: "transparent"
        border.width: Theme.focusRingWidth * control.u
        border.color: Theme.focusRing
    }

    // Between two facts (the pane sets ruleBelow): a hairline along the bottom edge.
    Rectangle {
        objectName: "rowRule"
        visible: control.ruleBelow && control.flat && !control.ringed
        anchors { left: parent.left; leftMargin: Theme.spaceL * control.u; right: parent.right; rightMargin: Theme.spaceL * control.u; bottom: parent.bottom }
        height: Theme.hairlineAt(control.u)
        color: Theme.glassBorder
    }

    PersonDisc {
        objectName: "rowPerson"
        visible: control.hasPerson
        anchors { left: parent.left; leftMargin: Theme.spaceM * control.u; verticalCenter: parent.verticalCenter }
        width: control.hasPerson ? Theme.statusAvatarSize * control.u : 0
        name: control.personName
        fill: control.personColor
        picture: control.hasPerson ? control.personPicture : ""
    }

    Image {
        id: iconPicture
        objectName: "rowPicture"
        visible: control.hasPicture
        anchors { left: parent.left; leftMargin: Theme.spaceL * control.u; verticalCenter: parent.verticalCenter }
        width: Theme.iconM * control.u
        height: width
        source: control.iconSource
        sourceSize: Qt.size(width * 2, height * 2)
        fillMode: Image.PreserveAspectFit
        asynchronous: true
        opacity: control.dimmed ? Theme.disabledOpacity : 1
    }

    Icon {
        objectName: "rowIcon"
        visible: control.hasIcon && !control.hasPicture
        anchors {
            left: control.centered ? undefined : parent.left
            leftMargin: Theme.spaceL * control.u
            right: control.centered ? labelText.left : undefined
            rightMargin: Theme.spaceS * control.u
            verticalCenter: parent.verticalCenter
        }
        u: control.u
        name: control.hasIcon ? control.shownIconName : ""
        color: Qt.alpha(Theme.text, control.dimmed ? Theme.disabledOpacity : 1)
    }

    ButtonGlyph {
        objectName: "rowGlyph"
        visible: control.hasGlyph
        anchors { left: parent.left; leftMargin: Theme.spaceL * control.u; verticalCenter: parent.verticalCenter }
        u: control.u
        position: control.glyphPosition
        family: control.glyphFamily
        opacity: control.dimmed ? Theme.disabledOpacity : 1
        Accessible.ignored: true
    }

    // Room for the label and the detail between their left edge and the trailing content.
    readonly property real textWidth: control.centered ? Math.max(0, width - 2 * (Theme.spaceL + (hasIcon ? Theme.iconM + Theme.spaceS : 0)) * u)
                                                       : Math.max(0, width - labelLeft - trailingWidth - Theme.spaceL * u)

    // Not a TailText: its `implicitWidth` is the elided width, but `labelWanted` (SettingRow's room for the value,
    // RUY-609) needs the label's whole width. The same cut at the end of the name, tail kept (TailText's rule).
    TextMetrics {
        id: labelMetrics
        font: labelText.font
        elide: Text.ElideRight
        elideWidth: Math.max(0, control.textWidth - tailMetrics.advanceWidth)
        text: control.label
    }
    TextMetrics {
        id: wholeMetrics
        font: labelText.font
        text: control.label
    }
    TextMetrics {
        id: tailMetrics
        font: labelText.font
        text: control.labelTail
    }

    // Its own font, not the Text's: reading that one's loops over its width.
    FontMetrics {
        id: detailFont
        font.pixelSize: Theme.typeCaption * control.u
    }

    Text {
        id: labelText
        objectName: "label"
        visible: control.labelVisible
        anchors {
            left: control.centered ? undefined : parent.left
            horizontalCenter: control.centered ? parent.horizontalCenter : undefined
            leftMargin: control.labelLeft
            verticalCenter: parent.verticalCenter
            // With a detail the pair is centred: the label moves up by half the detail and its gap.
            verticalCenterOffset: -control.trailingLine / 2
                                  - (control.hasDetail && (!control.wraps || control.detailUnderLabel)
                                     ? (detailText.height + Theme.spaceXxs * control.u) / 2 : 0)
        }
        // A label that is wider than the row leaves elides (RUY-609); otherwise it stays whole.
        width: Math.min(implicitWidth, control.textWidth)
        elide: control.labelElide
        wrapMode: control.labelWraps ? Text.Wrap : Text.NoWrap
        maximumLineCount: control.labelWraps ? 3 : 1
        horizontalAlignment: control.labelWraps ? Text.AlignHCenter : undefined
        textFormat: Text.PlainText      // a label can be a device's own name (Bluetooth, UPower): never markup
        text: control.labelTail === "" ? control.label : labelMetrics.elidedText + control.labelTail
        color: Qt.alpha(control.labelColor, control.dimmed ? Theme.disabledOpacity : 1)
        font.pixelSize: Theme.typeBody * control.u
        font.weight: control.labelWeight
    }

    Text {
        id: detailText
        objectName: "detail"
        readonly property bool besideTail: control.wraps && !control.detailUnderLabel
        visible: control.hasDetail && control.labelVisible && (!control.wraps || control.detailBesideTail || control.detailUnderLabel)
        anchors {
            left: control.centered ? undefined : labelText.left
            horizontalCenter: control.centered ? parent.horizontalCenter : undefined
        }
        y: besideTail ? control.trailingCenter - height / 2 : labelText.y + labelText.height + Theme.spaceXxs * control.u
        // The room it may use, never its own implicit width (that loops while the sliders of a pane settle their form).
        width: besideTail ? Math.max(0, control.detailRoom) : control.textWidth
        horizontalAlignment: control.centered ? Text.AlignHCenter : undefined
        elide: Text.ElideRight
        textFormat: Text.PlainText      // a device's battery and connection: plain words
        wrapMode: control.detailWraps ? Text.Wrap : Text.NoWrap
        maximumLineCount: control.detailWraps ? 2 : 1
        text: control.detailShown
        color: Qt.alpha(control.detailColor, control.dimmed && !control.detailExplains ? Theme.disabledOpacity : 1)
        font.pixelSize: Theme.typeCaption * control.u
    }
}
