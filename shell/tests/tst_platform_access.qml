import QtQuick
import QtTest
import RuyaShell

// RUY-1737: the shell's side of the ROM door's requests (ADR-048 A11.3), on the mock backends:
// AccessRequested and AccessClosed, ListAccessRequests read back, AnswerAccess and its statuses.
// A request of another profile is cancelled at once and never shown.
// Mock profiles: p1 Player One (admin, PIN 1234), p2 Ada (standard, no PIN), p3 Sam (guest role).
Item {
    id: host
    width: 320
    height: 240

    SignalSpy { id: answeredSpy; target: Platform; signalName: "accessAnswered" }
    SignalSpy { id: limitSpy; target: Platform; signalName: "limitReached" }
    SignalSpy { id: changedSpy; target: Platform; signalName: "accessRequestChanged" }

    TestCase {
        id: tc
        name: "PlatformAccess"
        when: windowShown

        readonly property string app: "org.example.Emu"
        readonly property string s1: "0123456789abcdef0123456789abcdef01234567"
        readonly property string s2: "fedcba9876543210fedcba9876543210fedcba98"
        readonly property string e1: "00000000000000000000000000000001"
        readonly property string e2: "00000000000000000000000000000002"

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            // First the facade's queues: locking cancels every request still queued (its reply would
            // reach the next test's spy), so nothing may be queued when the profiles are reset.
            Platform.mockReset()
            GameData.mockReset()
            Profiles.resetMockForTests("seeded")
            tryVerify(() => Profiles.profiles.length === 3)
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            Platform.accessWaiting   // creates the singleton before anybody signs in
            tryVerify(() => Platform.mockPendingReplies() === 0)
            answeredSpy.clear()
            limitSpy.clear()
            changedSpy.clear()
        }

        function signIn(id, pin) {
            Profiles.switchTo(id, pin)
            tryCompare(Profiles, "activeProfile", id)
        }

        // A request of `profile`'s app; announced to the shell unless `silent`.
        function access(profile, scope, args, silent) {
            return Platform.mockAccessRequest(profile, app, scope, args, !silent)
        }

        function pick(profile, silent) {
            return access(profile, "pick", { system: "snes", several: false }, silent)
        }

        function waitCurrent(request) {
            tryVerify(() => Platform.accessRequest.request === request)
        }

        function noCurrent() {
            return Object.keys(Platform.accessRequest).length === 0
        }

        // The answers were sent and the service's replies are in (a reply landing in the next test
        // would reach its spy).
        function waitAnswers(count) {
            tryVerify(() => Platform.mockAccessAnswers().length === count)
            tryCompare(answeredSpy, "count", count)
        }

        // The answer at `index`: { request, choice, ids, result }.
        function answer(index) {
            return Platform.mockAccessAnswers()[index]
        }

        function test_each_scope_becomes_the_current_request_with_its_args_data() {
            return [
                { tag: "pick", scope: "pick", args: { system: "snes", several: true },
                  system: "snes", several: true, sha1s: [] },
                { tag: "hash", scope: "hash", args: { system: "snes", sha1s: [s1, s2] },
                  system: "snes", several: false, sha1s: [s1, s2] },
                { tag: "system", scope: "system", args: { system: "psx" }, system: "psx", several: false, sha1s: [] },
                { tag: "all", scope: "all", args: {}, system: "", several: false, sha1s: [] }
            ]
        }

        function test_each_scope_becomes_the_current_request_with_its_args(data) {
            signIn("p1", "1234")
            const id = access("p1", data.scope, data.args, false)
            waitCurrent(id)
            const r = Platform.accessRequest
            compare(r.app, app)
            compare(r.profile, "p1")
            compare(r.scope, data.scope)
            compare(r.system, data.system)
            compare(r.several, data.several)
            compare(JSON.stringify(r.sha1s), JSON.stringify(data.sha1s))
            compare(Object.keys(r.args).length, Object.keys(data.args).length)
            for (const key of Object.keys(data.args))   // a map's keys come sorted, not as written
                compare(JSON.stringify(r.args[key]), JSON.stringify(data.args[key]), key)
            verify(r.seq > 0)
            compare(Platform.accessWaiting, 0)
            compare(Platform.mockAccessAnswers().length, 0, "nothing is answered before the player decides")
        }

        // The role is not part of the check: a guest asks for itself.
        function test_a_guest_profiles_own_request_is_shown() {
            signIn("p3", "")
            const id = pick("p3", false)
            waitCurrent(id)
            compare(Platform.accessRequest.profile, "p3")
        }

        // A security filter is not the card's job: the request of another profile never shows.
        function test_another_profiles_request_is_cancelled_and_never_current() {
            signIn("p1", "1234")
            const id = pick("p2", false)
            waitAnswers(1)
            compare(answer(0).request, id)
            compare(answer(0).choice, "cancel")
            compare(answer(0).ids.length, 0)
            compare(answer(0).result, "ok")
            verify(noCurrent())
            compare(changedSpy.count, 0, "it was never the current request")
            compare(limitSpy.count, 0)
        }

        function test_a_request_while_nobody_is_signed_in_is_cancelled() {
            const id = pick("p1", false)
            waitAnswers(1)
            compare(answer(0).request, id)
            compare(answer(0).choice, "cancel")
            verify(noCurrent())
        }

        // A switch freezes the old profile's apps, it does not end them: their request is cancelled at
        // once, and the new profile's request that was waiting becomes current.
        function test_a_switch_cancels_the_profile_that_left_and_shows_the_next() {
            signIn("p1", "1234")
            const first = pick("p1", false)
            waitCurrent(first)
            const second = pick("p2", true)   // waits at the service for p2
            signIn("p2")
            tryVerify(() => Platform.accessRequest.request === second)
            waitAnswers(1)
            compare(answer(0).request, first)
            compare(answer(0).choice, "cancel")
            compare(Platform.accessRequest.profile, "p2")
            compare(Platform.accessWaiting, 0)
            compare(Platform.mockAccessAnswers().length, 1, "the new profile's request is not answered")
        }

        function test_locking_cancels_the_waiting_requests() {
            signIn("p1", "1234")
            const first = pick("p1", false)
            const second = access("p1", "all", {}, false)
            waitCurrent(first)
            tryCompare(Platform, "accessWaiting", 1)
            Profiles.lock()
            waitAnswers(2)
            compare(answer(0).choice, "cancel")
            compare(answer(1).choice, "cancel")
            tryVerify(() => noCurrent())
            compare(Platform.accessWaiting, 0)
        }

        // The request whose answer is on its way is not cancelled a second time by the switch.
        function test_a_switch_does_not_answer_a_request_twice() {
            signIn("p1", "1234")
            const id = pick("p1", false)
            waitCurrent(id)
            Platform.answerAccess("once", [e1])
            signIn("p2")
            waitAnswers(1)
            compare(answer(0).choice, "once")
            compare(Platform.mockAccessAnswers().length, 1)
        }

        function test_a_closed_request_goes_quietly() {
            signIn("p1", "1234")
            const id = pick("p1", false)
            waitCurrent(id)
            Platform.mockCloseRequest(id)
            tryVerify(() => noCurrent())
            compare(Platform.mockAccessAnswers().length, 0, "the app is not answered: the service ended it")
            compare(answeredSpy.count, 0)
            Platform.answerAccess("cancel")
            compare(Platform.mockAccessAnswers().length, 0, "nothing to answer")
        }

        // The service forgot the request before the shell was told (AccessClosed is on its way): the
        // answer is refused with invalid-argument and the request is dropped, quietly.
        function test_an_answer_the_service_refuses_drops_the_request_quietly() {
            signIn("p1", "1234")
            const id = pick("p1", false)
            waitCurrent(id)
            Platform.mockCloseRequest(id, false)
            Platform.answerAccess("once", [e1])
            tryCompare(answeredSpy, "count", 1)
            compare(answeredSpy.signalArguments[0][0], id)
            compare(answeredSpy.signalArguments[0][1], "once")
            compare(answeredSpy.signalArguments[0][2], "invalid-argument")
            verify(noCurrent())
            compare(limitSpy.count, 0)
        }

        function test_two_requests_queue_oldest_first() {
            signIn("p1", "1234")
            const first = pick("p1", false)
            const second = access("p1", "system", { system: "psx" }, false)
            waitCurrent(first)
            tryCompare(Platform, "accessWaiting", 1)
            const firstSeq = Platform.accessRequest.seq
            Platform.answerAccess("cancel")
            waitCurrent(second)
            compare(Platform.accessWaiting, 0)
            verify(Platform.accessRequest.seq > firstSeq)
            compare(answer(0).request, first)
            Platform.answerAccess("deny")
            tryVerify(() => noCurrent())
            compare(answer(1).request, second)
            compare(answer(1).choice, "deny")
        }

        function test_a_request_read_back_when_the_shell_starts_is_queued() {
            signIn("p1", "1234")
            const id = pick("p1", true)   // made while the shell was not running
            verify(noCurrent())
            Platform.refreshRequests()
            waitCurrent(id)
        }

        function test_signing_in_reads_the_open_requests_back() {
            const id = pick("p1", true)
            verify(noCurrent())
            signIn("p1", "1234")
            waitCurrent(id)
        }

        // A request read back that is another profile's is cancelled like one that is heard.
        function test_a_foreign_request_read_back_is_cancelled() {
            const id = pick("p2", true)
            signIn("p1", "1234")
            waitAnswers(1)
            compare(answer(0).request, id)
            compare(answer(0).choice, "cancel")
            verify(noCurrent())
        }

        function test_a_request_heard_and_read_back_is_queued_once() {
            signIn("p1", "1234")
            const id = pick("p1", false)
            waitCurrent(id)
            Platform.refreshRequests()
            tryVerify(() => Platform.mockPendingReplies() === 0)
            compare(Platform.accessWaiting, 0)
            compare(Platform.accessRequest.request, id)
        }

        // A list read before the answer and landing after it still names the request: it must not
        // come back (each request is dealt with once).
        function test_a_late_list_does_not_bring_back_an_answered_request() {
            signIn("p1", "1234")
            const id = pick("p1", false)
            waitCurrent(id)
            Platform.mockRefreshRequestsDelayed(150)
            Platform.answerAccess("cancel")
            tryVerify(() => noCurrent())
            tryVerify(() => Platform.mockPendingReplies() === 0)
            verify(noCurrent(), "the late list did not queue it again")
            compare(Platform.mockAccessAnswers().length, 1)
        }

        function test_nothing_is_read_back_while_nobody_is_signed_in() {
            pick("p1", true)
            Platform.refreshRequests()
            compare(Platform.mockPendingReplies(), 0, "no ListAccessRequests without a profile")
            verify(noCurrent())
        }

        // The two kinds share the service's list: each queue takes its own records.
        function test_a_manager_record_is_not_a_rom_request() {
            signIn("p1", "1234")
            const manage = Platform.mockManageRequest("p1", "org.ruyaos.RomManager", "delete", { ids: [e1] }, true)
            const rom = pick("p1", true)
            Platform.refreshRequests()
            waitCurrent(rom)
            tryVerify(() => Platform.manageRequest.request === manage)
            compare(Platform.accessWaiting, 0)
            compare(Platform.manageWaiting, 0)
            compare(Platform.mockAccessAnswers().length, 0)
            compare(Platform.mockManageAnswers().length, 0)
        }

        function test_a_request_the_card_cannot_show_is_cancelled_data() {
            return [
                { tag: "unknown scope", scope: "play", args: { system: "snes" } },
                { tag: "pick without a system", scope: "pick", args: { several: false } },
                { tag: "system without a system", scope: "system", args: {} },
                { tag: "hash without sha1s", scope: "hash", args: { system: "snes", sha1s: [] } },
                { tag: "hash without a system", scope: "hash", args: { sha1s: [s1] } }
            ]
        }

        function test_a_request_the_card_cannot_show_is_cancelled(data) {
            signIn("p1", "1234")
            const id = access("p1", data.scope, data.args, false)
            waitAnswers(1)
            compare(answer(0).request, id)
            compare(answer(0).choice, "cancel")
            verify(noCurrent())
        }

        function test_every_choice_reaches_the_service_data() {
            return [{ tag: "always", choice: "always" }, { tag: "once", choice: "once" },
                    { tag: "deny", choice: "deny" }, { tag: "cancel", choice: "cancel" }]
        }

        function test_every_choice_reaches_the_service(data) {
            signIn("p1", "1234")
            const id = access("p1", "system", { system: "psx" }, false)
            waitCurrent(id)
            Platform.answerAccess(data.choice, [])
            waitAnswers(1)
            compare(answer(0).request, id)
            compare(answer(0).choice, data.choice)
            compare(answer(0).result, "ok")
            compare(answeredSpy.signalArguments[0][1], data.choice)
            compare(answeredSpy.signalArguments[0][2], "ok")
            tryVerify(() => noCurrent())
        }

        function test_a_choice_the_service_does_not_know_is_refused() {
            signIn("p1", "1234")
            const id = pick("p1", false)
            waitCurrent(id)
            ignoreWarning(new RegExp("AnswerAccess of an unknown choice"))
            Platform.answerAccess("allow-everything", [])
            compare(Platform.mockAccessAnswers().length, 0)
            compare(Platform.accessRequest.request, id, "the request is still the player's")
        }

        function test_nothing_is_answered_without_a_request() {
            signIn("p1", "1234")
            Platform.answerAccess("cancel")
            compare(Platform.mockAccessAnswers().length, 0)
        }

        function test_each_id_is_answered_once_and_so_is_the_request() {
            signIn("p1", "1234")
            const id = access("p1", "hash", { system: "snes", sha1s: [s1, s2] }, false)
            waitCurrent(id)
            Platform.answerAccess("once", [e1, e2, e1])
            Platform.answerAccess("deny", [])
            Platform.answerAccess("cancel")
            tryCompare(answeredSpy, "count", 1)
            compare(Platform.mockAccessAnswers().length, 1, "a second answer of the same request does nothing")
            compare(JSON.stringify(answer(0).ids), JSON.stringify([e1, e2]))
            compare(answer(0).choice, "once")
            tryVerify(() => noCurrent())
        }

        // The service could not do it (GameData1 did not answer) and keeps the request open: it stays
        // the current one, the failure is reported, and the player may answer again.
        function test_failed_keeps_the_request_and_it_can_be_answered_again() {
            signIn("p1", "1234")
            const id = pick("p1", false)
            waitCurrent(id)
            Platform.mockAccessFault("failed")
            Platform.answerAccess("once", [e1])
            waitAnswers(1)
            compare(answeredSpy.signalArguments[0][2], "failed")
            compare(Platform.accessRequest.request, id, "the request stays")
            compare(limitSpy.count, 0)
            Platform.mockAccessFault("")
            Platform.answerAccess("once", [e1])
            waitAnswers(2)
            compare(answeredSpy.signalArguments[1][2], "ok")
            compare(answer(1).ids[0], e1)
            tryVerify(() => noCurrent())
        }

        // The "failed" reply of an answer can come after a profile switch (the switch skipped the
        // request: its answer was on its way). The request is then another profile's: it is taken
        // out and cancelled, never left current for the new profile's player to answer.
        function test_a_failed_reply_after_a_switch_cancels_the_request_of_the_profile_that_left() {
            signIn("p1", "1234")
            const id = pick("p1", false)
            waitCurrent(id)
            Platform.mockAccessFault("failed")
            Profiles.switchTo("p2", "")
            Platform.answerAccess("once", [e1])
            tryCompare(Profiles, "activeProfile", "p2")
            waitAnswers(2)
            compare(answer(0).request, id)
            compare(answer(0).choice, "once")
            compare(answer(1).request, id)
            compare(answer(1).choice, "cancel")
            compare(answer(1).ids.length, 0)
            verify(noCurrent(), "p1's request is not p2's to answer")
            Platform.answerAccess("always", [])
            compare(Platform.mockAccessAnswers().length, 2, "nothing is left to answer")
        }

        // A "failed" the shell got for its own cancel (a request of another profile) is retried by the
        // next read-back, not left open for its 600 s.
        function test_a_failed_cancel_of_a_foreign_request_is_retried_at_the_next_read_back() {
            signIn("p1", "1234")
            Platform.mockAccessFault("failed")
            const id = pick("p2", true)
            Platform.refreshRequests()
            waitAnswers(1)
            compare(answeredSpy.signalArguments[0][2], "failed")
            Platform.mockAccessFault("")
            Platform.refreshRequests()
            waitAnswers(2)
            compare(answer(1).request, id)
            compare(answer(1).result, "ok")
            verify(noCurrent())
        }

        // An "always" the store could not keep counted only this time: the request is over, the facade
        // says so once, for the app that asked.
        function test_limit_reached_is_signalled_once_and_ends_the_request() {
            signIn("p1", "1234")
            const id = access("p1", "system", { system: "psx" }, false)
            waitCurrent(id)
            Platform.mockAccessFault("limit-reached")
            Platform.answerAccess("always", [])
            waitAnswers(1)
            tryCompare(limitSpy, "count", 1)
            compare(limitSpy.signalArguments[0][0], id)
            compare(limitSpy.signalArguments[0][1], app)
            compare(answeredSpy.signalArguments[0][1], "always")
            compare(answeredSpy.signalArguments[0][2], "limit-reached")
            tryVerify(() => noCurrent())
            Platform.answerAccess("always", [])
            Platform.refreshRequests()
            tryVerify(() => Platform.mockPendingReplies() === 0)
            compare(limitSpy.count, 1, "not again for the same request")
            compare(Platform.mockAccessAnswers().length, 1)
        }

        // The ids and the choice leave as the service reads them (D-Bus is not run off Linux: the
        // arguments are checked as the types QtDBus marshals).
        function test_the_answer_goes_out_as_the_service_reads_it() {
            compare(accessAnswerCheck, "")
        }
    }
}
