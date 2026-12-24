import QtQuick
import QtTest
import RuyaShell

// ArtRoles (RUY-873): the one rule that picks a Library item's art role. The function tests cover each role
// missing, empty strings and a null art map, and one test for each step of the picture behind a page or a hero
// (`behind`, RUY-2154); the surface tests give an item that carries only a card (and one
// that carries only a cover, besides the icon) to every surface that draws a Library item's picture: the launch
// splash, the close card, the quick menu, the games grid, the Home Recent row and the screen saver. Properties,
// not pixels. Fixtures: the mock `artroles:<dir>` library (Card Only, Cover Only). Signs in as "Ada" (p2).
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    Component {
        id: saverComponent
        ScreenSaver { anchors.fill: parent }
    }

    Component {
        id: appComponent
        Item { property string appId: "" }
    }

    TestCase {
        id: tc
        name: "ArtRoles"
        when: windowShown

        property Shell shell: null
        readonly property string cardOnly: "flatpak:org.example.CardOnly"
        readonly property string coverOnly: "flatpak:org.example.CoverOnly"
        readonly property string cardArt: artFixtures + "/playcard.png"
        readonly property string coverArt: artFixtures + "/playcover.png"

        function find(name) { return findChild(tc.shell, name) }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.reducedMotion = false
            Library.resetMockForTests("artroles:" + artFixtures)
            Session.mockReset()
        }

        // Signs in; the library holds `items` items (0: any number).
        function start(items = 12) {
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
            tryVerify(() => items === 0 || Library.items.length === items)
            tryVerify(() => find("homePlay").activeFocus, 2000, "Play takes focus after sign-in")
        }

        // Launches `id` and gives its window to the shell: the app is running and in front.
        function runInFront(id) {
            Library.launch(id)
            tryVerify(() => Session.running.length === 1, 2000, "the mock Session runs it")
            const app = createTemporaryObject(appComponent, host, { appId: Library.sessionAppId(id) })
            tc.shell.addApp(app, "p2")
            tryVerify(() => tc.shell.focusedApp === app, 2000, "the app is in front")
        }

        function artData() {
            return [{ tag: "card only", id: cardOnly, art: cardArt }, { tag: "cover only", id: coverOnly, art: coverArt }]
        }

        // ---- the function ---------------------------------------------------------------------------

        function test_wide_order_and_gaps() {
            compare(ArtRoles.wide({ hero: "h", card: "c", cover: "v", tile: "t" }), "h")
            compare(ArtRoles.wide({ card: "c", cover: "v", tile: "t" }), "c")
            compare(ArtRoles.wide({ cover: "v", tile: "t" }), "v")
            compare(ArtRoles.wide({ tile: "t" }), "t")
            compare(ArtRoles.wide({ icon: "i", logo: "l" }), "", "icon and logo are no roles of this rule")
            compare(ArtRoles.wide({}), "")
        }

        function test_tile_order_and_gaps() {
            compare(ArtRoles.tile({ hero: "h", card: "c", cover: "v", tile: "t" }), "t")
            compare(ArtRoles.tile({ hero: "h", card: "c", cover: "v" }), "c")
            compare(ArtRoles.tile({ hero: "h", cover: "v" }), "v")
            compare(ArtRoles.tile({ hero: "h" }), "h")
            compare(ArtRoles.tile({ icon: "i" }), "")
            compare(ArtRoles.tile({}), "")
        }

        function test_empty_strings_are_absent() {
            compare(ArtRoles.wide({ hero: "", card: "", cover: "v", tile: "t" }), "v", "an empty hero and card are skipped")
            compare(ArtRoles.tile({ tile: "", card: "", cover: "", hero: "h" }), "h")
            compare(ArtRoles.wide({ hero: "", card: "", cover: "", tile: "" }), "")
            compare(ArtRoles.tile({ tile: undefined, card: null, cover: "v" }), "v")
        }

        function test_a_trailers_still_is_its_poster_then_hero_cover_card() {
            compare(ArtRoles.poster({ poster: "p", hero: "h", cover: "v", card: "c" }), "p")
            compare(ArtRoles.poster({ poster: "", hero: "h", cover: "v", card: "c" }), "h")
            compare(ArtRoles.poster({ cover: "v", card: "c" }), "v")
            compare(ArtRoles.poster({ card: "c" }), "c")
            compare(ArtRoles.poster({ icon: "i" }), "")
            compare(ArtRoles.poster(null), "")
        }

        function test_no_art_map_gives_empty() {
            compare(ArtRoles.wide(null), "")
            compare(ArtRoles.wide(undefined), "")
            compare(ArtRoles.tile(null), "")
            compare(ArtRoles.tile(undefined), "")
        }

        // ---- the picture behind a page or a hero (RUY-2154): one test a step ---------------------------

        // `behind` of a game with every picture from `step` on in the order, and none before it.
        function behindFrom(step) {
            const all = ["hero", "card", "screenshot", "snap", "title", "cover"].slice(step)
            const has = name => all.indexOf(name) >= 0 ? name : ""
            return ArtRoles.behind({ kind: "game", art: { hero: has("hero"), card: has("card"), cover: has("cover"), tile: "tile",
                                                                  snap: has("snap"), title: has("title") } },
                                   { screenshot: has("screenshot") })
        }
        function check(got, picture, kind) {
            compare(got.picture, picture)
            compare(got.kind, kind)
        }

        function test_behind_1_the_hero() {
            check(behindFrom(0), "hero", "wide")
            check(ArtRoles.behind({ art: { hero: "h", card: "c" } }, { hero: "store" }), "store", "wide")
        }
        function test_behind_2_the_card() { check(behindFrom(1), "card", "wide") }
        function test_behind_3_the_first_screenshot() {
            check(behindFrom(2), "screenshot", "wide")
            check(ArtRoles.behind({ art: { cover: "v" }, playScreenshots: ["one", "two"] }), "one", "wide")
        }
        function test_behind_4_the_snap() { check(behindFrom(3), "snap", "pixel") }
        function test_behind_5_the_title_picture() { check(behindFrom(4), "title", "pixel") }
        function test_behind_6_the_own_cover() { check(behindFrom(5), "cover", "cover") }
        function test_behind_7_nothing_is_the_ground() {
            check(behindFrom(6), "", "")            // a tile is no step of this order
            check(ArtRoles.behind({ art: { icon: "i", logo: "l" }, playScreenshots: [] }), "", "")
            check(ArtRoles.behind({}), "", "")
            check(ArtRoles.behind(null), "", "")
        }
        function test_behind_8_an_app_has_its_hero_only() {
            const app = { kind: "app", art: { card: "c", cover: "v", tile: "t", snap: "n", title: "i" }, playScreenshots: ["s"] }
            check(ArtRoles.behind(app, { screenshot: "s" }), "", "")
            app.art.hero = "h"
            check(ArtRoles.behind(app), "h", "wide")
        }

        // Home's hero takes its picture from `behind`: an app's card is not drawn, a game's first screenshot is.
        function test_home_hero_takes_the_picture_behind() {
            start()
            const hero = find("heroArt")
            const shown = () => find(hero.showB ? "heroArtB" : "heroArtA").picture
            hero.show({ id: "test:app", title: "App", kind: "app", art: { card: cardArt } })
            tryVerify(() => shown() === "", 2000)
            hero.show({ id: "test:game", title: "Game", kind: "game", art: { tile: coverArt }, playScreenshots: [cardArt] })
            tryVerify(() => shown() === cardArt, 2000)
        }

        // The 2:3 cards of the Games grid and of Home's rows ask for the cover.
        function test_the_cover_cards_ask_for_the_cover_role() {
            Library.resetMockForTests("playart:" + artFixtures)
            tryVerify(() => Library.items.some(i => (i.art.cover ?? "") !== "" && (i.art.card ?? "") !== ""), 2000)
            const item = Library.items.find(i => (i.art.cover ?? "") !== "" && (i.art.card ?? "") !== "")
            start(0)
            tc.shell.openSection("games")
            tryVerify(() => find("gameCard_" + item.id), 2000, "the card is in the grid")
            compare(find("gameCard_" + item.id).picture, item.art.cover)
            compare(find("homeCard_continue_" + item.id).picture, item.art.cover)
        }

        // ---- the surfaces ---------------------------------------------------------------------------

        function test_launch_splash_data() { return artData() }
        function test_launch_splash(data) {
            start()
            Library.launch(data.id)
            const splash = find("launchSplash")
            tryVerify(() => splash.shown, 2000, "the splash comes up")
            compare(splash.picture, data.art)
        }

        function test_close_card_data() { return artData() }
        function test_close_card(data) {
            start()
            runInFront(data.id)
            tc.shell.runOption("home", data.id, "close")
            const splash = find("launchSplash")
            tryVerify(() => tc.shell.closingScreen, 2000, "the closing screen comes up")
            verify(splash.closing)
            compare(splash.picture, data.art)
        }

        function test_quick_menu_picture_data() { return artData() }
        function test_quick_menu_picture(data) {
            start()
            runInFront(data.id)
            compare(tc.shell.quickMenuApp.picture, data.art)
        }

        function test_running_strip_picture_is_the_tile_role_data() { return artData() }
        function test_running_strip_picture_is_the_tile_role(data) {
            start()
            compare(tc.shell.cardArtOfRun({ item: "", appId: Library.sessionAppId(data.id) }), data.art)
        }

        function test_home_recent_card_data() { return artData() }
        function test_home_recent_card(data) {
            start()
            tryVerify(() => find("homeCard_continue_" + data.id), 2000, "the card is in the Recent row")
            compare(find("homeCard_continue_" + data.id).picture, data.art)
        }

        function test_games_card_data() { return artData() }
        function test_games_card(data) {
            start()
            keyClick(Qt.Key_Up)                          // the section nav
            keyClick(Qt.Key_Right)
            compare(find("sectionNav").currentKey, "games")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "games")
            tryVerify(() => find("gameCard_" + data.id), 2000, "the card is in the grid")
            compare(find("gameCard_" + data.id).picture, data.art)
        }

        // ---- screenshots (dev.ps1 shots; 1080p): the card-only and cover-only items on Home, the launch splash and the grid ----

        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            host.width = 1920
            host.height = 1080
            start()
            wait(900)
            grabImage(tc.shell).save(shotsDir + "/" + "160-artroles-home-card-only-1080p.png")
            keyClick(Qt.Key_Down)
            tryVerify(() => find("homeRow_continue").focused)
            keyClick(Qt.Key_Right)
            tryCompare(find("homeRow_continue"), "currentIndex", 1)
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Up)
            wait(900)
            grabImage(tc.shell).save(shotsDir + "/" + "161-artroles-home-cover-only-1080p.png")
            Library.launch(coverOnly)
            tryVerify(() => find("launchSplash").shown, 2000)
            wait(1200)
            grabImage(tc.shell).save(shotsDir + "/" + "162-artroles-splash-cover-only-1080p.png")
            tc.shell.destroy()
            tc.shell = null
            Session.mockReset()
            start()
            // An app without hero art (RUY-2154): its card stays off the background, which is its own ground.
            find("heroArt").show({ id: cardOnly, title: "Card Only", kind: "app", art: { card: cardArt } })
            wait(900)
            grabImage(tc.shell).save(shotsDir + "/" + "164-artroles-home-app-without-hero-1080p.png")
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "games")
            tryVerify(() => find("gameCard_" + cardOnly), 2000)
            wait(900)
            grabImage(tc.shell).save(shotsDir + "/" + "163-artroles-games-1080p.png")
        }

        function test_screen_saver_keeps_items_with_card_or_cover_art() {
            tryVerify(() => Library.items.length === 12)
            const saver = createTemporaryObject(saverComponent, host, { width: 1280, height: 720 })
            verify(saver)
            // Nothing else of this library has a hero or a tile: the pool is these two, not every app.
            compare(saver.pool.map(i => i.id).sort(), [cardOnly, coverOnly])
            const shown = [findChild(saver, "saverLayer0").picture, findChild(saver, "saverLayer1").picture].sort()
            compare(shown, [cardArt, coverArt].sort())
        }
    }
}
