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
        function entry() { return find(tc.section + "SearchEntry") as TextEntry }
        function verbs() {
            return ["accept", "options", "back", "tabPrev_tabNext"].map(b => findChild(find("hintBar"), "hint_" + b))
                .filter(h => h).map(h => h.verb).join("|")
        }

        function start(section, scenario) {
            tc.section = section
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
            tryVerify(() => find("homePlay").activeFocus || find("homeDetails").activeFocus, 5000, "Home has the focus after sign-in")
            for (let i = 0; i < (section === "apps" ? 2 : 1); ++i)
                keyClick(Qt.Key_PageDown)
            tryCompare(tc.shell, "currentPage", section)
            tryVerify(() => grid().activeFocus && grid().count > 0, 5000, "the grid has focus")
        }

        // From the grid's top row to the Search field, types `words` and finishes with Start.
        function search(words) {
            if (!bar().activeFocus)
                keyClick(Qt.Key_Up)
            tryVerify(() => bar().activeFocus)
            for (let i = 0; i < 12 && !part("filterSearch").activeFocus; ++i)
                keyClick(Qt.Key_Left)
            verify(part("filterSearch").activeFocus, "Search is the bar's first item")
            keyClick(Qt.Key_Return)
            tryVerify(() => entry() !== null && entry().activeFocus, 2000, "the keyboard is up")
            type(words)
            keyClick(Qt.Key_Menu)
            verify(!entry().shown)
        }
        function type(words) {
            while (entry().text !== "")
                keyClick(Qt.Key_Backspace)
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

        function test_card_size_and_sort_in_the_sheet() {
            size(1920, 1080)
            start("games", "manygames")
            compare([grid().columns, grid().itemWidth], [6, 264])
            fuzzyCompare(grid().mapToItem(tc.shell, 0, 0).y + grid().currentItem.y - grid().contentY, 393, 0.5, "the first row's place")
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
    }
}
