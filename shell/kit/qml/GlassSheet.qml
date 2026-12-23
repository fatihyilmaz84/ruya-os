pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit

// The glass sheet of a picker modal (04 §3.6, §3.7, T-272): `glassStrong` over a blurred crop of
// the shared L0 layer, rounded by a mask, with the tint of a modal (`GlassLayers.tint`: text stays
// legible over bright art), the sheen, grain and lit rim, and the panel shadow behind. Size it
// like the card it replaces and put the content over it.
//
// Baked, not redrawn (04 §3.8): the crop is a `ShaderEffectSource` that is not live. It is captured
// once when the modal opens (`shown` turns true) and again if the sheet changes size, so the frame
// loop only draws one textured quad. Without blur behind it (the Performance tier, no L0 to sample,
// L0 not drawn because an app is in front (RUY-1766: the ROM door's picker over the app), or the
// software renderer, where `MultiEffect` draws nothing) the fill is `glassOpaque`, never
// translucent glass over sharp art; the tint, sheen and rim stay, the grain and the shadow go.
//
// The L0 item is found on the modal layer (a parent with a `glassSource`, the Shell's `modalLayer`), again at every opening
// (none while L0 shows raw artwork, on which the tint is too thin for text), or set as `source` by a host that has one. The sheet and L0 share a coordinate origin (both fill
// the shell), which is what `mapToItem` uses.
Item {
    id: sheet

    property real u: 1
    property real radius: Theme.radiusL * u
    // The owner's open state: a rising edge captures the backdrop.
    property bool shown: false
    property Item source: null
    property bool sourceFound: false        // `source` is the modal layer's, not the host's

    // The scene graph is on a GPU (the software renderer of the offscreen tests draws no MultiEffect;
    // a test overrides this to check the blurred branch).
    property bool gpu: GraphicsInfo.api !== GraphicsInfo.Software
                       && GraphicsInfo.api !== GraphicsInfo.Null
                       && GraphicsInfo.api !== GraphicsInfo.Unknown
    // Blur is drawn: a tier with blur, a layer to sample and a GPU scene graph.
    readonly property bool blurred: Theme.blurMax > 0 && source !== null && gpu
    // L0 is drawn now (the Shell sets its opacity to 0 while an app is in front, T-376). A capture is
    // only taken while it is drawn; an open sheet captures again when L0 comes back (T-387).
    readonly property bool sourceDrawn: source !== null && source.visible && source.opacity > 0
    // The blurred backdrop is what shows behind the glass: blur, and L0 drawn to capture it. While an app
    // is in front L0 is not drawn, so nothing is captured and the app would show through sharp.
    readonly property bool backdropShown: blurred && sourceDrawn
    // What the fill is now (tests and the screenshots read these).
    readonly property color fillColor: backdropShown ? Theme.glassStrong : Theme.glassOpaque
    readonly property alias layers: glassLayers
    readonly property alias shadow: glassShadow
    // How many times the backdrop was captured (a test checks it is once per opening).
    property int bakeCount: 0
    // The crop and the mask hold a texture only from an opening until the sheet is hidden again
    // (its modal has faded out), so a closed or never opened modal keeps no FBO and L0 is not
    // rendered into a layer for it (T-349). Set on the rising edge of `shown`; cleared once the
    // sheet is closed and no longer visible (the blur stays during the fade-out).
    property bool engaged: false
    readonly property alias backdropCrop: crop

    function release() {
        if (!sheet.shown && !sheet.visible)
            sheet.engaged = false
    }

    // The nearest ancestor that offers an L0 layer (the Shell's modal layer).
    function lookupSource() {
        for (let p = sheet.parent; p; p = p.parent) {
            const layer = p as ModalLayer
            if (layer)
                return layer.glassSource
        }
        return null
    }

    function findSource() {
        if (source && !sourceFound)
            return
        source = lookupSource()
        sourceFound = source !== null
    }

    function bake() {
        if (!sheet.shown || sheet.width <= 0 || sheet.height <= 0)
            return
        if (!sheet.source || !sheet.blurred || !sheet.sourceDrawn)
            return
        const at = sheet.mapToItem(sheet.source, 0, 0)
        crop.sourceRect = Qt.rect(at.x, at.y, sheet.width, sheet.height)
        crop.scheduleUpdate()
        sheet.bakeCount += 1
    }

    onShownChanged: {
        if (shown) {
            findSource()
            engaged = true
            Qt.callLater(bake)                              // after the owner has sized the sheet for this opening
        } else {
            release()
        }
    }
    onVisibleChanged: release()
    onSourceDrawnChanged: if (shown && sourceDrawn) Qt.callLater(bake)
    onWidthChanged: if (shown) Qt.callLater(bake)
    onHeightChanged: if (shown) Qt.callLater(bake)
    Component.onCompleted: findSource()

    GlassShadow {
        id: glassShadow
        objectName: "glassSheetShadow"
        anchors.fill: parent
        u: sheet.u
        radius: sheet.radius
        kind: "panel"
    }

    ShaderEffectSource {
        id: crop
        visible: false
        live: false
        sourceItem: sheet.engaged && sheet.blurred ? sheet.source : null
        textureSize: Qt.size(Math.max(1, sheet.width / 4), Math.max(1, sheet.height / 4))
    }
    Rectangle {
        id: mask
        objectName: "glassSheetMask"
        anchors.fill: parent
        radius: sheet.radius
        visible: false
        layer.enabled: sheet.engaged && sheet.blurred
        layer.smooth: true
    }
    // Made only while the mask's layer is on, and so again on every opening: MultiEffect is handed the
    // new layer, and a closed sheet holds no effect pointing at a mask without a texture ("Texture ... is
    // not assigned a valid texture provider" on every close, RUY-451). A mask whose layer was turned off
    // and on again under the same `maskSource` masked everything away, and every opening after the first
    // showed a flat sheet (T-387, reproduced on a GPU in `shots`).
    Loader {
        anchors.fill: parent
        active: mask.layer.enabled
        sourceComponent: SmoothMask {
            objectName: "glassSheetBlur"
            anchors.fill: parent
            visible: sheet.blurred
            source: crop
            maskSource: mask
            blurEnabled: true
            blur: 1.0
            blurMax: Theme.blurMax
            brightness: -0.08
            saturation: 0.3
        }
    }
    Rectangle {
        objectName: "glassSheetFill"
        anchors.fill: parent
        radius: sheet.radius
        color: sheet.fillColor
    }
    GlassLayers {
        id: glassLayers
        objectName: "glassSheetLayers"
        anchors.fill: parent
        u: sheet.u
        radius: sheet.radius
        tint: true
        grain: sheet.backdropShown
    }
}
