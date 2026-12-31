import QtQuick
import QtTest
import RuyaShell
import "HubKeys.js" as HubKeys
import "ItemTexts.js" as ItemTexts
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
    // A window of an app.
    Component { id: windowComponent; Item { property string appId } }
    Component { id: reorderComponent; HomeReorder {} }

    SignalSpy { id: homeCallSpy; target: Library; signalName: "homeCallFinished" }
    SignalSpy { id: launchedSpy; target: Session; signalName: "launchFinished" }

    TestCase {
        id: tc
        name: "HomeRows"
        when: windowShown

        property Shell shell: null

        function continueIds() { return find("homeColumn").rows.find(r => r.id === "continue")?.ids ?? [] }
        function find(name) { return findChild(tc.shell, name) }
        function column() { return find("homeColumn") }
        function topOf(item) { return item.mapToItem(tc.shell, 0, 0).y }
        function bottomOf(item) { return item.mapToItem(tc.shell, 0, item.height).y }
        function current() { return find("homeRow_continue").currentItem }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            launchedSpy.clear()
            homeCallSpy.clear()
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
            Session.mockReset()
            size(1920, 1080)
        }
        function cleanup() {
            TimeZone.mockReset()
            DeviceSettings.language = "en"
            DeviceSettings.overscan = 0.05
            DeviceSettings.effectsQuality = "high"
            DeviceSettings.theme = "dreamglass"
            DeviceSettings.reducedMotion = false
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
            const first = scenario === "steamonly" ? "homeDetails" : "homePlay"      // Ada cannot play a Steam game here
            tryVerify(() => find(first).activeFocus, 2000, "the hero's first button takes the focus after sign-in")
            tryCompare(Library, "itemsLoaded", true)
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

        // A card of a row says the game's region too (CardBase.fullName, RUY-2182): the row has no name line.
        function test_a_cards_accessible_name_has_the_region() {
            start("versions")
            const id = "rom:7a00000000000000000000000000000c"
            Library.pinItem(id)                     // a game never played is in no row of its own
            tryVerify(() => column().rows.some(r => r.ids.includes(id)), 2000, "the game is in a row")
            const row = column().rows.find(r => r.ids.includes(id))
            const card = () => find("homeCard_" + row.id + "_" + id)
            find("homeCards_" + row.id).positionViewAtIndex(row.ids.indexOf(id), ListView.Contain)
            tryVerify(() => card() !== null, 2000, "its card")
            compare(card().Accessible.name, "Usagi Story (USA)")
        }

        // ---- the hero's art (RUY-2069, 04 §3.4) ----

        function heroFront() { return find("heroArt").showB ? find("heroArtB") : find("heroArtA") }
        function heroAtRest() { return !find("heroArt").fading && find("heroArt").queued === null && heroFront().opacity === 1 }
        // Notes every fade and every picture or colour field that changed on a layer which could be seen.
        function watchHero() {
            const seen = { fades: 0, pops: [] }
            find("heroArt").showBChanged.connect(() => ++seen.fades)
            for (const name of ["heroArtA", "heroArtB"]) {
                const layer = find(name)
                const note = () => { if (layer.opacity > 0) seen.pops.push(name + " at " + layer.opacity) }
                layer.pictureChanged.connect(note)
                layer.appIdChanged.connect(note)
            }
            return seen
        }

        function test_a_library_change_that_keeps_the_picture_starts_no_fade() {
            start("covers:" + artFixtures)
            tryVerify(() => heroAtRest(), 3000)
            const seen = watchHero()
            const picture = heroFront().picture
            verify(picture !== "")
            const last = Library.items[Library.items.length - 1].id
            verify(last !== tc.shell.heroItem.id)
            const items = []
            const note = () => items.push(1)
            tc.shell.heroItemChanged.connect(note)
            Library.mockRemoveItem(last)
            tryVerify(() => !Library.items.some(i => i.id === last))
            tryVerify(() => items.length > 0, 2000, "Home read the item again")
            tc.shell.heroItemChanged.disconnect(note)
            wait(Theme.tintMs + 100)
            compare([seen.fades, seen.pops.join(), heroFront().picture], [0, "", picture])
        }

        // Right held over the row: no layer that can be seen gets another picture, the ones in between are skipped, and the
        // last card's comes. Then the fade is over and nothing waits.
        function test_a_held_right_never_pops_and_ends_on_the_last_card() {
            start("covers:" + artFixtures)
            keyClick(Qt.Key_Down)
            tryVerify(() => find("homeRow_continue").focused)
            tryVerify(() => heroAtRest(), 3000)
            Theme.motionFactor = 1.0            // the subject is what a fade in progress does
            const seen = watchHero()
            const row = find("homeRow_continue")
            const steps = row.count - 1
            verify(steps >= 4, "cards to pass: " + steps)
            for (let i = 0; i < steps; ++i) {
                keyClick(Qt.Key_Right)
                wait(30)
            }
            compare(row.currentIndex, steps)
            verify(find("heroArt").fading, "the keys were faster than one fade")
            tryVerify(() => heroAtRest(), 2 * Theme.tintMs + 2000)
            compare(heroFront().appId, tc.shell.heroItem.id, "the last card's item")
            compare(heroFront().picture, ArtRoles.behind(tc.shell.heroItem).picture)
            compare(seen.pops.join(), "")
            compare(seen.fades, 2, "the first card's and the last card's")
        }

        // The GUI thread is busy: a slow frame.
        function spin(ms) {
            const from = Date.now()
            while (Date.now() - from < ms) {}
        }

        // On a busy PC a key can come between the end of a fade and the turn of what waited for it: the frame that ends the fade
        // takes longer than the wait. The hero then rests on what was asked last, and the older one is never shown (RUY-2292).
        function test_a_key_right_after_a_slow_last_frame_of_a_fade_wins() {
            start("covers:" + artFixtures)
            keyClick(Qt.Key_Down)
            tryVerify(() => find("homeRow_continue").focused)
            tryVerify(() => heroAtRest(), 3000)
            Theme.motionFactor = 1.0            // the subject is the end of a fade
            const hero = find("heroArt")
            const seen = watchHero()
            const slowFrame = () => { if (!hero.fading) spin(60) }
            hero.fadingChanged.connect(slowFrame)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Right)
            verify(hero.fading && hero.queued !== null, "the second card waits for the first one's fade")
            while (hero.fading)
                wait(30)
            hero.fadingChanged.disconnect(slowFrame)
            const older = hero.queued?.id
            compare(older, tc.shell.heroItem.id, "the fade has ended, the second card still waits")
            keyClick(Qt.Key_Right)
            verify(tc.shell.heroItem.id !== older)
            tryVerify(() => heroAtRest(), 2 * Theme.tintMs + 2000)
            compare(heroFront().appId, tc.shell.heroItem.id, "the last card's item")
            compare([seen.fades, seen.pops.join()], [2, ""], "the first card's and the last card's")
        }

        // A picture that could not be read (artwork that arrives after the library named it) is asked for again at the next
        // library change, in its place, without a fade.
        function test_a_picture_that_arrives_late_is_shown_at_the_next_library_change() {
            start("covers:" + artFixtures)
            tryVerify(() => heroAtRest(), 3000)
            const hero = find("heroArt")
            const late = { id: "test:late", title: "Late", art: { hero: artFixtures + "/late-hero.png" } }
            hero.show(late)
            tryVerify(() => heroAtRest() && heroFront().pictureFailed, 3000)
            const seen = watchHero()
            hero.show(late)
            tryVerify(() => heroFront().pictureFailed, 3000, "still not there")
            grabImage(host).save(late.art.hero) // not a screenshot: the picture the fixture game waits for
            hero.show(late)
            tryVerify(() => heroFront().pictureReady, 3000, "it is there now")
            compare([seen.fades, seen.pops.join()], [0, ""])
        }

        // Back to the picture that fades in: what waited is dropped, and no second fade follows.
        function test_back_to_the_picture_that_fades_in_starts_no_second_fade() {
            start("covers:" + artFixtures)
            tryVerify(() => heroAtRest(), 3000)
            Theme.motionFactor = 1.0
            const hero = find("heroArt")
            const item = name => ({ id: "test:" + name, title: name, art: { hero: artFixtures + "/" + name + ".png" } })
            const seen = watchHero()
            hero.show(item("dark"))
            hero.show(item("white"))
            hero.show(item("dark"))
            tryVerify(() => heroAtRest(), 2 * Theme.tintMs + 2000)
            compare([seen.fades, seen.pops.join(), heroFront().appId], [1, "", "test:dark"])
        }

        // ---- the places ----

        function test_the_drawn_places_at_1080p() {
            start("")
            compare(tc.shell.u, 1)
            const hero = find("heroBlock")
            compare([topOf(hero), bottomOf(hero)], [428, 646])
            compare(topOf(find("homePlay")), 562)
            compare(find("homePlay").height, 84)
            tryCompare(column(), "pitch", 458)
            compare(topOf(find("homeRow_continue")), 670)
            compare(topOf(find("homeCards_continue")), 738)
            tryCompare(find("hintShade"), "y", 898)     // it glides to its resting place
            const first = find("homeRow_continue").currentItem
            tryVerify(() => first.mapToItem(tc.shell, 0, 0).x === 96, 2000, "the first card at the safe area's edge")
            keyClick(Qt.Key_Down)
            tryVerify(() => column().lift === 1)
            compare([topOf(hero), bottomOf(hero)], [214, 432])
            compare(topOf(find("homePlay")), 348)
            compare(topOf(find("homeRow_continue")), 456)
            compare(bottomOf(find("homeRow_continue")), 898, "the row ends where the shade starts")
        }

        function test_the_hero_never_changes_its_size_at_the_default_size() {
            start("")
            const hero = find("heroBlock")
            keyClick(Qt.Key_Down)
            tryVerify(() => find("homeRow_continue").focused)
            tryVerify(() => column().lift === 1)
            compare(hero.opacity, 1)
            compare([topOf(hero), bottomOf(hero)], [214, 432])
            compare(topOf(find("homeRow_continue")), 456)
            for (let i = 0; i < 7; ++i) {
                keyClick(Qt.Key_Right)
                compare(hero.height, 218)
            }
        }

        function test_a_long_title_takes_one_line() {
            start("")
            const hero = find("heroBlock")
            hero.title = "The Extraordinarily Long Adventures of the Lighthouse Keeper and the Sea"
            const title = find("heroTitle")
            verify(title.truncated)
            compare(title.lineCount, 1)
            compare(hero.height, 218)
            compare(topOf(find("homePlay")), 562, "the buttons stay where they are")
        }

        // The game's name and the buttons, nothing about where it comes from (owner, 2026-12-22): Flatpak and Steam here, a ROM,
        // a .play app and a game with two installations in tst_library_roms, tst_playlibrary and tst_library_installations.
        function test_the_hero_does_not_say_what_type_of_game_it_is() {
            start("")
            keyClick(Qt.Key_Down)
            const seen = new Set()
            for (let i = 0; i < continueIds().length; ++i) {
                const item = Library.item(column().currentId)
                seen.add(item.source)
                compare(ItemTexts.wordsIn(find("heroBlock")),
                        [item.title, item.kind === "app" ? "Open" : "Play", "Details"])
                keyClick(Qt.Key_Right)
            }
            compare([...seen].sort(), ["flatpak", "steam"])
        }

        // The drawn places (docs/design/home/rests-low.md), in design px: the hero, the row's title and covers at rest, then
        // the title and covers in the rows, a cover's width, and whether the hero stays.
        function test_the_places_at_every_size_data() {
            const usual = { rest: [428, 670, 738], rows: [456, 524], cover: 224, hero: true }
            return [Object.assign({ tag: "1080p", h: 1080, scale: 100, overscan: 0.05 }, usual),
                    Object.assign({ tag: "720p", h: 720, scale: 100, overscan: 0.05 }, usual),
                    { tag: "125 %", h: 1080, scale: 125, overscan: 0.05, rest: [223, 465, 533], rows: [251, 319], cover: 224, hero: false },
                    { tag: "150 %", h: 1080, scale: 150, overscan: 0.05, rest: [152, 394, 462], rows: [152, 220], cover: 198, hero: false },
                    { tag: "200 %", h: 1080, scale: 200, overscan: 0.05, rest: [143, 385, 453], rows: [143, 211], cover: 90, hero: false },
                    { tag: "10 % overscan", h: 1080, scale: 100, overscan: 0.1, rest: [374, 616, 684], rows: [402, 470], cover: 224, hero: false }]
        }
        function test_the_places_at_every_size(data) {
            size(data.h * 16 / 9, data.h)
            Display.setUiScale(data.scale)
            DeviceSettings.overscan = data.overscan
            start("")
            const u = tc.shell.u
            const hero = find("heroBlock")
            const places = () => [topOf(hero), topOf(find("homeRow_continue")), topOf(find("homeCards_continue"))].map(y => y / u)
            const near = (a, b) => a.every((y, i) => Math.abs(y - b[i]) <= 0.6)
            tryVerify(() => near(places(), data.rest), 2000, "at rest: " + places())
            compare(hero.opacity, 1)
            fuzzyCompare(current().width / u, data.cover, 0.01)
            verify(topOf(hero) >= bottomOf(find("sectionNav")))
            keyClick(Qt.Key_Down)
            tryVerify(() => column().lift === 1)
            verify(near(places().slice(1), data.rows), "in the rows: " + places())
            compare(hero.opacity, data.hero ? 1 : 0)
            fuzzyCompare(topOf(find("homeRow_continue")) - bottomOf(hero), Theme.spaceM * u, 0.01, "the hero moves with the row")
            verify(bottomOf(find("homeRow_continue")) <= find("hintShade").y + 0.5, "a whole row and its names")
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Up)
            tryVerify(() => column().lift === 0)        // the glide has ended, not only come within half a pixel
            verify(near(places(), data.rest), "at rest again: " + places())
            compare(hero.opacity, 1)
        }

        // What opens from a card leaves the rows up; from Play Home comes back at rest; so does the next sign-in.
        function test_the_rows_stay_up_under_a_page_of_a_card() {
            start("")
            keyClick(Qt.Key_Down)
            tryVerify(() => column().lift === 1)
            tc.shell.openDetails()
            tryCompare(tc.shell, "currentPage", "appDetail")
            wait(Theme.glideMs + 50)
            compare(column().lift, 1)
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "")
            tryVerify(() => column().activeFocus)
            compare(column().lift, 1)
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Up)
            tryVerify(() => column().lift === 0)
            tc.shell.openDetails()
            tryCompare(tc.shell, "currentPage", "appDetail")
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("homePlay").activeFocus)
            compare(column().lift, 0)
            keyClick(Qt.Key_Up)
            tryVerify(() => find("sectionNav").activeFocus)
            compare(column().lift, 0, "the top bar is above the rows too")
        }
        function test_a_home_of_one_row_moves_like_any_other() {
            start("")
            for (const row of ["pinned", "added"])
                change(() => Library.setHomeRowHidden(row, true))
            compare(rowsNow(), "continue")
            compare([topOf(find("heroBlock")), topOf(find("homeRow_continue"))], [428, 670])
            keyClick(Qt.Key_Down)
            tryVerify(() => column().lift === 1)
            compare([topOf(find("heroBlock")), topOf(find("homeRow_continue"))], [214, 456])
        }

        function test_the_empty_home_is_at_rest() {
            start("empty")
            tryVerify(() => bottomOf(find("heroBlock")) === 646)
            keyClick(Qt.Key_Down)
            wait(Theme.glideMs + 50)
            compare(bottomOf(find("heroBlock")), 646)
        }

        // The way back up always ends on the first button, not on the one the player left by.
        function test_up_from_the_cards_goes_to_the_first_hero_button() {
            start("")
            keyClick(Qt.Key_Right)
            tryVerify(() => find("homeDetails").activeFocus)
            keyClick(Qt.Key_Down)
            tryVerify(() => find("homeRow_continue").focused)
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Up)
            tryVerify(() => find("homePlay").activeFocus, 2000, "Play")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Right)
            tryVerify(() => !find("homePlay").visible, 2000, "a Steam game has no Play")
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Up)
            tryVerify(() => find("homeDetails").activeFocus, 2000, "Details is the first button then")
        }

        // The focused cover is 8 % larger: it covers neither the hero's buttons nor the hint bar.
        function test_the_focused_cover_keeps_clear_data() {
            return [{ tag: "100 %", scale: 0, overscan: 0.05, stays: true }, { tag: "125 %", scale: 125, overscan: 0.05, stays: false },
                    { tag: "10 % overscan", scale: 0, overscan: 0.1, stays: false }]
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
            tryCompare(hero, "opacity", data.stays ? 1 : 0)
            tryVerify(() => bottomOf(row) <= find("hintShade").y + 0.5, 2000, "the whole row lies above the shade: " + bottomOf(row))
            tryCompare(current(), "scale", Theme.focusScale)
            tryVerify(() => bottomOf(current()) < topOf(find("hintBar")), 2000, "clear of the hint bar")
            const above = () => data.stays ? bottomOf(find("homePlay")) : Math.max(bottomOf(find("sectionNav")), bottomOf(find("statusTray")))
            tryVerify(() => topOf(current()) > above(), 2000, "clear of what is above it: " + topOf(current()) + " > " + above())
            keyClick(Qt.Key_Up)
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
            compare(continueIds(), played.slice(0, 8))
            const late = played[played.length - 1]
            run(late.slice("flatpak:".length))
            tryVerify(() => continueIds()[0] === late, 2000, "a running game is the first card")
            compare(continueIds().length, 8)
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
            Library.mockRemoveItem(continueIds()[2])
            tryVerify(() => row.count === continueIds().length)
            LiveRows.verifySame(tc, held, "a card beside one that left")
        }

        function test_a_cards_facts_are_read_again_with_the_list() {
            start("")
            const id = continueIds()[0]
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
            compare(column().empty, true, "nobody's Home")
            tryVerify(() => find("profileList").activeFocus)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("homePlay").activeFocus)
            compare(find("homeRow_continue").currentIndex, 0)
            compare(column().inRows, false)
        }

        // ---- the rows of the profile's Home (which items they hold: tst_home_row_model) ----

        function rowsNow() { return column().rows.filter(r => r.ids.length > 0).map(r => r.id).join(",") }
        // Calls that change the profile's Home (`calls` of them): answered, and the changed Home is read.
        function change(call, calls) {
            const n = homeCallSpy.count
            call()
            tryVerify(() => homeCallSpy.count === n + (calls ?? 1) && Library.mockPendingReplies() === 0, 2000)
        }
        // Continue playing, Pinned (twelve, in an order of their own) and Recently added.
        function threeRows() {
            start("home:" + artFixtures)
            const played = Library.items.filter(i => i.lastPlayed > 0).map(i => i.id)
            change(() => played.slice(3).concat(played.slice(0, 2)).forEach(id => Library.pinItem(id)), played.length - 1)
            tryVerify(() => rowsNow() === "continue,pinned,added")
        }

        function test_the_rows_follow_the_profiles_home() {
            threeRows()
            compare(find("homeRowTitle_pinned").text, "Pinned")
            compare(find("homeRowTitle_added").text, "Recently added")
            compare(find("homeRow_pinned").ids, Library.pinnedIds)
            compare(find("homeRow_pinned").count, 12, "no cap")
            compare(find("homeRow_added").ids.map(id => Library.item(id).title), ["Game Fourteen", "Game Sixteen", "Game Thirteen", "Game Fifteen"])
            change(() => Library.moveHomeRow("added", 0))
            compare(rowsNow(), "added,continue,pinned")
            compare(column().currentRowId, "added", "the focus is on Play: Home is at its first row")
            compare(find("heroTitle").text, "Game Fourteen")
            change(() => Library.setHomeRowHidden("added", true))
            compare(rowsNow(), "continue,pinned")
            const hidden = Library.pinnedIds[0]
            verify(continueIds().includes(hidden))
            change(() => Library.setItemHidden(hidden, true))
            verify(!column().rows.some(r => r.ids.includes(hidden)), "in no row")
            compare(find("homeRow_pinned").count, 11)
        }

        // The rows change under the player: the item keeps the focus where it can, else the next one takes it.
        function test_a_change_of_the_home_under_the_player() {
            threeRows()
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Right)
            const at = column().currentId
            const next = find("homeRow_pinned").ids[2]
            const held = LiveRows.track(find("homeRow_pinned").currentItem)
            change(() => Library.moveHomeRow("pinned", 0))
            change(() => Library.movePin(at, 0))
            compare(column().currentRowId + ":" + column().currentId, "pinned:" + at)
            LiveRows.verifySame(tc, held, "a move builds no card again")
            change(() => Library.movePin(at, 1))
            change(() => Library.unpinItem(at))
            compare(column().currentRowId + ":" + column().currentId, "pinned:" + next)
            change(() => Library.setHomeRowHidden("pinned", true))
            compare(column().currentRowId, "continue", "the row below")
            verify(find("homeRow_continue").focused)
        }

        // ---- the player changes the Home (RUY-1882): the menus of a card and of a row's title ----

        function menu() { return find("optionsMenu") }
        function menuIds() { return menu().rows.map(r => r.id) }
        function menuNow() {
            keyClick(Qt.Key_Menu)
            verify(menu().shown)
            return menuIds()
        }
        // Chooses row `id` of the menu.
        function pick(id) {
            seek(id)
            keyClick(Qt.Key_Return)
            verify(!menu().shown)
        }
        // The menu open with the focus on one row.
        function seek(id) {
            if (!menu().shown)
                menuNow()
            for (let i = 0; i < 8 && menu().currentId !== id; ++i)
                keyClick(Qt.Key_Down)
            compare(menu().currentId, id)
        }
        // As pick(), for a row that calls the Library: its answer is in, and the changed Home is read.
        function choose(id) { change(() => pick(id)) }
        // The calls to the Library since the last look: "PinItem flatpak:x", with "hide" when it was asked to hide.
        function calls() {
            const out = homeCallSpy.signalArguments.map(a => a[0] + " " + a[1] + (a[3] ? " hide" : ""))
            homeCallSpy.clear()
            return out
        }
        function toasts() {
            const out = []
            for (let i = 0; i < Notifications.model.count; ++i)
                out.push(Notifications.model.get(i).text + "/" + Notifications.model.get(i).detail)
            return out
        }
        function hiddenToast(name) { return name + " is hidden/Show it again in Settings > Home." }
        function at() { return column().currentRowId + ":" + column().currentId }
        function verifyOnCard(where, message) {
            compare(at(), where, message)
            verify(column().activeFocus && !column().onTitle)
            tryVerify(() => find("homeRow_" + column().currentRowId).currentItem.focused)
        }

        function test_pin_and_unpin_from_a_card() {
            start("home:" + artFixtures)
            compare(rowsNow(), "continue,added")
            keyClick(Qt.Key_Down)
            const id = column().currentId
            compare(menuNow(), ["play", "details", "gameOptions", "activity", "pin", "hide", "uninstall"])
            compare(menu().rows.slice(4, 6).map(r => r.label + " " + r.icon), ["Pin to Home push_pin", "Hide from Home visibility_off"])
            choose("pin")
            compare(calls(), ["PinItem " + id])
            compare(rowsNow(), "continue,pinned,added")
            compare(find("homeRow_pinned").ids, [id])
            verifyOnCard("continue:" + id, "the player stays")
            compare(menuNow(), ["play", "details", "gameOptions", "activity", "unpin", "hide", "uninstall"])
            compare(menu().rows[4].label + " " + menu().rows[4].icon, "Unpin keep_off")
            choose("unpin")
            compare(calls(), ["UnpinItem " + id])
            compare(rowsNow(), "continue,added")
            compare(toasts(), [], "a pin is seen, it needs no words")
        }

        function test_the_menu_of_a_running_pinned_game() {
            start("home:" + artFixtures)
            keyClick(Qt.Key_Down)
            run(Library.sessionAppId(column().currentId))
            choose("pin")
            compare(menuNow(), ["details", "close", "gameOptions", "activity", "unpin", "hide"])
        }

        // Unpinned under the player: the next pin, and with the last one the row below.
        function test_unpin_in_the_pinned_row() {
            threeRows()
            change(() => Library.pinnedIds.slice(2).forEach(id => Library.unpinItem(id)), Library.pinnedIds.length - 2)
            const [first, second] = Library.pinnedIds
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            verifyOnCard("pinned:" + first)
            choose("unpin")
            verifyOnCard("pinned:" + second)
            choose("unpin")
            compare(rowsNow(), "continue,added")
            compare(column().currentRowId, "added")
            verify(column().activeFocus)
        }

        // The next card, for the last one the previous; each hide is one call and one toast.
        function test_the_focus_after_hiding_a_card() {
            threeRows()
            keyClick(Qt.Key_Down)
            const names = []
            for (const place of [0, 3, -1]) {
                const row = find("homeRow_continue")
                const last = row.count - 1
                const from = place < 0 ? last : place
                for (let i = 0; i < 8; ++i)
                    keyClick(Qt.Key_Left)
                for (let i = 0; i < from; ++i)
                    keyClick(Qt.Key_Right)
                const id = column().currentId
                const next = from === last ? null : row.ids[from + 1]
                const before = row.ids[from - 1]
                homeCallSpy.clear()
                names.push(Library.item(id).title)
                choose("hide")
                compare(calls(), ["SetItemHidden " + id + " hide"])
                verify(!column().rows.some(r => r.ids.includes(id)), "in no row")
                verifyOnCard("continue:" + (next ?? before), "place " + place)
            }
            const told = () => toasts().concat(Notifications.pending.map(p => p.text + "/" + p.detail))
            tryVerify(() => told().length === 3)
            compare(told().sort(), names.map(hiddenToast).sort(), "each names its game")
        }

        function test_the_focus_after_hiding_the_last_and_the_only_card() {
            threeRows()
            for (let i = 0; i < 3; ++i)
                keyClick(Qt.Key_Down)
            const ids = find("homeRow_added").ids
            compare(ids.length, 4)
            for (let i = 0; i < 4; ++i)
                keyClick(Qt.Key_Right)
            verifyOnCard("added:" + ids[3])
            for (let i = 3; i > 0; --i) {
                choose("hide")
                verifyOnCard("added:" + ids[i - 1], "the previous card")
            }
            choose("hide")
            compare(rowsNow(), "continue,pinned")
            tryVerify(() => find("homePlay").activeFocus, 2000, "no row below: Play")
            tryVerify(() => column().lift === 0)
        }

        function test_hiding_the_only_card_goes_to_the_row_below() {
            start("home:" + artFixtures)
            const id = continueIds()[2]
            change(() => Library.pinItem(id))
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            verifyOnCard("pinned:" + id)
            choose("hide")
            compare(rowsNow(), "continue,added")
            verifyOnCard("added:" + find("homeRow_added").ids[0])
        }

        // From the hero's menu: the focus stays on the button, the hero goes on to the next game.
        function test_hide_from_the_hero() {
            start("home:" + artFixtures)
            const next = continueIds()[1]
            keyClick(Qt.Key_Right)
            tryVerify(() => find("homeDetails").activeFocus)
            choose("hide")
            compare(column().currentId, next)
            verify(find("homeDetails").activeFocus)
            compare(column().lift, 0)
            tryVerify(() => toasts().length === 1)
        }

        function test_hide_a_row_from_its_title() {
            threeRows()
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Up)
            const pill = find("homeRowPill_pinned")
            verify(column().onTitle)
            tryVerify(() => hintWords() === "Options,Sections", 2000, hintWords())
            keyPress(Qt.Key_Return)
            verify(menu().shown, "on the press")
            keyRelease(Qt.Key_Return)
            verify(menu().shown)
            compare(menu().title, "Pinned")
            compare(menu().rows.map(r => r.id + " " + r.label + " " + r.icon), ["move Move row swap_vert", "hide Hide row visibility_off"])
            compare(menu().placedSide, "edge")
            compare(menu().anchor, pill)
            compare(findChild(menu(), "optionsSheet").color, Theme.panel, "opaque over the art")
            tryCompare(pill, "color", Theme.selectedFill)
            compare(pill.border.width, 0)
            keyClick(Qt.Key_Escape)
            verify(column().activeFocus && column().onTitle, "Back: on the title again")
            choose("hide")
            compare(calls().slice(-1), ["SetHomeRowHidden pinned hide"])
            compare(rowsNow(), "continue,added")
            verifyOnCard("added:" + find("homeRow_added").ids[0], "the cards of the row below")
            tryVerify(() => toasts().length === 1)
            compare(toasts(), [hiddenToast("Pinned")], "it names the row")
            // The last row: the hero. And Start opens the same menu.
            keyClick(Qt.Key_Up)
            choose("hide")
            tryVerify(() => find("homePlay").activeFocus)
            compare(rowsNow(), "continue")
        }

        // Where to find it again is the point of the toast: its line is whole in both languages.
        function test_the_words_of_the_hide_toast_fit_data() { return [{ tag: "en" }, { tag: "tr" }] }
        function test_the_words_of_the_hide_toast_fit(data) {
            DeviceSettings.language = data.tag
            start("home:" + artFixtures)
            keyClick(Qt.Key_Down)
            choose("hide")
            tryVerify(() => find("toastDetail") !== null && find("toastDetail").visible)
            verify(!find("toastDetail").truncated, find("toastDetail").text)
        }

        // The row whose title's menu is open goes away.
        function test_the_row_menu_closes_with_its_row() {
            threeRows()
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Up)
            menuNow()
            change(() => Library.setHomeRowHidden("pinned", true))
            verify(!menu().shown)
            verifyOnCard("added:" + find("homeRow_added").ids[0])
        }

        function test_a_refused_change_says_so_and_changes_nothing_data() {
            return [{ tag: "PinItem", row: "pin", up: 0 }, { tag: "UnpinItem", row: "unpin", up: 0, pinned: true },
                    { tag: "SetItemHidden", row: "hide", up: 0 }, { tag: "SetHomeRowHidden", row: "hide", up: 1, name: "Continue playing" }]
        }
        function test_a_refused_change_says_so_and_changes_nothing(data) {
            start("home:" + artFixtures)
            keyClick(Qt.Key_Down)
            const id = column().currentId
            if (data.pinned)
                change(() => Library.pinItem(id))
            for (let i = 0; i < data.up; ++i)
                keyClick(Qt.Key_Up)
            const before = JSON.stringify(column().rows)
            Library.mockFailHomeCalls([data.tag])
            homeCallSpy.clear()
            choose(data.row)
            compare(homeCallSpy.count, 1)
            compare(homeCallSpy.signalArguments[0][2], "failed")
            compare(JSON.stringify(column().rows), before)
            compare(at(), "continue:" + id)
            compare(column().onTitle, data.up === 1)
            tryVerify(() => toasts().length === 1)
            compare(toasts(), [(data.name ?? Library.item(id).title) + " was not changed/Try again."])
            Library.mockFailHomeCalls([])
        }

        // ---- the player moves a pinned game or a row (RUY-2077): Move and Move row ----

        // Twelve pins, the focus on the third; or the title of the Pinned row, the second of three.
        function onPin() {
            threeRows()
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Right)
            homeCallSpy.clear()
            return column().currentId
        }
        function onRow() {
            onPin()
            keyClick(Qt.Key_Up)
            verify(column().onTitle)
        }
        function pinsNow() { return find("homeRow_pinned").ids }
        function card(rowId, id) { return find("homeCard_" + rowId + "_" + id) }
        // `list` with the element at `from` at place `to`.
        function movedIn(list, from, to) {
            const out = [...list]
            out.splice(to, 0, out.splice(from, 1)[0])
            return out
        }
        function verifyAtRest() {
            verify(!column().reorder, "nothing is lifted")
            tryVerify(() => hintWords().endsWith(",Sections"), 2000, hintWords())
        }

        function test_move_is_offered_where_there_is_another_place() {
            threeRows()
            keyClick(Qt.Key_Down)
            const id = column().currentId
            compare(menuNow(), ["play", "details", "gameOptions", "activity", "unpin", "hide", "uninstall"], "a pinned game, but not on the Pinned row")
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Down)
            verify(!GameOptions.has(Library.item(column().currentId)), "nothing to set: " + column().currentId)
            compare(menuNow(), ["play", "details", "activity", "unpin", "move", "hide", "uninstall"])
            compare(menu().rows[4].label + " " + menu().rows[4].icon, "Move open_with")
            keyClick(Qt.Key_Escape)
            change(() => Library.pinnedIds.slice(1).forEach(p => Library.unpinItem(p)), Library.pinnedIds.length - 1)
            verify(!menuNow().includes("move"), "the only pin: no place to go to")
            keyClick(Qt.Key_Escape)
            change(() => ["continue", "added"].forEach(r => Library.setHomeRowHidden(r, true)), 2)
            keyClick(Qt.Key_Up)
            compare(menuNow(), ["hide"], "the only row")
        }

        function test_a_pinned_card_is_moved() {
            const id = onPin()
            const before = pinsNow()
            const held = LiveRows.track(card("pinned", id))
            pick("move")
            verify(column().activeFocus && !column().onTitle)
            compare(hintWords(), "Move,Drop,Cancel")
            compare(tc.shell.hintList[0].actions, ["left", "right"])
            const lifted = card("pinned", id)
            tryCompare(lifted, "scale", Theme.liftScale)
            verify(findChild(lifted, "cardMovingBadge") !== null)
            verify(!findChild(lifted, "cardOptionsMark").shown)
            compare(column().Accessible.name, Library.item(id).title + ", moving, 3 of 12. Left and right to move, A to drop, B to cancel")
            const badge = findChild(lifted, "cardMovingBadge")
            compare(badge.text, "Moving · 3/12")
            tryCompare(card("pinned", before[1]), "opacity", Theme.peekOpacity)
            compare(lifted.opacity, 1)
            compare(find("homeRowPill_pinned").opacity, 1, "its own row's title is not dimmed")
            tryCompare(find("homeRowPill_added"), "opacity", Theme.peekOpacity)
            const moves = SoundPlayer.navigateCount
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Right)
            compare(SoundPlayer.navigateCount, moves + 2)
            compare(pinsNow(), movedIn(before, 2, 4))
            compare(badge.text, "Moving · 5/12")
            verify(column().Accessible.name.includes("moving, 5 of 12."), column().Accessible.name)
            compare(at(), "pinned:" + id, "the focus stays on it")
            compare(Library.pinnedIds, before)
            keyClick(Qt.Key_Left)
            compare(pinsNow(), movedIn(before, 2, 3))
            compare(homeCallSpy.count, 0, "nothing is saved before the drop")
            const selects = SoundPlayer.selectCount
            change(() => keyClick(Qt.Key_Return))
            compare(SoundPlayer.selectCount, selects + 1)
            compare(calls(), ["MovePin " + id], "one call")
            compare(Library.pinnedIds, movedIn(before, 2, 3))
            compare(pinsNow(), Library.pinnedIds)
            verifyOnCard("pinned:" + id)
            verifyAtRest()
            tryCompare(card("pinned", id), "scale", Theme.focusScale)
            tryCompare(card("pinned", before[1]), "opacity", 1)
            LiveRows.verifySame(tc, held, "no card was built again")
        }

        function test_the_ends_of_the_pinned_row() {
            const id = onPin()
            const before = pinsNow()
            pick("move")
            for (let i = 0; i < 2; ++i)
                keyClick(Qt.Key_Left)
            const moves = SoundPlayer.navigateCount
            keyClick(Qt.Key_Left)
            compare(SoundPlayer.navigateCount, moves, "no step, no cue")
            compare(pinsNow(), movedIn(before, 2, 0))
            for (let i = 0; i < 15; ++i)
                keyClick(Qt.Key_Right)
            compare(pinsNow(), movedIn(before, 2, 11))
            // The row scrolled with it: whole in the safe area.
            const lifted = card("pinned", id)
            tryVerify(() => Math.abs(lifted.mapToItem(tc.shell, lifted.width / 2, 0).x - (1824 - 112)) < 1, 2000, "at the right edge")
            change(() => keyClick(Qt.Key_Return))
            compare(Library.pinnedIds, movedIn(before, 2, 11))
        }

        function placeOf(item) {
            const p = item.mapToItem(tc.shell, 0, 0)
            return [p.x, p.y, item.width, item.height]
        }
        // Where a pinned card would start at its own size (112: half a cover), whatever its scale is.
        function pinLeft(id) {
            const c = card("pinned", id)
            return c.mapToItem(tc.shell, c.width / 2, 0).x - 112
        }

        // The tray of 04 §5.7 "A row" at 1080p, and the way: one place each, the lifted row stays at the slot.
        function test_a_row_is_moved() {
            onRow()
            pick("move")
            verify(column().activeFocus && column().onTitle)
            compare(hintWords(), "Move,Drop,Cancel")
            compare(tc.shell.hintList[0].actions, ["up", "down"])
            const badge = find("homeRowMoving_pinned")
            compare(badge.text, "Moving · 2/3")
            const pill = find("homeRowPill_pinned").width
            const row = find("homeRow_pinned")
            const tray = find("homeRowTray_pinned")
            tryCompare(tray, "opacity", 1)
            tryVerify(() => "" + placeOf(tray) === "80,440,1760,466", 2000, "" + placeOf(tray))
            compare(find("homeRowPill_pinned").border.width, 0, "the ring is the tray's")
            verify(find("homeRowMoving_pinned").visible)
            verify(!find("homeRowMark_pinned").shown)
            compare(row.currentItem.scale, 1)
            compare(row.currentItem.opacity, 1)
            verify(find("homeCards_pinned").parent.clip, "its edge cuts the cards")
            compare(column().Accessible.name, "Pinned, moving, 2 of 3. Up and down to move, A to drop, B to cancel")
            tryCompare(find("homeRowPill_added"), "opacity", Theme.peekOpacity)
            keyClick(Qt.Key_Down)
            compare(rowsDrawn(), "continue,added,pinned")
            keyClick(Qt.Key_Down)
            compare(rowsDrawn(), "continue,added,pinned", "the last place")
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Up)
            compare(rowsDrawn(), "pinned,continue,added")
            compare(badge.text, "Moving · 1/3")
            compare(find("homeRowPill_pinned").width, pill, "the badge pushes nothing")
            compare(column().currentRowId, "pinned")
            compare(homeCallSpy.count, 0)
            tryVerify(() => "" + placeOf(tray) === "80,440,1760,466", 2000, "" + placeOf(tray))
            change(() => keyClick(Qt.Key_Return))
            compare(calls(), ["MoveHomeRow pinned"])
            compare(Library.homeRows.map(r => r.id), ["pinned", "continue", "added"])
            compare(rowsDrawn(), "pinned,continue,added")
            verify(column().activeFocus && column().onTitle)
            verifyAtRest()
            tryCompare(tray, "opacity", 0)
            verify(!find("homeCards_pinned").parent.clip)
            tryVerify(() => topOf(row) === 456)
        }
        // The rows as the column draws them, top to bottom.
        function rowsDrawn() {
            const rows = ["continue", "pinned", "added"].map(id => find("homeRow_" + id))
            return rows.sort((a, b) => a.index - b.index).map(r => r.rowId).join(",")
        }

        // On its way the lifted row does not leave the slot: the others pass behind it.
        function test_a_lifted_row_stays_at_the_slot_while_the_others_pass() {
            onRow()
            pick("move")
            const row = find("homeRow_pinned")
            tryVerify(() => topOf(row) === 448)
            const passing = find("homeRow_added")
            const seen = []
            const off = []
            passing.placeChanged.connect(() => seen.push(passing.place))
            find("homeRow_pinned").parent.yChanged.connect(() => Qt.callLater(() => {
                if (Math.abs(topOf(row) - 448) > 0.5)
                    off.push(topOf(row))
            }))
            Theme.motionFactor = 1.0                    // the glide is the subject
            keyClick(Qt.Key_Down)
            tryVerify(() => passing.opacity === 0 && passing.place === 1, 2000)
            verify(seen.some(p => p > 1 && p < 2), "it glided: " + seen)
            compare(off, [], "the lifted row stayed")
        }

        // A pinned card glides to its place, and the one it passes to the place it had.
        function test_a_lifted_card_glides() {
            const id = onPin()
            const next = pinsNow()[3]
            pick("move")
            tryCompare(card("pinned", id), "scale", Theme.liftScale)
            compare([pinLeft(id), pinLeft(next)], [592, 840])
            Theme.motionFactor = 1.0                    // the glide is the subject
            const seen = [[], []]
            const both = [card("pinned", id), card("pinned", next)]
            both.forEach((c, i) => c.placeChanged.connect(() => seen[i].push(c.place)))
            keyClick(Qt.Key_Right)
            tryVerify(() => pinLeft(id) === 840 && pinLeft(next) === 592, 2000)
            verify(seen.every(s => s.some(p => p > 2 && p < 3)), "both glided: " + JSON.stringify(seen))
        }

        function test_reduced_motion_moves_at_once_data() { return [{ tag: "card" }, { tag: "row" }] }
        function test_reduced_motion_moves_at_once(data) {
            DeviceSettings.reducedMotion = true
            if (data.tag === "card") {
                const id = onPin()
                pick("move")
                compare(card("pinned", id).scale, Theme.liftScale, "the look stays")
                keyClick(Qt.Key_Right)
                const c = card("pinned", id)
                compare(c.mapToItem(tc.shell, c.width / 2, 0).x, 840 + 112)
                compare(findChild(c, "cardLiftShadow").opacity, 1)
            } else {
                onRow()
                pick("move")
                compare(topOf(find("homeRow_pinned")), 448)
                compare(find("homeRowTray_pinned").opacity, 1)
                keyClick(Qt.Key_Down)
                compare(topOf(find("homeRow_pinned")), 448)
                compare(find("homeRow_added").opacity, 0)
                keyClick(Qt.Key_Escape)
                compare(topOf(find("homeRow_pinned")), 456)
            }
        }

        function test_a_cancelled_move_data() { return [{ tag: "card" }, { tag: "row" }] }
        function test_a_cancelled_move(data) {
            const ofRow = data.tag === "row"
            if (ofRow)
                onRow()
            else
                onPin()
            const where = at()
            const pins = pinsNow()
            pick("move")
            keyClick(ofRow ? Qt.Key_Down : Qt.Key_Right)
            verify(ofRow ? rowsDrawn() === "continue,added,pinned" : pinsNow()[3] === pins[2])
            const backs = SoundPlayer.backCount
            keyClick(Qt.Key_Escape)
            compare(SoundPlayer.backCount, backs + 1)
            compare(rowsDrawn(), "continue,pinned,added")
            compare(pinsNow(), pins)
            compare(at(), where)
            verify(column().activeFocus)
            compare(column().onTitle, ofRow, "on the title again")
            verifyAtRest()
            compare(homeCallSpy.count, 0)
            compare(toasts(), [])
        }

        // Back at the place it came from: there is nothing to save.
        function test_a_drop_at_the_old_place_saves_nothing() {
            const id = onPin()
            pick("move")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Left)
            keyClick(Qt.Key_Return)
            verifyAtRest()
            verifyOnCard("pinned:" + id)
            compare(Library.mockPendingReplies(), 0)
            wait(50)                                    // an answer would be one turn away
            compare(homeCallSpy.count, 0)
        }

        // Every other key is taken, repeats of the A that chose Move too.
        function test_a_lifted_element_takes_every_other_key_data() {
            return [{ tag: "card", keys: [Qt.Key_Up, Qt.Key_Down] }, { tag: "row", keys: [Qt.Key_Left, Qt.Key_Right] }]
        }
        function test_a_lifted_element_takes_every_other_key(data) {
            if (data.tag === "row")
                onRow()
            else
                onPin()
            const where = at()
            const before = JSON.stringify(column().shownRows)
            pick("move")
            for (const key of data.keys.concat([Qt.Key_Menu, Qt.Key_PageUp, Qt.Key_PageDown, Qt.Key_Tab, Qt.Key_5])) {
                keyClick(key)
                verify(column().reorder, "still lifted after key " + key)
                verify(column().activeFocus, "the focus after key " + key)
            }
            compare(JSON.stringify(column().shownRows), before)
            compare(at(), where)
            compare([tc.shell.currentPage, menu().shown], ["", false])
        }

        // One press is one act: a held A neither drops what it picked up nor starts the game, a held B only cancels.
        function test_a_held_key_acts_once() {
            const win = host.Window.window
            onPin()
            seek("move")
            keySender.hold(win, Qt.Key_Return, 4)
            verify(column().reorder, "lifted, not dropped")
            keyClick(Qt.Key_Right)
            change(() => keySender.hold(win, Qt.Key_Return, 4))
            verifyAtRest()
            verify(!tc.shell.launching)
            pick("move")
            const backs = SoundPlayer.backCount
            keySender.hold(win, Qt.Key_Escape, 4)
            verifyAtRest()
            compare(SoundPlayer.backCount, backs + 1)
        }

        // What takes the player away, or the element, ends the move: the order is the Library's, nothing is written.
        function test_what_ends_a_move_data() {
            const out = []
            for (const kind of ["card", "row"]) {
                for (const why of ["the Hub", "sign-out", "a page", "a change from elsewhere", "it goes", "a game in front"])
                    out.push({ tag: kind + ", " + why, kind: kind, why: why })
            }
            return out
        }
        function test_what_ends_a_move(data) {
            const ofRow = data.kind === "row"
            let id = ""
            if (ofRow)
                onRow()
            else
                id = onPin()
            const where = at()
            const pins = pinsNow()
            pick("move")
            keyClick(ofRow ? Qt.Key_Up : Qt.Key_Right)
            verify(column().reorder)
            const element = () => { verify(column().activeFocus); compare(column().onTitle, ofRow); compare(at(), where) }
            switch (data.why) {
            case "the Hub":
                keyClick(Qt.Key_HomePage)
                tryVerify(() => find("systemActions").activeFocus)
                verify(!column().reorder)
                compare(rowsDrawn(), "continue,pinned,added")
                compare(pinsNow(), pins)
                keyClick(Qt.Key_Escape)
                tryVerify(() => column().activeFocus)
                element()
                break
            case "sign-out":
                Profiles.lock()
                tryCompare(Profiles, "activeProfile", "")
                verify(!column().reorder)
                break
            case "a page":
                tc.shell.openPage("settings", {})
                tryCompare(tc.shell, "currentPage", "settings")
                verify(!column().reorder)
                compare(pinsNow(), pins)
                break
            case "a change from elsewhere":
                if (ofRow)
                    Library.moveHomeRow("added", 0)
                else
                    Library.movePin(pins[0], 5)
                tryVerify(() => !column().reorder)
                tryVerify(() => Library.mockPendingReplies() === 0)
                compare(rowsDrawn(), ofRow ? "added,continue,pinned" : "continue,pinned,added")
                compare(pinsNow(), Library.pinnedIds)
                element()
                break
            case "it goes":
                if (ofRow) {
                    Library.setHomeRowHidden("pinned", true)
                    tryVerify(() => rowsNow() === "continue,added")
                    compare(column().currentRowId, "continue", "the row that was drawn below it")
                } else {
                    Library.mockRemoveItem(id)
                    tryVerify(() => !pinsNow().includes(id))
                    compare(at(), "pinned:" + pins[4], "the next one as they were drawn")
                }
                verify(!column().reorder)
                verify(column().activeFocus && !column().onTitle)
                break
            case "a game in front": {
                const app = createTemporaryObject(windowComponent, host, { appId: "org.example.Racer" })
                tc.shell.addApp(app)
                tryVerify(() => !column().activeFocus)
                verify(!column().reorder)
                compare(rowsDrawn(), "continue,pinned,added")
                tc.shell.removeApp(app)
                break
            }
            }
            tryVerify(() => Library.mockPendingReplies() === 0)
            verify(!calls().some(c => c === "MovePin " + id || c === "MoveHomeRow pinned"), "nothing was written")
        }

        function test_a_refused_move_goes_back_and_says_so_data() { return [{ tag: "MovePin" }, { tag: "MoveHomeRow" }] }
        function test_a_refused_move_goes_back_and_says_so(data) {
            const ofRow = data.tag === "MoveHomeRow"
            if (ofRow)
                onRow()
            else
                onPin()
            const where = at()
            const pins = pinsNow()
            Library.mockFailHomeCalls([data.tag])
            pick("move")
            keyClick(ofRow ? Qt.Key_Up : Qt.Key_Right)
            change(() => keyClick(Qt.Key_Return))
            compare(homeCallSpy.count, 1)
            compare(rowsDrawn(), "continue,pinned,added")
            compare(pinsNow(), pins)
            compare(at(), where)
            compare(column().onTitle, ofRow)
            verifyAtRest()
            tryVerify(() => toasts().length === 1)
            compare(toasts(), [(ofRow ? "Pinned" : Library.item(column().currentId).title) + " was not changed/Try again."])
            Library.mockFailHomeCalls([])
            pick("move")
            verify(column().reorder, "it can be tried again")
        }

        // From the drop until the changed Home is read the new order stays on the screen, and no second move starts on the
        // old one.
        function test_the_new_order_stays_until_it_is_read() {
            const id = onPin()
            const wanted = movedIn(pinsNow(), 2, 3)
            const orders = new Set()
            const note = () => orders.add(pinsNow().indexOf(id))
            pick("move")
            keyClick(Qt.Key_Right)
            find("homeRow_pinned").idsChanged.connect(note)
            Library.mockHoldHome(true)
            keyClick(Qt.Key_Return)
            tryCompare(homeCallSpy, "count", 1)
            compare(pinsNow(), wanted)
            verify(Library.pinnedIds.indexOf(id) === 2, "not read yet")
            menuNow()
            verify(!menuIds().includes("move"), "not offered: " + menuIds())
            keyClick(Qt.Key_Escape)
            column().liftCard()
            verify(!column().reorder)
            Library.mockHomeDelayed("p2", 1)            // it is read now
            tryVerify(() => Library.pinnedIds.indexOf(id) === 3)
            find("homeRow_pinned").idsChanged.disconnect(note)
            compare(pinsNow(), wanted)
            compare([...orders], [3], "never the old order in between")
            pick("move")
            verify(column().reorder)
        }

        // What Home does not show counts in the Library's order and is passed in one step (02 §1.10).
        function test_a_move_past_what_is_hidden() {
            const id = onPin()
            const pins = pinsNow()
            change(() => [pins[3], pins[4]].forEach(p => Library.setItemHidden(p, true)), 2)
            pick("move")
            keyClick(Qt.Key_Right)
            compare(pinsNow().slice(0, 4), [pins[0], pins[1], pins[5], id])
            compare(findChild(card("pinned", id), "cardMovingBadge").text, "Moving · 4/10", "what is hidden does not count")
            change(() => keyClick(Qt.Key_Return))
            compare(Library.pinnedIds, movedIn(pins, 2, 5), "after the hidden ones and the one it passed")
            pick("move")
            keyClick(Qt.Key_Left)
            change(() => keyClick(Qt.Key_Return))
            compare(pinsNow().slice(0, 4), [pins[0], pins[1], id, pins[5]])
            // Rows: Pinned is hidden between the other two.
            change(() => Library.setHomeRowHidden("pinned", true))
            for (let i = 0; i < 4 && !(column().onTitle && column().currentRowId === "continue"); ++i)
                keyClick(Qt.Key_Up)
            compare(column().currentRowId, "continue")
            pick("move")
            keyClick(Qt.Key_Down)
            compare(find("homeRowMoving_continue").text, "Moving · 2/2")
            change(() => keyClick(Qt.Key_Return))
            compare(Library.homeRows.map(r => r.id), ["pinned", "added", "continue"], "after the hidden one and the one it passed")
            pick("move")
            keyClick(Qt.Key_Up)
            change(() => keyClick(Qt.Key_Return))
            compare(Library.homeRows.map(r => r.id), ["pinned", "continue", "added"], "next to the row it passed")
        }

        // A row that goes while its cards still glide: nothing is read from it any more.
        function test_a_row_that_goes_while_its_cards_glide() {
            failOnWarning(/TypeError/)
            onPin()
            pick("move")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            Library.setHomeRowHidden("pinned", true)
            tryVerify(() => !find("homeRow_pinned"))
            wait(2 * Theme.glideMs)
        }

        // What is shown but is not in the Library's list has no index there, so nothing can be moved.
        function test_nothing_moves_that_the_library_does_not_have() {
            const order = createTemporaryObject(reorderComponent, host, { ids: ["a", "b", "c"], stored: ["a", "c"] })
            verify(!order.canLift("a") && !order.lift("a"))
            compare(order.lifted, "")
            order.stored = ["a", "x", "b", "c"]
            verify(order.canLift("a") && order.lift("a"))
            compare(order.lifted, "a")
        }

        // A change to what Home does not show ends a move too: the index it would write counts that.
        function test_a_change_to_what_is_hidden_ends_a_move_data() { return [{ tag: "card" }, { tag: "row" }] }
        function test_a_change_to_what_is_hidden_ends_a_move(data) {
            const card = data.tag === "card"
            let hidden = "added"
            if (card)
                onPin()
            else
                onRow()
            if (card)
                hidden = pinsNow()[4]
            change(() => card ? Library.setItemHidden(hidden, true) : Library.setHomeRowHidden(hidden, true))
            const shown = card ? pinsNow() : rowsNow()
            pick("move")
            verify(column().reorder)
            change(() => card ? Library.movePin(hidden, 0) : Library.moveHomeRow(hidden, 0))
            verify(!column().reorder)
            compare(card ? pinsNow() : rowsNow(), shown)
        }

        // The tray lies between the top bar and the hint bar at every size.
        function test_the_tray_fits_at_every_size_data() {
            return [{ tag: "1080p", h: 1080, scale: 100, overscan: 0.05 }, { tag: "720p", h: 720, scale: 100, overscan: 0.05 },
                    { tag: "125 %", h: 1080, scale: 125, overscan: 0.05 }, { tag: "150 %", h: 1080, scale: 150, overscan: 0.05 },
                    { tag: "200 %", h: 1080, scale: 200, overscan: 0.05 }, { tag: "10 % overscan", h: 1080, scale: 100, overscan: 0.1 }]
        }
        function test_the_tray_fits_at_every_size(data) {
            size(data.h * 16 / 9, data.h)
            Display.setUiScale(data.scale)
            DeviceSettings.overscan = data.overscan
            onRow()
            pick("move")
            const tray = find("homeRowTray_pinned")
            tryCompare(tray, "opacity", 1)
            tryVerify(() => column().lift === 1)
            const bar = Math.max(bottomOf(find("sectionNav")), bottomOf(find("statusTray")))
            verify(topOf(tray) >= bar, "under the top bar: " + topOf(tray) + " " + bar)
            verify(bottomOf(tray) <= topOf(find("hintBar")), "above the hint bar")
            const hero = find("heroBlock")
            verify(hero.opacity === 0 || bottomOf(hero) <= topOf(tray), "under the hero's buttons")
        }

        // The Games page has the same rows; a hidden game is shown again there.
        function test_a_hidden_game_is_shown_again_from_games() {
            start("home:" + artFixtures)
            keyClick(Qt.Key_PageDown)
            tryCompare(tc.shell, "currentPage", "games")
            tryVerify(() => find("gamesGrid").activeFocus)
            const id = find("gamesGrid").currentItem.itemId
            verify(menuNow().includes("pin"))
            choose("hide")
            compare(find("gamesGrid").currentItem.itemId, id, "it stays in Games")
            verify(find("gamesGrid").activeFocus)
            verify(!column().rows.some(r => r.ids.includes(id)))
            const rows = menuNow()
            verify(rows.includes("show") && !["pin", "unpin", "hide"].some(r => rows.includes(r)), "only Show: " + rows)
            compare(menu().rows.find(r => r.id === "show").label, "Show on Home")
            compare(menu().rows.find(r => r.id === "show").icon, "visibility")
            homeCallSpy.clear()
            choose("show")
            compare(calls(), ["SetItemHidden " + id])
            verify(column().rows.some(r => r.ids.includes(id)))
            tryVerify(() => toasts().length === 1, 2000, "the hide's alone")
        }

        // A guest's Home cannot be changed: no rows for it, and a title that would open nothing is no stop.
        function test_a_guest_cannot_change_the_home() {
            Library.resetMockForTests("")
            Profiles.lock()
            tc.shell = createTemporaryObject(shellComponent, host)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            tryVerify(() => find("profileList").activeFocus)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(Profiles, "activeProfile", "p3")
            tryVerify(() => find("homePlay").activeFocus)
            keyClick(Qt.Key_Down)
            const rows = menuNow()
            verify(!["pin", "unpin", "hide", "show"].some(r => rows.includes(r)), "" + rows)
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Up)
            tryVerify(() => find("homePlay").activeFocus)
        }

        // A first play leaves Recently added (02 §1.10 "Coming back from a game"): the game's own card in another row, never
        // the neighbour, or A would start another game; in no row, the hero.
        function test_a_first_play_leaves_the_row_it_was_started_from_data() {
            return [{ tag: "in Continue playing", hidden: false, ends: false }, { tag: "in no row", hidden: true, ends: false },
                    { tag: "it ends", hidden: false, ends: true }]
        }
        function test_a_first_play_leaves_the_row_it_was_started_from(data) {
            start("home:" + artFixtures)
            if (data.hidden)
                change(() => Library.setHomeRowHidden("continue", true))
            const id = column().rows.find(r => r.id === "added").ids[1]
            verify(column().select(id))
            compare(column().currentRowId, "added")
            column().forceActiveFocus()
            keyClick(Qt.Key_Return)
            tryVerify(() => Session.running.length === 1)
            const app = createTemporaryObject(windowComponent, host, { appId: Library.sessionAppId(id) })
            tc.shell.addApp(app, "p2")
            tryVerify(() => app.activeFocus)
            if (data.ends) {
                // Its window goes while it still runs, so its card is in Continue playing; the mock keeps no last played, so
                // then it is new again and Continue playing has it no longer: the focus goes with it, not to a neighbour.
                tc.shell.removeApp(app)
                tryVerify(() => column().activeFocus && column().currentRowId === "continue" && column().currentId === id)
                Session.mockEndFromOutside(Session.running[0].instance)
                tryVerify(() => Session.running.length === 0)
                tryVerify(() => column().currentRowId === "added" && column().currentId === id)
                verify(column().activeFocus)
                keyClick(Qt.Key_Left)
                verify(column().currentId !== id)
                compare(column().followed, null, "the player moved: no longer followed")
                return
            }
            keyClick(Qt.Key_HomePage)
            tryVerify(() => HubKeys.onFront(tc))
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)                          // Home
            tryVerify(() => !tc.shell.appOpen)
            verify(!column().rows.some(r => r.id === "added" && r.ids.includes(id)), "it is no longer new")
            if (data.hidden) {
                tryVerify(() => find("homePlay").activeFocus || find("homeDetails").activeFocus)
                tryVerify(() => column().lift === 0)
            } else {
                tryVerify(() => column().activeFocus)
                compare([column().currentRowId, column().currentId], ["continue", id])
                tryVerify(() => column().lift === 1)
            }
        }

        // Nothing to show because the player hid it, all rows or all items: not "Your library is empty", and the button leads
        // to where it is shown again.
        function test_with_every_row_hidden_home_says_so() {
            start("")
            keyClick(Qt.Key_Down)
            for (const row of ["continue", "pinned", "added"])
                change(() => Library.setHomeRowHidden(row, true))
            compare(find("heroTitle").text, "Nothing to show")
            compare(find("homePlay").text, "Open Settings")
            tryVerify(() => find("homePlay").activeFocus)
            verify(!find("homeDetails").visible)
            compare(hintWords(), "Select,Sections")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "settings")
            tryVerify(() => find("page_settings").current.key === "home")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "")
            tryVerify(() => find("homePlay").activeFocus)
            change(() => Library.setHomeRowHidden("continue", false))
            compare(find("homePlay").text, "Play")
            verify(find("homePlay").activeFocus)
            compare(tc.shell.currentPage, "")
        }

        function test_with_every_item_hidden_home_says_so_data() { return [{ tag: "en" }, { tag: "tr" }] }
        function test_with_every_item_hidden_home_says_so(data) {
            DeviceSettings.language = data.tag
            start("home:" + artFixtures)
            const ids = Library.items.map(i => i.id)
            change(() => ids.forEach(id => Library.setItemHidden(id, true)), ids.length)
            compare(find("heroTitle").text, data.tag === "tr" ? "Gösterilecek şey yok" : "Nothing to show")
            verify(!find("heroTitle").truncated)
            verify(!tc.shell.libraryEmpty)
        }

        // Only a part is hidden, and the one shown row has nothing: the title is true then too.
        function test_with_one_empty_row_left_home_says_so() {
            start("")
            for (const row of ["continue", "added"])
                change(() => Library.setHomeRowHidden(row, true))
            compare(Library.pinnedIds, [])
            compare(find("heroTitle").text, "Nothing to show")
        }

        // A guest has no Settings > Home, so the button goes where the games are.
        function startGuest() {
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(shellComponent, host)
            tc.shell.forceActiveFocus()
            tryVerify(() => find("profileList").activeFocus)
            Profiles.switchTo("p3", "")
            tryCompare(Profiles, "activeProfile", "p3")
            tryVerify(() => find("homePlay").activeFocus)
            tryVerify(() => tc.shell.homeRead)
        }
        function test_a_guest_with_a_hidden_home_goes_to_games() {
            Library.resetMockForTests("")
            Library.mockSetHomeRows("p3", ["continue", "pinned", "added"].map(id => ({ id: id, hidden: true })))
            startGuest()
            compare(find("heroTitle").text, "Nothing to show")
            compare(find("homePlay").text, "Open Games")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "games")
        }

        // Details goes with the last row: Play has the focus and its ring, at once and under the Hub.
        function test_home_becomes_empty_with_the_focus_on_details_data() {
            return [{ tag: "on Home", hub: false }, { tag: "under the Hub", hub: true }]
        }
        function test_home_becomes_empty_with_the_focus_on_details(data) {
            start("")
            keyClick(Qt.Key_Right)
            tryVerify(() => find("homeDetails").activeFocus)
            if (data.hub) {
                keyClick(Qt.Key_HomePage)
                tryVerify(() => find("systemActions").activeFocus)
            }
            for (const row of ["continue", "pinned", "added"])
                change(() => Library.setHomeRowHidden(row, true))
            if (data.hub)
                keyClick(Qt.Key_Escape)
            tryVerify(() => find("homePlay").activeFocus)
            tryCompare(findChild(find("homePlay"), "focusRing"), "opacity", 1)
        }

        // The Home is read after the sign-in. Until it is there nothing is drawn that could be wrong (not the empty Home, not a
        // hidden game, not the last player's art) and no key does anything; then Play has the focus.
        function signInHeld() {
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tryVerify(() => find("profileList").activeFocus)
            Library.mockHoldHome(true)
            keyClick(Qt.Key_Return)                                 // the picker stands on Ada
            tryCompare(Profiles, "activeProfile", "p2")
        }
        function listArrives() {
            Library.mockHoldList(false)
            Library.mockListDelayed(0)
        }
        function homeArrives() {
            Library.mockHoldHome(false)
            Library.mockHomeDelayed("p2", 0)
        }
        function blankHome() {
            compare(tc.shell.homeRead, false)
            compare(rowsNow(), "")
            compare(find("heroTitle").text, "")
            compare([find("homePlay").visible, find("homeDetails").visible], [false, false])
            compare([find("heroArtA").picture, find("heroArtB").picture], ["", ""])
            compare(find("heroArt").covers, false, "the backdrop")
            tryCompare(find("homeBed"), "visible", false, 3000, "no words, no bed")
            verify(find("heroBlock").activeFocus)
            compare(hintWords(), "Sections")
        }
        function hintWords() { return tc.shell.hintList.map(h => h.text).join(",") }
        function test_a_late_home() {
            start("home:" + artFixtures)
            change(() => Library.setItemHidden("flatpak:org.example.Racer", true))
            signInHeld()
            blankHome()
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Menu)
            keyClick(Qt.Key_Down)
            tryVerify(() => Library.mockPendingReplies() === 0)     // the list and its Steam games come meanwhile
            blankHome()
            let empty = 0
            const count = () => ++empty
            tc.shell.homeEmptyChanged.connect(count)
            compare(launchedSpy.count, 0)
            compare(tc.shell.currentPage, "")
            homeArrives()
            tryVerify(() => Library.homeLoaded)
            compare(find("heroTitle").text, "Counter Strike", "not the hidden Turbo Racer")
            tc.shell.homeEmptyChanged.disconnect(count)
            compare(empty, 0, "never the empty Home on the way")
            verify(find("homeDetails").activeFocus, "a Steam game of nobody's: no Play")
            compare(hintWords(), "Select,Options,Sections")
            compare(rowsNow(), "continue,added")
        }
        function test_a_home_that_cannot_be_read_is_the_default_one() {
            start("home:" + artFixtures)
            change(() => Library.setHomeRowHidden("added", true))
            Library.mockFailHomeCalls(["GetHome"])
            signInHeld()
            blankHome()
            homeArrives()
            tryVerify(() => rowsNow() === "continue,added")
            tryVerify(() => find("homePlay").activeFocus)
        }
        function test_a_late_home_with_nothing_in_it() {
            start("empty")
            signInHeld()
            blankHome()
            homeArrives()
            tryCompare(find("heroTitle"), "text", "Your library is empty")
            verify(find("homePlay").activeFocus)
            compare(hintWords(), "Select,Sections")
            tryVerify(() => find("heroArt").covers, 2000, "the empty Home's own look")
        }
        // Steam games only: before the profile's own list there is nothing to show, and "empty" would be wrong. Both orders.
        function test_a_late_list_data() {
            return [{ tag: "home first", listFirst: false }, { tag: "list first", listFirst: true }]
        }
        function test_a_late_list(data) {
            start("steamonly")
            Library.mockHoldList(true)
            signInHeld()
            blankHome()
            let empty = 0
            const count = () => ++empty
            tc.shell.homeEmptyChanged.connect(count)
            if (data.listFirst) {
                listArrives()
                tryCompare(Library, "itemsLoaded", true)
                blankHome()
                homeArrives()
            } else {
                homeArrives()
                tryCompare(Library, "homeLoaded", true)
                blankHome()
                listArrives()
            }
            tryCompare(tc.shell, "homeRead", true)
            tc.shell.homeEmptyChanged.disconnect(count)
            compare(empty, 0, "never the empty Home on the way")
            compare(find("heroTitle").text, "Counter Strike")
            verify(find("homeDetails").activeFocus, "a Steam game of nobody's: no Play")
            compare(find("homeRow_continue").count, 5)
        }
        // The first read of the profile's Steam games is under way (ADR-065): what is known so far is on Home and plays. The Steam games join them later. A player on a card stays on it. While the player has not gone into
        // the row the hero shows its first card, the newest game: here that is still the same one, in the next test a Steam game.
        function test_a_first_read_under_way_data() {
            return [{ tag: "on Play", card: false }, { tag: "on a card", card: true }]
        }
        function test_a_first_read_under_way(data) {
            start("home:" + artFixtures)
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tryVerify(() => find("profileList").activeFocus)
            Library.mockHoldFirstRead("p2", true)
            keyClick(Qt.Key_Return)                                 // the picker stands on Ada
            tryCompare(Profiles, "activeProfile", "p2")
            tryCompare(Library, "homeLoaded", true)
            tryVerify(() => Library.mockPendingReplies() === 0)
            compare(Library.itemsLoaded, false)
            compare(rowsNow(), "continue,added")
            compare(continueIds().filter(id => Library.item(id).source === "steam"), [], "no Steam game yet")
            tryVerify(() => find("homePlay").activeFocus)
            compare(find("homePlay").text, "Play")
            if (data.card) {
                keyClick(Qt.Key_Down)
                keyClick(Qt.Key_Right)
                tryVerify(() => column().activeFocus)
            }
            const id = column().currentId
            const title = find("heroTitle").text
            verify(title !== "")
            Library.mockHoldFirstRead("p2", false)
            tryCompare(tc.shell, "homeRead", true)
            verify(continueIds().some(i => Library.item(i).source === "steam"), "the Steam games are in")
            compare([column().currentId, find("heroTitle").text], [id, title])
            verify(data.card ? column().activeFocus : find("homePlay").activeFocus, "the focus stays")
        }
        function test_a_late_steam_game_that_is_the_newest_takes_the_hero() {
            start("home:" + artFixtures)
            Library.mockRemoveItem("flatpak:org.example.Racer")     // the newest is Counter Strike now, a Steam game
            tryVerify(() => find("heroTitle").text === "Counter Strike")
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tryVerify(() => find("profileList").activeFocus)
            Library.mockHoldFirstRead("p2", true)
            keyClick(Qt.Key_Return)                                 // the picker stands on Ada
            tryCompare(Profiles, "activeProfile", "p2")
            tryCompare(Library, "homeLoaded", true)
            tryVerify(() => find("homePlay").activeFocus)
            verify(Library.item(column().currentId).source !== "steam", column().currentId)
            Library.mockHoldFirstRead("p2", false)
            tryCompare(tc.shell, "homeRead", true)
            compare(continueIds()[0], column().currentId)
            compare(find("heroTitle").text, "Counter Strike")
            verify(!find("homePlay").visible, "a Steam game of nobody's: no Play")
            verify(find("homeDetails").activeFocus, "the first button that can be used")
        }
        // Nothing but Steam games, or nothing at all: which of the two is not known, so Home says neither.
        function test_a_first_read_under_way_with_steam_only_data() {
            return [{ tag: "it ends in games", fails: false }, { tag: "it fails", fails: true }]
        }
        function test_a_first_read_under_way_with_steam_only(data) {
            start("steamonly")
            let empty = 0
            const count = () => { if (tc.shell.libraryEmpty) ++empty }
            tc.shell.libraryEmptyChanged.connect(count)
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tryVerify(() => find("profileList").activeFocus)
            Library.mockHoldFirstRead("p2", true)
            keyClick(Qt.Key_Return)
            tryCompare(Profiles, "activeProfile", "p2")
            tryCompare(Library, "homeLoaded", true)
            tryVerify(() => Library.mockPendingReplies() === 0)
            blankHome()
            compare(empty, 0)
            if (data.fails)
                Library.mockFailFirstRead("p2")
            else
                Library.mockHoldFirstRead("p2", false)
            tryCompare(tc.shell, "homeRead", true)
            tc.shell.libraryEmptyChanged.disconnect(count)
            compare(find("heroTitle").text, data.fails ? "Your library is empty" : "Counter Strike")
            compare(empty, data.fails ? 1 : 0, "never on the way")
            tryVerify(() => find(data.fails ? "homePlay" : "homeDetails").activeFocus)
        }
        // Ada's sign-in is cut short: what was read for her is not Sam's.
        function test_a_late_list_and_a_switch() {
            start("steamonly")
            Library.mockHoldList(true)
            signInHeld()
            homeArrives()
            tryCompare(Library, "homeLoaded", true)
            Library.mockListDelayed(0)
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tryVerify(() => find("profileList").activeFocus)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(Profiles, "activeProfile", "p3")
            tryCompare(Library, "homeLoaded", true)
            tryVerify(() => Library.mockPendingReplies() === 0)
            blankHome()
            listArrives()
            tryCompare(tc.shell, "homeRead", true)
            compare(find("heroTitle").text, "Counter Strike")
        }
        function test_a_list_that_cannot_be_read_ends_the_wait() {
            start("empty")
            Library.mockFailList(true)
            signInHeld()
            homeArrives()
            tryCompare(find("heroTitle"), "text", "Your library is empty")
            verify(find("homePlay").activeFocus)
        }
        // Another player's Home: their rows, not the last player's.
        function test_a_profile_switch() {
            threeRows()
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            compare(rowsNow(), "")
            tryVerify(() => find("profileList").activeFocus)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(Profiles, "activeProfile", "p3")
            tryVerify(() => rowsNow() === "continue,added", 2000, "Sam pinned nothing")
            tryVerify(() => find("heroBlock").activeFocus)
            compare(column().currentRowId, "continue")
        }

        // An item leaves Recently added in the minute its fourteen days are over, while Home rests.
        function test_an_item_leaves_recently_added_with_the_clock() {
            start("home:" + artFixtures)
            const oldest = Library.items.find(i => i.title === "Game Fifteen")
            const over = (oldest.added + 14 * 86400) * 1000
            compare(find("homeRow_added").count, 4)
            let changes = 0
            const count = () => ++changes
            column().rowsChanged.connect(count)
            TimeZone.mockSetNow(over - 61000)
            compare(find("homeRow_added").count, 4)
            compare(changes, 0, "a minute that changes nothing makes no row again")
            TimeZone.mockSetNow(over)
            compare(find("homeRow_added").ids.includes(oldest.id), false)
            compare([find("homeRow_added").count, changes], [3, 1])
            column().rowsChanged.disconnect(count)
        }

        function test_row_three_comes_back_after_a_section_and_the_quick_menu() {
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
            threeRows()
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            const gone = column().currentId
            const next = find("homeRow_pinned").ids[1]
            verify(find("homeRow_continue").ids.includes(gone))
            Library.mockRemoveItem(gone)
            tryVerify(() => !column().rows.some(r => r.ids.includes(gone)))
            compare(column().currentRowId, "pinned")
            compare(column().currentId, next)
            verify(find("homeRow_pinned").focused)
            compare(find("heroTitle").text, Library.item(next).title)
        }

        // ---- a new console (RUY-2089) ----

        // Nothing played, ten installed: Turbo Racer is the ninth by title and new.
        function onTheNinth() {
            start("unplayed")
            tryVerify(() => rowsNow() === "continue,added")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            compare([column().currentRowId, column().currentId], ["added", "flatpak:org.example.Racer"])
        }
        function oneNewGame() {
            start("unplayed")
            for (const i of Library.items.filter(i => i.id !== "flatpak:org.example.Puzzle"))
                Library.mockRemoveItem(i.id)
            tryVerify(() => Library.items.length === 1)
        }
        function test_one_new_game_is_on_home_once() {
            oneNewGame()
            verify(Library.items[0].added > 0)
            compare(rowsNow(), "continue")
            compare(find("homeRowTitle_continue").text, "Installed")
            DeviceSettings.language = "tr"
            tryCompare(find("homeRowTitle_continue"), "text", "Kurulu olanlar")
        }
        // The first game the console ever plays: the rows change around it, and the player is on its card.
        function test_the_first_game_played_from_the_lower_row() {
            const racer = "flatpak:org.example.Racer"
            onTheNinth()
            keyClick(Qt.Key_Return)
            tryCompare(launchedSpy, "count", 1)
            tryVerify(() => Session.running.length === 1)
            const app = createTemporaryObject(windowComponent, host, { appId: Library.sessionAppId(racer) })
            tc.shell.addApp(app, "p2")
            Usage.mockSetLastPlayed("p2", { "flatpak:org.example.Racer": Math.floor(Date.now() / 1000) })
            Session.mockEndFromOutside(Session.running[0].instance)
            tc.shell.removeApp(app)
            tryVerify(() => Session.running.length === 0)
            tryVerify(() => find("homeRowTitle_continue").text === "Continue playing")
            compare(continueIds(), [racer])
            compare(column().rows.find(r => r.id === "added").ids, ["steam:730", "flatpak:org.example.Puzzle"])
            tryVerify(() => column().activeFocus)
            compare([column().currentRowId, column().currentId], ["continue", racer])
        }
        // One game fewer: the ninth moves up and its row goes with the focus in it.
        function test_the_lower_row_goes_under_the_player() {
            onTheNinth()
            Library.mockRemoveItem("steam:367520")
            tryVerify(() => rowsNow() === "continue")
            verify(continueIds().includes("flatpak:org.example.Racer"))
            tryVerify(() => find("homePlay").activeFocus)
            compare(find("heroTitle").text, "Block Puzzle")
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

        function test_zz_shot_three_rows_data() { return test_zz_shot_home_data() }
        function test_zz_shot_three_rows(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const save = name => grabImage(tc.shell).save(shotsDir + "/" + "home-rows-" + name + "-" + data.tag + ".png")
            size(data.w, data.h)
            DeviceSettings.language = data.lang
            threeRows()
            wait(1700)
            save("three-default")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            wait(1700)
            save("row2")
            if (data.tag !== "1080")
                return
            for (let i = 0; i < 8; ++i)
                keyClick(Qt.Key_Right)
            wait(1700)
            save("pinned-scroll")
            keyClick(Qt.Key_Down)
            wait(Theme.glideMs / 5)                     // on the way
            save("three-moving")
            keyClick(Qt.Key_Left)
            wait(1700)
            save("row3")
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
            keyClick(Qt.Key_Up)
            wait(1700)
            grabImage(tc.shell).save(shotsDir + "/home-rows-back-up.png")
            for (const i of Library.items.slice(1))
                Library.mockRemoveItem(i.id)
            tryVerify(() => Library.items.length === 1)
            wait(1700)
            grabImage(tc.shell).save(shotsDir + "/home-rows-one-game.png")
        }
        // Half way up: hero and rows are one piece.
        function test_zz_shot_on_the_way_up() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start("covers:" + artFixtures)
            wait(1700)
            Theme.motionFactor = 4
            keyClick(Qt.Key_Down)
            tryVerify(() => column().lift > 0.4)
            grabImage(tc.shell).save(shotsDir + "/home-rows-moving-up.png")
        }
        function test_zz_shot_logo() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start("playart:" + artFixtures)
            tryVerify(() => find("heroBlock").logoShown)
            wait(1700)
            grabImage(tc.shell).save(shotsDir + "/home-rows-logo.png")
        }

        // A new console with one game, never played; and Home while it is being read.
        function test_zz_shot_new_console_data() { return [{ tag: "en" }, { tag: "tr" }] }
        function test_zz_shot_new_console(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            DeviceSettings.language = data.tag
            oneNewGame()
            wait(1700)
            grabImage(tc.shell).save(shotsDir + "/" + "home-rows-new-console-" + data.tag + ".png")
        }
        function test_zz_shot_being_read() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start("covers:" + artFixtures)
            signInHeld()
            wait(1700)
            grabImage(tc.shell).save(shotsDir + "/home-rows-being-read.png")
            homeArrives()
        }

        function test_zz_shot_empty() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start("empty")
            wait(900)
            grabImage(tc.shell).save(shotsDir + "/home-rows-empty.png")
        }

        function test_zz_shot_daylight() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            DeviceSettings.theme = "daylight"
            start("covers:" + artFixtures)
            wait(1700)
            grabImage(tc.shell).save(shotsDir + "/home-rows-daylight-play.png")
        }
        function test_zz_shot_no_room_data() {
            return [{ tag: "125", scale: 125, overscan: 0.05 }, { tag: "150", scale: 150, overscan: 0.05 },
                    { tag: "200", scale: 200, overscan: 0.05 }, { tag: "overscan10", scale: 0, overscan: 0.1 }]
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

        // A lifted card, a lifted row and what a cancel leaves (RUY-2077), against the boards Reorder-*.
        function test_zz_shot_reorder_data() {
            return test_zz_shot_home_data().concat([{ tag: "150", w: 1920, h: 1080, lang: "en", scale: 150 },
                                                    { tag: "200", w: 1920, h: 1080, lang: "en", scale: 200 }])
        }
        function test_zz_shot_reorder(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const save = name => {
                wait(1700)
                grabImage(tc.shell).save(shotsDir + "/home-reorder-" + name + "-" + data.tag + ".png")
            }
            size(data.w, data.h)
            DeviceSettings.language = data.lang
            Display.setUiScale(data.scale ?? 0)
            const id = onPin()
            menuNow()
            save("menu")
            pick("move")
            keyClick(Qt.Key_Right)
            save("card")
            keyClick(Qt.Key_Escape)
            save("cancel")
            run(Library.sessionAppId(id))
            keyClick(Qt.Key_Up)
            pick("move")
            keyClick(Qt.Key_Up)
            save("row")
            keyClick(Qt.Key_Escape)
            save("cancel-row")
        }

        // The menus of the player's Home, the focused title and the toast (RUY-1882).
        function test_zz_shot_menus_data() { return test_zz_shot_home_data() }
        function test_zz_shot_menus(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const save = name => grabImage(tc.shell).save(shotsDir + "/" + "home-menus-" + name + "-" + data.tag + ".png")
            size(data.w, data.h)
            DeviceSettings.language = data.lang
            threeRows()
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Right)
            menuNow()
            wait(1700)
            save("card")
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Up)
            wait(1700)
            save("title")
            menuNow()
            wait(1700)
            save("row")
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Left)                       // a Flatpak game, pinned too
            run(Library.sessionAppId(column().currentId))
            menuNow()
            wait(1700)
            save("running-pinned")
            choose("hide")
            wait(1700)
            save("toast")
            keyClick(Qt.Key_PageDown)
            tryVerify(() => find("gamesGrid") && find("gamesGrid").activeFocus)
            change(() => Library.setItemHidden(find("gamesGrid").currentItem.itemId, true))
            menuNow()
            wait(1700)
            save("hidden-game")
        }
        function test_zz_shot_guest_data() { return test_zz_shot_home_data() }
        function test_zz_shot_guest(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            size(data.w, data.h)
            DeviceSettings.language = data.lang
            Library.resetMockForTests("")
            Library.mockSetHomeRows("p3", ["continue", "pinned", "added"].map(id => ({ id: id, hidden: true })))
            startGuest()
            wait(1700)
            grabImage(tc.shell).save(shotsDir + "/home-guest-hidden-" + data.tag + ".png")
        }

        // The hero's menu at a large UI size: open, and at its last row.
        function test_zz_shot_hero_menu_large_data() { return [{ tag: "150", scale: 150 }, { tag: "200", scale: 200 }] }
        function test_zz_shot_hero_menu_large(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            Display.setUiScale(data.scale)
            start("covers:" + artFixtures)
            keyClick(Qt.Key_Menu)
            wait(1700)
            grabImage(tc.shell).save(shotsDir + "/home-rows-hero-menu-" + data.tag + ".png")
            for (let i = 0; i < 8; ++i)
                keyClick(Qt.Key_Down)
            wait(1700)
            grabImage(tc.shell).save(shotsDir + "/home-rows-hero-menu-" + data.tag + "-last.png")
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
