import QtQuick
import QtTest
import RuyaShell

// RUY-1914: how a profile left the pages of the library (filters, search words, sort, card size) in the Library facade, on the
// mock by Library1's rules: whose view shows, what wins over what, and what is sent. The pages: tst_library_filters.qml.
Item {
    width: 320
    height: 240

    TestCase {
        id: tc
        name: "LibraryViews"
        when: windowShown

        SignalSpy { id: changed; target: Library; signalName: "viewsChanged" }
        // The words of Games at every viewsChanged, in order.
        property var wordsSeen: []
        Connections {
            target: Library
            function onViewsChanged() { tc.wordsSeen = tc.wordsSeen.concat([tc.words("games")]) }
        }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            Library.resetMockForTests("")
            signIn("p1")
            wordsSeen = []
        }
        function cleanup() {
            Library.profile = ""
            settled()
        }

        function signIn(profile) {
            Library.profile = profile
            tryCompare(Library, "viewsLoaded", true)
            settled()
        }
        // Every reply on its way has landed.
        function settled() {
            tryVerify(() => Library.mockPendingReplies() === 0, 3000, "no reply is due")
        }
        function view(more) { return Object.assign(LibraryQuery.defaults(), more) }
        function words(page) { return LibraryQuery.choice(Library.views[page]).query }
        function storedWords(profile, page) { return LibraryQuery.choice(Library.mockStoredViews(profile)[page]).query }

        function test_the_mock_holds_to_the_shared_cases_data() {
            const xhr = new XMLHttpRequest()
            xhr.open("GET", Qt.resolvedUrl("../../api/cases/library-views.json"), false)
            xhr.send()
            return JSON.parse(xhr.responseText).cases.map(c => ({ tag: c.name, steps: c.steps }))
        }
        // The cases ruya-library runs too (tests/views.rs): the mock's rules are the service's.
        function test_the_mock_holds_to_the_shared_cases(data) {
            verify(data.steps.length > 0)
            for (let n = 0; n < data.steps.length; ++n) {
                const step = data.steps[n]
                const at = "step " + (n + 1) + ": " + JSON.stringify(step)
                if (step.views !== undefined) {
                    compare(Library.views, step.views, at)
                    continue
                }
                changed.clear()
                const set = Object.assign({}, step.set)
                if (step.times !== undefined)
                    set.query = set.query.repeat(step.times)
                if (step.systems !== undefined)
                    set.system = Array.from({ length: step.systems }, (_, i) => "s" + i)
                compare(Library.mockStoreView("p1", step.page, set), step.status, at)
                settled()
                compare(changed.count, step.changed ? 1 : 0, "ViewsChanged, " + at)
            }
        }

        // What goes over the bus: the lists as `as`, whatever QML made them of (`libraryViewCheck`, tst_main.cpp).
        function test_the_record_has_the_contracts_types() {
            compare(libraryViewCheck, "")
        }

        // The longest words the keyboard takes are the longest the service stores.
        function test_the_longest_words_are_the_contracts() {
            compare(Library.mockStoreView("p1", "games", view({ query: "x".repeat(LibraryQuery.longestQuery) })), "ok")
            compare(Library.mockStoreView("p1", "games", view({ query: "x".repeat(LibraryQuery.longestQuery + 1) })), "invalid")
        }

        function test_each_profile_and_page_has_its_own() {
            Library.setView("games", view({ query: "racer", source: ["rom"] }))
            compare(words("games"), "racer", "at once")
            Library.setView("apps", view({ size: "small" }))
            settled()
            compare(storedWords("p1", "games"), "racer")
            signIn("p2")
            compare(Library.views, {})
            Library.setView("games", view({ query: "mine" }))
            settled()
            signIn("p1")
            compare(Library.views, { games: view({ query: "racer", source: ["rom"] }), apps: view({ size: "small" }) })
            compare([storedWords("p1", "games"), storedWords("p2", "games")], ["racer", "mine"])
        }

        function test_nobody_has_the_defaults_and_stores_nothing() {
            Library.setView("games", view({ query: "racer" }))
            settled()
            Library.profile = ""
            compare([Library.viewsLoaded, Library.views], [true, {}])
            Library.setView("games", view({ query: "x" }))
            compare(Library.views, {})
            settled()
            compare(Library.mockViewSetCalls(), 1)
        }

        function test_a_late_answer_of_the_previous_profile_is_dropped_data() {
            return [{ tag: "before the new profile's", next: "p2", ms: 0 }, { tag: "after it", next: "p2", ms: 150 },
                    { tag: "nobody is signed in", next: "", ms: 0 }]
        }
        // At a profile change the views of the previous one go at once, and its late reply never lands.
        function test_a_late_answer_of_the_previous_profile_is_dropped(data) {
            Library.setView("games", view({ query: "racer" }))
            settled()
            Library.mockViewsDelayed("p1", data.ms)
            wordsSeen = []
            Library.profile = data.next
            compare([Library.viewsLoaded, Library.views], [data.next === "", {}], "nothing of p1 is left")
            tryCompare(Library, "viewsLoaded", true)
            settled()
            compare(wordsSeen.join(""), "", "p1's words were never p2's")
        }

        // An answer from before the player's change arrives after that change was stored, and the newer one is still out.
        function test_an_answer_from_before_the_change_does_not_count() {
            Library.mockViewsDelayed("p1", 150)
            Library.mockHoldViews(true)
            Library.setView("games", view({ query: "racer" }))
            tryVerify(() => storedWords("p1", "games") === "racer")
            settled()
            compare(wordsSeen, ["racer"])
        }

        // The page is changed before the profile's views are here: the change wins, the other page's view comes.
        function test_a_change_before_the_answer_wins() {
            Library.mockStoreView("p2", "games", view({ query: "old", size: "small" }))
            Library.mockStoreView("p2", "apps", view({ query: "clock" }))
            Library.mockHoldViews(true)
            Library.mockViewSetDelayMs(100)
            Library.profile = "p2"
            Library.setView("games", view({ query: "new" }))
            verify(!Library.viewsLoaded)
            Library.mockViewsDelayed("p2", 0)
            tryCompare(Library, "viewsLoaded", true)
            compare(storedWords("p2", "games"), "old", "the change is still on its way")
            compare(Library.views, { games: view({ query: "new" }), apps: view({ query: "clock" }) })
            settled()
            compare(storedWords("p2", "games"), "new")
            compare(words("games"), "new")
        }

        // One call is on its way per page, and the last state follows it.
        function test_a_fast_row_of_changes_ends_with_the_last() {
            Library.mockViewSetDelayMs(60)
            for (let i = 0; i < 10; ++i)
                Library.setView("games", view({ query: "n" + i }))
            Library.setView("apps", view({ query: "clock" }))
            compare(Library.mockViewSetCalls(), 2, "one of each page")
            settled()
            compare(Library.mockViewSetCalls(), 3)
            compare([storedWords("p1", "games"), words("games"), storedWords("p1", "apps")], ["n9", "n9", "clock"])
            verify(!wordsSeen.slice(10).some(w => w !== "n9"), "no step back: " + wordsSeen)
            // Back to what is on its way: that is enough.
            Library.setView("games", view({ query: "a" }))
            Library.setView("games", view({ query: "b" }))
            Library.setView("games", view({ query: "a" }))
            settled()
            compare([Library.mockViewSetCalls(), storedWords("p1", "games")], [4, "a"])
        }

        // The player changes the page and is gone at once: the last state is stored, for that profile.
        function test_the_last_change_is_stored_after_a_profile_change() {
            Library.mockViewSetDelayMs(60)
            Library.setView("games", view({ query: "a" }))
            Library.setView("games", view({ query: "b" }))
            Library.profile = "p2"
            // And back, before it is stored.
            Library.profile = "p1"
            tryCompare(Library, "viewsLoaded", true)
            compare(words("games"), "b", "what is on its way counts")
            Library.profile = "p2"
            settled()
            compare([storedWords("p1", "games"), Library.mockStoredViews("p2"), Library.views], ["b", {}, {}])
        }

        function test_a_view_that_is_not_stored_stays_until_the_profile_changes() {
            Library.setView("games", view({ query: "stored" }))
            settled()
            Library.mockFailViewCalls(["SetView"])
            ignoreWarning("ruya-shell: the view of games was not stored: failed")
            Library.setView("games", view({ query: "mine" }))
            settled()
            Library.mockStoreView("p1", "apps", view({ query: "clock" }))
            settled()
            compare([words("games"), words("apps")], ["mine", "clock"], "a new read keeps it")
            signIn("p2")
            signIn("p1")
            compare(words("games"), "stored")
        }

        // A first read that fails is the default view; the service that comes back (ItemsChanged) is asked again.
        function test_a_failed_read_is_the_default_and_is_asked_again() {
            Library.mockStoreView("p2", "games", view({ query: "racer" }))
            Library.mockFailViewCalls(["GetViews"])
            signIn("p2")
            compare(Library.views, {})
            Library.mockFailViewCalls([])
            Library.mockRemoveItem("steam:730")
            settled()
            compare(words("games"), "racer")
            // One that fails later changes nothing.
            Library.mockFailViewCalls(["GetViews"])
            Library.mockViewsDelayed("p2", 0)
            settled()
            compare(words("games"), "racer")
        }
    }
}
