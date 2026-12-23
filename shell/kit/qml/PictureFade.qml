pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit

// A picture that fills its item and cross-fades to the next one over `tintMs`: the wallpaper (WallpaperLayer) and the artwork
// behind a page (PageArtwork). The owner calls show().
//
// - Two `Image`s decode in the background, at the size of the screen and not of the file. A picture loads into the idle one
//   and fades in over the one that is shown; once it covers, that one is released. So one picture is in memory at rest and
//   two while they change (`decoded`).
// - A picture asked for while a fade runs waits for its end. Of several, the last one counts.
// - A picture that cannot be loaded emits `failed` and leaves the one that is shown. The shown one is read again when the
//   item's size changes; if that fails it goes, with `failed` too, so nobody is left with an empty picture that `covers`.
// - A picture that failed is still the one asked for: the next change of the decode size tries it again.
// - Pixel art (04 §5.16) is drawn at the smallest whole multiple of the file's pixels that covers the item, counted in
//   device pixels, not smoothed. What is left over is cropped evenly on both sides.
Item {
    id: fade

    // The next picture comes without a fade (something covers this item, so nobody would see it).
    property bool cut: false
    property real dpr: Screen.devicePixelRatio     // overridable, for tests
    property size decodeSize: Qt.size(Math.ceil(width * dpr), Math.ceil(height * dpr))

    // The picture that is shown or fading in, and whether the item is covered: true across a change of picture, false again
    // once there is none.
    property Image front: null
    property bool covering: false
    readonly property bool has: front !== null
    readonly property string shown: has ? (front as Pic).shows : ""    // the source `front` was asked for
    // One picture, whole, and nothing on its way.
    readonly property bool settled: covering && has && front.status === Image.Ready && front.opacity === 1 && pending === null
                                    && decoded === 1
    // How many pictures are decoded or loading right now.
    readonly property int decoded: (picA.shows.length > 0 ? 1 : 0) + (picB.shows.length > 0 ? 1 : 0)

    signal failed(string source)

    property string wanted: ""
    property bool wantedPixels: false
    property Image pending: null
    property int zTop: 0

    // Shows the picture at the URL `source` ("" for none).
    function show(source, pixelArt) {
        wanted = source
        wantedPixels = pixelArt === true
        retarget()
    }

    function isWanted(pic) {
        return pic !== null && pic.shows === wanted && pic.pixels === wantedPixels
    }

    function retarget() {
        if (wanted === "") {
            pending = null
            front = null
            covering = false
            for (const pic of [picA, picB]) {
                pic.instant = false
                pic.on = false
                if (pic.opacity === 0)
                    release(pic)        // still loading: no fade ends to release it
            }
            return
        }
        if (width <= 0 || height <= 0)
            return                      // the decode size needs the item's: onWidthChanged comes back here
        if (isWanted(front)) {
            // Back to the picture that is shown: what the other one was loading is not wanted.
            if (pending)
                release(pending)
            pending = null
            return
        }
        if (isWanted(pending))
            return
        const spare = pending ?? [picA, picB].find(pic => pic !== front && pic.shows === "")
        if (!spare || (front && front.opacity < 1))
            return                      // a fade runs: its end comes back here
        pending = spare
        spare.on = false
        spare.instant = true
        spare.pixels = wantedPixels
        spare.shows = wanted
        spare.source = wanted
    }

    function release(pic) {
        pic.shows = ""                  // first: the changes below are then no picture's any more
        pic.instant = true
        pic.on = false
        pic.source = ""                 // nothing keeps the decoded picture (`cache: false`)
        pic.pixels = false
    }

    function picStatus(pic) {
        if (pic.shows === "")
            return
        if (pic.status === Image.Ready && pic === pending) {
            pending = null
            front = pic
            pic.z = ++zTop
            pic.instant = cut
            pic.on = true
        } else if (pic.status === Image.Error) {
            const source = pic.shows
            if (pic === pending)
                pending = null
            if (pic === front) {
                front = null
                covering = false
            }
            release(pic)
            failed(source)
        }
    }

    function picOpacity(pic) {
        if (pic === front && pic.opacity === 1) {
            covering = true
            release(pic === picA ? picB : picA)
            retarget()                  // what was asked for during the fade
        } else if (pic.opacity === 0 && !pic.on && pic !== pending && pic.shows !== "") {
            release(pic)                // faded out
            retarget()
        }
    }

    onDecodeSizeChanged: retarget()

    component Pic: Image {
        id: pic
        property bool on: false
        property bool instant: false     // comes or leaves without a fade
        property string shows: ""        // the source it was asked for; "" while it is idle
        property bool pixels: false
        // Pixel art: device pixels to one of the file's.
        readonly property int multiple: pixels && implicitWidth > 0 && implicitHeight > 0
            ? Math.max(1, Math.ceil(Math.max(fade.width * fade.dpr / implicitWidth, fade.height * fade.dpr / implicitHeight) - 0.001)) : 0

        // Whole device pixels, so every pixel of the file has the same size on the screen.
        x: pixels ? Math.round((fade.width - width) / 2 * fade.dpr) / fade.dpr : 0
        y: pixels ? Math.round((fade.height - height) / 2 * fade.dpr) / fade.dpr : 0
        width: pixels ? implicitWidth * multiple / fade.dpr : fade.width
        height: pixels ? implicitHeight * multiple / fade.dpr : fade.height
        smooth: !pixels
        fillMode: pixels ? Image.Stretch : Image.PreserveAspectCrop
        sourceSize: pixels ? undefined : fade.decodeSize      // undefined: the file's own size
        asynchronous: true
        cache: false                     // nothing keeps a decoded picture once the source is cleared
        opacity: on && status === Image.Ready ? 1 : 0
        Behavior on opacity {
            enabled: !pic.instant
            NumberAnimation { duration: Theme.tintMs; easing.type: Easing.InOutQuad }
        }
        onOpacityChanged: fade.picOpacity(pic)
        onStatusChanged: fade.picStatus(pic)
    }

    clip: picA.pixels || picB.pixels     // a multiple is larger than the item
    Pic { id: picA; objectName: "pictureA" }
    Pic { id: picB; objectName: "pictureB" }
}
