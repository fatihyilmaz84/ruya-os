pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit

// Tab bar (04 §5 "Tab bar", RUY-1405): a glass pill of tab pills, the console's section nav and an app's tabs (the ROM
// Manager's Systems, Import, Settings). Moved out of the shell's SectionNav, which is this bar plus the notification bell.
//
//   keys          the tabs, in order (ids, never shown)
//   labels        one per key: the pill's word, and its accessible name (an icon pill shows no word)
//   icons         one per key, optional: a glyph name draws an icon pill (`Icon`), "" a word pill
//   filledKeys    the keys whose glyph is filled even when their tab is not the selected one
//   currentIndex  the pill that has (or last had) the focus; `currentKey` is its key
//   selectedKey   the tab on screen, filled `primaryFill`/`onPrimary` DemiBold; by default the current one, so Left/Right
//                 change the tab (an owner that opens a tab on Accept, like the section nav, binds its own)
//   focused       draws the focus (the ring, the gliding highlight); by default the bar's own active focus, an owner that
//                 keeps the focus itself and forwards the keys (SectionNav) binds its own
//   restColor     the words and glyphs of the pills at rest (neither selected nor focused); `restEffect` is the
//                 `layer.effect` such a pill gets while `restEffectShown` (the shell's glyph halo over busy art)
//
// The bar is one focus item: the pills never take focus. Left/Right move between the pills and do not wrap: at an end the
// key is left unaccepted for the owner (the section nav moves to its bell). Accept emits `activated(key)`, Down
// `downRequested()`, LB/RB `stepRequested(+1/-1)`, Back `backRequested()`; Up is the owner's. One `FocusGlide` glides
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
    property int currentIndex: 0
    readonly property string currentKey: keys[currentIndex] ?? ""
    property string selectedKey: currentKey
    property bool focused: activeFocus
    property color restColor: Theme.text
    property Component restEffect: null
    property bool restEffectShown: false
    property Item blurSource
    property real blurX: 0               // position of this item in `blurSource` coordinates
    property real blurY: 0

    // The glass and the row of pills, for an owner that measures or names them.
    readonly property alias glass: glassPill
    readonly property alias pillRow: pills

    signal activated(string key)
    signal downRequested()
    signal stepRequested(int direction)
    signal backRequested()

    // The pill of a key, or null while it is not built.
    function pillOf(key) {
        const i = keys.indexOf(key)
        return i >= 0 && repeater.count === keys.length ? repeater.itemAt(i) : null
    }

    implicitWidth: pills.width + 2 * Theme.spaceXs * u
    implicitHeight: Theme.buttonHeight * u + 2 * Theme.spaceXs * u
    width: implicitWidth
    height: implicitHeight

    Accessible.role: Accessible.PageTabList
    // The bar holds focus, not its pills: the name follows the current pill.
    Accessible.name: labels[currentIndex] ?? ""

    GlassPill {
        id: glassPill
        anchors.fill: parent
        u: bar.u
        source: bar.blurSource
        sourceX: bar.blurX
        sourceY: bar.blurY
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

            readonly property var at: ItemOffset.of(pill, bar)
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
        anchors.centerIn: parent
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
                width: Math.max(height, text.implicitWidth + 2 * Theme.spaceL * bar.u)
                height: Theme.buttonHeight * bar.u

                Accessible.role: Accessible.PageTab
                Accessible.name: bar.labels[index] ?? ""
                Accessible.selected: isSelected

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
            }
        }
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
            bar.backRequested()
            event.accepted = true
        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            Sfx.select()
            bar.activated(currentKey)
            event.accepted = true
        }
    }
}
