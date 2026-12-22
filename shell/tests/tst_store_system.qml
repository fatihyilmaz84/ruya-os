import QtQuick
import QtTest
import RuyaShell

// RUY-1685 (PW-3d; 04 §5.6, 02 §1): the Store's apps that play one system, the "storeSystem" page (StorePage with
// params { system, systemName }), as the Play with picker and the game options' "None installed" open it. Against the
// mock catalogue: Mednafen plays "psx" and "snes" and names no controller support. Controller keys only. Signs in as
// "Ada" (p2, no PIN).
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    TestCase {
        id: tc
        name: "StoreSystem"
        when: windowShown

        readonly property string mednafen: "org.example.Mednafen"
        property Shell shell: null

        function find(name) { return findChild(tc.shell, name) }
        function view() { return find("page_storeSystem") }
        function grid() { return findChild(view(), "storeResults") }
        function card(id) { return findChild(view(), "appCard_" + id) }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.language = "en"
            Store.mockReset()
            Store.mockCatalogChanged()
            Store.controllerFilter = "any"
            tryVerify(() => Store.mockPendingReplies() === 0 && Store.app(tc.mednafen).compatible === true, 2000)
        }

        function cleanup() {
            DeviceSettings.language = "en"
            host.width = 1280
            host.height = 720
            Store.mockReset()
            Store.mockCatalogChanged()
            tryVerify(() => Store.mockPendingReplies() === 0, 2000)
        }

        function start() {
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
            wait(50)                // the Return that signed in has been released
        }

        function openView(system, systemName) {
            tc.shell.openPage("storeSystem", { system: system, systemName: systemName })
            tryCompare(tc.shell, "currentPage", "storeSystem")
            verify(view())
        }

        function closeView() {
            keyClick(Qt.Key_Escape)
            tryVerify(() => tc.shell.currentPage !== "storeSystem", 2000)
            tryVerify(() => view() === null, 5000, "the view is gone")
        }

        function test_the_view_lists_the_apps_that_play_its_system() {
            start()
            const searches = Store.mockSearchCount()
            openView("psx", "PlayStation")
            compare(view().title, "Apps that play PlayStation")
            compare(view().gridIds, [tc.mednafen], "only the apps whose record names the system")
            compare(view().hints.map(h => h.action), ["accept", "back"])
            tryVerify(() => card(tc.mednafen) && card(tc.mednafen).focused, 2000, "the focus is on the first card")
            verify(grid().activeFocus)
            verify(!findChild(view(), "storeToolbar").visible, "no toolbar")
            verify(!findChild(view(), "storeRows").visible, "no rows")
            verify(!findChild(view(), "storeMessage").visible)
            verify(!tc.shell.navShown, "a detail page: no section nav")
            compare(Store.mockSearchCount(), searches, "no service call: the catalogue the shell holds")
            compare(Store.controllerFilter, "any", "the controller filter is not touched")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "appDetail")
            compare(find("page_appDetail").params.appId, tc.mednafen)
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "storeSystem")
            tryVerify(() => card(tc.mednafen).focused, 2000, "Back from the app lands on its card")
            closeView()
            tryVerify(() => find("homePlay").activeFocus, 2000, "Back returns to the opener's focus")
            compare(Store.mockSearchCount(), searches, "closing it does not search either")
        }

        // The view follows the catalogue: an app that stops fitting leaves it, and the empty state shows.
        function test_the_view_follows_the_catalogue_and_shows_an_empty_state() {
            start()
            openView("snes", "Super Nintendo")
            tryVerify(() => card(tc.mednafen) && card(tc.mednafen).focused, 2000)
            Store.mockSetMinApiLevel(tc.mednafen, 1)
            tryVerify(() => view().gridIds.length === 0, 2000, "needs a newer API level: not listed")
            const empty = findChild(view(), "storeMessage")
            verify(empty.visible)
            compare(empty.text, "No apps for Super Nintendo yet.")
            closeView()
            tryVerify(() => find("homePlay").activeFocus, 2000)
        }

        function test_a_system_no_app_plays_shows_the_empty_state() {
            start()
            openView("n64", "Nintendo 64")
            compare(view().title, "Apps that play Nintendo 64")
            compare(grid().count, 0)
            const empty = findChild(view(), "storeMessage")
            verify(empty.visible)
            compare(empty.text, "No apps for Nintendo 64 yet.")
            verify(view().activeFocus, "the focus stays in the view")
            compare(view().hints.map(h => h.action), ["back"], "nothing to select: B only")
            closeView()
            tryVerify(() => find("homePlay").activeFocus, 2000, "Back still leaves it")
        }

        // RUY-1706: before the first read of the catalogue ended the view says "Loading…", not that no app plays the
        // system; after an empty answer it says "No apps for %1 yet.".
        // An app arrives in an empty view: the empty grid kept the focus, not the Search row nobody sees, so its card has it.
        function test_an_app_that_arrives_has_the_focus() {
            start()
            Store.mockSetMinApiLevel(tc.mednafen, 1)
            openView("snes", "Super Nintendo")
            tryVerify(() => findChild(view(), "storeMessage").visible, 2000, "no app yet")
            wait(50)
            verify(grid().activeFocus, "the empty grid has the focus")
            keyClick(Qt.Key_Return)
            verify(!findChild(tc.shell, "storeSearchEntry").visible, "Accept opens no search")
            Store.mockSetMinApiLevel(tc.mednafen, 0)
            tryVerify(() => card(tc.mednafen) && card(tc.mednafen).focused, 2000, "its card has the focus")
            wait(50)
            verify(card(tc.mednafen).focused)
        }

        function test_the_view_says_loading_until_the_first_read_ended() {
            start()
            Store.mockCatalogueUnread()
            Store.mockCatalogueDelayed(1500)
            compare(Store.catalogueRead, false)
            openView("n64", "Nintendo 64")
            const message = findChild(view(), "storeMessage")
            verify(message.visible, "the loading line shows")
            compare(message.text, "Loading…")
            compare(view().hints.map(h => h.action), ["back"], "nothing to select yet: B only")
            verify(view().activeFocus, "the focus stays in the view")
            tryCompare(Store, "catalogueRead", true, 5000)
            tryVerify(() => message.text === "No apps for Nintendo 64 yet.", 2000, "the empty answer: " + message.text)
            verify(message.visible)
            closeView()
            tryVerify(() => find("homePlay").activeFocus, 2000, "Back still leaves it")
        }

        // A failed first read is an outcome too: the view does not wait for ever.
        function test_a_failed_first_read_ends_the_loading_line() {
            start()
            Store.mockCatalogueUnread()
            Store.mockCatalogueFails(true)
            Store.mockCatalogueDelayed(700)
            openView("n64", "Nintendo 64")
            const message = findChild(view(), "storeMessage")
            compare(message.text, "Loading…")
            tryCompare(Store, "catalogueRead", true, 5000)
            tryVerify(() => message.text === "No apps for Nintendo 64 yet.", 2000, "the failure: " + message.text)
            closeView()
        }

        // RUY-1706: a long system name in the title stays inside the safe area (it elides at its right edge). The longest
        // name of systems.toml, in Turkish, at 720p.
        function test_a_long_system_name_stays_inside_the_safe_area() {
            DeviceSettings.language = "tr"
            start()
            openView("snes", "Super Nintendo Entertainment System")
            const title = findChild(view(), "pageTitle")
            const full = "Super Nintendo Entertainment System oynatan uygulamalar"
            compare(view().title, full, "the page's title is whole")
            const margin = host.width * Theme.safeArea
            // The page slides in: measure where it has settled.
            tryVerify(() => Math.abs(title.mapToItem(tc.shell, 0, 0).x - margin) < 0.5, 2000, "starts at the safe area's left edge")
            const left = title.mapToItem(tc.shell, 0, 0).x
            verify(title.text !== full && title.text.endsWith("\u2026") && full.startsWith(title.text.slice(0, -1)),
                   "too long for the room: elided at the right edge: " + title.text)
            verify(left + title.contentWidth <= host.width - margin + 0.5,
                   "ends inside the safe area: " + (left + title.contentWidth) + " <= " + (host.width - margin))
            closeView()
        }

        // Over the Store section: the section's controller filter, its search and its results stay as they were, and
        // Back lands where the focus was. The view lists the emulator although the section hides apps without
        // controller support.
        function test_the_section_keeps_its_filter_and_search() {
            start()
            keyClick(Qt.Key_Up)                          // the section nav
            for (let i = 0; i < 4; ++i)
                keyClick(Qt.Key_Right)
            compare(find("sectionNav").currentKey, "store")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "store")
            const section = find("page_store")
            tryCompare(Store, "controllerFilter", "gamepad")
            section.beginSearch("racer")
            tryVerify(() => Store.results.length === 2 && Store.mockPendingReplies() === 0, 2000)
            const sectionGrid = findChild(section, "storeResults")
            tryVerify(() => sectionGrid.activeFocus, 2000)
            keyClick(Qt.Key_Right)
            compare(sectionGrid.currentIndex, 1)
            const results = Store.results.map(a => a.id)
            const searches = Store.mockSearchCount()

            openView("psx", "PlayStation")
            compare(view().gridIds, [tc.mednafen], "listed although it names no controller support")
            tryVerify(() => card(tc.mednafen) && card(tc.mednafen).focused, 2000)
            compare(Store.controllerFilter, "gamepad")
            closeView()

            compare(tc.shell.currentPage, "store")
            compare(Store.controllerFilter, "gamepad", "the section's filter")
            verify(section.searching)
            compare(section.query, "racer")
            compare(Store.results.map(a => a.id), results, "the section's results")
            compare(Store.mockSearchCount(), searches, "no search on the way in or out")
            tryVerify(() => sectionGrid.activeFocus, 2000, "Back lands on the section's results")
            compare(sectionGrid.currentIndex, 1, "on the card it left")
        }

        // ---- Screenshots (dev.ps1 shots): the view and its empty state, both sizes, both languages ----

        function test_zz_screenshots_data() {
            return [{ tag: "en-1080", lang: "en", w: 1920, h: 1080 }, { tag: "tr-720", lang: "tr", w: 1280, h: 720 },
                    { tag: "en-720", lang: "en", w: 1280, h: 720 }, { tag: "tr-1080", lang: "tr", w: 1920, h: 1080 }]
        }
        function test_zz_screenshots(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const at = "-" + data.tag + ".png"
            host.width = data.w
            host.height = data.h
            DeviceSettings.language = data.lang
            start()
            openView("psx", "PlayStation")
            tryVerify(() => card(tc.mednafen) && card(tc.mednafen).focused, 2000)
            wait(700)
            grabImage(tc.shell).save(shotsDir + "/store-system" + at)
            closeView()
            Store.mockCatalogueUnread()
            Store.mockCatalogueDelayed(6000)
            openView("n64", "Nintendo 64")
            wait(700)
            grabImage(tc.shell).save(shotsDir + "/store-system-loading" + at)
            tryCompare(Store, "catalogueRead", true, 10000)
            wait(700)
            grabImage(tc.shell).save(shotsDir + "/store-system-empty" + at)
            closeView()
            openView("snes", "Super Nintendo Entertainment System")
            wait(700)
            grabImage(tc.shell).save(shotsDir + "/store-system-long" + at)
        }
    }
}
