import QtQuick
import QtTest
import RuyaShell

// ADR-045, ADR-065: the list is asked for the signed-in profile (Library.profile), and an answer for another one is dropped,
// so no profile sees another's Steam games or links during a switch. `itemsLoaded` says that the list is whole: not while
// Library1 answers "reading". The mock: its three profiles (p1, p2, p3) have the Steam games, a later profile (p4) none. The
// mock lists them for nobody ("") too, for pages built without a Shell; the service's own view of nobody (the console's items
// only) is tested in Rust (view.rs).
Item {
    width: 320
    height: 240

    TestCase {
        id: tc
        name: "LibraryProfile"
        when: windowShown

        SignalSpy { id: listed; target: Library; signalName: "itemsChanged" }

        function steamIn(list) {
            return list.filter(i => i.source === "steam").map(i => i.id)
        }

        function signIn(profile) {
            Library.profile = profile
            tryCompare(Library, "itemsLoaded", true)
            tryVerify(() => Library.mockPendingReplies() === 0)
        }

        function init() {
            Library.resetMockForTests("")
            signIn("p1")
            compare(Library.items.length, 10)
        }

        function cleanup() {
            Library.profile = ""
            Library.resetMockForTests("")
        }

        function test_a_switch_hides_the_steam_items_at_once_and_reloads_the_list() {
            compare(steamIn(Library.items).length, 5, "Player One's Steam games")
            verify(steamIn(Library.games).length > 0)
            verify(steamIn(Library.recent).length > 0)
            listed.clear()
            Library.profile = "p4"
            compare(steamIn(Library.items), [], "no Steam item of p1 while p4 is in front")
            compare(steamIn(Library.games), [])
            compare(steamIn(Library.recent), [])
            compare(Library.item("steam:730"), {}, "not by id either")
            compare(listed.count, 1, "the hiding is announced")
            compare(Library.items.length, 5, "the Flatpak items stay")
            compare(Library.itemsLoaded, false)
            tryCompare(Library, "itemsLoaded", true)
            compare(listed.count, 2, "one list for p4")
            compare(steamIn(Library.items), [], "p4 has no Steam games")
            compare(Library.items.length, 5)
            verify(Library.item("flatpak:org.example.Racer").id, "the Flatpak games are there")
        }

        function test_between_two_profiles_with_steam_games_the_list_comes_back() {
            Library.profile = "p2"
            compare(steamIn(Library.items), [], "Player One's games are hidden from Ada at once")
            tryCompare(Library, "itemsLoaded", true)
            compare(Library.items.length, 10)
            compare(Library.item("steam:730").title, "Counter Strike", "Ada's own Steam games")
        }

        function test_the_links_of_the_profile_before_leave_with_it() {
            const [a, b] = ["flatpak:org.example.Racer", "flatpak:org.example.Player"]
            Library.linkInstallations(a, b)
            tryVerify(() => Library.items.length === 9)
            tryVerify(() => Library.mockPendingReplies() === 0)
            Library.profile = "p4"
            verify(!Library.items.some(i => i.installations.length > 1), "p1's game of two")
            tryCompare(Library, "itemsLoaded", true)
            compare(Library.items.length, 5)
            compare(Library.item(a).installations.length, 1)
            verify(Library.item(b).id)
        }

        // One game for every profile (an identical key), but played as each profile prefers.
        function test_the_preferred_installation_of_the_profile_before_leaves_with_it_data() {
            return [{ tag: "the new list comes", fails: false }, { tag: "it fails", fails: true }]
        }
        function test_the_preferred_installation_of_the_profile_before_leaves_with_it(data) {
            const game = "flatpak:org.example.Racer"   // the lower id, Player, is the standard installation
            Library.resetMockForTests("samekey")
            tryVerify(() => Library.mockPendingReplies() === 0 && Library.item(game).confidence === "id")
            const standard = Library.item(game).launch
            Library.setPreferredInstallation(game, game)
            tryVerify(() => Library.item(game).launch !== standard)
            tryVerify(() => Library.mockPendingReplies() === 0)
            Library.mockFailList(data.fails)
            Library.profile = "p4"
            compare(Library.item(game), {}, "not as p1 plays it")
            tryCompare(Library, "itemsLoaded", true)
            compare(Library.item(game).launch, data.fails ? undefined : standard)
        }

        function test_reading_shows_what_is_known_and_is_not_loaded() {
            Library.mockHoldFirstRead("p2", true)
            Library.profile = "p2"
            compare(Library.itemsLoaded, false)
            tryVerify(() => Library.mockPendingReplies() === 0)
            compare([Library.items.length, Library.itemsLoaded], [5, false])
            listed.clear()
            Library.mockHoldFirstRead("p2", false)
            tryCompare(Library, "itemsLoaded", true)
            compare(Library.items.length, 10)
            tryVerify(() => Library.mockPendingReplies() === 0)
            compare(listed.count, 1, "one read for one change: no loop")
        }

        function test_a_first_read_that_fails_is_over() {
            Library.mockHoldFirstRead("p2", true)
            Library.profile = "p2"
            tryVerify(() => Library.mockPendingReplies() === 0)
            compare(Library.itemsLoaded, false)
            Library.mockFailFirstRead("p2")
            tryCompare(Library, "itemsLoaded", true)
            compare(Library.items.length, 5, "what is known")
        }

        // The service restarted: its first reads begin again, and what it knows so far is not the whole library.
        function test_reading_again_is_not_loaded() {
            Library.mockHoldFirstRead("p1", true)
            let whole = 0
            const count = () => { if (Library.itemsLoaded) ++whole }
            Library.itemsChanged.connect(count)
            Library.mockListDelayed(0)
            tryCompare(Library, "itemsLoaded", false)
            tryVerify(() => Library.items.length === 5)
            Library.itemsChanged.disconnect(count)
            compare(whole, 0, "what is known so far never counts as the whole library")
            Library.mockHoldFirstRead("p1", false)
            tryCompare(Library, "itemsLoaded", true)
            compare(Library.items.length, 10)
        }

        function test_nobodys_list_is_loaded_too() {
            Library.profile = ""
            compare(Library.itemsLoaded, false)
            tryCompare(Library, "itemsLoaded", true)
        }

        function test_an_id_that_is_no_profile_has_no_items_and_ends_the_wait() {
            Library.profile = "../x"
            tryCompare(Library, "itemsLoaded", true)
            compare(Library.items, [])
        }

        function test_a_list_that_fails_counts_as_read_and_is_asked_again_for_the_next_profile() {
            Library.mockFailList(true)
            signIn("p2")
            compare(Library.items.length, 5, "what every profile has")
            Library.profile = "p3"
            compare(Library.itemsLoaded, false, "p2's failure is not p3's")
            compare(Library.mockPendingReplies(), 3, "the list, the Home and the views, one call each")
            Library.mockFailList(false)
            tryCompare(Library, "itemsLoaded", true)
            verify(steamIn(Library.items).length > 0)
        }

        // The answer of a list asked for the profile before arrives after the switch: before the new profile's own answer, and
        // when that never comes.
        function test_a_late_list_of_the_previous_profile_changes_nothing_data() {
            return [{ tag: "p4 is answered", answered: true }, { tag: "p4 waits", answered: false }]
        }
        function test_a_late_list_of_the_previous_profile_changes_nothing(data) {
            Library.mockHoldList(!data.answered)
            Library.mockListDelayed(data.answered ? 100 : 0)            // p1's
            Library.profile = "p4"
            listed.clear()
            tryVerify(() => Library.mockPendingReplies() === 0, 2000, "the late reply has landed")
            compare(steamIn(Library.items), [], "p4 never sees Player One's games")
            compare(Library.itemsLoaded, data.answered)
            compare(listed.count, data.answered ? 1 : 0, "its own list only")
        }
    }
}
