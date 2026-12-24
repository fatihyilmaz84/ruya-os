import QtQuick
import RuyaShell

// The light behind the top bar (RUY-1136, 04 §5.5): the picture behind it as ArtPalette measures it (its bright and dark
// 2 %, `bandOf`) under a box of the screen (`bandAt`, fractions of `frame`: the hero and the wallpaper fill the frame),
// as it is drawn (RUY-2076): the wallpaper under its dim layer, and on Home either one under the hero's left scrim and the bed; null while it is not measured, for
// unreadable art and a placeholder, and on the theme's Backdrop (its ground is known: the theme's `text` reads there).
// Each item of the bar takes its ink from the part under its glyphs (TopBarInk). One instance, Shell's `barLight`. Not drawn.
Item {
    id: light

    // The item the picture behind the bar fills (the shell): the items' boxes are measured in it.
    property Item frame: null
    // What lies behind the bar (Shell.trayBackground()): { kind: "art" | "wallpaper" | "unknown" | "backdrop", source,
    // aspect, `box`: the drawn picture in fractions of the frame (pixel art reaches past it; none: the frame),
    // `scrimmed`: Home's shade (the left scrim and the bed) lies over it, `page`: the PageArtwork that draws it, whose shade or
    // veil lies over it, and for art `ready`: its picture has loaded }.
    property var behind: ({ kind: "backdrop", source: "", aspect: 0 })
    // The wallpaper's dim layer (the theme's ground at the wallpaper's effective dim).
    property real wallpaperDim: 0

    // The bed under Home's words (HomeBed): with the rows up its upper end reaches the bar.
    property HomeBed bed: null

    readonly property color veil: Theme.pageArtVeil     // over a page's artwork while a block has the focus

    property int measured: 0          // bumped when ArtPalette has measured the picture behind the bar

    // The strength of the left scrim, Home's or a page's.
    function scrimAt(x) { return behind.page ? ThemeMath.pageScrimAt(Theme.heroScrim, x) : ThemeMath.homeScrimAt(Theme.heroScrim, x) }

    // The bed's strength at a place of the frame, where the bed is when nothing moves.
    function bedAt(x, y) {
        const page = behind.page ?? null
        const textRight = page ? page.textRight : bed?.settledRight ?? 0
        if (textRight <= 0)
            return 0
        const right = textRight / frame.width
        if (x - right >= ThemeMath.pageArt.bedReach)
            return 0            // right of it: an item there does not follow its height, so no scroll measures it again
        return ThemeMath.textBedAt(x, right, (y * frame.height - (page ? page.bedTop : bed.settledTop)) / (page ?? bed).u)
    }

    // The light under `from`..`to` across and `top`..`bottom` down (fractions of the frame), or null (see above). Read in a binding, it follows
    // what lies behind and its measurement.
    function bandAt(from, to, top, bottom) {
        void measured
        if (behind.kind !== "art" && behind.kind !== "wallpaper")
            return null
        // Art is measured once its picture has loaded (RUY-1480: a remote one is then read from the cache, not
        // downloaded twice); until then it is not measured.
        if (behind.kind === "art" && behind.ready !== true)
            return null
        const box = behind.box ?? Qt.rect(0, 0, 1, 1)
        const b = ArtPalette.bandOf(behind.source, behind.aspect, (from - box.x) / box.width, (to - box.x) / box.width,
                                    (top - box.y) / box.height, (bottom - box.y) / box.height)
        if (b.ok !== true)
            return null
        const drawn = behind.kind === "wallpaper" ? ThemeMath.bandUnder(b, Theme.background, wallpaperDim) : b
        if (behind.page?.blockFocused)
            return ThemeMath.bandUnder(drawn, veil, veil.a)
        if (behind.scrimmed !== true && !behind.page)
            return drawn
        const shaded = scrimAt(from) > 0 ? ThemeMath.bandUnderFade(drawn, Theme.heroScrim, scrimAt(from), scrimAt(to)) : drawn
        const most = bedAt(from, bottom)
        return most > 0 ? ThemeMath.bandUnderFade(shaded, Theme.background, most, bedAt(to, top)) : shaded
    }

    Connections {
        target: ArtPalette
        function onSampled(source) {
            if (source === light.behind.source)
                ++light.measured
        }
    }

    visible: false
}
