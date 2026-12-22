import QtQuick
import RuyaKit

// The soft edges of a view that scrolls: the mask of a MultiEffect on the view's layer. `before` and `after` are the
// parts of the length (0..1) that fade out at the start and at the end; 0 keeps that edge whole. Not drawn itself.
//
//   layer.effect: MultiEffect { maskEnabled: true; maskSource: mask; maskThresholdMin: mask.threshold; maskSpreadAtMin: mask.spread }
Rectangle {
    id: mask

    property real before: 0
    property real after: 0
    property int orientation: Qt.Vertical

    // MultiEffect's default (threshold 0, spread 0) turns any alpha above 0 into a full step, so nothing would fade.
    // Threshold 0.5 with spread 1 maps the mask's whole alpha 0..1 through a smoothstep (as SmoothMask does); threshold 0
    // would make everything from alpha 0.5 up fully opaque, a fade of half the length.
    readonly property real threshold: 0.5
    readonly property real spread: 1.0

    visible: false
    layer.enabled: true
    layer.smooth: true
    gradient: Gradient {
        orientation: mask.orientation === Qt.Horizontal ? Gradient.Horizontal : Gradient.Vertical
        GradientStop { position: 0.0; color: mask.before > 0 ? "transparent" : "white" }   // token-ok: a mask, only its alpha counts
        GradientStop { position: mask.before; color: "white" }   // token-ok: a mask, only its alpha counts
        GradientStop { position: 1.0 - mask.after; color: "white" }   // token-ok: a mask, only its alpha counts
        GradientStop { position: 1.0; color: mask.after > 0 ? "transparent" : "white" }   // token-ok: a mask, only its alpha counts
    }
}
