import QtQuick
import QtTest
import RuyaShell

// The game page on the whole screen (04 §5.16, 02 §1.8, RUY-2153): where the header and the blocks stand at every UI size, the
// order of the blocks, what the focus does to the column and the artwork, a page with no button, the facts line, what the
// console draws under the artwork, and the picture a game starts and closes with. What each state offers is in tst_game_page.
// Signs in as "Ada" (p2, a Standard profile).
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
        name: "GamePageScreen"
        when: windowShown

        property Shell shell: null
        readonly property string puzzle: "flatpak:org.example.Puzzle"
        readonly property string hopper: "flatpak:play.com.example.starhopper"
        readonly property string steam: "steam:730"
        readonly property string today: "2026-11-07"

        function find(name) { return findChild(tc.shell, name) }
        function slot() { return tc.shell.slots[tc.shell.slots.length - 1] }
        function page() { return tc.shell.slots.length > 0 ? slot().page : null }
        function part(name) { return findChild(page(), name) }
        function at(item) { return item.mapToItem(tc.shell, 0, 0) }
        function barFoot() { return find("sectionNav").y + find("sectionNav").height }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.reducedMotion = false
            DeviceSettings.language = "en"
            Display.setUiScale(100)
            Library.resetMockForTests("")
            Session.mockReset()
            Store.mockReset()
            Play.mockReset()
            Usage.mockReset()
        }
        function cleanup() {
            Display.setUiScale(100)
            DeviceSettings.theme = "dreamglass"
            DeviceSettings.overscan = 0.05
            DeviceSettings.language = "en"
            DeviceSettings.reducedMotion = false
            DeviceSettings.wallpaper = ""
            Store.mockPauseJobs(false)
            host.width = 1920
            host.height = 1080
        }

        function start(id) {
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(shellComponent, host)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            tryVerify(() => find("profileList").activeFocus, 2000)
            Profiles.switchTo(id ?? "p2", "")
            tryCompare(Profiles, "activeProfile", id ?? "p2")
            tryVerify(() => Library.items.length > 0 && Store.available && Store.catalogue.length > 0)
            tryVerify(() => find("homePlay")?.activeFocus || find("homeDetails")?.activeFocus, 2000)    // a port without its copy has Details
        }
        function open(params, focusName) {
            tc.shell.openPage("appDetail", params)
            tryVerify(() => page() && slot().settled, 3000, "the page stands")
            tryVerify(() => part(focusName ?? "detailPrimary")?.activeFocus ?? false, 2000, "the focus is on " + (focusName ?? "detailPrimary"))
            tryVerify(() => page().detailsReady || page().appId === "" || page().app.id === undefined, 3000)
        }
        function run(app, ago, secs) {
            const d = new Date(Date.UTC(2026, 10, 7 - ago, 18, 0))
            return { appId: app, start: d.getTime() / 1000, seconds: secs, reason: "quit", day: d.toISOString().slice(0, 10) }
        }
        function seedRuns(profile) {
            Usage.mockSetData(profile ?? "p2", [run("org.example.Racer", 1, 5400), run("org.example.Puzzle", 0, 1800)], today)
        }
        function glided() {
            const column = part("detailColumn")
            tryVerify(() => Math.abs(column.y + page().offset) < 0.5, 2000, "the column has come to rest")
        }

        // ---- the first screen ----

        function test_the_first_screen_data() {
            const rows = []
            for (const size of [[1280, 720], [1920, 1080]])
                for (const ui of [100, 125, 150, 200])
                    rows.push({ tag: size[1] + "p " + ui + " %", w: size[0], h: size[1], ui: ui })
            rows.push({ tag: "1080p 150 %, safe area 10 %", w: 1920, h: 1080, ui: 150, overscan: 0.1 })
            return rows
        }
        function test_the_first_screen(data) {
            DeviceSettings.overscan = data.overscan ?? 0.05
            host.width = data.w
            host.height = data.h
            Display.setUiScale(data.ui)
            start()
            open({ appId: "org.example.Racer" })
            const u = page().u
            const header = part("detailHeader")
            const shade = find("hintShade").y
            fuzzyCompare(at(header).x, tc.shell.marginX, 0.5, "on the safe area's left edge")
            fuzzyCompare(at(header).y, 0, 0.5, "the header's coordinates are the screen's")
            compare(header.cover.visible, data.ui < 200 && data.overscan === undefined)
            if (data.ui === 100)
                fuzzyCompare(header.coverBottom / u, 702, 1)
            if (data.ui === 125)
                fuzzyCompare(header.coverHeight / u, 338, 1)
            verify(header.textTop >= barFoot() + (header.roomStep < 6 ? Theme.spaceM * u : 0) - 0.5, "nothing under the top bar")
            verify(!part("pageTitle") || !part("pageTitle").visible, "no page title")
            for (const bar of ["statusTray", "sectionNav"])
                verify(find(bar).visible && find(bar).enabled && find(bar).opacity === 1, bar + ": the whole top bar")
            const first = part("detailScreenshotsSection")
            const heading = part("screenshotsHeading")
            fuzzyCompare(at(first).y, header.coverBottom + Theme.spaceXxl * u, 1, "Screenshots is the first block")
            // Of the heading its words: the shade is clear where it starts, and the line's own foot is a pixel lower on Linux.
            const reads = at(heading).y + heading.baselineOffset < shade
            compare(reads, data.ui <= 150 && data.overscan === undefined, "its heading shows, or the buttons stand lower")
            if (data.ui <= 150) {
                if (!reads)
                    fuzzyCompare(header.coverBottom, shade - 28 * u, 1)
                else if (data.ui < 150)
                    verify(at(part("screenshotStrip")).y + Theme.spaceM * u + 28 * u <= shade, "and some of its content")
            }
        }

        // The header's words over the brightest and the darkest artwork, where they really stand, with a name and lines as long as
        // the column takes: large text 3:1, small text 4.5:1, on every theme (04 §5.16 "Contrast"). At 100 % the bed is not lifted.
        function test_the_words_read_at_every_size_data() {
            const rows = []
            for (const ui of [100, 125, 150, 200])
                for (const overscan of [0, 0.05, 0.1])
                    rows.push({ tag: ui + " %, safe area " + overscan * 100 + " %", ui: ui, overscan: overscan })
            return rows
        }
        function test_the_words_read_at_every_size(data) {
            DeviceSettings.overscan = data.overscan
            Display.setUiScale(data.ui)
            start()
            open({ appId: "org.example.Racer" })
            const header = part("detailHeader"), artwork = find("detailArtwork"), u = page().u
            header.title = "The Extraordinarily Long Adventures of the Lighthouse Keeper and the Sea"
            header.facts = ["A maker whose name is long as well", "Last played yesterday", "Played for 128 hours in all, more or less"]
            tryVerify(() => header.titleLabel.truncated || header.titleLabel.lineCount > 1, 2000)
            waitForRendering(tc.shell)
            const words = [[header.titleLabel, 7 * u, 3]]              // accents rise out of the line box, on Linux by 7
            for (const label of [header.factsLabel, header.summaryLabel]) {
                if (label.visible)
                    words.push([label, 0, 4.5])
            }
            const weak = []
            for (const [label, over, floor] of words) {
                const from = at(label), right = (from.x + label.contentWidth) / tc.shell.width
                const above = (artwork.coverBottom - from.y + over) / u
                const rise = Math.max(0, (artwork.coverBottom - artwork.textTop) / u - ThemeMath.pageArt.bedText)
                let low = 22, where = ""
                for (const key of Themes.keys) {
                    const t = Themes.snapshot(Themes.byKey(key))
                    for (const art of [Qt.rgba(1, 1, 1, 1), Qt.rgba(0, 0, 0, 1)]) {
                        const ratio = ThemeMath.contrast(t.text, ThemeMath.pageArtShaded(t, art, right, above, artwork.textRight / tc.shell.width, rise))
                        if (ratio < low) {
                            low = ratio
                            where = key
                        }
                    }
                }
                if (low < floor)
                    weak.push(label.objectName + ": " + low.toFixed(2) + " on " + where + " at x " + Math.round(right * tc.shell.width))
            }
            compare(weak.join("; "), "")
            if (data.ui === 100)
                compare(findChild(artwork, "pageArtBed").lift, 0, "the bed as designed")
        }

        // The rings of the header's buttons and of every block's stop are whole: inside the view, at the top and at the sides.
        function test_no_ring_is_cut_data() {
            return [{ tag: "100 %", ui: 100 }, { tag: "150 %", ui: 150 }, { tag: "200 %", ui: 200 }]
        }
        function test_no_ring_is_cut(data) {
            Display.setUiScale(data.ui)
            seedRuns()
            start()
            open({ appId: "org.example.Racer" })
            const u = page().u
            const reach = (Theme.focusRingOffset + Theme.focusRingWidth) * u
            let last = null
            let stops = 0
            for (let i = 0; i < 30; ++i) {
                glided()
                const stop = tc.shell.Window.activeFocusItem
                if (stop === last)
                    break
                last = stop
                ++stops
                const top = at(stop).y
                verify(at(stop).x - reach >= 0 && at(stop).x + stop.width + reach <= tc.shell.width + 0.5, stop + " at the sides")
                verify(top - reach >= barFoot(), stop + " at the top: " + top)
                if (stop.height < find("hintShade").y - barFoot() - 2 * Theme.spaceM * u)
                    verify(top + stop.height + reach <= find("hintBar").y, stop + " above the hints: " + (top + stop.height))
                tryCompare(stop, "opacity", 1)
                keyClick(Qt.Key_Down)
            }
            verify(stops > 6, "the way down passed " + stops + " stops")
        }

        // ---- the blocks ----

        function test_the_blocks_stand_in_the_approved_order() {
            seedRuns()
            start()
            open({ appId: "org.example.Racer" })
            tryVerify(() => part("detailActivitySection").visible)
            const names = ["detailHeader", "detailScreenshotsSection", "detailAboutSection", "detailActivitySection", "detailPermissionsSection",
                           "detailInformation"]
            for (let i = 1; i < names.length; ++i)
                fuzzyCompare(part(names[i]).y, part(names[i - 1]).y + part(names[i - 1]).height + Theme.spaceXxl * page().u, 0.5, names[i])
            compare(part("permissionsHeading").text, "This game can")
        }

        // Your activity leaves out its chart in a narrow page (04 §5.16 "Larger UI"), and nothing of it overlaps before that.
        function test_the_activity_block_at_larger_sizes_data() {
            return [{ tag: "100 %", ui: 100, chart: true }, { tag: "125 %", ui: 125, chart: true }, { tag: "150 %", ui: 150, chart: true },
                    { tag: "200 %", ui: 200, chart: false }]
        }
        function test_the_activity_block_at_larger_sizes(data) {
            Display.setUiScale(data.ui)
            DeviceSettings.language = "tr"
            seedRuns()
            start()
            open({ id: tc.puzzle })
            tryVerify(() => part("detailActivity").visible)
            const chart = part("activityBars")
            compare(chart.visible, data.chart)
            const last = part("activitySessions")
            if (data.chart)
                verify(chart.mapToItem(part("detailActivity"), 0, 0).x >= last.mapToItem(part("detailActivity"), 0, 0).x + last.width, "the chart is beside the numbers")
            for (const name of ["activityTotal", "activityLast", "activitySessions"])
                verify(!part(name).children[1].truncated, name)
        }

        // ---- focus, the column and the artwork ----

        function test_a_block_rests_below_the_bar_over_soft_artwork() {
            Library.resetMockForTests("play")
            start()
            open({ id: tc.hopper })
            const art = find("detailArtwork")
            const header = part("detailHeader")
            tryVerify(() => art.has, 3000)
            verify(!art.blockFocused, "in the header the artwork is sharp")
            const info = part("detailInformation")
            for (let i = 0; i < 12 && !info.stopRows().some(r => r.some(s => s.activeFocus)); ++i)
                keyClick(Qt.Key_Down)
            verify(art.blockFocused)
            glided()
            const column = part("detailColumn")
            const most = column.height - page().viewHeight
            fuzzyCompare(page().offset, Math.min(info.y - 170, most), 1)
            fuzzyCompare(170, barFoot() + Theme.spaceM * page().u, 0.5, "the bar's foot and the usual gap")
            for (let i = 0; i < 20; ++i)
                keyClick(Qt.Key_Up)
            verify(page().atRest)
            compare(page().offset, 0)
            verify(!art.blockFocused, "and sharp again")
            tryCompare(header.cover, "opacity", 1)
        }

        // The note under a Steam game's facts is no stop: the last fact brings it over the hint shade, at every size.
        function test_the_steam_note_comes_with_the_last_fact_data() {
            return [{ tag: "100 %", ui: 100 }, { tag: "150 %", ui: 150 }, { tag: "200 %", ui: 200 }]
        }
        function test_the_steam_note_comes_with_the_last_fact(data) {
            Display.setUiScale(data.ui)
            start()
            open({ id: tc.steam }, "fact_source")
            for (let i = 0; i < 6; ++i)
                keyClick(Qt.Key_Down)
            verify(part("fact_lastPlayed").activeFocus)
            glided()
            const note = part("detailSteamPlayTime")
            verify(at(note).y + note.height <= find("hintShade").y + 0.5, "the note is over the shade")
            verify(at(part("fact_lastPlayed")).y >= barFoot() - 0.5, "with the fact in view")
        }

        // The buttons are one block for Up and Down: left as from the first and entered on it, also over a row of two.
        function test_the_buttons_are_left_and_entered_on_the_first() {
            Library.resetMockForTests("roms")
            start()
            open({ id: "rom:fedcba9876543210fedcba9876543210" })
            keyClick(Qt.Key_Right)
            verify(part("detail_options").activeFocus)
            keyClick(Qt.Key_Down)
            verify(part("fact_source").activeFocus, "from the gear to the first fact")
            keyClick(Qt.Key_Right)
            verify(part("fact_system").activeFocus)
            keyClick(Qt.Key_Up)
            verify(part("detailPrimary").activeFocus, "from the second fact to Play")
        }

        // No button in the header (04 §5.16): the page put the focus on the first block, and stays at rest until Down.
        function test_a_page_with_no_button_opens_at_rest() {
            start()
            open({ id: tc.steam }, "fact_source")
            const art = find("detailArtwork")
            compare(page().offset, 0)
            verify(page().atRest && !art.blockFocused)
            keyClick(Qt.Key_Up)
            verify(find("sectionNav").activeFocus, "above it is the top bar")
            verify(page().atRest)
            keyClick(Qt.Key_Down)
            verify(part("fact_source").activeFocus && page().atRest, "back where it was")
            keyClick(Qt.Key_Down)
            verify(part("fact_source").activeFocus, "the first Down brings up the block that has the focus")
            verify(!page().atRest && art.blockFocused)
            verify(page().offset > 0)
            keyClick(Qt.Key_Down)
            verify(!part("fact_source").activeFocus, "the next one goes on")
            keyClick(Qt.Key_Up)
            verify(part("fact_source").activeFocus)
            verify(!page().atRest)
            keyClick(Qt.Key_Up)
            verify(part("fact_source").activeFocus, "Up from the first block shows the header again")
            verify(page().atRest && !art.blockFocused)
            compare(page().offset, 0)
        }

        // Left and Right walk the facts of a page at rest and leave the header where it is.
        function test_left_and_right_keep_a_page_at_rest() {
            start()
            open({ id: tc.steam }, "fact_source")
            keyClick(Qt.Key_Right)
            verify(part("fact_steamId").activeFocus)
            verify(page().atRest && !find("detailArtwork").blockFocused)
            compare(page().offset, 0)
            keyClick(Qt.Key_Left)
            verify(part("fact_source").activeFocus)
            verify(page().atRest)
            compare(page().offset, 0)
        }

        // The focus of a page with no button is never out of sight: at a large UI size the page opens scrolled so far.
        function test_a_page_with_no_button_shows_its_focus_data() {
            const rows = []
            for (const h of [720, 1080])
                for (const [ui, overscan] of [[100, 0.05], [125, 0.05], [150, 0.05], [200, 0], [200, 0.05]])
                    rows.push({ tag: h + "p " + ui + " %, safe area " + overscan * 100 + " %", w: h * 16 / 9, h: h, ui: ui, overscan: overscan })
            return rows
        }
        function test_a_page_with_no_button_shows_its_focus(data) {
            DeviceSettings.overscan = data.overscan
            host.width = data.w
            host.height = data.h
            Display.setUiScale(data.ui)
            start()
            open({ id: tc.steam }, "fact_source")
            const fact = part("fact_source")
            glided()
            verify(page().atRest)
            compare(page().offset > 0, data.ui === 200, "only where it has to: " + page().offset)
            const header = part("detailHeader")
            if (data.ui < 200)
                verify(header.cover.visible && header.cover.opacity === 1 && header.titleLabel.visible && header.coverHeight >= 200 * page().u - 1,
                       "with the cover and the name: " + header.coverHeight / page().u)
            // The scroll that brings the fact up ends where the title comes to the bar (lead, 2026-12-24): the name and the reason stay.
            const title = part("gameHeaderTitleBox"), reason = part("detailNoLaunch")
            for (let i = 0; i < 10 && isPolishScheduled(tc.shell.Window.window); ++i)
                verify(waitForPolish(tc.shell.Window.window, 2000))
            glided()
            tryCompare(part("gameHeaderLines"), "opacity", 1)
            verify(title.visible && at(title).y >= barFoot() - 0.5, "the title stands below the bar: " + at(title).y)
            verify(reason.visible && at(reason).y > at(title).y, "with the reason under it")
            // The shade starts clear: the fact still reads that far into it.
            const over = at(fact).y + fact.height - find("hintShade").y
            const tight = data.ui === 200 && data.overscan > 0
            verify(over <= (tight ? 24 : 10) * page().u, "the fact ends " + over / page().u + " below the shade's top")
            verify(tight || over <= fact.height / 4, "three quarters of it stand above the shade")
            verify(at(fact).y >= at(reason).y + reason.height)
            if (data.ui === 200) {
                const gap = at(part("detailInformation")).y - at(header).y - header.coverBottom
                fuzzyCompare(gap, (tight ? Theme.spaceM : Theme.spaceXxl) * page().u, 1, "the gap over the first block gave way where it had to")
                keyClick(Qt.Key_Right)
                keyClick(Qt.Key_Left)
                verify(fact.activeFocus && page().atRest)
                compare(at(part("detailInformation")).y - at(header).y - header.coverBottom, gap)
            }
            const place = part("detailInformation").y
            keyClick(Qt.Key_Down)
            verify(!page().atRest && fact.activeFocus)
            waitForRendering(tc.shell)
            compare(part("detailInformation").y, place, "the blocks do not move when the page starts to scroll")
        }

        // The facts change under the focus (an install ends): a fact that stays keeps it, and one that goes gives it to its
        // neighbour.
        function test_a_fact_keeps_the_focus_when_the_facts_change_data() {
            return [{ tag: "stays", from: "fact_license", to: "fact_license" }, { tag: "goes", from: "fact_downloadSize", to: "fact_size" }]
        }
        function test_a_fact_keeps_the_focus_when_the_facts_change(data) {
            start()
            open({ appId: "org.example.Racer" })
            tryVerify(() => part(data.from) !== null)
            part(data.from).forceActiveFocus()
            Store.install("org.example.Racer")
            tryVerify(() => part("fact_size") !== null && part("fact_downloadSize") === null, 8000, "installed")
            tryVerify(() => part(data.to).activeFocus, 2000, "the focus is on " + tc.shell.Window.activeFocusItem)
            wait(50)            // the page's own look at its stops comes later in the turn
            verify(part(data.to).activeFocus)
            const shown = part("detailInformation").stopRows().reduce((all, row) => all.concat(row), []).map(f => f.objectName)
            compare(shown, part("detailInformation").facts.map(f => "fact_" + f.id), "in reading order")
        }

        // A block that leaves while it has the focus: the page is at rest on its first button again.
        function test_a_block_that_goes_leaves_the_page_at_rest() {
            start()
            open({ id: tc.puzzle })
            for (let i = 0; i < 20 && !part("detailUninstall").activeFocus; ++i)
                keyClick(Qt.Key_Down)
            verify(part("detailUninstall").activeFocus && !page().atRest)
            Store.uninstall("org.example.Puzzle", false)
            tryVerify(() => part("detailPrimary").activeFocus, 5000)
            verify(page().atRest)
            compare(page().offset, 0)
        }

        // ---- what the player must be able to read (04 §5.16 "Room") ----

        function readsBelow(name, text) {
            for (let i = 0; i < 30 && !part(name).activeFocus; ++i)
                keyClick(Qt.Key_Down)
            verify(part(name).activeFocus, name + " is a stop")
            glided()
            verify(at(text).y >= barFoot() - 0.5 && at(text).y + text.height <= find("hintBar").y, "its words are on the screen")
            verify(!text.truncated)
        }

        // The header may have no room for what a port needs: Your copy says it, at every size.
        function test_a_port_says_which_copy_it_needs_data() {
            const rows = []
            for (const ui of [100, 150, 200])
                for (const lang of ["en", "tr"])
                    rows.push({ tag: ui + " % " + lang, ui: ui, lang: lang })
            return rows
        }
        function test_a_port_says_which_copy_it_needs(data) {
            Display.setUiScale(data.ui)
            DeviceSettings.language = data.lang
            Library.resetMockForTests("romports")
            start()
            open({ id: "flatpak:play.com.example.pongremix" })
            const note = part("copyRow_note")
            compare(note.label, page().portCopy.needsText)
            readsBelow("copyRow_note", findChild(note, "copyNoteText"))
            compare(page().hints.map(h => h.text), [qsTranslate("Page", "Back"), qsTranslate("AppDetailPage", "Sections")], "A does nothing on it")
        }

        // What an update adds can always be read before Update is pressed, whatever else the header has to say.
        function test_an_updates_new_permissions_can_be_read_data() {
            return [{ tag: "100 %", ui: 100, error: false }, { tag: "100 %, an error", ui: 100, error: true },
                    { tag: "200 %", ui: 200, error: false }, { tag: "200 %, an error", ui: 200, error: true }]
        }
        function test_an_updates_new_permissions_can_be_read(data) {
            Display.setUiScale(data.ui)
            Library.resetMockForTests("chess")
            start()
            open({ id: "flatpak:org.example.Chess" })
            verify(page().needsAdminPin, "a Standard profile")
            if (data.error) {
                page().errorText = "It didn't work. Try again."
                verify(part("detailError").visible)
                compare(part("detailUpdateAdds").visible, data.ui === 100, "at 200 % the error is the one line there is room for")
            }
            if (data.ui === 200 && !data.error)
                verify(part("detailUpdateAdds").visible && !part("detailAdminNote").visible, "the one line there is room for")
            const added = part("permissionsAdded")
            verify(added.text.startsWith("The update adds: "), added.text)
            verify(Qt.colorEqual(added.color, Theme.warningText))
            readsBelow("detailPermissions", added)
            const words = findChild(part("permission_all-devices"), "permissionWords")
            verify(words.width > 0 && !words.truncated, "the permission itself is whole too")
        }

        // One question per opening to each service (04 §5.16).
        SignalSpy { id: loadedSpy; target: Store; signalName: "appLoaded" }
        SignalSpy { id: answeredSpy; target: Play; signalName: "answered" }
        function test_an_opening_asks_once() {
            Library.resetMockForTests("play")
            start()
            loadedSpy.clear()
            open({ appId: "org.example.Racer" })
            wait(200)           // a second question's answer would be here
            compare(loadedSpy.count, 1)
            tc.shell.closePage()
            tryCompare(tc.shell, "currentPage", "")
            answeredSpy.clear()
            open({ id: tc.hopper })
            tryVerify(() => answeredSpy.count > 0, 2000)
            wait(200)
            compare(answeredSpy.signalArguments.filter(a => a[0] === "previous").length, 1)
            // An app with an update: that it has one is known while the page is made, and is no second reason to ask.
            Library.resetMockForTests("chess")
            start()
            loadedSpy.clear()
            open({ id: "flatpak:org.example.Chess" })
            verify(page().app.updateAvailable, "the update is what is tested")
            wait(200)
            compare(loadedSpy.count, 1)
        }

        // ---- the header's words ----

        function test_the_facts_line() {
            seedRuns()
            start()
            open({ appId: "org.example.Racer" })
            const facts = () => part("detailHeader").factsLabel.text
            compare(facts(), "Example Games · Full controller support", "not installed: the maker and the controller")
            compare(part("detailHeader").summaryLabel.visible, true)
            tc.shell.closePage()
            tryCompare(tc.shell, "currentPage", "")
            open({ id: tc.puzzle })
            tryVerify(() => facts() === "Example Games · Last played today · 30 min", 2000, facts())
            compare(part("detailHeader").summaryLabel.visible, false, "installed: no summary")
            DeviceSettings.language = "tr"
            tryVerify(() => facts() === "Example Games · Bugün oynandı · 30 dk", 2000, facts())
            DeviceSettings.language = "en"
            tc.shell.closePage()
            tryCompare(tc.shell, "currentPage", "")
            open({ id: tc.steam }, "fact_source")
            verify(facts().startsWith("Steam · Last played "), facts())
            compare(findChild(page(), "detailSource"), null, "where it comes from is no badge")
            compare(findChild(page(), "detailAge"), null)
        }
        function test_a_guest_sees_no_play_facts() {
            seedRuns("p3")
            start("p3")
            open({ id: tc.puzzle })
            compare(part("detailHeader").factsLabel.text, "Example Games")
            tc.shell.closePage()
            tryCompare(tc.shell, "currentPage", "")
            open({ id: tc.steam }, "fact_source")
            compare(part("detailHeader").factsLabel.text, "Steam")
        }
        function test_the_days_of_last_played_data() {
            return [{ tag: "today", ago: 0, text: "Last played today", app: "Last used today" },
                    { tag: "yesterday", ago: 1, text: "Last played yesterday", app: "Last used yesterday" },
                    { tag: "six days", ago: 6, text: "Last played 6 days ago", app: "Last used 6 days ago" },
                    { tag: "a week", ago: 7, text: "Last played 31 Oct 2026", app: "Last used 31 Oct 2026" }]
        }
        function test_the_days_of_last_played(data) {
            seedRuns()
            start()
            Usage.refresh()
            tryVerify(() => Usage.ready)
            const unix = run("", data.ago, 0).start
            compare(GamePageText.lastPlayed(unix, false), data.text)
            compare(GamePageText.lastPlayed(unix, true), data.app)
        }

        // The logo of a .play game stands in the title's place; the title stays its name.
        function test_a_logo_takes_the_titles_place() {
            Library.resetMockForTests("play")
            start()
            open({ id: tc.hopper })
            const header = part("detailHeader")
            tryVerify(() => header.logoShown, 3000)
            verify(!header.titleLabel.visible && header.logoImage.visible)
            compare(header.logoImage.Accessible.name, page().title)
            verify(header.logoImage.height <= 110 * page().u + 0.5)
            header.logo = artServer.url("/held/game-page.png")
            verify(!header.titleLabel.visible && !header.logoShown, "neither while it loads (RUY-2348; the states: tst_title_logo)")
            header.logo = "file:///nothing/there.png"
            tryVerify(() => header.titleLabel.visible, 2000, "a logo that cannot load leaves the title")
        }

        // Information: two columns, and one where two are too narrow for an app's ID (04 §5.16 "Larger UI"); Down walks what stands.
        function test_information_has_one_column_in_a_narrow_page_data() {
            return [{ tag: "100 %", ui: 100, columns: 2 }, { tag: "125 %", ui: 125, columns: 2 }, { tag: "150 %", ui: 150, columns: 1 },
                    { tag: "200 %", ui: 200, columns: 1 }]
        }
        function test_information_has_one_column_in_a_narrow_page(data) {
            Display.setUiScale(data.ui)
            start()
            open({ id: tc.puzzle })
            tryVerify(() => part("fact_source") !== null && part("fact_appId") !== null)
            tryCompare(part("fact_source"), "y", data.columns === 2 ? part("fact_developer").y : part("fact_developer").y + part("fact_developer").height)
            verify(part("fact_appId").holdsValue(part("fact_appId").width), "the ID is whole")
            const rows = part("detailInformation").stopRows()
            compare(rows[0].length, data.columns)
            compare(rows.reduce((n, r) => n + r.length, 0), part("detailInformation").facts.length, "every fact is a stop")
        }

        // ---- what is behind it ----

        // One background at a time, and one blurred copy (04 §3.6): the artwork covers, so the console's own is not drawn.
        function test_the_console_background_stops_under_the_artwork_data() {
            return [{ tag: "theme", wallpaper: "" }, { tag: "wallpaper", wallpaper: "dusk" }]
        }
        function test_the_console_background_stops_under_the_artwork(data) {
            Library.resetMockForTests("play")
            DeviceSettings.wallpaper = data.wallpaper
            start()
            open({ id: tc.hopper })
            const art = find("detailArtwork")
            const l0 = find("l0")
            tryVerify(() => art.covering, 3000)
            tryVerify(() => !find("backdrop").visible || !find("backdrop").shown, 2000)
            compare(find("wallpaperLayer").visible, false)
            compare(findChild(find("wallpaperLayer"), "wallpaperBlur"), null, "no second blurred copy")
            let up = art
            while (up && up !== l0)
                up = up.parent
            compare(up, l0, "the artwork is in the layer that glass blurs")
            // Another page over it: the console's background is back, and the artwork comes back with its page.
            tc.shell.openPage("activityGame", { appId: page().appId })
            tryVerify(() => tc.shell.currentPage === "activityGame" && slot().settled, 3000)
            compare(find("wallpaperLayer").visible, true)
            tryVerify(() => !art.visible, 2000)
            tc.shell.closePage()
            tryVerify(() => tc.shell.currentPage === "appDetail" && slot().settled, 3000)
            tryVerify(() => art.visible && !find("wallpaperLayer").visible, 2000)
            tc.shell.closePage()
            tryCompare(tc.shell, "currentPage", "")
            tryVerify(() => find("detailArtwork") === null, 3000, "it goes with its page")
            compare(find("wallpaperLayer").visible, true)
        }

        // While the page fades and slides in, its artwork is not all of the screen yet: the console's background is still there.
        function test_the_console_background_stays_until_the_page_stands_data() {
            return [{ tag: "theme", wallpaper: "" }, { tag: "wallpaper", wallpaper: "dusk" }]
        }
        function test_the_console_background_stays_until_the_page_stands(data) {
            Library.resetMockForTests("play")
            DeviceSettings.wallpaper = data.wallpaper
            start()
            open({ id: tc.hopper })
            const art = find("detailArtwork")
            tryVerify(() => art.covering, 3000)
            tc.shell.openPage("activityGame", { appId: page().appId })
            tryVerify(() => tc.shell.currentPage === "activityGame" && slot().settled, 3000)
            Theme.motionFactor = 1.0        // the fade is the subject
            tc.shell.closePage()
            let moments = 0
            tryVerify(() => {
                if (slot().settled)
                    return true
                if (art.covering) {
                    moments++
                    verify(data.wallpaper === "" ? find("backdrop").shown : find("wallpaperLayer").visible)
                }
                return false
            }, 3000)
            verify(moments > 0, "looked while it moved")
            tryVerify(() => data.wallpaper === "" ? !find("backdrop").shown : !find("wallpaperLayer").visible, 2000)
        }

        // An item without a picture keeps the console's background, as every page has it.
        function test_without_a_picture_the_console_background_stays() {
            start()
            open({ id: tc.puzzle })
            verify(!find("detailArtwork").has)
            compare(find("backdrop").shown, true)
        }

        // The item goes as its page opens, before its picture could load: the page takes the next choice, in one step
        // (the runner fails on a binding loop).
        function test_an_item_that_goes_before_its_picture_shows_leaves_no_artwork() {
            Library.resetMockForTests("play")
            start()
            tc.shell.openPage("appDetail", { id: tc.hopper })
            const art = find("detailArtwork")
            verify(art.picture !== "" && !art.has, "still loading")
            Library.mockRemoveItem(tc.hopper)
            tryCompare(art, "picture", "")
            tryVerify(() => slot().settled, 3000)
            verify(!art.has)
        }

        // This machine's picture cannot be loaded: it had its turn, and the best one known is next.
        function test_a_picture_that_fails_had_its_turn() {
            ignoreWarning(/no-such-dir/)
            ignoreWarning(/cannot load the artwork/)
            Library.resetMockForTests("art:D:/no-such-dir")
            start()
            tc.shell.openPage("appDetail", { id: tc.puzzle })
            const art = find("detailArtwork")
            verify(art.picture !== "" && !art.hereDone)
            tryCompare(art, "hereDone", true, 3000)
            verify(!art.has)
        }

        // Glass over the sharp artwork is solid (04 §3.6): its tint alone does not carry text there. Over the soft one it blurs.
        function test_glass_over_sharp_artwork_is_solid() {
            Library.resetMockForTests("play")
            start()
            open({ id: tc.hopper })
            const layer = find("modalLayer")
            tryVerify(() => find("detailArtwork").has, 2000)
            compare(layer.glassSource, null)
            // A sheet made before the artwork came looks again when it opens: over the sharp picture its ground is solid.
            const signer = find("detailSigner")
            const glass = find("signerSheet")
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Return)
            tryCompare(signer, "shown", true)
            compare(glass.source, null)
            compare(glass.fillColor, Theme.glassOpaque)
            keyClick(Qt.Key_Escape)
            tryCompare(signer, "shown", false)
            for (let i = 0; i < 4; ++i)
                keyClick(Qt.Key_Down)
            verify(!page().atRest)
            compare(layer.glassSource, find("l0"))
            tc.shell.closePage()
            tryCompare(tc.shell, "currentPage", "")
            compare(layer.glassSource, find("l0"))
        }

        // The picture on the page is the one the game starts and closes with (04 §5.1); from Home it is Home's.
        function test_the_launch_shows_the_pages_picture() {
            Library.resetMockForTests("play")
            start()
            const item = Library.item(tc.hopper)
            compare(tc.shell.splashArt(item).picture, ArtRoles.behind(item).picture)
            verify(ArtRoles.behind(item).picture !== "")
            open({ id: tc.hopper })
            tryVerify(() => find("detailArtwork").has, 2000)
            // Two rules that differ: a game with only a cover and a screenshot; and the page's own picture before the item's.
            compare(tc.shell.splashArt({ id: "x", kind: "game", art: { cover: "cover" }, playScreenshots: ["shot"] }).picture, "shot")
            find("detailArtwork").picture = item.art.cover
            verify(item.art.cover !== ArtRoles.behind(item).picture)
            const picture = find("detailArtwork").picture
            keyClick(Qt.Key_Return)
            tryVerify(() => tc.shell.launchState !== null, 2000)
            compare(tc.shell.launchState.picture, picture)
        }

        // ---- screenshots (dev.ps1 shots): every state, English and Turkish, 720p and 1080p, and 150 and 200 % ----

        // `mock` the Library's scenario; `go` after the page stands (its focus is on `focus`).
        readonly property var shotStates: [
            { name: "play", mock: "playart:" + artFixtures, params: { id: tc.hopper } },
            { name: "play-shots", mock: "playart:" + artFixtures, params: { id: tc.hopper }, go: () => down(1) },
            { name: "play-information", mock: "playart:" + artFixtures, params: { id: tc.hopper }, go: () => downTo("fact_appId") },
            { name: "play-manage", mock: "playart:" + artFixtures, params: { id: tc.hopper }, go: () => downTo("detailUninstall") },
            { name: "installed", mock: "art:" + artFixtures, params: { id: "flatpak:org.example.Racer" }, before: () => {
                Store.install("org.example.Racer")          // its picture has a colour; Block Puzzle's is near black
                tryVerify(() => Store.app("org.example.Racer").installed === true, 8000)
            } },
            { name: "activity", mock: "art:" + artFixtures, params: { id: tc.puzzle }, go: () => downTo("detailActivity") },
            { name: "not-installed", mock: "", params: { appId: "org.example.Racer" } },
            { name: "job", mock: "", params: { appId: "org.example.Racer" }, before: () => {
                Store.install("org.example.Racer")
                tryVerify(() => Store.jobs["org.example.Racer"] !== undefined, 2000)
                Store.mockPauseJobs(true)
            } },
            { name: "running", mock: "art:" + artFixtures, params: { id: tc.puzzle }, go: () => {
                Session.launch("org.example.Puzzle", "p2")
                tryVerify(() => ["resume", "close"].includes(page().primaryKind), 2000)     // its badge has no room at 200 %
            } },
            { name: "update", mock: "chess", params: { id: "flatpak:org.example.Chess" } },
            { name: "update-permissions", mock: "chess", params: { id: "flatpak:org.example.Chess" }, go: () => downTo("detailPermissions") },
            { name: "steam", mock: "art:" + artFixtures, params: { id: tc.steam }, focus: "fact_source" },
            { name: "steam-down", mock: "art:" + artFixtures, params: { id: tc.steam }, focus: "fact_source", go: () => down(1) },
            { name: "rom-cover", mock: "romart:" + artFixtures, params: { id: "rom:0123456789abcdef0123456789abcdef" } },
            { name: "rom-cover-down", mock: "romart:" + artFixtures, params: { id: "rom:0123456789abcdef0123456789abcdef" }, go: () => down(1) },
            { name: "drive-away", mock: "roms", params: { id: "rom:fedcba9876543210fedcba9876543210" } },
            { name: "needs-copy", mock: "romports", params: { id: "flatpak:play.com.example.pongremix" } },
            { name: "needs-copy-section", mock: "romports", params: { id: "flatpak:play.com.example.pongremix" }, go: () => downTo("copyRow_note") },
            { name: "copy-away", mock: "romports", params: { id: "flatpak:play.com.example.blipquestdx" }, go: () => keyClick(Qt.Key_Return) },
            { name: "copy-away-removing", mock: "romports", params: { id: "flatpak:play.com.example.blipquestdx" }, go: () => {
                Play.mockSetInstalled("com.example.blipquestdx", 1)
                Play.mockPauseAtPercent(50)
                Play.remove("play.com.example.blipquestdx", true)
                tryVerify(() => page().job?.percent === 50, 15000)
                keyClick(Qt.Key_Return)
            } },
            { name: "steam-gear", mock: "art:" + artFixtures, params: { id: tc.steam }, focus: "fact_source", go: () => steamWithGear() },
            { name: "steam-gear-safe-area-10", mock: "art:" + artFixtures, params: { id: tc.steam }, focus: "fact_source", go: () => {
                DeviceSettings.overscan = 0.1
                steamWithGear()
            } },
            { name: "needs-copy-guest", mock: "romports", profile: "p3", params: { id: "flatpak:play.com.example.pongremix" }, focus: "detail_options" },
            { name: "app", mock: "unlisted", params: { id: "flatpak:org.example.Unlisted" } }
        ]
        // Another installation of the game, and Play set to the Steam one.
        function steamWithGear() {
            Library.linkInstallations(tc.steam, tc.puzzle)
            Library.setPreferredInstallation(tc.steam, tc.steam)
            tryVerify(() => part("detail_options") !== null && part("detailNoLaunch").visible, 3000)
            part("detail_options").forceActiveFocus()
        }
        function down(n) {
            for (let i = 0; i < n; ++i)
                keyClick(Qt.Key_Down)
        }
        function downTo(name) {
            for (let i = 0; i < 20 && !part(name).activeFocus; ++i)
                keyClick(Qt.Key_Down)
            verify(part(name).activeFocus, name)
        }

        // The longest name over the hardest pictures and an ordinary one (RUY-2232).
        function test_zz_screenshots_words_data() {
            const rows = []
            for (const [picture, theme] of [["snapwhite", "aurora"], ["snapblack", "daylight"], ["playhero", "dreamglass"]])
                for (const ui of [100, 125, 150, 200])
                    rows.push({ tag: picture + "-" + theme + "-" + ui, picture: artFixtures + "/" + picture + ".png", theme: theme, ui: ui })
            return rows
        }
        function test_zz_screenshots_words(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            DeviceSettings.theme = data.theme
            Display.setUiScale(data.ui)
            start()
            tryCompare(Theme, "mix", 1, 3000)
            open({ appId: "org.example.Racer" })
            part("detailHeader").title = "The Extraordinarily Long Adventures of the Lighthouse Keeper and the Sea"
            const artwork = find("detailArtwork")
            artwork.picture = data.picture
            tryVerify(() => findChild(artwork, "pageArtPictures").shown === CoverArt.urlOf(data.picture) && artwork.presence === 1, 20000)
            wait(1100)
            grabImage(tc.shell).save(shotsDir + "/game-words-" + data.tag + ".png")
        }

        function test_zz_screenshots_data() {
            const rows = []
            for (const state of shotStates)
                for (const [w, h, ui] of [[1280, 720, 100], [1920, 1080, 100], [1920, 1080, 150], [1920, 1080, 200]])
                    for (const lang of ["en", "tr"])
                        rows.push({ tag: state.name + "-" + lang + "-" + h + "p-" + ui, w: w, h: h, ui: ui, lang: lang, state: state })
            return rows
        }
        function test_zz_screenshots(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const state = data.state
            while (Notifications.model.count > 0)       // the state before may have said something
                Notifications.dismiss(Notifications.model.get(0).toastId)
            host.width = data.w
            host.height = data.h
            Display.setUiScale(data.ui)
            DeviceSettings.language = data.lang
            Library.resetMockForTests(state.mock)
            seedRuns()
            if (state.before)
                state.before()
            start(state.profile)
            open(state.params, state.focus)
            if (state.go)
                state.go()
            wait(1100)
            grabImage(tc.shell).save(shotsDir + "/230-game-screen-" + data.tag + ".png")
        }
    }
}
