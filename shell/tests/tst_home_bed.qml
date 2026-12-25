import QtQuick
import QtTest
import RuyaShell

// The text bed under Home's words (RUY-2218, 04 §5.7 "Shade on the artwork"): the kit's `TextBed`, the one of the game page
// (tst_page_artwork), at the hero's title, buttons and row title wherever they stand. Its places and what makes it move are
// here, the contrast in tst_theme_contrast, the top bar's light over it in tst_tray_ink. That the pixels are those sums is
// measured in `dev.ps1 shots`. The rows' shade under the names below the cards (RUY-2229) is here too. Signs in as "Ada" (p2, no PIN).
Item {
    id: host
    width: 1920
    height: 1080

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    TestCase {
        id: tc
        name: "HomeBed"
        when: windowShown

        property Shell shell: null
        property real usualMotion: 1
        readonly property int decodeMs: 20000       // the deadline of a picture's decode; every wait is on its condition

        function initTestCase() { usualMotion = Theme.motionFactor }
        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            Session.mockReset()
        }
        function cleanup() {
            DeviceSettings.theme = "dreamglass"
            DeviceSettings.effectsQuality = "high"
            DeviceSettings.overscan = 0.05
            Display.setUiScale(0)
            Theme.motionFactor = tc.usualMotion
            host.width = 1920
            host.height = 1080
        }

        function find(name) { return findChild(tc.shell, name) }
        function column() { return find("homeColumn") }
        function front() { return find("heroArt").showB ? find("heroArtB") : find("heroArtA") }

        function start(scenario, w, h) {
            host.width = w ?? 1920
            host.height = h ?? 1080
            Library.resetMockForTests(scenario ?? "")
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
            tryVerify(() => find("homePlay").activeFocus, 2000, "Play takes the focus after sign-in")
            tryVerify(() => Library.items.some(i => i.source === "steam"), 2000, "Ada's Steam games are listed")
        }
        function showArt(name) {
            const picture = artFixtures + "/" + name + ".png"
            find("heroArt").show({ id: "test:" + name, title: "Hero", art: name.startsWith("snap") ? { snap: picture } : { hero: picture } })
            tryVerify(() => front().picture === picture && !find("heroArt").fading && front().pictureReady, tc.decodeMs, name + " is in front")
        }

        function rightOf(item, width) { return item.mapToItem(tc.shell, width, 0).x }
        function topOf(item) { return item.mapToItem(tc.shell, 0, 0).y }
        // The right end of the hero's words and buttons (with a focus ring), and of the current row's title.
        function heroEnd() {
            const ring = (Theme.focusRingOffset + Theme.focusRingWidth) * tc.shell.u
            return Math.max(rightOf(find("heroTitle"), find("heroTitle").contentWidth), rightOf(find("homeDetails"), find("homeDetails").width) + ring)
        }
        function rowEnd() { return rightOf(find("homeRowPill_continue"), find("homeRowPill_continue").width) }
        // `rightEnd`: a function, as a new title or a new size is laid out a moment later.
        // The bed is whole up to it and clear 27 % of the width further on; clear 176 above `top` and whole from 184 below it.
        function checkBed(rightEnd, top, where) {
            const bed = find("homeBed"), u = tc.shell.u
            tryVerify(() => bed.textRight === bed.settledRight && Math.abs(bed.solidX * bed.width - rightEnd()) < 0.5, 3000, where + ": whole up to the words' end")
            const right = rightEnd()
            fuzzyCompare(bed.x + bed.width, right + 0.27 * tc.shell.width, 0.5, where)
            fuzzyCompare(bed.y, top - 176 * u, 0.5, where)
            fuzzyCompare(bed.y + bed.solidY * bed.height, top + 184 * u, 0.5, where)
            fuzzyCompare(bed.y + bed.height, tc.shell.height, 0.5, where)
            fuzzyCompare(bed.solid.a, 0.9, 0.005)
            compare([bed.settledRight, bed.settledTop].map(Math.round), [bed.textRight, bed.textTop].map(Math.round), where + ": the bar's light has the same place")
        }

        // A shell is made before it has a size, and the rows' shade takes its strength from their place: a number then too.
        function test_a_shell_without_a_size_has_numbers_for_the_shade() {
            host.width = host.height = 0
            tc.shell = createTemporaryObject(shellComponent, host)
            compare(tc.shell.u, 0)
            compare([column().cardWidth, column().rowsTop, find("homeRowsShade").namesTop], [0, 0, 0])
            host.width = 1920
            host.height = 1080
            fuzzyCompare(find("homeRowsShade").namesTop, column().rowsTop + column().rowHeight - column().nameHeight, 0.01)
            verify(column().cardWidth > 0)
        }

        // At rest and in the rows, where the hero stays and where it fades out: the bed's top line is then 134 above the row's title.
        function test_the_bed_is_at_the_words_data() {
            return [{ tag: "1080p", h: 1080, scale: 100, overscan: 0.05, hero: true }, { tag: "720p", h: 720, scale: 100, overscan: 0.05, hero: true },
                    { tag: "125 %", h: 1080, scale: 125, overscan: 0.05, hero: false }, { tag: "200 %", h: 1080, scale: 200, overscan: 0.05, hero: false },
                    { tag: "10 % overscan", h: 1080, scale: 100, overscan: 0.1, hero: false }]
        }
        function test_the_bed_is_at_the_words(data) {
            Display.setUiScale(data.scale)
            DeviceSettings.overscan = data.overscan
            start("", data.h * 16 / 9, data.h)
            const hero = find("heroBlock")
            const heroTop = () => topOf(hero) - 16 * tc.shell.u         // over the title's line box: accents rise out of it
            checkBed(() => Math.max(heroEnd(), rowEnd()), heroTop(), "at rest")
            keyClick(Qt.Key_Down)
            tryVerify(() => column().lift === 1)
            compare(hero.opacity, data.hero ? 1 : 0)
            if (data.hero)
                checkBed(() => Math.max(heroEnd(), rowEnd()), heroTop(), "in the rows")
            else
                checkBed(rowEnd, topOf(find("homeRow_continue")) - 134 * tc.shell.u, "in the rows, the hero gone")
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Up)
            tryVerify(() => column().lift === 0)
            checkBed(() => Math.max(heroEnd(), rowEnd()), heroTop(), "at rest again")
        }

        function test_the_bed_ends_with_the_words() {
            start()
            const hero = find("heroBlock")
            for (const title of ["Go", "Ashen Odyssey", "The Extraordinarily Long Adventures of the Lighthouse Keeper and the Sea"]) {
                hero.title = title
                checkBed(() => Math.max(heroEnd(), rowEnd()), topOf(hero) - 16 * tc.shell.u, title)
            }
            verify(find("heroTitle").truncated)
            hero.title = "Go"
            find("homeRow_continue").title = "A row whose title is much longer than the hero's buttons are"
            verify(rowEnd() > heroEnd())
            checkBed(rowEnd, topOf(hero) - 16 * tc.shell.u, "the row's title is wider")
        }

        // ---- the names below the cards (RUY-2229) ----

        // Every name that shows, where it really stands, to the last card the screen's edge cuts: 4.5:1 over the brightest and the
        // darkest art on every theme; a card the safe area cuts is drawn at `peekOpacity`, and its name keeps the 3:1 of a peek row.
        function test_the_names_read_over_any_picture_data() {
            const rows = []
            for (const ui of [100, 125, 150, 200])
                for (const overscan of [0, 0.05, 0.1])
                    rows.push({ tag: ui + " %, safe area " + overscan * 100 + " %", ui: ui, overscan: overscan })
            return rows
        }
        function test_the_names_read_over_any_picture(data) {
            Display.setUiScale(data.ui)
            DeviceSettings.overscan = data.overscan
            start()
            const shade = find("homeRowsShade"), bed = find("homeBed"), row = find("homeRow_continue"), list = find("homeCards_continue")
            compare(shade.visible, false, "nothing of it at rest")
            keyClick(Qt.Key_Down)
            tryVerify(() => column().lift === 1 && bed.textRight === bed.settledRight)
            waitForRendering(tc.shell)
            compare(shade.opacity, 1)
            const w = tc.shell.width, h = tc.shell.height, u = tc.shell.u
            const cards = list.contentItem.children.filter(c => c instanceof CoverCard && c.visible && rightOf(c, 0) < w && rightOf(c, c.width) > 0)
            verify(cards.length >= 4, "cards: " + cards.length)
            const titleTop = topOf(row) / h
            const weak = []
            for (const card of cards) {
                const label = findChild(card, "artCardTitle"), y = topOf(label) / h
                verify(y * h >= shade.namesTop - 0.5 || card.focused, "the shade is whole at the names")
                const cut = card.opacity < 1
                for (const x of [Math.max(0, rightOf(label, 0)), Math.min(w, rightOf(label, label.width))]) {
                    for (const key of Themes.keys) {
                        const t = Themes.snapshot(Themes.byKey(key))
                        for (const art of [Qt.rgba(1, 1, 1, 1), Qt.rgba(0, 0, 0, 1)]) {
                            const rows = ThemeMath.homeRowsShadeAt(t.artCaptionFade, y, titleTop, shade.namesTop / h)
                            const ground = ThemeMath.homeShaded(t, art, x / w, y, bed.textRight / w, (y * h - bed.textTop) / u, rows)
                            const ratio = ThemeMath.contrast(Qt.alpha(t.text, cut ? Theme.peekOpacity : 1), ground)
                            if (ratio < (cut ? 3 : 4.5))
                                weak.push(ratio.toFixed(2) + " on " + key + " at x " + Math.round(x))
                        }
                    }
                }
            }
            compare(weak.join("; "), "")
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Up)
            tryVerify(() => column().lift === 0)
            compare(shade.visible, false, "it goes with the rows")
        }

        // For another game the bed goes with the fade of the art, it does not jump.
        function test_the_bed_changes_as_the_art_fades() {
            start()
            const bed = find("homeBed"), hero = find("heroBlock")
            hero.title = "Go"
            tryVerify(() => bed.textRight === bed.settledRight)
            Theme.motionFactor = 1.0        // the subject is the way
            const from = bed.textRight
            hero.title = "The Extraordinarily Long Adventures"
            compare(bed.textRight, from)
            tryVerify(() => bed.textRight > from && bed.textRight < bed.settledRight, 2000, "on the way")
            tryVerify(() => bed.textRight === bed.settledRight, 3000)
        }

        // Nothing of it moves while Home stands, on any tier, and it brings no layer.
        function test_the_bed_is_still_at_rest_data() { return [{ tag: "high" }, { tag: "performance" }] }
        function test_the_bed_is_still_at_rest(data) {
            DeviceSettings.effectsQuality = data.tag
            start()
            const bed = find("homeBed")
            let changes = 0
            for (const inRows of [false, true]) {
                if (inRows)
                    keyClick(Qt.Key_Down)
                tryVerify(() => column().lift === (inRows ? 1 : 0) && bed.textRight === bed.settledRight)
                const note = () => ++changes
                for (const signal of [bed.yChanged, bed.widthChanged, bed.heightChanged, bed.solidChanged])
                    signal.connect(note)
                wait(500)
                compare(changes, 0)
                for (const signal of [bed.yChanged, bed.widthChanged, bed.heightChanged, bed.solidChanged])
                    signal.disconnect(note)
                verify(bed.visible)
                for (const item of [bed, findChild(bed, "homeBedShader"), findChild(bed, "homeBedPlain")])
                    compare(item.layer.enabled, false)
            }
        }

        // ---- on a GPU (dev.ps1 shots) -----------------------------------------------------------------

        // A bright, a dark and an ordinary wide picture; the sizes are device pixels, whatever the desktop's scale.
        function test_zz_screenshots_data() {
            const rows = []
            for (const [picture, theme] of [["snapwhite", "aurora"], ["snapblack", "daylight"], ["playhero", "dreamglass"]])
                for (const [w, h, ui] of [[1920, 1080, 100], [3840, 2160, 100], [1920, 1080, 125], [1920, 1080, 200]])
                    rows.push({ tag: picture + "-" + theme + "-" + h + "p" + (ui > 100 ? "-" + ui : ""), picture: picture, theme: theme, w: w, h: h, ui: ui })
            return rows
        }
        function test_zz_screenshots(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            DeviceSettings.theme = data.theme
            Display.setUiScale(data.ui)
            start("covers:" + artFixtures, data.w / Screen.devicePixelRatio, data.h / Screen.devicePixelRatio)
            tryCompare(Theme, "mix", 1, 3000)
            find("heroBlock").title = "Ashen Odyssey"
            for (const place of ["", "rows-"]) {
                if (place !== "")
                    keyClick(Qt.Key_Down)
                tryVerify(() => column().lift === (place !== "" ? 1 : 0))
                showArt(data.picture)
                wait(900)
                grabImage(tc.shell).save(shotsDir + "/home-bed-" + place + data.tag + ".png")
                if (place !== "") {         // the same without the rows' shade, to compare
                    const shade = find("homeRowsShade")
                    shade.visible = false
                    wait(100)
                    grabImage(tc.shell).save(shotsDir + "/home-names-none-" + data.tag + ".png")
                    shade.visible = true
                } else {                    // the same without the bed, to compare
                    const bed = find("homeBed")
                    bed.opacity = 0
                    wait(100)
                    grabImage(tc.shell).save(shotsDir + "/home-bed-none-" + data.tag + ".png")
                    bed.opacity = 1
                }
            }
        }

        // The pixels are those of ThemeMath.homeShaded, which the contrast gate measures, and under the bar those its light counts.
        function test_zz_the_drawn_shade_is_the_measured_one_data() { return Themes.keys.map(key => ({ tag: key })) }
        function test_zz_the_drawn_shade_is_the_measured_one(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            DeviceSettings.theme = data.tag
            start("covers:" + artFixtures)
            tryCompare(Theme, "mix", 1, 3000)
            const black = data.tag === "daylight"
            const art = black ? Qt.rgba(0, 0, 0, 1) : Qt.rgba(1, 1, 1, 1)
            const bed = find("homeBed"), light = find("barLight")
            for (const place of ["rest", "rows"]) {
                if (place === "rows")
                    keyClick(Qt.Key_Down)
                tryVerify(() => column().lift === (place === "rows" ? 1 : 0))
                showArt(black ? "snapblack" : "snapwhite")
                for (const item of [column(), find("heroBlock")])      // the shade alone
                    item.opacity = 0
                tryVerify(() => bed.textRight === bed.settledRight)
                waitForRendering(tc.shell)
                const image = grabImage(tc.shell), k = image.width / 1920
                image.save(shotsDir + "/home-bed-shade-" + place + "-" + data.tag + ".png")
                // Clear of the top bar and its shadow, and of the hint shade.
                for (const x of [20, 60, 700, 1000, 1300, 1500, 1880]) {
                    for (const y of [20, 230, 300, 420, 500, 640, 720, 860]) {
                        const px = Math.floor(x * k), py = Math.floor(y * k)
                        const cx = (px + 0.5) / image.width, cy = (py + 0.5) / image.height
                        const right = bed.textRight / tc.shell.width, below = (cy * tc.shell.height - bed.textTop) / tc.shell.u
                        const rows = place === "rows" ? ThemeMath.homeRowsShadeAt(Theme.artCaptionFade, cy, column().rowsTop / tc.shell.height, find("homeRowsShade").namesTop / tc.shell.height) : 0
                        const want = ThemeMath.homeShaded(Theme, art, cx, cy, right, below, rows), got = image.pixel(px, py)
                        verify(Math.abs(got.r - want.r) < 0.012 && Math.abs(got.g - want.g) < 0.012 && Math.abs(got.b - want.b) < 0.012,
                               place + " at " + x + "," + y + ": " + got + ", wanted " + want)
                        fuzzyCompare(light.bedAt(cx, cy), ThemeMath.textBedAt(cx, right, below), 0.0001)
                    }
                }
            }
        }
    }
}
