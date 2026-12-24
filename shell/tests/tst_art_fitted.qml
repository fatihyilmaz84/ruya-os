import QtQuick
import QtTest
import RuyaShell

// AppArt fits a picture much narrower than itself (RUY-1823, 04 §5.4): a ROM's 683 x 1024 portrait cover on a 16:9
// surface is drawn whole on a ground of its own colour, never cropped to its middle 37.5 % and upscaled; a 1920 x 1080
// and a 4:3 picture stay cropped. The unit tests run AppArt itself on fixture pictures (tst_main.cpp writes them) and
// assert properties, never pixels; the surface tests and the screenshots (dev.ps1 shots, 1080 and 720, EN and TR) use
// the mock library's `romart:<dir>` ROM entry on the hero, the game page, the launch splash and the screen saver. A cover
// card never fits a picture: it always fills (RUY-1954, 04 §5.9), on the card itself and in the Games grid. Signs in as
// "Ada" (p2).
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: artComponent
        AppArt { u: 1; width: 320; height: 180; appId: "rom:fit"; appName: "Ashen Odyssey" }
    }
    Component {
        id: coverComponent
        CoverCard { itemId: "rom:fit"; title: "Ashen Odyssey" }
    }
    Component {
        id: wideCardComponent
        ArtCard { itemId: "rom:fit"; title: "Ashen Odyssey" }
    }
    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    TestCase {
        id: tc
        name: "ArtFitted"
        when: windowShown

        property Shell shell: null
        // The deadline for an asynchronous picture decode (and what follows it: the fitted image, the palette sample).
        // Every wait below is on its condition; this only bounds a hang. 3000 ms ran out in 3-wide full runs (RUY-1950).
        readonly property int decodeMs: 20000
        readonly property string romId: "rom:0123456789abcdef0123456789abcdef"
        readonly property string cover: artFixtures + "/romcover.png"      // 683 x 1024
        readonly property string wide: artFixtures + "/widehd.png"         // 1920 x 1080
        readonly property string fourThree: artFixtures + "/fourthree.png" // 640 x 480

        function find(name) { return findChild(tc.shell, name) }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.reducedMotion = false
            DeviceSettings.language = "en"
            DeviceSettings.effectsQuality = "high"
            Library.resetMockForTests("romart:" + artFixtures)
            Session.mockReset()
        }

        function cleanup() {
            DeviceSettings.language = "en"
            DeviceSettings.wallpaper = ""
            Display.setUiScale(0)
            host.width = 1280
            host.height = 720
            IdleClock.now = tc.realNow
            IdleClock.wallNow = tc.realWallNow
            IdleClock.slept = tc.realSlept
            IdleClock.reset()
        }

        property var realNow: IdleClock.now
        property var realWallNow: IdleClock.wallNow
        property var realSlept: IdleClock.slept

        // An AppArt on `picture`, loaded; `props` overrides its geometry and options.
        function artOn(picture, props) {
            const a = createTemporaryObject(artComponent, host, Object.assign({ picture: picture }, props ?? {}))
            verify(a)
            tryVerify(() => a.pictureReady, tc.decodeMs, "the picture " + picture + " loads")
            return a
        }

        function fitImageOf(a) { return findChild(a, "artFitImage") }
        function cropImageOf(a) { return findChild(a, "artImage") }
        // The fitted picture's decode is the one the art asked for (its `fitDecode`): the Image is Ready at that size,
        // not "something is drawn" (a decode of the same file at another size, or one still being replaced, also
        // draws). The wait for the assertions that read the decoded size.
        function fitDecoded(a) {
            const f = fitImageOf(a)
            return f.visible && f.status === Image.Ready && f.progress === 1 && f.implicitHeight > 0
                   && f.sourceSize.width === a.fitDecode.width && f.sourceSize.height === a.fitDecode.height
        }

        // ---- the rule ---------------------------------------------------------------------------------

        function test_a_portrait_cover_on_a_wide_art_is_fitted() {
            const a = artOn(cover)
            compare(a.fitted, true)
            compare(cropImageOf(a).visible, false, "the crop is not drawn")
            tryVerify(() => fitImageOf(a).visible, tc.decodeMs, "the whole picture is")
        }

        function test_nothing_is_fitted_without_a_picture() {
            const a = createTemporaryObject(artComponent, host)
            compare(a.fitted, false)
            a.picture = cover
            tryVerify(() => a.fitted, tc.decodeMs)
            a.picture = ""
            tryCompare(a, "fitted", false)
        }

        function test_a_1920_by_1080_picture_stays_cropped() {
            const a = artOn(wide)
            compare(a.fitted, false)
            tryVerify(() => cropImageOf(a).visible)
            compare(fitImageOf(a).visible, false)
        }

        function test_a_4_by_3_picture_stays_cropped_on_a_16_by_9_art() {
            const a = artOn(fourThree)
            compare(a.fitted, false, "4:3 is exactly 0.75 x 16:9: the crop keeps 75 % of its height")
            tryVerify(() => cropImageOf(a).visible)
        }

        // From the change of `picture` to the end of the turn the image still has the old one: it is not drawn cropped meanwhile.
        function test_a_fitted_cover_is_never_drawn_cropped_when_the_picture_changes() {
            const a = artOn(cover)
            compare([a.fitted, cropImageOf(a).visible], [true, false])
            a.picture = wide
            compare([a.pictureReady, cropImageOf(a).visible], [false, false], "the old cover is not drawn over the whole art")
            tryVerify(() => a.pictureReady && cropImageOf(a).visible, tc.decodeMs, "the new picture is")
        }

        function test_the_rule_is_relative_to_the_art() {
            // The same 2:3 cover on a portrait art is cropped (it fills it), not fitted.
            const a = artOn(cover, { width: 200, height: 300 })
            compare(a.fitted, false)
            // And the 4:3 picture is fitted on a much wider art.
            const b = artOn(fourThree, { width: 640, height: 180 })
            compare(b.fitted, true)
        }

        // ---- the picture ------------------------------------------------------------------------------

        function test_the_fitted_picture_is_whole_inside_the_art_and_keeps_its_shape() {
            const a = artOn(cover)
            const f = fitImageOf(a)
            tryVerify(() => f.visible && f.width > 0, tc.decodeMs)
            compare(f.height, a.height, "as high as the art")
            fuzzyCompare(f.width / f.height, 683 / 1024, 0.001, "never stretched")
            verify(f.x >= 0 && f.x + f.width <= a.width && f.y >= 0 && f.y + f.height <= a.height, "inside the art")
            fuzzyCompare(f.x + f.width / 2, a.width / 2, 0.5, "centred")
        }

        function test_the_fitted_picture_is_never_drawn_larger_than_its_pixels() {
            const a = artOn(cover, { width: 3000, height: 2000 })
            const f = fitImageOf(a)
            tryVerify(() => f.visible && f.width > 0, tc.decodeMs)
            verify(f.width <= 683 / Screen.devicePixelRatio + 0.01 && f.height <= 1024 / Screen.devicePixelRatio + 0.01,
                   "drawn " + f.width + " x " + f.height + " from 683 x 1024")
            compare(f.height, 1024 / Screen.devicePixelRatio, "1:1 on an art that is bigger")
        }

        function test_the_fitted_picture_keeps_its_margins_and_sits_right_on_request() {
            const a = artOn(cover, { width: 1920, height: 1080, fitAlign: Qt.AlignRight, fitMarginX: 96, fitMarginTop: 200, fitMarginBottom: 300 })
            const f = fitImageOf(a)
            tryVerify(() => f.visible && f.width > 0, tc.decodeMs)
            fuzzyCompare(f.height, 580 / 1, 1, "as high as the area between the margins (580), the 1024 file scaled down")
            fuzzyCompare(f.y, 200, 1, "from the top margin, centred in the area")
            fuzzyCompare(f.x + f.width, 1920 - 96, 0.5, "against the right edge, inside the side margin")
        }

        function test_a_fitted_picture_is_decoded_no_larger_than_it_can_be_shown() {
            const a = artOn(cover, { width: 160, height: 90 })
            const f = fitImageOf(a)
            tryVerify(() => fitDecoded(a), tc.decodeMs, "the fitted decode is the one asked for")
            verify(f.implicitHeight <= 90 * Screen.devicePixelRatio + 1, "decoded " + f.implicitHeight + " high, not the file's 1024")
            fuzzyCompare(f.height, 90, 1, "and drawn at the art's height")
            const big = artOn(cover, { width: 3000, height: 2000 })
            tryVerify(() => fitDecoded(big), tc.decodeMs, "the big art's fitted decode is the one asked for")
            compare(fitImageOf(big).implicitHeight, 1024, "a big art decodes the file as it is, never above")
        }

        function test_the_zoom_shrinks_the_area_about_the_centre() {
            const a = artOn(cover, { width: 1000, height: 1000, fitMarginTop: 100, fitMarginBottom: 100, fitMarginX: 100, fitZoom: 1.25 })
            const f = fitImageOf(a)
            tryVerify(() => f.visible && f.height > 0, tc.decodeMs)
            a.scale = 1.25
            const top = f.mapToItem(a.parent, 0, 0).y
            const mid = a.parent.mapFromItem(a, 500, 500)
            verify(top >= mid.y - 1.25 * 400 - 0.5, "the zoomed picture stays under the zoomed top margin: " + top)
            verify(f.mapToItem(a.parent, 0, f.height).y <= mid.y + 1.25 * 400 + 0.5, "and above the zoomed bottom one")
            fuzzyCompare(f.height * 1.25, 800, 1, "800 high once zoomed")
        }

        function test_the_ground_is_the_pictures_colour_once_sampled() {
            const a = artOn(cover, { appId: "rom:ground" })
            tryVerify(() => a.sampled, tc.decodeMs, "the palette samples it")
            verify(a.glowColor.hslHue >= 0, "the cover has a hue")
            compare(a.groundHue, a.glowColor.hslHue)
            verify(Math.abs(a.groundHue - a.hue) > 0.01, "not the id's hue: the test would prove nothing")
            compare(a.gradient.stops[0].color, Theme.artTop(a.glowColor.hslHue))
            compare(a.gradient.stops[1].color, Theme.artBottom(a.glowColor.hslHue))
        }

        // A black, white or grey picture has no hue to give: the id's stays, not the red a grey's hue of 0 would draw.
        function test_the_ground_is_the_ids_tint_under_a_picture_without_a_hue() {
            const grey = Qt.resolvedUrl("../kit/tests/fixtures/icon-grey.png").toString()
            const a = artOn(grey, { appId: "rom:ground", width: 1000, height: 300 })
            tryVerify(() => a.sampled, tc.decodeMs, "the palette samples it")
            compare(a.fitted, true)
            compare(a.sample.neutral, true)
            verify(a.hue > 0.05, "the id's hue is not red: the test would prove nothing")
            compare(a.groundHue, a.hue)
        }

        function test_the_ground_is_the_ids_tint_until_the_picture_is_sampled() {
            const a = artOn(cover, { appId: "rom:ground" })
            tryVerify(() => a.sampled, tc.decodeMs)
            a.sample = ({})                            // as before the palette has answered
            compare(a.fitted, true)
            compare(a.groundHue, a.hue)
            compare(a.gradient.stops[0].color, Theme.artTop(a.hue))
            compare(a.gradient.stops[1].color, Theme.artBottom(a.hue))
            a.lookup()
            tryVerify(() => a.sampled, tc.decodeMs, "and the colour comes back")
        }

        function test_a_fitted_art_keeps_its_ground_when_bare_and_has_no_letter() {
            const a = artOn(cover, { bare: true, monogram: true })
            tryVerify(() => fitImageOf(a).visible, tc.decodeMs)
            compare(a.fillClear, false, "a bare art has no ground, a fitted one needs it")
            compare(findChild(a, "artMonogram").visible, false)
            const b = artOn(wide, { bare: true })
            compare(b.fillClear, true, "a cropped bare art is still clear")
        }

        // ---- the surfaces -----------------------------------------------------------------------------

        function start() {
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            tryVerify(() => find("profileList").activeFocus, 2000, "picker has focus on start")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(Profiles, "activeProfile", "p2")
            tryVerify(() => Library.items.length === 11)
            tryVerify(() => find("heroArtA"), 2000, "Home is up")   // a ROM has no Play: the focus is on its hero's own button
            wait(100)
        }

        // The ROM's launch splash as Shell.launchApp() sets it up. Not through Library.launch(): the mock has no emulator for
        // this ROM, so the launch would end at once (the splash is the one thing under test).
        function showSplash(title) {
            const item = Library.item(tc.romId)
            tc.shell.launchState = { appId: "", item: tc.romId, title: title ?? item.title, picture: tc.shell.splashArt(item).picture, profile: "p2",
                                     ok: false, instance: "", slow: false, restore: null, started: false }
        }

        function heroSizes() {
            return [{ tag: "1080", w: 1920, h: 1080 }, { tag: "720", w: 1280, h: 720 }]
        }

        // At DPR 1, the console's: the shots run at the desktop's scale, where the 1:1 cap hides the layout.
        function test_the_home_hero_fits_the_cover_in_the_clear_zone_data() { return heroSizes() }
        function test_the_home_hero_fits_the_cover_in_the_clear_zone(data) {
            compare(Screen.devicePixelRatio, 1, "the geometry is the console's")
            host.width = data.w
            host.height = data.h
            start()
            const heroes = [find("heroArtA"), find("heroArtB")]
            tryVerify(() => heroes.some(h => h.fitted), 5000, "the ROM is the hero and its cover is fitted")
            const hero = heroes.find(h => h.fitted)
            compare(hero.picture, tc.cover)
            compare(hero.fitAlign, Qt.AlignRight)
            const f = fitImageOf(hero)
            tryVerify(() => f.visible && f.height > 0, tc.decodeMs)
            tryVerify(() => f.mapToItem(tc.shell, 0, 0).y > 0)
            const sh = tc.shell
            const at = f.mapToItem(sh, 0, 0)
            const bars = [find("statusTray"), find("sectionNav")]
            const barBottom = Math.max(...bars.map(b => b.mapToItem(sh, 0, b.height).y))
            const rowTop = find("homeRow_continue").mapToItem(sh, 0, 0).y
            const hb = find("heroBlock")
            verify(at.y >= barBottom - 0.5, "under the top bar: " + at.y + " >= " + barBottom)
            verify(at.y + f.height <= rowTop - Theme.spaceM * sh.u + 0.5, "above the rows: " + (at.y + f.height) + " <= " + rowTop)
            verify(at.x >= hb.x + hb.width, "clear of the hero text block: " + at.x + " >= " + (hb.x + hb.width))
            fuzzyCompare(at.x + f.width, sh.width - sh.marginX, 0.5, "against the right edge of the safe area")
            verify(f.implicitHeight < 1024, "decoded to what it can show, not the file's 1024")
            compare(tc.shell.trayBackground().kind, "unknown", "the top bar's text reads on the ground, as on a placeholder")
        }

        // With the rows up it is drawn smaller, from the top bar to the hero's new foot, against the same edge: a transform,
        // so the picture is neither laid out nor decoded again (04 §5.7, RUY-2100).
        function test_the_fitted_hero_picture_shrinks_with_the_rows_up() {
            host.width = 1920
            host.height = 1080
            start()
            const heroes = [find("heroArtA"), find("heroArtB")]
            tryVerify(() => heroes.some(h => h.fitted && fitImageOf(h).visible), 5000)
            const hero = heroes.find(h => h.fitted)
            const f = fitImageOf(hero)
            const box = () => f.mapToItem(tc.shell, 0, 0, f.width, f.height)
            tryVerify(() => Math.abs(box().y - 170) < 0.5 && Math.abs(box().height - 476) < 0.5, 2000, "at rest: " + box())
            const laidOut = [f.x, f.y, f.width, f.height, f.sourceSize.height]
            let loads = 0
            const count = () => ++loads
            f.statusChanged.connect(count)
            keyClick(Qt.Key_Down)
            tryVerify(() => find("homeColumn").lift === 1)
            fuzzyCompare(box().y, 170, 0.5)
            fuzzyCompare(box().height, 262, 0.5)
            fuzzyCompare(box().x + box().width, 1824, 0.5)
            compare([f.x, f.y, f.width, f.height, f.sourceSize.height], laidOut)
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Up)
            tryVerify(() => find("homeColumn").lift === 0)
            fuzzyCompare(box().height, 476, 0.5)
            f.statusChanged.disconnect(count)
            compare(loads, 0)
        }

        // Where the hero would rise into the top bar (125 %) it fades out on the way, and the picture with it; its ground stays.
        function test_the_fitted_hero_picture_fades_with_the_hero_block() {
            Display.setUiScale(125)
            host.width = 1920
            host.height = 1080
            start()
            const heroes = [find("heroArtA"), find("heroArtB")]
            tryVerify(() => heroes.some(h => h.fitted && fitImageOf(h).visible), 5000)
            compare(fitImageOf(heroes.find(h => h.fitted)).opacity, 1)
            keyClick(Qt.Key_Down)
            const shown = () => heroes.find(h => h.fitted && h.opacity === 1)
            tryVerify(() => shown() !== undefined && fitImageOf(shown()).opacity === 0, 3000, "no picture under the row")
            compare(find("heroBlock").opacity, 0)
            compare(shown().fillClear, false, "the ground stays")
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Up)
            tryVerify(() => shown() !== undefined && fitImageOf(shown()).opacity === 1, 3000, "back with the hero")
        }

        function test_a_fitted_hero_over_a_wallpaper_is_still_not_measured() {
            host.width = 1920
            host.height = 1080
            DeviceSettings.wallpaper = "dusk"
            start()
            const heroes = [find("heroArtA"), find("heroArtB")]
            tryVerify(() => heroes.some(h => h.fitted), 5000)
            tryVerify(() => find("wallpaperLayer").has, tc.decodeMs, "the wallpaper is up")
            compare(tc.shell.trayBackground().kind, "unknown", "its ground covers the wallpaper: the wallpaper is not what lies behind the bar")
        }

        // The cover is the game page's cover, cut to its 2:3 box and never fitted into it, and what the artwork behind it is made of.
        function test_the_game_page_shows_the_cover_and_makes_its_artwork_of_it() {
            host.width = 1920
            host.height = 1080
            start()
            tc.shell.openPage("appDetail", { id: tc.romId })
            tryCompare(tc.shell, "currentPage", "appDetail")
            const art = find("detailHeader").cover
            compare(art.picture, tc.cover)
            tryVerify(() => art.pictureReady, tc.decodeMs)
            verify(!art.fitted)
            const behind = find("detailArtwork")
            compare([behind.picture, behind.cover], ["", tc.cover])
            tryVerify(() => behind.has, tc.decodeMs)
        }

        function test_the_launch_splash_fits_the_cover_inside_the_safe_area_after_its_zoom() {
            host.width = 1920
            host.height = 1080
            start()
            showSplash()
            const splash = find("launchSplash")
            tryVerify(() => splash.shown, tc.decodeMs, "the splash comes up")
            const art = findChild(splash, "launchArt")
            tryVerify(() => art.fitted, tc.decodeMs)
            const f = fitImageOf(art)
            tryVerify(() => f.visible, tc.decodeMs)
            // Exactly: tryCompare accepts a real within 1e-5, which is the zoom's last frame, and 5e-6 of scale moves the cover 0.0025 px.
            tryVerify(() => art.scale === splash.shownZoom, tc.decodeMs, "the zoom has run to its end")
            const at = f.mapToItem(splash, 0, 0)       // as drawn: the art's scale is in it
            fuzzyCompare(at.x + f.width * art.scale / 2, splash.width / 2, 1, "centred")
            verify(at.y >= splash.height * Theme.safeArea - 0.5 && at.y + f.height * art.scale <= splash.height * (1 - Theme.safeArea) + 0.5,
                   "inside the safe area, zoomed: " + at.y + " .. " + (at.y + f.height * art.scale))
        }

        function test_the_launch_splash_cover_ends_above_the_title_block_and_stays_put() {
            compare(Screen.devicePixelRatio, 1, "the geometry is the console's")
            host.width = 1920
            host.height = 1080
            start()
            showSplash("A very long title that runs over two lines of the launch splash, as some game names do")
            const splash = find("launchSplash")
            tryVerify(() => splash.shown, tc.decodeMs)
            const art = findChild(splash, "launchArt")
            tryVerify(() => art.fitted, tc.decodeMs)
            const f = fitImageOf(art)
            tryVerify(() => f.visible, tc.decodeMs)
            // Exactly: tryCompare accepts a real within 1e-5, which is the zoom's last frame, and 5e-6 of scale moves the cover 0.0025 px.
            tryVerify(() => art.scale === splash.shownZoom, tc.decodeMs, "the zoom has run to its end")
            const title = findChild(splash, "launchTitle")
            verify(title.lineCount === 2, "the title takes two lines: " + title.lineCount)
            const bottom = () => f.mapToItem(splash, 0, f.height).y      // mapped: the art's scale is in it
            const top = title.mapToItem(splash, 0, 0).y
            verify(bottom() <= top - Theme.spaceL * splash.u + 0.5, "the cover ends above the title: " + bottom() + " <= " + top)
            const was = f.mapToItem(splash, 0, 0).y
            // The text block grows (Close joins it): the cover does not move, and the block still does not reach it.
            tc.shell.launchState = Object.assign({}, tc.shell.launchState, { slow: true, started: true })
            tryVerify(() => findChild(splash, "launchClose").visible, tc.decodeMs)
            tryVerify(() => title.mapToItem(splash, 0, 0).y < top, tc.decodeMs, "the block grows upwards")
            const grown = title.mapToItem(splash, 0, 0).y
            verify(bottom() <= grown - Theme.spaceL * splash.u + 0.5, "the cover still ends above it: " + bottom() + " <= " + grown)
            compare(f.mapToItem(splash, 0, 0).y, was, "the cover has not moved")
            // The stuck close: the status line, the detail and the Force quit pill (a taller button than Close, no dots).
            splash.closing = true
            splash.stuck = true
            tryVerify(() => splash.offersForceQuit && findChild(splash, "launchForceQuit").visible, tc.decodeMs)
            tryVerify(() => findChild(splash, "launchDetail").visible)
            tryVerify(() => title.mapToItem(splash, 0, 0).y < grown, tc.decodeMs, "the block is laid out again, taller")
            const stuck = title.mapToItem(splash, 0, 0).y
            verify(bottom() <= stuck - Theme.spaceL * splash.u + 0.5, "the cover ends a gap above the stuck block: " + bottom() + " <= " + stuck)
            compare(f.mapToItem(splash, 0, 0).y, was, "and has not moved")
        }

        function test_the_launch_splash_does_not_blur_a_fitted_cover() {
            host.width = 1920
            host.height = 1080
            DeviceSettings.effectsQuality = "high"
            start()
            showSplash()
            const splash = find("launchSplash")
            tryVerify(() => splash.visible, tc.decodeMs)
            tryVerify(() => findChild(splash, "launchArt").fitted, tc.decodeMs)
            verify(Theme.blurMax > 0, "this tier blurs the splash's art")
            compare(find("launchBlurLoader").active, false, "a fitted cover is sharp")
        }

        function test_the_screen_saver_fits_the_cover_inside_the_safe_area_after_its_zoom() {
            const saver = createTemporaryObject(saverComponent, host, { width: 1920, height: 1080 })
            verify(saver)
            const layer = findChild(saver, "saverLayer0")
            tryVerify(() => layer.fitted, 5000)
            const f = fitImageOf(layer)
            tryVerify(() => f.width > 0, tc.decodeMs)
            layer.scale = saver.zoomTo                 // the end of the zoom
            const at = f.mapToItem(saver, 0, 0)
            verify(at.y >= saver.height * Theme.safeArea - 0.5 && at.y + f.height * layer.scale <= saver.height * (1 - Theme.safeArea) + 0.5,
                   "inside the safe area, zoomed: " + at.y + " .. " + (at.y + f.height * layer.scale))
        }

        Component {
            id: saverComponent
            ScreenSaver {}
        }

        // ---- cover cards always fill (04 §5.9) --------------------------------------------------------------

        function test_a_cover_card_always_fills_data() {
            return [{ tag: "1.43 box", file: "boxwide" }, { tag: "0.55 box", file: "boxtall" }, { tag: "0.4 picture", file: "boxslim" },
                    { tag: "2:3 cover", file: "romcover" },
                    { tag: "16:9 picture", file: "widehd" }]
        }

        function test_a_cover_card_always_fills(data) {
            const card = createTemporaryObject(coverComponent, host, { picture: artFixtures + "/" + data.file + ".png" })
            verify(card)
            const art = cropImageOf(card).parent
            tryVerify(() => art.pictureReady, tc.decodeMs, "the picture loads")
            compare(art.fitted, false, "never fitted, no ground")
            compare(cropImageOf(card).visible, true)
            compare(fitImageOf(card).visible, false)
            compare(cropImageOf(card).fillMode, Image.PreserveAspectCrop)
            compare(Qt.size(cropImageOf(card).width, cropImageOf(card).height), Qt.size(264, 396), "the picture covers the whole art")
        }

        // The 16:9 card keeps the 0.75 rule: the same boxes are fitted there (a 1.43 box keeps 80 % and is cropped).
        function test_a_wide_card_still_fits_a_portrait_box() {
            const tall = createTemporaryObject(wideCardComponent, host, { picture: artFixtures + "/boxtall.png" })
            tryVerify(() => cropImageOf(tall).parent.pictureReady, tc.decodeMs)
            compare(cropImageOf(tall).parent.cropKeep, 0.75)
            compare(cropImageOf(tall).parent.fitted, true)
            tryVerify(() => fitImageOf(tall).visible, tc.decodeMs)
            const wide = createTemporaryObject(wideCardComponent, host, { picture: artFixtures + "/boxwide.png" })
            tryVerify(() => cropImageOf(wide).parent.pictureReady, tc.decodeMs)
            compare(cropImageOf(wide).parent.fitted, false)
        }

        function test_the_home_card_fills_with_the_cover() {
            start()
            const card = find("homeCard_continue_" + tc.romId)
            verify(card)
            const art = fitImageOf(card).parent
            tryVerify(() => art.pictureReady, tc.decodeMs)
            compare(art.fitted, false, "2:3 cards never fit a picture (04 §5.9)")
            compare(fitImageOf(card).visible, false)
        }

        function test_the_games_card_fills_with_the_cover() {
            start()
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Right)
            compare(find("sectionNav").currentKey, "games")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "games")
            tryVerify(() => find("gameCard_" + tc.romId), tc.decodeMs, "the ROM's card is in the grid")
            const card = find("gameCard_" + tc.romId)
            const art = cropImageOf(card).parent
            tryVerify(() => art.pictureReady, tc.decodeMs)
            compare(art.fitted, false)
            compare(cropImageOf(card).visible, true)
        }

        // ---- screenshots (dev.ps1 shots): 1080 and 720, English and Turkish ----------------------------

        function shotData() {
            return [{ tag: "1080-en", w: 1920, h: 1080, lang: "en" }, { tag: "1080-tr", w: 1920, h: 1080, lang: "tr" },
                    { tag: "720-en", w: 1280, h: 720, lang: "en" }, { tag: "720-tr", w: 1280, h: 720, lang: "tr" }]
        }

        function open(data) {
            host.width = data.w
            host.height = data.h
            DeviceSettings.language = data.lang
            start()
            wait(900)
        }

        function test_zz_shot_hero_data() { return shotData() }
        function test_zz_shot_hero(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            open(data)
            grabImage(tc.shell).save(shotsDir + "/" + "fitted-hero-" + data.tag + ".png")
            keyClick(Qt.Key_Down)
            wait(1200)
            grabImage(tc.shell).save(shotsDir + "/" + "fitted-hero-rows-" + data.tag + ".png")
        }

        function test_zz_shot_game_page_data() { return shotData() }
        function test_zz_shot_game_page(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            open(data)
            tc.shell.openPage("appDetail", { id: tc.romId })
            tryCompare(tc.shell, "currentPage", "appDetail")
            wait(1200)
            grabImage(tc.shell).save(shotsDir + "/" + "fitted-game-page-" + data.tag + ".png")
        }

        function test_zz_shot_splash_data() { return shotData() }
        function test_zz_shot_splash(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            open(data)
            showSplash()
            tryVerify(() => find("launchSplash").shown, tc.decodeMs)
            wait(1500)
            grabImage(tc.shell).save(shotsDir + "/" + "fitted-splash-" + data.tag + ".png")
        }

        function test_zz_shot_saver_data() { return shotData() }
        function test_zz_shot_saver(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            open(data)
            let t = 1000000000000
            IdleClock.now = () => t
            IdleClock.wallNow = () => t
            IdleClock.slept = () => 0
            IdleClock.reset()
            DeviceSettings.saverMinutes = 10
            for (let m = 0; m < 11; ++m) {       // a minute at a time: a longer gap between two looks is a suspend
                t += 60000
                IdleClock.evaluate()
            }
            compare(IdleClock.stage, "saver")
            tryVerify(() => find("screenSaver").visible, tc.decodeMs)
            wait(1500)
            grabImage(tc.shell).save(shotsDir + "/" + "fitted-saver-" + data.tag + ".png")
        }

        function test_zz_shot_games_card_data() { return shotData() }
        function test_zz_shot_games_card(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            open(data)
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "games")
            tryVerify(() => find("gameCard_" + tc.romId), tc.decodeMs)
            wait(1200)
            grabImage(tc.shell).save(shotsDir + "/" + "fitted-games-" + data.tag + ".png")
        }
    }
}
