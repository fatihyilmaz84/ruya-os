import QtQuick
import RuyaKit

// The hint shade (04 §3, "Hint shade"; owner, lead-27; a kit component since RUY-1568): a soft gradient behind
// the hint bar instead of a hard edge where a screen's content is clipped above it. Full width along its
// parent's bottom; it starts `spaceXxl` above the content's bottom edge (the bottom margin + glyphSize +
// spaceM), clear, through `hintShadeMid` to the opaque `background` at the top of `hintBar`, and stays
// opaque below, so content scrolled under it has faded out completely before the hints. The host places it
// beside its HintBar (both children of one item, so their y share coordinates), under the bar and above its
// pages and modals (the shell: z 29.5 under the bar's 30), and it shows while the bar has hints.
Rectangle {
    id: shade

    // The HintBar it lies under; its top is where the shade turns opaque.
    property HintBar hintBar: null
    property real u: 1
    // The bottom margin under the hint bar (the safe area's share of the height).
    property real marginY: 0

    // Where the hint bar's top lies in the shade (0..1): opaque from there down.
    readonly property real solidAt: hintBar && height > 0 ? Math.max(0, Math.min(1, (hintBar.y - y) / height)) : 1

    anchors.left: parent.left
    anchors.right: parent.right
    anchors.bottom: parent.bottom
    height: marginY + (Theme.glyphSize + Theme.spaceM + Theme.spaceXxl) * u
    visible: hintBar !== null && hintBar.hints.length > 0
    gradient: Gradient {
        GradientStop { position: 0.0; color: Theme.heroScrimClear }
        GradientStop { position: shade.solidAt * 0.5; color: Theme.hintShadeMid }
        GradientStop { position: shade.solidAt; color: Theme.background }
        GradientStop { position: 1.0; color: Theme.background }
    }
}
