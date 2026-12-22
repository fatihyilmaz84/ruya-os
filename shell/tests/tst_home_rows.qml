import QtQuick
import QtTest
import RuyaShell
import "LiveRows.js" as LiveRows

// Home's hero and its column of rows together in the Shell (RUY-1881, 04 §5.7): the drawn places at 1080p, the hero's one
// size, the size rule at a large UI size and overscan, what Continue playing holds, and Home's pictures. The column by
// itself is in tst_home_column, Home's flow in tst_home. Signs in as "Ada" (p2, no PIN).
Item {
    id: host
    width: 1920
    height: 1080

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    Component { id: factsComponent; LibraryCardState {} }

    SignalSpy { id: launchedSpy; target: Session; signalName: "launchFinished" }

    TestCase {
        id: tc
        name: "HomeRows"
        when: windowShown

        property Shell shell: null

        function find(name) { return findChild(tc.shell, name) }
        function column() { return find("homeColumn") }
        function topOf(item) { return item.mapToItem(tc.shell, 0, 0).y }
        function bottomOf(item) { return item.mapToItem(tc.shell, 0, item.height).y }
        function current() { return find("homeRow_continue").currentItem }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            launchedSpy.clear()
            Session.mockReset()
            size(1920, 1080)
        }
        function cleanup() {
            DeviceSettings.language = "en"
            DeviceSettings.overscan = 0.05
            DeviceSettings.effectsQuality = "high"
            Display.setUiScale(0)
        }

        function size(w, h) {
            host.width = w
            host.height = h
        }

        function start(scenario) {
            Library.resetMockForTests(scenario)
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
            tryVerify(() => find("homePlay").activeFocus, 2000, "Play takes focus after sign-in")
            tryCompare(Library, "activeProfile", "p2")
            if (scenario === "empty")
                tryVerify(() => Library.items.length === 0)
            else
                tryVerify(() => Library.items.some(i => i.source === "steam"), 2000, "Ada's Steam games are listed")
        }

        function run(appId) {
            const n = launchedSpy.count
            Session.launch(appId, "p2")
            tryCompare(launchedSpy, "count", n + 1)
        }

        // ---- the places ----

        function test_the_drawn_places_at_1080p() {
            start("")
            compare(tc.shell.u, 1)
            const hero = find("heroBlock")
            compare([topOf(hero), bottomOf(hero)], [170, 432])
            compare(topOf(find("homePlay")), 348)
            compare(find("homePlay").height, 84)
            tryCompare(column(), "pitch", 458)
            compare(topOf(find("homeRow_continue")), 456)
            compare(bottomOf(find("homeRow_continue")), 898)
            compare(find("hintShade").y, 898, "the row ends where the shade starts")
            verify(column().fits)
            const first = find("homeRow_continue").currentItem
            tryVerify(() => first.mapToItem(tc.shell, 0, 0).x === 96, 2000, "the first card at the safe area's edge")
        }

        function test_the_hero_never_changes_its_size_at_the_default_size() {
            start("")
            const hero = find("heroBlock")
            keyClick(Qt.Key_Down)
            tryVerify(() => find("homeRow_continue").focused)
            wait(Theme.glideMs + 50)
            compare(hero.opacity, 1)
            compare([topOf(hero), bottomOf(hero)], [170, 432])
            compare(topOf(find("homeRow_continue")), 456)
            for (let i = 0; i < 7; ++i) {
                keyClick(Qt.Key_Right)
                compare(hero.height, 262)
            }
        }

        function test_a_long_title_takes_one_line_and_an_empty_meta_keeps_its_line() {
            start("")
            const hero = find("heroBlock")
            hero.title = "The Extraordinarily Long Adventures of the Lighthouse Keeper and the Sea"
            const title = find("heroTitle")
            verify(title.truncated)
            compare(title.lineCount, 1)
            compare(hero.height, 262)
            hero.meta = ""
            compare(topOf(find("homePlay")), 348, "the buttons stay where they are")
        }

        // The way back up always ends on the first button, not on the one the player left by.
        function test_up_from_the_cards_goes_to_the_first_hero_button() {
            start("")
            keyClick(Qt.Key_Right)
            tryVerify(() => find("homeDetails").activeFocus)
            keyClick(Qt.Key_Down)
            tryVerify(() => find("homeRow_continue").focused)
            keyClick(Qt.Key_Up)
            tryVerify(() => find("homePlay").activeFocus, 2000, "Play")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Right)
            tryVerify(() => !find("homePlay").visible, 2000, "a Steam game has no Play")
            keyClick(Qt.Key_Up)
            tryVerify(() => find("homeDetails").activeFocus, 2000, "Details is the first button then")
        }

        // The focused cover is 8 % larger: it covers neither the hero's buttons nor the hint bar.
        function test_the_focused_cover_keeps_clear_data() {
            return [{ tag: "100 %", scale: 0, overscan: 0.05, raised: false }, { tag: "125 %", scale: 125, overscan: 0.05, raised: true },
                    { tag: "10 % overscan", scale: 0, overscan: 0.1, raised: true }]
        }
        function test_the_focused_cover_keeps_clear(data) {
            Display.setUiScale(data.scale)
            DeviceSettings.overscan = data.overscan
            start("")
            const hero = find("heroBlock")
            const row = find("homeRow_continue")
            compare(hero.opacity, 1)
            verify(topOf(row) >= bottomOf(hero), "with the focus on Play the row lies under the hero")
            keyClick(Qt.Key_Down)
            tryVerify(() => row.focused)
            compare(column().raised, data.raised)
            tryCompare(hero, "opacity", data.raised ? 0 : 1)
            tryVerify(() => bottomOf(row) <= find("hintShade").y + 0.5, 2000, "the whole row lies above the shade: " + bottomOf(row))
            tryCompare(current(), "scale", Theme.focusScale)
            tryVerify(() => bottomOf(current()) < topOf(find("hintBar")), 2000, "clear of the hint bar")
            const above = data.raised ? Math.max(bottomOf(find("sectionNav")), bottomOf(find("statusTray"))) : bottomOf(find("homePlay"))
            tryVerify(() => topOf(current()) > above, 2000, "clear of what is above it: " + topOf(current()) + " > " + above)
            keyClick(Qt.Key_Up)
            tryVerify(() => find("homePlay").activeFocus)
            tryCompare(hero, "opacity", 1)
            tryVerify(() => topOf(row) >= bottomOf(hero))
        }

        // The hero is out while the player is in the rows, also with a page or a menu open from a card.
        function test_the_hero_stays_out_under_a_menu_of_a_card() {
            Display.setUiScale(125)
            start("")
            keyClick(Qt.Key_Down)
            const hero = find("heroBlock")
            tryCompare(hero, "opacity", 0)
            keyClick(Qt.Key_Menu)
            tryVerify(() => find("optionsMenu").activeFocus)
            wait(Theme.glideMs + 50)
            compare(hero.opacity, 0)
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("homeRow_continue").focused)
        }

        // ---- Continue playing ----

        function test_running_items_come_first_and_the_row_holds_eight() {
            start("manygames")
            const played = Library.items.filter(i => i.lastPlayed > 0).map(i => i.id)
            verify(played.length > 8)
            compare(tc.shell.continueIds, played.slice(0, 8))
            const late = played[played.length - 1]
            run(late.slice("flatpak:".length))
            tryVerify(() => tc.shell.continueIds[0] === late, 2000, "a running game is the first card")
            compare(tc.shell.continueIds.length, 8)
            compare(find("homeRow_continue").count, 8)
        }

        // A card that stays shows its record's change: the row keeps its delegates.
        function test_a_card_follows_its_record() {
            start("installations")
            const row = find("homeRow_continue")
            const held = LiveRows.track(row.currentItem)
            const at = row.currentItem.itemId
            run(at.slice("flatpak:".length))
            tryVerify(() => row.currentItem.running, 2000)
            compare(row.currentItem.itemId, at)
            LiveRows.verifySame(tc, held, "the card that runs now")
            Library.mockRemoveItem(tc.shell.continueIds[2])
            tryVerify(() => row.count === tc.shell.continueIds.length)
            LiveRows.verifySame(tc, held, "a card beside one that left")
        }

        function test_a_cards_facts_are_read_again_with_the_list() {
            start("")
            const id = tc.shell.continueIds[0]
            const facts = createTemporaryObject(factsComponent, host, { itemId: id })
            compare(facts.title, Library.item(id).title)
            verify(facts.title !== "")
            Library.mockRemoveItem(id)
            tryCompare(facts, "title", "")
        }

        // The next player starts at the top, not where the last one was.
        function test_the_next_sign_in_starts_at_the_first_card() {
            start("")
            keyClick(Qt.Key_Down)
            for (let i = 0; i < 4; ++i)
                keyClick(Qt.Key_Right)
            compare(find("homeRow_continue").currentIndex, 4)
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            compare(find("homeRow_continue").currentIndex, 0)
            compare(column().inRows, false)
        }

        // Three rows in the Shell (their model is part 2 of RUY-1881): pages, sections and the quick menu give the
        // place back, and Home by the nav starts at the top.
        function threeRows() {
            const ids = Library.items.map(i => i.id)
            column().rows = [{ id: "continue", title: "Continue playing", ids: ids.slice(0, 8) },
                             { id: "pinned", title: "Pinned", ids: ids.slice(3).concat(ids.slice(0, 2)) },
                             { id: "added", title: "Recently added", ids: ids.slice(5, 9) }]
        }

        function test_row_three_comes_back_after_a_section_and_the_quick_menu() {
            start("manygames")
            threeRows()
            for (let i = 0; i < 3; ++i)
                keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Right)
            compare(column().currentRowId, "added")
            const id = column().currentId
            compare(find("heroTitle").text, Library.item(id).title, "the hero follows the row the player is in")
            keyClick(Qt.Key_PageDown)
            tryCompare(tc.shell, "currentPage", "games")
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("homeRow_added").focused, 2000, "back on the card")
            compare(column().currentId, id)
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemActions").activeFocus)
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("homeRow_added").focused, 2000)
            compare(column().currentId, id)
            keyClick(Qt.Key_Escape)
            verify(find("homeRow_added").focused, "Back does nothing on Home")
            compare(tc.shell.currentPage, "")
            keyClick(Qt.Key_PageDown)
            tryCompare(tc.shell, "currentPage", "games")
            keyClick(Qt.Key_PageUp)                     // Home by LB: Play, at the first row
            tryVerify(() => find("homePlay").activeFocus, 2000)
            compare(column().currentRowId, "continue")
            compare(find("heroTitle").text, Library.item(column().currentId).title)
        }

        // An item in two rows leaves the Library under the player: the row it is in moves on, the other one too.
        function test_an_item_of_two_rows_goes() {
            start("manygames")
            threeRows()
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            const gone = column().currentId
            const next = find("homeRow_pinned").ids[1]
            verify(find("homeRow_continue").ids.includes(gone))
            const keep = column().rows.map(r => ({ id: r.id, title: r.title, ids: r.ids.filter(i => i !== gone) }))
            column().rows = keep
            compare(column().currentRowId, "pinned")
            compare(column().currentId, next)
            verify(find("homeRow_pinned").focused)
            compare(find("heroTitle").text, Library.item(next).title)
        }

        // ---- screenshots (dev.ps1 shots), read against docs/design/home/png; 1.7 s: the pictures decode, the cross-fade ends ----

        function test_zz_shot_home_data() {
            return [{ tag: "1080", w: 1920, h: 1080, lang: "en" }, { tag: "tr", w: 1920, h: 1080, lang: "tr" },
                    { tag: "720", w: 1280, h: 720, lang: "en" }]
        }
        function test_zz_shot_home(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            size(data.w, data.h)
            DeviceSettings.language = data.lang
            start("covers:" + artFixtures)
            wait(1700)
            grabImage(tc.shell).save(shotsDir + "/" + "home-rows-default-" + data.tag + ".png")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Right)
            wait(1700)
            grabImage(tc.shell).save(shotsDir + "/" + "home-rows-card-" + data.tag + ".png")
        }

        // The eighth card: the row has scrolled, the first card is cut. A running card and one with no art.
        function test_zz_shot_full_row() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start("covers:" + artFixtures)
            run("org.example.Racer")
            keyClick(Qt.Key_Down)
            for (let i = 0; i < 7; ++i)
                keyClick(Qt.Key_Right)
            wait(1700)
            grabImage(tc.shell).save(shotsDir + "/home-rows-end.png")
            for (let i = 0; i < 7; ++i)
                keyClick(Qt.Key_Left)
            wait(1700)
            grabImage(tc.shell).save(shotsDir + "/home-rows-running.png")
        }

        function test_zz_shot_three_rows() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start("covers:" + artFixtures)
            threeRows()
            wait(1700)
            grabImage(tc.shell).save(shotsDir + "/home-rows-three-default.png")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            for (let i = 0; i < 8; ++i)
                keyClick(Qt.Key_Right)
            wait(1700)
            grabImage(tc.shell).save(shotsDir + "/home-rows-three-row2.png")
            keyClick(Qt.Key_Down)
            wait(Theme.glideMs / 5)                     // on the way
            grabImage(tc.shell).save(shotsDir + "/home-rows-three-moving.png")
        }

        // One game only; back on Play from a far card; a .play game's logo.
        function test_zz_shot_more_heroes() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start("covers:" + artFixtures)
            keyClick(Qt.Key_Down)
            for (let i = 0; i < 7; ++i)
                keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Up)
            wait(1700)
            grabImage(tc.shell).save(shotsDir + "/home-rows-back-up.png")
            for (const i of Library.items.slice(1))
                Library.mockRemoveItem(i.id)
            tryVerify(() => Library.items.length === 1)
            wait(1700)
            grabImage(tc.shell).save(shotsDir + "/home-rows-one-game.png")
        }
        function test_zz_shot_logo() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start("playart:" + artFixtures)
            tryVerify(() => find("heroBlock").logoShown)
            wait(1700)
            grabImage(tc.shell).save(shotsDir + "/home-rows-logo.png")
        }

        function test_zz_shot_empty() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start("empty")
            wait(900)
            grabImage(tc.shell).save(shotsDir + "/home-rows-empty.png")
        }

        function test_zz_shot_no_room_data() {
            return [{ tag: "125", scale: 125, overscan: 0.05 }, { tag: "overscan10", scale: 0, overscan: 0.1 }]
        }
        function test_zz_shot_no_room(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            Display.setUiScale(data.scale)
            DeviceSettings.overscan = data.overscan
            start("covers:" + artFixtures)
            wait(1700)
            grabImage(tc.shell).save(shotsDir + "/" + "home-rows-" + data.tag + "-play.png")
            keyClick(Qt.Key_Down)
            wait(1700)
            grabImage(tc.shell).save(shotsDir + "/" + "home-rows-" + data.tag + "-card.png")
        }

        function test_zz_shot_hero_menu() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start("covers:" + artFixtures)
            keyClick(Qt.Key_Menu)
            wait(1700)
            grabImage(tc.shell).save(shotsDir + "/home-rows-hero-menu.png")
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Menu)
            wait(1700)
            grabImage(tc.shell).save(shotsDir + "/home-rows-card-menu.png")
        }
    }
}
