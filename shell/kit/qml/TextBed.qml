import QtQuick
import RuyaKit

// The text bed (04 §5 "Text bed", §5.16 "Shade on the artwork", RUY-2151, RUY-2218): the shade under words that stand on a
// picture. `background`, whole under the words and clear a little past their right end and above their top line, so the rest
// of the picture keeps its colours. Under PageArtwork's header and Home's hero. It lies in the item that the picture fills
// and places itself there:
//
//   TextBed {
//       u: page.u
//       textRight: title.x + title.contentWidth
//       textTop: title.y
//   }
//
// The numbers are `ThemeMath.pageArt`'s, the sum is `ThemeMath.textBedAt`, which the contrast gate measures. One still quad:
// no layer, no blur, no texture. Without a shader (the software renderer, a build without ShaderTools) a gradient that is
// whole over its full height stands in: more shade than drawn, never less.
Item {
    id: bed

    property real u: 1
    // The words' right end and top line, in the parent's coordinates. No right end: no words, no bed.
    property real textRight: 0
    property real textTop: 0

    readonly property var sums: ThemeMath.pageArt
    readonly property color solid: Qt.alpha(Theme.background, sums.shadeAlpha)
    readonly property color clear: Qt.alpha(Theme.background, 0)
    // Where it is whole: up to here across and from here down, as shares of its own size.
    readonly property real solidX: textRight / Math.max(1, width)
    readonly property real solidY: Math.min(1, (sums.bedClear - sums.bedSolid) * u / Math.max(1, height))
    readonly property bool shaded: GraphicsInfo.api !== GraphicsInfo.Software && shader.status !== ShaderEffect.Error

    // Over a text that ends far right the bed stands higher, as there is no scrim to help it.
    readonly property real lift: ThemeMath.textBedLift(textRight / Math.max(1, parent?.width ?? 0)) * u

    visible: textRight > 0
    y: textTop - (sums.bedClear - sums.bedText) * u - lift
    width: textRight + sums.bedReach * (parent?.width ?? 0)
    height: Math.max(0, (parent?.height ?? 0) - y)

    ShaderEffect {
        id: shader
        objectName: bed.objectName + "Shader"
        anchors.fill: parent
        visible: bed.shaded
        // Names are the uniforms of textbed.frag.
        property real solidX: bed.solidX
        property real solidY: bed.solidY
        property color color: bed.solid
        fragmentShader: "shaders/textbed.frag.qsb"
    }
    Rectangle {
        objectName: bed.objectName + "Plain"
        anchors.fill: parent
        visible: !bed.shaded
        gradient: Gradient {
            orientation: Gradient.Horizontal
            GradientStop { position: 0.0; color: bed.solid }
            GradientStop { position: Math.min(1, bed.solidX); color: bed.solid }
            GradientStop { position: 1.0; color: bed.clear }
        }
    }
}
