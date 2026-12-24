import QtQuick
import QtTest
import RuyaShell

// The shade under the words of the launch splash and the closing screen (RUY-2228, 04 §5.7 "Shade on the artwork"): Home's
// scrims and the kit's `TextBed`. Where the bed stands, that the words read over any picture, and that all of it goes with the
// splash when that fades out; and the room its words have (04 §5 "Launch splash"). The sums over whole boxes are in tst_theme_contrast. Signs in as "Ada" (p2, no PIN).
Item {
    id: host
    width: 1920
    height: 1080

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }
    Component {
        id: splashComponent
        LaunchSplash { anchors.fill: parent; shown: true; appId: "org.example.Racer" }
    }

    TestCase {
        id: tc
        name: "LaunchShade"
        when: windowShown

        property Shell shell: null
        property real usualMotion: 1
        readonly property int decodeMs: 20000       // the deadline of a picture's decode; every wait is on its condition
        readonly property string longTitle: "The Extraordinarily Long Adventures of the Lighthouse Keeper and the Sea That Never Slept at Night"

        function initTestCase() { usualMotion = Theme.motionFactor }
        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            Session.mockReset()
        }
        function cleanup() {
            DeviceSettings.theme = "dreamglass"
            DeviceSettings.language = "en"
            DeviceSettings.overscan = 0.05
            Display.setUiScale(0)
            Theme.motionFactor = tc.usualMotion
        }

        function start() {
            Library.resetMockForTests("covers:" + artFixtures)
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(shellComponent, host)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            tryVerify(() => findChild(tc.shell, "profileList").activeFocus, 2000, "picker has focus on start")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(Profiles, "activeProfile", "p2")
            tryVerify(() => findChild(tc.shell, "homePlay").activeFocus, 2000, "Play takes the focus after sign-in")
        }
        // The launch splash as Shell.launchApp() sets it up; it stays, as no window comes.
        function launch(title, picture, pixelArt) {
            tc.shell.launchState = { appId: "org.example.Racer", item: "", title: title, picture: picture, pixelArt: pixelArt,
                                     profile: "p2", ok: true, instance: "", slow: false, restore: null, started: false }
            const splash = findChild(tc.shell, "launchSplash")
            tryCompare(splash, "opacity", 1, 5000)
            tryVerify(() => findChild(splash, "launchArt").pictureReady, tc.decodeMs)
            return splash
        }

        // The closing screen in its place, as Shell.startClose() sets it up; it stays, as no game ends.
        function close(title, picture, pixelArt, stuck) {
            tc.shell.closeState = { instance: "", appId: "org.example.Racer", title: title, picture: picture, pixelArt: pixelArt,
                                    stuck: stuck, killing: false }
            tc.shell.launchState = null
            const splash = findChild(tc.shell, "launchSplash")
            tryVerify(() => splash.closing && splash.opacity === 1 && splash.offersForceQuit === stuck)
        }

        // The states of a launch and of a close, from the fewest lines to the most.
        readonly property var splashStates: [{ name: "launch" }, { name: "starting", started: true }, { name: "slow", started: true, slow: true },
                                       { name: "closing", closing: true }, { name: "stuck", closing: true, stuck: true },
                                       { name: "killing", closing: true, killing: true }]
        function enter(splash, state) {
            for (const key of ["started", "slow", "closing", "stuck", "killing"])
                splash[key] = state[key] ?? false
            waitForRendering(splash)
        }
        function topOf(splash, item) { return item.mapToItem(splash, 0, 0).y }

        function sizes() {
            const rows = []
            for (const u of [1, 1.25, 1.5, 2])
                for (const overscan of [0, 0.05, 0.1])
                    rows.push({ tag: u * 100 + " %, safe area " + overscan * 100 + " %", u: u, overscan: overscan })
            return rows
        }

        // It covers every state's words and never moves while they change.
        function test_the_bed_stands_still_over_every_state_data() { return sizes() }
        function test_the_bed_stands_still_over_every_state(data) {
            DeviceSettings.overscan = data.overscan
            for (const title of ["Go", "Ashen Odyssey", tc.longTitle]) {
                const splash = createTemporaryObject(splashComponent, host, { u: data.u, title: title })
                const bed = findChild(splash, "launchBed"), label = findChild(splash, "launchTitle")
                waitForRendering(splash)
                const place = [bed.y, bed.width, bed.textRight, bed.textTop]
                for (const state of tc.splashStates) {
                    enter(splash, state)
                    compare([bed.y, bed.width, bed.textRight, bed.textTop].join(), place.join(), title + ", " + state.name)
                    verify(bed.textTop <= topOf(splash, label) - 16 * data.u + 0.5, title + ", " + state.name + ": over the title's accents")
                    for (const name of ["launchTitle", "launchStatus", "launchDetail"]) {
                        const text = findChild(splash, name)
                        if (text.visible)
                            verify(bed.textRight >= text.mapToItem(splash, text.contentWidth, 0).x - 0.5, title + ", " + state.name + ": to the end of " + name)
                    }
                }
                splash.destroy()
            }
        }

        // The block stays in its room in every state, at every size and in both languages, and what is said about the title is always
        // whole. At 200 % with a 10 % safe area the last step is 3 px short of it: inside the safe area all the same.
        function test_the_words_have_their_room_data() {
            const rows = []
            for (const lang of ["en", "tr"])
                for (const size of sizes())
                    rows.push(Object.assign({}, size, { tag: lang + ", " + size.tag, lang: lang }))
            return rows
        }
        function test_the_words_have_their_room(data) {
            DeviceSettings.overscan = data.overscan
            DeviceSettings.language = data.lang
            const ends = data.lang === "tr" ? { closing: " kapanıyor…", stuck: " yanıt vermiyor", killing: " zorla kapatılıyor…" }
                                            : { closing: "…", stuck: " is not responding", killing: "…" }
            const slack = data.u === 2 && data.overscan === 0.1 ? 2 * data.u : 0.5
            for (const title of ["Go", "Ashen Odyssey", tc.longTitle]) {
                const splash = createTemporaryObject(splashComponent, host, { u: data.u, title: title })
                const label = findChild(splash, "launchTitle"), status = findChild(splash, "launchStatus"), detail = findChild(splash, "launchDetail")
                const top = splash.height * data.overscan + Theme.spaceM * data.u
                for (const state of tc.splashStates) {
                    enter(splash, state)
                    const where = title + ", " + state.name
                    verify(topOf(splash, label) >= top - slack, where + ": the title starts at " + topOf(splash, label) + ", its room at " + top)
                    verify(!status.truncated && !detail.truncated && detail.lineCount === 1, where + ": the lines under it are whole")
                    if (state.closing)
                        verify(status.text.endsWith(ends[state.name]) && status.text.indexOf("……") < 0, where + ": " + status.text)
                    if (title === tc.longTitle && state.closing)
                        verify(status.text.indexOf("The Extra") >= 0 && status.text.indexOf("…") > 0, where + ": the name is cut, not gone: " + status.text)
                }
                splash.destroy()
            }
        }

        // A name that fits is written as it is, its own ellipses too.
        function test_a_names_own_ellipses_stay() {
            const splash = createTemporaryObject(splashComponent, host, { u: 1, title: "Wait…… What" })
            enter(splash, tc.splashStates.find(s => s.name === "closing"))
            compare(findChild(splash, "launchStatus").text, "Closing Wait…… What…")
        }

        // The title gives way only where what shows has no room: a launch has its two lines at 200 % too, until Close comes.
        function test_what_gives_way_and_in_which_order_data() {
            return [{ tag: "100 %, stuck", u: 1, state: "stuck", step: 0 }, { tag: "125 %, stuck", u: 1.25, state: "stuck", step: 0 },
                    { tag: "200 %, starting", u: 2, state: "starting", step: 0 }, { tag: "200 %, slow", u: 2, state: "slow", step: 1 },
                    { tag: "200 %, closing", u: 2, state: "closing", step: 0 }, { tag: "200 %, stuck", u: 2, state: "stuck", step: 1 },
                    { tag: "200 %, stuck, Turkish", u: 2, state: "stuck", step: 1, lang: "tr" },
                    { tag: "200 %, stuck, safe area 10 %", u: 2, overscan: 0.1, state: "stuck", step: 2 }]
        }
        function test_what_gives_way_and_in_which_order(data) {
            DeviceSettings.overscan = data.overscan ?? 0.05
            DeviceSettings.language = data.lang ?? "en"
            const splash = createTemporaryObject(splashComponent, host, { u: data.u, title: tc.longTitle })
            enter(splash, tc.splashStates.find(s => s.name === data.state))
            const label = findChild(splash, "launchTitle")
            compare([splash.titleStep, label.lineCount, label.font.pixelSize],
                    [data.step, data.step === 0 ? 2 : 1, Math.round((data.step < 2 ? Theme.typeHero : Theme.typeDisplay) * data.u)])
            verify(label.truncated)
        }

        // Every word where it really stands, over the brightest and the darkest art on every theme: large text 3:1, small 4.5:1.
        function test_the_words_read_over_any_picture_data() {
            return sizes().concat([{ tag: "200 %, Turkish", u: 2, overscan: 0.05, lang: "tr" }, { tag: "200 %, safe area 10 %, Turkish", u: 2, overscan: 0.1, lang: "tr" }])
        }
        function test_the_words_read_over_any_picture(data) {
            DeviceSettings.overscan = data.overscan
            DeviceSettings.language = data.lang ?? "en"
            const splash = createTemporaryObject(splashComponent, host, { u: data.u, title: tc.longTitle })
            const bed = findChild(splash, "launchBed")
            const weak = []
            for (const state of tc.splashStates) {
                enter(splash, state)
                for (const [name, ink, over, fill, floor] of [["launchTitle", "text", 7, "", 3], ["launchStatus", "text", 0, "", 4.5], ["launchDetail", "textDim", 0, "", 4.5],
                                                              ["launchClose", "text", 0, "focusFill", 4.5], ["launchForceQuit", "text", 0, "focusFill", 4.5]]) {
                    const item = findChild(splash, name)
                    if (!item.visible)
                        continue
                    const right = item.mapToItem(splash, item.contentWidth ?? item.width, 0).x / splash.width
                    const y = topOf(splash, item) - over * data.u
                    for (const key of Themes.keys) {
                        const t = Themes.snapshot(Themes.byKey(key))
                        for (const art of [Qt.rgba(1, 1, 1, 1), Qt.rgba(0, 0, 0, 1)]) {
                            const shaded = ThemeMath.homeShaded(t, art, right, y / splash.height, bed.textRight / splash.width, (y - bed.textTop) / data.u)
                            const ratio = ThemeMath.contrast(t[ink], fill !== "" ? ThemeMath.over(t[fill], shaded) : shaded)
                            if (ratio < floor)
                                weak.push(state.name + " " + name + ": " + ratio.toFixed(2) + " on " + key)
                        }
                    }
                }
            }
            compare(weak.join("; "), "")
        }

        // A splash that ends fades out as it was: its picture, its words and their shade do not go before it.
        function test_the_splash_fades_out_as_it_was_data() { return [{ tag: "launch" }, { tag: "closing", closing: true }] }
        function test_the_splash_fades_out_as_it_was(data) {
            start()
            const picture = artFixtures + "/playhero.png"
            const splash = launch("Ashen Odyssey", picture, false)
            if (data.closing)
                close("Ashen Odyssey", picture, false, false)
            const bed = findChild(splash, "launchBed"), status = findChild(splash, "launchStatus")
            const now = () => [splash.title, splash.picture, status.text, bed.textRight, bed.textTop].join()
            const was = now()
            verify(splash.title !== "" && status.text !== "" && bed.visible)
            Theme.motionFactor = 1.0        // the subject is the way
            if (data.closing)
                tc.shell.endClose()
            else
                tc.shell.endLaunch(true)
            compare(splash.shown, false)
            compare(now(), was, "as it starts to fade")
            tryVerify(() => splash.opacity > 0 && splash.opacity < 1, 2000, "on the way")
            compare(now(), was, "half way")
            tryVerify(() => !splash.visible, 3000)
            compare([splash.title, splash.picture], ["", ""], "then the picture is let go")
        }

        // ---- on a GPU (dev.ps1 shots) -----------------------------------------------------------------

        function test_zz_screenshots_data() {
            const rows = []
            for (const [picture, theme] of [["snapwhite", "aurora"], ["snapblack", "daylight"], ["playhero", "dreamglass"]])
                for (const [ui, lang] of [[100, "en"], [125, "en"], [200, "en"], [200, "tr"]])
                    rows.push({ tag: picture + "-" + theme + "-" + ui + (lang === "en" ? "" : "-" + lang), picture: picture, theme: theme, ui: ui, lang: lang })
            return rows
        }
        function test_zz_screenshots(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            DeviceSettings.theme = data.theme
            DeviceSettings.language = data.lang
            Display.setUiScale(data.ui)
            start()
            tryCompare(Theme, "mix", 1, 3000)
            const picture = artFixtures + "/" + data.picture + ".png"
            const pixelArt = data.picture.startsWith("snap")        // over the whole screen; a wide file of one colour is not at hand
            launch("Ashen Odyssey", picture, pixelArt)
            wait(900)
            grabImage(tc.shell).save(shotsDir + "/launch-shade-" + data.tag + ".png")
            close("The Extraordinarily Long Adventures of the Lighthouse Keeper", picture, pixelArt, true)
            wait(900)
            grabImage(tc.shell).save(shotsDir + "/launch-shade-stuck-" + data.tag + ".png")
        }

        // The pixels are those of ThemeMath.homeShaded, which the contrast gate measures.
        function test_zz_the_drawn_shade_is_the_measured_one_data() { return Themes.keys.map(key => ({ tag: key })) }
        function test_zz_the_drawn_shade_is_the_measured_one(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            DeviceSettings.theme = data.tag
            tryCompare(Theme, "mix", 1, 3000)
            const black = data.tag === "daylight"
            const splash = createTemporaryObject(splashComponent, host, { u: 1, title: "Ashen Odyssey", appId: "", pixelArt: true,
                                                                          picture: artFixtures + (black ? "/snapblack.png" : "/snapwhite.png") })
            tryVerify(() => findChild(splash, "launchArt").pictureReady && splash.opacity === 1, tc.decodeMs)
            const bed = findChild(splash, "launchBed")
            waitForRendering(splash)
            const image = grabImage(splash), k = image.width / 1920
            for (const x of [20, 60, 1000, 1200, 1500, 1880]) {           // clear of the words
                for (const y of [20, 300, 500, 640, 760, 900, 1060]) {
                    const px = Math.floor(x * k), py = Math.floor(y * k)
                    const cx = (px + 0.5) / image.width, cy = (py + 0.5) / image.height
                    const want = ThemeMath.homeShaded(Theme, black ? Qt.rgba(0, 0, 0, 1) : Qt.rgba(1, 1, 1, 1), cx, cy, bed.textRight / 1920, cy * 1080 - bed.textTop)
                    const got = image.pixel(px, py)
                    verify(Math.abs(got.r - want.r) < 0.012 && Math.abs(got.g - want.g) < 0.012 && Math.abs(got.b - want.b) < 0.012,
                           "at " + x + "," + y + ": " + got + ", wanted " + want)
                }
            }
        }
    }
}
