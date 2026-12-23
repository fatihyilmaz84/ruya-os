import QtQuick
import QtQuick.Effects
import RuyaKit

// The one way to make the blurred copy of L0 (04 §3.6): a small texture of `sourceItem`, blurred at that small size and drawn
// scaled up over the parent, so the blur's passes never run at the size of the screen (T-434). `Backdrop` makes it from its
// drifting fields, `PageArtwork` from its picture. The owner fades it with `opacity` and makes it only where
// `Theme.blurMax` is above 0.
//
// - Live (the default): the copy follows its source every frame. The owner turns `texture.live` off while it is not seen.
// - `still`: the source is read and blurred once, the first time the copy is drawn (`made`), and the result is kept as one
//   small texture. For another look of the source, make another copy.
MultiEffect {
    id: copy

    property Item sourceItem: null
    property bool still: false
    // The screen's pixels to one of the copy's, a side.
    property real shrink: 4
    property bool made: false
    property alias texture: reduced

    readonly property real fullWidth: parent ? parent.width : 0
    readonly property real fullHeight: parent ? parent.height : 0

    width: Math.max(1, Math.round(fullWidth / shrink))
    height: Math.max(1, Math.round(fullHeight / shrink))
    transform: Scale {
        xScale: copy.fullWidth / copy.width
        yScale: copy.fullHeight / copy.height
    }
    source: reduced
    autoPaddingEnabled: false
    blurEnabled: true
    blur: 1.0
    // blurMax is in the effect's own pixels. At a quarter size a third of the tier's value matched the old full-size blur
    // best in the shots (T-434: a mean difference under one level of 255 over the screen; a quarter was visibly tighter, a
    // half far softer).
    blurMax: Math.round(Theme.blurMax / 3)
    // A still copy keeps the result: later frames, a fade's too, draw one texture and blur nothing.
    layer.enabled: still
    layer.smooth: true

    ShaderEffectSource {
        id: reduced
        visible: false
        sourceItem: copy.sourceItem
        textureSize: Qt.size(copy.width, copy.height)
        live: !copy.still
        onScheduledUpdateCompleted: copy.made = true
    }
}
