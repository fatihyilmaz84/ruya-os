pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Effects
import RuyaShell

// The wallpaper in L0 (04 §3.5, T-208): the chosen picture, a dim layer over it and, on pages, the
// blurred copy.
//
// - The pictures are a `PictureFade` (RuyaKit): decoded in the background at the screen size, a new one fades in over the
//   old one (`tintMs`), and at most two are in memory while changing and one otherwise (`decoded`).
// - `blurred` (a page is on top, T-208): one `MultiEffect` blurs a quarter-size copy of the pictures
//   (`ShaderEffectSource`), the shared blurred L0 of 04 §3.6, never a second full-screen blur. Without
//   blur (Performance tier) the picture stays sharp and is darkened to at least
//   `Theme.wallpaperDimUnblurred`.
// - The dim is a layer of the theme's background colour at the owner's `DeviceSettings.wallpaperDim`, raised
//   until the theme's text keeps 4.5:1 over the picture's worst part (`Wallpapers.requiredDim`, 04 §7): over
//   the brightest part for a dark theme, over the darkest part for Daylight (a light wash).
// - A picture that cannot be loaded (or an id that no longer exists) emits `failed`; the shell
//   toasts and goes back to the default look.
// - A wallpaper that has been shown and cannot be read again (at another size or scale) does not: the player chose it, and
//   its file may only be busy. The default look shows, the setting stays, and the next change of size or the next start
//   tries it again.
Item {
    id: layer

    property string wallpaper: DeviceSettings.wallpaper
    property bool blurred: false                        // a page (not Home) is on top
    // False while a page's artwork covers it (04 §5.16): nothing is drawn and there is no blurred copy.
    property bool shown: true
    visible: shown
    property real dim: DeviceSettings.wallpaperDim

    readonly property var entry: find(wallpaper)
    readonly property string target: entry.source ?? ""    // the picture that should be shown ("" = none)
    // The picture that is (being) shown, and whether it covers the backdrop completely (stays true
    // across a change of picture; false again only when the default look comes back).
    readonly property alias front: pictures.front
    readonly property alias covering: pictures.covering
    readonly property alias has: pictures.has
    // How many pictures are decoded or loading right now.
    readonly property alias decoded: pictures.decoded

    readonly property bool blurActive: blurred && Theme.blurMax > 0
    readonly property real requiredDim: Wallpapers.requiredDim(entry.peak ?? 0, entry.floor ?? 0, Theme.background, Theme.text)
    readonly property real effectiveDim: Math.max(dim, requiredDim, blurred && Theme.blurMax <= 0 ? Theme.wallpaperDimUnblurred : 0)

    // The source that was shown last since the player chose it: a failure of this one is one of a later read.
    property string readBefore: ""
    onWallpaperChanged: {
        if (wallpaper === "")
            readBefore = ""
    }

    signal failed(string id, string reason)

    function find(id) {
        if (id === "")
            return ({})
        for (const b of Wallpapers.bundled) {
            if (b.id === id)
                return b
        }
        for (const u of Wallpapers.user) {
            if (u.id === id)
                return u
        }
        return ({})
    }

    function reportMissing(id) {
        if (id === wallpaper && !find(id).source)     // still unusable
            failed(id, "missing")
    }

    function retarget() {
        // Not `target`: this runs from onEntryChanged, before the binding that follows it has been re-evaluated.
        const source = entry.source ?? ""
        if (source === "" && wallpaper !== "")
            Qt.callLater(reportMissing, wallpaper)    // not while the setting is being re-evaluated
        pictures.show(source, false)
    }

    onEntryChanged: retarget()
    Component.onCompleted: retarget()

    PictureFade {
        id: pictures
        objectName: "wallpaperPictures"
        anchors.fill: parent
        onShownChanged: {
            if (has)
                layer.readBefore = shown
        }
        onFailed: source => {
            console.warn("ruya-shell: cannot load the wallpaper", layer.wallpaper)
            // Only the picture that is wanted: the old one can fail while the new one fades in over it.
            if (source === pictures.wanted && source !== layer.readBefore)
                layer.failed(layer.wallpaper, "load")
        }
    }

    // The shared blurred copy: a quarter-size texture of the pictures, blurred once, faded in over
    // the sharp pictures while a page is open.
    Loader {
        id: blurLoader
        objectName: "wallpaperBlurLoader"
        anchors.fill: parent
        active: layer.has && layer.shown && Theme.blurMax > 0
        sourceComponent: Item {
            ShaderEffectSource {
                id: reduced
                visible: false
                sourceItem: pictures
                textureSize: Qt.size(Math.max(1, layer.width / 4), Math.max(1, layer.height / 4))
            }
            MultiEffect {
                objectName: "wallpaperBlur"
                anchors.fill: parent
                source: reduced
                visible: opacity > 0
                opacity: layer.blurred ? 1 : 0
                Behavior on opacity { NumberAnimation { duration: Theme.pageMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap } }
                autoPaddingEnabled: false
                blurEnabled: true
                blur: 1.0
                blurMax: Theme.blurMax
            }
        }
    }

    Rectangle {
        objectName: "wallpaperDim"
        anchors.fill: parent
        color: Theme.background
        opacity: layer.has ? layer.effectiveDim : 0
        visible: opacity > 0
        Behavior on opacity { NumberAnimation { duration: Theme.pageMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap } }
    }
}
