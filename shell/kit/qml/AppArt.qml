pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit

// Art of an app: a gradient whose hue comes from the app id (the ProfileCard idea), the first
// letter of the name, and the service's picture on top when it has one. Used by the Store cards
// and the detail page. A picture is centre-cropped to fill; one much narrower than the art (a ROM's portrait
// cover on a 16:9 surface) is `fitted` instead: drawn whole on a ground of its own colour (RUY-1823, 04 §5.4); a cover
// card turns that off (`cropKeep` 0, 04 §5.9).
Rectangle {
    id: art

    property real u: 1
    property string appId
    property string appName
    property string picture      // path from the app record (tile or hero), may be empty
    // The app's own icon (RUY-1150, 04 §5.6): drawn, 128 u, centred with its top 26 u from the art's top, on the tint
    // while there is no picture, in place of the letter. "" for art that never takes an icon (the letter stays).
    property string icon
    // The icon's share of the art's width (the icon card, 04 §5.13): the icon stands in the middle, on a ground of its own hue,
    // and the glow is that hue too. 0 is the wide card's icon as described above.
    property real iconShare: 0
    property bool monogram: true // the letter; off for full-screen art (the Home hero)
    property real monogramSize: Theme.typeHero   // the letter's size (a type token); smaller art takes a smaller one (the Hub's running strip)
    property real monogramTop: -1                // the letter's top from the art's top, in u; negative: centred (a system tile's, 04 §5.6)
    property bool shimmer: true  // the gleam while loading; off for the Home hero (it fades in over the backdrop)
    property size decodeSize: Qt.size(0, 0)  // pixels the picture is decoded at (Qt crops to cover it); 0x0 is the file's size (the Home hero sets it, RUY-451)
    // The share of the picture's height a crop must keep: a picture that would keep less is `fitted`. 0 always crops (the
    // cover card, 04 §5.9: every picture fills its card).
    property real cropKeep: 0.75
    // Where a fitted picture sits (`fitted`, RUY-1823, 04 §5.4): centred in the art (default), or against the right edge of
    // the area for a whole-screen art with its text on the left (the Home hero, `fitAlign: Qt.AlignRight`). The area is the art
    // less `fitMarginX` on both sides and `fitMarginTop` / `fitMarginBottom` (px; the safe area and the chrome of a whole screen).
    // `fitZoom`: the largest scale the art itself is drawn at (a launch splash's 1.04, the saver's drift zoom): the area is
    // kept at that scale, so the picture never leaves it while the art grows. One rule for every surface.
    property int fitAlign: Qt.AlignHCenter
    property real fitMarginX: 0
    property real fitMarginTop: 0
    property real fitMarginBottom: 0
    property real fitZoom: 1
    // The scale the fitted picture is drawn at, about the top of its area at the side it is aligned to (Home's gets smaller
    // while the rows are up). Only a transform: the picture keeps its layout and is not decoded again.
    property real fitDrawnScale: 1
    // How much of the fitted picture shows (Home fades it out with the hero block); its ground and a cropped picture stay.
    property real fitOpacity: 1
    // The picture is a ROM's own screen (04 §5.16): sharp, at the smallest whole multiple that covers the art (`FillImage`), never
    // `fitted`. For whole-screen art: `radius` 0, and the owner draws it at scale 1. What is cropped reaches past the art,
    // so it needs `clip`.
    property bool pixelArt: false
    property real dpr: Screen.devicePixelRatio      // overridable, for tests
    // How strong the picture, the fill and the letter are drawn; what lies on the art (the caption, the badge) keeps full
    // strength (a system tile with no game, 04 §5.6).
    property real artOpacity: 1
    property bool bare: false    // no fallback fill: the Home hero over a wallpaper shows the wallpaper until the picture is there (T-208)

    // The picture's load state. While it loads (not when it failed or is absent) a gleam crosses
    // the placeholder (04 §3.8): not under reduced motion or on the Performance tier.
    property int imageStatus: image.status
    // `loading`: a placeholder for a picture whose address is not known yet (the game page's Screenshots while GetApp is pending).
    property bool loading: false
    readonly property bool pending: loading || (picture.length > 0 && imageStatus === Image.Loading)
    readonly property bool shimmering: shimmer && pending && Theme.shimmerOn

    // The art's colours for the card glow (T-281, 04 §3.8): the sampled colour of the picture
    // (ArtPalette decodes it once, in the background, and remembers it) and how loud the glow may be.
    // Until it is known, and for a card without a picture, the glow takes the placeholder's own hue.
    // Only cards that glow ask for it (`glowing`); the hero and the saver do not.
    property bool glowing: false
    property var sample: ({})
    readonly property bool sampled: sample.color !== undefined
    // An icon with no hue of its own (black, white, grey) leaves its card the id's, ground and glow.
    readonly property bool glowSampled: sampled && !(iconGround && sample.neutral)
    readonly property color glowColor: glowSampled ? sample.color : Theme.glowFallback(hue)
    readonly property real glowStrength: glowSampled ? sample.strength : Theme.glowFallbackStrength

    // The current `picture` has loaded (RUY-1480): the one rule for "this art's picture is there" (Shell's top-bar light
    // reads it). Not the Image's status alone: it describes `picture` only once showPicture() has handed it over.
    readonly property bool pictureReady: picture.length > 0 && image.shows === picture && image.status === Image.Ready

    // Nothing is still being read: what the art shows now is what it stays.
    readonly property bool ready: !pending && (pictureReady || icon.length === 0 || iconImage.status !== Image.Loading)

    // The picture's shape, known once it has loaded: its aspect is the file's whatever `decodeSize` asks (the size is not:
    // Qt scales it to cover the size asked for).
    readonly property size naturalSize: pictureReady ? Qt.size(image.implicitWidth, image.implicitHeight) : Qt.size(0, 0)
    // The picture is narrower than `cropKeep` x the art's aspect (nw h < 0.75 nh w, exact for whole pixels): a crop would keep
    // less than 75 % of its height (a 2:3 cover on a 16:9 surface: 37.5 %, upscaled 2.8x). It is then drawn whole instead,
    // on a ground of its own colour (04 §5.4). 4:3 and wider pictures on a 16:9 surface stay cropped.
    readonly property bool fitted: !pixelArt && naturalSize.width > 0 && naturalSize.height > 0 && width > 0 && height > 0
                                   && naturalSize.width * height < cropKeep * naturalSize.height * width
    // The area the fitted picture may fill, in the art's own coordinates: the margins' area, shrunk about the art's centre by
    // `fitZoom` (the art's scale transform grows it back).
    readonly property rect fitArea: {
        const z = Math.max(1, fitZoom), cx = width / 2, cy = height / 2
        const x0 = cx + (fitMarginX - cx) / z, x1 = cx + (width - fitMarginX - cx) / z
        const y0 = cy + (fitMarginTop - cy) / z, y1 = cy + (height - fitMarginBottom - cy) / z
        return Qt.rect(x0, y0, Math.max(0, x1 - x0), Math.max(0, y1 - y0))
    }
    // `fitImage` is decoded no larger than the area at device pixels (Qt never decodes above the file's size, so a small file
    // stays at 1:1 and a big one costs what it can show: the hero's RUY-451 cap holds for a fitted cover too).
    readonly property size fitDecode: {
        const bw = Math.max(1, Math.ceil(fitArea.width * dpr))
        const bh = Math.max(1, Math.ceil(fitArea.height * dpr))
        return naturalSize.width * bh > naturalSize.height * bw ? Qt.size(bw, 0) : Qt.size(0, bh)
    }
    // The fitted picture's place: whole, at most 1:1 of the file's pixels (device pixels; `fitImage`'s implicit size is its
    // decoded size, the file's at most), inside `fitArea`.
    readonly property real fitScale: fitImage.implicitWidth > 0 && fitImage.implicitHeight > 0
                                     ? Math.min(fitArea.width / fitImage.implicitWidth, fitArea.height / fitImage.implicitHeight,
                                                1 / dpr) : 0
    readonly property rect fitRect: {
        const w = fitImage.implicitWidth * fitScale, h = fitImage.implicitHeight * fitScale
        return Qt.rect(fitAlign === Qt.AlignRight ? fitArea.x + fitArea.width - w : fitArea.x + (fitArea.width - w) / 2,
                       fitArea.y + (fitArea.height - h) / 2, w, h)
    }
    // The ground of a fitted picture or of an icon card: the placeholder tint (light 0.42 to 0.18) of the picture's or the
    // icon's own hue, the id's until it is sampled. One without a hue (black, white, grey) keeps the id's.
    readonly property real groundHue: (fitted || iconGround) && sampled && !sample.neutral ? sample.color.hslHue : hue
    // Where the cropped picture is drawn, in the art's own coordinates: the whole art, or, for pixel art, more than that.
    readonly property rect imageRect: Qt.rect(image.x, image.y, image.width, image.height)
    // The picture is drawn: the cropped one or the fitted one.
    readonly property bool pictureShown: fitted ? fitImage.status === Image.Ready : image.visible

    // Hands `picture` to the Image. Not a `source` binding: an Image announces a new source before it starts loading it,
    // so a reader woken by that change would still see the previous picture's Ready. Once the assignment returns the
    // load has started (or the picture came from Qt's pixmap cache) and `status` describes this picture.
    function showPicture() {
        if (image.pixels !== pixelArt) {
            image.source = ""           // what the Image has is not decoded again for the new way
            image.pixels = pixelArt
        }
        image.source = CoverArt.urlOf(picture)
        image.shows = picture
    }
    // Reads the picture again when it could not be loaded: a file can arrive after its path is known (the Home hero asks).
    function retry() {
        if (!pictureFailed)
            return
        image.source = ""
        showPicture()
    }

    // Asked once the picture itself has loaded (RUY-1480): a remote picture's bytes are then in the host's cache,
    // so the palette's fetch reads them there instead of downloading them a second time.
    function lookup() {
        const source = pictureReady ? (glowing || fitted ? picture : "") : (iconGround ? icon : "")
        sample = source !== "" ? ArtPalette.colorsOf(source) : ({})
    }
    onFittedChanged: lookup()
    onIconGroundChanged: lookup()
    onIconChanged: lookup()
    onPictureReadyChanged: lookup()
    // At the end of the turn: once for `picture` and `pixelArt` together, so the old picture is never read the new way
    // (as PageArtwork does). Until then `pictureReady` is false, as the Image does not show `picture` yet. Clearing acts at once.
    onPictureChanged: {
        if (picture.length === 0) {
            showPicture()
            lookup()
        } else {
            sample = ({})               // no lookup() here: `pictureReady` may still be the last picture's, and it asks once this one has loaded
            Qt.callLater(showPicture)
        }
    }
    onPixelArtChanged: Qt.callLater(showPicture)
    onGlowingChanged: lookup()
    Component.onCompleted: {
        showPicture()
        lookup()
    }
    Connections {
        target: ArtPalette
        function onSampled(source) {
            if (source === art.picture || source === art.icon)
                art.lookup()
        }
    }

    readonly property real hue: {
        let h = 0
        for (let i = 0; i < appId.length; ++i)
            h = (h * 31 + appId.charCodeAt(i)) % 360
        return h / 360
    }

    radius: Theme.radiusM * u
    border.width: 0    // the focus ring is the card's own item above the picture (CardBase, the Store card)
    clip: true      // rectangular: on the software renderer the picture's square corners stay (no MultiEffect there)

    // The picture's corners follow `radius` (a Rectangle's `clip` is rectangular): on a GPU the
    // picture is drawn through a rounded mask (`SmoothMask`, which keeps the mask's antialiased
    // edge, T-314), as the wallpaper picker's tiles are. A square art (`radius` 0, the Home hero)
    // needs no mask.
    readonly property alias maskItem: imageMask
    property bool gpu: GraphicsInfo.api !== GraphicsInfo.Software   // overridable, so tests reach the GPU path offscreen
    readonly property bool masked: gpu && radius > 0
    // No fill under a masked picture (T-314): the picture covers the art, and the tint below it
    // would only show in the edge's half-covered pixels, as a coloured fringe round the corners and
    // a dark line under a picture that does not sit on a whole pixel.
    // A fitted picture keeps its ground, `bare` or not: the ground is what the picture sits on.
    readonly property bool fillClear: !fitted && (bare || (masked && image.visible))
    // Both stops clear. (Setting `gradient` to null instead leaves a white rectangle on a GPU window.)
    gradient: Gradient {
        GradientStop { position: 0.0; color: art.fillClear ? "transparent" : Qt.alpha(Theme.artTop(art.groundHue), art.artOpacity) }
        GradientStop { position: 1.0; color: art.fillClear ? "transparent" : Qt.alpha(Theme.artBottom(art.groundHue), art.artOpacity) }
    }

    // Shown once the icon has loaded and there is no picture, or one that cannot be loaded: a picture on its way does not
    // replace an icon card.
    readonly property bool pictureFailed: image.shows === picture && image.status === Image.Error
    readonly property bool iconShown: icon.length > 0 && iconImage.status === Image.Ready && (picture.length === 0 || pictureFailed)
    readonly property bool iconGround: iconShare > 0 && iconShown

    Text {
        objectName: "artMonogram"
        visible: art.monogram && !art.iconShown && !art.pictureShown   // not under a loaded picture: a card drawn at `peekOpacity` shows what lies beneath it
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.verticalCenter: art.monogramTop < 0 ? parent.verticalCenter : undefined
        anchors.top: art.monogramTop < 0 ? undefined : parent.top
        anchors.topMargin: Math.max(0, art.monogramTop) * art.u
        textFormat: Text.PlainText
        text: CapsText.initial(art.appName)
        color: Theme.text
        opacity: 0.85 * art.artOpacity
        font.pixelSize: art.monogramSize * art.u
        font.weight: Theme.weightLight
    }

    // One gradient quad moving at Theme.shimmerSpeed design px per second, looping.
    Item {
        anchors.fill: parent
        clip: true
        visible: art.shimmering
        Rectangle {
            id: gleam
            objectName: "artShimmer"
            width: art.width * 0.35
            height: art.height
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0.0; color: Theme.glassSheenEnd }
                GradientStop { position: 0.5; color: Theme.shimmerPeak }
                GradientStop { position: 1.0; color: Theme.glassSheenEnd }
            }
        }
        NumberAnimation {
            objectName: "artShimmerAnimation"
            target: gleam
            property: "x"
            from: -gleam.width
            to: art.width
            duration: Math.max(1, Math.round((art.width + gleam.width) / (Theme.shimmerSpeed * art.u) * 1000 * Theme.motionScale))
            loops: Animation.Infinite
            running: art.shimmering
        }
    }

    Image {
        id: iconImage
        objectName: "artIcon"
        visible: art.iconShown
        opacity: art.artOpacity
        // The icon card's icon is a whole number of pixels, decoded at the size the focused card draws.
        readonly property real decoded: art.iconShare > 0 ? Math.ceil(width * Theme.focusScale * art.dpr) : width
        width: art.iconShare > 0 ? Math.round(art.width * art.iconShare)
                                 : 128 * art.u // token-ok: component-local, 04 §5.6 (goes with the wide Apps card, RUY-2083)
        height: width
        x: (art.width - width) / 2
        y: art.iconShare > 0 ? (art.height - height) / 2
                             : 26 * art.u // token-ok: component-local, clears the caption (04 §5.6)
        source: CoverArt.urlOf(art.icon)
        sourceSize: Qt.size(decoded, decoded)
        fillMode: Image.PreserveAspectFit
        asynchronous: true
    }

    FillImage {
        id: image
        objectName: "artImage"
        areaWidth: art.width
        areaHeight: art.height
        dpr: art.dpr
        // Decoded at the size asked (0x0: the file's size); the crop then yields exactly that (RUY-451).
        decodeSize: art.decodeSize
        visible: art.pictureReady && !art.fitted        // not the last picture, which it has until the end of the turn
        opacity: art.artOpacity
        property string shows    // the picture `source` was last set from (AppArt.showPicture())
        asynchronous: true
        layer.enabled: art.masked && visible
        layer.smooth: true
        layer.effect: SmoothMask {
            maskSource: art.maskItem
        }
    }

    // The fitted picture (RUY-1823): the same file, drawn whole. Loaded only once `image` has told the picture's shape,
    // decoded at most as large as the area can show it (`fitDecode`).
    Image {
        id: fitImage
        objectName: "artFitImage"
        visible: art.fitted && status === Image.Ready
        opacity: art.fitOpacity * art.artOpacity
        transform: Scale {
            origin.x: art.fitAlign === Qt.AlignRight ? fitImage.width : fitImage.width / 2
            origin.y: art.fitArea.y - fitImage.y
            xScale: art.fitDrawnScale
            yScale: art.fitDrawnScale
        }
        x: art.fitRect.x
        y: art.fitRect.y
        width: art.fitRect.width
        height: art.fitRect.height
        source: art.fitted ? image.source : ""
        sourceSize: art.fitDecode
        fillMode: Image.Stretch      // the item has the picture's own aspect
        asynchronous: true
        layer.enabled: art.gpu && visible
        layer.smooth: true
        layer.effect: SmoothMask {
            maskSource: fitMask
        }
    }

    Rectangle {
        id: fitMask
        objectName: "artFitMask"
        x: fitImage.x
        y: fitImage.y
        width: fitImage.width
        height: fitImage.height
        radius: Theme.radiusM * art.u
        visible: false
        layer.enabled: art.gpu && fitImage.visible
        layer.smooth: true
    }

    Rectangle {
        id: imageMask
        objectName: "artImageMask"
        anchors.fill: parent
        radius: art.radius
        visible: false
        layer.enabled: art.masked && image.visible
        layer.smooth: true      // a focused card is scaled: the mask is sampled between texels (SmoothMask)
    }
}
