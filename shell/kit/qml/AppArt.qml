pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit

// Art of an app: a gradient whose hue comes from the app id (the ProfileCard idea), the first
// letter of the name, and the service's picture on top when it has one. Used by the Store cards
// and the detail page.
Rectangle {
    id: art

    property real u: 1
    property string appId
    property string appName
    property string picture      // path from the app record (tile or hero), may be empty
    // The app's own icon (RUY-1150, 04 §5.6): drawn, 128 u, centred with its top 26 u from the art's top, on the tint
    // while there is no picture, in place of the letter. "" for art that never takes an icon (the letter stays).
    property string icon
    property bool monogram: true // the letter; off for full-screen art (the Home hero)
    property real monogramSize: Theme.typeHero   // the letter's size (a type token); smaller art takes a smaller one (the Hub's running strip)
    property real monogramTop: -1                // the letter's top from the art's top, in u; negative: centred (a system tile's, 04 §5.6)
    property bool shimmer: true  // the gleam while loading; off for the Home hero (it fades in over the backdrop)
    property size decodeSize: Qt.size(0, 0)  // pixels the picture is decoded at (Qt crops to cover it); 0x0 is the file's size (the Home hero sets it, RUY-451)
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
    readonly property color glowColor: sampled ? sample.color : Theme.glowFallback(hue)
    readonly property real glowStrength: sampled ? sample.strength : Theme.glowFallbackStrength

    // The current `picture` has loaded (RUY-1480): the one rule for "this art's picture is there" (Shell's top-bar light
    // reads it). Not the Image's status alone: it describes `picture` only once showPicture() has handed it over.
    readonly property bool pictureReady: picture.length > 0 && image.shows === picture && image.status === Image.Ready

    // Hands `picture` to the Image. Not a `source` binding: an Image announces a new source before it starts loading it,
    // so a reader woken by that change would still see the previous picture's Ready. Once the assignment returns the
    // load has started (or the picture came from Qt's pixmap cache) and `status` describes this picture.
    function showPicture() {
        image.source = urlOf(picture)
        image.shows = picture
    }

    // Asked once the picture itself has loaded (RUY-1480): a remote picture's bytes are then in the host's cache,
    // so the palette's fetch reads them there instead of downloading them a second time.
    function lookup() {
        sample = glowing && pictureReady ? ArtPalette.colorsOf(picture) : ({})
    }
    onPictureReadyChanged: lookup()
    onPictureChanged: {
        showPicture()
        lookup()
    }
    onGlowingChanged: lookup()
    Component.onCompleted: {
        showPicture()
        lookup()
    }
    Connections {
        target: ArtPalette
        function onSampled(source) {
            if (source === art.picture)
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
    border.width: 0    // the focus ring is the card's own item above the picture (ArtCard, the Store card)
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
    readonly property bool fillClear: bare || (masked && image.visible)
    // Both stops clear. (Setting `gradient` to null instead leaves a white rectangle on a GPU window.)
    gradient: Gradient {
        GradientStop { position: 0.0; color: art.fillClear ? "transparent" : Theme.artTop(art.hue) }
        GradientStop { position: 1.0; color: art.fillClear ? "transparent" : Theme.artBottom(art.hue) }
    }

    // A path (Linux "/..." or a Windows drive "C:/...") becomes a file URL; a URL stays as it is.
    function urlOf(path) {
        return path.length === 0 ? "" : path.startsWith("/") ? "file://" + path : /^[A-Za-z]:\//.test(path) ? "file:///" + path : path
    }

    // Shown once the icon has loaded and no picture covers the tint.
    readonly property bool iconShown: icon.length > 0 && iconImage.status === Image.Ready && !image.visible

    Text {
        objectName: "artMonogram"
        visible: art.monogram && !art.iconShown && !image.visible   // not under a loaded picture: a card drawn at `peekOpacity` shows what lies beneath it
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.verticalCenter: art.monogramTop < 0 ? parent.verticalCenter : undefined
        anchors.top: art.monogramTop < 0 ? undefined : parent.top
        anchors.topMargin: Math.max(0, art.monogramTop) * art.u
        textFormat: Text.PlainText
        text: CapsText.initial(art.appName)
        color: Theme.text
        opacity: 0.85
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
        width: 128 * art.u // token-ok: component-local, 04 §5.6 (a second component that needs it makes it a token)
        height: width
        x: (art.width - width) / 2
        y: 26 * art.u // token-ok: component-local, clears the caption (04 §5.6)
        source: art.urlOf(art.icon)
        sourceSize: Qt.size(width, height)
        fillMode: Image.PreserveAspectFit
        asynchronous: true
    }

    Image {
        id: image
        objectName: "artImage"
        anchors.fill: parent
        visible: status === Image.Ready
        property string shows    // the picture `source` was last set from (AppArt.showPicture())
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
        // Decoded at the size asked (0x0: the file's size); PreserveAspectCrop then yields exactly that (RUY-451).
        sourceSize: art.decodeSize
        layer.enabled: art.masked && visible
        layer.smooth: true
        layer.effect: SmoothMask {
            maskSource: art.maskItem
        }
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
