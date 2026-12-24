import QtQuick
import QtTest
import RuyaPlatform

// RuyaPlatform's SavesManage on its mock backend (RUY-2208): the mock answers as ruya-platform's saves door
// (services/ruya-platform/src/saves_manage.rs): the gate before the arguments, one of everything the Saves app shows,
// Keep and SetKept as jobs, the signals only after Lifecycle.Register. Status words reach the app unchanged.
TestCase {
    id: root
    name: "SavesManage"

    readonly property string racer: "5a000000000000000000000000000001"
    readonly property string quest: "5a000000000000000000000000000002"
    readonly property string block: "5a000000000000000000000000000003"
    readonly property string demo: "5a000000000000000000000000000004"
    readonly property string gone: "5a000000000000000000000000000005"
    readonly property string newer: "5b000000000000000000000000000003"
    readonly property string missing: "ffffffffffffffffffffffffffffffff"

    SignalSpy {
        id: gamesSpy
        target: SavesManage
        signalName: "gamesChanged"
    }
    SignalSpy {
        id: jobSpy
        target: SavesManage
        signalName: "jobChanged"
    }

    // Calls SavesManage.<method>(args...) and waits for its own <method>Finished: [call, status, outs...].
    function ask(method, ...args) {
        let reply = null
        let call = -1
        const done = function() {
            if (arguments[0] === call)
                reply = Array.prototype.slice.call(arguments)
        }
        SavesManage[method + "Finished"].connect(done)
        call = SavesManage[method](...args)
        tryVerify(() => reply !== null, 2000, method + " answered")
        SavesManage[method + "Finished"].disconnect(done)
        return reply
    }

    // Every method with arguments that are fine, and with arguments that are not where it takes any.
    function goodCalls() {
        return [["listGames", 0, 500], ["listSlots", racer, 0, 10], ["listVersions", racer, 0, 10],
                ["listDamaged", "org.example.Block", 0, 10], ["listJobs"], ["keep", racer], ["setKept", newer, true]]
    }
    function badCalls() {
        return [["listGames", 0, 501], ["listSlots", "../x", 0, 10], ["listVersions", racer, 0, 501],
                ["listDamaged", "/etc", 0, 10], ["keep", "x"], ["setKept", "", true]]
    }

    function registerConnection() {
        let status = ""
        const done = (call, s) => status = s
        Lifecycle.registerInstanceFinished.connect(done)
        Lifecycle.registerInstance()
        tryVerify(() => status !== "")
        Lifecycle.registerInstanceFinished.disconnect(done)
        compare(status, "ok")
    }

    function init() {
        SavesManage.mockReset()
        Lifecycle.mockReset()
        gamesSpy.clear()
        jobSpy.clear()
    }

    function test_mock() {
        verify(SavesManage.mock)
    }

    function test_the_gate_comes_before_the_arguments() {
        for (const call of badCalls())
            compare(ask(...call)[1], "invalid-argument", call[0])
        SavesManage.mockAdmit(false)
        for (const call of goodCalls().concat(badCalls())) {
            const reply = ask(...call)
            compare(reply[1], "not-allowed", call[0])
            for (const value of reply.slice(2))
                verify(!value || (typeof value === "object" && Object.keys(value).length === 0), call[0] + " tells nothing")
        }
    }

    function test_one_call_opens_the_app() {
        const [, status, total, games, apps, summary] = ask("listGames", 0, 500)
        compare(status, "ok")
        compare(total, 5)
        compare(games.map(g => g.id), [racer, quest, block, demo, gone])
        compare([games[0].saves, games[0].states, games[0].versions], [3, 1, 3])
        verify(!("system" in games[0]), "no system: the key is absent")
        compare(games[1].system, "snes")
        verify(games[1].running)
        verify(games[2].block)
        verify(games[3].deleted)
        verify(games[3].deleted_until > games[3].changed)
        verify(!("deleted_until" in games[0]))
        verify(!games[4].installed)
        compare(apps.map(a => a.app_name), ["Block Town", "Pocket Emulator", undefined, "Turbo Racer"])
        compare(apps.map(a => a.full), [true, false, false, false])
        compare(apps[0].damaged, 1)
        verify(summary.known)
        const page = ask("listGames", 1, 2)
        compare([page[2], page[3].length, page[4].length], [5, 2, 4])
        // Neither the slots nor what the mock keeps beside a record reaches the app.
        verify(!("slots" in games[0]))
    }

    function test_slots_and_versions() {
        const slots = ask("listSlots", racer, 0, 500)[3]
        compare(slots.map(s => s.slot), ["slot1", "autosave", "slot2", "quick"])
        verify(slots[2].damaged)
        verify(!("title" in slots[2]) && !("saved_at" in slots[2]), "nothing more is known of it")
        verify(!("previous" in slots[0]), "a key of another record")
        compare(ask("listSlots", block, 0, 500).slice(1), ["ok", 0, []])
        const [, , total, versions] = ask("listVersions", racer, 0, 500)
        compare(total, 3)
        compare(versions[0].reason, "played")
        compare(versions[0].slots[0].title, "Turbo Racer")
        compare(versions[0].slots[0].previous, false)
        verify(!("picture" in versions[0].slots[0]), "a version's slot has its own keys")
        verify(!("game" in versions[0]) && !("app" in versions[0]))
        verify(versions[1].kept)
        verify(versions[2].newer && !("reason" in versions[2]))
        compare(versions[2].slots, [])
        const damaged = ask("listDamaged", "org.example.Block", 0, 500)[3]
        compare(damaged.length, 1)
        verify(damaged[0].damaged && !("reason" in damaged[0]) && !("time" in damaged[0]))
        compare(damaged[0].slots, [])
        for (const call of [["listSlots", missing, 0, 1], ["listVersions", missing, 0, 1], ["listDamaged", "org.example.Nobody", 0, 1],
                            ["keep", missing], ["setKept", missing, true]])
            compare(ask(...call)[1], "not-found", call[0])
    }

    function test_keep_and_undo() {
        registerConnection()
        const [, status, job] = ask("keep", racer)
        compare(status, "ok")
        tryCompare(jobSpy, "count", 2)
        tryCompare(gamesSpy, "count", 1)
        compare(gamesSpy.signalArguments[0][0], [racer])
        compare(jobSpy.signalArguments.map(a => a[0].state), ["queued", "finished"])
        const ended = jobSpy.signalArguments[1][0]
        compare([ended.id, ended.kind, ended.status, ended.title], [job, "keep", "ok", "Turbo Racer"])
        const made = () => ask("listVersions", racer, 0, 1)
        compare(made()[2], 4)
        compare([made()[3][0].id, made()[3][0].kept, made()[3][0].slots.length], [ended.version, true, 3])
        compare(ask("setKept", ended.version, false)[1], "ok")
        compare(made()[3][0].kept, false)
        // Nothing changed since: the same version is kept again.
        compare(ask("keep", racer)[1], "ok")
        compare([made()[2], made()[3][0].kept], [4, true])
        compare(ask("listJobs")[2].length, 3)
    }

    function test_what_cannot_be_kept() {
        compare(ask("keep", quest)[1], "running")
        compare(ask("keep", block)[1], "ok")
        compare(ask("setKept", newer, true)[1], "ok")
        compare(ask("setKept", ask("listDamaged", "org.example.Block", 0, 1)[3][0].id, true)[1], "ok")
        compare(ask("listJobs")[2].map(j => [j.status, j.reason]),
                [["failed", "no-space"], ["failed", "unsupported"], ["failed", "damaged"]])
    }

    // What passes or is rare, each as the contract shows it; a change says "read everything again".
    function test_states() {
        registerConnection()
        const open = () => ask("listGames", 0, 500)
        const racerApp = () => open()[4].find(a => a.app === "org.example.Racer")
        const last = () => ask("listJobs")[2].pop().reason
        const start = open()

        for (const [state, listing] of [["listing", true], ["unread", false]]) {
            gamesSpy.clear()
            verify(SavesManage.mockState(state, true))
            const [, status, total, games, apps, summary] = open()
            compare([status, total, games, apps], ["ok", 0, [], []], state)
            compare([summary.known, summary.listing, "limit" in summary], [false, listing, false], state)
            compare(ask("keep", racer)[1], "not-found", state)
            verify(SavesManage.mockState(state, false))
            verify(SavesManage.mockState(state, false))
            tryCompare(gamesSpy, "count", 2)
            compare(gamesSpy.signalArguments.map(a => a[0]), [[], []], state)
        }

        SavesManage.mockState("low-disk", true)
        verify(open()[5].low_disk && open()[5].known)
        SavesManage.mockState("low-disk", false)

        SavesManage.mockState("interrupted", true)
        verify(racerApp().interrupted)
        compare([ask("keep", racer)[1], ask("setKept", newer, true)[1]], ["interrupted", "interrupted"])
        SavesManage.mockState("interrupted", false)

        SavesManage.mockState("slots-not-listed", true)
        const untold = ask("listVersions", racer, 0, 500)[3]
        compare(untold.map(v => [v.slots.length, v.slots_not_listed]), [[0, true], [0, true], [0, false]])
        SavesManage.mockState("slots-not-listed", false)
        compare(ask("listVersions", racer, 0, 1)[3][0].slots.length, 1)

        SavesManage.mockState("versions-unknown", true)
        verify(racerApp().versions_unknown)
        for (const call of [["keep", racer], ["setKept", newer, false]]) {
            compare(ask(...call)[1], "ok")
            compare(last(), "too-many", call[0])
        }
        SavesManage.mockState("versions-unknown", false)

        compare(open().slice(1), start.slice(1))
        ignoreWarning(/no SavesManage state/)
        verify(!SavesManage.mockState("nonsense", true))
        SavesManage.mockState("low-disk", true)
        SavesManage.mockReset()
        verify(!open()[5].low_disk)
    }

    function test_signals_need_the_registration_and_the_gate() {
        verify(SavesManage.mockFire("games-changed", [racer]))
        registerConnection()
        verify(SavesManage.mockFire("games-changed", []))
        tryCompare(gamesSpy, "count", 1)
        compare(gamesSpy.signalArguments[0][0], [])
        SavesManage.mockAdmit(false)
        SavesManage.mockFire("job-changed", {id: "job-9"})
        SavesManage.mockAdmit(true)
        SavesManage.mockFire("job-changed", {id: "job-9", kind: "keep", folder: "/x"})
        tryCompare(jobSpy, "count", 1)
        compare(jobSpy.signalArguments[0][0], {id: "job-9", kind: "keep"})
        ignoreWarning(/no SavesManage event/)
        verify(!SavesManage.mockFire("nonsense"))
    }

    function test_scripted_answers() {
        SavesManage.mockFail("ListGames", "failed")
        compare(ask("listGames", 0, 10)[1], "failed")
        compare(ask("listGames", 0, 501)[1], "invalid-argument", "the door's own check comes first")
        SavesManage.mockFail("ListGames", "rate-limited")
        SavesManage.mockAdmit(false)
        compare(ask("listGames", 0, 501)[1], "rate-limited", "before the gate")
        SavesManage.mockReset()
        SavesManage.mockHold("ListJobs", true)
        let answered = false
        const done = () => answered = true
        SavesManage.listJobsFinished.connect(done)
        SavesManage.listJobs()
        compare(ask("listGames", 0, 1)[1], "ok")
        verify(!answered)
        SavesManage.mockHold("ListJobs", false)
        tryVerify(() => answered)
        SavesManage.listJobsFinished.disconnect(done)
        SavesManage.mockClear()
        compare(ask("listGames", 0, 10).slice(1, 5), ["ok", 0, [], []])
    }
}
