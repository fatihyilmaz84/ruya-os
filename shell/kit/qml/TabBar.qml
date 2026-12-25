pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Effects
import RuyaKit

// Tab bar (04 §5 "Tab bar", RUY-1405): a glass pill of tab pills, the console's section nav and an app's tabs (the ROM
// Manager's Systems, Import, Settings). Moved out of the shell's SectionNav, which is this bar plus the notification bell.
//
//   keys          the tabs, in order (ids, never shown)
//   labels        one per key: the pill's word, and its accessible name (an icon pill shows no word)
//   icons         one per key, optional: a glyph name draws an icon pill (`Icon`), "" a word pill
//   filledKeys    the keys whose glyph is filled even when their tab is not the selected one
//   badgeKeys     the keys with a dot (`BadgeDot`): something is going on in that tab. The selected tab never shows it, its
//                 content says it; `badgeLabels`, one per key, is the tab's accessible name while it has the dot
//   currentIndex  the pill that has (or last had) the focus; `currentKey` is its key
//   selectedKey   the tab on screen, filled `primaryFill`/`onPrimary` DemiBold; by default the current one, so Left/Right
//                 change the tab (an owner that opens a tab on Accept, like the section nav, binds its own)
//   focused       draws the focus (the ring, the gliding highlight); by default the bar's own active focus, an owner that
//                 keeps the focus itself and forwards the keys (SectionNav) binds its own
//   restColor     the words and glyphs of the pills at rest (neither selected nor focused); `restEffect` is the
//                 `layer.effect` such a pill gets while `restEffectShown` (the shell's glyph halo over busy art)
//   canAccept     false: there is nothing under the current tab to go to, so Accept is taken and does nothing, without a sound
//   onPanel       the bar lies on an opaque panel (the Hub): its ground is a plain fill, no blur and no shadow, because
//                 glass is not stacked on glass (04 §3.6)
//
//   maximumWidth  the room the bar may take (by default as much as it needs). In a short one the word pills' side padding
//                 gives way first (`spaceL`, `spaceM`, `spaceS`), then the row is cut to it and scrolls (04 §5.5 "Room in
//                 the top bar"): the focused pill, or the selected one without the focus, stays whole. `compactWidth` is the
//                 width that shows every tab at the smallest padding
//
// The bar is one focus item: the pills never take focus. Left/Right move between the pills and do not wrap: at an end the
// key is left unaccepted for the owner (the section nav moves to its bell). Accept emits `activated(key)`, Down
// `downRequested()`, LB/RB `stepRequested(+1/-1)`, Back `backRequested()`; Up is the owner's. Accept and Back act once per press.
// One `FocusGlide` glides
// under the pills to the focused one (04 §3.8; a bar of one pill has nothing to glide between, so that pill shows its
// own focus fill). The selected pill is white, so its ring sits outside it at `focusRingOffset`; another focused pill
// carries the ring on its edge. The glass blurs a crop of `blurSource` at (`blurX`, `blurY`); without one (or on the
// Performance tier) it is `glassOpaque` (`GlassPill`).
FocusScope {
    id: bar

    property real u: 1
    property var keys: []
    property var labels: []
    property var icons: []
    property var filledKeys: []
    property var badgeKeys: []
    property var badgeLabels: []
    property int currentIndex: 0
    readonly property string currentKey: keys[currentIndex] ?? ""
    property string selectedKey: currentKey
    property bool focused: activeFocus
    property color restColor: Theme.text
    property Component restEffect: null
    property bool restEffectShown: false
    property bool canAccept: true
    property bool onPanel: false
    property Item blurSource
    property real blurX: 0               // position of this item in `blurSource` coordinates
    property real blurY: 0

    property real maximumWidth: Infinity

    // The glass's object name, and what shows of the row of pills, for an owner that names or measures them.
    property string glassName: "tabBarGlass"
    readonly property Item pillRow: overflows ? viewport : pills

    // The bar's width at a side padding of the pills, every word at its widest (the selected weight), so that a step from
    // tab to tab never changes the padding.
    function widthAt(padding) {
        return widthOf(pill => pill.widthFor(pill.widestWord, padding))
    }
    // The bar's width with each pill as wide as `pillWidth(pill)`. Summed here: the Row's own width is a frame late.
    function widthOf(pillWidth) {
        let sum = 2 * Theme.spaceXs * u + Math.max(0, repeater.count - 1) * Theme.spaceXxs * u
        for (let i = 0; i < repeater.count; ++i) {
            const pill = repeater.itemAt(i)
            if (pill)
                sum += pillWidth(pill)
        }
        return sum
    }
    readonly property real compactWidth: widthAt(Theme.spaceS)
    readonly property real pillPadding: [Theme.spaceL, Theme.spaceM].find(p => widthAt(p) <= maximumWidth) ?? Theme.spaceS
    readonly property real contentWidth: widthOf(pill => pill.width)
    readonly property bool overflows: contentWidth > maximumWidth + 0.5
    // How far the row is scrolled: the pill to keep in view stands in the middle, as far as the row's ends allow.
    readonly property Item keptPill: pillOf(focused ? currentKey : selectedKey) ?? pillOf(currentKey)
    readonly property real maxOffset: overflows ? contentWidth - width : 0
    readonly property real offset: keptPill ? Math.max(0, Math.min(maxOffset, pills.x + keptPill.x + keptPill.width / 2 - width / 2)) : 0

    signal activated(string key)
    signal downRequested()
    signal stepRequested(int direction)
    signal backRequested()

    // The pill of a key, or null while it is not built.
    function pillOf(key) {
        const i = keys.indexOf(key)
        return i >= 0 && repeater.count === keys.length ? repeater.itemAt(i) : null
    }

    function hasDot(key) {
        return key !== selectedKey && badgeKeys.indexOf(key) >= 0
    }
    // What a screen reader says for a tab.
    function nameOf(key) {
        const i = keys.indexOf(key)
        return (hasDot(key) ? badgeLabels[i] : "") || (labels[i] ?? "")
    }

    implicitWidth: Math.min(contentWidth, maximumWidth)
    implicitHeight: Theme.buttonHeight * u + 2 * Theme.spaceXs * u
    width: implicitWidth
    height: implicitHeight

    Accessible.role: Accessible.PageTabList
    // The bar holds focus, not its pills: the name follows the current pill.
    Accessible.name: nameOf(currentKey)

    Loader {
        id: ground
        anchors.fill: parent
        sourceComponent: bar.onPanel ? panelGround : glassGround
    }
    Component {
        id: glassGround
        GlassPill {
            objectName: bar.glassName
            u: bar.u
            source: bar.blurSource
            sourceX: bar.blurX
            sourceY: bar.blurY
        }
    }
    Component {
        id: panelGround
        Rectangle {
            objectName: "tabBarPanelGround"
            radius: height / 2
            color: Theme.glass
            border.width: 1
            border.color: Theme.glassBorder
        }
    }

    // What shows of the row: all of it, or a window on it with soft edges where there is more (a GPU effect: the software
    // renderer cuts it hard).
    Item {
        id: viewport
        objectName: "navViewport"
        anchors.fill: parent
        clip: bar.overflows
        layer.enabled: bar.overflows && GraphicsInfo.api !== GraphicsInfo.Software
        layer.effect: MultiEffect {
            maskEnabled: true
            maskSource: fadeMask
            maskThresholdMin: fadeMask.threshold
            maskSpreadAtMin: fadeMask.spread
        }

        Item {
            id: strip
            width: bar.contentWidth
            height: parent.height
            x: -bar.offset
            Behavior on x {
                enabled: bar.overflows
                NumberAnimation { duration: Theme.glideMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeGlide }
            }

            // One highlight glides to the focused pill (04 §3.8, T-205). It is a picture under the pills:
            // focus, keys and names stay on the bar and the pills, and each pill keeps its own ring. When
            // the highlight is not drawn (the bar has no focus) a pill shows its own focus fill.
            FocusGlide {
                id: glide
                objectName: "navGlide"
                u: bar.u
                target: bar.pillOf(bar.currentKey)
                shown: bar.focused && bar.keys.length > 1
            }

            // The pills' fills and rings, each under its pill of `pills` (which owns the geometry), so the effect of the words
            // and glyphs at rest (on each pill's own layer) never draws around a pill.
            Repeater {
                model: bar.keys

                delegate: Item {
                    id: under

                    required property string modelData
                    readonly property Item pill: bar.pillOf(modelData)
                    readonly property bool isSelected: modelData === bar.selectedKey
                    readonly property bool focused: bar.focused && modelData === bar.currentKey

                    readonly property var at: ItemOffset.of(pill, strip)
                    x: at ? at.x : 0
                    y: at ? at.y : 0
                    width: pill ? pill.width : 0
                    height: pill ? pill.height : 0

                    Rectangle {
                        objectName: "navPillFill_" + under.modelData
                        anchors.fill: parent
                        radius: height / 2
                        color: under.isSelected ? Theme.primaryFill : (under.focused && !glide.active ? Theme.focusFill : "transparent")
                        border.width: under.focused && !under.isSelected ? Theme.focusRingWidth * bar.u : 0
                        border.color: Theme.focusRing
                    }
                    // The selected pill is white, so its ring sits outside with a gap (PrimaryButton).
                    Rectangle {
                        objectName: "navPillRing_" + under.modelData
                        anchors.fill: parent
                        anchors.margins: -Theme.focusRingOffset * bar.u
                        radius: height / 2
                        color: "transparent"
                        border.width: Theme.focusRingWidth * bar.u
                        border.color: Theme.focusRing
                        visible: under.focused && under.isSelected
                    }
                }
            }

            // The words and glyphs, each pill its own layer for the effect at rest.
            Row {
                id: pills
                objectName: "navPills"
                x: Theme.spaceXs * bar.u
                anchors.verticalCenter: parent.verticalCenter
                spacing: Theme.spaceXxs * bar.u

                Repeater {
                    id: repeater
                    model: bar.keys

                    delegate: Item {
                        id: pill

                        required property int index
                        required property string modelData
                        readonly property bool isSelected: modelData === bar.selectedKey
                        readonly property bool focused: bar.focused && modelData === bar.currentKey
                        readonly property string icon: bar.icons[index] ?? ""
                        readonly property bool atRest: !isSelected && !focused
                        // At rest the owner's colour; on its own surface (selected or focused) that surface's text colour.
                        readonly property color ink: isSelected ? Theme.onPrimary : focused ? Theme.text : bar.restColor
                        layer.enabled: atRest && bar.restEffectShown && bar.restEffect !== null
                        layer.effect: bar.restEffect

                        objectName: "navPill_" + modelData
                        width: widthFor(text.implicitWidth, bar.pillPadding)
                        height: Theme.buttonHeight * bar.u

                        Accessible.role: Accessible.PageTab
                        Accessible.name: bar.nameOf(modelData)
                        Accessible.selected: isSelected

                        readonly property real widestWord: Math.max(selectedWord.advanceWidth, text.implicitWidth)
                        function widthFor(word, padding) {
                            return Math.max(height, word + 2 * padding * bar.u)
                        }
                        TextMetrics {
                            id: selectedWord
                            text: text.text
                            font.family: text.font.family
                            font.pixelSize: text.font.pixelSize
                            font.weight: Theme.weightDemiBold
                        }

                        Text {
                            id: text
                            objectName: "navLabel_" + pill.modelData
                            anchors.centerIn: parent
                            text: pill.icon !== "" ? "" : (bar.labels[pill.index] ?? "")
                            color: pill.ink
                            font.pixelSize: Theme.typeBody * bar.u
                            font.weight: pill.isSelected ? Theme.weightDemiBold : Theme.weightRegular
                        }
                        // An icon pill: filled while its tab is selected (or its key is in `filledKeys`); its label is its
                        // accessible name.
                        Icon {
                            objectName: "navIcon_" + pill.modelData
                            anchors.centerIn: parent
                            visible: pill.icon !== ""
                            name: pill.icon
                            u: bar.u
                            filled: pill.isSelected || bar.filledKeys.indexOf(pill.modelData) >= 0
                            color: pill.ink
                        }
                        BadgeDot {
                            objectName: "navDot_" + pill.modelData
                            visible: bar.hasDot(pill.modelData)
                            u: bar.u
                        }
                    }
                }
            }
        }
    }

    FadeMask {
        id: fadeMask
        objectName: "navFadeMask"
        width: viewport.width
        height: viewport.height
        orientation: Qt.Horizontal
        readonly property real length: width > 0 ? Theme.spaceL * bar.u / width : 0
        before: bar.offset > 0.5 ? length : 0
        after: bar.offset < bar.maxOffset - 0.5 ? length : 0
    }

    onCurrentIndexChanged: if (focused) Sfx.navigate()

    Keys.onPressed: event => {
        // Left/Right are visual: under a mirrored layout Left is the next pill.
        const step = bar.LayoutMirroring.enabled ? -1 : 1
        if (event.key === Qt.Key_Left || event.key === Qt.Key_Right) {
            const next = currentIndex + (event.key === Qt.Key_Right ? step : -step)
            if (next >= 0 && next < keys.length) {
                currentIndex = next
                event.accepted = true
            }                                  // at an end: the owner's (no wrap)
        } else if (event.key === Qt.Key_Down) {
            bar.downRequested()
            event.accepted = true
        } else if (event.key === Qt.Key_PageDown || event.key === Qt.Key_PageUp) {
            bar.stepRequested(event.key === Qt.Key_PageDown ? 1 : -1)
            event.accepted = true
        } else if (BackKey.isBackOrBackspace(event.key)) {
            ControlState.once(event, () => bar.backRequested())
        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            ControlState.once(event, () => {
                if (!canAccept)
                    return
                Sfx.select()
                bar.activated(currentKey)
            })
        }
    }
}
