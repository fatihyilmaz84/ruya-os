import QtQuick
import QtTest
import RuyaShell

// A ROM's own screen behind it (RUY-1952, 04 §5.16 "Pixel art as artwork"): its snap, else its title picture, drawn sharp at the
// smallest whole multiple that covers the screen on Home's hero, on the game page and on the launch and closing splash. The
// library is the mock's `romsnaps:<dir>`: a ROM with a snap (256 x 224), one with a title picture only (160 x 144) and one with
// neither. How the rule counts at every size and scale is AppArt's part here and PageArtwork's in tst_page_artwork; the pictures
// are drawn by tst_main.cpp. Properties offscreen; the device pixels themselves in `dev.ps1 shots`. Signs in as "Ada" (p2).
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: artComponent
        AppArt { u: 1; width: 1920; height: 1080; radius: 0; appId: "rom:x"; appName: "Ashen Odyssey"; pixelArt: true }
    }
    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    TestCase {
        id: tc
        name: "RomSnaps"
        when: windowShown

        property Shell shell: null
        property real usualMotion: 1
        function initTestCase() { usualMotion = Theme.motionFactor }
        readonly property int decodeMs: 20000       // the deadline of a picture's decode; every wait is on its condition (RUY-1950)
        readonly property string withSnap: "rom:0123456789abcdef0123456789abcdef"
        readonly property string withTitle: "rom:1123456789abcdef0123456789abcdef"
        readonly property string withNeither: "rom:2123456789abcdef0123456789abcdef"
        readonly property string snapScene: artFixtures + "/snapscene.png"      // 256 x 224
        readonly property string titleScene: artFixtures + "/titlescene.png"    // 160 x 144
        readonly property string cover: artFixtures + "/romcover.png"           // 683 x 1024

        function find(name) { return findChild(tc.shell, name) }
        function imageOf(art) { return findChild(art, "artImage") }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            Library.resetMockForTests("romsnaps:" + artFixtures)
            Session.mockReset()
        }
        function cleanup() {
            DeviceSettings.language = "en"
            DeviceSettings.theme = "dreamglass"
            DeviceSettings.effectsQuality = "high"
            Theme.motionFactor = tc.usualMotion
            host.width = 1280
            host.height = 720
        }

        function start(w, h) {
            host.width = w ?? 1920
            host.height = h ?? 1080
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
            tryVerify(() => front().picture === tc.snapScene, 3000, "the first ROM is Home's hero")
            shown()
        }
        function front() { return find("heroArt").showB ? find("heroArtB") : find("heroArtA") }
        function shown() {
            tryVerify(() => !find("heroArt").fading && front().pictureReady, tc.decodeMs, "the hero stands")
            return front()
        }
        function openPage(id) {
            tc.shell.openPage("appDetail", { id: id })
            tryCompare(tc.shell, "currentPage", "appDetail")
            tryVerify(() => find("detailArtwork").has, tc.decodeMs)
            return find("detailArtwork")
        }
        // The launch splash of `id` as Shell.launchApp() sets it up; it stays, as the mock has no emulator that would end it.
        function showSplash(id) {
            const item = Library.item(id)
            const art = tc.shell.splashArt(item)
            tc.shell.launchState = { appId: "", item: id, title: item.title, picture: art.picture, pixelArt: art.pixelArt,
                                     profile: "p2", ok: false, instance: "", slow: false, restore: null, started: false }
            const splash = find("launchSplash")
            tryCompare(splash, "opacity", 1, 5000)
            tryVerify(() => findChild(splash, "launchArt").pictureReady, tc.decodeMs)
            return splash
        }
        // `image` lies over an art of w x h at `multiple` device pixels to one of the picture's, cropped evenly.
        function checkMultiple(image, w, h, dpr, pw, ph, multiple) {
            compare(image.multiple, multiple)
            compare(image.smooth, false, "nearest neighbour")
            compare([image.implicitWidth, image.implicitHeight], [pw, ph])
            fuzzyCompare(image.width * dpr, pw * multiple, 0.001)
            fuzzyCompare(image.height * dpr, ph * multiple, 0.001)
            const left = -image.x * dpr, top = -image.y * dpr
            fuzzyCompare(left, Math.round(left), 0.001, "on a device pixel")
            fuzzyCompare(top, Math.round(top), 0.001, "on a device pixel")
            const right = image.width * dpr - left - w * dpr, foot = image.height * dpr - top - h * dpr
            verify(left > -0.001 && top > -0.001 && right > -0.001 && foot > -0.001, "it covers: " + [left, top, right, foot])
            verify(Math.abs(left - right) <= 1.001 && Math.abs(top - foot) <= 1.001, "cropped evenly: " + [left, right, top, foot])
        }

        // ---- the art ----------------------------------------------------------------------------------

        function test_an_art_draws_pixel_art_at_a_whole_multiple_data() {
            return [
                { tag: "snap 720p", name: "snapscene", pw: 256, ph: 224, w: 1280, h: 720, dpr: 1, multiple: 5 },
                { tag: "snap 1080p", name: "snapscene", pw: 256, ph: 224, w: 1920, h: 1080, dpr: 1, multiple: 8 },
                { tag: "snap 2160p", name: "snapscene", pw: 256, ph: 224, w: 3840, h: 2160, dpr: 1, multiple: 15 },
                { tag: "snap 2160p at 2", name: "snapscene", pw: 256, ph: 224, w: 1920, h: 1080, dpr: 2, multiple: 15 },
                { tag: "snap 1440p at 1.25", name: "snapscene", pw: 256, ph: 224, w: 2048, h: 1152, dpr: 1.25, multiple: 10 },
                { tag: "title 720p", name: "titlescene", pw: 160, ph: 144, w: 1280, h: 720, dpr: 1, multiple: 8 },
                { tag: "title 1080p", name: "titlescene", pw: 160, ph: 144, w: 1920, h: 1080, dpr: 1, multiple: 12 },
                { tag: "640 x 480, 1080p", name: "fourthree", pw: 640, ph: 480, w: 1920, h: 1080, dpr: 1, multiple: 3 },
                { tag: "a portrait one", name: "boxslim", pw: 200, ph: 500, w: 1920, h: 1080, dpr: 1, multiple: 10 },
                { tag: "one pixel", name: "snapdot", pw: 1, ph: 1, w: 1920, h: 1080, dpr: 1, multiple: 1920 },
                { tag: "1919 x 1079, 1080p", name: "snapunder", pw: 1919, ph: 1079, w: 1920, h: 1080, dpr: 1, multiple: 2 },
                { tag: "1921 x 1081, 1080p", name: "snapover", pw: 1920, ph: 1080, w: 1920, h: 1080, dpr: 1, multiple: 1 },
                // Larger than the screen: decoded down to its longer side, so it costs no more than that.
                { tag: "3000 x 2000, 1080p", name: "snaphuge", pw: 1920, ph: 1280, w: 1920, h: 1080, dpr: 1, multiple: 1 },
                { tag: "3000 x 2000, 2160p", name: "snaphuge", pw: 3000, ph: 2000, w: 3840, h: 2160, dpr: 1, multiple: 2 }
            ]
        }
        function test_an_art_draws_pixel_art_at_a_whole_multiple(data) {
            const art = createTemporaryObject(artComponent, host, { picture: artFixtures + "/" + data.name + ".png",
                                                                    width: data.w, height: data.h, dpr: data.dpr })
            tryVerify(() => art.pictureReady, tc.decodeMs)
            compare(art.fitted, false, "never fitted, however narrow")
            verify(art.pictureShown)
            checkMultiple(imageOf(art), data.w, data.h, data.dpr, data.pw, data.ph, data.multiple)
        }

        function test_pixel_art_that_cannot_be_loaded_is_the_arts_ground() {
            const art = createTemporaryObject(artComponent, host, { picture: artFixtures + "/no-such-snap.png" })
            ignoreWarning(/no-such-snap/)
            tryVerify(() => art.pictureFailed, tc.decodeMs)
            compare([art.pictureShown, art.fillClear, imageOf(art).multiple], [false, false, 0])
        }

        // Whichever of the two is set first.
        function test_an_art_turns_from_pixel_art_to_a_cover_and_back() {
            const art = createTemporaryObject(artComponent, host, { picture: tc.snapScene })
            tryVerify(() => art.pictureReady, tc.decodeMs)
            art.picture = tc.cover
            art.pixelArt = false
            tryVerify(() => art.pictureReady && art.fitted, tc.decodeMs, "a cover is fitted as ever")
            compare([imageOf(art).smooth, imageOf(art).width, imageOf(art).height], [true, 1920, 1080])
            art.pixelArt = true
            art.picture = tc.snapScene
            tryVerify(() => art.pictureReady, tc.decodeMs)
            compare(art.fitted, false)
            checkMultiple(imageOf(art), 1920, 1080, 1, 256, 224, 8)
        }

        function noteRead(watch, image) {
            const source = image.source.toString()
            if (source === "")
                return
            ++watch.reads
            if (source !== CoverArt.urlOf(watch.wanted))
                watch.stale.push(source.split("/").pop() + (image.pixels ? ":pixels" : ""))
        }
        // What the Images of `arts` read, or keep when their way of drawing changes, other than `watch.wanted`.
        function watchReads(arts) {
            const watch = { wanted: "", reads: 0, stale: [] }
            for (const art of arts) {
                const image = imageOf(art)
                const note = () => noteRead(watch, image)
                image.sourceChanged.connect(note)
                image.pixelsChanged.connect(note)
                image.fillModeChanged.connect(note)
            }
            return watch
        }

        // ---- Home -------------------------------------------------------------------------------------

        function test_homes_hero_shows_the_snap_the_title_picture_or_the_cover() {
            start()
            let hero = shown()
            compare([hero.pixelArt, hero.clip], [true, true])
            checkMultiple(imageOf(hero), 1920, 1080, Screen.devicePixelRatio, 256, 224, Math.ceil(7.5 * Screen.devicePixelRatio - 0.001))
            find("heroArt").show(Library.item(tc.withTitle))
            tryVerify(() => front().picture === tc.titleScene, 3000)
            hero = shown()
            compare(hero.pixelArt, true)
            compare(imageOf(hero).implicitWidth, 160)
            // Neither: the cover, fitted, exactly as before.
            find("heroArt").show(Library.item(tc.withNeither))
            tryVerify(() => front().picture === tc.cover, 3000)
            hero = shown()
            compare([hero.pixelArt, hero.clip, hero.fitted], [false, false, true])
            compare(tc.shell.trayBackground().kind, "unknown")
        }

        // Each layer turns once from a snap to a wide picture and once back: only the new picture is asked for.
        function test_homes_layers_read_the_new_picture_only() {
            start()
            const wide = artFixtures + "/widehd.png"
            const watch = watchReads([find("heroArtA"), find("heroArtB")])
            for (const art of [{ snap: tc.titleScene }, { hero: wide }, { hero: artFixtures + "/playhero.png" },
                               { snap: tc.snapScene }, { snap: tc.titleScene }]) {
                watch.wanted = art.snap ?? art.hero
                const reads = watch.reads
                find("heroArt").show({ id: "test:" + watch.wanted, title: "Game", kind: "game", art: art })
                tryVerify(() => front().picture === watch.wanted, 3000)
                compare(shown().pixelArt, art.snap !== undefined)
                verify(watch.reads > reads, "it was read: " + watch.wanted)
            }
            compare(watch.stale.join(), "")
        }

        // While they change, each layer draws its own picture its own way.
        function test_the_layer_that_leaves_keeps_its_way_of_drawing() {
            start()
            Theme.motionFactor = 1.0            // the subject is what both are during the fade
            const hero = find("heroArt")
            for (const [id, pixelArt] of [[tc.withNeither, false], [tc.withSnap, true]]) {
                const old = shown()
                const was = [old.picture, old.pixelArt, old.fitted, imageOf(old).multiple, imageOf(old).smooth, imageOf(old).width]
                compare(old.pixelArt, !pixelArt)
                hero.show(Library.item(id))
                tryVerify(() => front() !== old && front().pictureReady && old.opacity < 1 && old.opacity > 0, tc.decodeMs)
                compare([old.picture, old.pixelArt, old.fitted, imageOf(old).multiple, imageOf(old).smooth, imageOf(old).width], was)
                compare([front().pixelArt, front().fitted], [pixelArt, !pixelArt])
                shown()
            }
        }

        // The light behind the top bar is measured where the picture is really drawn: at 720p the multiple 2 of this one leaves
        // its white frame outside the screen, so the bar's ink is the light one.
        function test_the_top_bars_light_sees_the_drawn_crop() {
            start(1280, 720)
            const frame = artFixtures + "/snapframe.png"
            find("heroArt").show({ id: "test:frame", title: "Frame", kind: "game", art: { snap: frame } })
            tryVerify(() => front().picture === frame, 3000)
            compare(imageOf(shown()).multiple, 2)
            const light = find("barLight")
            compare(light.behind.kind, "art")
            fuzzyCompare(light.behind.box.x, -360 / 1280, 0.001)
            fuzzyCompare(light.behind.box.height, 1124 / 720, 0.001)
            tryVerify(() => light.bandAt(0.9, 0.95, 0.05, 0.1) !== null, tc.decodeMs)
            verify(light.bandAt(0.9, 0.95, 0.05, 0.1).high < 0.01, "black under the clock: " + light.bandAt(0.9, 0.95, 0.05, 0.1).high)
            tryCompare(find("clockInk").pick, "ink", "light")
        }

        // ---- the game page ----------------------------------------------------------------------------

        function test_the_game_page_draws_them_the_same_way_data() {
            return [{ tag: "snap", id: tc.withSnap, picture: tc.snapScene }, { tag: "title", id: tc.withTitle, picture: tc.titleScene },
                    { tag: "neither", id: tc.withNeither, picture: "" }]
        }
        function test_the_game_page_draws_them_the_same_way(data) {
            start()
            const artwork = openPage(data.id)
            compare([artwork.picture, artwork.pixelArt, artwork.cover], [data.picture, data.picture !== "", tc.cover])
            const pictures = findChild(artwork, "pageArtPictures")
            if (data.picture !== "")
                compare([pictures.front.smooth, pictures.front.multiple > 1], [false, true])
            else
                compare(pictures.has, false, "the blurred cover, as before")
        }

        // ---- the splash -------------------------------------------------------------------------------

        // From Home and from the page: the picture stands still, sharp, at the place it has there.
        function test_the_splash_keeps_the_snap_sharp_data() { return [{ tag: "from Home" }, { tag: "from the page", page: true }] }
        function test_the_splash_keeps_the_snap_sharp(data) {
            start()
            const homes = imageOf(shown())
            if (data.page)
                openPage(tc.withSnap)
            verify(Theme.blurMax > 0, "this tier blurs the splash's art")
            const splash = showSplash(tc.withSnap)
            const art = findChild(splash, "launchArt"), image = imageOf(art)
            compare([art.picture, art.pixelArt, art.clip, art.scale], [tc.snapScene, true, true, 1])
            compare(find("launchBlurLoader").active, false, "no blur")
            compare([image.x, image.y, image.width, image.height], [homes.x, homes.y, homes.width, homes.height])
        }

        function test_the_splash_reads_the_new_picture_only() {
            start()
            const art = findChild(showSplash(tc.withSnap), "launchArt")
            const watch = watchReads([art])
            for (const [id, picture] of [[tc.withNeither, tc.cover], [tc.withSnap, tc.snapScene]]) {
                watch.wanted = picture
                const reads = watch.reads
                showSplash(id)
                compare([art.picture, art.pixelArt], [picture, picture === tc.snapScene])
                verify(watch.reads > reads, "it was read: " + picture)
            }
            compare(watch.stale.join(), "")
        }

        function test_a_rom_with_neither_has_the_splash_it_had() {
            start()
            const splash = showSplash(tc.withNeither)
            const art = findChild(splash, "launchArt")
            compare([art.picture, art.pixelArt, art.fitted], [tc.cover, false, true])
            tryVerify(() => art.scale === 1.04, 3000, "it zooms")
        }

        // What the shell itself hands on, at the start and at the close.
        function test_the_shell_hands_on_how_the_picture_is_drawn() {
            start()
            for (const [id, picture, pixelArt] of [[tc.withSnap, tc.snapScene, true], [tc.withNeither, tc.cover, false]]) {
                tc.shell.launchApp("", "Game", tc.shell.splashArt(Library.item(id)), id)
                compare([tc.shell.launchState.picture, tc.shell.launchState.pixelArt], [picture, pixelArt])
                compare(find("launchSplash").pixelArt, pixelArt)
                tc.shell.launchState = null
                tc.shell.startClose("no-such-instance", "", "Game", tc.shell.splashArt(Library.item(id)))
                compare([tc.shell.closeState.picture, tc.shell.closeState.pixelArt], [picture, pixelArt])
                compare(find("launchSplash").pixelArt, pixelArt, "the closing screen")
                tc.shell.closeState = null
            }
            tc.shell.launchApp("", "Game", null, tc.withSnap)
            compare([tc.shell.launchState.picture, tc.shell.launchState.pixelArt], ["", false])
            tc.shell.launchState = null
        }

        // ---- the text on it ---------------------------------------------------------------------------

        // The least contrast of `texts` with the ground really drawn under them, at every eighth pixel.
        function leastContrast(texts) {
            texts.forEach(text => text.opacity = 0)         // the grab is of the window, words and all
            waitForRendering(find("l0"))
            const image = grabImage(find("l0"))
            const scale = image.width / find("l0").width
            let least = 99
            for (const text of texts) {
                const at = text.mapToItem(find("l0"), 0, 0)
                for (let x = at.x; x < at.x + text.contentWidth; x += 8)
                    for (let y = at.y; y < at.y + text.height; y += 8)
                        least = Math.min(least, ThemeMath.contrast(text.color, image.pixel(x * scale, y * scale)))
            }
            return least
        }
        function homeShows(art, picture) {
            find("heroArt").show(Object.assign({}, Library.item(tc.withSnap), { art: art }))
            tryVerify(() => front().picture === picture, 3000)
            shown()
        }
        function test_the_words_on_a_white_and_a_black_snap_data() {
            const rows = []
            for (const theme of ["dreamglass", "aurora", "daylight"])
                for (const colour of ["white", "black"])
                    rows.push({ tag: theme + " " + colour, theme: theme, picture: artFixtures + "/snap" + colour + ".png",
                                wide: artFixtures + "/wide" + colour + ".png" })
            return rows
        }
        function test_the_words_on_a_white_and_a_black_snap(data) {
            DeviceSettings.theme = data.theme
            start()
            tryCompare(Theme, "mix", 1, 3000)
            // Home: its scrims do for a snap exactly what they do for a wide picture. (That is not 3:1 to the end of a title on
            // an all white picture of either kind: the left scrim fades out over 75 % of the width, 04 §3.1.)
            homeShows({ hero: data.wide }, data.wide)
            const wide = leastContrast([find("heroTitle")])
            homeShows({ snap: data.picture }, data.picture)
            fuzzyCompare(leastContrast([find("heroTitle")]), wide, 0.01)
            // The page: its shade as the software renderer draws it, without the shader; tst_theme_contrast holds the exact sums.
            const artwork = openPage(tc.withSnap)
            artwork.picture = data.picture
            tryVerify(() => findChild(artwork, "pageArtPictures").shown === CoverArt.urlOf(data.picture)
                            && findChild(artwork, "pageArtPictures").settled && artwork.presence === 1, tc.decodeMs)
            const header = find("detailHeader")
            const title = leastContrast([header.titleLabel]), facts = leastContrast([header.factsLabel])
            verify(title >= 3, "large text: " + title)
            verify(facts >= 4.5, "text: " + facts)
        }

        // ---- screenshots (dev.ps1 shots) --------------------------------------------------------------

        // Every device pixel in one row, right of the shade, belongs to a square of the multiple's width.
        function test_zz_pixels_are_whole_on_the_screen() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const art = createTemporaryObject(artComponent, host, { picture: artFixtures + "/snap.png", width: 1280, height: 720 })
            tryVerify(() => art.pictureReady, tc.decodeMs)
            waitForRendering(art)
            const image = grabImage(art)
            image.save(shotsDir + "/rom-snap-pixels.png")
            const multiple = imageOf(art).multiple, runs = []
            let last = -1, run = 0
            for (let x = 0; x < image.width; ++x) {
                const v = image.red(x, Math.floor(image.height / 2))
                verify(v < 3 || v > 252, "no in-between colour at " + x + ": " + v)
                if (v !== last && last >= 0) {
                    runs.push(run)
                    run = 0
                }
                last = v
                ++run
            }
            verify(runs.length > 100)
            for (let i = 1; i < runs.length; ++i)
                compare(runs[i], multiple)
        }

        // The sizes are device pixels, whatever the desktop's scale: a multiple is theirs, so a shot is what a TV of that size shows.
        function test_zz_screenshots_data() {
            const rows = []
            for (const [name, id] of [["snap", tc.withSnap], ["title", tc.withTitle], ["neither", tc.withNeither]])
                for (const [w, h] of [[1920, 1080], [3840, 2160]])
                    for (const lang of (h === 1080 ? ["en", "tr"] : ["en"]))
                        rows.push({ tag: name + "-" + h + "p-" + lang, id: id, w: w, h: h, lang: lang })
            return rows
        }
        function test_zz_screenshots(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            DeviceSettings.language = data.lang
            start(data.w / Screen.devicePixelRatio, data.h / Screen.devicePixelRatio)
            keyClick(Qt.Key_Down)
            for (let i = 0; i < 3 && tc.shell.heroItem.id !== data.id; ++i)
                keyClick(Qt.Key_Right)
            compare(tc.shell.heroItem.id, data.id)
            tryVerify(() => front().appId === data.id, 3000)
            shown()
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/rom-behind-home-rows-" + data.tag + ".png")
            keyClick(Qt.Key_Up)
            wait(900)
            grabImage(tc.shell).save(shotsDir + "/rom-behind-home-" + data.tag + ".png")
            openPage(data.id)
            wait(1200)
            grabImage(tc.shell).save(shotsDir + "/rom-behind-page-" + data.tag + ".png")
            keyClick(Qt.Key_Down)
            wait(1200)
            grabImage(tc.shell).save(shotsDir + "/rom-behind-page-down-" + data.tag + ".png")
            keyClick(Qt.Key_Up)
            showSplash(data.id)
            wait(1500)
            grabImage(tc.shell).save(shotsDir + "/rom-behind-splash-" + data.tag + ".png")
        }

        // The hardest pictures under the words.
        function test_zz_screenshots_ends_data() {
            return [{ tag: "white-aurora", picture: "snapwhite", theme: "aurora" }, { tag: "black-daylight", picture: "snapblack", theme: "daylight" },
                    { tag: "check-dreamglass", picture: "snap", theme: "dreamglass" }]
        }
        function test_zz_screenshots_ends(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const picture = artFixtures + "/" + data.picture + ".png"
            DeviceSettings.theme = data.theme
            start()
            tryCompare(Theme, "mix", 1, 3000)
            find("heroArt").show(Object.assign({}, Library.item(tc.withSnap), { art: { snap: picture } }))
            tryVerify(() => front().picture === picture, 3000)
            shown()
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/rom-behind-home-" + data.tag + ".png")
            openPage(tc.withSnap).picture = picture
            wait(1500)
            grabImage(tc.shell).save(shotsDir + "/rom-behind-page-" + data.tag + ".png")
        }
    }
}
