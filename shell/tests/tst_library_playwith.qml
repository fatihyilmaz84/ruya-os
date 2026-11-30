import QtQuick
import QtTest
import RuyaShell

// RUY-1413 (ADR-048 A13.1-2): Library's Play with calls against the mock's "playwith" scenario, which answers by
// Library1's rules: Ashen Odyssey (psx) has two candidates, DuckStation and Mednafen; Cosmic Kart (snes) one,
// Mednafen. Play resolves the item key (all profiles, then the profile's), then the system key (likewise), then the
// only candidate, else "no_app". The calls follow Library.profile; the Rust rules are tested in
// services/ruya-library/tests/play_with.rs.
Item {
    width: 320
    height: 240

    TestCase {
        id: tc
        name: "LibraryPlayWith"
        when: windowShown

        readonly property string ashen: "rom:0123456789abcdef0123456789abcdef"
        readonly property string kart: "rom:fedcba9876543210fedcba9876543210"
        readonly property string duck: "org.example.DuckStation"
        readonly property string mednafen: "org.example.Mednafen"

        SignalSpy { id: answered; target: Library; signalName: "playWithAnswered" }
        SignalSpy { id: listed; target: Library; signalName: "playWithCandidatesListed" }
        SignalSpy { id: stored; target: Library; signalName: "playWithSet" }

        function init() {
            Library.resetMockForTests("playwith")
            Library.profile = "p1"
            tryCompare(Library, "activeProfile", "p1")
            answered.clear()
            listed.clear()
            stored.clear()
        }

        function cleanup() {
            Library.profile = ""
            Library.resetMockForTests("")
        }

        // [status, app, origin] of Library.playWith(item).
        function resolve(item) {
            const n = answered.count
            Library.playWith(item)
            tryVerify(() => answered.count === n + 1)
            const a = answered.signalArguments[n]
            compare(a[0], item)
            return [a[1], a[2], a[3]]
        }

        // The status of Library.setPlayWith.
        function set(key, app, all) {
            const n = stored.count
            Library.setPlayWith(key, app, all)
            tryVerify(() => stored.count === n + 1)
            const a = stored.signalArguments[n]
            compare([a[0], a[1], a[2]], [key, app, all])
            return a[3]
        }

        // [status, [[app, chosen, isDefault], ...]] of Library.playWithCandidates(item).
        function candidates(item) {
            const n = listed.count
            Library.playWithCandidates(item)
            tryVerify(() => listed.count === n + 1)
            const a = listed.signalArguments[n]
            compare(a[0], item)
            return [a[1], a[2].map(c => [c.app, c.chosen, c.isDefault])]
        }

        function test_the_candidates_are_the_emulators_that_declare_the_system() {
            compare(candidates(ashen), ["ok", [[duck, false, false], [mednafen, false, false]]])
            const record = (listed.signalArguments[0][2])[0]
            compare(record.name, "DuckStation")
            compare(record.kind, "emulator")
            compare(candidates(kart), ["ok", [[mednafen, true, true]]], "the only one is chosen and the default")
            compare(candidates("rom:00000000000000000000000000000009")[0], "unknown")
            compare(candidates("flatpak:org.example.Racer")[0], "invalid")
        }

        function test_nothing_chosen_is_the_only_candidate_or_no_app() {
            compare(resolve(kart), ["ok", mednafen, "only"])
            compare(resolve(ashen), ["no_app", "", ""], "two candidates, none chosen")
            Library.mockRemoveItem("flatpak:" + mednafen)
            compare(resolve(kart), ["no_app", "", ""], "no candidate")
            compare(resolve(ashen), ["ok", duck, "only"])
        }

        function test_the_item_beats_the_system_and_the_choice_is_per_profile() {
            compare(set("system:psx", duck, false), "ok")
            compare(resolve(ashen), ["ok", duck, "system"])
            compare(set("item:" + ashen, mednafen, false), "ok")
            compare(resolve(ashen), ["ok", mednafen, "item"])
            compare(candidates(ashen)[1], [[duck, false, true], [mednafen, true, false]])
            Library.profile = "p2"
            tryCompare(Library, "activeProfile", "p2")
            compare(resolve(ashen), ["no_app", "", ""], "Ada chose nothing")
            Library.profile = "p1"
            tryCompare(Library, "activeProfile", "p1")
            compare(set("item:" + ashen, "", false), "ok")
            compare(resolve(ashen), ["ok", duck, "system"], "the clear gives the system's back")
        }

        function test_the_all_profiles_layer_beats_the_profiles_value_and_a_clear_restores_it() {
            compare(set("system:psx", duck, false), "ok")
            compare(set("system:psx", mednafen, true), "ok")
            compare(resolve(ashen), ["ok", mednafen, "system_all"])
            compare(set("item:" + ashen, duck, true), "ok")
            compare(resolve(ashen), ["ok", duck, "item_all"])
            Library.profile = "p2"
            tryCompare(Library, "activeProfile", "p2")
            compare(resolve(ashen), ["ok", duck, "item_all"], "for every profile")
            compare(set("item:" + ashen, "", true), "ok")
            compare(set("system:psx", "", true), "ok")
            compare(resolve(ashen), ["no_app", "", ""])
            Library.profile = "p1"
            tryCompare(Library, "activeProfile", "p1")
            compare(resolve(ashen), ["ok", duck, "system"], "p1's own value is back")
        }

        function test_a_temporary_guest_may_not_set_the_all_profiles_layer() {
            Library.mockSetTemporaryGuests(["p11"])
            Library.profile = "p11"
            tryCompare(Library, "activeProfile", "p11")
            compare(set("system:psx", duck, true), "not_allowed")
            compare(set("system:psx", duck, false), "ok", "its own layer is its own")
            Library.profile = "p3"
            tryCompare(Library, "activeProfile", "p3")
            compare(set("system:psx", duck, true), "ok", "a kept guest-role profile may")
        }

        function test_a_bad_key_or_app_is_invalid_and_nothing_is_stored() {
            const bad = [
                ["psx", duck], ["system:PSX", duck], ["system:gba", duck], ["system:all", duck],
                ["item:steam:220", duck], ["item:rom:0123", duck], ["system:psx", "org/example/DuckStation"],
                ["system:psx", "../org.example.DuckStation"], ["system:psx", "org.example.Racer"],
                ["item:" + kart, duck]
            ]
            for (const [key, app] of bad) {
                compare(set(key, app, false), "invalid", key + " " + app)
                compare(set(key, app, true), "invalid", key + " " + app + " for all")
            }
            compare(set("item:rom:00000000000000000000000000000009", duck, false), "unknown")
            compare(set("item:rom:00000000000000000000000000000009", "", false), "ok", "a clear takes any key")
            compare(resolve(ashen), ["no_app", "", ""], "nothing was stored")
            compare(resolve(kart), ["ok", mednafen, "only"])
        }

        function test_an_answer_for_another_profile_is_dropped() {
            Library.playWith(ashen) // for p1
            Library.profile = "p2"
            Library.playWith(kart) // for p2: answered after p1's (the mock answers in order)
            tryVerify(() => answered.count > 0)
            compare(answered.count, 1, "p1's answer, arriving after p2 came in front, is dropped")
            compare(answered.signalArguments[0][0], kart)
        }
    }
}
