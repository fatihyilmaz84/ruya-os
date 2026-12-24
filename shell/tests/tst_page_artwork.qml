import QtQuick
import QtTest
import RuyaShell

// PageArtwork (04 §5.16, RUY-2151), the artwork behind a page, with what it is made of: PictureFade (the pictures) and
// BlurredCopy (the one blurred copy). Which picture shows, when the copy is made and of what, the shade's places and the pixel
// art's multiple. The colours are in tst_theme_contrast. Offscreen draws no blur and no shader: `dev.ps1 shots` checks the
// pixels (test_zz_*).
Item {
    id: host
    width: 1920
    height: 1080

    Component {
        id: artworkComponent
        PageArtwork {
            width: 1920
            height: 1080
            u: height / 1080
        }
    }
    Component {
        id: fadeComponent
        PictureFade {
            width: 1920
            height: 1080
        }
    }
    SignalSpy { id: failedSpy; signalName: "failed" }

    TestCase {
        id: tc
        name: "PageArtwork"
        when: windowShown

        // The deadline of a picture's decode; every wait is on its condition (RUY-1950).
        readonly property int decodeMs: 20000
        readonly property string wide: artFixtures + "/widehd.png"          // 1920 x 1080
        readonly property string other: artFixtures + "/playhero.png"       // 960 x 540
        readonly property string third: artFixtures + "/fourthree.png"      // 640 x 480
        readonly property string portrait: artFixtures + "/romcover.png"    // 683 x 1024
        readonly property string snap: artFixtures + "/snap.png"            // 256 x 224
        readonly property string missing: artFixtures + "/no-such-picture.png"

        // What happened to the copy of the artwork under watch(): the names of what it was made of, and what was wrong when. (The
        // test of the first fade notes there what covered.)
        property var copies: []
        property var faults: []

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            copies = []
            faults = []
            failOnWarning(/Binding loop/)
        }

        function cleanup() {
            DeviceSettings.effectsQuality = "high"
            DeviceSettings.reducedMotion = false
            DeviceSettings.theme = "dreamglass"
            Theme.motionFactor = tc.usualMotion
        }
        property real usualMotion: 1
        readonly property color white: Qt.rgba(1, 1, 1, 1)
        readonly property color black: Qt.rgba(0, 0, 0, 1)
        function initTestCase() { usualMotion = Theme.motionFactor }

        function make(props) {
            const a = createTemporaryObject(artworkComponent, host, props ?? {})
            verify(a)
            return a
        }
        function part(a, name) { return findChild(a, name) }
        function pictures(a) { return part(a, "pageArtPictures") }
        function sharp(a) { return part(a, "pageArtSharp") }
        function copy(a) { return part(a, "pageArtCopy") }
        function source(name) { return CoverArt.urlOf(name) }

        // Artwork that has come in and stands still, with its copy where the tier has one.
        function settled(a) {
            return a.presence === 1 && (pictures(a).has ? pictures(a).settled && (sharp(a).opacity === 1 || a.soft) : a.coverShown)
                   && (!a.blurs || a.copyOf === (pictures(a).has ? a.pictureKey : a.coverKey))
        }
        function settle(a) { tryVerify(() => settled(a), tc.decodeMs, "the artwork has come in") }

        // Notes each copy, and whether anything moved or faded as it was made.
        function watch(a) {
            a.copyOfChanged.connect(() => noteCopy(a))
            pictures(a).decodedChanged.connect(() => notePictures(a))
        }
        function noteCopy(a) {
            if (a.copyOf === "")
                return
            const p = pictures(a)
            tc.copies = tc.copies.concat([a.copyOf])
            if (a.moving || a.depth !== (a.blockFocused ? 1 : 0) || (p.has && (!p.settled || (sharp(a).opacity !== 1 && !a.soft))) || (!p.has && a.presence !== 0))
                tc.faults = tc.faults.concat(["a copy while something moved: " + a.copyOf])
        }
        function notePictures(a) {
            if (pictures(a).decoded > 2)
                tc.faults = tc.faults.concat(["three pictures"])
        }
        function copiesWere(names) {
            compare(tc.faults.length, 0, tc.faults.join("; "))
            compare(tc.copies.length, names.length, "copies made: " + tc.copies.join(", "))
            for (let i = 0; i < names.length; ++i)
                verify(tc.copies[i].indexOf(names[i]) >= 0, "copy " + i + " is of " + names[i] + ": " + tc.copies[i])
        }

        // ---- which picture ----------------------------------------------------------------------------

        function test_without_a_picture_nothing_is_drawn_data() {
            return [{ tag: "high", tier: "high" }, { tag: "performance", tier: "performance" }]
        }
        function test_without_a_picture_nothing_is_drawn(data) {
            DeviceSettings.effectsQuality = data.tier
            const a = make()
            for (const focused of [false, true]) {
                a.blockFocused = focused
                tryCompare(a, "depth", focused ? 1 : 0)
                compare(a.has, false)
                compare(a.covering, false, "the console background is needed")
                for (const name of ["pageArtShade", "pageArtVeil", "pageArtGround"])
                    verify(!part(a, name).visible, name + " is not drawn")
                compare(a.copyOf, "", "no copy")
                compare(pictures(a).decoded, 0)
            }
        }

        function test_a_picture_at_rest_is_sharp_under_its_shade() {
            const a = make({ picture: wide, cover: portrait })
            watch(a)
            settle(a)
            compare(a.has, true)
            compare(a.covering, true)
            compare(pictures(a).decoded, 1, "one picture")
            compare(pictures(a).shown, source(wide))
            verify(sharp(a).visible)
            verify(part(a, "pageArtShade").visible)
            verify(!part(a, "pageArtVeil").visible)
            compare(part(a, "pageArtCover").source.toString(), "", "the cover is not loaded")
            copiesWere([wide])
        }

        function test_a_large_file_is_decoded_at_the_size_of_the_screen() {
            const a = make({ picture: wide, width: 640, height: 360, dpr: 1.5 })
            settle(a)
            compare(pictures(a).front.sourceSize, Qt.size(960, 540), "device pixels, not the file's 1920 x 1080")
            compare(pictures(a).front.implicitWidth, 960)
            compare(pictures(a).front.fillMode, Image.PreserveAspectCrop)
        }

        function test_a_better_picture_fades_in_over_the_first() {
            Theme.motionFactor = 1.0        // the subject is the fade
            const a = make({ picture: other })
            settle(a)
            watch(a)
            const first = pictures(a).front
            a.picture = wide
            tryVerify(() => pictures(a).front !== first && pictures(a).front.opacity > 0 && pictures(a).front.opacity < 1, tc.decodeMs)
            compare(first.opacity, 1, "over the first one, which stays whole")
            compare(a.covering, true, "nothing shows through")
            settle(a)
            compare(pictures(a).decoded, 1)
            compare(first.source.toString(), "", "the first is released")
            copiesWere([wide])
        }

        function test_the_last_of_several_pictures_wins() {
            Theme.motionFactor = 1.0        // a fade long enough to change the picture in
            const a = make({ picture: other })
            settle(a)
            watch(a)
            a.picture = wide
            tryVerify(() => pictures(a).front.opacity < 1, tc.decodeMs, "a fade runs")
            const during = pictures(a).front
            a.picture = portrait
            a.picture = third
            wait(0)
            compare(pictures(a).front, during, "the fade goes on")
            compare(pictures(a).decoded, 2)
            tryVerify(() => pictures(a).shown === source(third), tc.decodeMs)
            settle(a)
            compare(pictures(a).decoded, 1)
            verify(tc.copies[tc.copies.length - 1].indexOf(third) >= 0)
            compare(tc.faults.length, 0, tc.faults.join("; "))
        }

        function test_going_back_during_a_fade_ends_on_the_picture_asked_for() {
            Theme.motionFactor = 1.0        // a fade long enough to change the picture in
            const a = make({ picture: other })
            settle(a)
            a.picture = wide
            tryVerify(() => pictures(a).front.opacity < 1, tc.decodeMs)
            a.picture = other
            tryVerify(() => pictures(a).shown === source(other), tc.decodeMs)
            settle(a)
            compare(pictures(a).decoded, 1)
        }

        function test_a_picture_that_fails_leaves_the_one_that_is_shown() {
            const a = make({ picture: wide, cover: portrait })
            settle(a)
            watch(a)
            failedSpy.target = pictures(a)
            failedSpy.clear()
            ignoreWarning(/no-such-picture/)
            ignoreWarning(/cannot load the artwork/)
            a.picture = missing
            tryCompare(failedSpy, "count", 1, tc.decodeMs)
            settle(a)
            compare(pictures(a).shown, source(wide))
            compare(pictures(a).decoded, 1)
            copiesWere([])
        }

        function test_a_picture_that_fails_gives_the_cover_its_turn() {
            ignoreWarning(/no-such-picture/)
            ignoreWarning(/cannot load the artwork/)
            const a = make({ picture: missing, cover: portrait })
            watch(a)
            settle(a)
            compare(pictures(a).decoded, 0)
            copiesWere([portrait])
        }

        function test_a_picture_that_is_taken_away_frees_everything() {
            const a = make({ picture: wide, blockFocused: true })
            tryVerify(() => a.soft && sharp(a).opacity === 0, tc.decodeMs)
            a.picture = ""
            tryCompare(a, "presence", 0)
            compare(a.has, false)
            tryVerify(() => pictures(a).decoded === 0)
            tryCompare(a, "copyOf", "")
            tryVerify(() => copy(a) === null, 2000, "the copy goes")
            verify(!part(a, "pageArtVeil").visible)
        }

        // The page goes to another item within one turn: the last one's artwork must not stand in for a picture that fails.
        function test_another_item_whose_picture_fails_does_not_keep_the_last_artwork() {
            const a = make({ picture: wide, cover: portrait })
            settle(a)
            ignoreWarning(/no-such-picture/)
            ignoreWarning(/cannot load the artwork/)
            failedSpy.target = pictures(a)
            failedSpy.clear()
            a.picture = ""
            a.cover = artFixtures + "/coverwhite.png"
            a.picture = missing
            tryCompare(failedSpy, "count", 1, tc.decodeMs)
            tryVerify(() => a.copyOf.indexOf("coverwhite") >= 0, tc.decodeMs, "the new item's cover has its turn")
            settle(a)
            compare(pictures(a).has, false)
            compare(pictures(a).decoded, 0, "the last artwork is gone")
        }

        // ---- the blurred copy -------------------------------------------------------------------------

        function test_a_block_in_focus_shows_the_copy_under_the_veil() {
            const a = make({ picture: wide })
            watch(a)
            settle(a)
            const made = copy(a)
            for (let i = 0; i < 3; ++i) {
                a.blockFocused = true
                tryCompare(a, "depth", 1)
                tryVerify(() => sharp(a).opacity === 0)
                verify(!sharp(a).visible, "the sharp picture is not drawn")
                verify(copy(a).visible)
                const veil = part(a, "pageArtVeil")
                verify(veil.visible && veil.opacity === 1)
                verify(Qt.colorEqual(veil.color, Theme.pageArtVeil))
                fuzzyCompare(veil.color.a, 0.8, 0.005)
                verify(!part(a, "pageArtShade").visible, "the shade belongs to the header")
                compare(a.covering, true)
                a.blockFocused = false
                tryCompare(a, "depth", 0)
                tryVerify(() => sharp(a).opacity === 1)
                verify(!part(a, "pageArtVeil").visible)
            }
            compare(copy(a), made, "the same copy")
            copiesWere([wide])
        }

        // The copy is one small texture, whatever the screen: a quarter of 1080p.
        function test_the_copy_is_small_and_still_data() {
            return [{ tag: "720p", h: 720 }, { tag: "1080p", h: 1080 }, { tag: "2160p", h: 2160 }]
        }
        function test_the_copy_is_small_and_still(data) {
            const a = make({ picture: wide, width: data.h * 16 / 9, height: data.h })
            settle(a)
            const c = copy(a)
            compare(Qt.size(c.width, c.height), Qt.size(480, 270))
            compare(c.source.textureSize, Qt.size(480, 270))
            compare(c.source.live, false, "read once")
            compare(c.layer.enabled, true, "and its blurred result kept")
            compare(c.source.sourceItem, pictures(a))
            const end = c.mapToItem(a, c.width, c.height)
            fuzzyCompare(end.x, a.width, 0.01, "it covers the artwork")
            fuzzyCompare(end.y, a.height, 0.01)
            compare(c.blurMax, Math.round(64 / 3))
            DeviceSettings.effectsQuality = "balanced"
            compare(copy(a), c, "the other tier blurs the same copy")
            compare(c.blurMax, Math.round(32 / 3))
        }

        function test_a_picture_that_comes_while_a_block_has_the_focus() {
            const a = make({ picture: other, blockFocused: true })
            tryVerify(() => a.soft && sharp(a).opacity === 0, tc.decodeMs)
            watch(a)
            Theme.motionFactor = 1.0        // the subject is the order of the fades
            a.picture = wide
            tryVerify(() => pictures(a).shown === source(wide), tc.decodeMs)
            compare(pictures(a).front.opacity, 1, "under the old copy it comes without a fade of its own")
            verify(sharp(a).opacity < 1, "it is the sharp artwork that fades in, over the old copy")
            tryVerify(() => a.soft && a.copyOf.indexOf(wide) >= 0 && sharp(a).opacity === 0, tc.decodeMs, "its copy shows")
            compare(pictures(a).decoded, 1)
            compare(pictures(a).shown, source(wide))
            compare(part(a, "pageArtVeil").opacity, 1, "the veil stayed")
            copiesWere([wide])
        }

        function test_no_copy_is_made_while_the_page_moves_data() {
            return [{ tag: "a picture", props: { picture: wide } }, { tag: "only a cover", props: { cover: portrait } }]
        }
        function test_no_copy_is_made_while_the_page_moves(data) {
            const a = make(Object.assign({ moving: true }, data.props))
            watch(a)
            if (data.props.picture)
                tryVerify(() => pictures(a).settled && a.presence === 1, tc.decodeMs, "the picture itself comes in")
            else
                tryVerify(() => part(a, "pageArtCover").status === Image.Ready, tc.decodeMs)
            wait(0)
            copiesWere([])
            a.moving = false
            settle(a)
            compare(tc.copies.length, 1)
            // A later move leaves the copy as it is.
            a.moving = true
            a.blockFocused = true
            tryCompare(a, "depth", 1)
            a.moving = false
            wait(0)
            compare(tc.copies.length, 1)
            compare(tc.faults.length, 0, tc.faults.join("; "))
        }

        // The veil comes in at the moment the copy could be made: the copy waits for its end.
        function test_no_copy_is_made_while_the_veil_moves() {
            const a = make({ picture: wide, moving: true })
            watch(a)
            tryVerify(() => pictures(a).settled && a.presence === 1, tc.decodeMs)
            Theme.motionFactor = 1.0        // the subject is what happens during the fade
            a.blockFocused = true
            a.moving = false
            verify(a.depth < 1, "the veil is on its way")
            tryVerify(() => a.soft && sharp(a).opacity === 0, tc.decodeMs, "the copy comes after it")
            copiesWere([wide])
        }

        function test_another_size_gets_another_copy() {
            const a = make({ picture: wide, width: 1280, height: 720 })
            settle(a)
            watch(a)
            a.width = 1920
            a.height = 1080
            tryVerify(() => a.copyOf.endsWith("@1920x1080"), tc.decodeMs)
            settle(a)
            compare(pictures(a).front.sourceSize, Qt.size(Math.ceil(1920 * a.dpr), Math.ceil(1080 * a.dpr)))
            compare(tc.faults.length, 0, tc.faults.join("; "))
        }

        function test_performance_has_no_copy() {
            DeviceSettings.effectsQuality = "performance"
            const a = make({ picture: wide })
            watch(a)
            settle(a)
            verify(sharp(a).visible)
            a.blockFocused = true
            tryCompare(a, "depth", 1)
            const veil = part(a, "pageArtVeil")
            verify(Qt.colorEqual(veil.color, Theme.background), "the plain ground")
            compare(veil.opacity, 1)
            verify(!sharp(a).visible, "nothing is drawn under it")
            compare(copy(a), null)
            copiesWere([])
            // The tier can change while the page is open.
            DeviceSettings.effectsQuality = "high"
            tryVerify(() => a.soft && sharp(a).opacity === 0, 3000)
            copiesWere([wide])
            DeviceSettings.effectsQuality = "performance"
            tryVerify(() => copy(a) === null)
            compare(a.copyOf, "")
        }

        // ---- only a cover -----------------------------------------------------------------------------

        function test_only_a_cover_shows_as_its_copy() {
            const a = make({ cover: portrait })
            watch(a)
            settle(a)
            compare(a.has, true)
            compare(a.covering, true)
            const small = part(a, "pageArtCover")
            compare(copy(a).source.sourceItem, small)
            verify(copy(a).visible)
            verify(!small.visible, "the sharp cover never fills the screen")
            compare(small.sourceSize, Qt.size(480, 270), "decoded for the copy")
            verify(part(a, "pageArtShade").visible)
            a.blockFocused = true
            tryCompare(a, "depth", 1)
            verify(copy(a).visible)
            compare(part(a, "pageArtVeil").opacity, 1)
            copiesWere([portrait])
        }

        function test_a_picture_takes_over_from_the_cover() {
            const a = make({ cover: portrait })
            settle(a)
            watch(a)
            a.picture = wide
            wait(0)
            compare(a.has, true, "the cover stays while the picture loads")
            tryVerify(() => pictures(a).has, tc.decodeMs)
            compare(a.presence, 1, "the shade stays")
            settle(a)
            compare(part(a, "pageArtCover").source.toString(), "", "the cover is released")
            compare(copy(a).source.sourceItem, pictures(a))
            copiesWere([wide])
        }

        function test_from_a_picture_to_a_cover_and_to_another_cover() {
            const a = make({ picture: wide, cover: portrait })
            settle(a)
            watch(a)
            a.picture = ""
            tryVerify(() => a.copyOf.startsWith("cover:"), tc.decodeMs)
            settle(a)
            compare(pictures(a).decoded, 0)
            a.cover = artFixtures + "/coverwhite.png"
            tryVerify(() => a.copyOf.indexOf("coverwhite") >= 0, tc.decodeMs)
            settle(a)
            copiesWere([portrait, "coverwhite"])
        }

        function test_performance_draws_a_ground_of_the_covers_colours() {
            DeviceSettings.effectsQuality = "performance"
            const a = make({ cover: portrait })
            settle(a)
            const ground = part(a, "pageArtGround")
            verify(ground.visible)
            compare(copy(a), null)
            compare(part(a, "pageArtCover").source.toString(), "", "the cover itself is not decoded for it")
            const colours = ArtPalette.colorsOf(portrait)
            const top = ground.gradient.stops[0].color
            fuzzyCompare(top.hslHue, colours.color.hslHue, 0.02)
            fuzzyCompare(ground.gradient.stops[1].color.hslHue, colours.secondary.hslHue, 0.03)
            fuzzyCompare(top.hslLightness, Theme.artTop(0).hslLightness, 0.01)
            compare(a.covering, true)
            a.blockFocused = true
            tryCompare(a, "depth", 1)
            verify(!ground.visible, "under the plain ground nothing is drawn")
            compare(a.covering, true, "the plain ground is opaque")
            a.blockFocused = false
            tryCompare(a, "depth", 0)
            a.cover = artFixtures + "/coverwhite.png"
            settle(a)
            compare(ground.gradient.stops[0].color.hslSaturation, 0, "a cover without a hue stays grey")
            a.picture = wide
            tryVerify(() => pictures(a).settled, tc.decodeMs)
            verify(!ground.visible, "the picture covers it")
        }

        // ---- pixel art --------------------------------------------------------------------------------

        function test_pixel_art_is_a_whole_multiple_of_device_pixels_data() {
            return [
                { tag: "1080p", w: 1920, h: 1080, dpr: 1, multiple: 8 },
                { tag: "720p", w: 1280, h: 720, dpr: 1, multiple: 5 },
                { tag: "2160p", w: 3840, h: 2160, dpr: 1, multiple: 15 },
                { tag: "2160p at 2", w: 1920, h: 1080, dpr: 2, multiple: 15 },
                { tag: "1440p at 1.25", w: 2048, h: 1152, dpr: 1.25, multiple: 10 },
                { tag: "exactly 4", w: 1024, h: 576, dpr: 1, multiple: 4 },
                { tag: "a tall screen", w: 256, h: 1000, dpr: 1, multiple: 5 }
            ]
        }
        function test_pixel_art_is_a_whole_multiple_of_device_pixels(data) {
            const a = make({ picture: snap, pixelArt: true, width: data.w, height: data.h, dpr: data.dpr })
            settle(a)
            const pic = pictures(a).front
            compare(pic.smooth, false, "nearest neighbour")
            compare(pic.implicitWidth, 256, "decoded at the file's size")
            fuzzyCompare(pic.width * data.dpr, 256 * data.multiple, 0.001)
            fuzzyCompare(pic.height * data.dpr, 224 * data.multiple, 0.001)
            const left = -pic.x * data.dpr, top = -pic.y * data.dpr
            fuzzyCompare(left, Math.round(left), 0.001, "on a device pixel")
            fuzzyCompare(top, Math.round(top), 0.001)
            const right = pic.width * data.dpr - left - data.w * data.dpr, foot = pic.height * data.dpr - top - data.h * data.dpr
            verify(left >= 0 && top >= 0 && right > -0.001 && foot > -0.001, "it covers the screen")
            verify(Math.abs(left - right) <= 1.001 && Math.abs(top - foot) <= 1.001, "cropped evenly: " + [left, right, top, foot])
            compare(pictures(a).clip, true)
        }

        function test_pixel_art_and_a_wide_picture_change_places() {
            Theme.motionFactor = 1.0        // the subject is what both are during the fade
            const a = make({ picture: wide })
            settle(a)
            const first = pictures(a).front
            a.pixelArt = true
            a.picture = snap
            tryVerify(() => pictures(a).front !== first && pictures(a).front.opacity > 0, tc.decodeMs)
            verify(first.smooth && first.width === a.width, "the wide picture stays as it was")
            verify(!pictures(a).front.smooth)
            settle(a)
            a.blockFocused = true
            tryVerify(() => a.soft && sharp(a).opacity === 0, 3000, "blurred under the veil like any artwork")
            a.blockFocused = false
            a.picture = wide
            a.pixelArt = false
            tryVerify(() => pictures(a).shown === source(wide), tc.decodeMs)
            settle(a)
            verify(pictures(a).front.smooth)
            compare(pictures(a).clip, false)
        }

        // ---- the shade --------------------------------------------------------------------------------

        // The places of the parts are 04 §5.16's, at every size, and the bed follows the text and the cover.
        function test_the_shades_places_data() {
            return [
                { tag: "1080p", w: 1920, h: 1080, u: 1, text: 1248, cover: 702 },
                { tag: "720p", w: 1280, h: 720, u: 2 / 3, text: 832, cover: 468 },
                { tag: "2160p", w: 3840, h: 2160, u: 2, text: 1500, cover: 1404 },
                { tag: "UI at 150 %", w: 1920, h: 1080, u: 1.5, text: 1700, cover: 620, rise: 60 },       // 40 u higher: past the scrim's end
                { tag: "text to 75 % of the width", w: 1920, h: 1080, u: 1, text: 1440, cover: 702, rise: 40 / 3 },
                { tag: "text at the bed's own top", w: 1920, h: 1080, u: 1, text: 1248, cover: 702, top: 376 },
                { tag: "text lower than that", w: 1920, h: 1080, u: 1, text: 1248, cover: 702, top: 500 },
                { tag: "text at y 254", w: 1920, h: 1080, u: 1, text: 1248, cover: 702, top: 254, rise: 122 },
                { tag: "text at y 200, 2160p", w: 3840, h: 2160, u: 2, text: 2496, cover: 1404, top: 400, rise: 352 }
            ]
        }
        function test_the_shades_places(data) {
            const a = make({ picture: wide, width: data.w, height: data.h, u: data.u, textRight: data.text, coverBottom: data.cover })
            if (data.top !== undefined)
                a.textTop = data.top
            const rise = data.rise ?? 0         // in this item's px
            const scrim = part(a, "pageArtScrim"), foot = part(a, "pageArtFoot"), bed = part(a, "pageArtBed")
            const s = scrim.gradient.stops
            fuzzyCompare(scrim.width, 0.85 * data.w, 0.01)
            fuzzyCompare(s[1].position * scrim.width, 0.35 * data.w, 0.01)
            verify(Qt.colorEqual(s[0].color, Theme.heroScrim) && Qt.colorEqual(s[1].color, Theme.heroScrim))
            compare(s[2].color.a, 0)

            const f = foot.gradient.stops
            fuzzyCompare(foot.y, data.cover - 112 * data.u, 0.01)
            fuzzyCompare(foot.y + foot.height, data.h, 0.01)
            compare(f[0].color.a, 0)
            fuzzyCompare(foot.y + f[1].position * foot.height, data.cover + 88 * data.u, 0.01)
            fuzzyCompare(f[1].color.a, 0.9, 0.005)
            fuzzyCompare(f[2].color.a, 0.9, 0.005)

            compare(bed.x, 0)
            fuzzyCompare(bed.solidX * bed.width, data.text, 0.01)
            fuzzyCompare(bed.width, data.text + 0.27 * data.w, 0.01)
            fuzzyCompare(bed.y, data.cover - 502 * data.u - rise, 0.01)
            fuzzyCompare(bed.y + bed.solidY * bed.height, data.cover - 142 * data.u - rise, 0.01)
            fuzzyCompare(bed.y + bed.height, data.h, 0.01)
        }

        // Offscreen is the software renderer, which has no shaders.
        function test_the_bed_without_a_shader_shades_more_and_not_less() {
            const a = make({ picture: wide })
            const plain = part(a, "pageArtBedPlain")
            tryVerify(() => a.presence === 1, tc.decodeMs)
            verify(!part(a, "pageArtBedShader").visible)
            verify(plain.visible)
            const stops = plain.gradient.stops
            fuzzyCompare(stops[0].color.a, 0.9, 0.005)
            fuzzyCompare(stops[1].position * plain.width, a.textRight, 0.01)
            fuzzyCompare(stops[1].color.a, 0.9, 0.005)
        }

        function test_reduced_motion_cuts() {
            DeviceSettings.reducedMotion = true
            const a = make({ picture: other })
            watch(a)
            settle(a)
            a.blockFocused = true
            compare(a.depth, 1)
            compare(sharp(a).opacity, 0)
            a.picture = wide
            tryVerify(() => a.copyOf.indexOf(wide) >= 0, tc.decodeMs)
            tryVerify(() => sharp(a).opacity === 0)
            copiesWere([other, wide])
        }

        // ---- PictureFade on its own -------------------------------------------------------------------

        function test_a_picture_taken_back_while_it_loads_is_released() {
            const f = createTemporaryObject(fadeComponent, host)
            f.show(source(wide), false)
            compare(f.decoded, 1)
            f.show("", false)
            compare(f.decoded, 0, "nothing is kept that no fade would release")
            compare(f.has, false)
        }

        function test_a_picture_waits_for_its_item_to_have_a_size() {
            const f = createTemporaryObject(fadeComponent, host, { width: 0 })
            f.show(source(wide), false)
            compare(f.decoded, 0, "a large file is never decoded whole")
            f.width = 960
            f.height = 540
            tryCompare(f, "settled", true, tc.decodeMs)
            compare(f.front.sourceSize, f.decodeSize)
        }

        // The first picture has nothing behind it: another one asked for meanwhile does not cut its fade short.
        function test_a_picture_waits_for_the_first_ones_fade() {
            Theme.motionFactor = 1.0        // a fade long enough to ask in
            const f = createTemporaryObject(fadeComponent, host)
            f.show(source(other), false)
            tryVerify(() => f.has && f.front.opacity > 0 && f.front.opacity < 1, tc.decodeMs, "the first fades in")
            f.coveringChanged.connect(() => tc.copies = tc.copies.concat([f.shown]))     // the front as it covers
            f.show(source(wide), false)
            compare(f.decoded, 1, "the second is not loaded yet")
            tryVerify(() => f.shown === source(wide) && f.settled, tc.decodeMs)
            copiesWere([other])                 // the first covered before the second came
        }

        // ---- on a GPU (dev.ps1 shots) -----------------------------------------------------------------

        function near(got, want, slack, where) {
            verify(Math.abs(got.r - want.r) <= slack && Math.abs(got.g - want.g) <= slack && Math.abs(got.b - want.b) <= slack,
                   where + ": " + got + ", wanted " + want)
        }

        // `right`: the text's right end; `rise`: how far its top is over the bed's own.
        function compareShade(image, art, right, rise, where) {
            const k = image.width / 1920        // the grab is in device pixels
            for (const x of [40, 408, 700, 1000, 1200, 1500, 1800]) {
                for (const y of [60, 260, 341, 418, 500, 620, 702, 760, 1000]) {
                    const px = Math.floor(x * k), py = Math.floor(y * k)
                    const want = ThemeMath.pageArtShaded(Theme, art, (px + 0.5) / image.width, 702 - (py + 0.5) / k, right / 1920, rise)
                    near(image.pixel(px, py), want, 2.5 / 255, where + " at " + x + "," + y)
                }
            }
        }

        // The pixels are those of ThemeMath.pageArtShaded, which the contrast gate measures: gradients and shader alike.
        function test_zz_the_drawn_shade_is_the_measured_one() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            for (const key of Themes.keys) {
                DeviceSettings.theme = key
                tryCompare(Theme, "mix", 1, 3000)
                const black = key === "daylight"
                const a = make({ picture: artFixtures + (black ? "/coverblack.png" : "/coverwhite.png"), textRight: 1100 })
                settle(a)
                tryVerify(() => copy(a).made && !copy(a).visible, 3000, "the copy is made at rest and then not drawn")
                waitForRendering(a)
                const image = grabImage(a)
                image.save(shotsDir + "/page-artwork-bed-" + key + ".png")
                const art = black ? tc.black : tc.white
                compareShade(image, art, 1100, 0, key)
                a.textTop = 200
                waitForRendering(a)
                const higher = grabImage(a)
                higher.save(shotsDir + "/page-artwork-bed-high-" + key + ".png")
                compareShade(higher, art, 1100, 176, key + " with text from y 200")
                a.textRight = 1700
                waitForRendering(a)
                const further = grabImage(a)
                further.save(shotsDir + "/page-artwork-bed-far-" + key + ".png")
                compareShade(further, art, 1700, 176, key + " with text to x 1700")
                a.blockFocused = true
                tryVerify(() => sharp(a).opacity === 0 && a.depth === 1, 3000)
                waitForRendering(a)
                const veiled = grabImage(a)
                near(veiled.pixel(veiled.width / 2, veiled.height / 2), ThemeMath.over(Theme.pageArtVeil, art), 2.5 / 255, key + ": the copy under the veil")
                near(veiled.pixel(3, 3), ThemeMath.over(Theme.pageArtVeil, art), 2.5 / 255, key + ": to the corner")
                // A picture of the opposite lightness while the block keeps the focus: its own copy, not the old one.
                a.picture = artFixtures + (black ? "/coverwhite.png" : "/coverblack.png")
                tryVerify(() => pictures(a).shown === source(a.picture) && a.soft && sharp(a).opacity === 0, tc.decodeMs)
                waitForRendering(a)
                const next = grabImage(a)
                near(next.pixel(next.width / 2, next.height / 2), ThemeMath.over(Theme.pageArtVeil, black ? tc.white : tc.black), 2.5 / 255,
                     key + ": the new copy under the veil")
                a.destroy()
            }
        }

        function test_zz_pixel_art_is_sharp_on_the_screen() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const a = make({ picture: snap, pixelArt: true, textRight: 0, coverBottom: 3000 })      // no bed, no fade
            settle(a)
            waitForRendering(a)
            const image = grabImage(a)
            image.save(shotsDir + "/page-artwork-pixels.png")
            // Right of the scrim: every device pixel is white or black, and each colour is one multiple wide.
            const multiple = Math.ceil(image.width / 256)
            let last = -1, run = 0
            const runs = []
            for (let x = Math.ceil(0.86 * image.width); x < image.width; ++x) {
                const v = image.red(x, image.height / 2)
                verify(v < 3 || v > 252, "no in-between colour at " + x + ": " + v)
                if (v !== last && last >= 0) {
                    runs.push(run)
                    run = 0
                }
                last = v
                ++run
            }
            verify(runs.length > 10)
            for (let i = 1; i < runs.length; ++i)
                compare(runs[i], multiple)
        }

        // The look: the parts of 04 §5.16 with the header's text and cover drawn in, at rest and with a block in focus.
        Component {
            id: boardComponent
            Item {
                id: board
                property alias artwork: art
                property string cover
                property bool deep: false
                property string above           // the header's lines over the title (badges, status lines)
                readonly property real u: height / 1080
                width: 1920
                height: 1080
                Rectangle {
                    anchors.fill: parent
                    gradient: Gradient {
                        GradientStop { position: 0; color: Theme.backdropTop(Theme.blobTintA(Theme.defaultTint)) }
                        GradientStop { position: 1; color: Theme.background }
                    }
                }
                PageArtwork {
                    id: art
                    anchors.fill: parent
                    u: board.u
                    cover: board.cover
                    blockFocused: board.deep
                    textRight: words.x + words.width
                    coverBottom: 702 * board.u
                    textTop: words.y
                }
                AppArt {
                    visible: !board.deep
                    x: 96 * board.u
                    y: 306 * board.u
                    width: 264 * board.u
                    height: 396 * board.u
                    u: board.u
                    appId: "game"
                    appName: "Harbor"
                    picture: board.cover
                    cropKeep: 0
                }
                Column {
                    id: words
                    visible: !board.deep
                    x: 408 * board.u
                    y: (board.above === "" ? 396 : 200) * board.u
                    Text { visible: text !== ""; text: board.above; color: Theme.text; font.pixelSize: Theme.typeBody * board.u; lineHeight: 1.4 }
                    Text { text: "The Long Road\nHome to Harbor"; color: Theme.text; font.pixelSize: Theme.typeDisplay * board.u; font.weight: Theme.weightBold }
                    Text { text: "Fernway · Played yesterday · 14 h"; color: Theme.text; font.pixelSize: Theme.typeBody * board.u }
                }
                Column {
                    x: 96 * board.u
                    y: (board.deep ? 118 : 766) * board.u
                    spacing: Theme.spaceS * board.u
                    Text { text: "About"; color: Theme.text; font.pixelSize: Theme.typeHeadline * board.u; font.weight: Theme.weightDemiBold }
                    Rectangle {
                        width: 1200 * board.u
                        height: Theme.rowHeight * board.u
                        radius: height / 2
                        color: Theme.blurMax > 0 ? Theme.glass : Theme.glassOpaque
                        Text { anchors.centerIn: parent; text: "A lighthouse, a storm, and the last ferry of the year."; color: Theme.text; font.pixelSize: Theme.typeBody * board.u }
                    }
                }
            }
        }
        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const scenes = [
                { name: "wide", picture: wide, cover: portrait },
                { name: "wide-daylight", picture: wide, cover: portrait, theme: "daylight" },
                { name: "bright-aurora", picture: artFixtures + "/coverwhite.png", cover: portrait, theme: "aurora" },
                { name: "dark-daylight", picture: artFixtures + "/coverblack.png", cover: portrait, theme: "daylight" },
                { name: "high-aurora", picture: artFixtures + "/coverwhite.png", cover: portrait, theme: "aurora",
                  above: "Update ready\nUses your copy of Harbor.\n2 installations, Play uses .play" },
                { name: "busy", picture: artFixtures + "/coverbusy.png", cover: portrait },
                { name: "wide-720", picture: wide, cover: portrait, h: 720 },
                { name: "cover", picture: "", cover: portrait },
                { name: "cover-performance", picture: "", cover: portrait, tier: "performance" },
                { name: "wide-performance", picture: wide, cover: portrait, tier: "performance" },
                { name: "none", picture: "", cover: "" }
            ]
            for (const s of scenes) {
                DeviceSettings.theme = s.theme ?? "dreamglass"
                DeviceSettings.effectsQuality = s.tier ?? "high"
                tryCompare(Theme, "mix", 1, 3000)
                const h = s.h ?? 1080
                const b = createTemporaryObject(boardComponent, host, { width: h * 16 / 9, height: h, cover: s.cover, above: s.above ?? "" })
                b.artwork.picture = s.picture
                if (s.name !== "none")
                    settle(b.artwork)
                for (const deep of [false, true]) {
                    b.deep = deep
                    tryCompare(b.artwork, "depth", deep ? 1 : 0)
                    tryVerify(() => sharp(b.artwork).opacity === (b.artwork.soft ? 0 : 1))
                    waitForRendering(b)
                    grabImage(b).save(shotsDir + "/page-artwork-" + s.name + (deep ? "-down" : "") + ".png")
                }
                b.destroy()
            }
        }
    }
}
