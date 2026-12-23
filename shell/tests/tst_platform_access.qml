import QtQuick
import QtTest
import RuyaShell

// RUY-1737: the shell's side of the ROM door's requests (ADR-048 A11.3), on the mock backends:
// AccessRequested and AccessClosed, ListAccessRequests read back, AnswerAccess and its statuses.
// A request of another profile is never shown and never answered: the service ends it (RUY-1720).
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
            // First the facade's queues and the mock's requests: locking closes every open request
            // (the mock follows the active profile as the service does, and its AccessClosed would
            // reach the next test), so nothing may be open when the profiles are reset.
            Platform.mockReset()
            GameData.mockReset()
            Profiles.resetMockForTests("seeded")
            tryVerify(() => Profiles.profiles.length === 3)
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            Platform.accessRequests   // creates the singleton before anybody signs in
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

        // The oldest request of each door ({} for none), how many wait behind it, and an answer to the oldest ROM
        // request by its id (RUY-1770: the facade lists the requests and every answer names one).
        function accessHead() { return Platform.accessRequests[0] ?? ({}) }
        function manageHead() { return Platform.manageRequests[0] ?? ({}) }
        function accessWaiting() { return Math.max(0, Platform.accessRequests.length - 1) }
        function manageWaiting() { return Math.max(0, Platform.manageRequests.length - 1) }
        function answerHead(choice, ids) { Platform.answerAccess(accessHead().request ?? "", choice, ids ?? []) }

        function waitCurrent(request) {
            tryVerify(() => accessHead().request === request)
        }

        function noCurrent() {
            return Object.keys(accessHead()).length === 0
        }

        // The current request ("" for none) right after the facade handled the active profile's
        // change that `step` makes, before the service's (the mock's) close can arrive: connected
        // after the facade's own handler, so it runs after it.
        function currentAtSwitch(step) {
            let seen = null
            const look = () => { if (seen === null) seen = accessHead().request || "" }
            Profiles.activeProfileChanged.connect(look)
            step()
            Profiles.activeProfileChanged.disconnect(look)
            return seen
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
            const r = accessHead()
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
            compare(accessWaiting(), 0)
            compare(Platform.mockAccessAnswers().length, 0, "nothing is answered before the player decides")
        }

        // The role is not part of the check: a guest asks for itself.
        function test_a_guest_profiles_own_request_is_shown() {
            signIn("p3", "")
            const id = pick("p3", false)
            waitCurrent(id)
            compare(accessHead().profile, "p3")
        }

        // A security filter is not the card's job: the request of another profile never shows, and
        // the shell does not answer it either (the service ends it; RUY-1720). The p1 request heard
        // after it proves it was dealt with (signals arrive in order).
        function test_another_profiles_request_is_neither_answered_nor_current() {
            signIn("p1", "1234")
            const id = pick("p2", false)
            const own = pick("p1", false)
            waitCurrent(own)
            compare(accessWaiting(), 0, "p2's request is not queued")
            compare(changedSpy.count, 1, "it was never the current request")
            tryVerify(() => Platform.mockPendingReplies() === 0)
            compare(Platform.mockAccessAnswers().length, 0, "nothing is answered")
            compare(limitSpy.count, 0)
        }

        // The service and the shell hear a sign-in at different moments: a request heard while the
        // shell still saw nobody signed in is not answered, so the sign-in's read-back shows it.
        function test_a_request_heard_before_the_sign_in_is_shown_at_the_sign_in() {
            const id = pick("p1", false)
            signIn("p1", "1234")
            waitCurrent(id)
            compare(accessWaiting(), 0)
            compare(Platform.mockAccessAnswers().length, 0, "nothing is answered")
        }

        // A switch freezes the old profile's apps, it does not end them: the service closes their
        // requests (AccessClosed "profile"), the shell answers none of them, and the new profile's
        // request that was waiting becomes current.
        function test_a_switch_drops_the_profile_that_left_and_shows_the_next() {
            signIn("p1", "1234")
            const first = pick("p1", false)
            waitCurrent(first)
            const second = pick("p2", true)   // waits at the service for p2
            const current = currentAtSwitch(() => signIn("p2"))
            compare(current, "", "p1's request left the queue at the switch, before the service's close")
            waitCurrent(second)
            compare(accessHead().profile, "p2")
            compare(accessWaiting(), 0)
            tryVerify(() => Platform.mockPendingReplies() === 0)
            compare(Platform.mockAccessAnswers().length, 0, "neither request is answered")
        }

        function test_locking_drops_the_waiting_requests_unanswered() {
            signIn("p1", "1234")
            const first = pick("p1", false)
            const second = access("p1", "all", {}, false)
            waitCurrent(first)
            tryVerify(() => accessWaiting() === 1)
            const current = currentAtSwitch(() => {
                Profiles.lock()
                tryCompare(Profiles, "activeProfile", "")
            })
            compare(current, "", "the lock emptied the queue at once")
            tryVerify(() => noCurrent())
            compare(accessWaiting(), 0)
            compare(Platform.mockAccessAnswers().length, 0, "nothing is answered")
            compare(answeredSpy.count, 0)
        }

        // RUY-1720: whichever comes first, the service's close or the shell's switch, the shell
        // sends nothing (an answer of its own would count as the player's refusal), and the request
        // does not come back when its profile signs in again (the service ended it).
        function test_a_switch_answers_nothing_whichever_end_comes_first_data() {
            return [{ tag: "the switch first", closeFirst: false }, { tag: "the close first", closeFirst: true }]
        }

        function test_a_switch_answers_nothing_whichever_end_comes_first(data) {
            signIn("p1", "1234")
            const id = pick("p1", false)
            waitCurrent(id)
            if (data.closeFirst) {
                Platform.mockCloseRequest(id, true, "profile")
                tryVerify(() => noCurrent())
            }
            compare(currentAtSwitch(() => signIn("p2")), "", "not current once its profile left")
            tryVerify(() => noCurrent())
            signIn("p1", "1234")
            tryVerify(() => Platform.mockPendingReplies() === 0)
            verify(noCurrent(), "the ended request is not read back")
            compare(Platform.mockAccessAnswers().length, 0, "the shell answered nothing")
            compare(answeredSpy.count, 0)
            compare(limitSpy.count, 0)
        }

        // The request whose answer is on its way is not cancelled a second time by the switch.
        function test_a_switch_does_not_answer_a_request_twice() {
            signIn("p1", "1234")
            const id = pick("p1", false)
            waitCurrent(id)
            answerHead("once", [e1])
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
            answerHead("cancel")
            compare(Platform.mockAccessAnswers().length, 0, "nothing to answer")
        }

        // The service forgot the request before the shell was told (AccessClosed is on its way): the
        // answer is refused with invalid-argument and the request is dropped, quietly.
        function test_an_answer_the_service_refuses_drops_the_request_quietly() {
            signIn("p1", "1234")
            const id = pick("p1", false)
            waitCurrent(id)
            Platform.mockCloseRequest(id, false)
            answerHead("once", [e1])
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
            tryVerify(() => accessWaiting() === 1)
            const firstSeq = accessHead().seq
            answerHead("cancel")
            waitCurrent(second)
            compare(accessWaiting(), 0)
            verify(accessHead().seq > firstSeq)
            compare(answer(0).request, first)
            answerHead("deny")
            tryVerify(() => noCurrent())
            compare(answer(1).request, second)
            compare(answer(1).choice, "deny")
        }

        // RUY-1770: every answer names its request. The second one is answered and the oldest stays listed,
        // unanswered; an id the facade does not list sends nothing.
        function test_an_answer_goes_to_the_request_it_names() {
            signIn("p1", "1234")
            const first = pick("p1", false)
            const second = access("p1", "system", { system: "psx" }, false)
            tryVerify(() => Platform.accessRequests.length === 2)
            Platform.answerAccess(second, "deny", [])
            waitAnswers(1)
            compare(answer(0).request, second)
            compare(answer(0).choice, "deny")
            tryVerify(() => Platform.accessRequests.length === 1)
            compare(accessHead().request, first, "the oldest stays")
            compare(accessHead().answering, false, "and is not answered")
            Platform.answerAccess("ruy-not-a-request", "cancel", [])
            Platform.answerAccess("", "cancel", [])
            Platform.answerAccess(second, "cancel", [])
            tryVerify(() => Platform.mockPendingReplies() === 0)
            compare(Platform.mockAccessAnswers().length, 1, "an id not listed sends nothing")
            compare(accessHead().request, first)
        }

        // RUY-1770: `answering` is the request's own: true once its answer is sent, false again after a "failed"
        // reply (the request stays open), and never set on another request.
        function test_answering_follows_the_answer_of_its_request() {
            signIn("p1", "1234")
            const first = pick("p1", false)
            const second = access("p1", "all", {}, false)
            tryVerify(() => Platform.accessRequests.length === 2)
            compare(Platform.accessRequests[1].answering, false, "nothing answered yet")
            Platform.mockAccessFault("failed")
            changedSpy.clear()
            Platform.answerAccess(second, "once", [])
            compare(changedSpy.count, 1, "the list changes when the answer is sent")
            compare(Platform.accessRequests[1].request, second)
            compare(Platform.accessRequests[1].answering, true, "its answer is on its way")
            compare(Platform.accessRequests[0].answering, false, "the other request is not")
            waitAnswers(1)
            compare(answeredSpy.signalArguments[0][2], "failed")
            tryVerify(() => Platform.accessRequests.length === 2 && Platform.accessRequests[1].answering === false,
                      2000, "listed again as not answered")
            compare(changedSpy.count, 2, "and the list said so")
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

        // A request read back that is another profile's is dropped unanswered like one that is heard
        // (the service lists none; the filter is the shell's defence).
        function test_a_foreign_request_read_back_is_neither_answered_nor_current() {
            signIn("p1", "1234")
            pick("p2", true)
            Platform.refreshRequests()
            tryVerify(() => Platform.mockPendingReplies() === 0)
            verify(noCurrent())
            compare(changedSpy.count, 0, "it was never the current request")
            compare(Platform.mockAccessAnswers().length, 0, "nothing is answered")
        }

        function test_a_request_heard_and_read_back_is_queued_once() {
            signIn("p1", "1234")
            const id = pick("p1", false)
            waitCurrent(id)
            Platform.refreshRequests()
            tryVerify(() => Platform.mockPendingReplies() === 0)
            compare(accessWaiting(), 0)
            compare(accessHead().request, id)
        }

        // A list read before the answer and landing after it still names the request: it must not
        // come back (each request is dealt with once).
        function test_a_late_list_does_not_bring_back_an_answered_request() {
            signIn("p1", "1234")
            const id = pick("p1", false)
            waitCurrent(id)
            Platform.mockRefreshRequestsDelayed(150)
            answerHead("cancel")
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
            tryVerify(() => manageHead().request === manage)
            compare(accessWaiting(), 0)
            compare(manageWaiting(), 0)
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
            answerHead(data.choice, [])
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
            answerHead("allow-everything", [])
            compare(Platform.mockAccessAnswers().length, 0)
            compare(accessHead().request, id, "the request is still the player's")
        }

        function test_nothing_is_answered_without_a_request() {
            signIn("p1", "1234")
            answerHead("cancel")
            compare(Platform.mockAccessAnswers().length, 0)
        }

        function test_each_id_is_answered_once_and_so_is_the_request() {
            signIn("p1", "1234")
            const id = access("p1", "hash", { system: "snes", sha1s: [s1, s2] }, false)
            waitCurrent(id)
            answerHead("once", [e1, e2, e1])
            answerHead("deny", [])
            answerHead("cancel")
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
            answerHead("once", [e1])
            waitAnswers(1)
            compare(answeredSpy.signalArguments[0][2], "failed")
            compare(accessHead().request, id, "the request stays")
            compare(limitSpy.count, 0)
            Platform.mockAccessFault("")
            answerHead("once", [e1])
            waitAnswers(2)
            compare(answeredSpy.signalArguments[1][2], "ok")
            compare(answer(1).ids[0], e1)
            tryVerify(() => noCurrent())
        }

        // The "failed" reply of an answer can come after a profile switch (the switch skipped the
        // request: its answer was on its way). The request is then another profile's: it is taken
        // out unanswered (the service closes it), never left current for the new profile's player.
        function test_a_failed_reply_after_a_switch_drops_the_request_of_the_profile_that_left() {
            signIn("p1", "1234")
            const id = pick("p1", false)
            waitCurrent(id)
            Platform.mockAccessFault("failed")
            // The current request when the reply is handled: the service's close comes after it.
            let atReply = null
            const look = () => { atReply = accessHead().request || "" }
            Platform.accessAnswered.connect(look)
            Profiles.switchTo("p2", "")
            answerHead("once", [e1])
            tryCompare(Profiles, "activeProfile", "p2")
            waitAnswers(1)
            Platform.accessAnswered.disconnect(look)
            compare(atReply, "", "judged again at the failed reply and dropped")
            compare(answer(0).request, id)
            compare(answer(0).choice, "once")
            compare(answeredSpy.signalArguments[0][2], "failed")
            verify(noCurrent(), "p1's request is not p2's to answer")
            answerHead("always", [])
            tryVerify(() => Platform.mockPendingReplies() === 0)
            compare(Platform.mockAccessAnswers().length, 1, "no cancel of the shell's own, nothing left to answer")
        }

        // A "failed" the shell got for its own cancel (a request the card cannot show) is retried by
        // the next read-back, not left open for its 600 s.
        function test_a_failed_cancel_of_an_unshowable_request_is_retried_at_the_next_read_back() {
            signIn("p1", "1234")
            Platform.mockAccessFault("failed")
            const id = access("p1", "play", { system: "snes" }, true)
            Platform.refreshRequests()
            waitAnswers(1)
            compare(answeredSpy.signalArguments[0][2], "failed")
            Platform.mockAccessFault("")
            Platform.refreshRequests()
            waitAnswers(2)
            compare(answer(1).request, id)
            compare(answer(1).choice, "cancel")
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
            answerHead("always", [])
            waitAnswers(1)
            tryCompare(limitSpy, "count", 1)
            compare(limitSpy.signalArguments[0][0], id)
            compare(limitSpy.signalArguments[0][1], app)
            compare(answeredSpy.signalArguments[0][1], "always")
            compare(answeredSpy.signalArguments[0][2], "limit-reached")
            tryVerify(() => noCurrent())
            answerHead("always", [])
            Platform.refreshRequests()
            tryVerify(() => Platform.mockPendingReplies() === 0)
            compare(limitSpy.count, 1, "not again for the same request")
            compare(Platform.mockAccessAnswers().length, 1)
        }

        // RUY-1773: "too-many-held" is the instance's cap of ROMs (the app hears "failed"), and a
        // "limit-reached" to a "deny" is a no the store could not keep: neither is an "always" kept
        // only this time, so the request ends and the player is told nothing.
        function test_only_an_always_at_the_store_cap_is_signalled_data() {
            return [{ tag: "once at the instance cap", choice: "once", result: "too-many-held" },
                    { tag: "always at the instance cap", choice: "always", result: "too-many-held" },
                    { tag: "deny at the store cap", choice: "deny", result: "limit-reached" }]
        }

        function test_only_an_always_at_the_store_cap_is_signalled(data) {
            signIn("p1", "1234")
            const id = pick("p1", false)
            waitCurrent(id)
            Platform.mockAccessFault(data.result)
            answerHead(data.choice, data.choice === "deny" ? [] : [e1])
            waitAnswers(1)
            compare(answeredSpy.signalArguments[0][1], data.choice)
            compare(answeredSpy.signalArguments[0][2], data.result)
            tryVerify(() => noCurrent())
            compare(limitSpy.count, 0, "no limitReached")
            compare(Platform.mockOpenRequests(), 0, "the service ended the request")
        }

        // The ids and the choice leave as the service reads them (D-Bus is not run off Linux: the
        // arguments are checked as the types QtDBus marshals).
        function test_the_answer_goes_out_as_the_service_reads_it() {
            compare(accessAnswerCheck, "")
        }
    }
}
