import QtQuick
import QtTest
import RuyaShell

// Library1's .play keys (RUY-852) through the mock backend: a .play item carries its art roles,
// genres, players, controller, age rating, tier and signer; every other item is unchanged.
Item {
    width: 320
    height: 240

    TestCase {
        id: tc
        name: "LibraryPlay"
        when: windowShown

        function test_a_play_item_has_every_field() {
            Library.resetMockForTests("play")
            tryVerify(() => Library.item("flatpak:play.com.example.starhopper").play === true)
            const p = Library.item("flatpak:play.com.example.starhopper")
            compare(p.title, "Star Hopper")
            compare(p.genres, ["platformer", "adventure"])
            compare(p.playersMin, 1)
            compare(p.playersMax, 2)
            compare(p.controller, "full")
            compare(p.ageRating["violence-cartoon"], "mild")
            compare(p.playTier, "developer")
            compare(p.playSigner, "Example Games")
            compare(p.playSignerKeyId, "0123456789abcdef0123456789abcdef")
            compare(p.playScreenshots.length, 0, "no screenshot path to a file the mock does not have (RUY-886)")
            compare(p.playRunner, "proton-ge GE-Proton11-13")
            compare(p.playRunnerSource, "system")
            compare(p.playRunnerTested, "GE-Proton10-9")
            compare(p.playResolveError, "")
            compare(p.playResolveCode, "")
            compare(p.playFallback, false)
            for (const role of ["icon", "logo", "card", "cover", "hero"])
                verify(p.art[role], role)
        }

        // RUY-886: a path the mock serves must name a file that is there (the pictures the shell ships), or
        // every surface that shows the plain .play scenario draws "cannot load". Every art role and screenshot of
        // every item is read like a resource would be.
        function test_every_path_the_plain_mock_serves_exists() {
            Library.resetMockForTests("play")
            tryVerify(() => Library.item("flatpak:play.com.example.starhopper").play === true)
            let paths = []
            for (const it of Library.items) {
                for (const role in (it.art ?? {}))
                    paths.push(it.art[role])
                paths = paths.concat(it.playScreenshots ?? [])
            }
            verify(paths.length >= 5, "the .play item brings its pictures: " + paths.length)
            for (const path of paths) {
                const xhr = new XMLHttpRequest()
                xhr.open("GET", path, false)
                let ok = true
                try {
                    xhr.send()
                } catch (e) {
                    ok = false
                }
                verify(ok && xhr.responseText.length > 100, "the mock serves a path that is not a file: " + path)
            }
        }

        // RUY-903: a refusal is one sentence and no runner; Star Hopper keeps its runner.
        function test_a_refused_item_has_its_sentence_and_no_runner() {
            Library.resetMockForTests("playart:" + artFixtures)
            tryVerify(() => Library.item("flatpak:play.com.example.quiet").play === true)
            const q = Library.item("flatpak:play.com.example.quiet")
            compare(q.playResolveError, "The OS runner is wine-11.0, older than the required 12.0.")
            compare(q.playResolveCode, "resolve.system_too_old", "RUY-905: the code beside the sentence")
            compare(q.playRunner, "")
            compare(q.playRunnerSource, "")
            compare(Library.item("flatpak:play.com.example.starhopper").playRunner, "proton-ge GE-Proton11-13")
            Library.resetMockForTests("")
        }

        // RUY-854: an item is found by the Flatpak id it starts (the id Session1 and Store1 use).
        function test_an_item_is_found_by_the_flatpak_it_starts() {
            Library.resetMockForTests("play")
            tryVerify(() => Library.item("flatpak:play.com.example.starhopper").play === true)
            compare(Library.itemForApp("play.com.example.starhopper").title, "Star Hopper")
            compare(Library.itemForApp("play.com.example.starhopper").id, "flatpak:play.com.example.starhopper")
            compare(Library.itemForApp("org.example.Player").title, "Open Player")
            compare(Object.keys(Library.itemForApp("org.example.Nothing")).length, 0, "no such app")
            compare(Object.keys(Library.itemForApp("")).length, 0, "an empty id matches no item")
            compare(Object.keys(Library.itemForApp("730")).length, 0, "a Steam item has no Flatpak id")
            Library.resetMockForTests("")
        }

        function test_other_items_have_no_play_keys() {
            Library.resetMockForTests("play")
            tryVerify(() => Library.items.length === 11)
            const r = Library.item("steam:730")
            compare(r.play, undefined)
            compare(r.playTier, undefined)
            Library.resetMockForTests("")
            tryVerify(() => Library.items.length === 10)
        }

        SignalSpy { id: answered; target: Library; signalName: "runnerChoiceAnswered" }
        SignalSpy { id: stored; target: Library; signalName: "runnerChoiceSet" }
        SignalSpy { id: changed; target: Library; signalName: "runnerChoiceChanged" }
        SignalSpy { id: resolved; target: Library; signalName: "runnerResolved" }

        function cleanup() {
            Library.profile = ""
        }

        // The choice calls follow Library.profile (RUY-905: QML passes no profile id; the Shell binds the
        // signed-in one).
        function choiceOf(profile, id) {
            Library.profile = profile
            answered.clear()
            Library.runnerChoice(id)
            tryCompare(answered, "count", 1)
            compare(answered.signalArguments[0][0], id)
            return answered.signalArguments[0][1] + " " + answered.signalArguments[0][2]
        }

        function store(profile, id, choice) {
            Library.profile = profile
            stored.clear()
            Library.setRunnerChoice(id, choice)
            tryCompare(stored, "count", 1)
            return stored.signalArguments[0][2]
        }

        // RUY-959: the runner choice is per profile, "package" by default and clears; a plain item,
        // an id that is not installed and an unknown choice are refused with Library1's status strings.
        function test_the_runner_choice_is_per_profile_and_refuses_what_library1_refuses() {
            Library.resetMockForTests("play")
            tryVerify(() => Library.item("flatpak:play.com.example.starhopper").play === true)
            const hop = "flatpak:play.com.example.starhopper"
            compare(choiceOf("p1", hop), "ok package")
            changed.clear()
            compare(store("p1", hop, "bundled"), "ok")
            compare(changed.count, 1)
            compare(changed.signalArguments[0][0], hop)
            compare(changed.signalArguments[0][1], "bundled")
            compare(store("p2", hop, "system"), "ok")
            compare(changed.count, 2, "p2's own change, while p2 is in front")
            compare(choiceOf("p1", hop), "ok bundled")
            compare(choiceOf("p2", hop), "ok system")
            compare(store("p1", hop, "bundled"), "ok")
            compare(changed.count, 2, "no change, no signal")
            compare(store("p1", hop, "package"), "ok")
            compare(choiceOf("p1", hop), "ok package")
            compare(store("p1", "steam:730", "system"), "not_play")
            compare(store("p1", "flatpak:play.not.installed", "system"), "unknown")
            compare(store("p1", hop, "proton"), "invalid")
            compare(store("../x", hop, "system"), "invalid")
            compare(store("", hop, "system"), "invalid", "nobody signed in")
            compare(choiceOf("p1", "steam:730"), "not_play ")
            Library.resetMockForTests("")
            compare(choiceOf("p2", "flatpak:play.not.installed"), "unknown ")
        }

        // RUY-905: the facade follows the signed-in profile: an answer asked for p1 that lands after p2
        // came to the front is dropped, and another profile's change is not reported.
        function test_answers_for_a_profile_no_longer_in_front_are_dropped() {
            Library.resetMockForTests("play")
            tryVerify(() => Library.item("flatpak:play.com.example.starhopper").play === true)
            const hop = "flatpak:play.com.example.starhopper"
            Library.profile = "p1"
            answered.clear()
            stored.clear()
            changed.clear()
            Library.runnerChoice(hop)
            Library.setRunnerChoice(hop, "system")
            Library.profile = "p2"                 // before the answers land
            wait(50)
            compare(answered.count, 0, "p1's answer is not p2's")
            compare(stored.count, 0)
            compare(changed.count, 0, "p1's change is not reported to p2")
            compare(choiceOf("p2", hop), "ok package")
            compare(choiceOf("p1", hop), "ok system", "the change was stored for p1")
        }

        SignalSpy { id: padsAnswered; target: Library; signalName: "controllerChoiceAnswered" }
        SignalSpy { id: padsStored; target: Library; signalName: "controllerChoiceSet" }
        SignalSpy { id: padsChanged; target: Library; signalName: "controllerChoiceChanged" }

        function controllerOf(profile, id) {
            Library.profile = profile
            padsAnswered.clear()
            Library.controllerChoice(id)
            tryCompare(padsAnswered, "count", 1)
            compare(padsAnswered.signalArguments[0][0], id)
            return Array.from(padsAnswered.signalArguments[0]).slice(1, 5).join(" ")
        }

        function storeController(profile, id, choice) {
            Library.profile = profile
            padsStored.clear()
            Library.setControllerChoice(id, choice)
            tryCompare(padsStored, "count", 1)
            compare(padsStored.signalArguments[0][0], id)
            compare(padsStored.signalArguments[0][1], choice)
            return padsStored.signalArguments[0][2]
        }

        // RUY-2340: which controller a game sees, by Library1's rule: the player, the package, the kind of game.
        function test_the_controller_choice_goes_by_player_package_and_kind() {
            Library.resetMockForTests("play")
            const hop = "flatpak:play.com.example.starhopper"
            const racer = "flatpak:org.example.Racer"
            tryVerify(() => Library.item(hop).play === true)
            compare(controllerOf("p1", hop), "ok auto xbox kind", "a Windows game")
            compare(controllerOf("p1", racer), "ok auto match kind", "a Linux game")
            Library.mockSetControllerPads(hop, "match")
            compare(controllerOf("p1", hop), "ok auto match package")
            padsChanged.clear()
            compare(storeController("p1", hop, "xbox"), "ok")
            compare(padsChanged.count, 1)
            compare(padsChanged.signalArguments[0][0], hop)
            compare(padsChanged.signalArguments[0][1], "xbox")
            compare(controllerOf("p1", hop), "ok xbox xbox player")
            compare(controllerOf("p2", hop), "ok auto match package", "per profile")
            compare(storeController("p1", hop, "xbox"), "ok")
            compare(padsChanged.count, 1, "no change, no signal")
            compare(storeController("p1", hop, "auto"), "ok")
            compare(padsChanged.count, 2)
            compare(controllerOf("p1", hop), "ok auto match package")
            Library.mockSetResolution(hop, "package", {})       // the launcher resolves no runner: a native game
            Library.mockSetControllerPads(hop, "")
            compare(controllerOf("p1", hop), "ok auto match kind")
            Library.resetMockForTests("playwith")
            tryVerify(() => Library.item("flatpak:org.example.DuckStation").id !== undefined)
            compare(controllerOf("p1", "flatpak:org.example.DuckStation"), "ok auto xbox kind", "an emulator")
            Library.resetMockForTests("")
        }

        function test_the_controller_choice_refuses_what_library1_refuses() {
            Library.resetMockForTests("play")
            const hop = "flatpak:play.com.example.starhopper"
            tryVerify(() => Library.item(hop).play === true)
            compare(controllerOf("p1", "steam:730"), "no_choice   ")
            compare(controllerOf("p1", "flatpak:org.example.Browser"), "no_choice   ", "no game")
            compare(storeController("p1", "steam:730", "match"), "no_choice")
            compare(storeController("p1", "flatpak:play.not.installed", "match"), "unknown")
            compare(storeController("p1", hop, "dualsense"), "invalid")
            compare(storeController("", hop, "match"), "invalid", "nobody signed in")
            Library.mockFailRunnerCalls(["getcontroller", "setcontroller"])
            compare(controllerOf("p1", hop), "failed   ")
            compare(storeController("p1", hop, "match"), "failed")
            Library.mockFailRunnerCalls([])
            compare(controllerOf("p1", hop), "ok auto xbox kind", "nothing was stored")
            Library.resetMockForTests("")
        }

        function test_a_controller_answer_for_a_profile_no_longer_in_front_is_dropped() {
            Library.resetMockForTests("play")
            const hop = "flatpak:play.com.example.starhopper"
            tryVerify(() => Library.item(hop).play === true)
            compare(storeController("p2", hop, "xbox"), "ok")
            Library.profile = "p1"
            padsStored.clear()
            padsChanged.clear()
            Library.controllerChoice(hop)
            Library.setControllerChoice(hop, "match")
            Library.profile = "p2"                 // before the answers land
            compare(controllerOf("p2", hop), "ok xbox xbox player", "p2's answer is the first one told")
            compare(padsStored.count, 0)
            compare(padsChanged.count, 0, "p1's change is not reported to p2")
            compare(controllerOf("p1", hop), "ok match match player", "the change was stored for p1")
            Library.resetMockForTests("")
        }

        // RUY-959, RUY-905: ResolveRunner answers each choice with the launcher's answer for the package
        // (the mock's table: Star Hopper's image GE-Proton, its bundled copy), its code and fallback flag,
        // and refuses as the choice calls do.
        function test_resolve_runner_answers_with_the_runner_keys() {
            Library.resetMockForTests("play")
            tryVerify(() => Library.item("flatpak:play.com.example.starhopper").play === true)
            const hop = "flatpak:play.com.example.starhopper"
            resolved.clear()
            Library.resolveRunner(hop, "system")
            tryCompare(resolved, "count", 1)
            compare(resolved.signalArguments[0][2], "ok")
            const r = resolved.signalArguments[0][3]
            compare(r.playRunner, "proton-ge GE-Proton11-13")
            compare(r.playRunnerSource, "system")
            compare(r.playRunnerTested, "GE-Proton10-9")
            compare(r.playResolveError, "")
            compare(r.playResolveCode, "")
            compare(r.playFallback, false)
            resolved.clear()
            Library.resolveRunner(hop, "bundled")
            tryCompare(resolved, "count", 1)
            compare(resolved.signalArguments[0][3].playRunner, "proton-ge GE-Proton10-9")
            compare(resolved.signalArguments[0][3].playRunnerSource, "bundled")
            Library.mockSetResolution(hop, "system", { playRunner: "proton-ge GE-Proton10-9", playRunnerSource: "bundled",
                                                       playFallback: true })
            resolved.clear()
            Library.resolveRunner(hop, "system")
            tryCompare(resolved, "count", 1)
            compare(resolved.signalArguments[0][3].playFallback, true)
            Library.mockFailRunnerCalls(["resolve"])
            resolved.clear()
            Library.resolveRunner(hop, "system")
            tryCompare(resolved, "count", 1)
            compare(resolved.signalArguments[0][2], "failed")
            compare(resolved.signalArguments[0][3].playRunner, "")
            Library.mockFailRunnerCalls([])
            resolved.clear()
            Library.resolveRunner("steam:730", "system")
            tryCompare(resolved, "count", 1)
            compare(resolved.signalArguments[0][2], "not_play")
            compare(resolved.signalArguments[0][3].playRunner, "")
            Library.resetMockForTests("")
        }

        // RUY-959: an older ListRunners reply that arrives after a newer one does not replace it.
        function test_a_late_runners_reply_does_not_replace_a_newer_one() {
            const wine = { family: "wine", kind: "wine", version: "10.0", licence: "", sourceUrl: "" }
            Library.mockSetRunners([wine], 300)
            Library.mockSetRunners([], 0)
            tryVerify(() => Library.runners.length === 0)
            tryVerify(() => Library.mockPendingReplies() === 0, 2000)
            compare(Library.runners.length, 0, "the late reply of the first list was dropped")
            Library.resetMockForTests("")
            tryVerify(() => Library.runners.length === 2)
            compare(Library.runners[0].version, "GE-Proton11-13")
            compare(Library.runners[1].version, "wine-11.0")
        }
    }
}
