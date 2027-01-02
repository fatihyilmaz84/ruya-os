import QtQuick
import QtTest
import RuyaShell
import "SettingsNav.js" as SettingsNav
import "Discs.js" as Discs

// Settings -> Manage profiles -> Add profile (04 §5.15, RUY-2128): the popup, its focus, and above all the lifetime of the new
// PIN. The walk with the controller's keys over every key of the pad and the keyboard is in tst_profile_admin.qml; here
// digits and letters are typed. The mock answers as D-Bus does: the answer first, the list after it.
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    SignalSpy { id: createSpy; target: Profiles; signalName: "createFinished" }
    SignalSpy { id: listSpy; target: Profiles; signalName: "profilesChanged" }
    SignalSpy { id: collectedSpy; signalName: "collected" }
    SignalSpy { id: acceptedSpy; signalName: "accepted" }

    TestCase {
        id: tc
        name: "ProfileAdd"
        when: windowShown

        property Shell shell: null

        function find(name) { return findChild(tc.shell, name) }
        function sheet() { return find("profileAddSheet") }
        function pad() { return find("profilesPinPad") }
        function part(name) { return findChild(pad(), name) }     // the picker has a pad too
        function entry() { return find("profileNameEntry") }
        function accept() { return find("formAccept") }
        function line() { return find("formLine").text }

        function isWhole(item, view) {
            const y = item.mapToItem(view, 0, 0).y
            return y >= -1 && y + item.height <= view.height + 1
        }

        function clearToasts() {
            Notifications.pending = []
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
        }
        function toasts() {
            const texts = Notifications.pending.map(p => p.text)
            for (let i = 0; i < Notifications.model.count; ++i)
                texts.push(Notifications.model.get(i).text)
            return texts
        }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            Profiles.lock()
            Profiles.resetMockForTests("seeded")
            tryVerify(() => Profiles.profiles.length === 3)
            tryCompare(Profiles, "activeProfile", "")
            clearToasts()
            tc.shell = createTemporaryObject(shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => find("profileList").activeFocus, 2000, "the picker has the focus")
            Profiles.switchTo("p1", "1234")
            tryCompare(Profiles, "activeProfile", "p1")
            tryVerify(() => find("homePlay").activeFocus, 2000)
            createSpy.clear()
        }

        function cleanup() {
            Profiles.mockHoldTries(false)
            IdleClock.noteInput()
            Thermal.mockSet("mock:cpu", "cpu", 50, "normal")
            Display.setUiScale(0)
            DeviceSettings.language = "en"
            DeviceSettings.theme = "dreamglass"
            DeviceSettings.overscan = 0.05
            host.width = 1280
            host.height = 720
        }

        function openSheet() {
            SettingsNav.openPane(tc, "profiles")
            for (let i = 0; i < 10 && !find("rowAdd").activeFocus; ++i)
                keyClick(Qt.Key_Down)
            verify(find("rowAdd").activeFocus)
            keyClick(Qt.Key_Return)
            verify(sheet().shown)
            verify(find("rowNewName").activeFocus, "it opens on Name")
        }

        function typeName(name) {
            verify(find("rowNewName").activeFocus)
            keyClick(Qt.Key_Return)
            verify(entry().shown && entry().activeFocus)
            compare(entry().title, "Name")
            for (const ch of name)
                keyClick(ch)
            keyClick(Qt.Key_Return)             // typed on a keyboard: Return is Done
            verify(!entry().shown)
            verify(find("rowNewLook").activeFocus, "Done goes on to the next row")
        }
        // The same, and on to the switch.
        function typeNameToPin(name) {
            typeName(name)
            keyClick(Qt.Key_Down)
            verify(find("rowNewPin").activeFocus)
        }

        function toAccept() {
            for (let i = 0; i < 5 && !accept().activeFocus; ++i)
                keyClick(Qt.Key_Down)
            verify(accept().activeFocus)
        }

        function digits(pin) {
            for (const d of pin)
                keyClick(d)
        }
        function typePin(pin) {
            verify(pad().shown && findChild(pad(), "pinKeys").activeFocus, "a pad is up")
            digits(pin)
            keyClick(Qt.Key_Enter)
        }

        // Up to a step of the flow for "Mira" with the PIN 2580.
        readonly property var steps: ["first", "repeat", "admin", "creating"]
        function goTo(step) {
            openSheet()
            typeNameToPin("Mira")
            keyClick(Qt.Key_Return)
            verify(find("rowNewPin").checked)
            keyClick(Qt.Key_Down)
            verify(accept().activeFocus)
            keyClick(Qt.Key_Return)
            compare(part("pinTitle").text, "Choose a PIN for Mira")
            if (step === "first") {
                digits("258")
                return
            }
            typePin("2580")
            compare(part("pinTitle").text, "Repeat the PIN")
            if (step === "repeat") {
                digits("258")
                return
            }
            typePin("2580")
            compare(part("pinTitle").text, "Player One, enter your PIN")
            if (step === "admin") {
                digits("123")
                return
            }
            Profiles.mockHoldTries(true)
            typePin("1234")
            compare(sheet().flow.step, "creating")
        }
        function stepRows(more) {
            const rows = []
            for (const step of steps)
                for (const m of more ?? [{}])
                    rows.push(Object.assign({ tag: step + (m.name ? ", " + m.name : ""), step: step }, m))
            return rows
        }

        function noPinIsLeft(where) {
            compare(sheet().flow.newPin, "", where + ": the new PIN")
            compare(pad().entered, "", where + ": the digits on the pad")
            compare(pad().firstEntry, "", where + ": the first entry")
        }
        function backOnSheet(where, focused) {
            verify(sheet().shown && sheet().cardShown, where + ": the popup is back")
            verify(!pad().shown, where + ": no pad")
            compare(sheet().flow.step, "idle")
            tryVerify(() => find(focused ?? "formAccept").activeFocus, 1000, where + ": the focus is on " + (focused ?? "Create profile"))
            compare(find("rowNewName").value, "Mira")
            verify(find("rowNewPin").checked)
            noPinIsLeft(where)
        }

        // ---- the PIN's lifetime ----

        function test_back_on_a_pad_drops_the_pins_data() { return stepRows().filter(r => r.step !== "creating") }
        function test_back_on_a_pad_drops_the_pins(data) {
            goTo(data.step)
            for (let i = 0; i < 4; ++i) {
                verify(pad().shown)
                keyClick(Qt.Key_Escape)         // the digits, then the empty pad
            }
            backOnSheet(data.step)
            compare(createSpy.count, 0)
        }

        function test_the_screen_saver_drops_the_pins_data() { return stepRows() }
        function test_the_screen_saver_drops_the_pins(data) {
            goTo(data.step)
            const request = sheet().flow.request
            compare(request > 0, data.step === "creating")
            IdleClock.saverStarted()
            backOnSheet(data.step)
            compare(sheet().busy, false)
            if (data.step === "creating") {
                Profiles.mockAnswerTry(request)
                tryCompare(createSpy, "count", 1)
                compare(createSpy.signalArguments[0][0], "ok")
                compare(toasts(), [], "an abandoned create says nothing")
                verify(sheet().shown && accept().activeFocus)
                noPinIsLeft("after the late answer")
                compare(find("rowNewName").value, "Not set", "Mira is there now: the draft was hers")
                compare(find("rowNewPin").checked, false)
            }
        }

        // The answer to a create that was given up clears the draft only when it made the profile and the draft is still its own.
        function test_a_late_answer_leaves_another_draft_alone_data() {
            return [{ tag: "refused", status: "failed", name: "Mira" }, { tag: "another name", status: "", name: "Miral" }]
        }
        function test_a_late_answer_leaves_another_draft_alone(data) {
            if (data.status)
                Profiles.mockFailGuests("createProfile", data.status, 1)
            goTo("creating")
            const request = sheet().flow.request
            IdleClock.saverStarted()
            backOnSheet("the saver")
            if (data.name !== "Mira") {
                for (let i = 0; i < 3; ++i)
                    keyClick(Qt.Key_Up)
                verify(find("rowNewName").activeFocus)
                keyClick(Qt.Key_Return)
                keyClick("l")
                keyClick(Qt.Key_Return)
            }
            Profiles.mockAnswerTry(request)
            tryCompare(createSpy, "count", 1)
            compare(createSpy.signalArguments[0][0], data.status || "ok")
            compare(find("rowNewName").value, data.name)
            verify(find("rowNewPin").checked)
            compare(line(), "")
        }

        // A notice lies over everything and keeps the keys, whatever closes under it; then they are the popup's.
        function test_the_saver_under_a_notice_moves_no_focus_data() { return stepRows() }
        function test_the_saver_under_a_notice_moves_no_focus(data) {
            goTo(data.step)
            const request = sheet().flow.request
            Thermal.mockSet("mock:cpu", "cpu", 96, "critical")
            const ok = find("thermalNoticeOk")
            tryVerify(() => ok.activeFocus, 2000)
            IdleClock.saverStarted()
            verify(!pad().shown)
            noPinIsLeft("under the notice")
            wait(50)
            verify(ok.activeFocus, "the notice keeps the focus")
            if (request > 0) {
                Profiles.mockAnswerTry(request)
                tryCompare(createSpy, "count", 1)
                verify(ok.activeFocus)
            }
            keyClick(Qt.Key_Return)
            tryVerify(() => accept().activeFocus, 2000, "back on the popup, on Create profile: " + Window.activeFocusItem)
        }

        function test_a_late_wrong_pin_opens_no_pad_under_the_screen_saver() {
            goTo("admin")
            for (let i = 0; i < 3; ++i)
                keyClick(Qt.Key_Backspace)
            Profiles.mockHoldTries(true)
            typePin("9999")
            const request = sheet().flow.request
            IdleClock.saverStarted()
            backOnSheet("the saver")
            Profiles.mockAnswerTry(request)
            tryCompare(createSpy, "count", 1)
            compare(createSpy.signalArguments[0][0], "wrong-pin")
            backOnSheet("the late answer")
            compare(line(), "")
        }

        // Settings stays open on a direct switch and for an admin who is one no more; the pane is then hidden, not gone.
        function test_another_person_closes_it_all_data() {
            return stepRows([{ name: "a switch", go: () => Profiles.switchTo("p2", "") },
                             { name: "a lost role", go: () => Profiles.mockSetRole("p1", "standard") }])
        }
        function test_another_person_closes_it_all(data) {
            goTo(data.step)
            const popup = sheet()
            const request = popup.flow.request
            data.go()
            tryVerify(() => !popup.shown, 2000)
            verify(!pad().shown && !entry().shown)
            noPinIsLeft(data.tag)
            compare(popup.flow.step, "idle")
            compare(popup.newName, "")
            compare(popup.newUsePin, false)
            compare(tc.shell.currentPage, "settings")
            tryVerify(() => find("categoryList").activeFocus, 2000, "the focus is on the categories")
            if (data.step === "creating") {
                Profiles.mockAnswerTry(request)
                tryCompare(createSpy, "count", 1)
                wait(0)
                verify(!popup.shown && !pad().shown && find("categoryList").activeFocus)
                compare(toasts(), [])
            }
        }

        function test_a_switch_closes_the_keyboard() {
            openSheet()
            keyClick(Qt.Key_Return)
            verify(entry().shown)
            const popup = sheet()
            Profiles.switchTo("p2", "")
            tryVerify(() => !popup.shown, 2000)
            verify(!entry().shown)
            tryVerify(() => find("categoryList").activeFocus, 2000)
        }

        // Lock closes Settings with all that stands in it. What the flow held is gone before the objects are.
        function test_lock_drops_the_pins_data() { return stepRows() }
        function test_lock_drops_the_pins(data) {
            goTo(data.step)
            const seen = []
            const flow = sheet().flow
            const p = pad()
            const look = () => seen.push([Profiles.activeProfile, flow.newPin, p.entered, p.firstEntry, p.shown])
            Profiles.activeProfileChanged.connect(look)
            try {
                Profiles.lock()
                tryVerify(() => seen.length > 0, 2000)
            } finally {
                Profiles.activeProfileChanged.disconnect(look)
            }
            compare(seen[0], ["", "", "", "", false])
            tryVerify(() => find("profileAddSheet") === null, 2000, "the popup went with Settings")
            tryVerify(() => find("profileList").activeFocus, 2000, "the picker has the focus: " + Window.activeFocusItem)
        }

        function test_a_refusal_drops_the_pins_data() {
            return [{ tag: "failed", status: "failed", line: "The profile could not be created. Try again." },
                    { tag: "not-allowed", status: "not-allowed", line: "Only an admin can do that." },
                    { tag: "name-taken", status: "name-taken", line: "Someone here is already called Mira." }]
        }
        function test_a_refusal_drops_the_pins(data) {
            goTo("admin")
            Profiles.mockFailGuests("createProfile", data.status, 1)
            typePin("4")
            tryCompare(createSpy, "count", 1)
            backOnSheet(data.tag, data.status === "name-taken" ? "rowNewName" : "formAccept")
            compare(line(), data.line)
            verify(find("formLineGlyph").visible)
            compare(toasts(), [])
            // The line stays until something is done about it.
            for (let i = 0; i < 3 && !find("rowNewPin").activeFocus; ++i)
                keyClick(data.status === "name-taken" ? Qt.Key_Down : Qt.Key_Up)
            compare(line(), data.line)
            keyClick(Qt.Key_Return)             // the switch
            compare(line(), "")
        }

        // The service looks at the name only after a right PIN.
        function test_a_name_somebody_has() {
            openSheet()
            typeNameToPin("ada")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            typePin("1234")
            tryCompare(createSpy, "count", 1)
            compare(line(), "Someone here is already called ada.")
            verify(find("rowNewName").activeFocus, "the name is what to change")
            compare(Profiles.profiles.length, 3)
        }

        function test_success_drops_the_pins_and_the_form() {
            goTo("creating")
            const popup = sheet()
            const lists = listSpy.count
            const tint = ProfileLooks.color(popup.newColor).value
            const picture = ProfileLooks.avatar(popup.newAvatar).picture
            verify(picture !== "", "the form has a random avatar")
            Profiles.mockAnswerTry(popup.flow.request)
            tryCompare(createSpy, "count", 1)
            compare(listSpy.count, lists, "the list has not been told yet")
            verify(!popup.shown)
            verify(find("rowAdd").activeFocus, "the focus is on Add profile")
            noPinIsLeft("success")
            compare(toasts(), ["Mira was created"])
            // About Mira, with the look she was made with: the list has not been told of her yet (RUY-2368).
            const disc = () => find("toastPerson")
            tryVerify(() => disc() !== null && disc().visible, 2000)
            compare(disc().picture.toString(), picture)
            fuzzyCompare(disc().color, Qt.color(tint), 0)
            compare(find("profilesMessage").visible, false)
            tryVerify(() => find("profileRow_p4") !== null, 2000)
            tryVerify(() => find("rowAdd").activeFocus, 1000, "and stays there when the list comes")
            tryVerify(() => isWhole(find("rowAdd"), find("paneProfiles").viewport), 1000, "in view")
            keyClick(Qt.Key_Return)
            compare(find("rowNewName").value, "Not set")
            compare(find("rowNewPin").checked, false)
        }

        // ---- a wrong admin PIN, a lockout ----

        function test_a_wrong_pin_asks_only_for_that_one_again() {
            goTo("admin")
            keyClick(Qt.Key_9)                  // 1239
            collectedSpy.target = pad()
            collectedSpy.clear()
            keyClick(Qt.Key_Enter)
            tryVerify(() => pad().shown, 2000)
            compare(part("pinMessage").text, "Wrong PIN. 4 attempts left.")
            compare(part("pinTitle").text, "Player One, enter your PIN")
            verify(findChild(pad(), "pinKeys").activeFocus)
            compare(pad().entered, "")
            keyClick(Qt.Key_1)
            compare(part("pinMessage").text, "", "typing clears it")
            keyClick(Qt.Key_Escape)
            typePin("1234")
            tryVerify(() => Profiles.profiles.length === 4, 2000)
            compare(collectedSpy.count, 2, "two admin PINs, and no new one")
            compare(Profiles.profiles[3].hasPin, true)
            Profiles.switchTo("p4", "2580")     // the new PIN is the one typed first
            tryCompare(Profiles, "activeProfile", "p4")
        }

        function test_a_lockout_counts_down_on_that_pad() {
            for (let i = 0; i < 4; ++i)
                Profiles.switchTo("p1", "0000")
            goTo("admin")
            keyClick(Qt.Key_9)
            keyClick(Qt.Key_Enter)
            tryVerify(() => pad().shown && pad().locked, 2000)
            verify(/^Too many attempts\. Try again in (30|29) s\.$/.test(part("pinMessage").text), part("pinMessage").text)
            compare(sheet().flow.newPin, "2580", "trying again needs it")
            pad().lockSecs = 0
            verify(pad().shown, "the pad waits")
            keyClick(Qt.Key_Escape)
            backOnSheet("Back from the lockout")
        }

        function test_an_admin_who_is_locked_out_already_sees_the_countdown_at_once() {
            for (let i = 0; i < 5; ++i)
                Profiles.switchTo("p1", "0000")
            openSheet()
            typeNameToPin("Mira")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            verify(pad().shown)
            tryVerify(() => pad().locked, 1000)
            compare(createSpy.count, 0)
        }

        function test_that_countdown_comes_after_a_new_pin_too() {
            for (let i = 0; i < 5; ++i)
                Profiles.switchTo("p1", "0000")
            openSheet()
            typeNameToPin("Mira")
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            typePin("2580")
            verify(!pad().locked)
            typePin("2580")
            compare(part("pinTitle").text, "Player One, enter your PIN")
            tryVerify(() => pad().locked, 1000)
            compare(createSpy.count, 0)
        }

        // The power card opens over anything; what comes meanwhile takes no keys from it.
        function test_a_wrong_pin_under_the_power_card_takes_no_keys() {
            goTo("admin")
            Profiles.mockHoldTries(true)
            keyClick(Qt.Key_9)
            keyClick(Qt.Key_Enter)
            const request = sheet().flow.request
            verify(request > 0)
            keyPress(Qt.Key_HomePage)
            const card = find("powerCard")
            tryVerify(() => card.shown && card.activeFocus, 3000)
            keyRelease(Qt.Key_HomePage)
            Profiles.mockAnswerTry(request)
            tryCompare(createSpy, "count", 1)
            verify(card.activeFocus, "the card keeps the keys")
            verify(!pad().shown)
            noPinIsLeft("under the card")
            compare(line(), "Wrong PIN. 4 attempts left.")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !card.shown && accept().activeFocus, 2000)
        }

        // ---- while it works, late answers ----

        function test_nothing_happens_while_it_works() {
            goTo("creating")
            verify(sheet().busy)
            compare(accept().text, "Creating…")
            verify(accept().busy && !accept().dimmed, "the label that says it stays at full contrast")
            verify(find("formCancel").dimmed)
            compare(find("formRows").opacity, Theme.disabledOpacity)
            verify(accept().activeFocus)
            compare(tc.shell.hintList, [])
            const x = find("formCancel").x
            acceptedSpy.target = sheet()
            acceptedSpy.clear()
            for (const key of [Qt.Key_Escape, Qt.Key_Backspace, Qt.Key_Return, Qt.Key_Up, Qt.Key_Right, Qt.Key_Left, Qt.Key_Down, Qt.Key_Menu])
                keyClick(key)
            verify(sheet().shown && sheet().busy && accept().activeFocus)
            compare(acceptedSpy.count, 0)
            compare(line(), "")
            verify(find("rowNewPin").checked)
            Profiles.mockAnswerTry(sheet().flow.request)
            tryVerify(() => !sheet().shown, 1000)
            compare(find("formCancel").x, x, "Cancel stands where it stood")
        }

        // A create given up under the screen saver, then a second one: each answer only counts for its own.
        function test_the_answer_to_an_abandoned_create_is_not_the_next_ones() {
            goTo("creating")
            const old = sheet().flow.request
            IdleClock.saverStarted()
            keyClick(Qt.Key_Escape)
            verify(!sheet().shown)
            keyClick(Qt.Key_Return)
            verify(sheet().shown)
            toAccept()
            keyClick(Qt.Key_Return)
            typePin("1111")
            typePin("1111")
            typePin("1234")
            const mine = sheet().flow.request
            verify(mine > old)
            Profiles.mockAnswerTry(old)
            tryCompare(createSpy, "count", 1)
            compare(createSpy.signalArguments[0][0], "ok")
            verify(sheet().shown && sheet().busy, "still waiting for its own")
            compare(toasts(), [])
            Profiles.mockAnswerTry(mine)
            tryCompare(createSpy, "count", 2)
            backOnSheet("its own answer", "rowNewName")
            compare(line(), "Someone here is already called Mira.")
        }

        function test_an_answer_after_closing_does_nothing() {
            goTo("creating")
            const old = sheet().flow.request
            IdleClock.saverStarted()
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Up)
            const row = find("profileRow_p3")
            verify(row.activeFocus)
            Profiles.mockAnswerTry(old)
            tryCompare(createSpy, "count", 1)
            verify(!sheet().shown)
            tryVerify(() => find("profileRow_p4") !== null)
            compare(toasts(), [])
            verify(!find("rowAdd").activeFocus)
        }

        // ---- the form ----

        function test_focus_walks_through_the_popup() {
            openSheet()
            keyClick(Qt.Key_Up)
            verify(find("rowNewName").activeFocus)
            keyClick(Qt.Key_Left)
            verify(find("rowNewName").activeFocus && sheet().shown)
            keyClick(Qt.Key_Down)
            verify(find("rowNewLook").activeFocus)
            keyClick(Qt.Key_Down)
            verify(find("rowNewPin").activeFocus)
            keyClick(Qt.Key_Down)
            verify(accept().activeFocus)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Left)
            verify(accept().activeFocus)
            keyClick(Qt.Key_Right)
            verify(find("formCancel").activeFocus)
            keyClick(Qt.Key_Right)
            verify(find("formCancel").activeFocus)
            keyClick(Qt.Key_Up)
            verify(find("rowNewPin").activeFocus)
            for (const key of [Qt.Key_PageUp, Qt.Key_PageDown, Qt.Key_Menu])
                keyClick(key)
            verify(find("rowNewPin").activeFocus && tc.shell.currentPage === "settings", "nothing leaks under it")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            verify(!sheet().shown)
            verify(find("rowAdd").activeFocus, "Cancel returns to Add profile")
        }

        function test_what_was_typed_is_kept_until_it_is_somebody_elses() {
            openSheet()
            typeNameToPin("Mira")
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Escape)
            verify(!sheet().shown)
            verify(find("rowAdd").activeFocus)
            const lists = listSpy.count
            Profiles.refresh()                  // the list again: activeProfileChanged comes with every one
            tryVerify(() => listSpy.count > lists)
            keyClick(Qt.Key_Return)
            compare(find("rowNewName").value, "Mira")
            compare(find("rowNewPin").checked, true)
            Profiles.refresh()
            wait(20)
            verify(sheet().shown, "nor does the list close it")
            // The keyboard given up: the name stays, the focus is back on its row.
            keyClick(Qt.Key_Return)
            for (let i = 0; i < 5; ++i)
                keyClick(Qt.Key_Backspace)
            compare(entry().text, "")
            keyClick(Qt.Key_Escape)
            verify(!entry().shown && find("rowNewName").activeFocus)
            compare(find("rowNewName").value, "Mira")
            // Settings closed and opened again: a new form.
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("page_settings") === null, 2000, "Settings is closed")
            openSheet()
            compare(find("rowNewName").value, "Not set")
            compare(find("rowNewPin").checked, false)
        }

        function test_blanks_are_no_name() {
            openSheet()
            typeName("  ")
            compare(find("rowNewName").value, "Not set")
            verify(accept().dimmed)
        }

        function test_create_without_a_name_says_so() {
            openSheet()
            toAccept()
            verify(accept().dimmed)
            const verbs = () => tc.shell.hintList.map(h => h.action)
            compare(verbs(), ["accept", "back"], "only A tells why")
            const place = () => ["formAccept", "formCard", "rowNewPin"].map(n => find(n).mapToItem(tc.shell, 0, 0).y + find(n).height)
            const before = place()
            verify(!find("formLineGlyph").visible)
            keyClick(Qt.Key_Return)
            compare(line(), "Enter a name first.")
            verify(find("formLineGlyph").visible, "the glyph comes with it")
            compare(place(), before)
            verify(accept().activeFocus && !pad().shown)
            compare(verbs(), ["back"], "the reason stands there now")
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Return)
            compare(line(), "", "gone when it opens again")
        }

        // One press, one step: a held key stops where its press led to.
        function test_held_keys_stop() {
            const win = tc.shell.Window.window
            goTo("first")
            for (let i = 0; i < 3; ++i)
                keyClick(Qt.Key_Escape)
            keySender.hold(win, Qt.Key_Escape, 5)
            backOnSheet("a held Back")
            keySender.hold(win, Qt.Key_Return, 5)
            verify(pad().shown)
            compare(pad().entered, "", "a held A types nothing")
        }

        function scrimShows(name) {
            const scrim = findChild(sheet(), name)
            return scrim.visible && scrim.parent.opacity > 0
        }
        function visibleScrims() { return ["formScrim", "pinScrim", "entryScrim"].filter(n => scrimShows(n)) }
        function test_one_scrim_and_one_part_at_a_time() {
            openSheet()
            tryCompare(sheet(), "opacity", 1)
            compare(visibleScrims(), ["formScrim"])
            keyClick(Qt.Key_Return)
            tryCompare(entry(), "opacity", 1)
            compare(visibleScrims(), ["formScrim"])
            verify(!find("formCard").visible, "the keyboard stands in the sheet's place")
            for (const ch of "Mira")
                keyClick(ch)
            keyClick(Qt.Key_Return)
            verify(find("formCard").visible)
            keyClick(Qt.Key_Return)                 // the look sheet, on the next row
            tryCompare(find("profileAddLook"), "opacity", 1)
            compare(visibleScrims(), ["formScrim"])
            verify(!find("lookScrim").visible && !find("formCard").visible, "the look sheet stands in the sheet's place")
            keyClick(Qt.Key_Escape)
            verify(find("formCard").visible && find("rowNewLook").activeFocus)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            for (const pin of ["2580", "2580", "1234"]) {
                tryCompare(pad(), "opacity", 1)
                compare(visibleScrims(), ["formScrim"])
                verify(!find("formCard").visible)
                Profiles.mockHoldTries(true)
                typePin(pin)
            }
            verify(find("formCard").visible)
            compare(visibleScrims(), ["formScrim"])
        }

        // ---- the avatar and the colour (RUY-2360, 04 §5.19) ----

        function look() { return find("profileAddLook") }

        // A new form shows a look nobody here has yet, and the profile gets that one; the next form another.
        function test_a_new_profile_starts_with_a_free_look() {
            Profiles.mockSetAvatar("p2", "fox")                     // the colours blue, red and teal are taken too
            tryVerify(() => Profiles.profiles[1].avatar === "fox")
            compare(Profiles.freshLook(), { avatar: "cat", color: "orange" })
            openSheet()
            compare(find("rowNewLook").value, "Cat")
            const disc = findChild(find("rowNewLook"), "lookRowDisc")
            verify(String(disc.picture).endsWith("/cat.png"), disc.picture)
            compare(String(disc.color), "#b5500a")
            typeName("Mira")
            toAccept()
            keyClick(Qt.Key_Return)
            typePin("1234")
            tryVerify(() => Profiles.profiles.length === 4, 2000)
            compare([Profiles.profiles[3].avatar, Profiles.profiles[3].color], ["cat", "orange"])
            tryVerify(() => find("rowAdd").activeFocus, 2000)
            keyClick(Qt.Key_Return)
            compare(find("rowNewLook").value, "Dog", "the next person gets another one")
        }

        // One look is left, then none: the last free one, then any (the mock: the first). Avatars and colours apart.
        function test_the_last_free_look_and_none_left() {
            const colors = Profiles.colors.map(c => c.id)
            const avatars = Profiles.avatars.map(a => a.id)
            const own = Profiles.profiles.map(p => p.color)
            const free = colors.filter(c => !own.includes(c))
            compare(own.length + free.length, 10)
            for (let i = 0; i < avatars.length; ++i) {
                if (i === free.length - 1)
                    compare(Profiles.freshLook().color, free[free.length - 1], "one colour is left")
                if (i === avatars.length - 1)
                    compare(Profiles.freshLook().avatar, avatars[i], "one avatar is left")
                Profiles.createProfile("p1", "1234", { name: "Person " + i, role: "standard", avatar: avatars[i],
                                                       color: free[Math.min(i, free.length - 1)] }, "")
                tryVerify(() => Profiles.profiles.length === 4 + i, 2000)
                if (i === free.length - 1)
                    compare(Profiles.freshLook().color, colors[0], "every colour is taken")
            }
            compare(Profiles.freshLook(), { avatar: avatars[0], color: colors[0] })
        }

        // Before a name is typed "Your letter" has no letter: the person glyph on the chosen colour stands for it, in the row,
        // the grid and the preview; never an empty disc, and never the guest's grey. The preview has no name line then.
        function test_your_letter_before_there_is_a_name_data() {
            return [{ tag: "no name", name: "" }, { tag: "blanks", name: "  " }, { tag: "a name", name: "Mira" }]
        }
        function test_your_letter_before_there_is_a_name(data) {
            host.width = 1920
            host.height = 1080
            openSheet()
            sheet().newName = data.name
            sheet().newAvatar = ""
            const named = data.name.trim() !== ""
            const mark = named ? "letter M" : "glyph"
            const inRow = findChild(find("rowNewLook"), "lookRowDisc")
            tryVerify(() => discShows(inRow) === mark, 1000, "in the row: " + discShows(inRow))
            verify(Qt.colorEqual(inRow.color, "#b5500a"), "on the chosen colour")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            verify(look().shown && find("lookAvatar_").activeFocus)
            for (const disc of [find("lookAvatar_"), find("lookPreviewDisc")]) {
                compare(discShows(disc), mark)
                verify(Qt.colorEqual(disc.fill, "#b5500a"), "on the chosen colour")
            }
            compare(find("lookPreviewName").visible, named)
            compare(find("lookWord").text, "Your letter")
            compare(discShows(find("lookAvatar_fox")), "")
            const red = find("lookColor_red")
            verify(findChild(red, "lookPlain").visible && discShows(red) === "", "a colour has nobody on it")
        }
        function discShows(item) {
            const letter = findChild(item, "personInitial")
            const glyph = findChild(item, "personGlyph")
            return [letter.visible ? "letter " + letter.text : "", glyph.visible ? "glyph" : ""].filter(s => s !== "").join(" and ")
        }

        // What is chosen in the sheet is the new profile's; the focus is on the row again. Closed and opened, the form keeps it.
        function test_the_look_is_chosen_in_its_sheet() {
            openSheet()
            typeName("Mira")
            keyClick(Qt.Key_Return)
            verify(look().shown)
            compare(look().personName, "Mira")
            verify(find("lookAvatar_fox").activeFocus, "on the avatar it has")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            verify(look().shown && find("lookAvatar_cat").activeFocus && find("lookAvatar_cat").chosen, "chosen at once, and it stays open")
            for (let i = 0; i < 6 && !look().onColors; ++i)
                keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Right)
            const color = look().seenColor.id
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Escape)
            verify(!look().shown && sheet().shown)
            verify(find("rowNewLook").activeFocus, "the focus is on its row")
            compare(find("rowNewLook").value, "Cat")
            compare(sheet().newColor, color)
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Return)
            compare([sheet().newAvatar, sheet().newColor], ["cat", color], "the draft keeps it")
            toAccept()
            keyClick(Qt.Key_Return)
            typePin("1234")
            tryVerify(() => Profiles.profiles.length === 4, 2000)
            compare([Profiles.profiles[3].avatar, Profiles.profiles[3].color], ["cat", color])
        }

        // A lock, a switch and a lost role close the look sheet with the popup.
        function test_another_person_closes_the_look_sheet_data() {
            return [{ tag: "a switch", go: () => Profiles.switchTo("p2", "") },
                    { tag: "a lost role", go: () => Profiles.mockSetRole("p1", "standard") },
                    { tag: "a lock", go: () => Profiles.lock(), locked: true }]
        }
        function test_another_person_closes_the_look_sheet(data) {
            openSheet()
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            const popup = sheet()
            const over = look()
            verify(over.shown)
            data.go()
            if (data.locked) {
                tryVerify(() => find("profileList").activeFocus, 2000, "the picker has the focus")
            } else {
                tryVerify(() => !popup.shown && !over.shown, 2000)
                tryVerify(() => find("categoryList").activeFocus, 2000, "the focus is on the categories")
            }
        }

        // ---- every size ----

        function sizes() {
            const rows = []
            for (const h of [1080, 720])
                for (const size of [100, 125, 150, 200])
                    for (const edge of [0.05, 0.1])
                        rows.push({ tag: h + "p, " + size + " %, edge " + edge, h: h, size: size, edge: edge })
            return rows
        }
        function resize(h, size) {
            host.width = h * 16 / 9
            host.height = h
            Display.setUiScale(size)
        }
        function checkSheet(where, top, bottom) {
            const u = tc.shell.u
            const card = find("formCard")
            const cancel = find("formCancel")
            tryVerify(() => card.y >= top - 1 && card.y + card.height <= bottom + 1, 1000,
                      where + ": " + card.y + " to " + (card.y + card.height) + " in " + top + " to " + bottom)
            fuzzyCompare(card.y + card.height / 2, (top + bottom) / 2, 1)
            verify(card.x >= 48 * u - 1 && card.x + card.width <= tc.shell.width - 48 * u + 1)
            const end = cancel.mapToItem(card, cancel.width, cancel.height)
            verify(end.x <= card.width - Theme.spaceXl * sheet().du + 1, "the buttons fit")
            verify(end.y <= card.height)
        }
        function test_the_sheet_lies_in_the_band_data() { return sizes() }
        function test_the_sheet_lies_in_the_band(data) {
            resize(data.h, data.size)
            DeviceSettings.overscan = data.edge
            openSheet()
            const u = tc.shell.u
            fuzzyCompare(u, data.h / 1080 * data.size / 100, 0.001)
            const card = find("formCard")
            const top = Theme.bandTop(tc.shell.height)
            const bottom = Theme.bandBottom(tc.shell.height, u)
            if (data.size === 100) {
                tryVerify(() => Math.abs(card.height - 616 * u) < 1, 1000, "616 high: " + card.height / u)
                fuzzyCompare(card.width, 996 * u, 0.5)
                compare(sheet().du, u)
            }
            const rowsPane = find("formRows")
            checkSheet("Name", top, bottom)
            for (const name of ["rowNewName", "rowNewLook"])
                tryVerify(() => isWhole(find(name), rowsPane.viewport), 1000, name + " is in view from the start")
            for (const name of ["rowNewName", "rowNewLook", "rowNewPin"]) {
                const row = find(name)
                verify(row.activeFocus)
                tryVerify(() => isWhole(row, rowsPane.viewport), 1000, name + " is whole")
                keyClick(Qt.Key_Down)
            }
            verify(accept().activeFocus)
            checkSheet("the buttons", top, bottom)
        }

        // A long name is cut, never the sentence.
        function test_the_taken_name_leaves_the_sentence_whole_data() {
            const rows = []
            for (const lang of ["en", "tr"])
                for (const r of sizes())
                    rows.push(Object.assign({}, r, { tag: lang + ", " + r.tag, lang: lang }))
            return rows
        }
        function test_the_taken_name_leaves_the_sentence_whole(data) {
            resize(data.h, data.size)
            DeviceSettings.overscan = data.edge
            DeviceSettings.language = data.lang
            openSheet()
            sheet().line = ProfileStatus.describeCreate("name-taken", 0, 0, "Mehmet Ali Yilmaz-Kucukoglu De")
            compare(find("formLine").truncated, false, line())
            sheet().line = ProfileStatus.describeCreate("name-taken", 0, 0, "Mehmet Ali Yilmaz-Kucukoglu Demir")
            verify(line().includes("Mehmet Ali Yilmaz-Kucukoglu D…"), line())
            compare(find("formLine").truncated, false, line())
        }

        // ---- screenshots ----

        function shoot(name) {
            wait(600)
            Discs.settle(tc, tc.shell, "add-profile-" + name)
            grabImage(tc.shell).save(shotsDir + "/40-add-profile-" + name + ".png")
        }
        // Every step at one size; `few`: the sheet without and with the reason, the keyboard, filled in and a pad only.
        function shootSteps(tag, few) {
            openSheet()
            clearToasts()
            shoot("1-empty-" + tag)
            sheet().newAvatar = ""
            shoot("1b-letter-no-name-" + tag)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            shoot("1c-look-no-name-" + tag)
            keyClick(Qt.Key_Escape)
            sheet().newAvatar = "fox"
            toAccept()
            keyClick(Qt.Key_Return)
            shoot("2-no-name-" + tag)
            for (let i = 0; i < 3; ++i)
                keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Return)
            for (const ch of "Mira")
                keyClick(ch)
            shoot("3-keyboard-" + tag)
            keyClick(Qt.Key_Return)
            shoot("3b-look-row-" + tag)
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Right)
            shoot("3c-look-" + tag)
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Down)
            shoot("4-ready-" + tag)
            keyClick(Qt.Key_Return)
            digits("25")
            shoot("5-choose-" + tag)
            if (few)
                return
            typePin("80")
            shoot("6-repeat-" + tag)
            typePin("2581")
            shoot("7-no-match-" + tag)
            typePin("2580")
            typePin("2580")
            shoot("8-admin-" + tag)
            typePin("9999")
            tryVerify(() => pad().shown, 2000)
            shoot("9-wrong-" + tag)
            Profiles.mockFailGuests("createProfile", "failed", 1)
            typePin("1234")
            tryVerify(() => line() !== "", 2000)
            shoot("10-error-" + tag)
            Profiles.mockFailGuests("createProfile", "name-taken", 1)
            keyClick(Qt.Key_Return)
            typePin("2580")
            typePin("2580")
            typePin("1234")
            tryVerify(() => find("rowNewName").activeFocus, 2000)
            shoot("13-taken-" + tag)
            toAccept()
            keyClick(Qt.Key_Return)
            typePin("2580")
            typePin("2580")
            Profiles.mockHoldTries(true)
            typePin("1234")
            shoot("11-creating-" + tag)
            Profiles.mockAnswerTry(sheet().flow.request)
            tryVerify(() => !sheet().shown, 2000)
            shoot("12-done-" + tag)
            for (let i = 0; i < 5; ++i)
                Profiles.switchTo("p1", "0000")
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Return)
            for (const ch of "Deniz")
                keyClick(ch)
            keyClick(Qt.Key_Return)
            toAccept()
            keyClick(Qt.Key_Return)
            tryVerify(() => pad().locked, 2000)
            clearToasts()
            shoot("14-lockout-" + tag)
        }
        function shots(lang, h, size, theme, few) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            resize(h, size)
            DeviceSettings.language = lang
            DeviceSettings.theme = theme
            tryCompare(Theme, "mix", 1, 3000)           // the sheet keeps the backdrop of its opening
            shootSteps(lang + "-" + h + "p-" + size + (theme === "daylight" ? "-daylight" : ""), few)
        }
        function test_zz_screenshots_en() { shots("en", 1080, 100, "dreamglass", false) }
        function test_zz_screenshots_tr() { shots("tr", 1080, 100, "dreamglass", false) }
        function test_zz_screenshots_daylight() { shots("en", 1080, 100, "daylight", false) }
        function test_zz_screenshots_720() { shots("tr", 720, 100, "dreamglass", true) }
        function test_zz_screenshots_125() { shots("tr", 1080, 125, "dreamglass", true) }
        function test_zz_screenshots_150() { shots("tr", 1080, 150, "dreamglass", true) }
        function test_zz_screenshots_200() { shots("tr", 1080, 200, "dreamglass", false) }
    }
}
