import QtQuick
import QtTest
import RuyaShell

// Managing profiles: the mock must reject exactly what ruya-profiles (service.rs) rejects,
// and Settings -> Profiles must drive CreateProfile / SetPin with controller keys only
// (arrows, Return = Accept, Escape = Back). Own file: it creates profiles and PINs, and
// each file gets a fresh mock; the mock is also reset before every test.
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    SignalSpy { id: createSpy; target: Profiles; signalName: "createFinished" }
    SignalSpy { id: pinSpy; target: Profiles; signalName: "setPinFinished" }
    SignalSpy { id: updateSpy; target: Profiles; signalName: "updateFinished" }
    SignalSpy { id: listSpy; target: Profiles; signalName: "profilesChanged" }
    SignalSpy { id: deleteSpy; target: Profiles; signalName: "deleteFinished" }
    Component { id: changeFlowComponent; ChangePinFlow { pad: PinPad {} } }
    Component {
        id: manageFlowComponent
        ProfileManageFlow {
            pad: PinPad {}
            entry: TextEntry {}
            confirm: PowerConfirm {}
        }
    }
    SignalSpy { id: finishedSpy; signalName: "finished" }

    TestCase {
        id: tc
        name: "ProfileAdmin"
        when: windowShown

        property Shell shell: null

        function find(name) { return findChild(tc.shell, name) }
        property string padName: "profilesPinPad"     // the pad of the pane under test
        function padKeys() { return findChild(find(padName), "pinKeys") }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            Profiles.lock()
            Profiles.resetMockForTests("seeded")
            tryVerify(() => Profiles.profiles.length === 3)
            tryCompare(Profiles, "activeProfile", "")
            createSpy.clear()
            pinSpy.clear()
            updateSpy.clear()
            deleteSpy.clear()
        }

        function cleanup() {
            Profiles.mockHoldTries(false)
        }

        // The status UpdateProfile answers, as the active profile.
        function update(id, changes) {
            const before = updateSpy.count
            const lists = listSpy.count
            Profiles.updateProfile(id, changes)
            tryCompare(updateSpy, "count", before + 1)
            compare(updateSpy.signalArguments[before][0], id)
            if (updateSpy.signalArguments[before][1] === "ok")
                tryVerify(() => listSpy.count > lists)         // as over D-Bus the list comes after the answer
            return updateSpy.signalArguments[before][1]
        }

        function become(id, pin) {
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            Profiles.switchTo(id, pin)
            tryCompare(Profiles, "activeProfile", id)
        }

        function person(id) { return Profiles.profiles.find(p => p.id === id) }

        // What the service refuses changes nothing.
        function refused(id, changes, status) {
            const before = JSON.stringify(Profiles.profiles)
            compare(update(id, changes), status, id + " " + JSON.stringify(changes))
            wait(0)
            compare(JSON.stringify(Profiles.profiles), before, "nothing changed")
        }

        function remove(adminId, adminPin, id) {
            const before = deleteSpy.count
            Profiles.deleteProfile(adminId, adminPin, id)
            tryCompare(deleteSpy, "count", before + 1)
            return deleteSpy.signalArguments[before]      // [id, status, attemptsLeft, retryAfterSecs]
        }

        // RUY-2495: the flow is given up while its call runs, and waits again for the same profile before the first
        // answer is in. That answer is the first call's, not the second's.
        function test_a_late_answer_is_not_the_newer_calls_data() {
            return [{ tag: "set a PIN", component: changeFlowComponent, spy: pinSpy, first: "4321", second: "abc",
                      set: { profileId: "p2" }, awaited: "setting", status: "invalid", at: 0 },
                    { tag: "delete", component: manageFlowComponent, spy: deleteSpy, first: "0000", second: "1234",
                      set: { kind: "delete", actorId: "p1", targetId: "p2" }, awaited: "working", status: "ok", at: 2 }]
        }
        function test_a_late_answer_is_not_the_newer_calls(data) {
            Profiles.switchTo("p1", "1234")
            tryCompare(Profiles, "activeProfile", "p1")
            const flow = createTemporaryObject(data.component, host)
            verify(flow)
            finishedSpy.target = flow
            finishedSpy.clear()
            Profiles.mockHoldTries(true)
            for (const name in data.set)
                flow[name] = data.set[name]
            flow.apply(data.first)
            const first = flow.request
            flow.abandon()
            flow.apply(data.second)
            Profiles.mockAnswerTry(first)
            tryCompare(data.spy, "count", 1)
            compare(finishedSpy.count, 0, "the first answer ends nothing")
            compare(flow.step, data.awaited)
            Profiles.mockAnswerTry(flow.request)
            tryCompare(finishedSpy, "count", 1)
            compare(finishedSpy.signalArguments[0][data.at], data.status)
        }

        // ---- service-level helpers (no UI) ----

        function create(adminId, adminPin, name, role, pin) {
            return createWith(adminId, adminPin, { name: name, role: role }, pin)
        }

        function createWith(adminId, adminPin, profile, pin) {
            const before = createSpy.count
            const lists = listSpy.count
            Profiles.createProfile(adminId, adminPin, profile, pin)
            tryCompare(createSpy, "count", before + 1)
            if (createSpy.signalArguments[before][0] === "ok")
                tryVerify(() => listSpy.count > lists)
            return createSpy.signalArguments[before]      // [status, id, attemptsLeft, retryAfterSecs]
        }

        function changePin(id, oldPin, newPin) {
            const before = pinSpy.count
            Profiles.setPin(id, oldPin, newPin)
            tryCompare(pinSpy, "count", before + 1)
            return pinSpy.signalArguments[before]         // [id, status, attemptsLeft, retryAfterSecs]
        }

        // ---- UI helpers ----

        function startShell() {
            tc.shell = createTemporaryObject(shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            tryVerify(() => find("profileList").activeFocus, 2000, "picker has focus on start")
        }

        function signIn(id, pin) {
            Profiles.switchTo(id, pin)
            tryCompare(Profiles, "activeProfile", id)
            tryVerify(() => find("homePlay").activeFocus, 2000, "Play takes focus after sign-in")
        }

        function openSettingsList() {
            keyClick(Qt.Key_Up)                          // the section nav
            for (let i = 0; i < 5; ++i)
                keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)                      // Settings
            tryCompare(tc.shell, "currentPage", "settings")
            tryVerify(() => find("categoryList") !== null && find("categoryList").activeFocus)
            compare(find("categoryList").currentItem.objectName, "category_myprofile") // My profile
        }

        function enterPane(name) {
            keyClick(Qt.Key_Right)                        // enter the pane
            tryVerify(() => find(name).activeFocus, 2000, "pane has focus")
            tryVerify(() => find(name).focusableRows().some(r => r.activeFocus), 2000, "a row has focus")
        }

        // Settings -> Manage profiles (admins): the second category.
        function openProfilesPane() {
            openSettingsList()
            keyClick(Qt.Key_Down)
            compare(find("categoryList").currentItem.objectName, "category_profiles")
            verify(find("paneProfiles").visible)
            tc.padName = "profilesPinPad"
            enterPane("paneProfiles")
        }

        // Settings -> My profile: the first category.
        function openMyProfilePane() {
            openSettingsList()
            verify(find("paneMyProfile").visible)
            tc.padName = "myProfilePinPad"
            enterPane("paneMyProfile")
        }

        // In the popup: down to Create profile, and A.
        function createProfile() {
            goToRow("formAccept")
            compare(find("formAccept").text, "Create profile")
            keyClick(Qt.Key_Return)
        }

        function goToRow(name) {
            for (let i = 0; i < 20; ++i) {
                const row = find(name)
                if (row && row.activeFocus)
                    return
                keyClick(Qt.Key_Down)
            }
            fail("could not reach row " + name)
        }

        // D-pad over the PIN pad keypad (3 columns: 1-9, then Del 0 OK).
        function padPress(label) {
            const order = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "del", "0", "ok"]
            const target = order.indexOf(label)
            verify(target >= 0)
            const pad = find(padName)
            const keys = padKeys()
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
                    fail("PIN pad key navigation is stuck at " + before + " going to " + label
                         + " (keys.activeFocus=" + keys.activeFocus + " stage=" + pad.stage + " mode=" + pad.mode + ")")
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

        function typeName(text, entryName) {
            const entry = find(entryName ?? "profileNameEntry")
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
        }

        function openAddForm() {
            goToRow("rowAdd")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("rowNewName") !== null && find("rowNewName").activeFocus, 2000, "the popup opens on the name row")
            verify(find("profileAddSheet").shown)
            compare(find("rowAdd").kind, "action")
            compare(find("rowNewName").kind, "page")
            compare(find("profileRow_p1").kind, "item", "your own row opens nothing")
            compare(find("profileRow_p2").kind, "page", "another profile's row opens its page")
            verify(find("rowRename") === null && find("rowDelete") === null, "Rename and Delete are not on the list")
        }

        function nameRowValue() { return findChild(find("rowNewName"), "value").text }

        // ---- the mock follows the service rules ----

        function test_mock_rules_match_service() {
            Profiles.resetMockForTests("empty")
            tryVerify(() => Profiles.profiles.length === 0)

            // first_profile_must_be_admin_with_pin
            compare(create("", "", "Kid", "standard", "")[0], "not-allowed")
            compare(create("", "", "Admin", "admin", "")[0], "invalid")
            let r = create("", "", "Admin", "admin", "1234")
            compare(r[0], "ok")
            compare(r[1], "p1")
            tryVerify(() => Profiles.profiles.length === 1)
            compare(Profiles.profiles[0].role, "admin")
            compare(Profiles.profiles[0].hasPin, true)

            // creating_more_profiles_needs_admin_credentials
            r = create("p1", "1234", "Kid", "standard", "")
            compare(r[0], "ok")
            compare(r[1], "p2")
            compare(create("p1", "9999", "X", "standard", "")[0], "wrong-pin")
            compare(create("p2", "", "X", "standard", "")[0], "not-allowed", "a standard profile is not an admin")
            compare(create("nobody", "", "X", "standard", "")[0], "not-allowed")
            // RUY-716: no new kept guests, whatever the PIN
            compare(create("p1", "1234", "Guest", "guest", "")[0], "not-allowed")
            compare(create("p1", "1234", "G2", "guest", "1111")[0], "not-allowed")
            // RUY-728: the role is checked before the name, as in the service (role, guest, name)
            compare(create("p1", "1234", "", "guest", "")[0], "not-allowed", "a blank name with role guest")
            compare(create("p1", "1234", "", "superuser", "")[0], "invalid", "a blank name with an unknown role")
            compare(create("p1", "1234", "  ", "standard", "")[0], "invalid", "blank name")
            compare(create("p1", "1234", "X", "superuser", "")[0], "invalid", "unknown role")

            // PIN and name format
            compare(create("p1", "1234", "Pin3", "standard", "123")[0], "invalid", "PIN too short")
            compare(create("p1", "1234", "Pin7", "standard", "1234567")[0], "invalid", "PIN too long")
            compare(create("p1", "1234", "PinX", "standard", "12a4")[0], "invalid", "PIN not digits")
            compare(create("p1", "1234", "A2", "admin", "")[0], "invalid", "admins need a PIN")
            compare(create("p1", "1234", "x".repeat(33), "standard", "")[0], "invalid", "name over 32 characters")
            compare(create("p1", "1234", "x".repeat(32), "standard", "")[0], "ok", "32 characters is fine")
            compare(create("p1", "1234", "Tab\there", "standard", "")[0], "invalid", "control character in the name")
            r = create("p1", "1234", "  Trim Me  ", "standard", "4321")
            compare(r[0], "ok")
            tryVerify(() => Profiles.profiles.some(p => p.name === "Trim Me" && p.hasPin))

            // ids are never reused; failed creates did not consume one
            compare(r[1], "p4")

            // wrong_pins_lead_to_lockout_shared_across_operations
            for (let left = 4; left >= 1; --left) {
                r = create("p1", "0000", "Z", "standard", "")
                compare(r[0], "wrong-pin")
                compare(r[2], left, "attempts left")
            }
            r = create("p1", "0000", "Z", "standard", "")
            compare(r[0], "locked-out")
            compare(r[3], 30)
            compare(create("p1", "1234", "Z", "standard", "")[0], "locked-out", "even the right PIN is refused")
            compare(changePin("p1", "1234", "5678")[1], "locked-out", "the counter is shared with SetPin")
        }

        function test_mock_set_pin_rules_match_service() {
            // pin_rules_for_set_pin
            compare(changePin("p1", "1234", "")[1], "invalid", "admins keep a PIN")
            compare(changePin("p1", "0000", "5678")[1], "wrong-pin")
            compare(changePin("p1", "1234", "5678")[1], "ok")
            tryVerify(() => Profiles.profiles[0].hasPin)
            compare(changePin("p2", "", "43")[1], "invalid", "PIN too short")
            compare(changePin("p3", "", "4321")[1], "invalid", "guests cannot have a PIN")
            compare(changePin("p9", "", "4321")[1], "unknown-profile")

            compare(changePin("p2", "", "4321")[1], "ok")
            tryVerify(() => Profiles.profiles[1].hasPin)
            compare(changePin("p2", "9999", "")[1], "wrong-pin", "removing needs the current PIN")
            compare(changePin("p2", "4321", "")[1], "ok")
            tryVerify(() => !Profiles.profiles[1].hasPin)
        }

        // Mirrors delete_rules_and_effects and the lockout tests in service.rs.
        function test_mock_lifecycle_rules_match_service() {
            // delete_rules_and_effects
            compare(remove("p1", "1234", "p9")[1], "unknown-profile")
            compare(remove("p2", "", "p3")[1], "not-allowed", "only admins delete")
            compare(remove("p1", "1234", "p1")[1], "not-allowed", "the last admin stays")
            Profiles.switchTo("p2", "")
            tryCompare(Profiles, "activeProfile", "p2")
            compare(remove("p1", "1234", "p2")[1], "not-allowed", "the active profile stays")
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            let r = remove("p1", "0000", "p2")
            compare(r[1], "wrong-pin")
            compare(r[2], 4, "a successful check reset the counter")
            compare(remove("p1", "1234", "p2")[1], "ok")
            tryVerify(() => Profiles.profiles.length === 2)
            r = create("p1", "1234", "Again", "standard", "")
            compare(r[1], "p4", "ids are never reused")

            // a second admin can be deleted
            r = create("p1", "1234", "Admin2", "admin", "4321")
            compare(remove("p1", "1234", r[1])[1], "ok")

            // lockout is shared with the other operations
            for (let i = 0; i < 5; ++i)
                remove("p1", "0000", "p3")
            r = remove("p1", "1234", "p3")
            compare(r[1], "locked-out")
            compare(r[3], 30)
        }

        // Mirrors who_may_update and a_caller_cannot_name_the_actor in service.rs.
        function test_mock_who_may_update_matches_service() {
            for (const id of ["p1", "p2", "p9", ""])
                refused(id, { name: "New" }, "not-allowed")                     // nobody is signed in
            become("p2", "")
            for (const id of ["p1", "p3", "p9", ""])
                refused(id, { name: "New" }, "not-allowed")                     // a standard profile: itself only
            refused("p1", { name: "New", actor_id: "p1" }, "not-allowed")
            compare(update("p2", { name: "  Ada2  " }), "ok")
            tryVerify(() => person("p2").name === "Ada2")
            become("p3", "")
            for (const id of ["p1", "p2", "p3"])
                refused(id, { name: "New" }, "not-allowed")                     // a guest role: not even itself
            become("p1", "1234")
            compare(update("p3", { name: "Samuel" }), "ok", "an admin: everybody, without a PIN")
            compare(update("p1", { name: "Root" }), "ok")
            tryVerify(() => person("p1").name === "Root" && person("p3").name === "Samuel")
            refused("p9", { name: "New" }, "unknown-profile")
        }

        function test_a_record_without_a_valid_id_or_role_is_left_out() {
            compare(profileRecordsCheck, "")
        }

        // Mirrors an_unknown_key_or_a_bad_value_changes_nothing, the_names_have_limits and
        // a_name_is_taken_whatever_its_case in service.rs.
        function test_mock_update_rules_match_service() {
            become("p1", "1234")
            for (const bad of [{}, { role: "admin" }, { has_pin: "x" }, { Name: "Bo" }, { avatar: "nobody" }, { avatar: "red" },
                               { color: "" }, { color: "robot" }, { color: "#c8372b" }, { color: 3 }, { name: "" }, { name: "   " }])
                refused("p2", bad, "invalid")
            refused("p2", { name: "Bo", player_name: "bo", role: "admin" }, "invalid")
            for (const key of ["name", "player_name"]) {
                const max = key === "name" ? 32 : 16
                for (const bad of ["a\tb", "a\u202eb", "a\u2066b", "a\u200fb", "a\u061cb", "a\u2028b", "a\u2029b",
                                   "a\u200bb", "a\u2060b", "a\ufeffb", "\u3164", "\u2800", "\u200d", "\u200c", "\u200c \u200d",
                                   "a\ue000b", "\ue88a", "a\udbff\udffdb", "a\uffffb", "a\ufffcb", "a\ud80d\udc30b", "a\ud80d\udc41b",
                                   "a\ufe00b", "a\udb40\udd00b", "\u0301", "\ufe0f", "\u200c\u0301 \u0301", "x".repeat(max + 1)])
                    refused("p2", { [key]: bad }, "invalid")
                compare(update("p2", { [key]: " " + "x".repeat(max) + " " }), "ok")
            }
            tryVerify(() => person("p2").name.length === 32 && person("p2").playerName.length === 16)
            compare(update("p2", { player_name: "  " }), "ok")
            tryVerify(() => person("p2").playerName === "", 1000, "none, and never the name instead")

            compare(update("p2", { name: "\u{1f469}\u200d\u{1f33e}" }), "ok", "an emoji keeps its joiner")
            compare(update("p2", { name: "\u0645\u06cc\u200c\u0646\u0627" }), "ok", "a Persian name keeps its non-joiner")
            tryVerify(() => person("p2").name === "\u0645\u06cc\u200c\u0646\u0627")
            compare(update("p1", { name: "Işık" }), "ok")
            for (const same of ["Işık", "IŞIK", "ışık", " İşik ", "Işık\u200d", "Işık\u200c", "Işık \u200c"]) {
                refused("p2", { name: same }, "name-taken")
                compare(create("p1", "1234", same, "standard", "")[0], "name-taken")
            }
            compare(create("p1", "0000", "ışık", "standard", "")[0], "wrong-pin", "without the PIN nobody learns it")
            compare(update("p1", { name: "IŞIK" }), "ok", "its own name in another case")
            for (const id of ["p1", "p2"])
                compare(update(id, { player_name: "Ace" }), "ok", "a player name may be anybody's")

            compare(update("p2", { avatar: "robot", color: "pink" }), "ok")
            tryVerify(() => person("p2").avatar === "robot" && person("p2").color === "pink")
            compare(person("p2").tint, "#c2337f", "what the shell draws")
            compare(person("p2").playerName, "Ace", "what is not named stays")
            compare(person("p2").role, "standard")
            compare(update("p2", { avatar: "" }), "ok", "back to the letter")
        }

        // Mirrors a_new_profile_gets_a_look_nobody_has and a_new_profile_keeps_what_was_chosen.
        function test_mock_new_profile_look_matches_service() {
            for (let i = 0; i < 7; ++i)
                compare(create("p1", "1234", "New " + i, "standard", "")[0], "ok")
            tryVerify(() => Profiles.profiles.length === 10)
            compare(new Set(Profiles.profiles.map(p => p.color)).size, 10, "ten people, ten colours")
            compare(create("p1", "1234", "Eleven", "standard", "")[0], "ok", "all taken: any")
            for (const bad of [{ color: "none" }, { avatar: "none" }, { pin: "1" }, { player_name: "x".repeat(17) }])
                compare(createWith("p1", "1234", Object.assign({ name: "Bo", role: "standard" }, bad), "")[0], "invalid")
            for (const bad of [{ role: "standard" }, { name: "Bo" }])
                compare(createWith("p1", "1234", bad, "")[0], "invalid", "name and role are needed")
            const r = createWith("p1", "1234", { name: "Bo", role: "standard", player_name: " Ace ", avatar: "", color: "red" }, "")
            compare(r[0], "ok")
            tryVerify(() => person(r[1]) !== undefined)
            const bo = person(r[1])
            compare([bo.playerName, bo.avatar, bo.color, bo.tint].join(), "Ace,,red,#c8372b")
        }

        // ---- Settings -> Profiles ----

        function test_add_profile_flow() {
            startShell()
            signIn("p1", "1234")
            openProfilesPane()
            tryVerify(() => find("profileRow_p1") !== null && find("profileRow_p3") !== null)

            openAddForm()
            keyClick(Qt.Key_Return)                       // name: the on-screen keyboard
            tryVerify(() => find("profileNameEntry").shown)
            typeName("Kid")
            tryVerify(() => !find("profileNameEntry").shown)
            verify(find("rowNewPin").activeFocus, "the focus goes on to the next row")
            compare(nameRowValue(), "Kid")

            createProfile()                               // Standard, no PIN: only the admin PIN is asked
            tryVerify(() => find("profilesPinPad").shown)
            compare(find("profilesPinPad").mode, "collect")
            enterPin("1234")

            tryVerify(() => Profiles.profiles.length === 4, 3000, "the profile was created")
            const kid = Profiles.profiles[3]
            compare(kid.name, "Kid")
            compare(kid.role, "standard")
            compare(kid.hasPin, false)
            tryVerify(() => find("rowAdd").activeFocus, 2000, "focus lands on Add profile")
            verify(!find("profileAddSheet").shown, "the popup closes")
            compare(find("profilesMessage").visible, false, "the pane says nothing: the toast does")
            tryVerify(() => find("profileRow_p4") !== null, 2000, "and the list shows the new profile")

            Profiles.lock()                               // the picker lists 4 profiles
            tryCompare(Profiles, "activeProfile", "")
            tryVerify(() => find("profileList").count === 4)
        }

        function test_add_profile_with_pin() {
            startShell()
            signIn("p1", "1234")
            openProfilesPane()
            openAddForm()
            keyClick(Qt.Key_Return)
            tryVerify(() => find("profileNameEntry").shown)
            typeName("Mia")
            verify(find("rowNewPin").activeFocus)
            keyClick(Qt.Key_Return)                       // protect with a PIN
            verify(find("rowNewPin").checked)
            createProfile()
            tryVerify(() => find("profilesPinPad").shown)
            compare(find("profilesPinPad").mode, "collect-confirm")
            enterPin("2580")                              // new PIN, then its confirmation
            compare(find("profilesPinPad").stage, 1)
            enterPin("2580")
            tryVerify(() => find("profilesPinPad").shown && find("profilesPinPad").mode === "collect", 2000, "then the admin PIN")
            enterPin("1234")
            tryVerify(() => Profiles.profiles.length === 4, 3000)
            compare(Profiles.profiles[3].name, "Mia")
            compare(Profiles.profiles[3].hasPin, true)
            changePin("p4", "2580", "2580")               // the PIN is the one that was typed
            compare(pinSpy.signalArguments[0][1], "ok")
        }

        function test_add_profile_wrong_admin_pin() {
            startShell()
            signIn("p1", "1234")
            openProfilesPane()
            openAddForm()
            keyClick(Qt.Key_Return)
            tryVerify(() => find("profileNameEntry").shown)
            typeName("Kid")
            createProfile()
            tryVerify(() => find("profilesPinPad").shown)
            enterPin("0000")
            tryVerify(() => findChild(find(padName), "pinMessage").text === "Wrong PIN. 4 attempts left.", 3000, "the same pad says so")
            verify(find("profilesPinPad").shown && padKeys().activeFocus)
            compare(findChild(find(padName), "pinTitle").text, "Player One, enter your PIN")
            compare(Profiles.profiles.length, 3, "nothing was created")
            enterPin("1234")                              // only that PIN is asked again
            tryVerify(() => Profiles.profiles.length === 4, 3000)
            compare(Profiles.profiles[3].name, "Kid")
            tryVerify(() => find("rowAdd").activeFocus)
        }

        function test_add_profile_locked_out_message() {
            startShell()
            signIn("p1", "1234")
            for (let i = 0; i < 4; ++i)
                Profiles.switchTo("p1", "0000")           // 4 wrong PINs from elsewhere
            openProfilesPane()
            openAddForm()
            keyClick(Qt.Key_Return)
            tryVerify(() => find("profileNameEntry").shown)
            typeName("Kid")
            createProfile()
            tryVerify(() => find("profilesPinPad").shown)
            enterPin("0000")                              // the 5th failure locks it
            tryVerify(() => findChild(find(padName), "pinMessage").text.indexOf("Too many attempts. Try again in ") === 0, 3000, "that pad counts down")
            verify(find("profilesPinPad").locked && padKeys().activeFocus)
            compare(Profiles.profiles.length, 3)
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("formAccept").activeFocus, 2000, "Back returns to the popup")
            compare(nameRowValue(), "Kid", "with everything filled in")
        }

        function test_add_needs_a_name() {
            startShell()
            signIn("p1", "1234")
            openProfilesPane()
            openAddForm()
            const y = find("formAccept").mapToItem(tc.shell, 0, 0).y
            createProfile()
            verify(!find("profilesPinPad").shown, "no PIN is asked without a name")
            compare(find("formLine").text, "Enter a name first.")
            verify(find("formAccept").activeFocus)
            compare(find("formAccept").mapToItem(tc.shell, 0, 0).y, y, "nothing moves")
        }

        function test_cancel_pin_pad_aborts_the_flow() {
            startShell()
            signIn("p1", "1234")
            openProfilesPane()
            openAddForm()
            keyClick(Qt.Key_Return)
            tryVerify(() => find("profileNameEntry").shown)
            typeName("Kid")
            createProfile()
            tryVerify(() => find("profilesPinPad").shown)
            keyClick(Qt.Key_Escape)                       // Back on an empty pad
            tryVerify(() => !find("profilesPinPad").shown)
            tryVerify(() => find("formAccept").activeFocus, 2000, "focus is back on Create profile")
            compare(Profiles.profiles.length, 3)
            compare(createSpy.count, 0, "nothing was sent")
        }

        function test_add_hidden_for_standard() {
            startShell()
            signIn("p2", "")                              // Ada, a standard profile
            openMyProfilePane()
            verify(find("category_profiles") === null, "Manage profiles is not listed for a standard profile")
            compare(find("rowWho").kind, "info")
            compare(find("rowRenameMe").kind, "action")
            compare(find("rowActivity").kind, "page")
            compare(findChild(find("rowWho"), "label").text, "Ada")
            compare(findChild(find("rowWho"), "value").text, "Standard")
            verify(find("rowChangePin").visible)
            compare(findChild(find("rowChangePin"), "label").text, "Set a PIN")
            verify(!find("rowRemovePin").visible, "no PIN to remove")
            // The first row has focus, and the hidden ones are skipped when moving.
            tryVerify(() => find("rowWho").activeFocus)
            for (let i = 0; i < 6; ++i)
                keyClick(Qt.Key_Down)
            verify(find("rowActivity").activeFocus, "the last row is Activity (T-247)")
            keyClick(Qt.Key_Up)
            verify(find("rowChangePin").activeFocus)
        }

        function test_admin_cannot_remove_pin() {
            startShell()
            signIn("p1", "1234")
            openMyProfilePane()
            compare(findChild(find("rowChangePin"), "label").text, "Change my PIN")
            verify(!find("rowRemovePin").visible, "an admin keeps a PIN")
            verify(find("category_profiles") !== null, "an admin sees Manage profiles")
            compare(find("paneProfiles"), null, "and it is another category (not built until it is selected, T-349)")
            verify(find("rowAdd") === null || !find("rowAdd").visible, "Add profile is not in My profile")
        }

        function test_change_pin() {
            startShell()
            signIn("p2", "")
            openMyProfilePane()
            goToRow("rowChangePin")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("myProfilePinPad").shown)
            const pad = find("myProfilePinPad")
            compare(pad.mode, "collect-confirm")          // Ada has no PIN: no current-PIN step

            enterPin("1357")
            compare(pad.stage, 1, "now asks for the confirmation")
            enterPin("1111")                              // does not match
            verify(pad.shown)
            compare(pad.message, "PINs don't match")
            compare(pad.stage, 0, "collection restarts")
            compare(pad.entered, "")
            compare(pinSpy.count, 0, "nothing was sent")

            enterPin("2468")
            enterPin("2468")                              // matches: setPin
            tryVerify(() => pinSpy.count === 1, 3000)
            compare(pinSpy.signalArguments[0][0], "p2")
            compare(pinSpy.signalArguments[0][1], "ok")
            tryVerify(() => find("myProfileMessage").text === "PIN changed.")
            verify(Profiles.profiles[1].hasPin)
            tryVerify(() => find("rowChangePin").activeFocus, 2000, "focus is back on the row")
            compare(findChild(find("rowChangePin"), "label").text, "Change my PIN")
            verify(find("rowRemovePin").visible)

            Profiles.lock()                               // the new PIN works at the picker
            tryCompare(Profiles, "activeProfile", "")
            tryVerify(() => find("profileList").activeFocus)
            keyClick(Qt.Key_Right)                        // Ada (the picker was not used to sign in)
            compare(find("profileList").currentIndex, 1)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("pinPad").shown)
            for (const d of "2468")
                keyClick(d)
            keyClick(Qt.Key_Enter)
            tryCompare(Profiles, "activeProfile", "p2")
        }

        // Giving up on the pad for the new PIN forgets the current one, which was typed before it.
        function test_change_pin_given_up_forgets_the_current_pin() {
            startShell()
            signIn("p1", "1234")
            openMyProfilePane()
            goToRow("rowChangePin")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("myProfilePinPad").shown)
            enterPin("1234")
            compare(find("paneMyProfile").pinFlow.oldPin, "1234")
            compare(find("myProfilePinPad").mode, "collect-confirm")
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("rowChangePin").activeFocus, 2000)
            compare(find("paneMyProfile").pinFlow.oldPin, "")
            compare(pinSpy.count, 0)
        }

        // Somebody else signs in, or the person gets another role, while a PIN is asked: the pad and what was typed
        // before it are gone, so nobody can finish it for the one who began.
        function test_change_pin_ends_with_the_person_data() {
            const rows = []
            for (const step of ["oldPin", "newPin", "repeat"]) {
                for (const [who, go] of [["another admin", () => Profiles.switchTo("p3", "")], ["a standard profile", () => Profiles.switchTo("p2", "")],
                                         ["a lost role", () => Profiles.mockSetRole("p1", "standard")]])
                    rows.push({ tag: step + ", " + who, step: step, go: go })
            }
            return rows
        }
        function test_change_pin_ends_with_the_person(data) {
            startShell()
            Profiles.mockSetRole("p3", "admin")
            tryVerify(() => Profiles.profiles[2].role === "admin")
            signIn("p1", "1234")
            openMyProfilePane()
            goToRow("rowChangePin")
            keyClick(Qt.Key_Return)
            const pad = find("myProfilePinPad")
            const flow = find("paneMyProfile").pinFlow
            verify(pad.shown)
            if (data.step !== "oldPin")
                enterPin("1234")
            if (data.step === "repeat")
                enterPin("2468")
            keyClick(Qt.Key_1)
            compare(flow.oldPin, data.step === "oldPin" ? "" : "1234")
            data.go()
            tryVerify(() => !flow.active, 2000)
            compare([flow.oldPin, pad.entered, pad.firstEntry, pad.shown], ["", "", "", false])
            wait(20)
            verify(!pad.shown && !flow.active)
            compare(pinSpy.count, 0)
            // Whoever begins now begins for themselves, from the first step.
            find("rowChangePin").activated()
            compare(flow.profileId, Profiles.activeProfile)
            compare(flow.oldPin, "")
            compare(flow.step, Profiles.active.hasPin ? "oldPin" : "newPin")
        }

        // The service has the PIN already: its answer says nothing to the next person.
        function test_change_pin_answer_after_the_person_is_nobodys() {
            startShell()
            signIn("p1", "1234")
            openMyProfilePane()
            goToRow("rowChangePin")
            keyClick(Qt.Key_Return)
            enterPin("1234")
            enterPin("2468")
            const pad = find("myProfilePinPad")
            const flow = find("paneMyProfile").pinFlow
            pad.entered = "2468"
            pad.submit()
            compare(flow.step, "setting")
            Profiles.personChanged()
            compare([flow.active, flow.oldPin], [false, ""])
            tryCompare(pinSpy, "count", 1)
            wait(0)
            compare(find("myProfileMessage").text, "")
        }

        // The list told again is nobody new.
        function test_change_pin_goes_on_when_only_the_list_comes() {
            startShell()
            signIn("p1", "1234")
            openMyProfilePane()
            goToRow("rowChangePin")
            keyClick(Qt.Key_Return)
            enterPin("1234")
            const lists = listSpy.count
            Profiles.refresh()
            tryVerify(() => listSpy.count > lists)
            wait(20)
            verify(find("myProfilePinPad").shown)
            compare(find("paneMyProfile").pinFlow.oldPin, "1234")
        }

        // The rename keyboard, the question and the pad of a deletion end the same way.
        function test_rename_and_delete_end_with_the_person_data() {
            return [{ tag: "rename", step: "name" }, { tag: "the question", step: "confirm" }, { tag: "the PIN", step: "pin" }]
        }
        function test_rename_and_delete_end_with_the_person(data) {
            startShell()
            Profiles.mockSetRole("p3", "admin")
            tryVerify(() => Profiles.profiles[2].role === "admin")
            signIn("p1", "1234")
            openProfilesPane()
            if (data.step === "name") {
                openProfilePage("p2")
                keyClick(Qt.Key_Return)
            } else {
                openConfirmFor("p2", true)
            }
            const flow = find("managedProfileBody").manageFlow
            if (data.step === "pin") {
                keyClick(Qt.Key_Right)
                keyClick(Qt.Key_Return)
                tryVerify(() => find("managedProfilePinPad").shown)
            }
            compare(flow.step, data.step)
            Profiles.switchTo("p3", "")             // an admin too: the page stays open
            tryVerify(() => !flow.active, 2000)
            for (const name of ["managedProfilePinPad", "managedProfileDeleteConfirm", "managedProfileRenameEntry"])
                verify(!find(name).shown, name)
            wait(20)
            compare(deleteSpy.count, 0)
            compare(Profiles.profiles.length, 3)
        }

        function test_change_pin_wrong_current_pin() {
            startShell()
            changePin("p2", "", "2468")
            signIn("p2", "2468")
            openMyProfilePane()
            goToRow("rowChangePin")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("myProfilePinPad").shown)
            compare(find("myProfilePinPad").mode, "collect")   // asks for the current PIN first
            enterPin("0000")
            enterPin("1357")
            enterPin("1357")
            tryVerify(() => find("myProfileMessage").text.indexOf("attempt") >= 0, 3000)
            verify(find("myProfileMessage").text.indexOf("4") >= 0)
            compare(Profiles.profiles[1].hasPin, true)
            changePin("p2", "2468", "2468")
            compare(pinSpy.signalArguments[pinSpy.count - 1][1], "ok", "the PIN did not change")
        }

        function test_remove_own_pin() {
            startShell()
            changePin("p2", "", "2468")
            signIn("p2", "2468")
            openMyProfilePane()
            verify(find("rowRemovePin").visible)
            goToRow("rowRemovePin")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("myProfilePinPad").shown)
            compare(find("myProfilePinPad").mode, "collect")
            enterPin("2468")
            tryVerify(() => find("myProfileMessage").text === "PIN removed.", 3000)
            compare(Profiles.profiles[1].hasPin, false)
            verify(!find("rowRemovePin").visible)
            tryVerify(() => find("rowChangePin").activeFocus, 2000, "focus is not lost when the focused row disappears")
        }

        // ---- rename and delete ----

        function selectRow(id) {
            goToRow("profileRow_" + id)
            keyClick(Qt.Key_Return)
        }

        // A on another profile's row: its page opens with Rename focused (RUY-715). Its modals have
        // their own names ("managedProfile...").
        function openProfilePage(id) {
            selectRow(id)
            tryCompare(tc.shell, "currentPage", "managedProfile")
            tryVerify(() => find("rowRename").activeFocus, 2000, "Rename is focused first")
            tc.padName = "managedProfilePinPad"
        }

        // Back from the profile page: Manage profiles, focus on that profile's row.
        function backToRow(id) {
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "settings")
            tryVerify(() => find("profileRow_" + id) !== null && find("profileRow_" + id).activeFocus, 2000,
                      "focus is back on the profile's row: " + (Window.activeFocusItem ? Window.activeFocusItem.objectName : "none"))
        }

        function openConfirmFor(id, exists) {
            if (!exists)
                create("p1", "1234", "Kid", "standard", "")
            tryVerify(() => find("profileRow_" + id) !== null)
            openProfilePage(id)
            tryVerify(() => find("rowDelete").visible, 2000)
            keyClick(Qt.Key_Down)
            tryVerify(() => find("rowDelete").activeFocus)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("managedProfileDeleteConfirm").shown)
        }

        function focusName() { return Window.activeFocusItem ? Window.activeFocusItem.objectName : "none" }

        // RUY-715: A on another profile opens its page: the profile as a fact, then Rename and Delete,
        // focused in that order; Back returns to the profile's row.
        function test_profile_page_opens_with_rename_then_delete() {
            startShell()
            signIn("p1", "1234")
            openProfilesPane()
            openProfilePage("p2")
            compare(findChild(find("rowManagedWho"), "label").text, "Standard", "the fact row is the role, not the title")
            compare(findChild(find("rowManagedWho"), "value").text, "No PIN")
            verify(!find("page_managedProfile").isLastAdmin)
            compare(find("page_managedProfile").title, "Ada")
            compare(find("rowRename").kind, "action")
            compare(find("rowDelete").kind, "action")
            compare(findChild(find("rowRename"), "label").text, "Rename Ada")
            compare(findChild(find("rowDelete"), "label").text, "Delete Ada")
            verify(find("rowRename").activeFocus)
            keyClick(Qt.Key_Down)
            tryVerify(() => find("rowDelete").activeFocus, 2000, "Delete follows Rename")
            keyClick(Qt.Key_Up)
            tryVerify(() => find("rowRename").activeFocus)
            backToRow("p2")
            verify(find("paneProfiles").activeFocus, "the list has the focus again")
            tryVerify(() => find("rowRename") === null, 3000, "the page is gone")
        }

        // RUY-722: a PIN shows in the fact row's value; a second admin can be deleted.
        function test_profile_page_pin_state_and_second_admin_can_be_deleted() {
            startShell()
            signIn("p1", "1234")
            openProfilesPane()
            const made = create("p1", "1234", "Root", "admin", "4321")
            compare(made[0], "ok")
            openProfilePage(made[1])
            compare(findChild(find("rowManagedWho"), "label").text, "Admin")
            compare(findChild(find("rowManagedWho"), "value").text, "PIN set")
            compare(find("page_managedProfile").adminCount, 2)
            verify(!find("page_managedProfile").isLastAdmin)
            verify(find("rowDelete").visible)
        }

        // Left leaves the page too, and a profile opened again shows its own name.
        function test_profile_page_left_leaves_and_each_profile_has_its_own() {
            startShell()
            signIn("p1", "1234")
            openProfilesPane()
            openProfilePage("p2")
            keyClick(Qt.Key_Left)
            tryCompare(tc.shell, "currentPage", "settings")
            tryVerify(() => find("profileRow_p2").activeFocus, 2000)
            keyClick(Qt.Key_Down)
            tryVerify(() => find("profileRow_p3").activeFocus)
            tryVerify(() => find("rowRename") === null, 3000, "the first page is gone")
            openProfilePage("p3")
            compare(findChild(find("rowManagedWho"), "label").text, "Guest")
            compare(findChild(find("rowManagedWho"), "value").text, "No PIN")
        }

        // Your own profile opens nothing from the list (it says where it is), and a page forced open
        // for it (a deep link) offers neither Rename nor Delete.
        function test_own_profile_row_opens_nothing_and_its_page_offers_nothing() {
            startShell()
            signIn("p1", "1234")
            openProfilesPane()
            selectRow("p1")
            compare(tc.shell.currentPage, "settings", "no page opened")
            verify(find("rowRename") === null)
            tryVerify(() => find("profilesMessage").text.indexOf("My profile") >= 0, 2000, "the pane says where")
            tryVerify(() => find("profileRow_p1").activeFocus, 2000, "focus stays on the row")
            tc.shell.openPage("managedProfile", { id: "p1" })
            tryCompare(tc.shell, "currentPage", "managedProfile")
            verify(!find("rowRename").visible, "your own profile is not renamed here")
            verify(!find("rowDelete").visible, "nor deleted")
        }

        // The signed-in profile stops being an admin while a profile page is open: the page closes.
        function test_profile_page_closes_when_the_admin_changes() {
            startShell()
            signIn("p1", "1234")
            openProfilesPane()
            openProfilePage("p3")
            Profiles.switchTo("p2", "")
            tryCompare(Profiles, "activeProfile", "p2")
            tryCompare(tc.shell, "currentPage", "settings")
            tryVerify(() => find("page_managedProfile") === null, 3000, "the page is gone")
            tryVerify(() => find("category_profiles") === null, 2000, "and so is Manage profiles")
            tryVerify(() => find("categoryList").activeFocus, 2000, "focus lands on the category list: " + focusName())
        }

        // The profile is deleted behind the page's back: the page closes and the focus lands on the next row.
        function test_profile_page_closes_when_its_profile_is_removed() {
            startShell()
            signIn("p1", "1234")
            openProfilesPane()
            openProfilePage("p2")
            compare(remove("p1", "1234", "p2")[1], "ok")
            tryCompare(tc.shell, "currentPage", "settings")
            tryVerify(() => find("profileRow_p2") === null)
            tryVerify(() => find("profileRow_p3") !== null && find("profileRow_p3").activeFocus, 2000,
                      "focus goes to the next row: " + focusName())
        }

        function test_rename_other() {
            startShell()
            signIn("p1", "1234")
            openProfilesPane()
            openProfilePage("p2")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("managedProfileRenameEntry").shown)
            compare(find("managedProfileRenameEntry").text, "Ada", "pre-filled with the current name")
            typeName("m", "managedProfileRenameEntry")
            tryVerify(() => Profiles.profiles[1].name === "Adam", 3000)
            verify(!find("managedProfilePinPad").shown, "no PIN (owner, 2026-12-27)")
            tryVerify(() => find("rowRename").activeFocus, 2000, "the page stays, focus back on Rename: " + focusName())
            compare(tc.shell.currentPage, "managedProfile")
            compare(findChild(find("rowManagedWho"), "label").text, "Standard")
            compare(find("page_managedProfile").title, "Adam")
            compare(findChild(find("rowRename"), "label").text, "Rename Adam")
            tryVerify(() => find("managedProfileMessage").text === "Profile renamed.")
            backToRow("p2")
            compare(findChild(find("profileRow_p2"), "label").text, "Adam")
        }

        // The answer to another change of the same profile (here one that is refused) is not the rename's.
        function test_a_rename_takes_only_its_own_answer() {
            startShell()
            signIn("p1", "1234")
            openProfilesPane()
            openProfilePage("p2")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("managedProfileRenameEntry").shown)
            Profiles.mockHoldTries(true)
            typeName("m", "managedProfileRenameEntry")
            const other = Profiles.updateProfile("p2", { name: "Sam" })
            const count = updateSpy.count
            Profiles.mockAnswerTry(other)
            tryCompare(updateSpy, "count", count + 1)
            compare(updateSpy.signalArguments[count][1], "name-taken")
            compare(updateSpy.signalArguments[count][2], other)
            compare(find("managedProfileMessage").text, "", "nothing is said yet")
            Profiles.mockHoldTries(false)
            Profiles.mockAnswerTry(other - 1)
            tryVerify(() => find("managedProfileMessage").text === "Profile renamed.")
        }

        // Someone else has the name: the old one stays, the row has the focus and a sentence says why.
        function test_rename_to_a_taken_name() {
            startShell()
            signIn("p1", "1234")
            Profiles.mockSetName("p3", "adam")
            openProfilesPane()
            openProfilePage("p2")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("managedProfileRenameEntry").shown)
            typeName("m", "managedProfileRenameEntry")
            tryVerify(() => find("managedProfileMessage").text === "Someone here is already called Adam.", 2000)
            verify(find("rowRename").activeFocus, "the focus is on Rename: " + focusName())
            compare(Profiles.profiles[1].name, "Ada")
        }

        function test_rename_self_standard() {
            startShell()
            signIn("p2", "")
            openMyProfilePane()
            goToRow("rowRenameMe")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("myProfileRenameEntry").shown)
            typeName("m", "myProfileRenameEntry")
            tryVerify(() => Profiles.profiles[1].name === "Adam", 3000)   // Ada has no PIN: none asked
            verify(!find("myProfilePinPad").shown)
            tryVerify(() => find("rowRenameMe").activeFocus, 2000, "focus is back on Rename")
            compare(findChild(find("rowWho"), "label").text, "Adam", "the identity row shows the new name")
        }

        function test_delete_cancel() {
            startShell()
            signIn("p1", "1234")
            openProfilesPane()
            openConfirmFor("p4")
            verify(findChild(find("managedProfileDeleteConfirm"), "powerCancel").activeFocus, "Cancel is focused first")
            keyClick(Qt.Key_Return)
            tryVerify(() => !find("managedProfileDeleteConfirm").shown)
            compare(Profiles.profiles.length, 4)
            compare(deleteSpy.count, 0)
            tryVerify(() => find("rowDelete").activeFocus, 2000, "focus is back on Delete")
            compare(tc.shell.currentPage, "managedProfile", "the page stays")
        }

        function test_delete_confirm() {
            startShell()
            signIn("p1", "1234")
            openProfilesPane()
            openConfirmFor("p4")
            keyClick(Qt.Key_Right)
            verify(findChild(find("managedProfileDeleteConfirm"), "powerConfirm").activeFocus)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("managedProfilePinPad").shown)
            enterPin("1234")
            tryVerify(() => Profiles.profiles.length === 3, 3000)
            tryCompare(tc.shell, "currentPage", "settings")
            tryVerify(() => find("profileRow_p4") === null)
            tryVerify(() => find("profilesMessage").text.indexOf("deleted") >= 0, 2000, "the list says it")
            tryVerify(() => find("profileRow_p3") !== null && find("profileRow_p3").activeFocus, 2000,
                      "focus goes to the previous row at the end of the list: "
                      + (Window.activeFocusItem ? Window.activeFocusItem.objectName : "none"))
        }

        function test_delete_not_offered() {
            startShell()
            signIn("p1", "1234")
            openProfilesPane()
            selectRow("p1")                               // the active profile: renamed and PIN'd under My profile
            compare(tc.shell.currentPage, "settings", "your own profile opens no page")
            verify(find("rowRename") === null && find("rowDelete") === null)
            verify(find("profilesMessage").text.indexOf("My profile") >= 0, "and the pane says where")
            tryVerify(() => find("profileRow_p1").activeFocus, 2000, "focus stays on the row")
            keyClick(Qt.Key_Down)
            tryVerify(() => find("profileRow_p2").activeFocus)
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "managedProfile")
            tryVerify(() => find("rowDelete").visible)
        }

        // RUY-685: a kept guest-role profile (mock p3, "Sam") is renamed and deleted like any other.
        function test_guest_role_profile_is_managed() {
            startShell()
            signIn("p1", "1234")
            openProfilesPane()
            compare(Profiles.profiles.find(p => p.id === "p3").role, "guest")
            openProfilePage("p3")
            tryVerify(() => find("rowRename").visible && find("rowDelete").visible, 2000, "both rows are offered")
            verify(find("rowRename").enabled && find("rowDelete").enabled)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("managedProfileRenameEntry").shown)
            compare(find("managedProfileRenameEntry").text, "Sam", "pre-filled with the current name")
            typeName("x", "managedProfileRenameEntry")
            tryVerify(() => Profiles.profiles.find(p => p.id === "p3").name === "Samx", 3000)
            tryVerify(() => find("rowRename").activeFocus, 2000, "focus is back on Rename")
            keyClick(Qt.Key_Down)
            tryVerify(() => find("rowDelete").activeFocus)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("managedProfileDeleteConfirm").shown)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("managedProfilePinPad").shown)
            enterPin("1234")
            tryVerify(() => Profiles.profiles.find(p => p.id === "p3") === undefined, 3000)
            tryCompare(tc.shell, "currentPage", "settings")
            tryVerify(() => find("profileRow_p3") === null)
        }

        function test_delete_wrong_pin() {
            startShell()
            signIn("p1", "1234")
            openProfilesPane()
            openConfirmFor("p4")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("managedProfilePinPad").shown)
            enterPin("0000")
            tryVerify(() => find("managedProfileMessage").text.indexOf("4 attempt") >= 0, 3000)
            compare(Profiles.profiles.length, 4, "nothing was deleted")
            compare(tc.shell.currentPage, "managedProfile", "the page stays")
            tryVerify(() => find("rowDelete").activeFocus, 2000, "focus is back on Delete: " + focusName())
        }

        // ---- My profile and Manage profiles (T-315) ----

        function rowNames(pane) { return pane.focusableRows().map(r => r.objectName) }

        function categoryKeys() {
            return find("categoryList").model.map(c => "category_" + c.key)
        }

        function test_categories_for_an_admin() {
            startShell()
            signIn("p1", "1234")
            openSettingsList()
            const keys = categoryKeys()
            compare(keys[0], "category_myprofile", "My profile is first")
            compare(keys[1], "category_profiles", "Manage profiles is second")
            compare(find("categoryList").count, 15)   // Home since RUY-1883
            compare(find("categoryList").currentItem.Accessible.name, "My profile")
            keyClick(Qt.Key_Down)
            compare(find("categoryList").currentItem.Accessible.name, "Manage profiles")
        }

        function test_each_row_is_in_exactly_one_pane() {
            startShell()
            signIn("p1", "1234")
            openSettingsList()
            // My profile: who I am, rename me, the PIN row (an admin keeps theirs), Activity.
            compare(rowNames(find("paneMyProfile")), ["rowWho", "rowRenameMe", "rowChangePin", "rowActivity"])
            keyClick(Qt.Key_Down)
            // Manage profiles: the list, Add profile; Rename / Delete only for a selected other profile.
            compare(rowNames(find("paneProfiles")), ["profileRow_p1", "profileRow_p2", "profileRow_p3", "rowAdd"])
            compare(find("paneMyProfile").pad, null, "the modals are built on the first one opened (T-349)")
            find("paneMyProfile").beginModal()           // what the first modal a pane opens does
            find("paneProfiles").beginModal()
            compare(find("paneMyProfile").pad.objectName, "myProfilePinPad")
            compare(find("paneProfiles").pad.objectName, "profilesPinPad")
        }

        function test_categories_for_a_standard_profile() {
            startShell()
            signIn("p2", "")
            openSettingsList()
            verify(find("category_profiles") === null, "no Manage profiles")
            compare(find("categoryList").count, 14)   // Home since RUY-1883
            compare(categoryKeys()[0], "category_myprofile")
            compare(categoryKeys()[1], "category_network", "the next category follows My profile at once")
            compare(rowNames(find("paneMyProfile")), ["rowWho", "rowRenameMe", "rowChangePin", "rowActivity"])
        }

        function test_guest_has_a_small_my_profile() {
            startShell()
            signIn("p3", "")
            openSettingsList()
            verify(find("category_profiles") === null, "no Manage profiles for a guest")
            compare(rowNames(find("paneMyProfile")), ["rowWho", "rowActivity"], "a guest cannot rename or set a PIN")
            compare(findChild(find("rowWho"), "value").text, "Guest")
        }

        function test_standard_cannot_reach_manage_by_keys() {
            startShell()
            signIn("p2", "")
            openSettingsList()
            const list = find("categoryList")
            for (let i = 0; i < list.count; ++i) {      // the last Down is clamped
                compare(find("paneProfiles"), null, "Manage profiles is never built (index " + list.currentIndex + ")")
                verify(list.currentItem.objectName !== "category_profiles")
                keyClick(Qt.Key_Down)
            }
            compare(list.currentIndex, list.count - 1)
            for (let i = list.count - 1; i > 0; --i)
                keyClick(Qt.Key_Up)
            compare(list.currentItem.objectName, "category_myprofile")
            keyClick(Qt.Key_Right)
            compare(find("paneProfiles"), null)
            tryVerify(() => find("paneMyProfile").activeFocus, 2000, "Right enters My profile")
            keyClick(Qt.Key_Escape)
            tryVerify(() => list.activeFocus)
            // A deep link to it opens My profile instead.
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "")
            tc.shell.openPage("settings", { category: "profiles" })
            tryCompare(tc.shell, "currentPage", "settings")
            tryVerify(() => find("categoryList").activeFocus, 2000)
            compare(find("categoryList").currentItem.objectName, "category_myprofile")
            verify(find("paneMyProfile").visible)
        }

        function test_admin_deep_link_lands_on_manage() {
            startShell()
            signIn("p1", "1234")
            tc.shell.openPage("settings", { category: "profiles" })
            tryCompare(tc.shell, "currentPage", "settings")
            tryVerify(() => find("categoryList").activeFocus, 2000)
            compare(find("categoryList").currentItem.objectName, "category_profiles")
            verify(find("paneProfiles").visible)
        }

        // The signed-in profile changes to a standard one while Manage profiles is open: the
        // category disappears and focus lands on the category list.
        function test_role_switch_while_manage_is_open_leaves_it() {
            startShell()
            signIn("p1", "1234")
            openProfilesPane()
            verify(find("paneProfiles").activeFocus)
            Profiles.switchTo("p2", "")
            tryCompare(Profiles, "activeProfile", "p2")
            tryVerify(() => find("category_profiles") === null, 2000, "Manage profiles left the list")
            tryVerify(() => find("categoryList").activeFocus, 2000, "focus lands on the category list")
            verify(!find("paneProfiles").activeFocus)
            verify(!find("paneProfiles").visible)
            compare(find("categoryList").currentItem.objectName, "category_myprofile", "My profile is selected")
            verify(find("paneMyProfile").visible)
            keyClick(Qt.Key_Right)
            tryVerify(() => find("paneMyProfile").activeFocus, 2000, "and it can be entered")
            compare(findChild(find("rowWho"), "label").text, "Ada")
        }

        // Nobody is signed in, so Manage profiles leaves the list of a page that is closing: it takes no focus from the picker.
        function test_lock_on_manage_profiles_leaves_the_focus_on_the_picker() {
            startShell()
            signIn("p1", "1234")
            openProfilesPane()
            Profiles.lock()
            tryVerify(() => find("page_settings") === null, 2000, "Settings is closed")
            tryVerify(() => find("profileList").activeFocus, 2000, "the picker has the focus: " + focusName())
        }

        // The selected category stays selected when the list changes around it.
        function test_role_switch_keeps_the_selected_category() {
            startShell()
            signIn("p1", "1234")
            openSettingsList()
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)                         // Network (third with Manage profiles)
            compare(find("categoryList").currentItem.objectName, "category_network")
            Profiles.switchTo("p2", "")
            tryCompare(Profiles, "activeProfile", "p2")
            tryVerify(() => find("category_profiles") === null, 2000)
            compare(find("categoryList").currentItem.objectName, "category_network")
            compare(find("categoryList").currentIndex, find("page_settings").categories.findIndex(c => c.key === "network"))
            verify(find("paneNetwork").visible)
        }

        function test_rename_self_as_admin_under_my_profile() {
            startShell()
            signIn("p1", "1234")
            openMyProfilePane()
            tryVerify(() => find("rowWho").activeFocus, 2000, "the pane opens on the identity row")
            keyClick(Qt.Key_Down)
            tryVerify(() => find("rowRenameMe").activeFocus)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("myProfileRenameEntry").shown)
            typeName("2", "myProfileRenameEntry")
            tryVerify(() => Profiles.profiles[0].name === "Player One2", 3000)
            verify(!find("myProfilePinPad").shown, "an admin's own name neither")
            tryVerify(() => find("rowRenameMe").activeFocus, 2000, "focus is back on Rename")
            compare(findChild(find("rowWho"), "label").text, "Player One2")
            tryVerify(() => find("myProfileMessage").text === "Profile renamed.")
        }

        // A second admin: Manage profiles offers Delete for it while another admin (the signed-in
        // one) exists, and the delete goes through. Deleting the last admin is refused by the mock
        // (test_delete_rules above) and cannot be reached here: the only admin who can open this pane
        // is the signed-in one, who is never offered Delete for themselves.
        function test_second_admin_is_deletable_in_manage() {
            startShell()
            signIn("p1", "1234")
            compare(create("p1", "1234", "Admin2", "admin", "4321")[0], "ok")
            tryVerify(() => Profiles.profiles.length === 4)
            openProfilesPane()
            openProfilePage("p4")
            verify(find("rowDelete").visible, "a second admin can be deleted while another admin exists")
            keyClick(Qt.Key_Down)
            tryVerify(() => find("rowDelete").activeFocus)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("managedProfileDeleteConfirm").shown)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("managedProfilePinPad").shown)
            enterPin("1234")
            tryVerify(() => Profiles.profiles.length === 3, 3000, "the second admin was deleted")
            tryCompare(tc.shell, "currentPage", "settings")
            tryVerify(() => find("profileRow_p4") === null)
            // The one admin left is the signed-in one: selecting oneself opens no page, so no Delete.
            tryVerify(() => find("profileRow_p3").activeFocus, 2000)
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Up)
            tryVerify(() => find("profileRow_p1").activeFocus)
            keyClick(Qt.Key_Return)
            compare(tc.shell.currentPage, "settings")
            // The deleted admin's page (and its rowDelete) is destroyed after its close, which can lag under load
            // (failed three times on lead-26's loaded host): wait for it to go, then prove no page opened since.
            tryVerify(() => find("rowDelete") === null, 2000, "the closed profile page is gone")
            wait(Theme.pageMs + 50)
            compare(tc.shell.currentPage, "settings", "selecting oneself opened no page")
            verify(find("rowDelete") === null, "no Delete for the last admin")
        }

        function test_back_leaves_each_pane_to_the_category_list() {
            startShell()
            signIn("p1", "1234")
            openMyProfilePane()
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("categoryList").activeFocus, 2000, "My profile -> list")
            compare(find("categoryList").currentItem.objectName, "category_myprofile")
            keyClick(Qt.Key_Down)
            enterPane("paneProfiles")
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("categoryList").activeFocus, 2000, "Manage profiles -> list")
            compare(find("categoryList").currentItem.objectName, "category_profiles")
            compare(tc.shell.currentPage, "settings")
        }

        function test_zz_screenshots_my_profile() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            Notifications.pending = []
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            startShell()
            signIn("p1", "1234")
            openMyProfilePane()
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/11-settings-my-profile.png")
        }

        function test_zz_screenshots_standard_categories() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            Notifications.pending = []
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            startShell()
            signIn("p2", "")
            openSettingsList()
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/12-settings-categories-standard.png")
        }

        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            Notifications.pending = []                    // toasts left by earlier tests would cover the rows
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            startShell()
            signIn("p1", "1234")
            openProfilesPane()
            goToRow("rowAdd")
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/10-settings-profiles.png")
        }

        function test_zz_screenshots_delete() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            Notifications.pending = []
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            startShell()
            signIn("p1", "1234")
            openProfilesPane()
            openConfirmFor("p4")
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/24-profile-delete-confirm.png")
        }

        // RUY-715: Manage profiles with another profile's row focused (its chevron says A opens something),
        // and that profile's page, English and Turkish, at 1080p and 720p.
        function profilePageShots(dir, lang, w, h) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            Notifications.pending = []
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            const tag = lang + "-" + h + "p"
            host.width = w
            host.height = h
            DeviceSettings.language = lang
            try {
                startShell()
                signIn("p1", "1234")
                openProfilesPane()
                goToRow("profileRow_p2")
                wait(600)
                grabImage(tc.shell).save(dir + "26-profile-list-" + tag + ".png")
                keyClick(Qt.Key_Return)
                tryCompare(tc.shell, "currentPage", "managedProfile")
                tryVerify(() => find("rowRename").activeFocus, 2000)
                wait(600)
                grabImage(tc.shell).save(dir + "26-profile-page-" + tag + ".png")
            } finally {
                DeviceSettings.language = "en"
                host.width = 1280
                host.height = 720
            }
        }
        function test_zz_screenshots_profile_page_en_1080() { profilePageShots(shotsDir + "/", "en", 1920, 1080) }
        function test_zz_screenshots_profile_page_tr_1080() { profilePageShots(shotsDir + "/", "tr", 1920, 1080) }
        function test_zz_screenshots_profile_page_en_720() { profilePageShots(shotsDir + "/", "en", 1280, 720) }
        function test_zz_screenshots_profile_page_tr_720() { profilePageShots(shotsDir + "/", "tr", 1280, 720) }

        // RUY-685: Manage profiles with the kept guest-role profile selected, English and Turkish.
        function test_zz_screenshots_guest_role() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            Notifications.pending = []
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            startShell()
            signIn("p1", "1234")
            openProfilesPane()
            openProfilePage("p3")
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/25-profile-guest-role-en.png")
            DeviceSettings.language = "tr"
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/25-profile-guest-role-tr.png")
            DeviceSettings.language = "en"
        }
    }
}
