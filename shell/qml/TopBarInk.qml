import QtQuick
import RuyaShell

// The ink of one item of the top bar (RUY-1136, 04 §5.5): the nav and the tray have no shade under them, so each item's
// glyphs and text take light ink (`Theme.inkLight`) or dark ink (`Theme.inkDark`) from the light behind that item:
// `band`, the picture behind the bar under the item's own glyph box (`under`, measured by `light`, Shell's barLight:
// ArtPalette.bandOf), held against the light seen through the nav's glass when `onGlass`
// (ThemeMath.bandThroughGlass; without blur the glass is `glassOpaque`, a known ground). ThemeMath.trayInk decides,
// its hysteresis fed by the ink this item chose last. While the band is not known, or the theme's own ground lies there
// (the Backdrop of a page), it is the theme's `text`. Busy art under the item (neither ink reads at 4.5:1) turns its
// glyph halo on: `haloColor`, the other ink at `trayHaloAlpha`, drawn by the item's own text layer (GlyphHalo, hugging
// each glyph, never a box). The ink cross-fades over `tintMs` (the hero's own cross-fade), at once under reduced
// motion. Not drawn itself.
Item {
    id: ink

    // What lies behind the bar (Shell's barLight: `frame`, the item the art fills, and `bandAt(from, to, top, bottom)`).
    property TopBarLight light: null
    // The item (or group of items) whose ink this is: its box in `light.frame` picks the art behind it.
    property Item under: null
    // How high its glyphs are, in the middle of `under` (a pill is higher than its word); 0: as high as `under`.
    property real glyphHeight: 0
    // The item lies on the nav's glass pill: the light as seen through `glassStrong`.
    property bool onGlass: false
    // The item shows its warning ink now (a low battery's number): the warning pair must read at 3:1 too, else the
    // halo goes on (ThemeMath.trayInk's `warning`).
    property bool warning: false
    // The item stands over the open Hub's scrim, not over the bar's picture (RUY-2033): the theme's `text` and `warningText`, no
    // halo, at once. The ink of the picture is still followed, so it is right the moment the Hub has gone.
    property bool overScrim: false

    // The item's glyph box as fractions of the frame ({ from, to, top, bottom }), or null. Summing the place of every item up
    // to the frame makes the binding follow each of them (a Row moving its children, the tray growing to the left).
    readonly property var span: {
        if (!light || !under || !light.frame || light.frame.width <= 0 || light.frame.height <= 0)
            return null
        const at = ItemOffset.of(under, light.frame)
        if (!at)
            return null              // not under the frame (yet)
        const high = glyphHeight > 0 ? glyphHeight : under.height
        const middle = at.y + under.height / 2
        return { from: at.x / light.frame.width, to: (at.x + under.width) / light.frame.width,
                 top: (middle - high / 2) / light.frame.height, bottom: (middle + high / 2) / light.frame.height }
    }
    // The light behind the item ({ high, low } relative luminances), or null for the theme's own `text`.
    readonly property var band: {
        if (!span)
            return null
        const b = light.bandAt(span.from, span.to, span.top, span.bottom)
        if (!b || !onGlass)
            return b
        return Theme.blurMax > 0 ? ThemeMath.bandThroughGlass(b, Theme.glassStrong) : null
    }
    // ThemeMath.trayInk's answer for the band ({ ink, busy, light, dark }), or null with no band. Set when the band
    // changes, from the ink chosen last (the hysteresis), so it is state, not a binding on itself.
    property var pick: null
    function update() {
        pick = band ? ThemeMath.trayInk(band, pick ? pick.ink : "", Theme, warning) : null
    }
    onBandChanged: update()
    onWarningChanged: update()
    Component.onCompleted: update()

    // The ink the text heads for, and its warning pair (a low battery's number).
    readonly property color target: !pick ? Theme.text : pick.ink === "light" ? Theme.inkLight : Theme.inkDark
    readonly property color warningTarget: !pick ? Theme.warningText : pick.ink === "light" ? Theme.inkLightWarning : Theme.inkDarkWarning
    // The ink on the picture right now (moving towards `target`), and the one to draw.
    property color moving: target
    property color movingWarning: warningTarget
    readonly property color color: overScrim ? Theme.text : moving
    readonly property color warningColor: overScrim ? Theme.warningText : movingWarning
    Behavior on moving { ColorAnimation { duration: Theme.tintMs; easing.type: Easing.InOutQuad } }   // tintMs is 0 under reduced motion: a jump
    Behavior on movingWarning { ColorAnimation { duration: Theme.tintMs; easing.type: Easing.InOutQuad } }

    // The glyph halo: on over busy art under this item only, in the other ink.
    readonly property bool halo: !overScrim && pick !== null && pick.busy
    readonly property color haloColor: Qt.alpha(pick && pick.ink === "dark" ? Theme.inkLight : Theme.inkDark, Theme.trayHaloAlpha)

    visible: false
}
