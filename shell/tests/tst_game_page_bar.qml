import QtQuick
import QtTest
import RuyaShell

// The whole top bar over the game page (04 §5.16, 02 §1.8, RUY-2255): it stays through every way in and out, the keys lead to it
// and back, no word or button of the page is ever drawn under it, and its inks are measured on the page's own artwork.
// Signs in as "Ada" (p2, a Standard profile).
Item {
    id: host
    width: 1920
    height: 1080

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    // What the bar did since `clear()`: every change of its two parts, seen or not in a frame.
    Item {
        id: watch
        property Item nav: null
        property Item tray: null
        property var seen: []
        function clear() { seen = [] }
        function note(what) { seen = seen.concat([what]) }
        Connections {
            target: watch.nav
            function onOpacityChanged() { watch.note("nav opacity " + watch.nav.opacity) }
            function onEnabledChanged() { watch.note("nav enabled " + watch.nav.enabled) }
            function onVisibleChanged() { watch.note("nav visible " + watch.nav.visible) }
            function onXChanged() { watch.note("nav x " + watch.nav.x) }
            function onYChanged() { watch.note("nav y " + watch.nav.y) }
        }
        Connections {
            target: watch.tray
            function onOpacityChanged() { watch.note("tray opacity " + watch.tray.opacity) }
            function onVisibleChanged() { watch.note("tray visible " + watch.tray.visible) }
            function onYChanged() { watch.note("tray y " + watch.tray.y) }
        }
    }
    SignalSpy { id: bandSpy; signalName: "bandChanged" }
    SignalSpy { id: inkSpy; signalName: "targetChanged" }
    // Drops frames while it runs: the GUI thread is busy for 60 ms at a time.
    Timer {
        id: slowFrames
        interval: 1
        repeat: true
        onTriggered: tc.spin(60)
    }

    TestCase {
        id: tc
        name: "GamePageBar"
        when: windowShown

        property Shell shell: null
        readonly property string racer: "org.example.Racer"
        readonly property string puzzle: "flatpak:org.example.Puzzle"
        readonly property string hopper: "flatpak:play.com.example.starhopper"

        function find(name) { return findChild(tc.shell, name) }
        function nav() { return find("sectionNav") }
        function slot() { return tc.shell.slots[tc.shell.slots.length - 1] }
        function page() { return tc.shell.topPage }
        function part(name) { return findChild(page(), name) }
        function at(item) { return item.mapToItem(tc.shell, 0, 0) }
        function foot() { return nav().y + nav().height }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.reducedMotion = false
            DeviceSettings.language = "en"
            Display.setUiScale(100)
            Session.mockReset()
            Store.mockReset()
            Play.mockReset()
            Usage.mockReset()
            TimeZone.mockSetNow(Date.UTC(2026, 0, 1, 20, 48))   // a new minute changes the clock's width, and it is measured again
        }
        function cleanup() {
            TimeZone.mockSetNow(-1)
            watch.nav = null
            watch.tray = null
            bandSpy.target = null
            inkSpy.target = null
            slowFrames.running = false
            Store.mockPauseJobs(false)
            Display.setUiScale(100)
            DeviceSettings.theme = "dreamglass"
            DeviceSettings.effectsQuality = "balanced"
            DeviceSettings.overscan = 0.05
            DeviceSettings.language = "en"
            Theme.motionFactor = 0.1            // what the runner sets; a test that failed may have left its own
            host.width = 1920
            host.height = 1080
        }

        function start(scenario, profile) {
            Library.resetMockForTests(scenario ?? "")
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(shellComponent, host)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            tryVerify(() => find("profileList").activeFocus, 2000)
            Profiles.switchTo(profile ?? "p2", "")
            tryCompare(Profiles, "activeProfile", profile ?? "p2")
            tryVerify(() => Library.items.length > 0 && Store.available && Store.catalogue.length > 0)
            tryVerify(() => Library.items.some(i => i.source === "steam"))
            tryVerify(() => find("homePlay")?.activeFocus || find("homeDetails")?.activeFocus, 2000)
        }
        function stands() {
            tryVerify(() => page() && slot().settled && !find("coverMove").flying, 20000, "the page stands")
        }
        function open(params) {
            tc.shell.openPage("appDetail", params)
            stands()
            tryVerify(() => tc.shell.activeItem && isIn(tc.shell.activeItem, page()), 2000, "the page has the focus")
            tryVerify(() => page().detailsReady || page().appId === "" || page().app.id === undefined, 3000)
        }
        function isIn(item, above) {
            for (let p = item; p; p = p.parent) {
                if (p === above)
                    return true
            }
            return false
        }
        // Puts the focus on a card of that section, or of Home's first row; returns what has the focus there.
        function cardIn(section) {
            if (section === "home") {
                keyClick(Qt.Key_Down)
                tryVerify(() => find("homeColumn").activeFocus && find("homeColumn").lift === 1, 2000)
                return find("homeColumn")
            }
            tc.shell.openSection(section)
            const holder = section === "store" ? "storeCards_featured" : section + "Grid"
            tryVerify(() => find(holder)?.activeFocus ?? false, 3000)
            tryVerify(() => slot().settled, 2000)
            return find(holder)
        }
        // The page of the focused card, as the player opens it: Accept in the Store, else Details in the card's menu.
        function press(section) {
            if (section !== "store") {
                const menu = find("optionsMenu")
                keyClick(Qt.Key_Menu)
                verify(menu.shown)
                const down = menu.rows.findIndex(r => r.id === "details") - menu.current
                for (let i = 0; i < down; ++i)
                    keyClick(Qt.Key_Down)
            }
            keyClick(Qt.Key_Return)
            compare(tc.shell.currentPage, "appDetail")
        }
        function watchBar() {
            watch.nav = nav()
            watch.tray = find("statusTray")
            tryVerify(() => watch.nav.opacity === 1 && watch.tray.opacity === 1, 2000)
            verify(watch.nav.enabled && watch.nav.visible && watch.tray.visible)
            watch.clear()
        }

        // ---- it is there ----

        function test_the_bar_stays_there_and_back_data() {
            return ["home", "games", "apps", "store"].map(s => ({ tag: s, section: s }))
        }
        function test_the_bar_stays_there_and_back(data) {
            start()
            const holder = cardIn(data.section)
            watchBar()
            press(data.section)
            stands()
            compare(nav().section, data.section, "the section it was opened from stays marked")
            verify(!nav().activeFocus)
            keyClick(Qt.Key_Escape)
            tryVerify(() => holder.activeFocus && !find("coverMove").flying, 20000)
            tryCompare(tc.shell, "slotCount", data.section === "home" ? 0 : 1)
            // Back with the focus in the nav.
            press(data.section)
            stands()
            keyClick(Qt.Key_Up)
            verify(nav().activeFocus)
            keyClick(Qt.Key_Escape)
            verify(holder.activeFocus, "back on the card, not in the nav")
            tryVerify(() => !find("coverMove").flying, 20000)
            tryCompare(tc.shell, "slotCount", data.section === "home" ? 0 : 1)
            compare(watch.seen, [], "the bar did not change once")
        }

        // Home's own Details, and a page that opens by itself (a notification, the Hub): the same.
        function test_the_bar_stays_without_a_card() {
            start()
            watchBar()
            open({ id: tc.puzzle })
            compare(nav().section, "home")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "slotCount", 0)
            compare(watch.seen, [])
        }

        // A page opened from here has the tray only, and the section stays marked when the player comes back.
        function test_a_deeper_page_has_the_tray_only() {
            start()
            cardIn("games")
            open({ id: tc.puzzle })
            tc.shell.openPage("activityGame", { appId: page().appId })
            tryCompare(nav(), "opacity", 0)
            verify(!nav().enabled)
            compare(find("statusTray").opacity, 1)
            keyClick(Qt.Key_Escape)
            tryCompare(nav(), "opacity", 1)
            verify(nav().enabled)
            compare(nav().section, "games")
        }
        // A section page that opened over it (Settings, for a screen mode) does not stay marked once it has closed.
        function test_the_mark_follows_the_pages() {
            start()
            cardIn("games")
            open({ id: tc.puzzle })
            tc.shell.openPage("settings")
            tryVerify(() => slot().settled)
            compare(nav().section, "settings")
            tc.shell.closePage()
            compare(tc.shell.currentPage, "appDetail")
            compare(nav().section, "games")
        }

        // The bar is drawn over the pages and over the cover that flies between them.
        function test_the_bar_is_over_the_flying_cover() {
            start()
            const layers = Array.from(tc.shell.children)
            const order = name => layers.indexOf(find(name))
            for (const bar of ["sectionNav", "statusTray"]) {
                for (const under of ["home", "pageHost", "coverMove"]) {
                    verify(order(bar) >= 0 && order(under) >= 0, "both are the shell's own layers")
                    compare(find(bar).z, find(under).z)
                    verify(order(bar) > order(under), bar + " over " + under)
                }
            }
        }

        // ---- the keys ----

        function test_up_and_down_data() { return [{ tag: "home", section: "home" }, { tag: "games", section: "games" }] }
        function test_up_and_down(data) {
            start("roms")
            cardIn(data.section)
            open({ id: "rom:fedcba9876543210fedcba9876543210" })
            keyClick(Qt.Key_Right)
            const gear = part("detail_options")
            verify(gear.activeFocus)
            verify(page().hints.some(h => h.text === "Sections"), "the hint says so")
            keyClick(Qt.Key_Up)
            verify(nav().activeFocus)
            compare(nav().currentKey, data.section, "on the marked section")
            keyClick(Qt.Key_Down)
            verify(gear.activeFocus, "back where it was")
            verify(page().atRest)
            // From a block Up goes row by row, and only from the first one to the bar.
            keyClick(Qt.Key_Down)
            verify(!page().atRest)
            keyClick(Qt.Key_Up)
            verify(part("detailPrimary").activeFocus && !nav().activeFocus)
            keyClick(Qt.Key_Up)
            verify(nav().activeFocus)
        }

        function test_a_on_the_marked_section_data() {
            return [{ tag: "home", section: "home" }, { tag: "games", section: "games" }, { tag: "games, two pages", section: "games", two: true }]
        }
        function test_a_on_the_marked_section(data) {
            start()
            const holder = cardIn(data.section)
            press(data.section)
            stands()
            if (data.two)
                open({ appId: "org.example.Chess" })
            keyClick(Qt.Key_Up)
            compare(nav().currentKey, data.section)
            keyClick(Qt.Key_Return)
            compare(tc.shell.currentPage, data.section === "home" ? "" : data.section, "the pages above it are closed")
            verify(holder.activeFocus, "on the card the player came from")
            if (data.two)
                verify(!find("coverMove").flying, "a page nobody saw sends no cover")
            // On the section page itself the pill still leads back into the page.
            tryCompare(tc.shell, "slotCount", data.section === "home" ? 0 : 1)
            if (data.section !== "home") {
                tc.shell.focusNav()
                keyClick(Qt.Key_Return)
                compare(tc.shell.currentPage, data.section)
                verify(holder.activeFocus)
            }
        }

        function test_the_shoulders_change_the_section_data() {
            return [{ tag: "home, RB", section: "home", key: Qt.Key_PageDown, to: "games" },
                    { tag: "games, RB", section: "games", key: Qt.Key_PageDown, to: "apps" },
                    { tag: "games, LB", section: "games", key: Qt.Key_PageUp, to: "" },
                    { tag: "games, RB in the nav", section: "games", key: Qt.Key_PageDown, to: "apps", inNav: true }]
        }
        function test_the_shoulders_change_the_section(data) {
            start()
            cardIn(data.section)
            open({ id: tc.puzzle })
            if (data.inNav)
                keyClick(Qt.Key_Up)
            keyClick(data.key)
            compare(tc.shell.currentPage, data.to)
            compare(nav().section, data.to === "" ? "home" : data.to)
            tryCompare(tc.shell, "slotCount", data.to === "" ? 0 : 1)
        }

        // ---- no word under it ----

        // Every word, glyph and logo of `under` that is drawn, or will be when its fade has ended, and starts above the bar's foot.
        function wordsUnderTheBar(under) {
            const found = []
            collect(under, 1, found)
            return found
        }
        function collect(item, shows, found) {
            if (!item.visible || item.opacity * shows < 0.01)
                return
            const isWord = item.contentWidth > 0 && (item.text ?? "") !== ""
            // The title by its box: the font's own line is a little higher, and nothing is drawn there.
            const top = at(item.objectName === "gameHeaderTitle" ? item.parent : item).y
            if ((isWord || item.objectName === "gameHeaderLogo") && top < foot() - 0.5 && top + (isWord ? item.contentHeight : item.height) > 0)
                found.push((item.objectName || item.text) + " at " + Math.round(top) + ", the bar ends at " + Math.round(foot()))
            for (const child of item.children)
                collect(child, shows * item.opacity, found)
        }
        // Until RUY-2156 takes the trust row out of the header there is no room for the title over a button at 200 %: the one exception. It is
        // decided by the state, never by the row: once the row has gone the test fails, and this function goes too.
        function trustRowTakesTheRoom(state, ui) {
            return ui === 200 && ["play", "needs a copy", "copy away", "guest"].includes(state.name)
        }
        // The open page at that size, laid out: Display answers a new UI size later, and a check before that reads the old one.
        function layOut(ui, overscan) {
            Display.setUiScale(ui)
            tryCompare(Theme, "uiScale", ui / 100)
            DeviceSettings.overscan = overscan
            for (let i = 0; i < 10 && isPolishScheduled(tc.shell.Window.window); ++i)
                verify(waitForPolish(tc.shell.Window.window, 2000))
        }
        // The title is drawn whole, below the bar.
        function titleStands() {
            const box = part("gameHeaderTitleBox")
            for (let item = box; item !== page(); item = item.parent) {
                if (!item.visible || item.opacity < 1)
                    return false
            }
            return at(box).y >= foot() - 0.5
        }

        readonly property string longError: "This update can't be installed: it asks for folder access that isn't allowed. The version you have keeps working."
        readonly property var pageStates: [
            { name: "not installed", params: { appId: tc.racer } },
            { name: "a job", params: { appId: tc.racer }, before: () => {
                Store.install(tc.racer)
                tryVerify(() => Store.jobs[tc.racer] !== undefined, 2000)
                Store.mockPauseJobs(true)
            } },
            { name: "refused", params: { appId: tc.racer }, go: () => page().errorText = tc.longError },
            { name: "running", params: { id: tc.puzzle }, go: () => {
                Session.launch("org.example.Puzzle", "p2")
                tryVerify(() => part("detailRunning").visible, 2000)
            } },
            { name: "update", mock: "chess", params: { id: "flatpak:org.example.Chess" } },
            { name: "update refused", mock: "chess", params: { id: "flatpak:org.example.Chess" }, go: () => page().errorText = tc.longError },
            { name: "steam", params: { id: "steam:730" } },
            { name: "play", mock: "play", params: { id: tc.hopper } },
            { name: "rom", mock: "roms", params: { id: "rom:0123456789abcdef0123456789abcdef" } },
            { name: "drive away", mock: "roms", params: { id: "rom:fedcba9876543210fedcba9876543210" } },
            { name: "needs a copy", mock: "romports", params: { id: "flatpak:play.com.example.pongremix" } },
            { name: "copy away", mock: "romports", params: { id: "flatpak:play.com.example.blipquestdx" } },
            { name: "guest", mock: "romports", profile: "p3", params: { id: "flatpak:play.com.example.pongremix" } },
            { name: "not in the Store", mock: "unlisted", params: { id: "flatpak:org.example.Unlisted" } }
        ]
        function show(state, lang) {
            DeviceSettings.language = lang
            start(state.mock, state.profile)
            if (state.before)
                state.before()
            open(state.params)
            if (state.go)
                state.go()
        }

        function test_the_header_stays_below_the_bar_data() {
            const rows = []
            for (const state of tc.pageStates)
                for (const [lang, h] of [["en", 1080], ["tr", 1080], ["en", 720]])
                    rows.push({ tag: state.name + ", " + lang + ", " + h + "p", state: state, lang: lang, h: h })
            return rows
        }
        function test_the_header_stays_below_the_bar(data) {
            host.width = data.h * 16 / 9
            host.height = data.h
            show(data.state, data.lang)
            const name = "The Extraordinarily Long Adventures of the Lighthouse Keeper and the Sea"
            for (const title of [page().title, name]) {
                part("detailHeader").title = title
                for (const ui of [100, 125, 150, 200]) {
                    for (const overscan of [0, 0.05]) {
                        layOut(ui, overscan)
                        const where = ui + " %, safe area " + overscan * 100 + " %: "
                        verify(page().atRest)
                        const header = part("detailHeader")
                        verify(header.titleLabel.visible || header.logoShown)
                        if (trustRowTakesTheRoom(data.state, ui)) {
                            if (overscan > 0)
                                tryVerify(() => wordsUnderTheBar(header).length > 0, 1000, where + "RUY-2156 is in: remove the exception")
                            else            // the title's box is 2 of its 154 over the foot at 1080p
                                verify(at(part("gameHeaderTitleBox")).y >= foot() - 3, where + at(part("gameHeaderTitleBox")).y)
                            verify(at(part("gameHeaderTitleBox")).y >= tc.shell.marginY, where + "never above the safe area")
                            continue
                        }
                        tryVerify(() => wordsUnderTheBar(page()).length === 0, 1000, where + wordsUnderTheBar(page()).join("; "))
                        tryVerify(() => titleStands(), 1000, where + "the title stands below the bar: " + at(part("gameHeaderTitleBox")).y)
                    }
                }
            }
        }

        function test_every_block_stays_below_the_bar_data() {
            const rows = []
            for (const state of tc.pageStates.filter(s => ["not installed", "update", "steam", "play", "needs a copy"].includes(s.name)))
                for (const lang of ["en", "tr"])
                    for (const ui of [100, 125, 150, 200])
                        for (const overscan of [0, 0.05])
                            rows.push({ tag: state.name + ", " + lang + ", " + ui + " %, safe area " + overscan * 100 + " %",
                                        state: state, lang: lang, ui: ui, overscan: overscan })
            return rows
        }
        function test_every_block_stays_below_the_bar(data) {
            Display.setUiScale(data.ui)
            DeviceSettings.overscan = data.overscan
            show(data.state, data.lang)
            let last = null, stops = 0
            for (let i = 0; i < 30; ++i) {
                keyClick(Qt.Key_Down)
                const stop = tc.shell.activeItem
                if (stop === last)
                    break
                last = stop
                ++stops
                const column = part("detailColumn")
                tryVerify(() => Math.abs(column.y + page().offset) < 0.5, 2000)
                if (page().atRest)
                    continue                    // the header's own rows: the test above
                tryVerify(() => wordsUnderTheBar(page()).length === 0, 1000, stop + ": " + wordsUnderTheBar(page()).join("; "))
                tryCompare(stop, "opacity", 1)
                verify(at(stop).y >= foot() - 0.5, stop + " is below the bar: " + at(stop).y)
            }
            verify(stops > 1, "the way down passed " + stops + " stops")
        }

        // The focused row of screenshots keeps its heading below the bar wherever both have room between the bar and the shade. At 200 % they
        // have not (04 §5.16 "Blocks"): there the row comes first, and the heading has faded out.
        function test_the_focused_screenshots_keep_their_heading_data() {
            const rows = []
            for (const ui of [100, 125, 150, 200])
                for (const overscan of [0, 0.05])
                    for (const h of [1080, 720])
                        rows.push({ tag: ui + " %, safe area " + overscan * 100 + " %, " + h + "p", ui: ui, overscan: overscan, h: h })
            return rows
        }
        function test_the_focused_screenshots_keep_their_heading(data) {
            host.width = data.h * 16 / 9
            host.height = data.h
            Display.setUiScale(data.ui)
            DeviceSettings.overscan = data.overscan
            start()
            open({ appId: tc.racer })
            const strip = part("screenshotStrip")
            tryVerify(() => strip.stop && strip.visible, 3000)
            keyClick(Qt.Key_Down)
            const heading = part("screenshotsHeading"), column = part("detailColumn")
            verify(strip.activeFocus)
            tryVerify(() => Math.abs(column.y + page().offset) < 0.5, 2000)
            const room = find("hintShade").y - foot(), needs = at(strip).y + strip.height - at(heading).y
            compare(needs <= room, data.ui < 200, "heading and row take " + needs / page().u + " of " + room / page().u)
            const card = part("screenshotCard_0"), top = at(strip).y + Theme.spaceM * page().u
            verify(top >= foot(), "the pictures stand below the bar: " + top)
            const over = (top + card.height - find("hintShade").y) / page().u
            verify(over <= (data.ui < 200 ? 0 : 8), "and end over the shade, at 200 % at most 7 in its clear end: " + over)
            tryCompare(heading, "opacity", data.ui < 200 ? 1 : 0)
            if (data.ui < 200)
                verify(at(heading).y >= foot() - 0.5, "below the bar: " + at(heading).y)
        }

        // What the header has no room to say is said where the player looks for it.
        function test_a_lost_status_line_is_said() {
            Display.setUiScale(200)
            start("chess")
            open({ id: "flatpak:org.example.Chess" })
            const header = part("detailHeader")
            verify(header.lostStatus === null, "every line has room: " + JSON.stringify(header.lostStatus))
            clearToasts()
            page().errorText = tc.longError
            compare(header.lostStatus?.name, "detailError", "two lines have no room")
            verify(!part("detailError").visible)
            tryCompare(Notifications.model, "count", 1, 1000, "so a toast says it")
            compare(Notifications.model.get(0).text, tc.longError)
            page().errorText = ""
            Display.setUiScale(100)
            tryVerify(() => header.roomStep < 6)
            page().errorText = tc.longError
            waitForRendering(tc.shell)
            verify(header.lostStatus === null && part("detailError").visible, "with room it stands in the header")
            compare(Notifications.model.count, 1, "and no toast repeats it")
        }

        // That Update takes a second press answers the first one: a toast says it where the header can't.
        function test_a_second_press_the_header_cannot_ask_for_is_a_toast() {
            Display.setUiScale(200)
            DeviceSettings.language = "tr"              // two lines
            start("chess")
            open({ id: "flatpak:org.example.Chess" })
            const header = part("detailHeader")
            clearToasts()
            page().detailsReady = false                 // the mock answers at once
            page().press("update")
            Store.loadApp("org.example.Chess")
            tryCompare(Notifications.model, "count", 1, 2000)
            compare(header.lostStatus?.name, "detailPressAgain")
            compare(Notifications.model.get(0).text, "Bu uygulamanın neler yapabildiğine bakın, sonra Güncelle düğmesine yeniden basın.")
            verify(!page().working)
        }

        // A dimmed button says the reason itself where its line has no room, and the hint bar names A; with room the line is enough. It is the
        // reason, whatever else the header says or cannot say.
        function test_a_dimmed_button_says_the_lost_reason_data() {
            return [{ tag: "100 %", ui: 100 }, { tag: "200 %", ui: 200 }, { tag: "200 %, an error", ui: 200, error: true }]
        }
        function test_a_dimmed_button_says_the_lost_reason(data) {
            Display.setUiScale(data.ui)
            start("romports")
            open({ id: "flatpak:play.com.example.pongremix" })
            const header = part("detailHeader")
            compare(header.primaryKind, "import")
            verify(header.primaryDimmed(), "no drive is connected")
            const lost = data.ui === 200
            const verbs = () => tc.shell.hintList.map(h => h.action ?? h.actions.join("_")).join("|")
            verify(part("detailPrimary").activeFocus)
            if (data.error) {
                page().errorText = tc.longError
                compare(header.lostStatus?.name, "detailError", "the error has no room either")
                tryVerify(() => toasts().includes(tc.longError), 1000)
            }
            compare(part("detailPortNote").visible, !lost)
            compare(verbs(), lost ? "accept|back|tabPrev_tabNext" : "back|tabPrev_tabNext")
            clearToasts()
            keyClick(Qt.Key_Return)
            compare(toasts(), lost ? ["Plug in a USB drive first."] : [])
        }
        function toasts() {
            const texts = []
            for (let i = 0; i < Notifications.model.count; ++i)
                texts.push(Notifications.model.get(i).text)
            return texts
        }
        function clearToasts() {
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
        }

        // A job at 200 %: the button says the phase alone, and Accept on it the whole line.
        function test_a_job_says_its_whole_line_data() { return [{ tag: "100 %", ui: 100 }, { tag: "200 %", ui: 200 }] }
        function test_a_job_says_its_whole_line(data) {
            Display.setUiScale(data.ui)
            start()
            Store.install(tc.racer)
            tryVerify(() => Store.jobs[tc.racer] !== undefined, 2000)
            Store.mockPauseJobs(true)
            open({ appId: tc.racer })
            const header = part("detailHeader"), line = header.status.find(s => s.name === "detailPhase").text
            compare(header.primaryKind, "busy")
            verify(part("detailProgress").visible)
            compare(part("detailPhase").visible, data.ui === 100, "step " + header.roomStep)
            clearToasts()
            keyClick(Qt.Key_Return)
            compare(toasts(), [data.ui === 100 ? "Another change is running. Try again in a moment." : line])
        }

        // A port whose copy is away, or that needs one, while Play removes it: the button says the job, so the job's line is its reason, never
        // the port's, which still holds. On the page it is enough; where it has no room Accept says it.
        function test_a_job_on_a_port_says_its_phase_data() {
            const rows = []
            for (const [name, id] of [["copy away", "play.com.example.blipquestdx"], ["needs a copy", "play.com.example.pongremix"]])
                for (const ui of [100, 125, 150, 200])
                    rows.push({ tag: name + ", " + ui + " %", app: id, ui: ui })
            return rows
        }
        function test_a_job_on_a_port_says_its_phase(data) {
            Display.setUiScale(data.ui)
            start("romports")
            Play.mockSetInstalled(data.app.slice("play.".length), 1)
            open({ id: "flatpak:" + data.app })
            const header = part("detailHeader")
            verify(header.primaryDimmed(), "dimmed before the job, for another reason")
            Play.mockPauseAtPercent(50)
            Play.remove(data.app, true)
            tryVerify(() => page().job !== null && page().job.percent === 50, 15000)
            compare(header.primaryKind, "busy")
            verify(part("detailPrimary").activeFocus)
            const line = header.status.find(s => s.name === "detailPhase").text, onPage = data.ui === 100
            verify(line.includes("50 %"), line)
            compare(part("detailPhase").visible, onPage, "step " + header.roomStep)
            compare(tc.shell.hintList.some(h => h.action === "accept"), !onPage, "A is named where it says something new")
            clearToasts()
            keyClick(Qt.Key_Return)
            compare(toasts(), [onPage ? "Another change is running. Try again in a moment." : line])
        }

        // While the game closes the button says so itself: Accept has nothing to add, and the hint bar names no A for the port's old reason.
        function test_a_closing_port_names_no_accept_data() {
            return [100, 125, 150, 200].map(ui => ({ tag: ui + " %", ui: ui }))
        }
        function test_a_closing_port_names_no_accept(data) {
            Display.setUiScale(data.ui)
            start("romports")
            open({ id: "flatpak:play.com.example.blipquestdx" })
            const header = part("detailHeader")
            Session.mockIgnoreStop(true)
            Session.launch("play.com.example.blipquestdx", "p2")
            tryVerify(() => part("detailRunning").visible || ["resume", "close"].includes(header.primaryKind), 5000)
            Session.stop(Session.running[0].instance)
            tc.shell.closingInstances = [Session.running[0].instance]       // as the closing screen leaves it at "Wait at Home"
            tryCompare(header, "primaryKind", "closing", 5000)
            tryVerify(() => part("detailPrimary").activeFocus && part("detailPrimary").dimmed, 2000)
            compare(header.unseenReason, null)
            verify(!tc.shell.hintList.some(h => h.action === "accept"), "no A that says nothing")
            clearToasts()
            keyClick(Qt.Key_Return)
            compare(toasts(), [])
        }

        // A Steam game with a second installation has the gear, so its header is not the one of a page without a stop: what to do instead of
        // Play still stands there, whole, at every size.
        function test_steam_with_the_gear_says_how_to_start_it_data() {
            const rows = []
            for (const lang of ["en", "tr"])
                for (const [ui, overscan] of [[100, 0.05], [125, 0.05], [150, 0], [150, 0.1], [200, 0], [200, 0.05], [200, 0.1]])
                    for (const h of [1080, 720])
                        rows.push({ tag: lang + ", " + ui + " %, safe area " + overscan * 100 + " %, " + h + "p", lang: lang, ui: ui, overscan: overscan, h: h })
            return rows
        }
        function test_steam_with_the_gear_says_how_to_start_it(data) {
            host.width = data.h * 16 / 9
            host.height = data.h
            DeviceSettings.language = data.lang
            start()
            Library.linkInstallations("steam:730", tc.puzzle)
            tryVerify(() => Library.items.some(i => (i.installations ?? []).length === 2), 2000)
            const game = Library.items.find(i => (i.installations ?? []).length === 2).id
            Library.setPreferredInstallation(game, "steam:730")
            tryVerify(() => Library.items.find(i => i.id === game)?.source === "steam", 2000)
            open({ id: game })
            layOut(data.ui, data.overscan)
            const header = part("detailHeader"), line = part("detailNoLaunch")
            compare(header.primaryKind + ">" + header.secondaryKeys, ">options")
            verify(part("detail_options").activeFocus)
            tryVerify(() => line.visible && !line.truncated, 1000, "step " + header.roomStep)
            tryVerify(() => titleStands() && wordsUnderTheBar(page()).length === 0, 1000, wordsUnderTheBar(page()).join("; "))
            // What gives way is the space under the buttons, only where nothing else is left, and never more than the shade's clear top.
            // Waited for: the last step of the room comes some frames after the words stand, more on a busy machine.
            const gear = part("detail_options"), under = () => (find("hintShade").y - at(gear).y - gear.height) / page().u
            tryVerify(() => data.ui === 200 && data.overscan === 0.1 ? under() >= -20 && under() < 0 : under() >= 27.5, 2000,
                      "the buttons end " + under() + " over the shade")
        }

        // ---- its inks ----

        function path(name) { return artFixtures + "/" + name + ".png" }
        readonly property var inks: ["navInk", "bellInk", "profileInk", "clockInk"]
        // The page with that picture behind it, measured.
        function behind(name, pixels) {
            const artwork = find("detailArtwork")
            artwork.pixelArt = pixels === true
            artwork.picture = path(name)
            tryVerify(() => artwork.presence === 1 && find("barLight").behind.source === path(name), 20000, name + " shows")
            tryVerify(() => find("clockInk").band !== null, 5000, name + " is measured")
            return artwork
        }
        // Every ink reads at 4.5:1 over all of what the shade or the veil leaves of the picture under its item, or has its halo.
        function inksRead(where) {
            for (const name of tc.inks) {
                const ink = find(name)
                verify(ink.band !== null, where + ": " + name + " is measured")
                const best = ink.pick.ink === "light" ? ink.pick.light : ink.pick.dark
                verify(best >= 4.5 || ink.halo, where + ": " + name + " " + JSON.stringify(ink.pick))
            }
        }
        function test_the_inks_are_measured_on_the_pages_artwork_data() {
            const rows = []
            for (const theme of ["dreamglass", "daylight", "aurora"])
                for (const picture of ["white", "dark", "clockbusy"])
                    rows.push({ tag: picture + ", " + theme, picture: picture, theme: theme })
            rows.push({ tag: "pixel art", picture: "snapwhite", theme: "dreamglass", pixels: true })
            return rows
        }
        function test_the_inks_are_measured_on_the_pages_artwork(data) {
            DeviceSettings.theme = data.theme
            start()
            tryCompare(Theme, "mix", 1, 5000)
            open({ id: tc.puzzle })
            const artwork = behind(data.picture, data.pixels), light = find("barLight"), clock = find("clockInk")
            const front = findChild(artwork, "pageArtPictures").front
            const span = clock.span, box = light.behind.box
            fuzzyCompare(box.width * tc.shell.width, front.width, 0.01, "measured where it is drawn")
            const raw = ArtPalette.bandOf(path(data.picture), front.width / front.height, (span.from - box.x) / box.width, (span.to - box.x) / box.width,
                                          (span.top - box.y) / box.height, (span.bottom - box.y) / box.height)
            // At rest: under the page's scrim and its text bed, where they really are.
            const words = find("navInk").span
            fuzzyCompare(light.scrimAt(words.from), ThemeMath.pageScrimAt(Theme.heroScrim, words.from), 0.0001)
            const bed = findChild(artwork, "pageArtBed")
            fuzzyCompare(light.bedAt(words.from, words.bottom),
                         ThemeMath.textBedAt(words.from, bed.textRight / tc.shell.width, (words.bottom * tc.shell.height - bed.textTop) / bed.u), 0.0001)
            inksRead("in the header")
            if (data.picture === "white" && data.theme === "dreamglass")
                compare(clock.pick.ink, "dark", "over white, right of the shade")
            // With a block in focus: under the veil, where the theme's light and dark decide.
            keyClick(Qt.Key_Down)
            verify(artwork.blockFocused)
            compare(JSON.stringify(clock.band), JSON.stringify(ThemeMath.bandUnder(raw, Theme.background, 0.8)))
            inksRead("with a block in focus")
            for (const name of tc.inks) {
                compare(find(name).pick.ink, data.theme === "daylight" ? "dark" : "light", name)
                verify(!find(name).halo, name + " needs no halo on the veil")
            }
        }

        // Only a cover: the picture behind the page is the cover, and the light is the cover's. The Performance tier draws a plain ground.
        function test_a_cover_alone_is_measured() {
            start()
            open({ id: tc.puzzle })
            const artwork = find("detailArtwork"), light = find("barLight")
            compare(light.behind.kind, "backdrop", "no artwork: the console's own background")
            artwork.cover = path("romcover")
            tryVerify(() => artwork.has, 20000)
            compare(light.behind.source, path("romcover"))
            tryVerify(() => find("clockInk").band !== null, 5000)
            inksRead("over the cover")
            DeviceSettings.effectsQuality = "performance"
            tryVerify(() => light.behind.kind === "unknown", 5000)
            compare(find("clockInk").band, null, "the theme's text on the plain ground")
        }

        // One measurement for each picture: Home's own of the same file is used again, and no fade or glide measures.
        function test_nothing_is_measured_per_frame() {
            Theme.motionFactor = 1.0            // the subject is what happens while things move
            start("play")
            const known = ArtPalette.analysed
            open({ id: tc.hopper })
            behind("white")
            const once = ArtPalette.analysed
            bandSpy.target = find("clockInk")
            bandSpy.clear()
            const column = part("detailColumn")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            verify(page().offset > 0)
            tryVerify(() => Math.abs(column.y + page().offset) < 0.5 && find("detailArtwork").depth === 1, 5000)
            compare(bandSpy.count, 1, "to the veil in one step")
            for (let i = 0; i < 4; ++i)
                keyClick(Qt.Key_Up)
            tryVerify(() => page().offset === 0 && column.y === 0 && find("detailArtwork").depth === 0, 5000)
            compare(bandSpy.count, 2, "and back")
            compare(ArtPalette.analysed, once, "no picture is looked at twice")
            verify(once > known)
        }

        function spin(ms) {
            const from = Date.now()
            while (Date.now() - from < ms) {}
        }
        // The clock turns to that minute and gets another width.
        function turnTheMinute(minute) {
            const clock = find("statusClock"), width = clock.width
            TimeZone.mockSetNow(Date.UTC(2026, 0, 1, 11, minute))
            verify(clock.width !== width, "another width")
        }
        // A minute that turns during the glide, with dropped frames (RUY-2292): the clock gets another width, then its new place,
        // and both are measured, as the light is that of the part it stands on. Its ink still changes once each way.
        function test_a_minute_that_turns_in_the_glide_changes_no_ink() {
            Theme.motionFactor = 3.0            // the subject is what happens while things move: long enough for a busy machine to see it
            start("play")
            open({ id: tc.hopper })
            behind("snapwhite")         // not "white": the next test counts that one's measurement
            const artwork = find("detailArtwork"), column = part("detailColumn")
            inkSpy.target = bandSpy.target = find("clockInk")
            inkSpy.clear()
            bandSpy.clear()
            slowFrames.running = true
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            verify(artwork.blockFocused && artwork.depth < 1, "the glide runs")
            turnTheMinute(11)
            tryVerify(() => Math.abs(column.y + page().offset) < 0.5 && artwork.depth === 1, 5000)
            tryCompare(bandSpy, "count", 3, 5000, "the veil, the clock's width, its place")
            compare(inkSpy.count, 1, "to the veil's ink in one step")
            for (let i = 0; i < 4; ++i)
                keyClick(Qt.Key_Up)
            verify(!artwork.blockFocused && artwork.depth > 0, "the glide back runs")
            turnTheMinute(48)
            tryVerify(() => page().offset === 0 && column.y === 0 && artwork.depth === 0, 5000)
            tryCompare(bandSpy, "count", 6, 5000, "and back")
            compare(inkSpy.count, 2)
        }

        // ---- the shots (dev.ps1 shots) ----

        // The bar over the hardest pictures, sharp and soft, and with the focus in it.
        function test_zz_screenshots_data() {
            const rows = []
            for (const [picture, theme] of [["snapwhite", "dreamglass"], ["snapblack", "daylight"], ["clockbusy", "dreamglass"], ["playhero", "aurora"]])
                for (const ui of [100, 125, 150, 200])
                    rows.push({ tag: picture + "-" + theme + "-" + ui, picture: picture, theme: theme, ui: ui })
            return rows
        }
        function test_zz_screenshots(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            DeviceSettings.theme = data.theme
            Display.setUiScale(data.ui)
            start()
            tryCompare(Theme, "mix", 1, 5000)
            cardIn("games")
            open({ appId: tc.racer })
            behind(data.picture)
            const save = name => {
                wait(1100)
                grabImage(tc.shell).save(shotsDir + "/255-bar-" + name + "-" + data.tag + ".png")
            }
            save("rest")
            keyClick(Qt.Key_Up)
            verify(nav().activeFocus)
            save("focus")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            verify(!page().atRest)
            save("block")
        }
    }
}
