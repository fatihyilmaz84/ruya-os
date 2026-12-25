import QtQuick
import QtTest
import RuyaShell

// The filter bar on the Games and Apps pages (RUY-1913, RUY-1915, RUY-1916; 02 §1.11, 04 §5.8): the rules of `LibraryQuery`
// on plain items, then the pages: the choice, the empty result with its Clear filters, Search with the on-screen keyboard, and
// the bar, its sheets and the empty result at every UI size. Controller keys only. Signs in as "Ada" (p2, no PIN).
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    SignalSpy { id: launchSpy; target: Library; signalName: "launchRequested" }
    SignalSpy { id: shownSpy; signalName: "shownKeyChanged" }

    Component { id: idModelComponent; IdModel {} }

    TestCase {
        id: tc
        name: "LibraryFilters"
        when: windowShown

        property Shell shell: null
        property string section: "games"

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            launchSpy.clear()
            Session.mockReset()
        }
        function cleanup() {
            size(1280, 720)
            DeviceSettings.language = "en"
            DeviceSettings.overscan = 0.05
            Display.setUiScale(0)
        }
        function size(w, h) {
            host.width = w
            host.height = h
        }

        // ---- the rules, on plain items ----

        function item(id, title, more) {
            return Object.assign({ id: id, title: title, source: "steam", lastPlayed: 0, added: 0,
                                   installations: [{ source: "steam" }] }, more ?? {})
        }
        function rom(id, title, system, name) {
            return item(id, title, { source: "rom", installations: [{ source: "rom" }], romSystem: system, romSystemName: name })
        }
        function idsOf(items, choice, running) {
            const facts = LibraryQuery.facts(items)
            return LibraryQuery.ids(facts, LibraryQuery.known(facts), Object.assign(LibraryQuery.defaults(), choice ?? {}), running ?? [])
        }
        readonly property var shelf: [
            item("both", "Both", { source: "flatpak", installations: [{ source: "flatpak" }, { source: "steam" }] }),
            item("steam", "Steam game"),
            item("play", "Play game", { source: "flatpak", play: true, installations: [{ source: "flatpak", play: true }] }),
            rom("gba", "Advance", "gba", "Game Boy Advance"),
            rom("md", "Mega", "megadrive", "Mega Drive"),
            rom("odd", "Odd", "", "")]

        function test_source_matches_any_installation_and_groups_are_and() {
            compare(idsOf(shelf, { source: ["steam"] }), ["both", "steam"])
            compare(idsOf(shelf, { source: ["flatpak"] }), ["both"], "a .play is not a Store item")
            compare(idsOf(shelf, { source: ["play", "steam"] }), ["both", "play", "steam"], "one of the group's")
            compare(idsOf(shelf, { system: ["pc"] }), ["both", "play", "steam"])
            compare(idsOf(shelf, { system: ["megadrive", "gba"] }), ["gba", "md"])
            compare(idsOf(shelf, { source: ["steam"], system: ["gba"] }), [], "both groups")
            compare(idsOf(shelf, { source: ["rom"], query: "ADV" }), ["gba"], "and the words")
        }

        function test_the_values_are_the_librarys_pc_first() {
            const known = LibraryQuery.known(LibraryQuery.facts(shelf))
            compare(known.source, ["rom", "steam", "flatpak", "play"])
            compare(known.system.map(s => s.name), ["PC", "Game Boy Advance", "Mega Drive"], "a ROM without a system is in none")
            const steamOnly = LibraryQuery.known(LibraryQuery.facts([shelf[1]]))
            compare(steamOnly.source, ["steam"])
            compare(steamOnly.system.map(s => s.key), ["pc"])
        }

        // The last game of a chosen value goes: there is no chip for it any more, so it must not filter either.
        function test_a_chosen_value_the_library_has_not_filters_nothing() {
            compare(idsOf([shelf[1]], { source: ["rom"], system: ["gba"] }), ["steam"])
        }

        function test_the_three_sorts() {
            const items = [item("c", "Cobalt", { lastPlayed: 5, added: 0 }), item("a", "amber", { lastPlayed: 0, added: 9 }),
                           item("b", "Basalt", { lastPlayed: 7, added: 3 }), item("d", "Dune", { lastPlayed: 0, added: 9 })]
            compare(idsOf(items), ["b", "c", "a", "d"], "last played, then by title")
            compare(idsOf(items, {}, ["d", "c"]), ["c", "d", "b", "a"], "what runs is first")
            compare(idsOf(items, { sort: "name" }, ["d"]), ["a", "b", "c", "d"], "upper and lower case are one")
            compare(idsOf(items, { sort: "added" }, ["c"]), ["a", "d", "b", "c"], "an unknown time is last")
        }

        function test_the_order_is_the_ui_languages() {
            const items = [item("d", "Dama"), item("ch", "Çay"), item("c", "Cep"), rom("r", "Zar", "x", "Çin")
                           , rom("s", "Zil", "y", "Cenova")]
            compare(idsOf(items, { sort: "name" }).slice(0, 3), ["ch", "c", "d"], "English: ç is a c")
            DeviceSettings.language = "tr"
            compare(idsOf(items, { sort: "name" }).slice(0, 3), ["c", "ch", "d"], "Turkish: ç comes after c")
            compare(LibraryQuery.known(LibraryQuery.facts(items)).system.map(s => s.name), ["PC", "Cenova", "Çin"])
        }

        function test_search_ignores_case_accents_and_the_dotted_i() {
            const items = [item("i", "İstanbul Yolu"), item("z", "Zürich Nights"), item("k", "Kapı")]
            compare(idsOf(items, { query: "istanbul" }), ["i"])
            compare(idsOf(items, { query: "zurich" }), ["z"])
            compare(idsOf(items, { query: "KAPI" }), ["k"])
        }

        function test_a_change_makes_a_new_choice() {
            const first = LibraryQuery.defaults()
            const steam = LibraryQuery.toggled(first, "source", "steam")
            compare([first.source, steam.source], [[], ["steam"]])
            compare(LibraryQuery.toggled(steam, "source", "steam").source, [])
            const all = Object.assign({}, steam, { system: ["pc"], query: "x", sort: "name", size: "small" })
            compare(LibraryQuery.cleared(all), { source: [], system: [], query: "", sort: "name", size: "small" })
            compare(LibraryQuery.cardSize({ size: "large" }), "medium", "a stored Large reads as Medium")
        }

        function modelText(model) {
            const out = []
            for (let i = 0; i < model.count; ++i)
                out.push(model.get(i).itemId)
            return out.join("")
        }
        // The grid's model follows any list: another order, ids that go, come, or both, and an id that stands twice.
        function test_the_model_follows_every_list() {
            const model = createTemporaryObject(idModelComponent, tc)
            for (const ids of ["abcdef", "fedcba", "bdfa", "xbadyf", "abcdefxy", "yaxbc", "aab", "ba", "", "cab"]) {
                model.sync(ids.split(""))
                compare(modelText(model), ids)
            }
        }

        // ---- the pages ----

        function find(name) { return findChild(tc.shell, name) }
        function part(name) { return findChild(bar(), name) }
        function page() { return find("page_" + tc.section) as LibraryPage }
        function bar() { return find(tc.section + "Bar") as FilterBar }
        function grid() { return find(tc.section + "Grid") as ArtGrid }
        function noMatch() { return find(tc.section + "NoMatch") as FilterEmpty }
        function clearButton() { return findChild(noMatch(), "filterEmptyClear") }
        function entry() { return find(tc.section + "SearchEntry") as TextEntry }
        function verbs() {
            return ["accept", "options", "back", "tabPrev_tabNext"].map(b => findChild(find("hintBar"), "hint_" + b))
                .filter(h => h).map(h => h.verb).join("|")
        }

        // `prepare`: what is done before the sign-in.
        function start(section, scenario, prepare) {
            tc.section = section
            Library.resetMockForTests(scenario)
            if (prepare)
                prepare()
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
            tryVerify(() => find("homePlay").activeFocus || find("homeDetails").activeFocus, 5000, "Home has the focus after sign-in")
            open(section)
            if (!prepare)
                tryVerify(() => grid().activeFocus && grid().count > 0, 5000, "the grid has focus")
        }
        // From Home.
        function open(section) {
            tc.section = section
            for (let i = 0; i < (section === "apps" ? 2 : 1); ++i)
                keyClick(Qt.Key_PageDown)
            tryCompare(tc.shell, "currentPage", section)
        }
        function goHome() {
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "")
        }
        function store(section, view) {
            compare(Library.mockStoreView("p2", section, Object.assign(LibraryQuery.defaults(), view)), "ok")
        }
        function stored(section) { return LibraryQuery.choice(Library.mockStoredViews("p2")[section]) }

        // From the grid's top row (or Clear filters) to the Search field, and its keyboard.
        function openSearch() {
            if (!bar().activeFocus)
                keyClick(Qt.Key_Up)
            tryVerify(() => bar().activeFocus)
            for (let i = 0; i < 12 && !part("filterSearch").activeFocus; ++i)
                keyClick(Qt.Key_Left)
            verify(part("filterSearch").activeFocus, "Search is the bar's first item")
            keyClick(Qt.Key_Return)
            tryVerify(() => entry() !== null && entry().activeFocus, 2000, "the keyboard is up")
        }
        // Types `words` and finishes with Start.
        function search(words) {
            openSearch()
            type(words)
            keyClick(Qt.Key_Menu)
            verify(!entry().shown)
        }
        function type(words) {
            for (let n = entry().text.length; n > 0; --n)
                keyClick(Qt.Key_Backspace)
            compare(entry().text, "")
            for (const c of words)
                keyClick(c)
            compare(entry().text, words)
        }

        function test_both_pages_data() {
            return [{ tag: "games", scenario: "manygames", word: "nine", hit: "flatpak:org.example.Game9" },
                    { tag: "apps", scenario: "apps", word: "clock", hit: "flatpak:org.example.Clock" }]
        }

        function test_search_filters_when_done_data() { return test_both_pages_data() }
        function test_search_filters_when_done(data) {
            start(data.tag, data.scenario)
            const all = grid().count
            search(data.word)
            compare(grid().ids, [data.hit])
            verify(part("filterSearch").activeFocus, "back on the field")
            compare(part("filterSearch").text, data.word)
            verify(part("filterSearch").filterOn)
            // Not while typing, and Cancel changes nothing.
            keyClick(Qt.Key_Return)
            tryVerify(() => entry().activeFocus)
            compare([entry().title, entry().text], ["Search", data.word])
            type("q")
            compare(grid().ids, [data.hit], "not while typing")
            keyClick(Qt.Key_Backspace)
            keyClick(Qt.Key_Escape)
            verify(!entry().shown && part("filterSearch").activeFocus)
            compare(grid().ids, [data.hit])
            compare(page().choice.query, data.word)
            // Done with no words is no filter.
            search("")
            compare(grid().count, all)
            compare(part("filterSearch").text, "Search")
            verify(part("filterSearch").activeFocus)
        }

        // The keyboard takes no more words than can be stored.
        function test_the_words_that_can_be_typed_can_be_stored() {
            const longest = "a".repeat(LibraryQuery.longestQuery)
            start("games", "", () => store("games", { query: longest }))
            tryVerify(() => clearButton().activeFocus)
            openSearch()
            keyClick("b")
            compare(entry().text, longest)
            keyClick(Qt.Key_Backspace)
            keyClick("b")
            keyClick(Qt.Key_Menu)
            tryVerify(() => stored("games").query === longest.slice(1) + "b", 1000, "stored")
        }

        function test_nothing_matches_has_a_way_out_data() { return test_both_pages_data() }
        function test_nothing_matches_has_a_way_out(data) {
            start(data.tag, data.scenario)
            const all = grid().count
            search("qqq")
            compare(grid().count, 0)
            verify(noMatch().visible)
            compare(findChild(noMatch(), "filterEmptyText").color, Theme.text, "it lies on the page's picture")
            verify(clearButton().activeFocus, "the focus is on Clear filters")
            tryVerify(() => verbs() === "Clear filters|Back|Sections")
            verify(bar().visible && part("filterSearch").text === "qqq", "the bar says why")
            keyClick(Qt.Key_Up)
            tryVerify(() => part("filterSearch").activeFocus, 2000, "Up: the bar's last item")
            keyClick(Qt.Key_Down)
            verify(clearButton().activeFocus, "Down enters it again")
            // Something over the page (the Hub), then the page again.
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemPanel").open && !page().activeFocus)
            keyClick(Qt.Key_Escape)
            tryVerify(() => clearButton().activeFocus, 2000)
            launchSpy.clear()
            keyClick(Qt.Key_Return)
            verify(grid().activeFocus, "on the first card")
            compare([grid().count, grid().currentIndex, page().choice.query], [all, 0, ""])
            verify(!noMatch().visible)
            wait(50)
            compare(launchSpy.count, 0, "the same press opens nothing")
            search("qqq")
            verify(clearButton().activeFocus)
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "")
        }

        // The result was empty before the page had the focus: the page opens on Clear filters.
        function test_a_page_that_opens_with_no_match_starts_on_clear_filters() {
            start("games", "", () => store("games", { query: "qqq" }))
            tryVerify(() => clearButton().activeFocus)
        }

        // ---- remembered per profile and page (RUY-1914; what is sent and what wins: tst_library_views.qml) ----

        function test_each_page_opens_as_the_player_left_it() {
            start("games", "manygames")
            search("een")
            page().choose(LibraryQuery.changed(page().choice, "size", "small"))
            const ids = grid().ids
            verify(ids.length > 1)
            goHome()
            open("apps")
            compare(page().choice, LibraryQuery.defaults(), "Apps has its own")
            page().choose(LibraryQuery.changed(page().choice, "sort", "name"))
            goHome()
            open("games")
            compare([grid().ids, grid().columns, part("filterSearch").text], [ids, 7, "een"])
            tryVerify(() => grid().activeFocus && grid().currentIndex === 0)
            tryVerify(() => stored("games").query === "een" && stored("games").size === "small" && stored("apps").sort === "name")
            page().clearFilters()
            tryVerify(() => stored("games").query === "" && stored("games").size === "small", 2000, "the words go, the size stays")
        }

        // The profile's view is read late: until then the page shows no card, then the player's own from the first one on.
        function test_no_default_view_before_the_players() {
            start("games", "manygames", () => {
                store("games", { sort: "name", size: "small", query: "een" })
                Library.mockHoldViews(true)
            })
            tryVerify(() => find("gamesLoading").visible && find("gamesLoading").activeFocus)
            compare([bar().visible, grid().visible, grid().count, noMatch().visible], [false, false, 0, false])
            shownSpy.target = page()
            shownSpy.clear()
            Library.mockViewsDelayed("p2", 0)
            tryVerify(() => grid().activeFocus && grid().count > 1)
            compare([shownSpy.count, grid().currentIndex, page().choice.sort, grid().columns], [1, 0, "name", 7])
            verify(bar().visible && !find("gamesLoading").visible)
        }

        // Another player under an open page, with the keyboard up: nothing of the one before stays, nor becomes theirs.
        function test_a_profile_change_under_the_page() {
            start("games", "manygames")
            compare(Library.mockStoreView("p1", "games", { sort: "name" }), "ok")
            search("nine")
            keyClick(Qt.Key_Return)
            tryVerify(() => entry().activeFocus)
            shownSpy.target = page()
            shownSpy.clear()
            Library.profile = "p1"
            verify(!entry().shown)
            compare([page().choice, grid().count, bar().visible], [LibraryQuery.defaults(), 0, false], "at once")
            tryVerify(() => grid().activeFocus && grid().count > 1)
            compare(page().choice.sort, "name")
            compare(shownSpy.count, 2, "none, then p1's")
            keyClick(Qt.Key_Menu)
            compare(LibraryQuery.choice(Library.mockStoredViews("p1").games).query, "")
            compare(stored("games").query, "nine")
        }

        // The drive with the chosen system goes and comes back: the filter does nothing meanwhile, and is there again.
        function test_a_system_that_goes_and_comes_back_keeps_its_filter() {
            start("games", "roms")
            const psx = Library.games.find(g => g.romSystem === "psx").id + ""
            page().choose(LibraryQuery.toggled(page().choice, "system", "psx"))
            compare(grid().ids, [psx])
            Library.mockRemoveItem(psx)
            tryVerify(() => grid().count === Library.games.length && grid().count > 1)
            tryVerify(() => !part("filterChip_system_psx"), 1000, "no chip")
            goHome()
            open("games")
            Library.mockAddRom(psx, "Ashen Odyssey", "psx", "aa")
            tryVerify(() => grid().ids.length === 1 && grid().ids[0] === psx)
            tryVerify(() => part("filterChip_system_psx"))
        }

        // Toggles in the sheet, faster than the service: it ends with the last state.
        function test_fast_toggles_end_with_the_last() {
            start("games", "roms")
            Library.mockViewSetDelayMs(40)
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("filterSheetRow_source_rom").activeFocus)
            for (let i = 0; i < 7; ++i)
                keyClick(Qt.Key_Return)
            compare(page().choice.source, ["rom"])
            tryVerify(() => Library.mockPendingReplies() === 0)
            compare(stored("games").source, ["rom"])
            verify(Library.mockViewSetCalls() <= 7)
        }

        // The one match goes by itself (an uninstall elsewhere), and a match comes.
        function test_the_library_empties_and_fills_the_result() {
            start("games", "manygames")
            search("nine")
            keyClick(Qt.Key_Down)
            verify(grid().activeFocus)
            Library.mockRemoveItem("flatpak:org.example.Game9")
            tryVerify(() => clearButton().activeFocus, 2000, "no card has the focus")
            Library.mockAddRom("rom:99999999999999999999999999999999", "Nine Lives", "psx", "aa")
            tryVerify(() => grid().activeFocus && grid().count === 1, 2000)
        }

        // The last item goes while the keyboard is up, with no bar left to go back to: the page's own button has the focus.
        function test_the_library_empties_under_the_keyboard_data() {
            const rows = []
            for (const at of test_both_pages_data())
                for (const how of ["done", "cancel"])
                    rows.push({ tag: at.tag + ", " + how, section: at.tag, how: how })
            return rows
        }
        function test_the_library_empties_under_the_keyboard(data) {
            start(data.section, data.section === "apps" ? "apps" : "")
            search("")
            keyClick(Qt.Key_Return)
            tryVerify(() => entry().activeFocus)
            if (data.how === "done")
                type("nine")
            for (const i of Library.items.slice())
                Library.mockRemoveItem(i.id)
            tryVerify(() => page().noItems && !bar().visible)
            verify(entry().activeFocus, "the keyboard keeps the focus")
            keyClick(data.how === "done" ? Qt.Key_Menu : Qt.Key_Escape)
            verify(!entry().shown)
            const button = find(data.section + "OpenStore")
            tryVerify(() => button.activeFocus, 2000)
            compare(page().choice.query, data.how === "done" ? "nine" : "")
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemPanel").open, 2000, "the Hub key")
            keyClick(Qt.Key_Escape)
            tryVerify(() => button.activeFocus, 2000)
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "store")
        }

        // A held Up from the grid stops at the bar, a held Down from the nav too; the next press goes on.
        function test_a_held_key_stops_at_the_bar() {
            start("games", "manygames")
            const hold = key => keySender.hold(host.Window.window, key, 6)
            hold(Qt.Key_Up)
            tryVerify(() => bar().activeFocus)
            wait(50)
            verify(bar().activeFocus, "a held Up stops here")
            keyClick(Qt.Key_Up)
            tryVerify(() => find("sectionNav").activeFocus)
            hold(Qt.Key_Down)
            tryVerify(() => bar().activeFocus)
            wait(50)
            verify(bar().activeFocus, "a held Down stops here")
            keyClick(Qt.Key_Down)
            verify(grid().activeFocus)
        }

        // Groups are AND: a chip that goes can empty the result, a sheet too; the sheet keeps the focus until Back.
        function test_the_sheet_and_a_chip_can_empty_the_result() {
            start("games", "roms")
            keyClick(Qt.Key_Up)
            const filter = part("filterButton_0")
            tryVerify(() => filter.activeFocus)
            keyClick(Qt.Key_Return)
            const row = name => find("filterSheetRow_" + name)
            tryVerify(() => row("source_rom").activeFocus)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)                       // Steam
            row("system_psx").forceActiveFocus()
            keyClick(Qt.Key_Return)
            compare(grid().count, 0)
            verify(row("system_psx").activeFocus, "the sheet keeps the focus")
            keyClick(Qt.Key_Escape)
            verify(filter.activeFocus, "Back returns to the button")
            keyClick(Qt.Key_Down)
            verify(clearButton().activeFocus)
            page().choose(Object.assign(LibraryQuery.defaults(), { source: ["rom", "steam"], system: ["psx"] }))
            compare(grid().count, 1)
            bar().forceActiveFocus()
            tryVerify(() => bar().activeFocus)
            part("filterChip_source_rom").forceActiveFocus()
            keyClick(Qt.Key_Return)
            compare(grid().count, 0)
            verify(clearButton().activeFocus, "the chip emptied it")
        }

        function test_card_size_and_sort_in_the_sheet() {
            size(1920, 1080)
            start("games", "manygames")
            compare([grid().columns, grid().itemWidth], [6, 264])
            // 1 px of room: the height of the title's line rounds to one more on Linux.
            fuzzyCompare(grid().mapToItem(tc.shell, 0, 0).y + grid().currentItem.y - grid().contentY, 393, 1, "the first row's place")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Up)
            tryVerify(() => part("filterButton_0").activeFocus)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            const row = name => find("filterSheetRow_" + name)
            tryVerify(() => row("sort_played").activeFocus)
            for (let i = 0; i < 3; ++i)
                keyClick(Qt.Key_Down)
            verify(row("size").activeFocus)
            keyClick(Qt.Key_Left)
            compare([grid().columns, grid().itemWidth, page().choice.size], [7, 224, "small"])
            compare(row("size").options.map(o => o.label), ["Small", "Medium"], "no Large")
            compare(grid().currentIndex, 1, "another size is the same list: the cursor stays")
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Return)
            compare(page().choice.sort, "added")
            const added = grid().ids.map(id => Library.item(id).added)
            verify(added.every((a, i) => i === 0 || added[i - 1] >= a))
            compare(grid().currentIndex, 0, "another order starts at its first card")
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Right)
            compare(grid().currentIndex, 2)
            keyClick(Qt.Key_Up)
            tryVerify(() => part("filterButton_1").activeFocus)
            keyClick(Qt.Key_Return)
            tryVerify(() => row("sort_name").activeFocus, 2000, "the sheet opens on the sort that is on")
            keyClick(Qt.Key_Return)
            compare([page().choice.sort, grid().currentIndex], ["name", 2], "it is on already: the cursor stays")
            const titles = grid().ids.map(id => Library.item(id).title)
            compare(titles, titles.slice().sort())
            keyClick(Qt.Key_Escape)
            verify(part("filterButton_1").activeFocus)
        }

        // Up from the grid returns to the item of the bar it was entered from (04 §5.8).
        function test_up_returns_to_the_bar_item_it_left() {
            start("games", "")
            keyClick(Qt.Key_Up)
            tryVerify(() => part("filterButton_0").activeFocus, 2000, "Filter the first time")
            keyClick(Qt.Key_Left)
            verify(part("filterSearch").activeFocus)
            keyClick(Qt.Key_Down)
            verify(grid().activeFocus)
            keyClick(Qt.Key_Up)
            tryVerify(() => part("filterSearch").activeFocus)
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "", 2000, "Back on the bar goes Home")
        }

        function test_a_group_of_one_value_is_not_offered() {
            start("games", "steamonly")
            verify(!part("filterButton_0").visible, "one source, one system: no Filter")
            keyClick(Qt.Key_Up)
            tryVerify(() => part("filterButton_1").activeFocus)
        }

        function test_a_running_game_is_first_on_games_too() {
            start("games", "manygames")
            Session.launch("org.example.Game16", "p2")
            tryVerify(() => grid().ids[0] === "flatpak:org.example.Game16", 2000)
        }

        property var times: []
        function timed(name, change) {
            const from = Date.now()
            change()
            tc.times.push(name + " " + (Date.now() - from) + " ms")
        }
        // 2,000 games: a change is one new list, however many cards there are, and the grid follows it.
        function test_a_large_library() {
            start("games", "collection")
            tryVerify(() => grid().count === 2000, 5000)
            shownSpy.target = page()
            shownSpy.clear()
            tc.times = []
            timed("facts", () => LibraryQuery.facts(Library.games))
            timed("ids", () => LibraryQuery.ids(page().facts, page().known, page().choice, []))
            timed("name", () => page().choose(LibraryQuery.changed(page().choice, "sort", "name")))
            compare(shownSpy.count, 1)
            compare(grid().ids.length, 2000)
            compare(grid().currentItem.itemId, grid().ids[0])
            timed("system", () => page().choose(LibraryQuery.toggled(page().choice, "system", "sys0")))
            compare(shownSpy.count, 2)
            timed("search", () => page().choose(LibraryQuery.changed(page().choice, "query", "cay")))
            compare(grid().count, 1)
            timed("clear", () => page().choose(LibraryQuery.cleared(page().choice)))
            compare(grid().count, 2000)
            compare(shownSpy.count, 4)
            console.log("a library of 2,000 games: " + tc.times.join(", "))
        }

        // ---- the room: every UI size, resolution and edge ----

        function rectOf(item) {
            const p = item.mapToItem(tc.shell, 0, 0)
            return { left: p.x, top: p.y, right: p.x + item.width, bottom: p.y + item.height }
        }
        // The bar's items stand a gap apart, from the left safe edge to the right one (laid out at the next frame).
        function barFits() {
            const stops = bar().stops().map(s => rectOf(s))
            return Math.abs(stops[0].left - host.width * DeviceSettings.overscan) < 1
                && Math.abs(stops[stops.length - 1].right - host.width * (1 - DeviceSettings.overscan)) < 1
                && stops.every((s, i) => i === 0 || s.left >= stops[i - 1].right + bar().gap - 1)
        }
        function checkBar(what) {
            tryVerify(() => barFits(), 1000, what + ": the bar fits")
        }
        // The message and the button, with the focus on them: under the bar, or in its and the title's place while those are gone.
        function emptyFits() {
            const message = rectOf(findChild(noMatch(), "filterEmptyText"))
            return message.top >= rectOf(bar().opacity === 0 ? find("sectionNav") : bar()).bottom - 0.5
                && rectOf(clearButton()).bottom <= rectOf(find("hintBar")).top
        }
        function checkSheet(which, what) {
            const opener = part("filterButton_" + which)
            opener.forceActiveFocus()
            keyClick(Qt.Key_Return)
            const sheet = find("filterSheet") as FilterSheet
            tryCompare(sheet, "slide", 0)
            const panel = rectOf(findChild(sheet, "filterSheetPanel"))
            verify(panel.top >= host.height * DeviceSettings.overscan - 0.5 && panel.bottom <= rectOf(find("hintBar")).top, what + ": the sheet is on the screen")
            fuzzyCompare(panel.right, host.width * (1 - DeviceSettings.overscan), 1, what)
            verify(panel.left >= host.width * DeviceSettings.overscan, what)
            for (const r of sheet.pane.settingRows()) {
                tryVerify(() => r.activeFocus, 2000, what)
                tryVerify(() => rectOf(r).top >= panel.top && rectOf(r).bottom <= panel.bottom, 2000, what + ": the focused row is whole")
                keyClick(Qt.Key_Down)
            }
            keyClick(Qt.Key_Escape)
            verify(opener.activeFocus)
        }

        function test_everything_fits_data() {
            return [100, 125, 150, 200].map(s => ({ tag: s + " %", scale: s }))
        }
        function test_everything_fits(data) {
            start("games", "roms")
            Display.setUiScale(data.scale)
            tryCompare(Theme, "uiScale", data.scale / 100)
            // The fullest bar: every value on, and long words.
            const full = Object.assign(LibraryQuery.defaults(),
                { source: ["rom", "steam", "flatpak"], system: ["pc", "psx", "snes"], query: "a very long search for nothing at all" })
            for (const h of [1080, 720]) {
                for (const edge of [0, 0.05, 0.1]) {
                    for (const lang of ["en", "tr"]) {
                        const at = h + "p, edge " + edge + ", " + lang
                        size(h * 16 / 9, h)
                        DeviceSettings.overscan = edge
                        DeviceSettings.language = lang
                        page().choose(full)
                        verify(clearButton().activeFocus, at)
                        tryVerify(() => bar().stops().length > 3)
                        checkBar(at + ", everything on")
                        tryVerify(() => emptyFits(), 1000, at + ": the message and the button fit")
                        keyClick(Qt.Key_Up)
                        tryVerify(() => bar().activeFocus)
                        tryCompare(bar(), "opacity", 1)
                        checkSheet(0, at + ", Filter")
                        checkSheet(1, at + ", Sort & view")
                        page().choose(LibraryQuery.defaults())
                        tryVerify(() => bar().stops().length === 3)
                        checkBar(at + ", nothing on")
                    }
                }
            }
        }

        // ---- screenshots (dev.ps1 shots) ----

        function test_zz_screenshots_filters_data() {
            const rows = []
            for (const [name, h, scale] of [["1080", 1080, 100], ["720", 720, 100], ["1080-200", 1080, 200]])
                for (const lang of ["en", "tr"])
                    rows.push({ tag: name + "-" + lang, h: h, scale: scale, lang: lang })
            rows.push({ tag: "1080-150-tr", h: 1080, scale: 150, lang: "tr" })
            return rows
        }
        function test_zz_screenshots_filters(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            size(data.h * 16 / 9, data.h)
            Display.setUiScale(data.scale)
            DeviceSettings.language = data.lang
            const save = name => {
                wait(1200)
                grabImage(tc.shell).save(shotsDir + "/library-" + name + "-" + data.tag + ".png")
            }
            start("games", "collection")
            tryVerify(() => grid().count === 2000, 5000)
            save("games")
            keyClick(Qt.Key_Up)
            tryVerify(() => part("filterButton_0").activeFocus)
            save("bar")
            keyClick(Qt.Key_Return)
            save("filter-sheet")
            page().choose(Object.assign(LibraryQuery.defaults(), { system: ["sys5", "sys21"], source: ["rom"] }))
            for (let i = 0; i < 8; ++i)
                keyClick(Qt.Key_Down)
            save("filter-sheet-scrolled")
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Left)
            save("chips")
            part("filterButton_1").forceActiveFocus()
            keyClick(Qt.Key_Return)
            save("sort-sheet")
            keyClick(Qt.Key_Escape)
            page().choose(LibraryQuery.defaults())
            search("istanbul")
            save("search")
            search("qqq")
            save("no-match")
        }
        function test_zz_screenshots_apps_no_match_data() { return [{ tag: "en", lang: "en" }, { tag: "tr", lang: "tr" }] }
        function test_zz_screenshots_apps_no_match(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            size(1920, 1080)
            DeviceSettings.language = data.lang
            start("apps", "apps")
            wait(1200)
            grabImage(tc.shell).save(shotsDir + "/library-apps-" + data.tag + ".png")
            search("qqq")
            wait(1200)
            grabImage(tc.shell).save(shotsDir + "/library-apps-no-match-" + data.tag + ".png")
        }
    }
}
