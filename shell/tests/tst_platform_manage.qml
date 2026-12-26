import QtQuick
import QtTest
import RuyaShell

// RUY-1724: the shell's side of the manager door's requests (ADR-048 A12.4, A12.9), on the mock
// backends: ManageRequested and ManageClosed, ListAccessRequests read back, AnswerManage, and the
// delete through GameData1 that a confirmed request runs first.
// Mock profiles: p1 Player One (admin, PIN 1234), p2 Ada (standard, no PIN), p3 Sam (guest role).
Item {
    id: host
    width: 320
    height: 240

    SignalSpy { id: answeredSpy; target: Platform; signalName: "manageAnswered" }

    TestCase {
        id: tc
        name: "PlatformManage"
        when: windowShown

        readonly property string app: "org.ruyaos.RomManager"
        readonly property string e1: "00000000000000000000000000000001"
        readonly property string e2: "00000000000000000000000000000002"
        readonly property string e3: "00000000000000000000000000000003"
        property int total: 0   // the entries of the mock collection before a test deletes

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            // First the facade's queue and the mock's requests: locking closes every open request
            // (the mock follows the active profile as the service does, and its ManageClosed would
            // reach the next test), so nothing may be open when the profiles are reset.
            Platform.mockReset()
            GameData.mockReset()
            total = Object.keys(GameData.mockEntries()).length
            Profiles.resetMockForTests("seeded")
            tryVerify(() => Profiles.profiles.length === 3)
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            Platform.manageRequests   // creates the singleton before anybody signs in
            answeredSpy.clear()
        }

        function signIn(id, pin) {
            Profiles.switchTo(id, pin)
            tryCompare(Profiles, "activeProfile", id)
        }

        // A delete request of `profile` for the ids; announced to the shell unless `silent`.
        function deleteRequest(profile, ids, silent) {
            return Platform.mockManageRequest(profile, app, "delete", { ids: ids }, !silent)
        }

        // The oldest request of each door ({} for none), how many wait behind it, and the answers to the oldest
        // manager request by its id (RUY-1770: the facade lists the requests and every answer names one).
        function manageHead() { return Platform.manageRequests[0] ?? ({}) }
        function accessHead() { return Platform.accessRequests[0] ?? ({}) }
        function manageWaiting() { return Math.max(0, Platform.manageRequests.length - 1) }
        function confirmHead() { Platform.confirmManage(manageHead().request ?? "") }
        function cancelHead() { Platform.cancelManage(manageHead().request ?? "") }

        function waitCurrent(request) {
            tryVerify(() => manageHead().request === request)
        }

        function noCurrent() {
            return Object.keys(manageHead()).length === 0
        }

        // The current request ("" for none) right after the facade handled the active profile's
        // change that `step` makes, before the service's (the mock's) close can arrive: connected
        // after the facade's own handler, so it runs after it.
        function currentAtSwitch(step) {
            let seen = null
            const look = () => { if (seen === null) seen = manageHead().request || "" }
            Profiles.activeProfileChanged.connect(look)
            step()
            Profiles.activeProfileChanged.disconnect(look)
            return seen
        }

        // The answers were sent and the service's replies are in (a reply landing in the next test
        // would reach its spy).
        function waitAnswers(count) {
            tryVerify(() => Platform.mockManageAnswers().length === count)
            tryCompare(answeredSpy, "count", count)
            tryCompare(answeredSpy, "count", count)
        }

        // The answer at `index`: { request, status, job, result }.
        function answer(index) {
            return Platform.mockManageAnswers()[index]
        }

        function test_an_admins_delete_request_becomes_the_current_one() {
            signIn("p1", "1234")
            const id = deleteRequest("p1", [e1, e2], false)
            waitCurrent(id)
            const r = manageHead()
            compare(r.app, app)
            compare(r.profile, "p1")
            compare(r.action, "delete")
            compare(JSON.stringify(r.ids), JSON.stringify([e1, e2]))
            compare(r.count, 2)
            verify(r.seq > 0)
            compare(manageWaiting(), 0)
            compare(Platform.mockManageAnswers().length, 0, "nothing is answered before the player decides")
            compare(GameData.mockCalls().length, 0, "nothing is deleted before the player confirms")
        }

        function test_an_id_written_twice_counts_once() {
            signIn("p1", "1234")
            const id = deleteRequest("p1", [e1, e1, e2], false)
            waitCurrent(id)
            compare(JSON.stringify(manageHead().ids), JSON.stringify([e1, e2]))
            compare(manageHead().count, 2)
        }

        function test_a_standard_profiles_request_is_answered_not_allowed() {
            signIn("p2")
            const id = deleteRequest("p2", [e1], false)
            waitAnswers(1)
            compare(answer(0).request, id)
            compare(answer(0).status, "not-allowed")
            verify(noCurrent(), "no card for a request nobody may confirm")
        }

        // Another profile's request is neither shown nor answered: the service ends it (RUY-1720).
        // The p1 request heard after it proves it was dealt with (signals arrive in order).
        function test_another_profiles_request_is_neither_answered_nor_current() {
            signIn("p1", "1234")
            deleteRequest("p2", [e1], false)
            const own = deleteRequest("p1", [e2], false)
            waitCurrent(own)
            compare(manageWaiting(), 0, "p2's request is not queued")
            tryVerify(() => Platform.mockPendingReplies() === 0)
            compare(Platform.mockManageAnswers().length, 0, "nothing is answered")
        }

        // The service and the shell hear a sign-in at different moments: a request heard while the
        // shell still saw nobody signed in is not answered, so the sign-in's read-back shows it.
        function test_a_request_heard_before_the_sign_in_is_shown_at_the_sign_in() {
            const id = deleteRequest("p1", [e1], false)
            signIn("p1", "1234")
            waitCurrent(id)
            compare(manageWaiting(), 0)
            compare(Platform.mockManageAnswers().length, 0, "nothing is answered")
        }

        function test_a_closed_request_goes_quietly() {
            signIn("p1", "1234")
            const id = deleteRequest("p1", [e1], false)
            waitCurrent(id)
            Platform.mockCloseRequest(id)
            tryVerify(() => noCurrent())
            compare(Platform.mockManageAnswers().length, 0, "the app is not answered: the service ended it")
            compare(answeredSpy.count, 0)
        }

        // The service forgot the request before the shell was told (it ended and ManageClosed is on
        // its way): the answer is refused with invalid-argument and the request is dropped.
        function test_an_answer_the_service_refuses_drops_the_request_quietly() {
            signIn("p1", "1234")
            const id = deleteRequest("p1", [e1], false)
            waitCurrent(id)
            Platform.mockCloseRequest(id, false)
            cancelHead()
            tryCompare(answeredSpy, "count", 1)
            compare(answeredSpy.signalArguments[0][0], id)
            compare(answeredSpy.signalArguments[0][1], "cancelled")
            compare(answeredSpy.signalArguments[0][2], "invalid-argument")
            verify(noCurrent())
            compare(Platform.manageBusy, false)
        }

        function test_two_requests_queue_oldest_first() {
            signIn("p1", "1234")
            const first = deleteRequest("p1", [e1], false)
            const second = deleteRequest("p1", [e2], false)
            waitCurrent(first)
            tryVerify(() => manageWaiting() === 1)
            const firstSeq = manageHead().seq
            cancelHead()
            waitCurrent(second)
            compare(manageWaiting(), 0)
            verify(manageHead().seq > firstSeq)
            compare(answer(0).request, first)
            compare(answer(0).status, "cancelled")
            cancelHead()
            tryVerify(() => noCurrent())
            compare(answer(1).request, second)
        }

        // RUY-1770: Confirm and Cancel name their request. The second one is answered and the oldest stays listed,
        // unanswered and not `answering`. A cancel is `answering` at once; a confirm only once the delete returned and
        // its answer is sent (while the delete runs the card stays up, Confirm and Cancel doing nothing).
        function test_an_answer_goes_to_the_request_it_names_data() {
            return [{ tag: "cancel", confirm: false, status: "cancelled" }, { tag: "confirm", confirm: true, status: "ok" }]
        }

        function test_an_answer_goes_to_the_request_it_names(data) {
            signIn("p1", "1234")
            const first = deleteRequest("p1", [e1], false)
            const second = deleteRequest("p1", [e2], false)
            tryVerify(() => Platform.manageRequests.length === 2)
            if (data.confirm) {
                GameData.mockReplyDelay(100)
                Platform.confirmManage(second)
                compare(Platform.manageBusy, true)
                compare(Platform.manageRequests[1].answering, false, "the delete runs: no answer yet")
            } else {
                Platform.cancelManage(second)
                compare(Platform.manageRequests[1].request, second)
                compare(Platform.manageRequests[1].answering, true, "its answer is on its way")
            }
            compare(manageHead().request, first)
            compare(manageHead().answering, false, "the oldest is not answered")
            waitAnswers(1)
            compare(answer(0).request, second)
            compare(answer(0).status, data.status)
            tryVerify(() => Platform.manageRequests.length === 1)
            compare(manageHead().request, first, "the oldest stays")
            if (data.confirm) {
                const deletes = GameData.mockCalls().filter(c => c.op === "delete")
                compare(JSON.stringify(deletes.map(c => c.ids)), JSON.stringify([[e2]]), "only the named request's ids")
            }
        }

        // RUY-1770: an id the facade does not list (never heard, or answered) sends nothing and deletes nothing.
        function test_an_id_not_listed_sends_nothing() {
            signIn("p1", "1234")
            const id = deleteRequest("p1", [e1], false)
            waitCurrent(id)
            for (const other of ["ruy-not-a-request", ""]) {
                Platform.confirmManage(other)
                Platform.cancelManage(other)
            }
            compare(Platform.manageBusy, false)
            compare(GameData.mockCalls().length, 0, "nothing deleted")
            tryVerify(() => Platform.mockPendingReplies() === 0)
            compare(Platform.mockManageAnswers().length, 0, "nothing answered")
            compare(manageHead().request, id)
            compare(manageHead().answering, false)
            Platform.cancelManage(id)
            compare(manageHead().answering, true, "answering once its own answer is sent")
            waitAnswers(1)
            tryVerify(() => noCurrent())
            Platform.cancelManage(id)
            Platform.confirmManage(id)
            tryVerify(() => Platform.mockPendingReplies() === 0)
            compare(Platform.mockManageAnswers().length, 1, "an answered id is not listed any more")
        }

        // RUY-1736: the card host shows the oldest request of either door, so both doors' requests
        // are numbered by one counter (a per-door counter gave the first of each the same number).
        function test_both_doors_number_their_requests_with_one_counter() {
            signIn("p1", "1234")
            const manage = deleteRequest("p1", [e1], false)
            waitCurrent(manage)
            const access = Platform.mockAccessRequest("p1", "org.example.Emu", "all", {})
            tryVerify(() => accessHead().request === access)
            verify(accessHead().seq > manageHead().seq, "the ROM request came later")
            const accessSeq = accessHead().seq
            cancelHead()
            tryVerify(() => noCurrent())
            const later = deleteRequest("p1", [e2], false)
            waitCurrent(later)
            verify(manageHead().seq > accessSeq, "the next manage request is newer than the ROM one")
        }

        function test_a_request_read_back_is_queued() {
            signIn("p1", "1234")
            const id = deleteRequest("p1", [e3], true)   // made while the shell was not running
            verify(noCurrent())
            Platform.refreshRequests()
            waitCurrent(id)
            compare(manageHead().count, 1)
        }

        function test_signing_in_reads_the_open_requests_back() {
            const id = deleteRequest("p1", [e3], true)
            signIn("p1", "1234")
            waitCurrent(id)
        }

        function test_a_request_heard_and_read_back_is_queued_once() {
            signIn("p1", "1234")
            const id = deleteRequest("p1", [e1], false)
            waitCurrent(id)
            Platform.refreshRequests()
            tryVerify(() => Platform.mockPendingReplies() === 0)
            compare(manageWaiting(), 0)
            compare(manageHead().request, id)
        }

        // A list read before the answer and landing after it still names the request: it must not
        // come back (each request is dealt with once).
        function test_a_late_list_does_not_bring_back_an_answered_request() {
            signIn("p1", "1234")
            const id = deleteRequest("p1", [e1], false)
            waitCurrent(id)
            Platform.mockRefreshRequestsDelayed(150)
            cancelHead()
            tryVerify(() => noCurrent())
            tryVerify(() => Platform.mockPendingReplies() === 0)
            verify(noCurrent(), "the late list did not queue it again")
            compare(Platform.mockManageAnswers().length, 1)
        }

        function test_nothing_is_read_back_while_nobody_is_signed_in() {
            deleteRequest("p1", [e1], true)
            Platform.refreshRequests()
            compare(Platform.mockPendingReplies(), 0, "no ListAccessRequests without a profile")
            verify(noCurrent())
        }

        function test_a_rom_door_record_is_ignored() {
            signIn("p1", "1234")
            Platform.mockAccessRequest("p1", "org.example.Emu", "all", {}, false)
            const id = deleteRequest("p1", [e1], true)
            Platform.refreshRequests()
            waitCurrent(id)
            compare(manageWaiting(), 0, "the ROM request is not queued")
            compare(Platform.mockManageAnswers().length, 0, "and not answered")
        }

        // ---- start-import (RUY-1740): the import sheet's request ----
        function importRequest(profile, location) {
            return Platform.mockManageRequest(profile, app, "start-import", { location: location ?? "internal" })
        }

        // A12.3: anyone admitted but a guest. A standard profile's start-import is queued for the sheet and not
        // answered (it used to be answered failed at once).
        function test_a_standard_profiles_start_import_is_queued_not_answered() {
            signIn("p2", "")
            const id = importRequest("p2")
            waitCurrent(id)
            compare(manageHead().action, "start-import")
            compare(manageHead().args.location, "internal")
            compare(manageHead().count, 0, "no entries")
            tryVerify(() => Platform.mockPendingReplies() === 0)
            compare(Platform.mockManageAnswers().length, 0, "nothing is answered before the player decides")
        }

        function test_a_guests_start_import_is_not_allowed_at_once() {
            signIn("p3", "")
            const id = importRequest("p3")
            waitAnswers(1)
            compare([answer(0).request, answer(0).status, answer(0).job], [id, "not-allowed", ""])
            verify(noCurrent(), "a guest never gets the sheet")
        }

        // v1 copies to "internal" only: another location is answered not-found at once.
        function test_another_location_is_not_found_at_once() {
            signIn("p1", "1234")
            const id = importRequest("p1", "0123456789abcdef0123456789abcdef")
            waitAnswers(1)
            compare([answer(0).request, answer(0).status], [id, "not-found"])
            verify(noCurrent())
        }

        function test_may_import_is_the_profile_that_asked_and_no_guest() {
            verify(!Platform.mayImport("p1"), "nobody signed in")
            signIn("p2", "")
            verify(Platform.mayImport("p2"), "a standard profile")
            verify(!Platform.mayImport("p1"), "not the active profile")
            verify(!Platform.mayImport(""))
            verify(!Platform.mayManage("p2"), "no admin: no delete, but an import")
            signIn("p1", "1234")
            verify(Platform.mayImport("p1"), "an admin")
            signIn("p3", "")
            verify(!Platform.mayImport("p3"), "a guest-role profile")
            // A temporary guest only joins (it is never the active profile), so it never asks through the door.
        }

        // answerImport sends the job on ok, once.
        function test_answer_import_sends_the_job_on_ok() {
            signIn("p2", "")
            const id = importRequest("p2")
            waitCurrent(id)
            verify(Platform.answerImport(id, "ok", "job-7"))
            verify(manageHead().answering, "the sheet hides while the answer is on its way")
            verify(!Platform.answerImport(id, "cancelled", ""), "answered once")
            waitAnswers(1)
            compare([answer(0).request, answer(0).status, answer(0).job, answer(0).result], [id, "ok", "job-7", "ok"])
            verify(noCurrent())
        }

        // The service's fit: a job exactly with ok; a word that is no answer of the sheet's. Refused, nothing sent.
        function test_answer_import_refuses_what_does_not_fit() {
            signIn("p2", "")
            const id = importRequest("p2")
            waitCurrent(id)
            verify(!Platform.answerImport(id, "ok", ""), "ok without a job")
            verify(!Platform.answerImport(id, "ok", "j".repeat(65)), "a job longer than 64 bytes")
            verify(!Platform.answerImport(id, "cancelled", "job-7"), "a job on another status")
            verify(!Platform.answerImport(id, "invalid-argument", ""), "no word of the sheet's")
            verify(!Platform.answerImport("nope", "cancelled", ""), "an unknown request")
            tryVerify(() => Platform.mockPendingReplies() === 0)
            compare(Platform.mockManageAnswers().length, 0, "nothing was sent")
            compare(manageHead().request, id, "still open")
            for (const word of ["busy", "not-found", "not-allowed", "failed", "cancelled"])
                verify(Platform.answerImport(id, word, "") === (word === "busy"), word + ": the first one only")
            waitAnswers(1)
            compare([answer(0).status, answer(0).job], ["busy", ""])
        }

        // ---- choose-default-app (RUY-1818): the Play with picker for a system ----
        function defaultRequest(profile, system) {
            return Platform.mockManageRequest(profile, app, "choose-default-app", { system: system })
        }

        // Anyone admitted but a guest: queued for the picker, and answered once with one of its three words.
        function test_a_default_app_request_is_queued_and_answered_once() {
            signIn("p2", "")
            const id = defaultRequest("p2", "psx")
            waitCurrent(id)
            compare([manageHead().action, manageHead().args.system], ["choose-default-app", "psx"])
            verify(!Platform.answerDefaultApp(id, "not-found"), "no word of the picker's")
            verify(!Platform.answerDefaultApp("nope", "ok"), "an unknown request")
            verify(!Platform.answerImport(id, "cancelled", ""), "not the sheet's")
            verify(Platform.answerDefaultApp(id, "failed"))
            verify(!Platform.answerDefaultApp(id, "ok"), "answered once")
            waitAnswers(1)
            compare([answer(0).request, answer(0).status, answer(0).job, answer(0).result], [id, "failed", "", "ok"])
            verify(noCurrent())
            const imp = importRequest("p2")
            waitCurrent(imp)
            verify(!Platform.answerDefaultApp(imp, "cancelled"), "an import is not the picker's")
        }

        function test_a_default_app_request_that_cannot_be_shown_is_answered_at_once_data() {
            return [{ tag: "a guest", profile: "p3", system: "psx", status: "not-allowed" },
                    { tag: "no system", profile: "p2", system: "", status: "invalid-argument" },
                    { tag: "no string", profile: "p2", system: 7, status: "invalid-argument" }]
        }
        function test_a_default_app_request_that_cannot_be_shown_is_answered_at_once(data) {
            signIn(data.profile, "")
            defaultRequest(data.profile, data.system)
            waitAnswers(1)
            compare(answer(0).status, data.status)
            verify(noCurrent())
        }

        // RUY-2290: the three requests about drives: an admin's, queued when they are well formed, each with its own words.
        function driveArgs(action) {
            return { "move": { filter: { ids: [e1] }, location: "internal" }, "add-location": {}, "remove-location": { location: "0".repeat(32) } }[action]
        }
        function test_a_drive_request_is_queued_and_answered_once_data() {
            return [{ tag: "move", refused: ["no-app"], fits: "read-only", job: true },
                    { tag: "add-location", refused: ["not-found", "unavailable", "read-only", "invalid-argument"], fits: "busy", job: true },
                    { tag: "remove-location", refused: ["unavailable", "read-only"], fits: "not-found", job: false }]
        }
        function test_a_drive_request_is_queued_and_answered_once(data) {
            signIn("p1", "1234")
            const id = Platform.mockManageRequest("p1", app, data.tag, driveArgs(data.tag))
            waitCurrent(id)
            compare([manageHead().action, manageHead().count], [data.tag, 0])
            compare(JSON.stringify(manageHead().args), JSON.stringify(driveArgs(data.tag)))
            verify(!Platform.answerImport(id, "cancelled") && !Platform.answerDefaultApp(id, "cancelled"), "another kind's call")
            for (const word of data.refused)
                verify(!Platform.answerDrive(id, word), word)
            verify(!Platform.answerDrive(id, "cancelled", "job-1"), "a job comes with ok alone")
            compare(Platform.answerDrive(id, "ok", "job-1"), data.job)
            if (!data.job)
                verify(Platform.answerDrive(id, data.fits))
            verify(!Platform.answerDrive(id, "ok"), "once")
            tryVerify(() => Platform.manageRequests.length === 0)
            compare([answer(0).status, answer(0).job, answer(0).result], data.job ? ["ok", "job-1", "ok"] : [data.fits, "", "ok"])
            compare(Platform.mockManageAnswers().length, 1)
        }
        function test_a_drive_request_that_makes_no_sense_is_answered_at_once_data() {
            return [{ tag: "no location", action: "move", args: { filter: {} } }, { tag: "no filter", action: "move", args: { location: "internal" } },
                    { tag: "an empty location", action: "remove-location", args: { location: "" } }]
        }
        function test_a_drive_request_that_makes_no_sense_is_answered_at_once(data) {
            signIn("p1", "1234")
            Platform.mockManageRequest("p1", app, data.action, data.args)
            tryVerify(() => Platform.mockManageAnswers().length === 1)
            compare(answer(0).status, "invalid-argument")
            compare(Platform.manageRequests.length, 0)
        }
        // What the running apps hold open; the newest ask alone is answered.
        function test_what_is_held_open() {
            const heard = []
            const done = (status, held) => heard.push([status, held])
            Platform.heldOpenListed.connect(done)
            Platform.mockSetHeldOpen([{ profile: "p1", app: app, instance: "a.scope", ids: [e1, e2] }])
            Platform.readHeldOpen()
            Platform.readHeldOpen()
            tryVerify(() => Platform.mockPendingReplies() === 0)
            compare(heard, [["ok", [{ profile: "p1", app: app, instance: "a.scope", ids: [e1, e2] }]]])
            Platform.mockSetHeldOpen([{ profile: "p1", app: app, instance: "a.scope", ids: [e1] }], "failed")
            Platform.readHeldOpen()
            tryVerify(() => heard.length === 2)
            compare(heard[1], ["failed", []])
            Platform.heldOpenListed.disconnect(done)
        }

        // answerImport is the sheet's only: a delete request is refused, and confirmManage never runs a start-import.
        function test_the_two_kinds_keep_to_their_calls() {
            signIn("p1", "1234")
            const del = deleteRequest("p1", [e1], false)
            waitCurrent(del)
            verify(!Platform.answerImport(del, "cancelled", ""), "a delete is not the sheet's")
            const imp = importRequest("p1")
            tryVerify(() => Platform.manageRequests.length === 2)
            Platform.confirmManage(imp)
            tryVerify(() => Platform.mockPendingReplies() === 0)
            verify(!Platform.manageBusy, "no delete runs for an import")
            compare(GameData.mockCalls().filter(c => c.op === "delete").length, 0)
            compare(Platform.mockManageAnswers().length, 0)
        }

        // A play (RUY-1416) has no card and no admin rule: a standard profile's is handed to the Shell once (the read-back
        // does not hand it over again), it is never queued, and it is answered once, with one of its five words only
        // (ok, not-found, no-app, unavailable, failed: ADR-048 A22).
        function test_a_play_is_handed_over_once_and_answered_once() {
            signIn("p2", "")
            const handed = []
            const take = (request, appId, id) => handed.push([request, appId, id])
            Platform.playRequested.connect(take)
            const id = Platform.mockManageRequest("p2", app, "play", { id: e1 })
            tryVerify(() => handed.length === 1)
            compare(handed[0], [id, app, e1])
            verify(noCurrent(), "no card")
            verify(Platform.playOpen(id))
            Platform.refreshRequests()
            wait(50)
            compare(handed.length, 1, "a read-back does not hand it over again")
            verify(!Platform.answerPlay(id, "cancelled"), "a play has no other answer")
            verify(Platform.answerPlay(id, "not-found"))
            verify(!Platform.answerPlay(id, "ok"), "answered once")
            verify(!Platform.playOpen(id))
            waitAnswers(1)
            compare([answer(0).request, answer(0).status], [id, "not-found"])
            Platform.playRequested.disconnect(take)
        }

        // A play is answered no-app (no installed app plays its system) or unavailable (a drive is absent): both reach the app.
        function test_a_play_may_answer_no_app_or_unavailable() {
            signIn("p2", "")
            for (const word of ["no-app", "unavailable"]) {
                const id = Platform.mockManageRequest("p2", app, "play", { id: e1 })
                tryVerify(() => Platform.playOpen(id))
                verify(Platform.answerPlay(id, word), word)
                verify(!Platform.playOpen(id))
            }
            waitAnswers(2)
            compare([answer(0).status, answer(1).status], ["no-app", "unavailable"])
        }

        // A play with no id (or not a string) is no request: invalid-argument at once, nothing handed over. One the service
        // closed is no longer the shell's to answer.
        function test_a_play_without_an_id_is_invalid_and_a_closed_one_is_not_answered() {
            signIn("p2", "")
            let handed = 0
            const take = () => handed += 1
            Platform.playRequested.connect(take)
            const bad = Platform.mockManageRequest("p2", app, "play", { id: 7 })
            waitAnswers(1)
            compare([answer(0).request, answer(0).status], [bad, "invalid-argument"])
            const id = Platform.mockManageRequest("p2", app, "play", { id: e1 })
            tryVerify(() => handed === 1)
            Platform.mockCloseRequest(id)
            tryVerify(() => !Platform.playOpen(id))
            verify(!Platform.answerPlay(id, "ok"))
            wait(50)
            compare(Platform.mockManageAnswers().length, 1, "nothing more was sent")
            Platform.playRequested.disconnect(take)
        }

        function test_a_request_without_ids_is_answered_invalid_argument() {
            signIn("p1", "1234")
            deleteRequest("p1", [], false)
            waitAnswers(1)
            compare(answer(0).status, "invalid-argument")
            verify(noCurrent())
        }

        function test_confirm_deletes_and_only_then_answers_ok() {
            signIn("p1", "1234")
            const id = deleteRequest("p1", [e1, e3], false)
            waitCurrent(id)
            GameData.mockReplyDelay(100)
            confirmHead()
            compare(Platform.manageBusy, true)
            compare(GameData.mockCalls().length, 1, "the delete reached the service")
            compare(GameData.mockCalls()[0].op, "delete")
            compare(JSON.stringify(GameData.mockCalls()[0].ids), JSON.stringify([e1, e3]))
            compare(GameData.mockPendingReplies(), 1)
            compare(Platform.mockManageAnswers().length, 0, "no answer before the delete returned")
            waitAnswers(1)
            compare(GameData.mockPendingReplies(), 0, "the answer came after the delete's reply")
            compare(answer(0).request, id)
            compare(answer(0).status, "ok")
            compare(answer(0).job, "")
            const left = Object.keys(GameData.mockEntries())
            verify(left.indexOf(e1) < 0 && left.indexOf(e3) < 0 && left.indexOf(e2) >= 0, "e1 and e3 are gone")
            compare(left.length, tc.total - 2, "only e1 and e3 are gone")
            tryVerify(() => noCurrent())
            compare(Platform.manageBusy, false)
            compare(answeredSpy.count, 1)
            compare(answeredSpy.signalArguments[0][2], "ok")
        }

        function test_a_refused_delete_is_answered_with_the_same_word_data() {
            return [
                { tag: "busy", fault: "busy", status: "busy" },
                { tag: "failed", fault: "failed", status: "failed" },
                { tag: "invalid-argument", fault: "invalid-argument", status: "invalid-argument" },
                { tag: "unavailable", fault: "unavailable", status: "unavailable" },
                // A word that is no status of the XML is a failure.
                { tag: "other", fault: "weird", status: "failed" }
            ]
        }

        function test_a_refused_delete_is_answered_with_the_same_word(data) {
            signIn("p1", "1234")
            const id = deleteRequest("p1", [e1], false)
            waitCurrent(id)
            GameData.mockFault(data.fault)
            confirmHead()
            waitAnswers(1)
            compare(answer(0).status, data.status)
            tryVerify(() => noCurrent())
            compare(Platform.manageBusy, false)
            compare(Object.keys(GameData.mockEntries()).length, tc.total, "nothing was deleted")
        }

        // A profile switch freezes the old profile's apps, it does not end them: the service closes
        // its request (ManageClosed "profile"), the shell answers nothing and drops it, so it never
        // holds the card (or the requests behind it).
        function test_a_request_of_the_profile_that_left_is_dropped_unanswered() {
            signIn("p1", "1234")
            const id = deleteRequest("p1", [e1], false)
            waitCurrent(id)
            compare(currentAtSwitch(() => signIn("p2")), "", "it left the queue at the switch, before the service's close")
            tryVerify(() => noCurrent())
            compare(manageWaiting(), 0)
            tryVerify(() => Platform.mockPendingReplies() === 0)
            compare(Platform.mockManageAnswers().length, 0, "no not-allowed from the shell")
            compare(GameData.mockCalls().length, 0, "nothing was deleted")
        }

        function test_locking_drops_the_waiting_requests_unanswered() {
            signIn("p1", "1234")
            const first = deleteRequest("p1", [e1], false)
            const second = deleteRequest("p1", [e2], false)
            waitCurrent(first)
            tryVerify(() => manageWaiting() === 1)
            const current = currentAtSwitch(() => {
                Profiles.lock()
                tryCompare(Profiles, "activeProfile", "")
            })
            compare(current, "", "the lock emptied the queue at once")
            tryVerify(() => noCurrent())
            compare(manageWaiting(), 0)
            compare(Platform.mockManageAnswers().length, 0, "nothing is answered")
            compare(answeredSpy.count, 0)
        }

        // RUY-1720: whichever comes first, the service's close or the shell's switch, the shell
        // sends nothing, and the request does not come back when its profile signs in again.
        function test_a_switch_answers_nothing_whichever_end_comes_first_data() {
            return [{ tag: "the switch first", closeFirst: false }, { tag: "the close first", closeFirst: true }]
        }

        function test_a_switch_answers_nothing_whichever_end_comes_first(data) {
            signIn("p1", "1234")
            const id = deleteRequest("p1", [e1], false)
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
            compare(Platform.mockManageAnswers().length, 0, "the shell answered nothing")
            compare(answeredSpy.count, 0)
        }

        // A switch while the delete runs: the switch answers nothing, the delete finishes, and the
        // service's close (ManageClosed "profile") stands, so the delete's outcome is not sent
        // either (the service would take it as a late answer to an ended request).
        function test_a_switch_during_the_delete_lets_it_finish_and_answers_nothing() {
            signIn("p1", "1234")
            const id = deleteRequest("p1", [e1], false)
            waitCurrent(id)
            GameData.mockReplyDelay(100)
            confirmHead()
            signIn("p2")
            tryVerify(() => noCurrent())
            tryVerify(() => !Platform.manageBusy)
            verify(Object.keys(GameData.mockEntries()).indexOf(e1) < 0, "the delete finished")
            tryVerify(() => Platform.mockPendingReplies() === 0)
            compare(Platform.mockManageAnswers().length, 0, "no not-allowed, and no outcome for an ended request")
        }

        function test_only_an_admin_who_asked_may_manage() {
            verify(!Platform.mayManage("p1"), "nobody is signed in")
            signIn("p1", "1234")
            verify(Platform.mayManage("p1"))
            verify(!Platform.mayManage("p2"), "another profile's request")
            verify(!Platform.mayManage(""))
            signIn("p2")
            verify(!Platform.mayManage("p2"), "a standard profile")
        }

        function test_a_request_is_answered_once() {
            signIn("p1", "1234")
            const id = deleteRequest("p1", [e1], false)
            waitCurrent(id)
            cancelHead()
            cancelHead()
            confirmHead()
            tryCompare(answeredSpy, "count", 1)
            compare(Platform.mockManageAnswers().length, 1)
            compare(GameData.mockCalls().length, 0, "a confirm after the answer deletes nothing")
        }

        function test_a_second_confirm_while_the_delete_runs_does_nothing() {
            signIn("p1", "1234")
            const id = deleteRequest("p1", [e1], false)
            waitCurrent(id)
            GameData.mockReplyDelay(100)
            confirmHead()
            confirmHead()
            cancelHead()
            compare(GameData.mockCalls().length, 1)
            waitAnswers(1)
            compare(answer(0).status, "ok")
            compare(Platform.mockManageAnswers().length, 1)
        }

        function test_a_request_closed_during_the_delete_is_not_answered() {
            signIn("p1", "1234")
            const id = deleteRequest("p1", [e1], false)
            waitCurrent(id)
            GameData.mockReplyDelay(100)
            confirmHead()
            Platform.mockCloseRequest(id)
            tryVerify(() => noCurrent())
            tryVerify(() => !Platform.manageBusy)
            compare(GameData.mockCalls().length, 1, "the delete had begun")
            compare(Platform.mockManageAnswers().length, 0, "the service ended the request: no answer")
        }

        function test_the_next_request_follows_a_confirmed_one() {
            signIn("p1", "1234")
            const first = deleteRequest("p1", [e1], false)
            const second = deleteRequest("p1", [e2], false)
            waitCurrent(first)
            confirmHead()
            waitCurrent(second)
            compare(answer(0).request, first)
            compare(Platform.manageBusy, false)
            confirmHead()
            tryVerify(() => noCurrent())
            compare(answer(1).request, second)
            compare(Object.keys(GameData.mockEntries()).length, tc.total - 2)
        }
    }
}
