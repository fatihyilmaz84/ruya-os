import QtQuick
import QtTest
import RuyaShell
import "ZonePaging.js" as ZonePaging

// First-boot setup (T-106): with no profiles the shell shows the setup wizard instead of the
// picker, and the whole flow works with controller keys only (arrows, Return = Accept,
// Escape = Back, Menu = Start). Steps: 0 welcome, 1 language, 2 time zone (T-213), 3 network,
// 4 create the admin, 5 done. Own file: it creates a profile and changes the language, and each file gets
// a fresh engine; the mock is also reset before every test.
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    SignalSpy { id: createSpy; target: Profiles; signalName: "createFinished" }

    TestCase {
        id: tc
        name: "Setup"
        when: windowShown

        property Shell shell: null

        function find(name) { return findChild(tc.shell, name) }
        function setup() { return find("setup") }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            Bluetooth.mockReset()
            tryVerify(() => Bluetooth.inputKnown && Bluetooth.inputPresent && Bluetooth.controllerPairing === "idle")
            Profiles.lock()
            Profiles.resetMockForTests("empty")
            tryVerify(() => Profiles.profiles.length === 0)
            createSpy.clear()
            DeviceSettings.language = "en"
            TimeZone.mockReset()
        }

        function cleanup() {
            Profiles.mockHoldTries(false)
            Display.setUiScale(0)
            DeviceSettings.overscan = 0.05
            DeviceSettings.theme = "dreamglass"
            host.width = 1280
            host.height = 720
        }

        function startShell() {
            tc.shell = createTemporaryObject(shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.available)
        }

        // Presses Accept until the wizard is on `target`, checking each step on the way. The time
        // zone step is passed with Start (skip), which leaves the zone alone.
        function goToStep(target) {
            for (let i = 0; i < 7 && setup().step < target; ++i) {
                const before = setup().step
                keyClick(before === 2 ? Qt.Key_Menu : Qt.Key_Return)
                tryCompare(setup(), "step", before + 1)
            }
            compare(setup().step, target)
        }

        // D-pad over the PIN pad keypad (3 columns: 1-9, then Del 0 OK).
        function padPress(label) {
            const order = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "del", "0", "ok"]
            const target = order.indexOf(label)
            verify(target >= 0)
            const pad = find("setupPinPad")
            const keys = findChild(pad, "pinKeys")
            verify(pad.shown, "the PIN pad is open")
            for (let step = 0; step < 12; ++step) {
                if (keys.currentIndex === target)
                    break
                const row = Math.floor(keys.currentIndex / 3)
                const targetRow = Math.floor(target / 3)
                const before = keys.currentIndex
                if (row !== targetRow)
                    keyClick(row < targetRow ? Qt.Key_Down : Qt.Key_Up)
                else
                    keyClick(keys.currentIndex % 3 < target % 3 ? Qt.Key_Right : Qt.Key_Left)
                if (keys.currentIndex === before)
                    fail("PIN pad key navigation is stuck at " + before + " going to " + label)
            }
            compare(keys.currentIndex, target)
            keyClick(Qt.Key_Return)
        }

        function enterPin(pin) {
            for (const d of pin)
                padPress(d)
            padPress("ok")
        }

        // D-pad over the on-screen keyboard.
        function keyboardGoTo(entry, value) {
            let target = null
            for (let r = 0; r < entry.rows.length && !target; ++r) {
                const c = entry.rows[r].keys.findIndex(k => k.value === value)
                if (c >= 0)
                    target = { row: r, col: c }
            }
            verify(target !== null, "keyboard has '" + value + "'")
            for (let step = 0; step < 60; ++step) {
                if (entry.focusRow === target.row && entry.focusCol === target.col)
                    return
                if (entry.focusRow !== target.row) {
                    keyClick(entry.focusRow < target.row ? Qt.Key_Down : Qt.Key_Up)
                } else {
                    const n = entry.rows[target.row].keys.length
                    const right = (target.col - entry.focusCol + n) % n
                    keyClick(right <= n - right ? Qt.Key_Right : Qt.Key_Left)
                }
            }
            fail("could not reach '" + value + "'")
        }

        // On step 4 with the name row focused: open the keyboard, type, Done.
        function typeName(text) {
            keyClick(Qt.Key_Return)
            const entry = find("setupNameEntry")
            tryVerify(() => entry.shown, 2000, "the keyboard opens")
            for (const ch of text) {
                if (ch !== ch.toLowerCase()) {
                    keyboardGoTo(entry, "shift")
                    keyClick(Qt.Key_Return)
                }
                keyboardGoTo(entry, ch.toLowerCase())
                keyClick(Qt.Key_Return)
            }
            keyboardGoTo(entry, "done")
            keyClick(Qt.Key_Return)
            tryVerify(() => !entry.shown)
        }

        // ---- acceptance criteria ----

        // The service's answer comes while the power card is up (RUY-2117): the card keeps the keys, and Back is on the step
        // the answer led to.
        function test_the_answer_comes_under_the_power_card_data() { return [{ tag: "ok", ok: true }, { tag: "refused", ok: false }] }
        function test_the_answer_comes_under_the_power_card(data) {
            startShell()
            setup().step = setup().stepAdmin
            setup().adminName = "Fay"
            setup().focusStep()
            keyPress(Qt.Key_HomePage)
            const card = find("powerCard")
            tryVerify(() => card.shown && card.activeFocus, 3000)
            keyRelease(Qt.Key_HomePage)
            setup().busy = true
            Profiles.createProfile("", "", { name: "Fay", role: "admin" }, data.ok ? "1234" : "1")
            tryCompare(createSpy, "count", 1)
            wait(50)
            verify(card.shown && card.activeFocus, "the card keeps the keys")
            compare(setup().step, data.ok ? setup().stepDone : setup().stepAdmin)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !card.shown && setup().activeFocus, 2000)
            if (data.ok) {
                keyClick(Qt.Key_Return)             // the last step has the keys: it ends the setup
                tryVerify(() => !tc.shell.setupActive, 2000)
            }
        }
        // The PIN pad went away under the card and left nothing to go back to.
        function test_the_power_card_goes_back_to_the_step() {
            startShell()
            setup().step = setup().stepAdmin
            const pad = find("setupPinPad")
            pad.collect("Choose a PIN", "")
            tryVerify(() => pad.shown && pad.activeFocus, 2000)
            keyPress(Qt.Key_HomePage)
            tryVerify(() => find("powerCard").activeFocus, 3000)
            keyRelease(Qt.Key_HomePage)
            pad.shown = false
            tryVerify(() => !pad.visible, 2000)
            keyClick(Qt.Key_Escape)
            tryVerify(() => setup().activeFocus && !pad.activeFocus, 2000)
        }

        function test_setup_shown_when_no_profiles() {
            startShell()
            tryVerify(() => setup().visible, 2000, "the wizard is shown")
            verify(!find("profilePicker").visible, "not the picker")
            verify(!find("profilePicker").enabled)
            compare(setup().step, 0)
            verify(setup().activeFocus, "the wizard has focus")
            compare(find("setupStepLabel").text, "Step 1 of 6")
        }

        function test_seeded_mock_never_shows_setup() {
            Profiles.resetMockForTests("seeded")
            tryVerify(() => Profiles.profiles.length === 3)
            startShell()
            tryVerify(() => find("profilePicker").visible)
            verify(!setup().visible)
            verify(find("profileList").activeFocus)
        }

        function test_language_choice() {
            startShell()
            goToStep(1)
            tryVerify(() => find("setupLanguageRow").activeFocus, 2000, "the language row has focus")
            compare(DeviceSettings.language, "en")
            keyClick(Qt.Key_Right)
            compare(DeviceSettings.language, "tr")
            compare(find("setupLanguageRow").value, "tr")
            keyClick(Qt.Key_Left)
            compare(DeviceSettings.language, "en")
            keyClick(Qt.Key_Right)
            compare(DeviceSettings.language, "tr")

            // An invalid value is rejected and leaves the old one.
            ignoreWarning(new RegExp("rejecting invalid language"))
            DeviceSettings.language = "xx"
            compare(DeviceSettings.language, "tr")
            tryCompare(find("setupLanguageRow"), "value", "tr")
        }

        function test_full_setup_flow() {
            startShell()
            goToStep(4)
            tryVerify(() => find("setupNameRow").activeFocus, 2000, "the name row has focus")
            compare(find("setupNameRow").kind, "page")
            compare(find("setupCreateRow").kind, "action")
            compare(find("setupCreateRow").primary, true, "the last row is primaryFill")
            typeName("Owner")
            compare(setup().adminName, "Owner")
            tryVerify(() => find("setupCreateRow").activeFocus, 2000, "focus moves on to the PIN row")

            keyClick(Qt.Key_Return)
            tryVerify(() => find("setupPinPad").shown, 2000, "the PIN pad opens")
            compare(find("setupPinPad").mode, "collect-confirm")
            enterPin("2468")
            enterPin("2468")

            tryCompare(setup(), "step", 5)
            compare(Profiles.profiles.length, 1)
            compare(Profiles.profiles[0].name, "Owner")
            compare(Profiles.profiles[0].role, "admin")
            compare(Profiles.profiles[0].hasPin, true)
            verify(setup().visible, "the Done step stays; no flash of the picker")
            verify(!find("profilePicker").enabled)
            compare(Profiles.activeProfile, "", "setup does not sign anyone in")

            keyClick(Qt.Key_Return)
            tryVerify(() => !setup().visible, 2000, "the wizard is gone")
            tryVerify(() => find("profilePicker").visible && find("profilePicker").enabled)
            tryVerify(() => find("profileList").activeFocus, 2000, "the picker has focus")
            compare(find("profileList").count, 1, "the picker shows exactly the new profile")

            // The PIN really is 2468.
            keyClick(Qt.Key_Return)
            tryVerify(() => find("pinPad").shown)
            for (const d of "2468")
                keyClick(d)
            keyClick(Qt.Key_Enter)
            tryCompare(Profiles, "activeProfile", "p1")
        }

        // T-179: Backspace is Back, like Esc.
        function test_backspace_goes_back_a_step() {
            startShell()
            goToStep(3)
            keyClick(Qt.Key_Backspace)
            tryCompare(setup(), "step", 2)
            tryVerify(() => find("setupZoneRegions").activeFocus)
            keyClick(Qt.Key_Backspace)
            tryCompare(setup(), "step", 1)
            tryVerify(() => find("setupLanguageRow").activeFocus)
            keyClick(Qt.Key_Backspace)
            tryCompare(setup(), "step", 0)
            keyClick(Qt.Key_Backspace)                        // nothing before the welcome step
            compare(setup().step, 0)
        }

        function test_back_navigation() {
            startShell()
            keyClick(Qt.Key_Escape)                           // nothing before the welcome step
            compare(setup().step, 0)

            goToStep(1)
            keyClick(Qt.Key_Right)                            // Türkçe
            compare(DeviceSettings.language, "tr")
            goToStep(4)
            typeName("Ab")

            keyClick(Qt.Key_Escape)                           // 4 -> 3
            tryCompare(setup(), "step", 3)
            keyClick(Qt.Key_Escape)                           // 3 -> 2 (time zone)
            tryCompare(setup(), "step", 2)
            keyClick(Qt.Key_Escape)                           // 2 -> 1
            tryCompare(setup(), "step", 1)
            tryVerify(() => find("setupLanguageRow").activeFocus)
            compare(DeviceSettings.language, "tr", "the language is kept")
            keyClick(Qt.Key_Escape)                           // 1 -> 0
            tryCompare(setup(), "step", 0)

            goToStep(4)
            compare(setup().adminName, "Ab", "the name is kept")
            tryVerify(() => find("setupCreateRow").activeFocus, 2000, "focus is on the PIN row once a name is set")
            compare(Profiles.profiles.length, 0, "going back and forth creates nothing")
        }

        function test_name_is_required() {
            startShell()
            goToStep(4)
            keyClick(Qt.Key_Down)                             // past the look row
            keyClick(Qt.Key_Down)                             // to the PIN row
            tryVerify(() => find("setupCreateRow").activeFocus)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("setupMessage").text === "Enter a name first.")
            verify(!find("setupPinPad").shown, "no PIN pad without a name")
            compare(createSpy.count, 0)
        }

        function test_cancelling_the_pin_pad_creates_nothing() {
            startShell()
            goToStep(4)
            typeName("Owner")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("setupPinPad").shown)
            keyClick(Qt.Key_Escape)                           // Back on an empty pad
            tryVerify(() => !find("setupPinPad").shown)
            tryVerify(() => find("setupCreateRow").activeFocus, 2000, "focus returns to the PIN row")
            compare(setup().step, 4)
            compare(createSpy.count, 0)
            compare(Profiles.profiles.length, 0)
        }

        function test_error_is_shown_and_can_be_retried() {
            startShell()
            goToStep(4)
            setup().adminName = "x".repeat(40)                // the keyboard stops at 32; the service refuses this
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            tryVerify(() => find("setupCreateRow").activeFocus)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("setupPinPad").shown)
            enterPin("2468")
            enterPin("2468")
            tryVerify(() => find("setupMessage").text.indexOf("isn't allowed") >= 0, 3000)
            compare(setup().step, 4)
            tryVerify(() => find("setupCreateRow").activeFocus, 2000, "focus is back on the PIN row")
            compare(Profiles.profiles.length, 0)

            setup().adminName = "Owner"                       // fix it and try again
            keyClick(Qt.Key_Return)
            tryVerify(() => find("setupPinPad").shown)
            enterPin("2468")
            enterPin("2468")
            tryCompare(setup(), "step", 5)
            compare(Profiles.profiles.length, 1)
        }

        // RUY-1347: a create the service could not finish (`failed`, or a status the wizard has no
        // sentence for) says what to do and shows the status on the details line; Try again works.
        function test_a_failed_create_says_try_again_with_the_status_as_detail() {
            startShell()
            goToStep(4)
            typeName("Owner")
            for (const status of ["failed", "full"]) {
                Profiles.mockFailGuests("createProfile", status, 1)
                keyClick(Qt.Key_Return)
                tryVerify(() => find("setupPinPad").shown)
                enterPin("2468")
                enterPin("2468")
                tryCompare(find("setupMessage"), "text", "The profile could not be created. Try again.", 3000)
                compare(find("setupMessageDetail").text, "Details: " + status)
                compare(setup().step, 4)
                tryVerify(() => find("setupCreateRow").activeFocus, 2000, "focus is back on the PIN row")
                compare(Profiles.profiles.length, 0)
            }

            // A status with its own sentence has no details line, and the next try clears both.
            setup().adminName = "x".repeat(40)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("setupPinPad").shown)
            enterPin("2468")
            enterPin("2468")
            tryVerify(() => find("setupMessage").text.indexOf("isn't allowed") >= 0, 3000)
            compare(find("setupMessageDetail").text, "")

            setup().adminName = "Owner"
            Profiles.mockFailGuests("createProfile", "failed", 1)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("setupPinPad").shown)
            compare(find("setupMessage").text, "", "a new try clears the message")
            compare(find("setupMessageDetail").text, "", "and its details")
            enterPin("2468")
            enterPin("2468")
            tryCompare(find("setupMessageDetail"), "text", "Details: failed", 3000)
            keyClick(Qt.Key_Return)                           // Try again: the service answers this time
            tryVerify(() => find("setupPinPad").shown)
            enterPin("2468")
            enterPin("2468")
            tryCompare(setup(), "step", 5)
            compare(Profiles.profiles.length, 1)
        }

        function test_create_failure_copy_is_translated() {
            DeviceSettings.language = "tr"
            compare(ProfileStatus.describeCreate("failed", 0, 0), "Profil oluşturulamadı. Yeniden deneyin.")
            compare(ProfileStatus.detail("failed"), "Ayrıntılar: failed")
            compare(ProfileStatus.describeCreate("invalid", 0, 0), ProfileStatus.describe("invalid", 0, 0))
            compare(ProfileStatus.detail("invalid"), "")
            DeviceSettings.language = "en"
            compare(ProfileStatus.describeCreate("failed", 0, 0), "The profile could not be created. Try again.")
        }

        // The hint bar as "accept Next|back Back", from the bar's own delegates.
        function hintsShown() {
            const bar = find("hintBar")
            if (!bar.visible)
                return ""
            const parts = []
            for (const b of ["accept", "back", "options", "done"]) {
                const h = findChild(bar, "hint_" + b)
                if (h)
                    parts.push(b + " " + h.verb)
            }
            return parts.join("|")
        }

        function test_hints_follow_the_step() {
            startShell()
            compare(hintsShown(), "accept Next", "welcome: nothing to go back to")
            goToStep(1)
            compare(hintsShown(), "accept Next|back Back")
            goToStep(2)
            compare(hintsShown(), "accept Select|back Back|options Skip", "time zone: Start skips it")
            goToStep(3)
            compare(hintsShown(), "accept Next|back Back")
            goToStep(4)
            compare(hintsShown(), "accept Select|back Back")
            keyClick(Qt.Key_Return)                           // the name row opens the keyboard
            tryVerify(() => find("setupNameEntry").shown, 2000, "the keyboard opens")
            // The bar says what the keyboard says (T-285); Setup.hints has no branch of its own for it.
            compare(hintsShown(), "accept Type|back Cancel|done Done")
            compare(setup().hints.map(h => (h.action ?? h.actions.join("_")) + " " + h.text).join("|"), "accept Select|back Back",
                    "Setup.hints does not answer for the keyboard")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("setupNameEntry").shown, 2000)
            compare(hintsShown(), "accept Select|back Back")
            setup().adminName = "Owner"
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("setupPinPad").shown, 2000)
            compare(hintsShown(), "accept Select|back Back")
            keyClick(Qt.Key_2)
            compare(hintsShown(), "accept Select|back Delete", "a digit typed: Back deletes it")
            keyClick(Qt.Key_Backspace)
            compare(hintsShown(), "accept Select|back Back")
            enterPin("2468")
            enterPin("2468")
            tryCompare(setup(), "step", 5)
            compare(hintsShown(), "accept Next", "done: the account exists, no Back")
        }

        // ---- RUY-2482: the look (04 section 5.19) ----

        function focused(name) { tryVerify(() => find(name).activeFocus, 2000, name + " has the focus") }
        function look() { return { avatar: setup().adminAvatar, color: setup().adminColor } }
        function compareLook(expected, what) {
            compare(setup().adminAvatar, expected.avatar, what + ": avatar")
            compare(setup().adminColor, expected.color, what + ": colour")
        }
        // The row and the disc show what the wizard holds.
        function compareShown(expected) {
            const row = find("setupLookRow")
            compare(row.avatar, expected.avatar)
            compare(row.colorId, expected.color)
            compare(row.value, ProfileLooks.avatar(expected.avatar).name)
            const disc = find("setupDisc")
            compare(disc.picture, ProfileLooks.avatar(expected.avatar).picture)
            compare(disc.fill, ProfileLooks.color(expected.color).value)
        }
        // From the look row: open the sheet, choose the avatar next to the chosen one and the colour next to it, close.
        function chooseAnotherLook() {
            const before = look()
            keyClick(Qt.Key_Return)
            tryVerify(() => find("setupLook") !== null && find("setupLook").shown && find("setupLook").activeFocus, 2000,
                      "the sheet has the focus")
            const sheet = find("setupLook")
            compare(sheet.avatar, before.avatar, "it shows the look the step has")
            focused("lookAvatar_" + ProfileLooks.avatars[sheet.chosenAvatar].id)
            compare(hintsShown(), "accept Choose|back Close")
            keyClick(Qt.Key_Right)
            focused("lookAvatar_" + ProfileLooks.avatars[sheet.chosenAvatar + 1].id)
            keyClick(Qt.Key_Return)
            tryVerify(() => setup().adminAvatar !== before.avatar, 2000, "A chooses the avatar")
            verify(sheet.shown, "and the sheet stays")
            for (let i = 0; i < 6 && !sheet.onColors; ++i)
                keyClick(Qt.Key_Down)
            verify(sheet.onColors, "Down reaches the colours")
            focused("lookColor_" + Profiles.colors[sheet.chosenColor].id)
            const step = sheet.chosenColor === Profiles.colors.length - 1 ? Qt.Key_Left : Qt.Key_Right
            keyClick(step)
            focused("lookColor_" + Profiles.colors[sheet.colorAt].id)
            keyClick(Qt.Key_Return)
            tryVerify(() => setup().adminColor !== before.color, 2000, "A chooses the colour")
            keyClick(Qt.Key_Escape)                           // B: from the sheet to the row
            tryVerify(() => !sheet.shown)
            focused("setupLookRow")
            compare(setup().step, setup().stepAdmin, "the sheet does not leave the step")
            return look()
        }

        function test_the_look_is_drawn_once_and_chosen_with_controller_keys() {
            const fresh = Profiles.freshLook()
            startShell()
            compareLook(fresh, "drawn when the wizard opens")
            goToStep(4)
            focused("setupNameRow")
            compareShown(fresh)
            verify(find("setupDisc").visible)
            verify(!findChild(find("setupLookRow"), "lookRowDisc").visible, "one disc: the large one")
            compare(find("setupCreateRow").dimmed, true, "no name yet")
            keyClick(Qt.Key_Down)
            focused("setupLookRow")
            compare(hintsShown(), "accept Select|back Back")
            keyClick(Qt.Key_Down)
            focused("setupCreateRow")
            compare(hintsShown(), "accept Select|back Back", "dimmed, but the reason is not on the screen yet")
            keyClick(Qt.Key_Return)                           // it says why when pressed
            tryCompare(find("setupMessage"), "text", "Enter a name first.")
            verify(!find("setupPinPad").shown)
            compare(hintsShown(), "back Back", "the reason stands there: no A")
            keyClick(Qt.Key_Up)
            focused("setupLookRow")
            const chosen = chooseAnotherLook()
            compareShown(chosen)
            keyClick(Qt.Key_Up)
            focused("setupNameRow")
            typeName("Owner")
            focused("setupCreateRow")
            compare(find("setupCreateRow").dimmed, false)

            keyClick(Qt.Key_Escape)                           // B: the step before
            tryCompare(setup(), "step", 3)
            keyClick(Qt.Key_Return)
            tryCompare(setup(), "step", 4)
            focused("setupCreateRow")
            compareLook(chosen, "after Back")
            compareShown(chosen)
            keyClick(Qt.Key_Up)
            focused("setupLookRow")
            keyClick(Qt.Key_Down)
            focused("setupCreateRow")
        }

        function test_create_gets_exactly_the_look_shown_also_after_a_refusal() {
            startShell()
            goToStep(4)
            keyClick(Qt.Key_Down)
            focused("setupLookRow")
            const chosen = chooseAnotherLook()
            keyClick(Qt.Key_Up)
            focused("setupNameRow")
            typeName("Owner")
            focused("setupCreateRow")
            Profiles.mockFailGuests("createProfile", "failed", 1)
            Profiles.mockHoldTries(true)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("setupPinPad").shown)
            enterPin("2468")
            enterPin("2468")
            tryVerify(() => setup().busy)
            focused("setupCreateRow")
            keyClick(Qt.Key_Up)                               // while it is being made, the rows open nothing
            focused("setupLookRow")
            keyClick(Qt.Key_Return)
            verify(!find("setupLook").shown, "no sheet while creating")
            keyClick(Qt.Key_Up)
            focused("setupNameRow")
            keyClick(Qt.Key_Return)
            verify(!find("setupNameEntry").shown, "no keyboard while creating")
            Profiles.mockHoldTries(false)
            for (let id = 1; id <= 100; ++id)                 // the wizard keeps no request id
                Profiles.mockAnswerTry(id)
            tryCompare(find("setupMessage"), "text", "The profile could not be created. Try again.", 3000)
            focused("setupCreateRow")
            compareLook(chosen, "after a refused create")
            compareShown(chosen)
            compare(setup().adminName, "Owner")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("setupPinPad").shown)
            enterPin("2468")
            enterPin("2468")
            tryCompare(setup(), "step", 5)
            compare(Profiles.profiles.length, 1)
            compare(Profiles.profiles[0].avatar, chosen.avatar)
            compare(Profiles.profiles[0].color, chosen.color)
        }

        function test_a_pad_or_keyboard_that_comes_and_goes_keeps_the_look() {
            startShell()
            goToStep(4)
            keyClick(Qt.Key_Down)
            const chosen = chooseAnotherLook()
            Bluetooth.mockSetInputPresent(false)
            tryVerify(() => !Bluetooth.inputPresent)
            wait(50)
            verify(!setup().pairingStage, "the stage is for the start only")
            compareLook(chosen, "no pad")
            Bluetooth.mockSetInputPresent(true)
            tryVerify(() => Bluetooth.inputPresent)
            compareLook(chosen, "a pad again")
            focused("setupLookRow")
        }

        function test_the_look_drawn_before_pairing_is_the_one_on_the_step() {
            startWithoutInput("")
            tryVerify(() => setup().pairingStage)
            const drawn = look()
            verify(drawn.avatar !== "" && drawn.color !== "")
            keyClick(Qt.Key_Escape)                           // skip the pairing
            tryVerify(() => !setup().pairingStage)
            goToStep(4)
            compareLook(drawn, "after the pairing stage")
        }

        // 04 section 5.19 "First setup": at every size the focused row and the button are whole, between the top safe edge and
        // the hint bar; what is dropped where the screen is low is gone.
        function sizes() {
            const rows = []
            for (const lang of ["en", "tr"])
                for (const size of [100, 125, 150, 200])
                    for (const edge of [0.05, 0.1])
                        rows.push({ tag: lang + ", " + size + " %, edge " + edge, lang: lang, size: size, edge: edge })
            return rows
        }
        function stands() {
            // Every positioner of the step, the nested ones too.
            const columns = [find("setupNameRow").parent, find("setupMessage").parent, find("setupCreateRow").parent,
                             find("setupAdmin")]
            tryVerify(() => columns.every(c => !isPolishScheduled(c)), 2000, "the step stands")
        }
        function assertWhole(name) {
            const item = find(name)
            const u = tc.shell.u
            const at = item.mapToItem(tc.shell, 0, 0)
            verify(at.y >= Theme.bandTop(tc.shell.height) - 1, name + " under the top edge: " + at.y)
            verify(at.y + item.height <= Theme.bandBottom(tc.shell.height, u) + 1,
                   name + " over the hint bar: " + (at.y + item.height) + " of " + Theme.bandBottom(tc.shell.height, u))
            verify(at.x >= -1 && at.x + item.width <= tc.shell.width + 1, name + " inside the sides")
            const pane = find("setupAdminPane")
            if (name !== "setupCreateRow") {
                const inPane = item.mapToItem(pane.viewport, 0, 0)
                verify(inPane.y >= -1 && inPane.y + item.height <= pane.viewport.height + 1,
                       name + " whole in the pane: " + inPane.y + " + " + item.height + " of " + pane.viewport.height)
            }
            const label = findChild(item, "label")
            verify(!label.truncated, name + "'s label is whole: " + label.text)
        }

        function test_the_step_at_every_size_data() { return sizes() }
        function test_the_step_at_every_size(data) {
            host.width = 1280
            host.height = 720
            Display.setUiScale(data.size)
            DeviceSettings.overscan = data.edge
            DeviceSettings.language = data.lang
            startShell()
            goToStep(4)
            focused("setupNameRow")
            stands()
            const design = 1080 * 100 / data.size
            const bare = design < 700
            compare(find("setupDisc").visible, !bare)
            compare(find("setupAdminSentence").visible, !bare)
            compare(find("setupAdminStepLabel").visible, !bare)
            compare(findChild(find("setupLookRow"), "lookRowDisc").visible, bare)
            if (!bare)
                fuzzyCompare(find("setupDisc").width, (design < 900 ? 96 : 160) * tc.shell.u, 0.5)
            const shade = find("hintShade")
            tryVerify(() => shade.mapToItem(tc.shell, 0, 0).y >= Theme.bandBottom(tc.shell.height, tc.shell.u) - 1, 2000,
                      "the hint shade ends on the band: " + shade.mapToItem(tc.shell, 0, 0).y)
            assertWhole("setupNameRow")
            assertWhole("setupCreateRow")
            keyClick(Qt.Key_Down)
            focused("setupLookRow")
            stands()
            assertWhole("setupLookRow")
            assertWhole("setupCreateRow")
            keyClick(Qt.Key_Down)
            focused("setupCreateRow")
            stands()
            assertWhole("setupCreateRow")
            // A refusal is said under the button, whole, and the button stays whole.
            keyClick(Qt.Key_Return)
            tryVerify(() => find("setupMessage").visible)
            stands()
            assertWhole("setupCreateRow")
            const message = find("setupMessage")
            const end = message.mapToItem(tc.shell, 0, message.height).y
            verify(end <= Theme.bandBottom(tc.shell.height, tc.shell.u) + 1, "the reason is over the hint bar: " + end)
            keyClick(Qt.Key_Up)
            focused("setupLookRow")
            stands()
            assertWhole("setupLookRow")
            keyClick(Qt.Key_Up)
            focused("setupNameRow")
            stands()
            assertWhole("setupNameRow")
        }

        function place(name) {
            const item = find(name)
            const at = item.mapToItem(tc.shell, 0, 0)
            return Math.round(at.y * 10) / 10
        }
        function places() { return [place("setupAdminTitle"), place("setupNameRow"), place("setupCreateRow")].join(", ") }

        // Design review 1: a refusal is said on a line that was kept for it.
        function test_a_refusal_moves_nothing_data() { return [{ tag: "edge 0.05", edge: 0.05 }, { tag: "edge 0.1", edge: 0.1 }] }
        function test_a_refusal_moves_nothing(data) {
            DeviceSettings.overscan = data.edge
            startShell()
            goToStep(4)
            stands()
            const before = places()
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            focused("setupCreateRow")
            keyClick(Qt.Key_Return)                           // no name
            tryVerify(() => find("setupMessage").visible)
            stands()
            compare(places(), before, "the name is missing")
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Up)
            focused("setupNameRow")
            typeName("Owner")
            focused("setupCreateRow")
            Profiles.mockFailGuests("createProfile", "failed", 1)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("setupPinPad").shown)
            enterPin("2468")
            enterPin("2468")
            tryCompare(find("setupMessageDetail"), "text", "Details: failed", 3000)
            stands()
            compare(places(), before, "a refused create, with its details line")
            const detail = find("setupMessageDetail")
            verify(detail.visible)
            const end = detail.mapToItem(tc.shell, 0, detail.height).y
            verify(end <= find("hintBar").mapToItem(tc.shell, 0, 0).y, "the details line is over the hint bar: " + end)
        }

        // 04 section 5.19, and a guard for RUY-2499's peek rule: at 200 % with the widest edge the pane scrolls by whole items
        // and cuts none.
        function assertWholeItems(what) {
            const pane = find("setupAdminPane")
            const view = pane.viewport
            let shown = 0
            for (const item of find("setupNameRow").parent.children) {
                if (!item.visible || item.height <= 0)
                    continue
                const top = item.mapToItem(view, 0, 0).y
                const bottom = top + item.height
                const inside = top >= -0.5 && bottom <= view.height + 0.5
                verify(inside || bottom <= 0.5 || top >= view.height - 0.5,
                       what + ": no item is cut: " + top + " to " + bottom + " of " + view.height)
                if (inside)
                    ++shown
            }
            verify(shown > 0, what + ": something shows")
        }
        function test_the_low_pane_scrolls_by_whole_items() {
            Display.setUiScale(200)
            DeviceSettings.overscan = 0.1
            startShell()
            goToStep(4)
            focused("setupNameRow")
            stands()
            const pane = find("setupAdminPane")
            verify(pane.naturalHeight > pane.height + 0.5, "the step is taller than its room")
            compare(pane.nextPeeks, false)
            assertWholeItems("opened")
            const opened = pane.scrollY
            keyClick(Qt.Key_Down)
            focused("setupLookRow")
            stands()
            verify(pane.scrollY > opened, "it scrolled")
            assertWholeItems("on the look")
            keyClick(Qt.Key_Down)
            focused("setupCreateRow")
            assertWholeItems("on the button")
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Up)
            focused("setupNameRow")
            stands()
            assertWholeItems("back on the name")
        }

        // RUY-2542: the dots and the title take no focus, so the first row brings them back; and the step, entered again,
        // opens as it first did.
        function inPane(name) {
            const item = find(name)
            const pane = find("setupAdminPane")
            const top = item.mapToItem(pane.viewport, 0, 0).y
            return top >= -0.5 && top + item.height <= pane.viewport.height + 0.5
        }
        function assertTheTop(what) {
            tryVerify(() => inPane("setupAdminProgress") && inPane("setupAdminTitle"), 2000,
                      what + ": the dots and the title are whole")
        }
        function openLow(edge) {
            Display.setUiScale(200)
            DeviceSettings.overscan = edge
            startShell()
            goToStep(4)
            focused("setupNameRow")
            stands()
        }

        function test_up_on_the_name_brings_the_top_back_data() { return [{ tag: "edge 0.05", edge: 0.05 }, { tag: "edge 0.1", edge: 0.1 }] }
        function test_up_on_the_name_brings_the_top_back(data) {
            openLow(data.edge)
            assertTheTop("opened")
            keyClick(Qt.Key_Down)
            focused("setupLookRow")
            stands()
            compare(inPane("setupAdminProgress"), data.edge < 0.1, "with the wide edge the dots have gone up")
            keyClick(Qt.Key_Up)
            focused("setupNameRow")
            stands()
            assertTheTop("back on the name")
            verify(inPane("setupNameRow"), "the focused row is whole")
            keyClick(Qt.Key_Up)
            focused("setupNameRow")
            stands()
            assertTheTop("Up on the name")
            verify(inPane("setupNameRow"))
        }

        function test_the_step_entered_again_opens_at_its_top() {
            openLow(0.1)
            // With a name the focus is on the button under the pane, so no row of the pane places the view.
            typeName("Owner")
            focused("setupCreateRow")
            keyClick(Qt.Key_Up)
            focused("setupLookRow")
            stands()
            verify(!inPane("setupAdminTitle") || !inPane("setupAdminProgress"), "left scrolled")
            keyClick(Qt.Key_Escape)
            tryCompare(setup(), "step", 3)
            keyClick(Qt.Key_Return)
            tryCompare(setup(), "step", 4)
            focused("setupCreateRow")
            stands()
            assertTheTop("after Back and forward")
        }

        // Nothing guarantees a turn of the event loop between Back and forward, and the pane's deferred relayout needs
        // one: here there is none at all, so only entering the step itself can have placed the view.
        function test_the_step_entered_again_at_once_opens_at_its_top() {
            openLow(0.1)
            typeName("Owner")
            focused("setupCreateRow")
            keyClick(Qt.Key_Up)
            focused("setupLookRow")
            stands()
            verify(!inPane("setupAdminTitle") || !inPane("setupAdminProgress"), "left scrolled")
            setup().back()
            setup().next()
            compare(setup().step, 4)
            focused("setupCreateRow")
            stands()
            assertTheTop("after Back and forward at once")
        }

        function test_a_restarted_wizard_opens_the_step_at_its_top() {
            openLow(0.1)
            keyClick(Qt.Key_Down)
            focused("setupLookRow")
            stands()
            verify(!inPane("setupAdminProgress"), "left scrolled")
            Profiles.mockSetAvailable(false)
            tryVerify(() => !tc.shell.setupActive)
            Profiles.mockSetAvailable(true)
            tryVerify(() => tc.shell.setupActive)
            tryCompare(find("setupAdminPane"), "scrollY", 0, 2000, "nothing of the last run's scroll is left")
            goToStep(4)
            focused("setupNameRow")
            stands()
            assertTheTop("after a restart")
        }

        // RUY-2482 review 1: the profile service goes and comes back, and the wizard starts again with nothing over it.
        function test_a_restarted_wizard_has_nothing_over_it_data() {
            return [{ tag: "the look sheet", modal: "setupLook", step: 4 }, { tag: "the name keyboard", modal: "setupNameEntry", step: 4 },
                    { tag: "the city keyboard", modal: "setupZoneEntry", step: 2 }, { tag: "the PIN pad", modal: "setupPinPad", step: 4 }]
        }
        function test_a_restarted_wizard_has_nothing_over_it(data) {
            startShell()
            goToStep(data.step)
            if (data.modal === "setupZoneEntry") {
                pressUntil(Qt.Key_Up, () => find("setupZoneSearch").activeFocus, "Up reaches Search")
                keyClick(Qt.Key_Return)
            } else if (data.modal === "setupLook") {
                keyClick(Qt.Key_Down)
                focused("setupLookRow")
                keyClick(Qt.Key_Return)
            } else if (data.modal === "setupNameEntry") {
                keyClick(Qt.Key_Return)
            } else {
                typeName("Owner")
                keyClick(Qt.Key_Return)
            }
            tryVerify(() => find(data.modal) !== null && find(data.modal).shown && find(data.modal).activeFocus, 2000, "it is open")

            Profiles.mockSetAvailable(false)
            tryVerify(() => !tc.shell.setupActive)
            Profiles.mockSetAvailable(true)
            tryVerify(() => tc.shell.setupActive)

            compare(setup().step, 0)
            tryVerify(() => !find(data.modal).shown, 2000, "closed")
            tryVerify(() => !find(data.modal).visible, 2000, "and gone")
            tryVerify(() => setup().activeFocus && !find(data.modal).activeFocus, 2000, "the welcome step has the focus")
            tryVerify(() => hintsShown() === "accept Next", 2000, "the hints are the step's: " + hintsShown())
            goToStep(4)
            focused("setupNameRow")
            typeName("Owner")
            focused("setupCreateRow")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("setupPinPad").shown)
            enterPin("2468")
            enterPin("2468")
            tryCompare(setup(), "step", 5)
        }

        // ---- T-213: where are you? ----

        // Presses `key` until `done()` is true, at most `limit` times; fails with `what` otherwise.
        function pressUntil(key, done, what, limit) {
            for (let i = 0; i < (limit ?? 30) && !done(); ++i)
                keyClick(key)
            verify(done(), what)
        }

        function chooser() { return find("setupZoneChooser") }

        function test_time_zone_region_then_city_with_the_controller_keys() {
            startShell()
            goToStep(2)
            tryVerify(() => find("setupZoneRegions").activeFocus, 2000, "the regions have focus")
            compare(find("setupZoneTitle").text, "Where are you?")
            compare(chooser().region, "Europe", "English starts on a European default")
            compare(chooser().selectedZone, "Europe/London")
            compare(TimeZone.timezone, "UTC", "nothing is set before a city is chosen")

            pressUntil(Qt.Key_Up, () => chooser().region === "Asia", "Up reaches Asia")
            verify(find("setupZoneRegions").activeFocus, "still on the regions")
            compare(chooser().selectedZone, "Asia/Baghdad", "a new region shows its first city")
            keyClick(Qt.Key_Return)                           // Accept: into the cities
            tryVerify(() => find("setupZoneCities").activeFocus, 2000, "the cities have focus")
            verify(!find("setupZoneRegions").activeFocus)
            pressUntil(Qt.Key_Down, () => chooser().selectedZone === "Asia/Tokyo", "Down reaches Tokyo")
            verify(find("setupZoneCities").activeFocus)
            compare(TimeZone.mockSetCalls(), 0, "moving around sets nothing")

            keyClick(Qt.Key_Return)                           // Accept: choose it
            tryCompare(TimeZone, "timezone", "Asia/Tokyo")
            tryCompare(setup(), "step", 3)
            compare(TimeZone.mockSetCalls(), 1)
            verify(setup().activeFocus, "the wizard has focus on the next step")
            verify(find("setupNetwork").visible)
        }

        function test_time_zone_default_follows_the_language() {
            DeviceSettings.language = "tr"
            startShell()
            goToStep(1)
            goToStep(2)
            tryVerify(() => find("setupZoneRegions").activeFocus, 2000)
            compare(chooser().selectedZone, "Europe/Istanbul")
            compare(chooser().region, "Europe")
            compare(find("setupZoneRegion_Europe").label, "Avrupa", "the region is named in Turkish")
        }

        function test_a_late_zone_list_still_starts_on_the_language_default() {
            TimeZone.mockWithholdZones()
            tryVerify(() => TimeZone.timezones.length === 0)
            DeviceSettings.language = "tr"
            startShell()
            goToStep(1)
            goToStep(2)
            tryVerify(() => find("setupZoneLoading").visible, 2000, "the step waits for the list")
            TimeZone.mockReleaseZones()
            tryVerify(() => chooser().selectedZone === "Europe/Istanbul", 3000, "begins on the Turkish default, not on UTC")
            compare(chooser().region, "Europe")
            tryVerify(() => find("setupZoneRegions").activeFocus, 2000, "the regions have focus")
        }

        function test_time_zone_back_leaves_the_cities_first_then_the_step() {
            startShell()
            goToStep(2)
            tryVerify(() => find("setupZoneRegions").activeFocus)
            keyClick(Qt.Key_Right)                            // into the cities
            tryVerify(() => find("setupZoneCities").activeFocus)
            keyClick(Qt.Key_Left)                             // Left: back to the regions
            tryVerify(() => find("setupZoneRegions").activeFocus)
            keyClick(Qt.Key_Right)
            tryVerify(() => find("setupZoneCities").activeFocus)
            keyClick(Qt.Key_Escape)                           // Back: also the regions, same step
            tryVerify(() => find("setupZoneRegions").activeFocus)
            compare(setup().step, 2)
            keyClick(Qt.Key_Escape)                           // Back on the regions: the previous step
            tryCompare(setup(), "step", 1)
            tryVerify(() => find("setupLanguageRow").activeFocus)
            compare(TimeZone.mockSetCalls(), 0)
        }

        function test_time_zone_can_be_skipped_with_start() {
            startShell()
            goToStep(2)
            tryVerify(() => find("setupZoneRegions").activeFocus)
            keyClick(Qt.Key_Menu)
            tryCompare(setup(), "step", 3)
            compare(TimeZone.timezone, "UTC", "the zone is left alone")
            compare(TimeZone.mockSetCalls(), 0)
            verify(setup().activeFocus)
        }

        function test_going_back_to_the_time_zone_step_keeps_the_choice() {
            startShell()
            goToStep(2)
            tryVerify(() => find("setupZoneRegions").activeFocus)
            pressUntil(Qt.Key_Up, () => chooser().region === "Asia", "Up reaches Asia")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("setupZoneCities").activeFocus)
            pressUntil(Qt.Key_Down, () => chooser().selectedZone === "Asia/Tokyo", "Down reaches Tokyo")
            keyClick(Qt.Key_Return)
            tryCompare(setup(), "step", 3)
            keyClick(Qt.Key_Escape)                           // back to the time zone
            tryCompare(setup(), "step", 2)
            tryVerify(() => find("setupZoneRegions").activeFocus, 2000, "the regions have focus again")
            compare(chooser().region, "Asia")
            compare(chooser().selectedZone, "Asia/Tokyo", "it begins on the zone chosen before")
            compare(find("setupZoneCity_Asia/Tokyo").marked, true, "and marks the zone that is set")
        }

        function test_a_refused_zone_does_not_block_the_wizard() {
            TimeZone.mockSetCallerAllowed(false)
            startShell()
            goToStep(2)
            tryVerify(() => find("setupZoneRegions").activeFocus)
            keyClick(Qt.Key_Right)
            tryVerify(() => find("setupZoneCities").activeFocus)
            keyClick(Qt.Key_Return)
            tryCompare(setup(), "step", 3)
            compare(TimeZone.mockSetCalls(), 1)
            compare(TimeZone.timezone, "UTC", "the service refused; Settings can set it later")
        }

        // ---- T-295: say it when the zone could not be set; type to find a city ----

        // From the time zone step: choose the first city of the region, then the network step, then the
        // account; ends on the Done step.
        function chooseZoneAndFinishTheWizard() {
            goToStep(2)
            tryVerify(() => find("setupZoneRegions").activeFocus, 2000)
            keyClick(Qt.Key_Right)
            tryVerify(() => find("setupZoneCities").activeFocus)
            keyClick(Qt.Key_Return)
            tryCompare(setup(), "step", 3)
            goToStep(4)
            setup().adminName = "Owner"
            find("setupCreateRow").forceActiveFocus()
            keyClick(Qt.Key_Return)
            tryVerify(() => find("setupPinPad").shown, 2000)
            enterPin("2468")
            enterPin("2468")
            tryCompare(setup(), "step", 5)
        }

        function test_zone_refused_shows_message() {
            TimeZone.mockFailNext()
            startShell()
            chooseZoneAndFinishTheWizard()
            compare(TimeZone.mockSetCalls(), 1)
            const message = find("setupZoneFailed")
            tryVerify(() => message.visible, 2000, "the Done step says the zone was not set")
            compare(message.text, "Could not set the time zone. You can change it later in Settings > System.")
            compare(message.color, Theme.errorText)
            keyClick(Qt.Key_Return)                           // nothing is blocked: Accept finishes
            tryVerify(() => !setup().visible, 3000, "Accept on Done finishes the wizard")
        }

        function test_a_late_answer_for_an_earlier_pick_does_not_decide_the_caption() {
            startShell()
            setup().zoneChoice = "Asia/Tokyo"
            setup().zoneAsked = true
            TimeZone.mockFailNext()
            TimeZone.setTimezone("Europe/London")             // refused, but not the zone chosen
            TimeZone.setTimezone("Asia/Tokyo")                // the answer that counts: ok
            tryCompare(TimeZone, "timezone", "Asia/Tokyo")
            tryCompare(setup(), "zoneAsked", false)
            compare(setup().zoneFailed, false, "the stale refusal was ignored")
        }

        function test_zone_ok_shows_no_message() {
            startShell()
            chooseZoneAndFinishTheWizard()
            compare(TimeZone.timezone, "Europe/London")
            compare(find("setupZoneFailed").visible, false)
        }

        function test_a_skipped_zone_shows_no_message() {
            startShell()
            goToStep(4)
            setup().adminName = "Owner"
            find("setupCreateRow").forceActiveFocus()
            keyClick(Qt.Key_Return)
            tryVerify(() => find("setupPinPad").shown, 2000)
            enterPin("2468")
            enterPin("2468")
            tryCompare(setup(), "step", 5)
            compare(find("setupZoneFailed").visible, false)
        }

        // RUY-671: LB/RB move a page (visibleRows - 1 rows) in the regions and in the cities, clamp at
        // both ends and keep the row in view.
        function test_time_zone_lb_rb_page_the_regions_and_the_cities() {
            startShell()
            goToStep(2)
            tryVerify(() => find("setupZoneRegions").activeFocus, 2000)
            compare(chooser().visibleRows, 3, "the wizard shows three rows")
            ZonePaging.checkPaging(tc, chooser(), find("setupZoneRegions"), () => chooser().regions.length, "regions")

            pressUntil(Qt.Key_Down, () => chooser().region === "Europe", "Down reaches Europe")
            keyClick(Qt.Key_Return)                           // Accept: into the cities
            tryVerify(() => find("setupZoneCities").activeFocus, 2000, "the cities have focus")
            ZonePaging.checkPaging(tc, chooser(), find("setupZoneCities"), () => chooser().shownCities.length, "cities")
        }

        function test_time_zone_lb_rb_do_nothing_on_search() {
            startShell()
            goToStep(2)
            tryVerify(() => find("setupZoneRegions").activeFocus, 2000)
            pressUntil(Qt.Key_Up, () => find("setupZoneSearch").activeFocus, "Up reaches Search")
            ZonePaging.checkSearchIgnoresPaging(tc, find("setupZoneSearch"), find("setupZoneRegions"), find("setupZoneCities"))
        }

        function test_the_wizard_chooser_filters_with_its_own_keyboard() {
            startShell()
            goToStep(2)
            tryVerify(() => find("setupZoneRegions").activeFocus, 2000)
            pressUntil(Qt.Key_Up, () => find("setupZoneSearch").activeFocus, "Up reaches Search")
            keyClick(Qt.Key_Return)
            const entry = find("setupZoneEntry")
            tryVerify(() => entry.shown, 2000, "the keyboard opens in the wizard's layer")
            entry.text = "tokyo"
            entry.finish()
            tryVerify(() => chooser().filter === "tokyo")
            tryVerify(() => find("setupZoneCities").activeFocus, 2000, "focus lands on the first result")
            compare(chooser().selectedZone, "Asia/Tokyo")
            keyClick(Qt.Key_Return)
            tryCompare(TimeZone, "timezone", "Asia/Tokyo")
            tryCompare(setup(), "step", 3)
        }

        // ---- T-203: pairing a controller with no keyboard ----

        function pairingVisible() { return find("setupPairing").visible }

        // The console has no input device: the wizard starts with the pairing stage.
        function startWithoutInput(script) {
            Bluetooth.mockSetInputPresent(false)
            Bluetooth.mockPairingScript(script)
            tryVerify(() => !Bluetooth.inputPresent)
            startShell()
        }

        function test_no_pairing_stage_when_an_input_device_exists() {
            startShell()
            tryVerify(() => setup().visible)
            verify(Bluetooth.inputPresent && Bluetooth.inputKnown)
            verify(!pairingVisible(), "no controller step")
            verify(find("setupWelcome").visible)
            compare(Bluetooth.mockPairingStarts(), 0, "the window was never opened")
            compare(Bluetooth.controllerPairing, "idle")
            compare(hintsShown(), "accept Next")
        }

        function test_pairing_stage_comes_first_when_there_is_no_input_device() {
            startWithoutInput("wait")
            tryVerify(() => pairingVisible(), 2000, "the controller step is shown")
            verify(!find("setupWelcome").visible, "instead of the welcome step")
            compare(setup().step, 0)
            verify(setup().activeFocus, "the wizard keeps focus")
            tryCompare(Bluetooth, "controllerPairing", "open")
            compare(Bluetooth.mockPairingStarts(), 1)
            verify(find("setupPairHintText").text.indexOf("Hold the pairing button") >= 0)
            verify(!find("setupPairRetry").visible, "nothing to retry while waiting")
            compare(hintsShown(), "back Skip")
        }

        function test_the_pairing_stage_lists_the_steps_of_every_family() {
            startWithoutInput("wait")
            tryVerify(() => pairingVisible(), 2000)
            verify(find("setupPairHintFamilies").visible)
            for (const family of ["playstation", "xbox", "nintendo", "8bitdo", "other"])
                verify(find("setupPairHintFamily_" + family).visible, family)
            verify(setup().activeFocus, "the wizard keeps focus")
        }

        function test_a_controller_that_pairs_moves_the_wizard_on_and_works() {
            startWithoutInput("success")
            tryVerify(() => pairingVisible(), 2000)
            tryVerify(() => !pairingVisible(), 4000, "the step is left when the controller has paired")
            verify(find("setupWelcome").visible)
            verify(setup().activeFocus)
            const pad = Bluetooth.devices.find(d => d.id === "bt-pad-new")
            verify(pad && pad.paired && pad.connected, "the controller is paired and connected")
            tryCompare(Bluetooth, "controllerPairing", "idle", 2000, "the window is closed")
            compare(hintsShown(), "accept Next", "the numbered steps are as before")
            // the new controller can go on: A is Accept
            keyClick(Qt.Key_Return)
            tryCompare(setup(), "step", 1)
            tryVerify(() => find("setupLanguageRow").activeFocus)
            compare(find("setupStepLabel").text, "Step 2 of 6")
        }

        function test_a_timeout_offers_retry_with_the_pad() {
            startWithoutInput("timeout")
            tryVerify(() => find("setupPairRetry").visible, 4000, "Try again is offered")
            compare(Bluetooth.controllerPairing, "timeout")
            verify(pairingVisible(), "still on the step")
            verify(find("setupPairHintText").text.indexOf("No controller was found") >= 0)
            compare(hintsShown(), "accept Try again|back Skip")
            compare(Bluetooth.mockPairingStarts(), 1)
            Bluetooth.mockPairingScript("success")
            keyClick(Qt.Key_Return)                           // Try again
            tryVerify(() => !pairingVisible(), 4000, "the second window found the controller")
            compare(Bluetooth.mockPairingStarts(), 2)
            verify(find("setupWelcome").visible)
        }

        function test_back_skips_the_stage_for_good() {
            startWithoutInput("wait")
            tryCompare(Bluetooth, "controllerPairing", "open")
            keyClick(Qt.Key_Escape)                           // B
            tryVerify(() => !pairingVisible(), 2000)
            verify(find("setupWelcome").visible)
            tryCompare(Bluetooth, "controllerPairing", "idle", 2000, "leaving closes the window")
            verify(setup().activeFocus)
            // the stage does not come back, and the rest of the wizard works
            wait(300)
            verify(!pairingVisible())
            keyClick(Qt.Key_Return)
            tryCompare(setup(), "step", 1)
            keyClick(Qt.Key_Escape)
            tryCompare(setup(), "step", 0)
            verify(!pairingVisible(), "Back from step 1 goes to the welcome step, not to the pairing stage")
            compare(Bluetooth.mockPairingStarts(), 1)
        }

        function test_a_keyboard_plugged_in_ends_the_stage() {
            startWithoutInput("wait")
            tryVerify(() => pairingVisible(), 2000)
            tryCompare(Bluetooth, "controllerPairing", "open")
            Bluetooth.mockSetInputPresent(true)
            tryVerify(() => !pairingVisible(), 2000)
            verify(find("setupWelcome").visible)
            tryCompare(Bluetooth, "controllerPairing", "idle", 2000)
        }

        function test_a_device_that_is_not_a_controller_is_said_to_be_ignored() {
            startWithoutInput("rejected")
            tryVerify(() => find("setupPairHintIgnored").visible, 3000, "the rejected device is mentioned")
            verify(pairingVisible(), "the window stays open")
            compare(Bluetooth.controllerPairing, "open")
        }

        function test_a_stage_that_is_not_the_wizards_turn_does_not_steal_focus() {
            // seeded profiles: the picker is up, the wizard is hidden. No input device appears.
            Profiles.resetMockForTests("seeded")
            tryVerify(() => Profiles.profiles.length === 3)
            startShell()
            tryVerify(() => find("profileList").activeFocus)
            Bluetooth.mockSetInputPresent(false)
            tryVerify(() => !Bluetooth.inputPresent)
            verify(!setup().visible && !setup().pairingStage, "the wizard stays out of it")
            tryVerify(() => find("profileList").activeFocus, 2000, "the picker keeps focus")
        }

        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            startWithoutInput("wait")
            tryVerify(() => pairingVisible(), 2000)
            tryCompare(Bluetooth, "controllerPairing", "open")
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/13-setup-controller.png")
            DeviceSettings.language = "tr"
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/13b-setup-controller-tr.png")
            DeviceSettings.language = "en"
            Bluetooth.mockSetInputPresent(true)
            tryVerify(() => !pairingVisible(), 2000)
            tc.shell.destroy()
            Bluetooth.mockReset()
            tryVerify(() => Bluetooth.inputPresent)
            startShell()
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/11-setup-welcome.png")
            goToStep(2)
            tryVerify(() => find("setupZoneRegions").activeFocus)
            tryVerify(() => find("setupZoneCity_Europe/London"))
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/14-setup-timezone-region.png")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("setupZoneCities").activeFocus)
            wait(300)
            grabImage(tc.shell).save(shotsDir + "/15-setup-timezone-city.png")
            // T-295: mid-search ("ist"), English then Turkish.
            keyClick(Qt.Key_Escape)
            pressUntil(Qt.Key_Up, () => find("setupZoneSearch").activeFocus, "Up reaches Search")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("setupZoneEntry").shown, 2000)
            find("setupZoneEntry").text = "ist"
            find("setupZoneEntry").finish()
            tryVerify(() => find("setupZoneCities").activeFocus, 2000)
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/15b-setup-timezone-search.png")
            DeviceSettings.language = "tr"
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/15c-setup-timezone-search-tr.png")
            DeviceSettings.language = "en"
            keyClick(Qt.Key_Menu)
            tryCompare(setup(), "step", 3)
            goToStep(4)
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/12-setup-admin-empty.png")
            focused("setupNameRow")
            typeName("Owner")
            focused("setupCreateRow")
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/12-setup-admin.png")
            find("setupLookRow").forceActiveFocus()
            keyClick(Qt.Key_Return)
            tryVerify(() => find("setupLook") !== null && find("setupLook").activeFocus, 2000)
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/12d-setup-look.png")
            DeviceSettings.language = "tr"
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/12e-setup-look-tr.png")
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("setupLookRow").activeFocus, 2000)
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/12f-setup-admin-tr.png")
            DeviceSettings.theme = "daylight"
            tryCompare(Theme, "mix", 1, 5000)     // the themes cross-fade
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/12g-setup-admin-daylight-tr.png")
            DeviceSettings.language = "en"
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/12h-setup-admin-daylight.png")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("setupLook").activeFocus, 2000)
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/12i-setup-look-daylight.png")
            keyClick(Qt.Key_Escape)
            DeviceSettings.theme = "dreamglass"
            tryCompare(Theme, "mix", 1, 5000)     // the themes cross-fade
            // 04 section 5.19 at large text, the widest safe edge.
            for (const size of [150, 200]) {
                Display.setUiScale(size)
                DeviceSettings.overscan = 0.1
                find("setupLookRow").forceActiveFocus()
                wait(600)
                grabImage(tc.shell).save(shotsDir + "/12j-setup-admin-" + size + ".png")
            }
            Display.setUiScale(0)
            DeviceSettings.overscan = 0.05
            // RUY-1347: a create the service could not finish, with its details line.
            find("setupCreateRow").forceActiveFocus()
            Profiles.mockFailGuests("createProfile", "failed", 1)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("setupPinPad").shown, 2000)
            enterPin("2468")
            enterPin("2468")
            tryCompare(find("setupMessageDetail"), "text", "Details: failed", 3000)
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/12b-setup-admin-failed.png")
            DeviceSettings.language = "tr"
            setup().tell(ProfileStatus.describeCreate("failed", 0, 0), ProfileStatus.detail("failed"))
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/12c-setup-admin-failed-tr.png")
            DeviceSettings.language = "en"
            // T-295: the Done step when the zone could not be set.
            find("setupCreateRow").forceActiveFocus()
            keyClick(Qt.Key_Return)
            tryVerify(() => find("setupPinPad").shown, 2000)
            enterPin("2468")
            enterPin("2468")
            tryCompare(setup(), "step", 5)
            setup().zoneFailed = true
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/15d-setup-done-zone-failed.png")
            DeviceSettings.language = "tr"
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/15e-setup-done-zone-failed-tr.png")
            DeviceSettings.language = "en"
        }

        // The first opening, the button and a refusal at 200 % with the widest edge: a new shell, so the pane stands as a
        // player finds it (it keeps its scroll while the wizard lives).
        function test_zz_screenshots_large_text() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            Display.setUiScale(200)
            DeviceSettings.overscan = 0.1
            startShell()
            goToStep(4)
            focused("setupNameRow")
            stands()
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/12k-setup-admin-200-empty.png")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            focused("setupCreateRow")
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/12l-setup-admin-200-button.png")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("setupMessage").visible, 2000)
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/12m-setup-admin-200-refused.png")
        }
    }
}
