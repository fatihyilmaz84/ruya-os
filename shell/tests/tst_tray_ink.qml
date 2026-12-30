import QtQuick
import QtTest
import RuyaShell

// The top bar's adaptive ink (RUY-1136, 04 §5.5; the shade it replaced was RUY-1117): ThemeMath.trayInk picks light or
// dark ink for each item of the top bar from the light of the art behind that item (ArtPalette measures it: the
// picture under the item's glyph box, in the same pass and cache as the glow's colours; the hero's left scrim counts), with hysteresis,
// and turns that item's glyph halo on over busy art. One TopBarInk per item (the nav's words through its glass
// `navInk`, the bell `bellInk`, the battery chips and "N more" `batteryInk`, the profile `profileInk`, the clock
// `clockInk`) follows what is behind the bar (the hero art on Home, the wallpaper on a page; the theme's `text` over its
// own Backdrop or art not measured yet), cross-faded over `tintMs`, at once under reduced motion. `shots` saves Home
// over a dark, a light, a busy hero (a white patch behind the clock) and one busy under the clock only, Dreamglass and
// Daylight, 1080p and 720p.
// Signs in as "Ada" (p2, no PIN) with controller keys.
Item {
    id: host
    width: 1920
    height: 1080

    Component {
        id: sizedShell
        Shell { version: "test"; focus: true }
    }

    SignalSpy { id: bandSpy; signalName: "bandChanged" }

    TestCase {
        id: tc
        name: "TrayInk"
        when: windowShown

        property Shell shell: null

        function find(name) { return findChild(tc.shell, name) }
        function path(name) { return artFixtures + "/" + name + ".png" }
        // The same picture under another cache key (not measured yet): a file URL (a Windows drive path needs three slashes).
        function fileUrl(name) { return path(name).startsWith("/") ? "file://" + path(name) : "file:///" + path(name) }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.reducedMotion = false
            DeviceSettings.theme = "dreamglass"
            DeviceSettings.wallpaper = ""
            DeviceSettings.effectsQuality = "balanced"
            TimeZone.mockSetNow(Date.UTC(2026, 0, 1, 20, 48))   // a new minute changes the clock's width, and it is measured again
        }

        function cleanup() {
            TimeZone.mockSetNow(-1)
            DeviceSettings.reducedMotion = false
            DeviceSettings.theme = "dreamglass"
            DeviceSettings.wallpaper = ""
            DeviceSettings.effectsQuality = "balanced"
            Theme.motionFactor = 0.1
            DeviceSettings.language = "en"
            Display.setUiScale(0)
            Batteries.mockReset()
            NotificationCentre.mockReset()
            Input.mockResetDevices()
        }

        function grey(lum) { return { high: lum, low: lum } }
        function pick(band, current) { return ThemeMath.trayInk(band, current ?? "", Theme) }

        // --- ThemeMath.trayInk ------------------------------------------------------------------------

        function test_the_inks_are_the_two_themes_text() {
            verify(Qt.colorEqual(Theme.inkLight, Themes.byKey("dreamglass").text))
            verify(Qt.colorEqual(Theme.inkDark, Themes.byKey("daylight").text))
            verify(Qt.colorEqual(Theme.inkLightWarning, Themes.byKey("dreamglass").warningText))
            verify(Qt.colorEqual(Theme.inkDarkWarning, Themes.byKey("daylight").warningText))
            compare(Theme.trayHaloAlpha, 0.6)
            compare(ThemeMath.trayInkHysteresis, 0.5)
            DeviceSettings.theme = "aurora"
            tryCompare(Theme, "mix", 1, 5000)
            verify(Qt.colorEqual(Theme.inkLight, Themes.byKey("dreamglass").text), "not themeable")
        }

        function test_the_rule_over_the_fixtures() {
            const black = pick(grey(0))
            compare(black.ink, "light", "uniform black: light ink")
            verify(!black.busy)
            const white = pick(grey(1))
            compare(white.ink, "dark", "uniform white: dark ink")
            verify(!white.busy)
            const sky = pick({ high: 0.85, low: 0.45 })
            compare(sky.ink, "dark", "a light sky: dark ink")
            verify(!sky.busy && sky.dark >= 4.5)
            const scene = pick({ high: 0.06, low: 0.003 })
            compare(scene.ink, "light", "a dark scene: light ink")
            verify(!scene.busy && scene.light >= 4.5)
            // Mid grey 0.18: neither ink reaches 4.5:1 (the inks are not pure white and black): busy, the higher one.
            const mid = pick(grey(0.18))
            verify(mid.light < 4.5 && mid.dark < 4.5, "mid grey: " + mid.light + " / " + mid.dark)
            verify(mid.busy, "mid grey is busy: the halo")
            compare(mid.ink, mid.light >= mid.dark ? "light" : "dark", "the higher worst case")
            // Bright and dark patches: busy, the halo.
            const patches = pick({ high: 0.9, low: 0.004 })
            verify(patches.busy)
            compare(patches.ink, patches.light >= patches.dark ? "light" : "dark")
            // Light ink first: where it reads, it is chosen however well dark ink would read.
            for (let i = 0; i <= 100; ++i) {
                const p = pick(grey(i / 100))
                if (p.light >= 4.5)
                    compare(p.ink, "light", "luminance " + i / 100)
                else if (p.dark >= 4.5)
                    compare(p.ink, "dark", "luminance " + i / 100)
                else
                    verify(p.busy, "luminance " + i / 100 + " is busy")
            }
        }

        // Black and white under one item: neither ink reads and their worst cases are as good as equal, so what most of the
        // ground is decides (RUY-2076), whatever was chosen last. An ink that reads, or a clear lead, wins as before.
        function test_a_near_tie_goes_to_the_larger_share() {
            for (const current of ["", "light", "dark"]) {
                compare(pick({ high: 1, low: 0, mid: 0 }, current).ink, "light", "mostly black, from " + current)
                compare(pick({ high: 1, low: 0, mid: 1 }, current).ink, "dark", "mostly white, from " + current)
                verify(pick({ high: 1, low: 0, mid: 0 }, current).busy, "and the halo")
            }
            compare(pick({ high: 0.25, low: 0, mid: 0 }).ink, "light", "a clear lead: the worst case")
            compare(pick({ high: 0.9, low: 0.12, mid: 0.12 }).ink, "dark", "a clear lead: the worst case, however dark the most of it")
            compare(pick({ high: 0.9, low: 0.4, mid: 0.4 }).ink, "dark", "dark ink reads")
            const glass = ThemeMath.bandThroughGlass({ high: 1, low: 0, mid: 0 }, Qt.rgba(1, 1, 1, 0.1))
            verify(glass.mid > 0 && glass.mid < 0.1, "the middle goes through the glass too: " + glass.mid)
            const under = ThemeMath.bandUnderFade({ high: 1, low: 0, mid: 1 }, Qt.rgba(0, 0, 0, 1), 0.8, 0.2)
            verify(under.mid > under.low && under.mid < under.high, "and under the scrim: " + JSON.stringify(under))
        }

        // Over the open Hub the tray stands on the scrim (RUY-2033, 04 §5.11): the theme's `text` and `warningText`, at once and with
        // no halo, whatever ink the page's picture asks for; that ink is back the moment the Hub has gone.
        function test_over_the_hub_the_ink_is_the_themes_text_data() {
            return [{ tag: "dreamglass, dark ink on the page", theme: "dreamglass", percent: 100, hero: "white", ink: "dark", halo: false },
                    { tag: "daylight, light ink and a halo on the page", theme: "daylight", percent: 200, hero: "clockbusy", ink: "light", halo: true }]
        }
        function test_over_the_hub_the_ink_is_the_themes_text(data) {
            DeviceSettings.theme = data.theme
            tryCompare(Theme, "lightness", data.theme === "daylight" ? 1 : 0, 3000)
            setUiSize(data.percent)
            Batteries.mockClear()
            Batteries.mockSet("pad-a", 8, "discharging", "controller", "Pad A")
            signIn()
            showHero(path(data.hero))
            settledOn(path(data.hero))
            const clock = find("clockInk")
            compare(clock.pick.ink, data.ink)
            compare(clock.halo, data.halo)
            const onPage = clock.color
            verify(!Qt.colorEqual(onPage, Theme.text), "the page's ink is the other one")
            Theme.motionFactor = 1.0                     // a fade between the inks would show
            keyClick(Qt.Key_HomePage)
            verify(find("systemPanel").visible)
            for (const name of ["clockInk", "profileInk", "batteryInk"]) {
                verify(Qt.colorEqual(find(name).color, Theme.text), name + " is `text` at once: " + find(name).color)
                verify(Qt.colorEqual(find(name).warningColor, Theme.warningText), name + " warns in `warningText`")
                verify(!find(name).halo, name + " has no halo")
            }
            verify(Qt.colorEqual(find("statusClock").color, Theme.text))
            // It reads whatever a game shows: the scrim over black and over white.
            const scrim = Theme.scrimOverlay
            for (const under of [0, 1]) {
                const mix = c => c * scrim.a + under * (1 - scrim.a)
                const ratio = ThemeMath.contrast(Theme.text, Qt.rgba(mix(scrim.r), mix(scrim.g), mix(scrim.b), 1))
                verify(ratio >= 4.5, "`text` on the scrim over " + (under ? "white" : "black") + ": " + ratio)
            }
            keyClick(Qt.Key_HomePage)
            tryVerify(() => !find("systemPanel").visible, 3000)
            verify(Qt.colorEqual(find("statusClock").color, onPage), "the page's ink again")
            compare(clock.halo, data.halo)
        }

        // At 200 % the clock is wide: a white strip runs under a part of it, the rest lies on black.
        function test_a_clock_mostly_on_black_is_light() {
            setUiSize(200)
            signIn()
            showHero(path("white"))
            settledOn(path("white"))
            const ink = find("clockInk")
            compare(ink.pick.ink, "dark")
            showHero(path("clockbusy"))
            settledOn(path("clockbusy"))
            verify(ink.band.high > 0.5 && ink.band.mid < 0.05, "a strip under a part of it: " + JSON.stringify(ink.band))
            compare(ink.pick.ink, "light")
            verify(ink.halo)
        }

        // Once chosen, the other ink wins only when its worst case beats the current one's by 0.5: no flip near the threshold.
        function test_hysteresis_keeps_the_ink_within_half_a_point() {
            const near = { high: 0.2, low: 0.17 }       // busy: dark ink is a little better than light
            const fresh = pick(near)
            compare(fresh.ink, "dark")
            verify(fresh.dark - fresh.light < 0.5 && fresh.dark > fresh.light, fresh.light + " / " + fresh.dark)
            const kept = pick(near, "light")
            compare(kept.ink, "light", "within 0.5 the current ink stays")
            verify(kept.busy, "and carries the halo")
            compare(pick(near, "dark").ink, "dark")
            // Far enough: it changes.
            compare(pick({ high: 0.25, low: 0.24 }, "light").ink, "dark", "dark ink reads, 0.5 better: it takes over")
            compare(pick(grey(0), "dark").ink, "light", "over black light ink takes over")
            compare(pick(grey(1), "light").ink, "dark")
            // Every current ink: the chosen one reads, or is never 0.5 or more worse than the other.
            for (let i = 0; i <= 100; ++i) {
                for (const current of ["light", "dark"]) {
                    const p = pick(grey(i / 100), current)
                    const mine = p.ink === "light" ? p.light : p.dark
                    const other = p.ink === "light" ? p.dark : p.light
                    verify(mine >= 4.5 || other < mine + 0.5, i / 100 + " from " + current + ": " + mine + " / " + other)
                }
            }
        }

        // The nav's words lie on its glass: the light through it (Daylight's frosted white glass over dark art reads dark).
        function test_the_band_through_the_nav_glass() {
            const day = Themes.snapshot(Themes.byKey("daylight"))
            const dark = ThemeMath.bandThroughGlass(grey(0), day.glassStrong)
            verify(dark.high > 0.3, "Daylight's glass over black is light: " + dark.high)
            compare(pick(dark).ink, "dark")
            const dream = Themes.snapshot(Themes.byKey("dreamglass"))
            const through = ThemeMath.bandThroughGlass({ high: 0.5, low: 0.5 }, dream.glassStrong)
            verify(through.high > 0.5, "the glass lightens the bright end")
            verify(through.low < through.high, "and the dark end is darkened by the blur's brightness: " + through.low)
            compare(ThemeMath.bandThroughGlass(grey(0), Qt.rgba(1, 1, 1, 0)).low, 0, "clear glass over black stays black")
        }

        // The wallpaper's band is measured under its dim layer (ThemeMath.bandUnder, RUY-1117; kept from tst_tray_shade).
        function test_a_dimmed_band() {
            const veiled = ThemeMath.bandUnder({ high: 1, low: 0 }, Qt.rgba(0, 0, 0, 1), 0.5)
            verify(veiled.high < 1 && veiled.high > 0.1, "a black veil at half darkens white: " + veiled.high)
            compare(veiled.low, 0, "and leaves black black")
            compare(ThemeMath.bandUnder({ high: 0.4, low: 0.2 }, Qt.rgba(0, 0, 0, 1), 0).high.toFixed(3), "0.400", "no veil, no change")
        }

        // --- ArtPalette.bandOf ------------------------------------------------------------------------

        readonly property real wide: 16 / 9     // the view's aspect: a 16:9 screen
        // The top fifth of the view unless `top` and `bottom` say otherwise (the fixtures' bands are drawn for it).
        function bandOf(source, aspect, from, to, top, bottom) {
            const a = aspect === undefined ? tc.wide : aspect
            tryVerify(() => ArtPalette.bandOf(source, a).ok === true, 5000, source + " is measured")
            return ArtPalette.bandOf(source, a, from ?? 0, to ?? 1, top ?? 0, bottom ?? 0.2)
        }

        // Under a y range of the view (RUY-2076): the sample rows (18 of them in 16:9, 60 px each at 1080p) by the same rule
        // as the columns. brighttop is white down to 0.333 of its height, belowbar from 0.167 on.
        function test_the_band_under_a_y_range() {
            const top = bandOf(path("brighttop"), tc.wide, 0, 1, 0.05, 0.12)
            verify(top.low > 0.9, "the white rows only: " + JSON.stringify(top))
            const below = bandOf(path("brighttop"), tc.wide, 0, 1, 0.5, 0.6)
            verify(below.high < 0.02, "the black rows only: " + JSON.stringify(below))
            const all = ArtPalette.bandOf(path("brighttop"), tc.wide)
            verify(all.high > 0.9 && all.low < 0.02, "without a box the whole picture: " + JSON.stringify(all))
            const glyphs = bandOf(path("belowbar"), tc.wide, 0, 1, 80 / 1080, 120 / 1080)
            verify(glyphs.high < 0.02, "the shape under the glyphs is not behind them: " + JSON.stringify(glyphs))
            verify(bandOf(path("belowbar"), tc.wide, 0, 1).high > 0.9, "the top fifth has it")
            // Touched by more than a glyph (1 % of the width, 19 px): under it; by less: not.
            verify(bandOf(path("belowbar"), tc.wide, 0, 1, 80 / 1080, 196 / 1080).high < 0.02, "touched by 16 px")
            verify(bandOf(path("belowbar"), tc.wide, 0, 1, 80 / 1080, 202 / 1080).high > 0.9, "touched by 22 px")
            // A square picture in a 16:9 view: the rows are those of the visible crop, its black ends at 0.144 of the view.
            verify(bandOf(path("squaredarktop"), tc.wide, 0, 1, 0.02, 0.1).high < 0.02)
            verify(bandOf(path("squaredarktop"), tc.wide, 0, 1, 0.2, 0.3).low > 0.9)
        }

        // Under an x range of the view (an item of the bar): the sample columns whose centres lie in it, at least the one
        // under its middle. clockstrip is white from sample column 29 of 32 (x 0.906 of the view) to the right edge.
        function test_the_band_under_an_x_range() {
            const source = path("clockstrip")
            const whole = bandOf(source)
            verify(whole.high > 0.9 && whole.low < 0.02, "the whole band has both: " + JSON.stringify(whole))
            compare(JSON.stringify(bandOf(source, tc.wide, 0, 1)), JSON.stringify(whole), "0..1 is the whole width")
            const left = bandOf(source, tc.wide, 0, 0.88)
            verify(left.high < 0.05, "left of the strip: black " + left.high)
            const strip = bandOf(source, tc.wide, 0.91, 0.95)
            verify(strip.low > 0.9, "on the strip: white " + strip.low)
            // A column only touched (here 28, 0.875..0.906, its centre at 0.890) is not under the range, unless the range
            // reaches into it by more than a glyph (1 % of the width, RUY-1159): then the item is over the edge.
            const touched = bandOf(source, tc.wide, 0.898, 0.95)
            verify(touched.low > 0.9, "column 28 is only touched, by 0.008: " + touched.low)
            const over = bandOf(source, tc.wide, 0.892, 0.95)
            verify(over.low < 0.02 && over.high > 0.9, "column 28 is touched by a glyph and more: " + JSON.stringify(over))
            // A range narrower than a column takes the one under its middle.
            verify(bandOf(source, tc.wide, 0.92, 0.921).low > 0.9, "inside column 29")
            verify(bandOf(source, tc.wide, 0.5, 0.5).high < 0.05, "a point in the black")
            // Under a crop the range is of what is on screen: a 4:3 view shows the middle of the 16:9 picture.
            verify(bandOf(source, 4 / 3, 0.9, 1).high < 0.05, "the strip is cut off in 4:3")
        }

        function test_the_top_band_is_measured() {
            const bright = bandOf(path("brighttop"))
            verify(bright.high > 0.9, "white at the top: " + bright.high)
            verify(bright.low > 0.5, "the band is the top only, the black below is not in it: " + bright.low)
            const dark = bandOf(path("darktop"))
            verify(dark.high < 0.02, "black at the top, however white below: " + dark.high)
            verify(dark.low <= dark.high)
            const white = bandOf(path("white"))
            verify(white.high > 0.8 && white.low > 0.7, "a white picture: " + white.low + " .. " + white.high)
            // A small bright patch (about 5 % of the band, where the clock is) counts: the 98th percentile, not the 90th.
            const patch = bandOf(path("darkpatch"))
            verify(patch.high > 0.3, "a bright patch behind the clock: " + patch.high)
            verify(patch.low < 0.02, "on black: " + patch.low)
        }

        // The hero and the wallpaper are a centred PreserveAspectCrop: the band is the top of what is on screen. A 2:3
        // cover dark over its top quarter and a square tile dark over its top 30 % show only white rows in a 16:9 view
        // (the cover) or white at the top of the band (the tile): the band is bright, not the off-screen black.
        function test_the_band_is_the_top_of_the_visible_crop() {
            const portrait = bandOf(path("portraitdarktop"))
            verify(portrait.high > 0.9, "a 2:3 cover in 16:9: its visible top is white: " + portrait.high)
            const whole = bandOf(path("portraitdarktop"), 0)
            verify(whole.high < 0.02, "uncropped, its top is the black: " + whole.high)
            const square = bandOf(path("squaredarktop"))
            verify(square.high > 0.9, "a square tile in 16:9: the band reaches into the white: " + square.high)
            verify(square.low < 0.02, "and the black at its top is in it too: " + square.low)
            verify(bandOf(path("squaredarktop"), 0).high < 0.02, "uncropped, its top 20 % is black")
            // A 16:9 picture in a 16:9 view is not cropped, and in a narrower view only its sides go.
            compare(bandOf(path("darktop")).high, bandOf(path("darktop"), 0).high)
            compare(bandOf(path("brighttop"), 4 / 3).high, bandOf(path("brighttop"), 0).high)
        }

        function test_one_decode_for_the_colours_and_the_band() {
            const source = fileUrl("brighttop")
            const before = ArtPalette.analysed
            compare(Object.keys(ArtPalette.bandOf(source, tc.wide)).length, 0, "not known yet")
            ArtPalette.colorsOf(source)
            tryVerify(() => ArtPalette.bandOf(source, tc.wide).ok === true, 5000)
            verify(ArtPalette.colorsOf(source).color !== undefined, "the colours came with it")
            wait(50)
            compare(ArtPalette.analysed, before + 1, "one picture, both measures: one analysis")
            for (let i = 0; i < 10; ++i)
                ArtPalette.bandOf(source, i % 3)
            wait(50)
            compare(ArtPalette.analysed, before + 1, "asking again does not decode again")
        }

        function test_an_unreadable_picture_has_no_band() {
            const missing = artFixtures + "/no-such-band.png"
            compare(Object.keys(ArtPalette.bandOf(missing, tc.wide)).length, 0)
            wait(150)
            compare(Object.keys(ArtPalette.bandOf(missing, tc.wide)).length, 0, "it stays unknown")
        }

        // --- the ink in the shell ---------------------------------------------------------------------

        function signIn(w, h, scenario) {
            Library.resetMockForTests(scenario ?? ("art:" + artFixtures))
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(sizedShell, host, { width: w ?? 1920, height: h ?? 1080 })
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            tryVerify(() => find("profileList").activeFocus, 2000, "picker has focus on start")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(Profiles, "activeProfile", "p2")
            tryVerify(() => find("homePlay").activeFocus, 2000, "Play takes focus after sign-in")
            tryVerify(() => Library.items.length === 10)
            // The shell has shown its own hero (the focused Recent item's picture): a test's hero is not replaced later.
            tryVerify(() => front().picture.length > 0, 2000, "the hero has its picture")
        }

        // The hero layer in front, and the hero showing a picture (the shell's own `heroArt.show`, as for a focused item).
        function front() { return find("heroArt").showB ? find("heroArtB") : find("heroArtA") }
        function showHero(picture) {
            find("heroArt").show({ id: "test:" + picture, title: "Hero", art: { hero: picture } })
            tryVerify(() => front().picture === picture, 5000, picture + " is in front")     // it waits for a fade that runs (RUY-2069)
        }
        // Every item's ink: the nav's words, the bell, the battery chips and "N more", the profile, the clock.
        readonly property var inks: ["navInk", "bellInk", "batteryInk", "profileInk", "clockInk"]
        // The bar's light is measured for `picture` and every ink has arrived where it heads.
        function settledOn(picture) {
            const light = find("barLight")
            const clock = find("clockInk")
            tryVerify(() => light.behind.source === picture && clock.band !== null, 5000,
                      picture + " is measured (behind " + light.behind.kind + " " + light.behind.source + ")")
            settled()
            return clock
        }
        function settled() {
            for (const name of tc.inks) {
                const ink = find(name)
                tryVerify(() => Qt.colorEqual(ink.color, ink.target) && Qt.colorEqual(ink.warningColor, ink.warningTarget),
                          5000, name + " has arrived")
            }
        }
        function same(a, b) { return Qt.colorEqual(a, b) }

        function test_the_ink_follows_the_hero() {
            Batteries.mockPopulate()             // the chips and "N more" in the tray
            signIn()
            const ink = find("clockInk")
            showHero(path("dark"))
            compare(find("barLight").behind.kind, "art")
            settledOn(path("dark"))
            compare(ink.pick.ink, "light", "a dark hero: light ink")
            verify(!ink.halo)
            compare(find("barLight").behind.aspect, front().width / front().height, "measured as drawn")
            // The clock's band is the art under the clock's own x range on screen.
            const clock = find("statusClock")
            const at = clock.mapToItem(tc.shell, 0, 0).x
            compare(ink.span.from.toFixed(4), (at / tc.shell.width).toFixed(4))
            compare(ink.span.to.toFixed(4), ((at + clock.width) / tc.shell.width).toFixed(4))
            compare(ink.span.top.toFixed(4), (clock.mapToItem(tc.shell, 0, 0).y / tc.shell.height).toFixed(4))
            compare(ink.span.bottom.toFixed(4), ((clock.mapToItem(tc.shell, 0, 0).y + clock.height) / tc.shell.height).toFixed(4))
            compare(JSON.stringify(ink.band), JSON.stringify(ArtPalette.bandOf(path("dark"), find("barLight").behind.aspect,
                                                                               ink.span.from, ink.span.to, ink.span.top, ink.span.bottom)))
            // Every glyph and word of the tray is in the ink.
            verify(same(find("activeProfileName").color, Theme.inkLight))
            verify(same(find("statusClock").color, Theme.inkLight))
            verify(same(find("playerChip_1").ring, Theme.inkLight), "the avatar's ring")
            verify(same(find("navLabel_games").color, Theme.inkLight), "a nav word at rest")
            verify(same(find("navIcon_notifications").color, Theme.inkLight), "the bell")
            showHero(path("white"))
            settledOn(path("white"))
            compare(ink.pick.ink, "dark", "a light hero: dark ink")
            verify(!ink.halo)
            verify(same(find("statusClock").color, Theme.inkDark))
            verify(same(find("navLabel_games").color, Theme.inkDark), "Dreamglass glass over white: dark ink")
            verify(same(find("bellBadge").border.color, find("bellInk").color), "the badge's outline in the bell's ink")
            const chip = find("batteryStatus").children.find(c => c.objectName.startsWith("batteryChip_"))
            verify(same(findChild(chip, "batteryKindIcon").color, Theme.inkDark), "a battery chip's glyph")
            verify(same(findChild(chip, "batteryPercent").color, chip.low ? Theme.inkDarkWarning : Theme.inkDark), "and its number")
            verify(same(findChild(find("batteryMore"), "batteryMoreLabel").color, Theme.inkDark), "\"N more\"")
            // The current and the focused pill keep their own colours.
            verify(same(find("navLabel_home").color, Theme.onPrimary), "the current pill")
            keyClick(Qt.Key_Up)
            tryVerify(() => find("sectionNav").activeFocus)
            keyClick(Qt.Key_Right)
            verify(same(find("navLabel_games").color, Theme.text), "the focused pill is its own surface")
            verify(same(find("navLabel_media").color, Theme.inkDark))
        }

        // The text layer of each item (the halo's layer) and the ink it follows.
        function layers() {
            return [["navPill_games", "navInk"], ["navPill_notifications", "bellInk"], ["batteryStatus", "batteryInk"],
                    ["profileGroup", "profileInk"], ["statusClock", "clockInk"]]
        }
        function checkHalos(where, busyInks) {
            for (const [item, name] of layers()) {
                const ink = find(name)
                compare(ink.halo, busyInks.includes(name), where + ": " + name + " halo " + JSON.stringify(ink.band))
                compare(find(item).layer.enabled, busyInks.includes(name), where + ": " + item + "'s halo layer")
            }
        }

        // Each item takes its ink from the art behind it (the lead, round 2): a white strip behind the clock on a black
        // hero gives the clock dark ink and every other item light ink, and no item is busy, so no halo anywhere (one
        // ink for the whole bar would be busy over this art).
        function test_each_item_reads_the_art_behind_it() {
            Batteries.mockPopulate()
            signIn()
            showHero(path("clockstrip"))
            settledOn(path("clockstrip"))
            compare(find("clockInk").pick.ink, "dark", "the clock over the white strip " + JSON.stringify(find("clockInk").band))
            verify(same(find("statusClock").color, Theme.inkDark))
            for (const name of ["navInk", "bellInk", "batteryInk", "profileInk"])
                compare(find(name).pick.ink, "light", name + " over black " + JSON.stringify(find(name).band))
            verify(same(find("activeProfileName").color, Theme.inkLight), "the name next to the clock")
            verify(same(find("navLabel_games").color, Theme.inkLight))
            checkHalos("a white strip behind the clock", [])
            const whole = ThemeMath.trayInk(find("barLight").bandAt(0, 1, find("clockInk").span.top, find("clockInk").span.bottom), "", Theme)
            verify(whole.busy, "one band for the whole bar would be busy here")
        }

        // The bell tab is an item of its own: a white strip under it only (through the glass) gives the bell dark ink
        // and the nav's words beside it light ink, the badge's outline in the bell's.
        function test_the_bell_reads_its_own_art() {
            signIn()
            NotificationCentre.post({ title: "Badge", kind: "info", source: "system" })
            tryVerify(() => find("bellBadge").visible, 2000, "the bell has its badge")
            showHero(path("bellstrip"))
            settledOn(path("bellstrip"))
            const bell = find("bellInk")
            const words = find("navInk")
            const column = 21.5 / 32                 // the strip's sample column's centre
            verify(bell.span.from < column && bell.span.to > column, "the bell is over the strip " + JSON.stringify(bell.span))
            verify(words.span.to < column, "the words are not " + JSON.stringify(words.span))
            compare(bell.pick.ink, "dark", "the bell over white through the glass " + JSON.stringify(bell.band))
            compare(words.pick.ink, "light", "the words over black through the glass " + JSON.stringify(words.band))
            verify(same(find("navIcon_notifications").color, Theme.inkDark), "the bell's glyph")
            verify(same(find("navLabel_store").color, Theme.inkLight), "the word beside it")
            verify(same(find("bellBadge").border.color, Theme.inkDark), "the badge's outline")
            checkHalos("a strip under the bell", [])
        }

        // The bell's ink is measured where the bell is drawn, left of the tray (RUY-1170), not where it sat in the nav: white
        // art under the nav's old last pill leaves the bell on light ink, and the bell's band is the strip's black.
        function test_the_bell_reads_the_art_under_its_new_place_only() {
            signIn()
            showHero(path("oldbellstrip"))
            settledOn(path("oldbellstrip"))
            const bell = find("bellInk")
            const column = 14.5 / 32
            verify(bell.span.from > column, "the bell is right of the old place " + JSON.stringify(bell.span))
            compare(bell.pick.ink, "light", "the bell over black through its glass " + JSON.stringify(bell.band))
            verify(same(find("navIcon_notifications").color, Theme.inkLight), "the bell's glyph")
            const glass = find("bellGlass")
            const pos = glass.mapToItem(tc.shell, 0, 0).x / tc.shell.width
            verify(Math.abs(pos - bell.span.from) < 0.01, "the span is under the bell's own glass: " + pos + " " + bell.span.from)
        }

        // Busy art under one item turns the halo on for that item only, in the other ink at trayHaloAlpha.
        function test_busy_art_turns_the_halo_on_for_its_item_only() {
            Batteries.mockPopulate()
            signIn()
            showHero(path("dark"))
            settledOn(path("dark"))
            checkHalos("a dark hero", [])
            showHero(path("clockbusy"))
            settledOn(path("clockbusy"))
            const ink = find("clockInk")
            verify(ink.pick.busy, "white over black under the clock: busy " + JSON.stringify(ink.band))
            checkHalos("busy under the clock", ["clockInk"])
            const other = ink.pick.ink === "light" ? Theme.inkDark : Theme.inkLight
            verify(same(Qt.rgba(ink.haloColor.r, ink.haloColor.g, ink.haloColor.b, 1), other), "in the other ink")
            compare(ink.haloColor.a.toFixed(2), Theme.trayHaloAlpha.toFixed(2), "at trayHaloAlpha")
            showHero(path("white"))
            settledOn(path("white"))
            // The left scrim fades out under the nav's words: their ground runs from dark to white, and one ink cannot read on both.
            checkHalos("a white hero", ["navInk"])
        }

        // The limit of one ink for the nav (04 §5.5): over all-white hero art its worst point, at the far left under the
        // current pill, is under 3:1, but every word without a surface of its own reads there at 3:1 or better.
        function test_every_nav_word_reads_over_white_data() { return [{ tag: "en" }, { tag: "tr" }] }
        function test_every_nav_word_reads_over_white(data) {
            DeviceSettings.language = data.tag
            signIn()
            showHero(path("brighttop"))
            settledOn(path("brighttop"))
            const ink = find("navInk")
            const nav = find("sectionNav")
            compare(nav.currentKey, "home")
            for (const key of ["games", "apps", "media", "store", "settings"]) {
                const pill = nav.pillOf(key)
                const at = pill.mapToItem(tc.shell, 0, 0)
                const band = ThemeMath.bandThroughGlass(ink.light.bandAt(at.x / tc.shell.width, (at.x + pill.width) / tc.shell.width,
                                                                         ink.span.top, ink.span.bottom), Theme.glassStrong)
                const worst = ThemeMath.trayInk(band, "", Theme)[ink.pick.ink]
                verify(worst >= 3, data.tag + " " + key + ": " + worst.toFixed(2) + " in " + ink.pick.ink)
            }
        }

        // The nav's items are measured at their glyphs' height, not at the pill's, at every UI size (RUY-2076): a pill reaches
        // further down, into art that is not behind the word.
        function test_the_nav_is_measured_at_its_glyphs() {
            signIn()
            showHero(path("dark"))
            settledOn(path("dark"))
            for (const size of [100, 125, 150, 200]) {
                setUiSize(size)
                for (const name of ["navInk", "bellInk"]) {
                    const ink = find(name)
                    tryVerify(() => Math.abs((ink.span.bottom - ink.span.top) * tc.shell.height - Theme.iconM * tc.shell.u) < 0.5, 2000,
                              name + " at " + size + ": " + (ink.span.bottom - ink.span.top) * tc.shell.height)
                    const middle = ink.under.mapToItem(tc.shell, 0, ink.under.height / 2).y
                    verify(Math.abs((ink.span.bottom + ink.span.top) / 2 * tc.shell.height - middle) < 0.5, name + ": in the pill's middle")
                    verify(ink.under.height > Theme.iconM * tc.shell.u + 1, "the pill is higher")
                }
            }
        }

        // A patch edge through an item makes it busy (RUY-1159): clockedge is white from sample column 30 of 32 (x 0.9375, 1800
        // px at 1080p), the clock is over 1724..1824 px, so its centre rule alone sees only black columns while its last
        // digit stands on white. The clock is busy, with the halo; every other item is as before.
        function test_an_item_over_a_patch_edge_is_busy() {
            Batteries.mockPopulate()
            signIn()
            showHero(path("clockedge"))
            settledOn(path("clockedge"))
            const ink = find("clockInk")
            verify(ink.span.from < 0.9375 && ink.span.to > 0.9375 + 0.01, "the edge runs through the clock " + JSON.stringify(ink.span))
            verify(ink.pick.busy, "black and white under the clock: busy " + JSON.stringify(ink.band))
            verify(ink.band.high > 0.9 && ink.band.low < 0.02, "its band has both ends " + JSON.stringify(ink.band))
            checkHalos("a patch edge through the clock", ["clockInk"])
            for (const name of ["navInk", "bellInk", "batteryInk", "profileInk"])
                compare(find(name).pick.ink, "light", name + " over black " + JSON.stringify(find(name).band))
        }

        // The pills that show their own surface (the current one, the focused one) carry no glyph halo, even over busy art
        // (RUY-1159, 04 §5.5): the halo belongs to the pills at rest.
        function test_a_current_or_focused_pill_has_no_halo() {
            signIn()
            showHero(path("navbusy"))
            settledOn(path("navbusy"))
            verify(find("navInk").halo, "busy art under the nav's words " + JSON.stringify(find("navInk").band))
            verify(find("navPill_games").layer.enabled, "a pill at rest has the halo")
            verify(find("navPill_settings").layer.enabled, "the gear at rest has it")
            verify(!find("navPill_home").layer.enabled, "the current pill has none")
            keyClick(Qt.Key_Up)
            tryVerify(() => find("sectionNav").activeFocus)
            keyClick(Qt.Key_Right)
            tryVerify(() => find("navPill_games").focused)
            verify(!find("navPill_games").layer.enabled, "the focused pill has none")
            verify(find("navPill_media").layer.enabled, "the pill beside it still has")
            verify(!find("navPill_home").layer.enabled, "and the current one still none")
        }

        // A low chip's number is in the warning ink of the chips' own pick: over a flat grey where dark ink reads and its
        // warning brown does not, the chips carry the halo while a chip is low, and only they.
        function test_a_low_chip_carries_the_halo_where_its_warning_ink_does_not_read() {
            Batteries.mockClear()
            Batteries.mockSet("pad-a", 62, "discharging", "controller", "Wireless Controller")
            signIn()
            showHero(path("greyflat"))
            settledOn(path("greyflat"))
            const ink = find("batteryInk")
            compare(ink.pick.ink, "dark", "dark ink over the grey " + JSON.stringify(ink.band))
            verify(!ink.warning, "no chip is low")
            checkHalos("no low chip", ["navInk"])        // the nav's words lie on the fading left scrim
            Batteries.mockSet("pad-a", 9, "discharging", "controller", "Wireless Controller")
            tryVerify(() => ink.warning, 2000, "the chip is low")
            verify(ink.pick.warningContrast < 3, "the warning brown over the grey: " + ink.pick.warningContrast)
            compare(ink.pick.ink, "dark", "the same ink")
            checkHalos("a low chip", ["navInk", "batteryInk"])
            const chip = find("batteryChip_pad-a")
            verify(same(findChild(chip, "batteryPercent").color, Theme.inkDarkWarning), "its number in the warning ink")
            Batteries.mockSet("pad-a", 62, "discharging", "controller", "Wireless Controller")
            tryVerify(() => !ink.warning, 2000)
            checkHalos("charged again", ["navInk"])
        }

        // Daylight's nav glass is frosted white: over a dark hero the tray reads light, the nav's words dark.
        function test_the_nav_reads_through_its_glass() {
            DeviceSettings.theme = "daylight"
            signIn()
            tryCompare(Theme, "mix", 1, 5000)
            showHero(path("dark"))
            settledOn(path("dark"))
            compare(find("clockInk").pick.ink, "light")
            compare(find("navInk").pick.ink, "dark", "the words on the white glass")
            compare(find("bellInk").pick.ink, "dark", "the bell on the white glass")
            verify(same(find("navLabel_games").color, Theme.inkDark))
            verify(same(find("statusClock").color, Theme.inkLight))
        }

        // Without blur (Performance) the nav's pill is `glassOpaque`, a known ground: its words are the theme's text.
        function test_the_nav_on_opaque_glass_takes_the_theme_text() {
            signIn()
            showHero(path("white"))
            settledOn(path("white"))
            verify(same(find("navLabel_games").color, Theme.inkDark), "over white through the clear glass: dark ink")
            DeviceSettings.effectsQuality = "performance"
            compare(find("navInk").band, null)
            settled()
            verify(same(find("navLabel_games").color, Theme.text), "on glassOpaque: the theme's text")
            verify(same(find("statusClock").color, Theme.inkDark), "the tray still follows the art")
        }

        function test_unknown_art_takes_the_theme_text_then_its_ink() {
            signIn()
            const ink = find("clockInk")
            showHero(path("dark"))
            settledOn(path("dark"))
            tryCompare(find("heroArt"), "fading", false)     // else the next picture waits for the fade, and may be measured first
            const fresh = fileUrl("white")       // a picture not measured yet
            showHero(fresh)
            compare(ink.band, null, "not measured yet")
            verify(same(ink.target, Theme.text), "the theme's text while it is unknown")
            tryVerify(() => ink.pick !== null && ink.pick.ink === "dark", 5000, "then the measured ink")
            // A picture that cannot be read keeps the theme's text.
            showHero(artFixtures + "/no-such-hero.png")
            wait(150)
            compare(ink.band, null)
            verify(same(ink.target, Theme.text), "unreadable art: the theme's text")
            // An item without a picture is drawn as its placeholder: never measured.
            find("heroArt").show({ id: "test:none", title: "None", art: {} })
            tryVerify(() => front().appId === "test:none", 5000)
            compare(find("barLight").behind.kind, "unknown")
            verify(same(ink.target, Theme.text))
            verify(!ink.halo)
        }

        // Every ink over art where only something under the glyphs is bright (RUY-2076): light, readable, no halo.
        function checkAllLight(where) {
            for (const name of tc.inks) {
                const ink = find(name)
                verify(!ink.pick.busy && ink.pick.light >= 4.5, where + ": " + name + " " + JSON.stringify([ink.span, ink.band, ink.pick]))
                compare(ink.pick.ink, "light", where + ": " + name)
            }
        }
        function setUiSize(percent) {
            Display.setUiScale(percent)
            tryCompare(Theme, "uiScale", percent / 100)
        }

        // Only what is behind an item's own glyphs counts, at 100 % and 125 % UI size: a bright shape just under the bar leaves
        // every item on light ink. `playhero` is the picture of the two shots that showed the fault (a bright disc from 140 u).
        function test_a_bright_shape_under_the_glyphs_does_not_count_data() {
            return [{ tag: "100", size: 100, art: ["belowbar", "playhero"] }, { tag: "125", size: 125, art: ["belowbar"] }]
        }
        function test_a_bright_shape_under_the_glyphs_does_not_count(data) {
            setUiSize(data.size)
            Batteries.mockPopulate()
            signIn()
            for (const art of data.art) {
                showHero(path(art))
                settledOn(path(art))
                checkAllLight(art)
            }
        }

        // The hero art is measured under its left scrim, as it is drawn: over bright teal the nav's words, which lie on the
        // scrim, are light (with the halo: at their right end the scrim is weak), and the clock, right of it, is dark. The wallpaper on Home lies under it too, on a page it does not.
        function test_the_left_scrim_counts() {
            signIn()
            showHero(path("tealflat"))
            settledOn(path("tealflat"))
            const words = find("navInk")
            compare(words.pick.ink, "light", "the words over the scrim " + JSON.stringify([words.band, words.pick]))
            verify(words.pick.light > words.pick.dark + 1)
            verify(words.halo)
            compare(find("clockInk").pick.ink, "dark", "the clock over the bare teal")
            const light = find("barLight")
            const span = words.span
            const raw = ArtPalette.bandOf(path("tealflat"), light.behind.aspect, span.from, span.to, span.top, span.bottom)
            const drawn = light.bandAt(span.from, span.to, span.top, span.bottom)
            const at = x => ThemeMath.bandUnder(raw, Theme.heroScrim, light.scrimAt(x))
            compare(drawn.high.toFixed(4), at(span.to).high.toFixed(4), "the bright end where the scrim is weakest")
            compare(drawn.low.toFixed(4), at(span.from).low.toFixed(4), "the dark end where it is strongest")
            compare([light.scrimAt(0.75), light.scrimAt(0.9)], [0, 0])
        }

        // With the rows up the bed under Home's words reaches the bar (RUY-2218): the nav's words are over it too, the clock,
        // right of it, is not. At rest it lies below the bar. That the pixels are this sum: tst_home_bed, in `dev.ps1 shots`.
        function test_the_bed_counts_with_the_rows_up() {
            signIn()
            showHero(path("tealflat"))
            settledOn(path("tealflat"))
            const words = find("navInk"), light = find("barLight"), bed = find("homeBed")
            const under = (x, y) => light.bedAt(x, y)
            compare(under(words.span.from, words.span.bottom), 0, "at rest")
            find("homeColumn").enter()
            tryVerify(() => find("homeColumn").lift === 1)
            showHero(path("tealflat"))
            settledOn(path("tealflat"))
            const span = words.span
            verify(under(span.from, span.bottom) > 0.1, "in the rows: " + under(span.from, span.bottom))
            compare(under(find("clockInk").span.from, find("clockInk").span.bottom), 0)
            fuzzyCompare(under(span.from, span.bottom),
                         ThemeMath.textBedAt(span.from, bed.textRight / tc.shell.width, (span.bottom * tc.shell.height - bed.textTop) / tc.shell.u), 0.0001,
                         "where it is drawn")
            const raw = ArtPalette.bandOf(path("tealflat"), light.behind.aspect, span.from, span.to, span.top, span.bottom)
            const scrimmed = x => ThemeMath.bandUnder(raw, Theme.heroScrim, light.scrimAt(x))
            const drawn = light.bandAt(span.from, span.to, span.top, span.bottom)
            const last = ThemeMath.bandUnder(scrimmed(span.to), Theme.background, under(span.to, span.top))
            const first = ThemeMath.bandUnder(scrimmed(span.from), Theme.background, under(span.from, span.bottom))
            compare(drawn.high.toFixed(4), last.high.toFixed(4), "the bright end where both are weakest")
            compare(drawn.low.toFixed(4), first.low.toFixed(4), "the dark end where both are strongest")
        }

        // `scrimAt` is the scrim the hero draws: the pixels over white, above the bar.
        function test_the_scrim_measured_is_the_scrim_drawn() {
            signIn()
            showHero(path("brighttop"))
            settledOn(path("brighttop"))
            tryVerify(() => front().opacity === 1)
            const image = grabImage(tc.shell)
            for (const x of [0.1, 0.4, 0.6, 0.9]) {
                const px = Math.round(x * tc.shell.width)
                const want = ThemeMath.over(Qt.alpha(Theme.heroScrim, find("barLight").scrimAt(x)), Qt.rgba(1, 1, 1, 1))
                const got = image.pixel(px, 12)
                verify(Math.abs(got.r - want.r) < 0.03, "at " + x + ": drawn " + got.r + ", measured " + want.r)
            }
        }

        // The light is measured at rest: neither Home's scroll nor a hero's fade measures again on every frame.
        function test_nothing_is_measured_per_frame() {
            Theme.motionFactor = 1.0        // the subject is what happens while things move
            signIn()
            showHero(path("dark"))
            settledOn(path("dark"))
            tryVerify(() => front().opacity === 1)
            for (const name of ["navInk", "clockInk"]) {
                bandSpy.target = null
                bandSpy.target = find(name)
                bandSpy.clear()
                const picture = front().picture
                find("homeColumn").enter()
                tryVerify(() => find("homeColumn").lift === 1, 3000, "the rows are up")
                find("heroBlock").focusFirst()
                tryVerify(() => find("homeColumn").lift === 0, 3000, "and down again")
                compare(front().picture, picture)
                // Under the nav's words the bed (RUY-2218) is there in the rows and not at rest: once a way, at its new place.
                compare(bandSpy.count, name === "navInk" ? 2 : 0, name + ": the scroll measures nothing on its way")
                bandSpy.clear()
                showHero(path(name === "navInk" ? "white" : "dark"))
                tryVerify(() => front().opacity === 1 && find("clockInk").band !== null, 3000)
                verify(bandSpy.count <= 3, name + ": a new hero is measured once it is known, not per frame: " + bandSpy.count)
                settledOn(front().picture)
            }
        }

        function openPage() {
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "games")
        }

        function test_a_page_takes_the_theme_text_or_the_wallpaper() {
            signIn()
            const ink = find("clockInk")
            showHero(path("white"))
            settledOn(path("white"))
            openPage()
            compare(find("barLight").behind.kind, "backdrop", "a page without a wallpaper: the Backdrop")
            compare(ink.band, null, "the theme's own ground")
            settled()
            verify(same(find("statusClock").color, Theme.text))
            DeviceSettings.wallpaper = "daybreak"
            tryVerify(() => find("wallpaperLayer").has, 5000, "the wallpaper shows")
            const light = find("barLight")
            compare(light.behind.kind, "wallpaper")
            compare(light.behind.source, find("wallpaperLayer").target)
            tryVerify(() => ink.band !== null, 5000, "the wallpaper is measured")
            compare(light.behind.aspect, find("wallpaperLayer").width / find("wallpaperLayer").height)
            const raw = ArtPalette.bandOf(find("wallpaperLayer").target, light.behind.aspect, ink.span.from, ink.span.to, ink.span.top, ink.span.bottom)
            const dimmed = ThemeMath.bandUnder(raw, Theme.background, find("wallpaperLayer").effectiveDim)
            compare(JSON.stringify(ink.band), JSON.stringify(dimmed), "the wallpaper under the clock, under its dim")
            compare(ink.pick.ink, ThemeMath.trayInk(dimmed, "", Theme).ink)
            verify(dimmed.high <= raw.high, "the dim only darkens")
        }

        function test_changes_cross_fade_over_tintMs_and_jump_under_reduced_motion() {
            Theme.motionFactor = 1.0     // the subject is the duration
            signIn()
            const ink = find("clockInk")
            showHero(path("dark"))
            settledOn(path("dark"))
            verify(same(ink.color, Theme.inkLight))
            showHero(path("white"))
            tryVerify(() => ink.pick !== null && ink.pick.ink === "dark", 5000)
            verify(!same(ink.color, Theme.inkDark), "it does not jump")
            tryVerify(() => !same(ink.color, Theme.inkLight) && !same(ink.color, Theme.inkDark), 1000, "it moves between the inks")
            tryVerify(() => same(ink.color, Theme.inkDark), Theme.tintMs + 1000, "and arrives")

            DeviceSettings.reducedMotion = true
            compare(Theme.tintMs, 0)
            showHero(path("dark"))
            tryVerify(() => ink.pick !== null && ink.pick.ink === "light", 5000)
            verify(same(ink.color, Theme.inkLight), "under reduced motion it jumps")
            showHero(path("white"))
            tryVerify(() => ink.pick !== null && ink.pick.ink === "dark", 5000)
            verify(same(ink.color, Theme.inkDark), "both ways")
        }

        // A held player's letter is in the tray's ink, as its ring is, over either art (RUY-2508).
        function test_a_held_players_letter_takes_the_trays_ink() {
            DeviceSettings.theme = "daylight"
            tryCompare(Theme, "mix", 1, 5000)
            signIn()
            holdPlayer1()
            const letter = () => findChild(find("playerChip_1"), "personInitial")
            showHero(path("dark"))
            settledOn(path("dark"))
            tryVerify(() => same(letter().color, Theme.inkLight), 2000, "dark art: the light ink, not Daylight's text")
            showHero(path("white"))
            settledOn(path("white"))
            tryVerify(() => same(letter().color, Theme.inkDark), 2000, "light art: the dark ink")
        }

        // Player 1's pad goes and its seat is held.
        function holdPlayer1() {
            const pad = "usb-045e-0b12-8e01c2d4a9f3"
            Input.mockSeatHoldMs(60000)
            Input.joinPlayer(pad, "p2")
            tryVerify(() => Input.players.some(s => s.slot === 1 && s.device_id === pad), 2000, "player 1 is on the pad")
            Input.mockRemoveDevice(pad)
            tryVerify(() => Input.players.some(s => s.slot === 1 && s.held === true), 2000, "the seat is held")
        }

        // --- screenshots ------------------------------------------------------------------------------

        function test_zz_screenshots_data() {
            const rows = []
            for (const theme of ["dreamglass", "daylight"])
                for (const size of [[1920, 1080, "1080"], [1280, 720, "720"]])
                    rows.push({ tag: theme + "-" + size[2], theme: theme, w: size[0], h: size[1], size: size[2] })
            rows.push({ tag: "dreamglass-1080-tr", theme: "dreamglass", w: 1920, h: 1080, size: "1080-tr", lang: "tr" })
            rows.push({ tag: "dreamglass-200-tr", theme: "dreamglass", w: 1920, h: 1080, size: "200-tr", lang: "tr", ui: 200 })
            return rows
        }
        function test_zz_screenshots(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            DeviceSettings.reducedMotion = true
            DeviceSettings.theme = data.theme
            DeviceSettings.language = data.lang ?? "en"
            if (data.ui)
                setUiSize(data.ui)
            Batteries.mockPopulate()
            signIn(data.w, data.h)
            tryCompare(Theme, "mix", 1, 5000, "the theme has finished fading")
            for (const hero of [["dark", path("dark")], ["light", path("white")], ["busy", path("darkpatch")],
                                ["halo", path("clockbusy")], ["below", path("playhero")], ["teal", path("tealflat")]]) {
                showHero(hero[1])
                settledOn(hero[1])
                wait(500)
                grabImage(tc.shell).save(shotsDir + "/trayink-" + data.theme + "-" + data.size + "-" + hero[0] + ".png")
            }
            // A held player over dark art (RUY-2508): the letter in the tray's ink.
            holdPlayer1()
            showHero(path("dark"))
            settledOn(path("dark"))
            wait(500)
            grabImage(tc.shell).save(shotsDir + "/trayink-" + data.theme + "-" + data.size + "-held.png")
        }
    }
}
