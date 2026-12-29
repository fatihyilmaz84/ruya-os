import QtQuick
import QtTest
import RuyaShell

// The accessibility gate of the colour themes (04 §7, T-209). For every built-in theme it
// measures the contrast of the text tokens against the surfaces they sit on, computed with the
// same arithmetic and the same Backdrop formulas the shell uses (ThemeMath), and fails a theme
// that drops below the floor. A deliberately bad fixture proves the gate can fail.
//
// What a row means:
//  - text (>= 4.5): `text` on the ground, panels, opaque glass, scrims, art fades, toasts, the
//    primary and danger buttons, and on glass over the Backdrop (each blob over the gradient's
//    brighter end, and the ground). `textDim` only on opaque surfaces (04 §3.1).
//  - the top bar's ink (RUY-1136, 04 §5.5; its own tests below): over each fixture of art light the ink ThemeMath.trayInk
//    picks reads at 4.5:1 against its worst case (the nav's words through every theme's glass too), or the art is busy
//    and the glyph halo is on; a fixed ink fails some fixture. Each item of the bar picks from the art behind it, so
//    the same rule holds per item; the low battery's warning ink of the chips' pick reads at 3:1 wherever it is not busy.
//  - overlap (>= 3): glass where the two big blobs overlap, with the white blob on top: the
//    pessimistic corner, held to the large-text floor.
//  - ring (>= 3): the focus ring against the glass, the ground, the panel and the scrims.
//  - a theme that is light also holds its glass text over pure white and pure black ("any
//    wallpaper"); a dark theme does not claim that (see test_known_limits).
Item {
    id: host
    width: 700
    height: 300

    // The two titles that stand on a picture, at 1080p, each with the highest accented capitals.
    Component {
        id: titlesComponent
        Rectangle {
            property alias hero: heroBlock
            property alias header: gameHeader
            width: 700
            height: 300
            color: "black"
            HeroBlock { id: heroBlock; y: 100; width: 960; title: "İÖÅ" }
            GameHeader { id: gameHeader; y: 100 - textTop; width: 1728; topEdge: 78; shadeTop: 898; title: "İÖÅ" }
        }
    }

    TestCase {
        id: tc
        name: "ThemeContrast"
        when: windowShown

        property var white: Qt.rgba(1, 1, 1, 1)
        property var black: Qt.rgba(0, 0, 0, 1)

        // The backdrop is measured with the theme's own default tint. The profile avatar colours
        // tint it too (they belong to profiles); their effect is documented in 04 §7.

        // The Backdrop colours for a tint, as Backdrop.qml composes them (the theme's blob colours
        // with the tint mixed in at its share, T-271): gradient ends, each blob over the brighter
        // end, and the overlap (A then B, then the highlight blob). ThemeMath has the formulas,
        // so the gate and the distinctness test measure what the shell draws.
        function backdropSamples(t, tint) {
            return ThemeMath.backdropSamples(t, tint)
        }

        // A row drawn at `alpha` (group opacity) over the backdrop colour `b`: the text pixel and the
        // glass pixel next to it.
        function faded(c, alpha) { return Qt.rgba(c.r, c.g, c.b, alpha) }
        function peekText(t, b, alpha) { return ThemeMath.over(faded(t.text, alpha === undefined ? Theme.peekOpacity : alpha), b) }
        function peekGlass(t, b, alpha) {
            const g = ThemeMath.over(t.glass, b)
            return ThemeMath.over(faded(g, alpha === undefined ? Theme.peekOpacity : alpha), b)
        }

        function row(rows, label, fg, bg, min) {
            rows.push({ label: label, ratio: ThemeMath.contrast(fg, bg), min: min })
        }

        // What a notification draws on its row's `ground` (its badge lies on the toast's own, below).
        function notificationRows(rows, t, where, ground) {
            row(rows, "text of a notification on " + where, t.text, ground, 4.5)
            row(rows, "pin of a notification on " + where, t.toastWarning, ground, 3)
        }

        // Where the ink of a title can start, from the top of its line box (negative: above it): the first row that İ, Ö and Å
        // really draw. The one rule for a title on a picture (04 §5.7, §5.16).
        property real heroInk: 0
        property real headerInk: 0
        function initTestCase() {
            const titles = createTemporaryObject(titlesComponent, host)
            verify(ThemeMath.luminance(Theme.text) > 0.8, "light on black: " + Theme.text)
            heroInk = firstInk(titles, titles.hero, 0)
            headerInk = firstInk(titles, titles.header, titles.header.textX)
            for (const ink of [heroInk, headerInk])
                verify(Math.abs(ink) < 20, "about where the line box starts: " + ink)
        }
        // `block` draws alone: the header's cover would stand behind the hero's title.
        function firstInk(titles, block, from) {
            titles.hero.visible = block === titles.hero
            titles.header.visible = block === titles.header
            const image = grabImage(titles)
            const k = image.width / titles.width        // the grab is in device pixels
            for (let y = 0; y < image.height; ++y) {
                for (let x = Math.floor(from * k); x < (from + 300) * k; ++x) {
                    if (image.red(x, y) > 12)
                        return y / k - 100              // where both line boxes start
                }
            }
            return -100
        }

        // Home's words over the sharp artwork and its shade (04 §5.7, RUY-2218), at 1080p. Each box: [what, from x to the bed's
        // right end, from and to below the place's own line (the title's line box, or 134 above a row title alone), what it lies on, floor, its ink (none: `text`)]. `lines`: of the reason under the title.
        function homeWords(t, lines) {
            const more = lines > 0 ? 8 + 36 * lines : 0
            const reason = lines > 0 ? [["reason", 96, 118, 118 + 36 * lines, null, 4.5]] : []
            return [["title", 96, tc.heroInk, 110, null, 3],
                    ["Details", 250, 134 + more, 218 + more, t.glass, 4.5],
                    ["focused Details", 96, 134 + more, 218 + more, t.focusFill, 4.5],
                    ["row title", 120, 242 + more, 302 + more, null, 4.5],
                    ["focused row title", 96, 242 + more, 302 + more, t.focusFill, 4.5]].concat(reason)
        }
        // Where the hero fades out in the rows, the row's title is all there is; the bed keeps its top line 134 above it.
        function homeRowTitle(t) {
            return [["row title alone", 120, 134, 194, null, 4.5], ["focused row title alone", 96, 134, 194, t.focusFill, 4.5]]
        }
        // The launch splash (RUY-2228): the title on up to two lines, the status line, the detail of a stuck close and its focused
        // button. The bed's top line is `titleLead` over the block's tallest state, so what stands lower only reads better.
        function splashWords(t) {
            return [["title", 96, tc.heroInk, 220, null, 3], ["status line", 96, 98, 260, null, 4.5],
                    ["detail", 96, 136, 300, null, 4.5, t.textDim], ["focused button", 96, 190, 440, t.focusFill, 4.5]]
        }
        // The ground of the lowest contrast of `ink` in a box, `groundAt(x, y)` over all of it. Across, the shades only get weaker to
        // the right, so its two ends and its middle are enough; down, the ramps are straight: every 24, and both edges.
        function lowestIn(ink, from, right, top, foot, groundAt) {
            let least = null
            let low = 22
            for (const x of [right, (from + right) / 2, from]) {
                for (let y = top; ; y = Math.min(y + 24, foot)) {
                    const ground = groundAt(x, y), ratio = ThemeMath.contrast(ink, ground)
                    if (ratio < low) {
                        low = ratio
                        least = ground
                    }
                    if (y >= foot)
                        break
                }
            }
            return { low: low, ground: least }
        }
        function lowest(found) { return found.reduce((a, b) => b.low < a.low ? b : a).ground }
        // The ground of the lowest contrast in one box, whatever the length of the text.
        // `lead`: how far the bed's top line is over the place's own.
        function homeWorst(t, art, top, lead, box) {
            // 1056 is the longest title at 100 %; from 125 % on it ends at 1152, with 10 % overscan at 1248.
            return lowest([400, 600, 800, 1056, 1152, 1248].filter(right => right >= box[1]).map(right =>
                lowestIn(box[6] ?? t.text, box[1], right, box[2], box[3], (x, y) =>
                    ThemeMath.over(box[4] ?? Qt.rgba(0, 0, 0, 0), ThemeMath.homeShaded(t, art, x / 1920, (top + y) / 1080, right / 1920, y + lead)))))
        }
        function homeRows(rows, t, ends) {
            const lead = ThemeMath.homeArt.titleLead
            const places = [["at rest", 428, homeWords(t, 0), lead], ["at rest with two lines of reason", 348, homeWords(t, 2), lead],
                            ["in the rows", 214, homeWords(t, 0), lead], ["in the rows with a line of reason", 170, homeWords(t, 1), lead],
                            ["in the rows at 125 %", 180, homeRowTitle(t), 0], ["in the rows at 150 %", 94, homeRowTitle(t), 0]]
            shadedRows(rows, t, ends, "Home's ", places)
            // The splash at 100 % and at 200 %, where a title on two lines starts near the top of the screen.
            shadedRows(rows, t, ends, "The launch splash's ", [["at 100 %", 600, splashWords(t), lead], ["at 200 %", 20, splashWords(t), lead]])
        }
        // A row for each box of each place: [where, its line's y, boxes, how far the bed starts over that line].
        function shadedRows(rows, t, ends, whose, places) {
            for (const [name, art] of ends) {
                for (const [where, top, boxes, lead] of places) {
                    for (const box of boxes)
                        row(rows, whose + box[0] + " " + where + " over " + name + " art", box[6] ?? t.text, homeWorst(t, art, top, lead, box), box[5])
                }
            }
        }

        // Every measured pair of a theme (a snapshot object: Themes.snapshot(set) or a fixture).
        function rowsOf(t) {
            const rows = []
            const tint = t.defaultTint
            const samples = backdropSamples(t, tint)

            for (let i = 0; i < samples.strict.length; ++i) {
                const s = samples.strict[i]
                for (const [name, fill] of [["glass", t.glass], ["glassStrong", t.glassStrong]]) {
                    const g = ThemeMath.over(fill, s)
                    row(rows, "text on " + name + " over backdrop " + i, t.text, g, 4.5)
                    row(rows, "ring on " + name + " over backdrop " + i, t.focusRing, g, 3)
                }
                row(rows, "ring on backdrop " + i, t.focusRing, s, 3)
            }
            // A Settings peek row (T-190) is the whole row at `peekOpacity` over the backdrop: its text
            // pixel is `text` at that alpha over the backdrop, the glass beside it is the glass at that
            // alpha. Row labels are body text (30 px at the 1080p design size: large text), so the floor
            // is 3:1 over the gradient and each blob. The blob overlap is only held to 2:1 (04 §7): the dim
            // cue cannot also reach 3:1 there on the bright dark themes, and the row is whole once focused.
            const all = samples.strict.concat([samples.overlap])
            for (let i = 0; i < all.length; ++i)
                row(rows, "text in a peek row over backdrop " + i, peekText(t, all[i]), peekGlass(t, all[i]),
                    i === all.length - 1 ? 2 : 3)
            row(rows, "text on glass in the blob overlap", t.text, ThemeMath.over(t.glass, samples.overlap), 3)
            row(rows, "ring on glass in the blob overlap", t.focusRing, ThemeMath.over(t.glass, samples.overlap), 3)

            // Control states (RUY-512, 04 §5 "Setting row kinds", §7): the parts that show a control's state are
            // outlines and fills in `text` or `primaryFill`, never glass on glass. The switch and slider outline
            // (`text`) on the row's glass and on the focused row (`focusFill` over that glass, the pessimistic
            // stack); the choice arrow (`text`) on its `selectedFill` circle over the focused row; a fact's `text`
            // on the bare backdrop (no pill): 4.5 on the strict samples, 3 in the blob overlap (large text, as
            // the peek row); the on-switch knob (`onPrimary`) on `primaryFill`.
            // The outline and the arrow are held on the strict samples (the gradient and each blob); in the blob
            // overlap the stacked focused row reaches only 2.3 to 2.8:1 (04 §7).
            for (let i = 0; i < all.length; ++i) {
                if (i < samples.strict.length) {
                    const base = ThemeMath.over(t.glass, all[i])
                    const focused = ThemeMath.over(t.focusFill, base)
                    row(rows, "switch and slider outline on glass over backdrop " + i, t.text, base, 3)
                    row(rows, "switch and slider outline on a focused row over backdrop " + i, t.text, focused, 3)
                    row(rows, "choice arrow on selectedFill in a focused row over backdrop " + i, t.text,
                        ThemeMath.over(t.selectedFill, focused), 3)
                }
                // This game can with the focus (what an update adds): large text, 3; measured 3.0 on Dreamglass's highlight blob.
                if (i < samples.strict.length)
                    row(rows, "warningText on a focused block over backdrop " + i, t.warningText, ThemeMath.over(t.focusFill, all[i]), 3)
                row(rows, "fact text on the bare backdrop " + i, t.text, all[i], i === all.length - 1 ? 3 : 4.5)
                // A notification on the bell's page (04 §5.5): its texts and the pin on the row's glass and with the focus.
                if (i < samples.strict.length) {
                    for (const [name, ground] of [["glass", ThemeMath.over(t.glass, all[i])], ["focusFill", ThemeMath.over(t.focusFill, all[i])]]) {
                        notificationRows(rows, t, name + " over backdrop " + i, ground)
                    }
                }
            }
            row(rows, "on-switch knob (onPrimary) on primaryFill", t.onPrimary, t.primaryFill, 3)

            row(rows, "text on background", t.text, t.background, 4.5)
            row(rows, "textDim on background", t.textDim, t.background, 4.5)
            row(rows, "text on panel", t.text, t.panel, 4.5)
            row(rows, "textDim on panel", t.textDim, t.panel, 4.5)
            row(rows, "ring on panel", t.focusRing, t.panel, 3)
            row(rows, "errorText on panel", t.errorText, t.panel, 4.5)
            row(rows, "warningText on panel", t.warningText, t.panel, 4.5)
            row(rows, "errorText on background", t.errorText, t.background, 4.5)
            row(rows, "warningText on background", t.warningText, t.background, 4.5)

            const ends = [["white", white], ["black", black]]
            for (let i = 0; i < ends.length; ++i) {
                const name = ends[i][0]
                const e = ends[i][1]
                const opaque = ThemeMath.over(t.glassOpaque, e)
                row(rows, "text on glassOpaque over " + name, t.text, opaque, 4.5)
                row(rows, "textDim on glassOpaque over " + name, t.textDim, opaque, 4.5)
                // The Hub's focused entry (04 section 5, RUY-363) lies on the panel's glassOpaque: its text
                // on the focus fill. (The retired quick tiles also held `selectedFill` here; no tile is left.)
                row(rows, "text on focusFill on the Hub panel over " + name, t.text, ThemeMath.over(t.focusFill, opaque), 4.5)
                // A notification on a panel.
                for (const [at, ground] of [["glass", ThemeMath.over(t.glass, opaque)], ["focusFill", ThemeMath.over(t.focusFill, opaque)]]) {
                    notificationRows(rows, t, at + " on a panel over " + name, ground)
                }
                row(rows, "text on scrim over " + name, t.text, ThemeMath.over(t.scrim, e), 4.5)
                row(rows, "ring on scrim over " + name, t.focusRing, ThemeMath.over(t.scrim, e), 3)
                row(rows, "text on scrimOverlay over " + name, t.text, ThemeMath.over(t.scrimOverlay, e), 4.5)
                row(rows, "text on heroScrim over " + name + " art", t.text, ThemeMath.over(t.heroScrim, e), 4.5)
                row(rows, "text on artCaptionFade over " + name + " art", t.text, ThemeMath.over(t.artCaptionFade, e), 4.5)
                const toast = ThemeMath.over(t.toastBackground, e)
                row(rows, "text on toast over " + name, t.text, toast, 4.5)
                for (const kind of ["toastInfo", "toastSuccess", "toastWarning", "toastError"])
                    row(rows, kind + " (icon) on toast over " + name, t[kind], toast, 3)
                row(rows, "textDim on toast over " + name, t.textDim, toast, 4.5)
                // The round badge (RUY-412): the status colour's glyph on its 18 % fill over the toast.
                for (const kind of ["toastInfo", "toastSuccess", "toastWarning", "toastError"]) {
                    const tone = t[kind]
                    row(rows, kind + " glyph on its badge fill over toast over " + name, tone,
                        ThemeMath.over(Qt.rgba(tone.r, tone.g, tone.b, Theme.badgeFillAlpha), toast), 3)
                }
            }

            row(rows, "onPrimary on primaryFill", t.onPrimary, t.primaryFill, 4.5)
            row(rows, "text on dangerFill", t.text, t.dangerFill, 4.5)
            // The ring of a primary button or the current nav pill sits outside it with a gap (PrimaryButton,
            // SectionNav), so it is measured against what surrounds it: glass over the ground.
            row(rows, "ring around primaryFill, on glass over the ground", t.focusRing, ThemeMath.over(t.glass, t.background), 3)
            // Badges: the kind colour on its own 18 % fill over the panel.
            for (const kind of ["toastInfo", "toastSuccess", "toastWarning"]) {
                const tone = t[kind]
                const fill = ThemeMath.over(Qt.rgba(tone.r, tone.g, tone.b, Theme.badgeFillAlpha), t.panel)
                row(rows, "badge " + kind + " on its fill", tone, fill, 4.5)
            }

            // A page's artwork (04 §5.16, RUY-2151). A block's text over the blurred copy under `pageArtVeil`, on the bare veil,
            // on glass and on a focus fill, and the ring; the floors are the spec's to its last digit (6.0, 4.8 and 7.0 there
            // are 5.95, 4.77 and 6.98).
            for (let i = 0; i < ends.length; ++i) {
                const veiled = ThemeMath.over(ThemeMath.pageArtVeil(t.background), ends[i][1])
                const where = " on the artwork's veil over " + ends[i][0]
                row(rows, "text" + where, t.text, veiled, 8.1)
                row(rows, "text on glass" + where, t.text, ThemeMath.over(t.glass, veiled), 5.9)
                row(rows, "text on focusFill" + where, t.text, ThemeMath.over(t.focusFill, veiled), 4.7)
                row(rows, "ring" + where, t.focusRing, veiled, 6.9)
            }
            // The header's text over the sharp artwork and its shade, at every point of the text column (its left edge to the text's
            // right end, short and long texts) and by height, however high its top line starts: from a title's highest ink (one row
            // higher on Linux than on Windows: 3.79 and 3.81 at 100 %), and
            // from 42 below its line down to the cover's bottom (y 702). At 376 the bed has its own place; for a higher top it rises.
            // Then the right ends of a larger UI size or safe area, up to the safe area's edge: the floors of 04 §7 for large and small text.
            const widths = [["", 408, [600, 900, 1248], 3.7, 5], [" and far right", 96, [1344, 1440, 1536, 1632, 1728, 1776, 1824], 3, 4.5]]
            for (const [i, textTop, wide] of [].concat(...[0, 1].map(i => [].concat(...[376, 341, 254, 200].map(y => widths.map(w => [i, y, w])))))) {
                for (const [top, foot, min] of [[textTop + tc.headerInk, textTop + 42, wide[3]], [textTop + 42, 702, wide[4]]]) {
                    const least = lowest(wide[2].map(right => lowestIn(t.text, wide[1], right, top, foot, (x, y) =>
                        ThemeMath.pageArtShaded(t, ends[i][1], x / 1920, 702 - y, right / 1920, 376 - textTop))))
                    row(rows, "text on the shaded artwork" + wide[0] + " from y " + top + ", its top at " + textTop + ", over " + ends[i][0], t.text, least, min)
                }
            }

            homeRows(rows, t, ends)
            // The names below the cards of Home's rows, right of the scrim and the bed (RUY-2229): their top is between y 650 (200 %,
            // 10 % safe area) and y 925 (100 %, no safe area). The name of a card that the edge cuts, or that waits while another
            // is moved, is dimmed as a peek row's label.
            for (const [name, art] of ends) {
                for (const y of [650, 710, 775, 830, 868, 925]) {
                    const ground = ThemeMath.homeShaded(t, art, 1, y / 1080, 0, 0, ThemeMath.homeRowsShade(t.artCaptionFade, y / 1080))
                    row(rows, "a card's name at y " + y + " over " + name + " art", t.text, ground, 4.5)
                    row(rows, "a dimmed card's name at y " + y + " over " + name + " art", faded(t.text, Theme.peekOpacity), ground, 3)
                }
            }

            // The line of a form sheet (04 §5.15), the `error` glyph in `errorText` and the sentence in `text`: on a
            // GlassSheet's fill, blurred over the backdrop or opaque, and the tint of its GlassLayers.
            const sheets = all.map((s, i) => ["over backdrop " + i, ThemeMath.over(t.glassStrong, s)]).concat([["that is opaque", t.glassOpaque]])
            for (const [where, fill] of sheets) {
                row(rows, "text on a glass sheet " + where, t.text, ThemeMath.over(t.glassTint, fill), 4.5)
                row(rows, "errorText glyph on a glass sheet " + where, t.errorText, ThemeMath.over(t.glassTint, fill), 3)
            }

            // A light theme claims any wallpaper: its glass text holds over pure white and black.
            if (t.lightness >= 0.5) {
                for (let i = 0; i < ends.length; ++i) {
                    const g = ThemeMath.over(t.glass, ends[i][1])
                    const gs = ThemeMath.over(t.glassStrong, ends[i][1])
                    row(rows, "text on glass over " + ends[i][0], t.text, g, 4.5)
                    row(rows, "text on glassStrong over " + ends[i][0], t.text, gs, 4.5)
                    row(rows, "ring on glass over " + ends[i][0], t.focusRing, g, 3)
                    row(rows, "text on glassTint over " + ends[i][0], t.text, ThemeMath.over(t.glassTint, ends[i][1]), 4.5)
                    row(rows, "text on a glass sheet over " + ends[i][0], t.text, ThemeMath.over(t.glassTint, gs), 4.5)
                    row(rows, "errorText glyph on a glass sheet over " + ends[i][0], t.errorText, ThemeMath.over(t.glassTint, gs), 3)
                }
            }
            return rows
        }

        function failures(t) {
            const out = []
            const rows = rowsOf(t)
            for (let i = 0; i < rows.length; ++i) {
                if (rows[i].ratio < rows[i].min)
                    out.push(rows[i].label + ": " + rows[i].ratio.toFixed(2) + " < " + rows[i].min)
            }
            return out
        }

        function test_every_theme_passes_the_gate_data() {
            return Themes.all.map(s => ({ tag: s.key, key: s.key }))
        }
        function test_every_theme_passes_the_gate(data) {
            const bad = failures(Themes.snapshot(Themes.byKey(data.key)))
            verify(bad.length === 0, data.key + " fails: " + bad.join("; "))
        }

        // T-190: the peek rows were drawn at 0.5 before; at that opacity the gate's peek rows fail on
        // the brightest dark theme, which is why peekOpacity is higher now (04 §3.1).
        function test_peek_rows_are_legible_at_the_token_but_not_at_the_old_value() {
            const aurora = Themes.snapshot(Themes.byKey("aurora"))
            const spot = backdropSamples(aurora, aurora.defaultTint).strict[2]     // the first blob over the gradient
            verify(ThemeMath.contrast(peekText(aurora, spot), peekGlass(aurora, spot)) >= 3)
            verify(ThemeMath.contrast(peekText(aurora, spot, 0.5), peekGlass(aurora, spot, 0.5)) < 3, "at 0.5")
            for (const s of Themes.all) {
                const t = Themes.snapshot(s)
                const ground = ThemeMath.contrast(peekText(t, t.background), peekGlass(t, t.background))
                verify(ground >= 4.5, s.key + ": a peek row on the plain ground: " + ground)
            }
        }

        // RUY-2180 (04 §4 "The ring on art"): whatever lies under the ring, the ring or its edge stands out from it at 3:1.
        // Contrast knows luminance only, so the greys from black to white are every colour a picture can have.
        function test_the_ring_on_art_stands_out_on_every_lightness_data() {
            return Themes.all.map(s => ({ tag: s.key, key: s.key }))
        }
        function test_the_ring_on_art_stands_out_on_every_lightness(data) {
            const ring = Themes.byKey(data.key).focusRing
            const edge = ThemeMath.ringEdge(ring, Theme.inkLight, Theme.inkDark)
            let least = 21
            let ringAlone = 21
            for (let i = 0; i <= 255; ++i) {
                const art = Qt.rgba(i / 255, i / 255, i / 255, 1)
                least = Math.min(least, Math.max(ThemeMath.contrast(ring, art), ThemeMath.contrast(edge, art)))
                ringAlone = Math.min(ringAlone, ThemeMath.contrast(ring, art))
            }
            verify(least >= 3, "the worst art: " + least.toFixed(2))
            verify(ringAlone < 1.5, "the ring alone is lost on some art: " + ringAlone.toFixed(2))
            verify(ThemeMath.contrast(ring, edge) >= 7, "the two are far apart")
        }

        // RUY-1910 (04 §5.6 "Systems"): a system tile with no game draws its art at `disabledOpacity` over the backdrop and
        // its count in `textDim` over the caption fade, at every hue a system's id gives. The count's glyphs lie 26 to 43 u
        // above the foot of the 150 u fade. 4.5:1 on the ground, the gradient and each blob; the blob overlap is the
        // pessimistic corner, held to the large-text floor like the rest of the gate (04 §7).
        function test_the_count_of_an_empty_system_tile_reads_data() {
            return Themes.all.map(s => ({ tag: s.key, key: s.key }))
        }
        function test_the_count_of_an_empty_system_tile_reads(data) {
            const t = Themes.snapshot(Themes.byKey(data.key))
            const samples = backdropSamples(t, t.defaultTint)
            for (const [grounds, floor] of [[samples.strict, 4.5], [[samples.overlap], 3]]) {
                let least = 21
                let where = ""
                for (let h = 0; h < 36; ++h) {
                    for (const [saturation, light] of [[0.55, t.artLightTop], [0.6, t.artLightBottom]]) {
                        const art = faded(ThemeMath.artColor(h / 36, saturation, light), Theme.disabledOpacity)
                        for (let g = 0; g < grounds.length; ++g) {
                            for (const above of [26, 43]) {
                                const fade = faded(t.artCaptionFade, t.artCaptionFade.a * (1 - above / 150))
                                const ratio = ThemeMath.contrast(t.textDim, ThemeMath.over(fade, ThemeMath.over(art, grounds[g])))
                                if (ratio < least) {
                                    least = ratio
                                    where = "hue " + h + "/36, ground " + g + ", " + above + " u"
                                }
                            }
                        }
                    }
                }
                verify(least >= floor, data.key + ": " + least.toFixed(2) + " at " + where)
            }
        }

        // What it is for names past the screen's foot too (a height that is not known yet): an alpha (RUY-2229).
        function test_the_rows_shade_is_always_an_alpha() {
            for (const key of Themes.keys) {
                const fade = Themes.snapshot(Themes.byKey(key)).artCaptionFade
                for (const names of [-1, 0, 0.55, 0.8, 1, 1.08, 2, 868]) {
                    const alpha = ThemeMath.homeRowsShade(fade, names)
                    verify(alpha >= 0 && alpha <= 1, key + " at " + names + ": " + alpha)
                }
                compare(ThemeMath.homeRowsShade(fade, 868), ThemeMath.homeRowsShade(fade, 1), "past the foot as at the foot")
            }
        }

        // What `lowestIn` stands on: from left to right the bed and both scrims only get weaker.
        function test_no_shade_gets_stronger_to_the_right() {
            const shades = [["Home's scrim", x => ThemeMath.homeScrimAt(Qt.rgba(0, 0, 0, 1), x)],
                            ["the game page's scrim", x => ThemeMath.pageScrimAt(Qt.rgba(0, 0, 0, 1), x)]]
            for (const right of [400, 1056, 1248, 1344, 1536, 1824])
                for (const below of [-60, 0, 120, 400])
                    shades.push(["the bed to " + right + ", " + below + " under its top", x => ThemeMath.textBedAt(x, right / 1920, below)])
            for (const [name, at] of shades) {
                for (let x = 8; x <= 1920; x += 8)
                    verify(at(x / 1920) <= at((x - 8) / 1920) + 1e-9, name + " at " + x)
                verify(at(0) > at(1), name + " is a ramp")
            }
        }

        function test_the_gate_measures_a_lot() {
            const rows = rowsOf(Themes.snapshot(Themes.byKey("dreamglass")))
            verify(rows.length >= 60, "rows: " + rows.length)
            const light = rowsOf(Themes.snapshot(Themes.byKey("daylight")))
            verify(light.length > rows.length, "a light theme adds the any-wallpaper rows")
        }

        // The self-check: the gate really fails. Dreamglass with dark text, then with a ring that
        // vanishes into the glass, then with a translucent panel colour: each must be caught.
        function test_gate_fails_a_bad_theme() {
            const good = Themes.snapshot(Themes.byKey("dreamglass"))
            compare(failures(good).length, 0)

            const darkText = Themes.snapshot(Themes.byKey("dreamglass"))
            darkText.text = Qt.color("#303848")
            verify(failures(darkText).length > 0, "dark text on a dark theme")

            const faintRing = Themes.snapshot(Themes.byKey("dreamglass"))
            faintRing.focusRing = Qt.color("#101626")
            verify(failures(faintRing).some(f => f.indexOf("ring") >= 0), "a ring that sits in the glass")

            // The control-state rows catch an arrow, an outline or a fact that sinks into its surface.
            const faintArrow = Themes.snapshot(Themes.byKey("dreamglass"))
            faintArrow.selectedFill = Qt.color("#e6ffffff")     // a near-white circle under white arrows
            verify(failures(faintArrow).some(f => f.indexOf("choice arrow") >= 0), "an arrow on a circle as light as itself")
            const faintOutline = Themes.snapshot(Themes.byKey("dreamglass"))
            faintOutline.focusFill = Qt.color("#d0ffffff")      // a focus fill that swallows the outline
            verify(failures(faintOutline).some(f => f.indexOf("outline") >= 0), "an outline on a focus fill as light as itself")
            const unreadableFact = Themes.snapshot(Themes.byKey("dreamglass"))
            unreadableFact.text = Qt.color("#586078")
            verify(failures(unreadableFact).some(f => f.indexOf("fact text") >= 0), "a fact's text on the bare backdrop")

            const paleGround = Themes.snapshot(Themes.byKey("dreamglass"))
            paleGround.background = Qt.color("#606880")         // a ground too light to veil or shade white artwork
            verify(failures(paleGround).some(f => f.indexOf("artwork's veil") >= 0), "text on a veil that is too light")
            verify(failures(paleGround).some(f => f.indexOf("shaded artwork") >= 0), "text on a bed that is too light")
            verify(failures(paleGround).some(f => f.indexOf("Home's") >= 0), "Home's words on it")

            const lightOnLight = Themes.snapshot(Themes.byKey("daylight"))
            lightOnLight.glass = Qt.color("#08ffffff")      // Daylight with its frosted glass nearly clear
            lightOnLight.text = Qt.color("#f2f4f8")         // ... and light text left over from a dark theme
            verify(failures(lightOnLight).length > 0, "light text on a light theme")
        }

        // The top bar's ink (RUY-1136, 04 §5.5): fixtures of the light behind the bar ({ high, low }: the bright and the
        // dark 2 % of the band ArtPalette.bandOf measures) and whether they are busy (neither ink reads at 4.5:1).
        readonly property var inkFixtures: [
            { name: "uniform black", band: { high: 0, low: 0 }, busy: false },
            { name: "uniform white", band: { high: 1, low: 1 }, busy: false },
            // Mid grey: the inks are not pure white and black, so no grey between 0.16 and 0.21 carries either at 4.5:1.
            { name: "mid grey 0.18", band: { high: 0.18, low: 0.18 }, busy: true },
            { name: "light sky", band: { high: 0.85, low: 0.45 }, busy: false },
            { name: "dark scene", band: { high: 0.06, low: 0.003 }, busy: false },
            { name: "bright and dark patches", band: { high: 0.9, low: 0.004 }, busy: true }
        ]
        // The ink colour of a pick, and the contrast against its worst case (the bright end for light ink, the dark end
        // for dark ink).
        function inkColor(pick) { return pick.ink === "light" ? Theme.inkLight : Theme.inkDark }
        function worstOf(pick, band) {
            return ThemeMath.contrast(inkColor(pick), ThemeMath.grey(pick.ink === "light" ? band.high : band.low))
        }
        function checkInk(where, band, busy) {
            const pick = ThemeMath.trayInk(band, "", Theme)
            const worst = worstOf(pick, band)
            if (busy === false || !pick.busy) {
                verify(!pick.busy, where + ": not busy")
                verify(worst >= 4.5, where + ": " + pick.ink + " ink at " + worst.toFixed(2))
            } else {
                verify(pick.busy, where + ": busy, the halo is on")
                verify(worst < 4.5, where + ": busy means under 4.5 (" + worst.toFixed(2) + ")")
            }
            return pick
        }

        function test_tray_ink_reads_over_the_fixtures() {
            for (const f of inkFixtures) {
                const pick = checkInk("tray over " + f.name, f.band, f.busy)
                compare(pick.busy, f.busy, f.name + " busy")
                // The nav's words lie on its glass pill (bandThroughGlass), in every theme: they read or carry the halo.
                for (const s of Themes.all) {
                    const t = Themes.snapshot(s)
                    checkInk("nav over " + f.name + " (" + s.key + ")", ThemeMath.bandThroughGlass(f.band, t.glassStrong))
                }
            }
        }

        // The low battery's number (large text, the 3 floor) is in the warning ink of the battery chips' own pick (each
        // item of the bar takes its ink from the art behind it, 04 §5.5; the chips' ink is asked with `warning` while a
        // chip is low): wherever that pick is not busy, the warning ink of the same pair reads at 3:1 against the same
        // worst case, else the halo is on. Over the fixtures and over every band of a 1/40 grid of (low, high), from
        // either ink chosen last. Red without `warning`: the text rule alone leaves bands where the text reads and the
        // warning ink does not (Daylight's dark warning brown needs a dark end of 0.38, its text 0.21).
        // One band of the warning gate: counts in `tally` the bands checked (not busy: the warning ink reads) and those
        // where the text rule alone reads but the warning ink does not.
        function checkWarningInk(where, band, current, tally) {
            const pick = ThemeMath.trayInk(band, current, Theme, true)
            const plain = ThemeMath.trayInk(band, current, Theme)
            const warning = pick.ink === "light" ? Theme.inkLightWarning : Theme.inkDarkWarning
            const c = ThemeMath.contrast(warning, ThemeMath.grey(pick.ink === "light" ? band.high : band.low))
            compare(pick.warningContrast.toFixed(3), c.toFixed(3), where + ": the pair's contrast")
            compare(pick.ink, plain.ink, where + ": the warning does not change the ink")
            if (!plain.busy && c < 3)
                ++tally.unflagged
            if (pick.busy)
                return
            verify(c >= 3, where + ": " + pick.ink + " warning ink at " + c.toFixed(2))
            ++tally.checked
        }
        function test_the_warning_ink_reads_by_the_same_rule() {
            const tally = { checked: 0, unflagged: 0 }
            for (const f of inkFixtures)
                checkWarningInk(f.name, f.band, "", tally)
            for (let hi = 0; hi <= 40; ++hi) {
                for (let lo = 0; lo <= hi; ++lo) {
                    const band = { high: hi / 40, low: lo / 40 }
                    for (const current of ["", "light", "dark"])
                        checkWarningInk("band " + JSON.stringify(band) + " from \"" + current + "\"", band, current, tally)
                }
            }
            verify(tally.checked > 500, "the warning ink reads over many bands: " + tally.checked)
            verify(tally.unflagged > 0, "without `warning` some band reads in text but not in the warning ink")
        }

        // Red without the rule: one fixed ink (either one, or the theme's own `text`) fails a fixture that is not busy.
        function test_a_fixed_ink_fails_without_the_rule() {
            const plain = inkFixtures.filter(f => !f.busy)
            const fails = ink => plain.some(f => Math.min(ThemeMath.contrast(ink, ThemeMath.grey(f.band.high)),
                                                          ThemeMath.contrast(ink, ThemeMath.grey(f.band.low))) < 4.5)
            verify(fails(Theme.inkLight), "light ink alone")
            verify(fails(Theme.inkDark), "dark ink alone")
            for (const s of Themes.all)
                verify(fails(Themes.snapshot(s).text), s.key + ": the theme's text alone")
        }

        // Pinned limits (04 §3.6, §7): what the gate does NOT promise, so a fix has to change the
        // spec too. A dark theme's glass is not legible over a bright wallpaper, and glassTint,
        // which exists for sheets over bright art, does not carry text on a dark theme.
        function test_known_limits() {
            const dream = Themes.snapshot(Themes.byKey("dreamglass"))
            const tinted = ThemeMath.contrast(dream.text, ThemeMath.over(dream.glassTint, white))
            verify(tinted < 4.5 && tinted > 2.0, "text on glassTint over white art (04 §3.6 says 2.5): " + tinted)
            for (const key of ["dreamglass", "midnight", "aurora", "ember"]) {
                const t = Themes.snapshot(Themes.byKey(key))
                const onWhite = ThemeMath.contrast(t.text, ThemeMath.over(t.glass, white))
                verify(onWhite < 4.5, key + ": text on glass over a white wallpaper is not claimed: " + onWhite)
            }
            // ... while Daylight does hold there (it is in the gate above).
            const day = Themes.snapshot(Themes.byKey("daylight"))
            verify(ThemeMath.contrast(day.text, ThemeMath.over(day.glass, white)) >= 4.5)
            verify(ThemeMath.contrast(day.text, ThemeMath.over(day.glass, black)) >= 4.5)
        }
    }
}
