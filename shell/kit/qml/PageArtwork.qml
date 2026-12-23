pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit

// The artwork behind a page (04 §5.16, RUY-2151): the picture over the whole item, the shade that keeps the text on it
// readable, and, while a block below the header has the focus, one blurred copy of it under a veil. The page fills its screen
// with it, under everything else, and tells it what it shows; it asks no service and knows no kind of item.
//
//   PageArtwork {
//       anchors.fill: parent
//       u: page.u
//       picture: page.art.hero ?? ""           // a path or a URL, "" for none
//       cover: page.art.cover ?? ""            // used when there is no picture
//       textRight: title.x + title.contentWidth
//       coverBottom: cover.y + cover.height
//       textTop: badges.y                      // the header's highest line
//       blockFocused: page.focusBelowHeader
//       moving: page.sliding
//   }
//
// - With neither picture nor cover it draws nothing, and what lies behind it (the console background) shows.
// - A better picture that comes later fades in once over `tintMs`; one that cannot be loaded leaves the picture that is
//   shown, or else the cover. For another item clear `picture` first (or make another PageArtwork), so its artwork cannot
//   stay when the new one fails.
// - The blurred copy is a still `BlurredCopy`, made once when the picture has settled and nothing moves, and kept under the
//   sharp picture; going to it and back is a cross-fade of what is there already. A new picture gets a new copy after its
//   fade. There is never a second one. The Performance tier has none: the veil is then the plain ground, and an item with
//   only a cover gets a still gradient of its colours.
Item {
    id: artwork

    property real u: 1
    property string picture
    // The picture is a ROM's own screen: sharp, at a whole multiple. Only for such small files: it is decoded at the file's own
    // size, 4 bytes a pixel, whatever the screen (a 256 x 224 one is 0.2 MB, an 8K photo would be 130 MB).
    property bool pixelArt: false
    property string cover
    // The right end of the text, the bottom of the cover and the top of the header's highest line, in this item's coordinates;
    // the shade follows them.
    property real textRight: 1248 * u    // token-ok: component-local, 04 §5.16 (the text column's right end)
    property real coverBottom: 702 * u   // token-ok: component-local, 04 §5.16 (the cover's place at 1080p)
    property real textTop: coverBottom - ThemeMath.pageArt.bedText * u
    property bool blockFocused: false
    // The page moves (its way in or out, a slide): no copy is made meanwhile.
    property bool moving: false

    // Artwork shows or fades in; false: the page has the console background.
    readonly property bool has: pictures.has || coverShown
    // `picture` could not be loaded (never told while it is being set).
    signal failed()
    // Nothing behind this item can be seen, so the owner need not draw it.
    readonly property bool covering: presence === 1 && (pictures.covering || copyOf !== "" || ground.visible
                                                        || (!blurs && depth === 1))    // the opaque veil

    property real dpr: Screen.devicePixelRatio      // overridable, for tests

    readonly property bool blurs: Theme.blurMax > 0

    // How far the artwork has come in, and how far the look is from the header's (0) to a block's (1).
    property real presence: has ? 1 : 0
    Behavior on presence { NumberAnimation { duration: Theme.tintMs; easing.type: Easing.InOutQuad } }
    property real depth: blockFocused ? 1 : 0
    Behavior on depth { NumberAnimation { duration: Theme.glideMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap } }

    // --- Which picture ---

    // The cover's turn: there is no picture, or it could not be loaded. It stays until a picture shows.
    property bool coverTurn: false
    readonly property bool coverWanted: coverTurn && cover.length > 0
    readonly property bool coverShown: coverWanted && (blurs ? copyOf === coverKey : groundOf === cover)

    function showPicture() {
        if (picture.length === 0)
            coverTurn = true
        pictures.show(CoverArt.urlOf(picture), pixelArt)
    }
    // Clearing acts at once, so "clear, then set" in one turn is another item and not a better picture. A picture waits for
    // the end of the turn: once for `picture` and `pixelArt` together.
    onPictureChanged: {
        if (picture.length === 0)
            showPicture()
        else
            Qt.callLater(showPicture)
    }
    onPixelArtChanged: Qt.callLater(showPicture)
    Component.onCompleted: showPicture()

    // --- The blurred copy ---

    // What the copy was made of ("" for no copy), and what one made now would be of. The size is part of it: another size
    // needs another copy.
    property string copyOf: ""
    property Item copySource: null
    readonly property string sizeKey: "@" + width + "x" + height
    readonly property string pictureKey: pictures.has ? "picture:" + pictures.shown + sizeKey : ""
    readonly property string coverKey: coverWanted ? "cover:" + cover + sizeKey : ""
    // The copy that can be made now: only of artwork that has settled, while nothing moves, the veil included.
    readonly property string copyDue: {
        if (!blurs || moving || depth !== (blockFocused ? 1 : 0))
            return ""
        if (pictures.has)
            return pictures.settled && sharp.opacity === 1 ? pictureKey : ""
        return coverImage.status === Image.Ready ? coverKey : ""
    }
    function updateCopy() {
        if (copyDue !== "" && copyDue !== copyOf && (pictures.has || presence === 0)) {     // a cover waits for the last one to fade out
            copyOf = ""                 // the old copy goes before the new one is made
            copySource = pictures.has ? pictures : coverImage
            copyOf = copyDue
        } else if (!blurs || (presence === 0 && copyOf !== coverKey)) {
            copyOf = ""
        }
    }
    // Later in the same turn: a new copy changes what is drawn, which `copyDue` follows.
    onCopyDueChanged: Qt.callLater(updateCopy)
    onPresenceChanged: Qt.callLater(updateCopy)
    onBlursChanged: {
        Qt.callLater(updateCopy)
        lookUpGround()
    }

    // The copy shows in place of the sharp picture: it is of the picture that is shown, or of the last one, which fades out.
    readonly property bool soft: blockFocused && copyOf.startsWith("picture:") && (!pictures.has || copyOf === pictureKey)

    // --- The Performance tier's ground for a cover: two still stops of its colours ---

    property string groundOf: ""         // the cover `groundColors` are of
    property var groundColors: ({})
    function lookUpGround() {
        if (blurs || !coverWanted)
            return
        const found = ArtPalette.colorsOf(cover)
        if (found.color !== undefined) {
            groundColors = found
            groundOf = cover
        }
    }
    onCoverWantedChanged: lookUpGround()
    onCoverChanged: lookUpGround()
    Connections {
        target: ArtPalette
        function onSampled(source) {
            if (source === artwork.cover)
                artwork.lookUpGround()
        }
    }

    // One of the art placeholder's two stops in the cover's own hue; a black, white or grey cover has none and stays grey.
    function groundStop(stop, sampled) {
        const grey = groundColors.neutral === true
        return ThemeMath.artColor(grey ? 0 : sampled.hslHue, grey ? 0 : stop.hslSaturation, stop.hslLightness)
    }

    Rectangle {
        id: ground
        objectName: "pageArtGround"
        anchors.fill: parent
        visible: !artwork.blurs && artwork.groundOf !== "" && !pictures.covering && artwork.presence > 0 && artwork.depth < 1
        opacity: artwork.presence
        readonly property color first: artwork.groundColors.color ?? Theme.background
        readonly property color second: artwork.groundColors.secondary ?? first
        gradient: Gradient {
            GradientStop { position: 0.0; color: artwork.groundStop(Theme.artTop(0), ground.first) }
            GradientStop { position: 1.0; color: artwork.groundStop(Theme.artBottom(0), ground.second) }
        }
    }

    // --- Drawn, from the back to the front ---

    // Only the copy is made of it, so it is decoded at the copy's size and never drawn itself.
    Image {
        id: coverImage
        objectName: "pageArtCover"
        anchors.fill: parent
        visible: false
        source: artwork.blurs && artwork.coverWanted && width > 0 && height > 0 ? CoverArt.urlOf(artwork.cover) : ""
        sourceSize: Qt.size(Math.ceil(width / artwork.shrink), Math.ceil(height / artwork.shrink))
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
        cache: false
    }

    // The copy has the same few pixels on every screen (270 rows), so it looks as soft at 4K as at 1080p and costs no more.
    readonly property real shrink: Math.max(1, height / 270) // token-ok: component-local, a quarter of 1080p (04 §3.6)

    Loader {
        objectName: "pageArtCopyLoader"
        anchors.fill: parent
        active: artwork.copyOf !== ""
        sourceComponent: Item {
            BlurredCopy {
                id: copy
                objectName: "pageArtCopy"
                still: true
                sourceItem: artwork.copySource
                shrink: artwork.shrink
                opacity: artwork.presence
                // Under a sharp picture it is drawn once, which makes it, and then waits.
                visible: opacity > 0 && !(made && pictures.covering && sharp.opacity === 1)
            }
        }
    }

    Item {
        id: sharp
        objectName: "pageArtSharp"
        anchors.fill: parent
        opacity: artwork.soft ? 0 : 1
        visible: opacity > 0 && (artwork.blurs || artwork.depth < 1)
        // To and from the copy with the focus; a new picture that came under the old copy as any new picture does.
        Behavior on opacity {
            NumberAnimation {
                duration: artwork.copyOf === artwork.pictureKey ? Theme.glideMs : Theme.tintMs
                easing.type: Easing.Bezier
                easing.bezierCurve: Theme.easeSnap
            }
        }
        PictureFade {
            id: pictures
            objectName: "pageArtPictures"
            anchors.fill: parent
            dpr: artwork.dpr
            cut: sharp.opacity === 0
            onHasChanged: {
                if (has)
                    artwork.coverTurn = false
            }
            onFailed: source => {
                console.warn("ruyakit: cannot load the artwork", source)
                if (!has)
                    artwork.coverTurn = true
                artwork.failed()
            }
        }
    }

    // The shade on the sharp artwork: the same sums as ThemeMath.pageArtShaded, which the contrast gate measures.
    Item {
        id: shade
        objectName: "pageArtShade"
        anchors.fill: parent
        opacity: artwork.presence * (1 - artwork.depth)
        visible: opacity > 0

        readonly property var sums: ThemeMath.pageArt
        readonly property color solid: Qt.alpha(Theme.background, sums.shadeAlpha)
        readonly property color clear: Qt.alpha(Theme.background, 0)

        Rectangle {
            objectName: "pageArtScrim"
            width: parent.width * shade.sums.scrimClear
            height: parent.height
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0.0; color: Theme.heroScrim }
                GradientStop { position: shade.sums.scrimSolid / shade.sums.scrimClear; color: Theme.heroScrim }
                GradientStop { position: 1.0; color: Theme.heroScrimClear }
            }
        }
        Rectangle {
            id: foot
            objectName: "pageArtFoot"
            y: artwork.coverBottom - shade.sums.fadeClear * artwork.u
            width: parent.width
            height: Math.max(0, parent.height - y)
            gradient: Gradient {
                GradientStop { position: 0.0; color: shade.clear }
                GradientStop {
                    position: Math.min(1, (shade.sums.fadeClear - shade.sums.fadeSolid) * artwork.u / Math.max(1, foot.height))
                    color: shade.solid
                }
                GradientStop { position: 1.0; color: shade.solid }
            }
        }
        // The text bed. Without a shader (the software renderer, a build without ShaderTools) a gradient that is whole over
        // its full height stands in: more shade than drawn, never less.
        Item {
            id: bed
            objectName: "pageArtBed"
            readonly property real solidX: artwork.textRight / Math.max(1, width)
            readonly property real solidY: Math.min(1, (shade.sums.bedClear - shade.sums.bedSolid) * artwork.u / Math.max(1, height))
            readonly property bool shaded: GraphicsInfo.api !== GraphicsInfo.Software && bedShader.status !== ShaderEffect.Error
            // Text that starts higher than the bed is drawn for takes the whole vertical ramp up with it.
            readonly property real rise: Math.max(0, artwork.coverBottom - shade.sums.bedText * artwork.u - artwork.textTop)
            visible: artwork.textRight > 0
            y: artwork.coverBottom - shade.sums.bedClear * artwork.u - rise
            width: artwork.textRight + shade.sums.bedReach * parent.width
            height: Math.max(0, parent.height - y)

            ShaderEffect {
                id: bedShader
                objectName: "pageArtBedShader"
                anchors.fill: parent
                visible: bed.shaded
                // Names are the uniforms of textbed.frag.
                property real solidX: bed.solidX
                property real solidY: bed.solidY
                property color color: shade.solid
                fragmentShader: "shaders/textbed.frag.qsb"
            }
            Rectangle {
                objectName: "pageArtBedPlain"
                anchors.fill: parent
                visible: !bed.shaded
                gradient: Gradient {
                    orientation: Gradient.Horizontal
                    GradientStop { position: 0.0; color: shade.solid }
                    GradientStop { position: Math.min(1, bed.solidX); color: shade.solid }
                    GradientStop { position: 1.0; color: shade.clear }
                }
            }
        }
    }

    Rectangle {
        objectName: "pageArtVeil"
        anchors.fill: parent
        color: artwork.blurs ? Theme.pageArtVeil : Theme.background
        opacity: artwork.presence * artwork.depth
        visible: opacity > 0
    }
}
