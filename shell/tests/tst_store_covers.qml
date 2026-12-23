import QtQuick
import QtTest
import RuyaShell

// The Store's 2:3 covers (RUY-2083, 04 §5.13): the rows and the search results stand at the left edge, in line with the
// title and the row's heading; the focused card is whole above the hint shade at every UI size; the toolbar gives way where
// it has to; and what a card draws and says. Measured on the page in the Shell. Signs in as "Ada" (p2).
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
        name: "StoreCovers"
        when: windowShown

        property Shell shell: null
        readonly property var keys: ["featured", "games", "apps", "installed"]

        function find(name) { return findChild(tc.shell, name) }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
        }

        function cleanup() {
            host.width = 1920
            host.height = 1080
            DeviceSettings.overscan = 0.05
            DeviceSettings.language = "en"
            Display.setUiScale(0)
        }

        // The Store with its first row in focus, at a UI size (percent).
        function openStore(scale) {
            Store.mockReset()
            Display.setUiScale(scale ?? 100)
            tryCompare(Theme, "uiScale", (scale ?? 100) / 100)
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
            tryVerify(() => find("homePlay").activeFocus, 2000)
            keyClick(Qt.Key_Up)
            for (let i = 0; i < 4; ++i)
                keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "store")
            tryVerify(() => cards("featured") && cards("featured").activeFocus, 2000, "the first row has the focus")
        }

        function cards(key) { return find("storeCards_" + key) }
        function search(text) {
            find("page_store").beginSearch(text)
            tryVerify(() => find("storeResults").activeFocus, 2000, "the results have the focus")
            return find("storeResults")
        }
        function shadeTop() { return find("hintShade").mapToItem(null, 0, 0).y }
        function navFoot() { return find("sectionNav").y + find("sectionNav").height }

        // A card's own rectangle, without the focus growth, in the Shell's coordinates.
        function rectOf(card) {
            const at = card.parent.mapToItem(tc.shell, card.x, card.y)
            return { x: at.x, y: at.y, foot: at.y + card.height, right: at.x + card.width }
        }

        // The focused card is whole with its focus growth: under the top bar and above the shade's fade.
        function checkClear(card, label) {
            tryVerify(() => card.focused && rectOf(card).foot + card.height * 0.04 <= shadeTop() + 0.5
                            && rectOf(card).y - card.height * 0.04 >= navFoot() - 0.5, 2000,
                      label + ": the card is not whole between the top bar and the shade")
        }

        function test_the_first_card_stands_in_line_with_the_title_data() {
            return [{ tag: "1080p", w: 1920, h: 1080 }, { tag: "720p", w: 1280, h: 720 }]
        }
        function test_the_first_card_stands_in_line_with_the_title(data) {
            host.width = data.w
            host.height = data.h
            openStore()
            for (const overscan of [0, 0.05, 0.1]) {
                for (const scale of [100, 125, 200]) {
                    DeviceSettings.overscan = overscan
                    Display.setUiScale(scale)
                    const at = "overscan " + overscan + ", " + scale + " %: "
                    const edge = data.w * overscan
                    tryVerify(() => Math.abs(rectOf(cards("featured").currentItem).x - edge) < 0.5, 2000, at + "the first card")
                    const heading = findChild(find("storeRow_featured"), "storeRowHeading")
                    fuzzyCompare(heading.mapToItem(tc.shell, 0, 0).x, edge, 0.5, at + "the row's heading")
                    fuzzyCompare(findChild(find("page_store"), "pageTitle").mapToItem(tc.shell, 0, 0).x, edge, 0.5, at + "the page's title")
                }
            }
            DeviceSettings.overscan = 0.05
            Display.setUiScale(100)
            const results = search("a")
            tryVerify(() => Math.abs(rectOf(results.itemAtIndex(0)).x - data.w * 0.05) < 0.5, 2000, "the first result")
        }

        // At 1080p: seven small covers in view, the next row's heading under the row; no card is over the hint bar.
        function test_the_rows_at_1080p() {
            openStore()
            const page = find("page_store"), first = cards("featured").currentItem
            compare([first.width, first.height], [224, 408])
            compare(page.rowHeight, 500, "the pitch")
            const row = rectOf(first)
            const heading = findChild(find("storeRow_games"), "storeRowHeading")
            fuzzyCompare(rectOf(first).y - find("storeRow_featured").mapToItem(tc.shell, 0, 0).y, 72, 0.5, "under the heading")
            verify(heading.mapToItem(tc.shell, 0, 0).y > row.foot, "the next heading is under the card")
            verify(heading.mapToItem(tc.shell, 0, heading.height).y < find("hintBar").y, "and on screen")
            compare(Math.floor((1920 - 96 - 96 + 24) / (224 + 24)), 7)
            compare(page.headOpacity, 1, "the row fits under the toolbar, which stays")
        }

        // Down to the last row and up again, by one row a press; the toolbar gives way where a row does not fit under it.
        function test_the_rows_at_every_ui_size_data() {
            return [{ tag: "100 %", scale: 100, width: 224, away: false }, { tag: "125 %", scale: 125, width: 224, away: true },
                    { tag: "150 %", scale: 150, away: true }, { tag: "200 %", scale: 200, away: true }]
        }
        function test_the_rows_at_every_ui_size(data) {
            openStore(data.scale)
            const page = find("page_store"), toolbar = find("storeToolbar")
            const size = cards("featured").currentItem.width
            if (data.width)
                compare(size, data.width * page.u, "the size asked for")
            else
                verify(size < 224 * page.u, "smaller, there is no room for more")
            fuzzyCompare(cards("featured").currentItem.artHeight, size * 3 / 2, 0.5, "2:3")
            tryVerify(() => toolbar.opacity === (data.away ? 0 : 1), 2000, "the toolbar")
            compare(findChild(page, "pageTitle").opacity, toolbar.opacity, "and the title with it")
            for (const key of keys) {
                tryVerify(() => cards(key).activeFocus && cards(key).currentItem, 2000, key)
                checkClear(cards(key).currentItem, key)
                tryVerify(() => find("storeRow_" + key).mapToItem(tc.shell, 0, 0).y >= navFoot() - 0.5, 2000, key + ": its heading is under the top bar")
                keyClick(Qt.Key_Down)
            }
            verify(cards("installed").activeFocus, "Down from the last row stays")
            for (const key of keys.slice().reverse()) {
                verify(cards(key).activeFocus, key)
                checkClear(cards(key).currentItem, key + ", going up")
                keyClick(Qt.Key_Up)
            }
            verify(find("storeSearch").activeFocus, "Up from the first row")
            tryCompare(toolbar, "opacity", 1)
            tryVerify(() => find("storeRows").contentY === 0, 2000, "at the top again")
            compare(cards("featured").currentItem.width, size, "a card never changes its size with the focus")
        }

        // The UI size changes while the player is far down: his row stays clear.
        function test_a_change_of_the_ui_size_keeps_the_row_clear() {
            openStore()
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            for (const scale of [150, 100, 200, 125]) {
                Display.setUiScale(scale)
                tryCompare(Theme, "uiScale", scale / 100)
                wait(300)                               // the rows glide to their new places
                checkClear(cards("apps").currentItem, scale + " %")
            }
        }

        function test_the_results_are_a_grid_of_seven_data() {
            return [{ tag: "100 %", scale: 100, columns: 7, away: false }, { tag: "125 %", scale: 125, columns: 5, away: true },
                    { tag: "150 %", scale: 150, away: true }, { tag: "200 %", scale: 200, away: true }]
        }
        function test_the_results_are_a_grid_of_seven(data) {
            openStore(data.scale)
            const results = search("a")
            verify(results.currentItem instanceof CoverCard)
            if (data.columns)
                compare(results.columns, data.columns)
            tryCompare(find("storeToolbar"), "opacity", data.away ? 0 : 1)
            verify(results.count > results.columns, "more than one row: " + results.count)
            checkClear(results.currentItem, "the first row")
            keyClick(Qt.Key_Down)
            compare(results.currentIndex, results.columns)
            checkClear(results.currentItem, "the second row")
            tryCompare(results.itemAtIndex(0), "opacity", 0, 2000, "only a strip of the row above would show")
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Up)
            verify(find("storeSearch").activeFocus, "Up from the first row")
            tryCompare(find("storeToolbar"), "opacity", 1)
        }

        // The focused result's whole name is over the hints, the rows' is not (04 §5.13, RUY-2182).
        function test_a_results_full_name() {
            openStore()
            const name = find("focusedName"), line = findChild(name, "focusedNameLine")
            verify(cards("featured").activeFocus && !name.visible, "a row has the next row's heading there")
            const results = search("a")
            tryVerify(() => name.visible && line.text === results.currentItem.title)
            keyClick(Qt.Key_Right)
            tryVerify(() => results.currentIndex === 1 && line.text === results.currentItem.title)
            verify(rectOf(results.currentItem).foot <= name.y, "under the card")
            keyClick(Qt.Key_Up)
            verify(find("storeSearch").activeFocus && !name.visible, "the toolbar is no card")
        }

        // The Hub over the page has the focus for a moment: the rows stay where they are.
        function test_the_rows_stay_up_under_the_hub() {
            openStore(150)
            const page = find("page_store")
            tryCompare(page, "headOpacity", 0)
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemPanel").open && find("systemActions").activeFocus, 2000, "the Hub")
            wait(50)
            compare(page.headOpacity, 0)
            keyClick(Qt.Key_Escape)
            tryVerify(() => cards("featured").activeFocus, 2000)
            wait(50)
            compare(page.headOpacity, 0)
        }

        // The card of an app, in the first row that has it, focused.
        function cardOf(id) {
            const row = keys.find(key => find("storeRow_" + key).ids.includes(id))
            verify(row, id + " is in a row")
            find("storeRow_" + row).forceActiveFocus()
            tryVerify(() => cards(row).count > 0)
            cards(row).currentIndex = find("storeRow_" + row).ids.indexOf(id)
            tryVerify(() => cards(row).currentItem && cards(row).currentItem.itemId === id)
            return cards(row).currentItem
        }

        // A game's wide picture fills its card, an app's is never cropped into it: that card shows the icon, or the letter.
        function test_what_a_card_draws_and_says() {
            openStore()
            const racer = cardOf("org.example.Racer")
            compare(racer.game, true)
            compare(racer.picture, Store.app("org.example.Racer").tile)
            const stream = cardOf("org.example.Stream")
            compare(stream.game, false)
            compare(stream.picture, "", "an app's wide picture is not cropped")
            compare(stream.icon, Store.app("org.example.Stream").icon ?? "")
            const source = findChild(stream, "storeSource")
            verify(source.visible && source.solid, "the source on the art, on its own ground")
            const chess = cardOf("org.example.Chess")
            compare(chess.detail, "Update available")
            compare(findChild(chess, "artCardDetail").color, Theme.warningText)
            compare(findChild(stream, "artCardDetail").color, Theme.textDim)
        }

        // ---- screenshots (dev.ps1 shots) ----

        function test_zz_screenshots_data() {
            return [{ tag: "en-1080", lang: "en", h: 1080, scale: 100 }, { tag: "tr-1080", lang: "tr", h: 1080, scale: 100 },
                    { tag: "en-720", lang: "en", h: 720, scale: 100 }, { tag: "en-1080-125", lang: "en", h: 1080, scale: 125 },
                    { tag: "tr-720-125", lang: "tr", h: 720, scale: 125 }]
        }
        function test_zz_screenshots(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            host.width = data.h * 16 / 9
            host.height = data.h
            DeviceSettings.language = data.lang
            openStore(data.scale)
            Store.mockArtDir(artFixtures)
            wait(1500)
            grabImage(tc.shell).save(shotsDir + "/store-covers-rows-" + data.tag + ".png")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            wait(1500)
            grabImage(tc.shell).save(shotsDir + "/store-covers-apps-" + data.tag + ".png")
            search("a")
            wait(1500)
            grabImage(tc.shell).save(shotsDir + "/store-covers-search-" + data.tag + ".png")
        }
    }
}
