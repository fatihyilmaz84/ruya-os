import QtQuick
import QtTest
import RuyaPlatform

// RuyaPlatform's RomsManage on its mock backend (RUY-1407): the mock reproduces ruya-platform's manager
// door (services/ruya-platform/src/roms_manage.rs): the gate before the arguments (an admitted caller,
// no guest, an admin for what changes the collection), one open request per instance, ManageResponse
// only after the call replied its id, the signals only after Lifecycle.Register. Status words reach the
// app unchanged (the app's copy names the problem).
TestCase {
    id: root
    name: "RomsManage"

    readonly property string alpha: "a1000000000000000000000000000001"
    readonly property string beta: "b2000000000000000000000000000002"
    readonly property string gamma: "c3000000000000000000000000000003"
    readonly property string dump: "d4000000000000000000000000000004"
    readonly property string mystery: "e5000000000000000000000000000005"
    readonly property string drive: "d0".repeat(16)   // the mock's one location on a drive

    SignalSpy {
        id: entriesSpy
        target: RomsManage
        signalName: "entriesChanged"
    }
    SignalSpy {
        id: jobSpy
        target: RomsManage
        signalName: "jobChanged"
    }
    SignalSpy {
        id: responseSpy
        target: RomsManage
        signalName: "manageResponse"
    }
    SignalSpy {
        id: driveSpy
        target: RomsManage
        signalName: "importAvailableChanged"
    }
    SignalSpy {
        id: locationsSpy
        target: RomsManage
        signalName: "locationsChanged"
    }

    function sha(c) {
        return c.repeat(40)
    }

    // Calls RomsManage.<method>(args...) and waits for its own <method>Finished: [call, status, outs...].
    function ask(method, ...args) {
        let reply = null
        let call = -1
        const done = function() {
            if (arguments[0] === call)
                reply = Array.prototype.slice.call(arguments)
        }
        RomsManage[method + "Finished"].connect(done)
        call = RomsManage[method](...args)
        tryVerify(() => reply !== null, 2000, method + " answered")
        RomsManage[method + "Finished"].disconnect(done)
        return reply
    }

    // Lifecycle.Register on this engine's connection: RomsManage's signals reach only a registered one.
    function registerConnection() {
        let status = ""
        const done = (call, s) => status = s
        Lifecycle.registerInstanceFinished.connect(done)
        Lifecycle.registerInstance()
        tryVerify(() => status === "ok", 2000, "Register answered ok")
        Lifecycle.registerInstanceFinished.disconnect(done)
    }

    // Every member, each with arguments of the right form.
    function everyMember() {
        return [
            ["listEntries", {}, 0, 10], ["listSystems"], ["candidates", alpha, ""], ["fixMatch", dump, { title: "Mine" }],
            ["setSystem", [mystery], "psx"],
            ["deleteEntries", [alpha]], ["startImport", {}], ["play", alpha], ["hasApp", alpha], ["defaultApp", "nes"],
            ["chooseDefaultApp", "nes"], ["listLocations"], ["getSettings"],
            ["setSetting", "artwork", false], ["listJobs"], ["cancelJob", "job"], ["importAvailable"], ["deleteArtwork"],
            ["move", {}, "internal", {}], ["addLocation", {}], ["removeLocation", drive, {}]
        ]
    }

    function init() {
        Lifecycle.mockReset()
        RomsManage.mockReset()
        for (const spy of [entriesSpy, jobSpy, responseSpy, driveSpy, locationsSpy])
            spy.clear()
    }

    function test_the_mock_is_selected() {
        verify(RomsManage.mock)
    }

    // ListEntries: the collection's order (system, title, id), the XML's keys, a multi-disc set as one
    // entry whose first member is its descriptor.
    function test_list_entries_in_order_with_the_record_keys() {
        const r = ask("listEntries", {}, 0, 100)
        compare(r[1], "ok")
        const ids = r[2].map(e => e.id)
        compare(ids, [mystery, beta, alpha, dump, gamma])
        const g = r[2][4]
        compare(Object.keys(g).sort(), ["added", "art", "available", "discs", "hashes", "header", "id", "identified", "location", "match",
                                        "members", "missing", "region", "system", "title"])
        compare(g.members.length, 5, "a multi-disc set is one entry")
        compare(g.discs, 2, "the record says how many discs the set is")
        compare(g.header, 0, "and how many bytes stand before its dump")
        compare(r[2][2].discs, 1, "a single file is one disc")
        compare(g.members[0].name, "Gamma Saga.m3u")
        compare(Object.keys(g.members[0]).sort(), ["hashes", "name", "size"])
        compare(g.hashes.sha1, sha("c"), "the primary is the first disc's data track")
        verify(!("region" in r[2][0]), "region is absent when unknown")
    }

    function test_list_entries_filters_and_pages() {
        compare(ask("listEntries", { system: "nes" }, 0, 100)[2].map(e => e.id), [alpha, dump])
        compare(ask("listEntries", { state: "needs-system" }, 0, 100)[2].map(e => e.id), [mystery])
        compare(ask("listEntries", { state: "unidentified" }, 0, 100)[2].map(e => e.id), [mystery, dump])
        compare(ask("listEntries", { ids: [gamma, alpha] }, 0, 100)[2].map(e => e.id), [alpha, gamma])
        compare(ask("listEntries", { location: "internal" }, 1, 2)[2].map(e => e.id), [beta, alpha])
        compare(ask("listEntries", {}, 9, 10)[2].length, 0, "a page past the end is ok and empty")
        compare(ask("listEntries", { colour: "red" }, 0, 10)[1], "invalid-argument")
        compare(ask("listEntries", { system: "amiga" }, 0, 10)[1], "invalid-argument")
        compare(ask("listEntries", { ids: [alpha, alpha] }, 0, 10)[1], "invalid-argument")
        compare(ask("listEntries", { state: "broken" }, 0, 10)[2].length, 0, "a refused call carries an empty page")
    }

    function test_list_systems_counts_entries_and_bytes() {
        const r = ask("listSystems")
        compare(r[1], "ok")
        compare(r[2].map(s => s.id), ["nes", "megadrive", "psx"])
        compare(r[2][0].name, "Nintendo Entertainment System")
        compare(r[2][0].entries, 2)
        compare(r[2][0].bytes, 40976 + 24592)
        compare(r[2][2].bytes, 64 + 120 + 700000000 + 120 + 690000000, "every member of a set counts")
    }

    // RUY-1876: the tests' own systems (a table of a hundred and more): the door lists them in the given order with no game, a
    // record outside the id grammar or with no name is ignored, an entry keeps its system, and SetSystem knows the new ones.
    function test_set_systems_replaces_the_systems() {
        RomsManage.mockSetSystems([{ id: "sega32x", name: "Sega 32X" }, { id: "BAD", name: "Bad" }, { id: "nonames", name: "" },
                                   { id: "nes", name: "NES" }])
        const r = ask("listSystems")
        compare(r[2].map(s => s.id), ["sega32x", "nes"])
        compare(r[2][0].entries, 0)
        compare(r[2][1].entries, 2, "the entries stay")
        compare(ask("setSystem", [mystery], "sega32x")[1], "ok")
        compare(ask("setSystem", [mystery], "psx")[1], "invalid-argument", "a system the door does not list")
        RomsManage.mockReset()
        compare(ask("listSystems")[2].map(s => s.id), ["nes", "megadrive", "psx"], "mockReset puts the three back")
    }

    function test_candidates_and_fix_match() {
        let r = ask("candidates", alpha, "")
        compare(r[1], "ok")
        compare(r[2][0].match, sha("a"), "the entry's own sha1 row first")
        compare(r[2].map(c => c.title), ["Alpha Quest", "Alpha Quest II"])
        compare(Object.keys(r[2][0]).sort(), ["match", "region", "system", "title"])
        r = ask("candidates", dump, "delta")
        compare(r[2].map(c => c.title), ["Delta Dungeon"])
        compare(ask("candidates", mystery, "")[2].length, 0, "an entry that needs a system has none")
        compare(ask("candidates", "f".repeat(32), "")[1], "not-found")
        compare(ask("candidates", "nope", "")[1], "invalid-argument")

        registerConnection()
        compare(ask("fixMatch", dump, { match: sha("9") })[1], "ok")
        tryCompare(entriesSpy, "count", 1)
        compare(entriesSpy.signalArguments[0][2], [dump])
        const e = ask("listEntries", { ids: [dump] }, 0, 1)[2][0]
        compare(e.title, "Delta Dungeon")
        verify(e.identified)
        compare(ask("fixMatch", dump, { match: sha("b") })[1], "not-found", "a row of another system's table")
        compare(ask("fixMatch", dump, { match: "" })[1], "invalid-argument")
        compare(ask("fixMatch", dump, { title: "A", match: sha("d") })[1], "invalid-argument", "exactly one key")
        compare(ask("fixMatch", mystery, { system: "psx" })[1], "invalid-argument", "a system is SetSystem's")
    }

    // ADR-048 A36: one call files what it can in one entriesChanged, and `kept` says why each other entry was not, in the order
    // asked: a copy names the entry it copies, of two copies in one call the second. A filed entry has no match and no art.
    function test_set_system_files_entries_and_names_the_kept_ones() {
        const copy = "b".repeat(32), first = "c".repeat(32), second = "d".repeat(32), gone = "f".repeat(32)
        const same = [{ name: "same.bin", size: 1, hashes: { sha1: sha("8") } }]
        const disc = ask("listEntries", { ids: [gamma] }, 0, 1)[2][0]
        RomsManage.mockPut([{ id: copy, system: "", members: disc.members.slice().reverse() },
                            { id: first, title: "First", system: "", members: same }, { id: second, system: "", members: same },
                            { id: mystery, art: "c0ver5", match: sha("e"), identified: true }])
        registerConnection()
        entriesSpy.clear()
        const r = ask("setSystem", [second, gone, copy, mystery, gamma, first], "psx")
        compare(r[1], "ok")
        compare(r[2], [{ id: gone, reason: "not-found" },
                       { id: copy, reason: "duplicate", twin: gamma, twin_title: "Gamma Saga" },
                       { id: first, reason: "duplicate", twin: second, twin_title: second }])
        tryCompare(entriesSpy, "count", 1)
        compare(entriesSpy.signalArguments[0][0], [])
        compare(entriesSpy.signalArguments[0][1], [])
        compare(entriesSpy.signalArguments[0][2], [second, mystery])
        const e = ask("listEntries", { ids: [mystery] }, 0, 1)[2][0]
        compare([e.system, e.match, e.identified, e.art], ["psx", "", false, ""])
        compare(ask("setSystem", [mystery], "psx")[2], [], "already there: not kept")
        compare(entriesSpy.count, 1, "and not announced")
        const many = Array.from({ length: 501 }, (_, i) => String(i).padStart(32, "0"))
        for (const ids of [[], [alpha, alpha], ["x"], many])
            compare(ask("setSystem", ids, "psx")[1], "invalid-argument", ids.length + " ids")
        compare(ask("setSystem", many.slice(1), "psx")[2].length, 500)
        compare(ask("setSystem", [alpha], "")[1], "invalid-argument")
        compare(ask("listEntries", { ids: [alpha] }, 0, 1)[2][0].system, "nes")
    }

    // mockKeep: the entries whose files cannot be moved, for an app's own tests of the reason "failed".
    function test_the_mock_keeps_an_entry_as_failed() {
        registerConnection()
        RomsManage.mockKeep([mystery])
        compare(ask("setSystem", [mystery, gamma], "nes").slice(1), ["ok", [{ id: mystery, reason: "failed" }]])
        compare(ask("listEntries", { ids: [mystery] }, 0, 1)[2][0].system, "", "it is where it was")
        compare(ask("listEntries", { ids: [gamma] }, 0, 1)[2][0].system, "nes")
        RomsManage.mockReset()
        compare(ask("setSystem", [mystery], "nes").slice(1), ["ok", []], "a reset forgets it")
    }

    // AC3: a guest is refused on every member, before its arguments are read, exactly as admits() does.
    function test_a_guest_is_refused_everywhere() {
        verify(RomsManage.mockRole("guest"))
        for (const m of everyMember())
            compare(ask(...m)[1], "not-allowed", m[0])
        compare(ask("listEntries", { colour: "red" }, 0, 10)[1], "not-allowed", "the gate comes before the arguments")
        compare(RomsManage.mockOpenRequest(), "", "no request opened")
    }

    // A standard profile may read, import and cancel its own jobs; FixMatch, SetSystem, Delete, SetSetting
    // and DeleteArtwork are an admin's.
    function test_a_non_admin_is_refused_an_admins_members() {
        verify(RomsManage.mockRole("standard"))
        compare(ask("fixMatch", dump, { title: "Mine" })[1], "not-allowed")
        compare(ask("setSystem", [mystery], "psx")[1], "not-allowed")
        compare(ask("deleteEntries", [alpha])[1], "not-allowed")
        compare(ask("setSetting", "artwork", false)[1], "not-allowed")
        compare(ask("deleteArtwork")[1], "not-allowed")
        compare(ask("move", {}, "internal", {})[1], "not-allowed")
        compare(ask("addLocation", {})[1], "not-allowed")
        compare(ask("removeLocation", drive, {})[1], "not-allowed")
        compare(ask("fixMatch", dump, {})[1], "not-allowed", "the role comes before the arguments")
        compare(ask("listSystems")[1], "ok")
        compare(ask("startImport", {})[1], "ok")
        verify(!RomsManage.mockRole("owner"), "no such role")
    }

    // RUY-1834: DeleteArtwork (an admin's) empties every entry's `art`, an entry that needs a system's too, and
    // names the entries that had art in entriesChanged's `changed`; the entries stay. A standard profile's call
    // changes nothing.
    function test_delete_artwork_clears_every_token_and_names_the_entries() {
        RomsManage.mockPut([{ id: alpha, art: "c0ver1" }, { id: mystery, art: "c0ver5" }])
        registerConnection()
        verify(RomsManage.mockRole("standard"))
        compare(ask("deleteArtwork")[1], "not-allowed")
        compare(ask("listEntries", { ids: [alpha] }, 0, 1)[2][0].art, "c0ver1", "a refused call removed nothing")
        verify(RomsManage.mockRole("admin"))
        entriesSpy.clear()
        const r = ask("deleteArtwork")
        compare(r[1], "ok")
        compare(r.length, 2, "DeleteArtwork answers its status only")
        tryCompare(entriesSpy, "count", 1)
        compare(entriesSpy.signalArguments[0][0], [])
        compare(entriesSpy.signalArguments[0][1], [])
        compare(entriesSpy.signalArguments[0][2].slice().sort(), [alpha, mystery].sort())
        const after = ask("listEntries", {}, 0, 100)[2]
        compare(after.length, 5, "the entries stay")
        for (const e of after)
            compare(e.art, "", e.id)
        compare(ask("deleteArtwork")[1], "ok", "again: nothing had art")
        // A signal is queued before its call's reply, so it would have arrived by now.
        compare(entriesSpy.count, 1, "nothing announced when nothing had art")
    }

    function test_a_caller_that_is_not_admitted_is_refused() {
        RomsManage.mockAdmit(false)
        for (const m of everyMember())
            compare(ask(...m)[1], "not-allowed", m[0])
    }

    // An error status passes through as the XML's word; the caller's identity comes before the gate.
    function test_an_error_status_passes_unchanged() {
        RomsManage.mockFail("ListSystems", "failed")
        const r = ask("listSystems")
        compare(r[1], "failed")
        compare(r[2], [], "a refused call carries an empty list")
        RomsManage.mockFail("ListSystems", "not-an-app")
        verify(RomsManage.mockRole("guest"))
        compare(ask("listSystems")[1], "not-an-app", "identity before the gate")
        RomsManage.mockFail("ListSystems", "failed")
        compare(ask("listSystems")[1], "not-allowed", "GameData1's word after the gate")
        verify(RomsManage.mockRole("admin"))
        RomsManage.mockFail("FixMatch", "busy")
        compare(ask("fixMatch", dump, { title: "x" })[1], "busy", "an import runs")
        RomsManage.mockFail("ListSystems", "")
        compare(ask("listSystems")[1], "ok")
    }

    // A held member's replies wait, in the order of the calls, and only that member's; releasing sends them (RUY-1609).
    function test_a_held_member_replies_when_released_in_order() {
        const got = []
        const done = (call, status) => got.push(call)
        RomsManage.listEntriesFinished.connect(done)
        RomsManage.mockHold("ListEntries", true)
        const first = RomsManage.listEntries({}, 0, 10)
        const second = RomsManage.listEntries({}, 0, 10)
        compare(ask("listSystems")[1], "ok", "another member answers meanwhile")
        compare(got.length, 0, "the held replies wait")
        RomsManage.mockHold("ListEntries", false)
        tryVerify(() => got.length === 2)
        compare(got, [first, second])
        RomsManage.mockHold("ListEntries", true)
        RomsManage.mockReset()                   // a reset drops the hold
        compare(ask("listEntries", {}, 0, 10)[1], "ok")
        RomsManage.listEntriesFinished.disconnect(done)
    }

    // Delete: a request, one open per instance; ManageResponse only after the call replied its id.
    function test_a_request_answers_after_its_reply() {
        registerConnection()
        let order = []
        const replied = (call, status, request) => order.push("reply " + status + " " + request)
        const responded = (request, status, job) => order.push("response " + status + " " + request)
        RomsManage.deleteEntriesFinished.connect(replied)
        RomsManage.manageResponse.connect(responded)
        RomsManage.deleteEntries([alpha, beta])
        const request = RomsManage.mockOpenRequest()
        verify(/^[0-9a-f]{32}$/.test(request), request)
        // The shell answers at once, before the app's reply was delivered.
        verify(RomsManage.mockAnswer("ok"))
        tryVerify(() => order.length === 2, 2000, "reply and response")
        RomsManage.deleteEntriesFinished.disconnect(replied)
        RomsManage.manageResponse.disconnect(responded)
        compare(order, ["reply ok " + request, "response ok " + request])
        compare(responseSpy.signalArguments[0][2], "", "no job for a delete")
        tryCompare(entriesSpy, "count", 1)
        compare(entriesSpy.signalArguments[0][1], [alpha, beta])
        compare(ask("listEntries", {}, 0, 100)[2].length, 3)
        verify(!RomsManage.mockAnswer("ok"), "nothing is open")
    }

    function test_one_open_request_per_instance() {
        compare(ask("startImport", { location: "internal" })[1], "ok")
        compare(ask("deleteEntries", [alpha])[1], "busy")
        compare(ask("startImport", {})[1], "busy")
        verify(!RomsManage.mockAnswer("rate-limited"), "the door's own words are no answer")
        verify(RomsManage.mockAnswer("cancelled"))
        tryCompare(responseSpy, "count", 1)
        compare(responseSpy.signalArguments[0][1], "cancelled")
        compare(ask("deleteEntries", [alpha])[1], "ok", "free again once answered")
        compare(ask("startImport", { location: "/media/usb" })[1], "invalid-argument", "no path, an opaque location id")
        compare(ask("startImport", { drive: "x" })[1], "invalid-argument")
    }

    // RUY-2290 (ADR-048 A42.1): the three requests of the games on drives: their forms, what the shell is shown, the words
    // each may end with, and what an "ok" does.
    function test_the_requests_of_the_games_on_drives() {
        registerConnection()
        const refused = [["move", { colour: "red" }, "internal", {}], ["move", {}, "/media/usb", {}], ["move", {}, "internal", { fast: true }],
                         ["addLocation", { volume: "x" }], ["removeLocation", "internal", {}], ["removeLocation", drive, { all: true }]]
        for (const call of refused)
            compare(ask(...call)[1], "invalid-argument", JSON.stringify(call))
        compare(RomsManage.mockOpenRequest(), "", "nothing opened")

        let heard = 0
        // Ends the open request; the job of its response.
        const answered = (status) => {
            verify(RomsManage.mockAnswer(status), status)
            tryCompare(responseSpy, "count", ++heard)
            compare(responseSpy.signalArguments[heard - 1][1], status)
            return responseSpy.signalArguments[heard - 1][2]
        }
        const places = () => ask("listLocations")[2].map(l => l.id)

        compare(ask("addLocation", {})[1], "ok")
        compare(RomsManage.mockOpenAction(), { action: "add-location", ids: [] })
        for (const word of ["unavailable", "read-only", "not-found", "no-app"])
            verify(!RomsManage.mockAnswer(word), "an add does not say " + word)
        compare(answered("ok"), "")
        compare(places(), ["internal", drive])

        compare(ask("move", { ids: [alpha] }, drive, {})[1], "ok")
        compare(RomsManage.mockOpenAction(), { action: "move", ids: [], filter: { ids: [alpha] }, location: drive })
        verify(!RomsManage.mockAnswer("no-app"))
        const job = answered("ok")
        const jobs = ask("listJobs")[2]
        compare(jobs.map(j => [j.id, j.kind, j.location, j.state]), [[job, "rom-move", drive, "running"]])
        compare(ask("move", {}, "internal", {})[1], "ok")
        compare(answered("ok"), "", "all of it is there already")
        compare(ask("move", {}, drive, {})[1], "ok")
        compare(answered("read-only"), "")

        verify(RomsManage.mockFire("drive-location", { state: "present", ids: [alpha] }))
        compare(ask("removeLocation", drive, {})[1], "ok")
        compare(RomsManage.mockOpenAction(), { action: "remove-location", ids: [], location: drive })
        verify(!RomsManage.mockAnswer("unavailable"))
        compare(answered("ok"), "")
        compare(places(), ["internal"])
        compare(ask("listEntries", { ids: [alpha] }, 0, 1)[2], [], "its games left the collection")

        // As on a console and in ruya-platform-mock: a place that is not there can't be "ok", and the request waits.
        for (const call of [["move", {}, "f".repeat(32), {}], ["move", {}, drive, {}], ["removeLocation", drive, {}]]) {
            compare(ask(...call)[1], "ok")
            verify(!RomsManage.mockAnswer("ok"), "there is no such location")
            verify(RomsManage.mockOpenRequest() !== "")
            compare(answered("not-found"), "")
        }
    }

    // Play (RUY-1416): a request of any admitted non-guest, a standard profile's included; the shell is shown "play" with
    // the one entry id, its answer reaches the app with no job, and the collection stays as it is (the shell starts the game).
    function test_a_play_is_a_request_of_a_standard_profile() {
        registerConnection()
        verify(RomsManage.mockRole("standard"))
        compare(ask("play", "nope")[1], "invalid-argument", "an entry id is 32 hex digits")
        compare(RomsManage.mockOpenRequest(), "", "nothing opened")
        const r = ask("play", alpha)
        compare(r[1], "ok")
        compare(r[2], RomsManage.mockOpenRequest())
        compare(RomsManage.mockOpenAction(), { action: "play", ids: [alpha] })
        compare(ask("play", beta)[1], "busy", "one request per instance")
        compare(ask("deleteEntries", [alpha])[1], "not-allowed", "Delete stays an admin's")
        verify(RomsManage.mockAnswer("not-found"))
        tryCompare(responseSpy, "count", 1)
        const response = responseSpy.signalArguments[0]
        compare([response[0], response[1], response[2]], [r[2], "not-found", ""])
        compare(ask("play", alpha)[1], "ok", "free again once answered")
        verify(RomsManage.mockAnswer("ok"))
        tryCompare(responseSpy, "count", 2)
        compare(responseSpy.signalArguments[1][2], "", "no job for a play")
        compare(entriesSpy.count, 0, "the collection is unchanged")
        compare(ask("listEntries", {}, 0, 100)[2].length, 5)
    }

    // RUY-1817 (ADR-048 A17.4, A31): a game has its system's apps and its own ports, so it can have an app that its
    // system lacks; the system's default never is a port, and is chosen only when a player chose it.
    function test_a_game_may_have_an_app_its_system_lacks() {
        const told = () => [ask("hasApp", alpha), ask("defaultApp", "nes")].map(r => r.slice(1))
        compare(told(), [["ok", true], ["ok", "Mock Emulator", false, true]], "at start")
        verify(RomsManage.mockSetApps("system:nes", []))
        compare(told(), [["ok", false], ["ok", "", false, false]], "no app")
        verify(RomsManage.mockSetApps("rom:" + alpha, ["A Port"]))
        compare(told(), [["ok", true], ["ok", "", false, false]], "a port of this game")
        compare(ask("hasApp", dump)[2], false, "another game of the system has no port")
        verify(RomsManage.mockSetApps("system:nes", ["One", "Two"]))
        compare(ask("defaultApp", "nes").slice(2), ["", false, true], "two and none chosen")
        verify(RomsManage.mockSetApps("system:nes", ["One", "Two"], "Two"))
        compare(ask("defaultApp", "nes").slice(2), ["Two", true, true])

        compare(ask("hasApp", "nope")[1], "invalid-argument")
        compare(ask("hasApp", "f".repeat(32))[1], "not-found")
        compare(ask("hasApp", mystery)[1], "not-found", "the Library lists no entry that needs a system")
        compare(ask("defaultApp", "nonsense")[1], "invalid-argument")
        RomsManage.mockFail("HasApp", "failed")
        RomsManage.mockFail("DefaultApp", "failed")
        compare(told(), [["failed", false], ["failed", "", false, false]])
        for (const [item, chosen] of [["system:nonsense", ""], ["nes", ""], ["rom:nope", ""], ["system:nes", "Three"], ["rom:" + alpha, "One"]])
            verify(!RomsManage.mockSetApps(item, ["One"], chosen), item + " " + chosen)
    }

    // ChooseDefaultApp is any admitted non-guest's request: the shell is shown the system, and an "ok" is a choice
    // that defaultApp then tells; Back changes nothing.
    function test_choosing_a_default_app_is_a_request() {
        registerConnection()
        verify(RomsManage.mockRole("standard"))
        verify(RomsManage.mockSetApps("system:nes", ["One", "Two"]))
        compare(ask("chooseDefaultApp", "nonsense")[1], "invalid-argument")
        compare(RomsManage.mockOpenRequest(), "", "nothing opened")
        let heard = 0
        for (const [answer, name, chosen] of [["cancelled", "", false], ["ok", "One", true], ["ok", "Two", true]]) {
            const r = ask("chooseDefaultApp", "nes")
            compare(r.slice(1), ["ok", RomsManage.mockOpenRequest()])
            compare(RomsManage.mockOpenAction(), { action: "choose-default-app", ids: [], system: "nes" })
            compare(ask("play", alpha)[1], "busy", "one request per instance")
            verify(RomsManage.mockAnswer(answer))
            tryCompare(responseSpy, "count", ++heard)
            const response = responseSpy.signalArguments[heard - 1]
            compare([response[0], response[1], response[2]], [r[2], answer, ""])
            compare(ask("defaultApp", "nes").slice(2), [name, chosen, true])
        }
    }

    // StartImport ok: the response carries the job (the drive is read first), which ListJobs and JobChanged follow;
    // CancelJob ends it.
    function test_an_import_job_is_followed_and_cancelled() {
        registerConnection()
        ask("startImport", {})
        verify(RomsManage.mockAnswer("ok"))
        tryCompare(responseSpy, "count", 1)
        const job = responseSpy.signalArguments[0][2]
        verify(/^[0-9a-f]{32}$/.test(job), job)
        tryCompare(jobSpy, "count", 1)
        compare(jobSpy.signalArguments[0][0].id, job)
        compare(jobSpy.signalArguments[0][0].kind, "rom-import")
        verify(jobSpy.signalArguments[0][0].mine)
        const jobs = ask("listJobs")[2]
        compare(jobs.length, 1)
        compare(Object.keys(jobs[0]).sort(), ["added", "bytes_added", "bytes_done", "bytes_moved", "bytes_total", "duplicates", "eta_s", "finished", "id", "kind",
                                              "location", "mine", "moved", "not_games", "percent", "phase", "problems", "rate_bps", "reason", "started",
                                              "state", "status", "title"])
        compare([jobs[0].bytes_added, jobs[0].bytes_moved, jobs[0].moved], [0, 0, 0])
        compare([jobs[0].added, jobs[0].duplicates, jobs[0].not_games, jobs[0].problems], [0, 0, 0, 0], "counted once it finished")
        compare([jobs[0].phase, jobs[0].location], ["scan", "internal"])
        compare(ask("cancelJob", job)[1], "ok")
        tryCompare(jobSpy, "count", 2)
        compare(jobSpy.signalArguments[1][0].state, "finished")
        compare(jobSpy.signalArguments[1][0].status, "cancelled")
        verify(RomsManage.mockFire("job-changed", { id: job, kind: "rom-import", state: "finished", status: "ok", mine: true,
                                                    added: 3, bytes_added: 5200000000, duplicates: 1, not_games: 4, problems: 2, file: "a.nes" }))
        tryCompare(jobSpy, "count", 3)
        const done = jobSpy.signalArguments[2][0]
        compare(done.bytes_added, 5200000000, "over 32 bits")
        compare([done.added, done.duplicates, done.not_games, done.problems], [3, 1, 4, 2])
        verify(!("file" in done), "counts only")
        compare(ask("cancelJob", "elsewhere")[1], "not-found")
        compare(ask("cancelJob", "")[1], "invalid-argument")
    }

    // While the files are copied from the drive CancelJob still ends the job (RUY-1877: the phase says so now).
    function test_a_cancel_while_copying_ends_the_job() {
        registerConnection()
        verify(RomsManage.mockFire("job-changed", { id: "c1", kind: "rom-import", state: "running", phase: "copy", mine: true }))
        tryCompare(jobSpy, "count", 1)
        compare(ask("cancelJob", "c1")[1], "ok")
        tryCompare(jobSpy, "count", 2)
        const ended = jobSpy.signalArguments[1][0]
        compare([ended.state, ended.status], ["finished", "cancelled"])
    }

    // Once its games are added CancelJob answers "ok" and the job goes on.
    function test_a_cancel_while_adding_changes_nothing() {
        registerConnection()
        verify(RomsManage.mockFire("job-changed", { id: "c1", kind: "rom-import", state: "running", phase: "add", mine: true }))
        tryCompare(jobSpy, "count", 1)
        compare(ask("cancelJob", "c1")[1], "ok")
        compare(ask("listJobs")[2][0].state, "running")
        compare(jobSpy.count, 1, "nothing changed, nothing announced")
    }

    function test_a_non_admin_cancels_only_its_own_jobs() {
        verify(RomsManage.mockFire("job-changed", { id: "theirs", kind: "rom-import", state: "running", mine: false }))
        verify(RomsManage.mockFire("job-changed", { id: "ours", kind: "rom-import", state: "running", mine: true, path: "/x" }))
        compare(Object.keys(ask("listJobs")[2][1]).indexOf("path"), -1, "a key the record table does not name never reaches QML")
        verify(RomsManage.mockRole("standard"))
        compare(ask("cancelJob", "theirs")[1], "not-allowed")
        compare(ask("cancelJob", "ours")[1], "ok")
    }

    // A signal arrives only at a registered connection that passes the gate when it is sent.
    function test_signals_need_register_and_the_gate() {
        verify(RomsManage.mockFire("import-available", true))
        compare(ask("importAvailable")[2], true)
        compare(driveSpy.count, 0, "not registered: no signal")
        registerConnection()
        verify(RomsManage.mockFire("import-available", false))
        tryCompare(driveSpy, "count", 1)
        compare(driveSpy.signalArguments[0][0], false)
        verify(RomsManage.mockRole("guest"))
        verify(RomsManage.mockFire("locations-changed"))
        verify(RomsManage.mockRole("admin"))
        verify(RomsManage.mockFire("import-available", true))
        tryCompare(driveSpy, "count", 2)
        compare(locationsSpy.count, 0, "the guest's LocationsChanged was never sent")
    }

    // RUY-2235: the mock's location on a drive, as GameData1 has it: after "internal" with its own counts, its entries
    // listed while it is away, and LocationsChanged for each change.
    function test_a_location_on_a_drive_comes_and_goes() {
        registerConnection()
        const inside = ask("listLocations")[2]
        compare(inside.length, 1)
        const seen = (state, present, readOnly) => {
            verify(RomsManage.mockFire("drive-location", { state: state, ids: [alpha, mystery] }))
            const all = ask("listLocations")[2]
            compare(all.length, 2, state)
            compare(all[0].entries, inside[0].entries - 1)
            compare(all[0].needs_system, 0)
            const drive = all[1]
            compare([drive.kind, drive.entries, drive.needs_system], ["drive", 1, 1])
            compare([drive.present, drive.read_only], [present, readOnly], state)
            compare(drive.free > 0, present && !readOnly)
            compare(all[0].bytes + drive.bytes, inside[0].bytes)
            const there = ask("listEntries", { location: drive.id }, 0, 10)[2]
            compare(there.map(e => e.id).sort(), [alpha, mystery])
            verify(there.every(e => e.available === present), state)
        }
        seen("present", true, false)
        tryCompare(locationsSpy, "count", 1)
        compare(entriesSpy.count, 1, "the two entries changed their location")
        seen("read-only", true, true)
        seen("absent", false, false)
        verify(RomsManage.mockFire("drive-location", { state: "none" }))
        tryCompare(locationsSpy, "count", 4)
        compare(entriesSpy.count, 3, "away they can't be opened, and then they are inside")
        compare(ask("listLocations")[2], inside)
        compare(ask("listEntries", { ids: [alpha] }, 0, 1)[2][0].available, true)
        verify(!RomsManage.mockFire("drive-location", { state: "gone" }))
    }

    // RUY-2298: several drives, each with its own name and free space; what a "drive-location" leaves out stays as it was.
    function test_several_drives_and_a_move_that_ends() {
        registerConnection()
        const [one, two] = ["a".repeat(32), "b".repeat(32)]
        const drives = () => ask("listLocations")[2].slice(1).map(l => [l.id, l.name, l.present, l.free, l.entries])
        verify(RomsManage.mockFire("drive-location", { id: one, name: "SANDISK", free: 44500000000, state: "present", ids: [alpha] }))
        verify(RomsManage.mockFire("drive-location", { id: two, name: "Family disk", state: "present" }))
        compare(drives(), [[one, "SANDISK", true, 44500000000, 1], [two, "Family disk", true, 68719476736, 0]])
        verify(RomsManage.mockFire("drive-location", { id: one, state: "absent" }))
        compare(drives()[0], [one, "SANDISK", false, 0, 1])
        verify(RomsManage.mockFire("drive-location", { id: one, state: "present" }))
        compare(drives()[0], [one, "SANDISK", true, 44500000000, 1])
        verify(!RomsManage.mockFire("drive-location", { id: "nope", state: "present" }))

        compare(ask("move", { location: one }, two, {})[1], "ok")
        verify(RomsManage.mockAnswer("ok"))
        const job = ask("listJobs")[2][0]
        compare([job.title, job.location], ["Family disk", two])
        compare(drives().map(d => d[4]), [1, 0], "it runs")
        verify(RomsManage.mockFire("job-changed", Object.assign({}, job, { state: "finished", status: "ok", moved: 1 })))
        compare(drives().map(d => d[4]), [0, 1], "it ended: the game is at its new place")

        compare(ask("removeLocation", two, {})[1], "ok")
        verify(RomsManage.mockAnswer("ok"))
        compare(drives().map(d => d[0]), [one], "only that one goes")
    }

    function test_entries_changed_carries_at_most_500_ids() {
        registerConnection()
        verify(RomsManage.mockFire("entries-changed", { added: [alpha], removed: [], changed: ["not-an-id"] }))
        tryCompare(entriesSpy, "count", 1)
        compare(entriesSpy.signalArguments[0][0], [alpha])
        compare(entriesSpy.signalArguments[0][2], [], "only entry ids")
        let many = []
        for (let i = 0; i < 501; ++i)
            many.push(i.toString(16).padStart(32, "0"))
        verify(RomsManage.mockFire("entries-changed", { added: many, removed: [], changed: [] }))
        tryCompare(entriesSpy, "count", 2)
        compare(entriesSpy.signalArguments[1][0], [], "more than 500: all three empty, list again")
    }

    function test_settings_and_locations() {
        compare(ask("getSettings")[2], { artwork: true })
        compare(ask("setSetting", "artwork", false)[1], "ok")
        compare(ask("getSettings")[2], { artwork: false })
        compare(ask("setSetting", "artwork", "no")[1], "invalid-argument")
        compare(ask("setSetting", "theme", true)[1], "invalid-argument")
        const l = ask("listLocations")[2]
        compare(l.length, 1)
        compare(l[0].id, "internal")
        compare(l[0].entries, 4, "the games: the entries that have a system")
        compare(l[0].needs_system, 1, "the entry that needs one is counted apart (A20 point 8)")
        compare(Object.keys(l[0]).sort(), ["bytes", "entries", "free", "id", "kind", "name", "needs_system", "present", "read_only"])
        compare(l[0].read_only, false, "the console's own collection can be written")
        ignoreWarning(/mockFire: no RomsManage event "drive"/)
        verify(!RomsManage.mockFire("drive", true))
    }

    // mockClear() (RUY-1408): a first run's empty library, so an app's tests reach its empty states; the
    // systems stay (they come from the systems file), a registered connection hears the removed ids, and
    // mockReset() brings the five entries back.
    function test_mock_clear_empties_the_collection() {
        registerConnection()
        RomsManage.mockClear()
        compare(ask("listEntries", {}, 0, 100)[2].length, 0, "no entry left")
        const systems = ask("listSystems")[2]
        compare(systems.map(s => s.id), ["nes", "megadrive", "psx"])
        compare(systems.map(s => s.entries), [0, 0, 0])
        compare(systems.map(s => s.bytes), [0, 0, 0])
        compare(ask("listLocations")[2][0].entries, 0)
        compare(ask("listLocations")[2][0].needs_system, 0)
        tryCompare(entriesSpy, "count", 1)
        compare(entriesSpy.signalArguments[0][0], [])
        compare(entriesSpy.signalArguments[0][1].slice().sort(), [alpha, beta, gamma, dump, mystery].sort())
        compare(entriesSpy.signalArguments[0][2], [])
        RomsManage.mockClear()
        // The reply is queued after any signal the second clear would have sent.
        compare(ask("listEntries", {}, 0, 100)[2].length, 0)
        compare(entriesSpy.count, 1, "an empty collection removes nothing more")
        RomsManage.mockReset()
        compare(ask("listEntries", {}, 0, 100)[2].length, 5, "mockReset brings the five entries back")
    }

    // mockClear() of a library over the contract's 500 ids (RUY-1846): EntriesChanged says "list again", all
    // three lists empty, as mockPut() does.
    function test_mock_clear_of_more_than_500_entries_says_list_again() {
        registerConnection()
        const many = []
        for (let i = 0; i < 501; ++i)
            many.push({ id: String(i).padStart(32, "0"), title: "Bulk " + i, system: "nes" })
        RomsManage.mockPut(many)
        tryCompare(entriesSpy, "count", 1)
        RomsManage.mockClear()
        tryCompare(entriesSpy, "count", 2)
        compare([0, 1, 2].map(i => entriesSpy.signalArguments[1][i].length), [0, 0, 0], "list again")
        compare(ask("listEntries", {}, 0, 500)[2].length, 0, "and the collection is empty")
    }

    // mockPut() and mockRemove() (RUY-1409): a library of any size and an incomplete set for an app's tests; a
    // registered connection hears the added, changed and removed ids as the door sends them.
    function test_mock_put_and_remove_edit_the_collection() {
        registerConnection()
        const fresh = "f6000000000000000000000000000006"
        RomsManage.mockPut([{ id: fresh, title: "Zeta Zone", system: "psx", discs: 2, available: false }])
        const entry = ask("listEntries", { system: "psx" }, 0, 100)[2].find(e => e.id === fresh)
        verify(entry, "the new entry is listed")
        compare(entry.title, "Zeta Zone")
        compare(entry.discs, 2)
        compare(entry.available, false)
        compare(entry.identified, true, "a new entry starts identified")
        compare(entry.members.length, 1, "and with one file")
        tryCompare(entriesSpy, "count", 1)
        compare(entriesSpy.signalArguments[0][0], [fresh])
        compare(entriesSpy.signalArguments[0][2], [])

        RomsManage.mockPut([{ id: fresh, available: true }, { id: "not an id" }])
        tryCompare(entriesSpy, "count", 2)
        compare(entriesSpy.signalArguments[1][0], [])
        compare(entriesSpy.signalArguments[1][2], [fresh], "a known id is changed, an invalid one ignored")
        const changed = ask("listEntries", { ids: [fresh] }, 0, 10)[2][0]
        compare(changed.available, true)
        compare(changed.title, "Zeta Zone", "what the record does not name is kept")

        RomsManage.mockRemove([fresh, beta, "0".repeat(32)])
        tryCompare(entriesSpy, "count", 3)
        compare(entriesSpy.signalArguments[2][1].slice().sort(), [beta, fresh].sort())
        compare(ask("listEntries", {}, 0, 100)[2].length, 4)
        RomsManage.mockRemove(["0".repeat(32)])
        compare(ask("listEntries", {}, 0, 100)[2].length, 4)
        compare(entriesSpy.count, 3, "an unknown id removes nothing and says nothing")

        // More than 500 named: "list again", all three empty.
        const many = []
        for (let i = 0; i < 501; ++i)
            many.push({ id: String(i).padStart(32, "0"), title: "Bulk " + i, system: "nes" })
        RomsManage.mockPut(many)
        tryCompare(entriesSpy, "count", 4)
        compare([0, 1, 2].map(i => entriesSpy.signalArguments[3][i].length), [0, 0, 0])
        compare(ask("listEntries", { system: "nes" }, 0, 500)[2].length, 500, "a page is 500")
        compare(ask("listEntries", { system: "nes" }, 500, 500)[2].length, 3, "and the rest is the next page")
    }
}
