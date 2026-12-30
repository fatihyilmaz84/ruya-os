import QtQuick
import QtTest
import RuyaShell
import "SettingsNav.js" as SettingsNav
import "Discs.js" as Discs

// Edit profile and its sheet "Avatar and colour" (04 §5.19, 02 §1.13, RUY-2360): the ways in, every step with the
// controller's keys, saving at once, what a refusal leaves, and what closes it. The mock answers as D-Bus does: the
// answer first, the list after it. Add profile's use of the sheet is in tst_profile_add.qml.
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }
    // The sheet alone, with avatars of the test's own.
    Component {
        id: sheetComponent
        LookSheet { anchors.fill: parent; u: host.height / 1080; personName: "Ada"; colorId: "red" }
    }

    SignalSpy { id: updateSpy; target: Profiles; signalName: "updateFinished" }
    SignalSpy { id: backSpy; signalName: "backRequested" }
    SignalSpy { id: personSpy; signalName: "backRequested" }
    SignalSpy { id: avatarSpy; signalName: "avatarChosen" }

    TestCase {
        id: tc
        name: "EditProfile"
        when: windowShown

        property Shell shell: null

        function find(name) { return findChild(tc.shell, name) }
        function page() { return find("page_editProfile") }
        function look() { return find("editProfileLook") }
        function entry() { return find("editProfileEntry") }
        function person(id) { return Profiles.profiles.find(p => p.id === id) }
        function refusal(row) { return find("editProfileRefused_" + row) }
        function refusedRows() { return ["look", "name", "player_name"].filter(r => refusal(r).visible) }
        function focusName() { return Window.activeFocusItem ? Window.activeFocusItem.objectName : "none" }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            Profiles.lock()
            Profiles.resetMockForTests("seeded")
            tryVerify(() => Profiles.profiles.length === 3 && Profiles.profiles[1].name === "Ada")
            tryCompare(Profiles, "activeProfile", "")
            updateSpy.clear()
            backSpy.target = null
            personSpy.target = null
        }

        function cleanup() {
            announcements.stop()
            Profiles.mockHoldTries(false)
            Display.setUiScale(0)
            DeviceSettings.language = "en"
            DeviceSettings.theme = "dreamglass"
            DeviceSettings.overscan = 0.05
            host.width = 1280
            host.height = 720
        }

        function signIn(id, pin) {
            tc.shell = createTemporaryObject(shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => find("profileList").activeFocus, 2000, "the picker has the focus")
            Profiles.switchTo(id, pin)
            tryCompare(Profiles, "activeProfile", id)
            tryVerify(() => find("homePlay").activeFocus, 2000)
        }
        function goTo(name, key) {
            for (let i = 0; i < 10 && !find(name).activeFocus; ++i)
                keyClick(key ?? Qt.Key_Down)
            verify(find(name).activeFocus, "on " + name + ", not " + focusName())
        }
        function onEdit() {
            tryCompare(tc.shell, "currentPage", "editProfile")
            tryVerify(() => find("rowEditLook") !== null && find("rowEditLook").activeFocus, 2000, "it opens on Avatar and colour, not " + focusName())
        }
        // My profile -> Edit profile, as Player One (p1, an admin) or Ada (p2).
        function openOwn(id) {
            signIn(id ?? "p1", (id ?? "p1") === "p1" ? "1234" : "")
            SettingsNav.openPane(tc, "myprofile")
            goTo("rowEditMe")
            keyClick(Qt.Key_Return)
            onEdit()
        }
        // Manage profiles -> a person -> Edit profile, as Player One.
        function openOther(id) {
            signIn("p1", "1234")
            SettingsNav.openPane(tc, "profiles")
            goTo("profileRow_" + (id ?? "p2"))
            keyClick(Qt.Key_Return)
            tryVerify(() => find("rowManagedEdit") !== null && find("rowManagedEdit").activeFocus, 2000)
            keyClick(Qt.Key_Return)
            onEdit()
        }
        function openLook() {
            goTo("rowEditLook", Qt.Key_Up)
            keyClick(Qt.Key_Return)
            verify(look().shown)
        }
        // Clears the field and types; Return is Done after a letter from a keyboard.
        function retype(row, text) {
            goTo(row)
            keyClick(Qt.Key_Return)
            tryVerify(() => entry() !== null && entry().shown && entry().activeFocus, 2000, "the keyboard opens")
            for (let i = 0; i < 40 && entry().text.length > 0; ++i)
                keyClick(Qt.Key_Backspace)
            compare(entry().text, "")
            for (const ch of text)
                keyClick(ch)
            keyClick(Qt.Key_Enter)
            verify(!entry().shown)
            verify(find(row).activeFocus, "the focus is back on " + row + ", not " + focusName())
        }

        // ---- the page ----

        function test_the_page_of_my_own_profile() {
            openOwn()
            compare(page().title, "Edit profile")
            compare(find("editProfileRows").focusableRows().map(r => r.objectName), ["rowEditLook", "rowEditName", "rowEditPlayerName"])
            compare(["rowEditLook", "rowEditName", "rowEditPlayerName"].map(n => find(n).kind), ["page", "page", "page"])
            compare(["rowEditLook", "rowEditName", "rowEditPlayerName"].map(n => find(n).value), ["Your letter", "Player One", "Not set"])
            compare(find("editProfileLine").text, "The name stays on this console. Games see the player name.")
            compare(find("editProfileCardName").text, "Player One")
            compare(find("editProfileCardPlayer").text, "Player 1")
            keyClick(Qt.Key_Up)
            verify(find("rowEditLook").activeFocus, "clamped at the top")
            keyClick(Qt.Key_Down)
            verify(find("rowEditName").activeFocus)
            keyClick(Qt.Key_Down)
            verify(find("rowEditPlayerName").activeFocus)
            keyClick(Qt.Key_Down)
            verify(find("rowEditPlayerName").activeFocus, "clamped at the end")
            compare(updateSpy.count, 0)
        }

        // Back and Left leave one page: to the row Edit profile, with Settings still open.
        function test_back_returns_to_the_row_data() {
            const rows = []
            for (const way of [["Back", Qt.Key_Escape], ["Left", Qt.Key_Left]])
                for (const other of [false, true])
                    rows.push({ tag: way[0] + (other ? ", somebody else" : ", my own"), key: way[1], other: other })
            return rows
        }
        function test_back_returns_to_the_row(data) {
            data.other ? openOther() : openOwn()
            keyClick(data.key)
            const row = data.other ? "rowManagedEdit" : "rowEditMe"
            tryCompare(tc.shell, "currentPage", data.other ? "managedProfile" : "settings")
            tryVerify(() => find(row).activeFocus, 2000, "back on " + row + ", not " + focusName())
            wait(Theme.pageMs + 50)
            compare(tc.shell.currentPage, data.other ? "managedProfile" : "settings", "one page only")
        }

        function test_an_admin_edits_somebody_else_without_a_pin_data() {
            return [{ tag: "a standard profile", id: "p2", name: "Ada" }, { tag: "a kept guest-role profile", id: "p3", name: "Sam" }]
        }
        function test_an_admin_edits_somebody_else_without_a_pin(data) {
            openOther(data.id)
            compare(page().title, "Edit " + data.name)
            goTo("rowEditName")
            keyClick(Qt.Key_Return)
            tryVerify(() => entry().activeFocus, 2000)
            compare(entry().title, "Name")
            compare(entry().text, data.name, "it opens with the present name")
            keyClick(Qt.Key_X)
            keyClick(Qt.Key_Enter)
            tryVerify(() => person(data.id).name === data.name + "x", 2000, "and what is typed comes after it")
            retype("rowEditName", "Zoe")
            tryVerify(() => person(data.id).name === "Zoe", 2000)
            tryCompare(page(), "title", "Edit Zoe")
            compare(find("editProfileCardName").text, "Zoe")
            compare(tc.shell.currentPage, "editProfile", "no PIN pad, no toast, the page stays")
            compare(Notifications.model.count + Notifications.pending.length, 0)
            compare(person("p1").name, "Player One")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "managedProfile")
            tryVerify(() => find("rowManagedEdit").activeFocus, 2000)
            compare(find("page_managedProfile").title, "Zoe", "the person's page has the new name")
            compare(findChild(find("rowDelete"), "label").text, "Delete Zoe")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "settings")
            tryVerify(() => find("profileRow_" + data.id).activeFocus, 2000)
            compare(find("profileRow_" + data.id).label, "Zoe", "and so has the row in Manage profiles")
        }

        // Who may not edit: the page goes again at once, and only that page.
        function test_a_guest_role_and_a_stranger_are_sent_back_data() {
            return [{ tag: "a guest-role profile", id: "p3" }, { tag: "somebody else", id: "p1" }, { tag: "nobody", id: "p9" }]
        }
        function test_a_guest_role_and_a_stranger_are_sent_back(data) {
            signIn("p3", "")
            SettingsNav.openPane(tc, "myprofile")
            compare(find("rowEditMe").visible, false)
            tc.shell.openPage("editProfile", { id: data.id })
            tryCompare(tc.shell, "currentPage", "settings", 2000)
            wait(Theme.pageMs + 50)
            compare(tc.shell.currentPage, "settings")
        }

        // ---- names ----

        function test_the_name_is_saved_at_once() {
            openOwn("p2")
            retype("rowEditName", "Adam")
            tryCompare(find("rowEditName"), "value", "Adam")
            compare(person("p2").playerName, "", "the player name is never filled from the name")
            compare(find("rowEditPlayerName").value, "Not set")
            compare(find("editProfileCardPlayer").text, "Player 1")
            compare(updateSpy.count, 1)
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("rowEditMe").activeFocus, 2000)
            compare(find("rowWho").label, "Adam")
        }

        function test_the_player_name_can_be_set_and_emptied() {
            openOwn()
            goTo("rowEditPlayerName")
            keyClick(Qt.Key_Return)
            compare(entry().title, "Player name")
            compare(entry().text, "", "empty, not the console name")
            compare(entry().maxLength, 16)
            tryVerify(() => findChild(entry(), "entryNote").visible, 2000)
            compare(findChild(entry(), "entryNote").text, "Games see this name. Leave it empty to stay “Player 1”.")
            for (const ch of "Nova")
                keyClick(ch)
            keyClick(Qt.Key_Enter)
            tryCompare(find("rowEditPlayerName"), "value", "Nova")
            compare(find("editProfileCardPlayer").text, "Nova")
            compare(find("rowEditName").value, "Player One")
            retype("rowEditPlayerName", "")
            tryCompare(find("rowEditPlayerName"), "value", "Not set")
            compare(find("editProfileCardPlayer").text, "Player 1")
            goTo("rowEditName", Qt.Key_Up)
            keyClick(Qt.Key_Return)
            compare(entry().title, "Name")
            compare(findChild(entry(), "entryNote").visible, false, "only the player name has the sentence")
        }

        // The same name again is no change: nothing is asked of the service.
        function test_the_same_name_is_no_change() {
            openOwn()
            retype("rowEditName", "Player One")
            wait(20)
            compare(updateSpy.count, 0)
        }

        // ---- refused ----

        function test_a_refusal_leaves_the_old_value_data() {
            return [{ tag: "the name is taken", row: "name", item: "rowEditName", text: "ada", status: "",
                      line: "Someone here is already called ada.", value: "Player One" },
                    { tag: "the name is not saved", row: "name", item: "rowEditName", text: "Zoe", status: "failed",
                      line: "Could not save the change. Try again.", value: "Player One" },
                    { tag: "the player name is not saved", row: "player_name", item: "rowEditPlayerName", text: "Nova", status: "failed",
                      line: "Could not save the change. Try again.", value: "Not set" },
                    { tag: "a name of blanks", row: "name", item: "rowEditName", text: "  ", status: "",
                      line: "Could not save the change. Try again.", value: "Player One" }]
        }
        function test_a_refusal_leaves_the_old_value(data) {
            openOwn()
            if (data.status !== "")
                Profiles.mockFailGuests("updateProfile", data.status, 1)
            retype(data.item, data.text)
            tryVerify(() => refusal(data.row).visible, 2000, "the sentence stands under its row")
            compare(refusal(data.row).text, data.line)
            verify(Qt.colorEqual(refusal(data.row).color, Theme.errorText))
            compare(refusedRows(), [data.row])
            tryVerify(() => refusal(data.row).y >= find(data.item).y + find(data.item).height, 1000, "under it")
            compare(find(data.item).value, data.value)
            verify(find(data.item).activeFocus)
            compare(tc.shell.currentPage, "editProfile")
            goTo("rowEditLook", Qt.Key_Up)
            verify(refusal(data.row).visible, "moving the focus is no change")
            retype(data.item, "Kim")
            compare(refusal(data.row).visible, false, "gone with the next change")
            tryCompare(find(data.item), "value", "Kim")
        }

        // The sentence is read at every size: never dimmed as the scroll cue, and whole.
        function test_a_refusal_is_readable_at_every_size_data() { return sizes() }
        function test_a_refusal_is_readable_at_every_size(data) {
            resize(data.h, data.size, data.edge)
            openOwn()
            for (const row of [["rowEditName", "name"], ["rowEditPlayerName", "player_name"]]) {
                Profiles.mockFailGuests("updateProfile", "failed", 1)
                retype(row[0], "Zoe")
                const line = refusal(row[1])
                tryVerify(() => line.visible, 2000)
                tryVerify(() => isWhole(line, find("editProfileRows").viewport), 1000, row[0] + ": whole")
                tryVerify(() => line.opacity === 1, 1000, row[0] + ": at full strength, not " + line.opacity)
            }
        }

        function test_a_refused_look_leaves_the_old_one_data() {
            return [{ tag: "100 %", size: 100 }, { tag: "150 %, no preview", size: 150 }, { tag: "200 %, no preview", size: 200 }]
        }
        function test_a_refused_look_leaves_the_old_one(data) {
            resize(720, data.size, 0.05)
            openOwn()
            openLook()
            Profiles.mockFailGuests("updateProfile", "failed", 1)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryVerify(() => refusal("look").visible, 2000)
            verify(find("lookAvatar_").chosen && !find("lookAvatar_fox").chosen, "the dot stays")
            verify(find("lookAvatar_fox").activeFocus)
            const word = find(data.size > 125 ? "lookRefusalTitle" : "lookWord")
            verify(word.visible, "said in the sheet")
            compare(word.text, "Could not save the change. Try again.")
            verify(Qt.colorEqual(word.color, Theme.errorText))
            verify(!word.truncated)
            compare(find("lookTitle").visible, data.size <= 125)
            compare(look().Accessible.description, word.text)
            keyClick(Qt.Key_Right)
            compare(find("lookWord").text, "Cat", "gone with the next key")
            compare(find("lookTitle").visible, true)
            compare(look().refusal, "")
            keyClick(Qt.Key_Escape)
            verify(refusal("look").visible)
            compare(refusal("look").text, "Could not save the change. Try again.")
            compare(find("rowEditLook").value, "Your letter")
        }

        // ---- the sheet ----

        function test_the_keys_walk_through_the_sheet() {
            openOwn()
            Profiles.mockSetAvatar("p1", "robot")
            tryCompare(find("rowEditLook"), "value", "Robot")
            openLook()
            compare(look().columns, 7)
            const at = look().avatarAt
            compare(look().avatars[at].id, "robot")
            verify(find("lookAvatar_robot").activeFocus, "on the chosen avatar")
            verify(find("lookAvatar_robot").chosen)
            compare(find("lookWord").text, "Robot")
            for (let i = 0; i < 9; ++i)
                keyClick(Qt.Key_Left)
            compare(look().avatarAt, Math.floor(at / 7) * 7, "clamped at the start of its row")
            for (let i = 0; i < 9; ++i)
                keyClick(Qt.Key_Right)
            compare(look().avatarAt, Math.floor(at / 7) * 7 + 6, "and at its end")
            verify(Window.activeFocusItem === find("lookAvatar_" + look().avatars[look().avatarAt].id))
            for (let i = 0; i < 9; ++i)
                keyClick(Qt.Key_Up)
            compare(look().avatarAt, 6, "clamped at the top")
            for (let i = 0; i < 4; ++i)
                keyClick(Qt.Key_Down)
            compare(look().avatarAt, look().avatars.length - 1, "the short last row: its last disc")
            keyClick(Qt.Key_Down)
            verify(find("lookColor_blue").activeFocus, "the chosen colour, not " + focusName())
            keyClick(Qt.Key_Down)
            verify(find("lookColor_blue").activeFocus)
            for (let i = 0; i < 12; ++i)
                keyClick(Qt.Key_Right)
            verify(find("lookColor_brown").activeFocus, "clamped")
            compare(find("lookWord").text, "Brown")
            for (let i = 0; i < 12; ++i)
                keyClick(Qt.Key_Left)
            verify(find("lookColor_red").activeFocus, "clamped")
            keyClick(Qt.Key_Up)
            compare(look().avatarAt, look().avatars.length - 1, "Up returns to the avatar it came from")
            verify(Window.activeFocusItem === find("lookAvatar_" + look().avatars[look().avatarAt].id))
            for (const key of [Qt.Key_PageUp, Qt.Key_PageDown, Qt.Key_Menu])
                keyClick(key)
            verify(look().shown && look().activeFocus && tc.shell.currentPage === "editProfile", "nothing leaks under it")
            compare(tc.shell.hintList.map(h => h.action + " " + h.text), ["accept Choose", "back Close"])
            keyClick(Qt.Key_Escape)
            verify(!look().shown && find("rowEditLook").activeFocus)
            compare(updateSpy.count, 0, "looking saves nothing")
        }

        // What has the focus shows in the preview alone; the grid, the dots and the page keep what the person has.
        function test_looking_changes_the_preview_only() {
            openOwn()
            openLook()
            const preview = find("lookPreviewDisc")
            keyClick(Qt.Key_Right)
            verify(String(preview.picture).endsWith("/fox.png"))
            compare(String(preview.fill), "#3a5bd9")
            verify(find("lookAvatar_").chosen)
            for (let i = 0; i < 6 && !look().onColors; ++i)
                keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Right)
            compare(String(preview.picture), "", "the chosen avatar again: the letter")
            compare(find("lookWord").text, "Violet")
            compare(String(preview.fill), "#8a4ccf")
            compare(String(find("lookAvatar_fox").fill), "#3a5bd9", "the grid has the present colour")
            keyClick(Qt.Key_Escape)
            compare(String(find("editProfileDisc").fill), "#3a5bd9")
            compare(find("rowEditLook").value, "Your letter")
            openLook()
            verify(find("lookAvatar_").activeFocus, "it opens on the chosen avatar again")
            compare(updateSpy.count, 0)
        }

        // A saves at once and the sheet stays; the dot moves when the record has it, never with the answer.
        function test_a_chooses_and_the_dot_follows_the_record() {
            openOwn()
            openLook()
            keyClick(Qt.Key_Right)
            const atAnswer = []
            const heard = () => atAnswer.push([find("lookAvatar_fox").chosen, person("p1").avatar])
            Profiles.updateFinished.connect(heard)
            try {
                Profiles.mockHoldTries(true)
                keyClick(Qt.Key_Return)
                wait(20)
                verify(!find("lookAvatar_fox").chosen, "not before it is saved")
                Profiles.mockHoldTries(false)
                Profiles.mockAnswerTry(page().changes.request)
                tryCompare(updateSpy, "count", 1)
            } finally {
                Profiles.updateFinished.disconnect(heard)
            }
            compare(atAnswer, [[false, ""]], "the answer comes before the list")
            tryVerify(() => find("lookAvatar_fox").chosen, 2000)
            compare(find("lookAvatar_").chosen, false)
            verify(look().shown && find("lookAvatar_fox").activeFocus, "the sheet stays open, the focus stays")
            for (let i = 0; i < 6 && !look().onColors; ++i)
                keyClick(Qt.Key_Down)
            verify(find("lookColor_blue").activeFocus)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("lookColor_violet").chosen, 2000)
            verify(find("lookColor_violet").activeFocus)
            compare(String(find("lookAvatar_cat").fill), "#8a4ccf", "the whole grid takes the colour")
            compare([person("p1").avatar, person("p1").color], ["fox", "violet"])
            keyClick(Qt.Key_Escape)
            verify(find("rowEditLook").activeFocus)
            compare(find("rowEditLook").value, "Fox")
            verify(String(find("editProfileDisc").picture).endsWith("/fox.png"))
            // The chosen one again is no change.
            openLook()
            keyClick(Qt.Key_Return)
            wait(20)
            compare(updateSpy.count, 2)
        }

        // Quick presses: one save on its way, and of the rest only the last wish.
        function test_quick_presses_save_the_last_wish_only() {
            openOwn()
            openLook()
            const seen = []
            const heard = () => { if (seen[seen.length - 1] !== person("p1").avatar) seen.push(person("p1").avatar) }
            Profiles.mockHoldTries(true)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)                         // the fox
            const first = page().changes.request
            for (let i = 0; i < 3; ++i) {                   // the cat, the dog, the rabbit
                keyClick(Qt.Key_Right)
                keyClick(Qt.Key_Return)
            }
            compare(page().changes.request, first, "one at a time")
            Profiles.profilesChanged.connect(heard)
            try {
                Profiles.mockHoldTries(false)
                Profiles.mockAnswerTry(first)
                tryVerify(() => person("p1").avatar === "rabbit", 2000)
                wait(20)
            } finally {
                Profiles.profilesChanged.disconnect(heard)
            }
            compare(updateSpy.count, 2)
            compare(seen.filter(a => a !== "fox"), ["rabbit"], "neither the cat nor the dog was ever saved")
        }

        // Back to the first one while the other is on its way: that is a wish too, although the record still has it.
        function test_the_old_avatar_can_be_wished_back_at_once() {
            openOwn()
            openLook()
            Profiles.mockHoldTries(true)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Left)
            keyClick(Qt.Key_Return)                         // the letter, which the record has
            const first = page().changes.request
            Profiles.mockHoldTries(false)
            Profiles.mockAnswerTry(first)
            tryCompare(updateSpy, "count", 2)
            tryVerify(() => person("p1").avatar === "", 2000)
            verify(find("lookAvatar_").chosen)
        }

        // The same between the answer and the list, when the record is one behind.
        function test_the_old_avatar_can_be_wished_back_before_the_list_comes() {
            openOwn()
            const behind = []
            const back = () => {
                if (behind.length > 0)
                    return
                behind.push(person("p1").avatar)
                page().change("look", { avatar: "" })
            }
            Profiles.updateFinished.connect(back)
            try {
                page().change("look", { avatar: "fox" })
                tryCompare(updateSpy, "count", 2)
            } finally {
                Profiles.updateFinished.disconnect(back)
            }
            compare(behind, [""], "the record still had the old one")
            tryVerify(() => person("p1").avatar === "", 2000)
            wait(20)
            compare(find("rowEditLook").value, "Your letter")
        }

        // A colour and an avatar wished for together are both kept; a refused name takes neither with it.
        function test_wishes_of_other_rows_wait_beside_each_other() {
            openOwn()
            Profiles.mockHoldTries(true)
            page().change("name", { name: "Ada" })
            const first = page().changes.request
            page().change("look", { avatar: "cat" })
            page().change("look", { avatar: "fox" })
            page().change("look", { color: "pink" })
            page().change("player_name", { player_name: "Nova" })
            Profiles.mockHoldTries(false)
            Profiles.mockAnswerTry(first)
            tryCompare(updateSpy, "count", 3)
            tryVerify(() => person("p1").playerName === "Nova", 2000)
            compare([person("p1").name, person("p1").avatar, person("p1").color], ["Player One", "fox", "pink"])
            compare(refusedRows(), ["name"], "said although the others were saved after it")
        }

        // Somebody else's change of the same person is answered first: that is not the page's answer.
        function test_only_its_own_answer_counts() {
            openOwn()
            Profiles.mockHoldTries(true)
            page().change("name", { name: "Zoe" })
            const own = page().changes.request
            Profiles.mockHoldTries(false)
            verify(Profiles.updateProfile("p1", { color: "none" }) !== own)
            tryCompare(updateSpy, "count", 1)
            compare(updateSpy.signalArguments[0][1], "invalid")
            compare(refusedRows(), [])
            compare(page().changes.request, own, "it still waits for its own")
            Profiles.mockAnswerTry(own)
            tryCompare(find("rowEditName"), "value", "Zoe")
            compare(page().changes.request, 0)
            compare(refusedRows(), [])
        }

        // The avatar is on its way and the colour waits: a refused avatar is said, although the row's next answer is good. A
        // newer avatar takes the refused one's place, so nothing is said then, also when the colour waits with it.
        function test_a_refusal_is_said_beside_a_wish_for_something_else_data() {
            return [{ tag: "a colour waits", wishes: [{ color: "pink" }], said: true, avatar: "" },
                    { tag: "a newer avatar waits", wishes: [{ avatar: "cat" }], said: false, avatar: "cat" },
                    { tag: "both wait", wishes: [{ avatar: "cat" }, { color: "pink" }], said: false, avatar: "cat" }]
        }
        function test_a_refusal_is_said_beside_a_wish_for_something_else(data) {
            openOwn()
            openLook()
            Profiles.mockHoldTries(true)
            Profiles.mockFailGuests("updateProfile", "failed", 1)
            page().change("look", { avatar: "fox" })
            const first = page().changes.request
            for (const wish of data.wishes)
                page().change("look", wish)
            Profiles.mockHoldTries(false)
            Profiles.mockAnswerTry(first)
            tryCompare(updateSpy, "count", 2)
            compare([updateSpy.signalArguments[0][1], updateSpy.signalArguments[1][1]], ["failed", "ok"])
            wait(20)
            compare(person("p1").avatar, data.avatar)
            compare(refusedRows(), data.said ? ["look"] : [])
            compare(look().refusal, data.said ? "Could not save the change. Try again." : "")
        }

        // A screen reader hears a refusal when it comes, once, and again when the next try is refused.
        function test_a_refusal_is_announced() {
            openOwn()
            announcements.start()
            Profiles.mockFailGuests("updateProfile", "failed", 1)
            retype("rowEditName", "Zoe")
            tryVerify(() => refusal("name").visible, 2000)
            compare(announcements.heard(), ["Could not save the change. Try again."])
            retype("rowEditName", "Ada")
            tryVerify(() => refusal("name").visible, 2000)
            compare(announcements.heard(), ["Could not save the change. Try again.", "Someone here is already called Ada."])
            retype("rowEditName", "Kim")
            tryCompare(find("rowEditName"), "value", "Kim")
            compare(announcements.heard().length, 2, "a saved name says nothing")
        }

        // Two rows refused back to back: each keeps its own sentence, said once, until that row's next change.
        function test_two_refused_rows_each_keep_their_sentence_data() {
            return [{ tag: "the name is saved", row: "name", values: { name: "Kim" }, left: "look" },
                    { tag: "the look is saved", row: "look", values: { avatar: "cat" }, left: "name" }]
        }
        function test_two_refused_rows_each_keep_their_sentence(data) {
            const lines = { name: "Someone here is already called Ada.", look: "Could not save the change. Try again." }
            openOwn()
            announcements.start()
            Profiles.mockHoldTries(true)
            page().change("name", { name: "Ada" })
            const first = page().changes.request
            Profiles.mockFailGuests("updateProfile", "failed", 1)
            page().change("look", { avatar: "fox" })
            Profiles.mockHoldTries(false)
            Profiles.mockAnswerTry(first)
            tryCompare(updateSpy, "count", 2)
            compare(updateSpy.signalArguments.map(a => a[1]), ["name-taken", "failed"])
            compare(refusedRows(), ["look", "name"])
            compare([refusal("name").text, refusal("look").text], [lines.name, lines.look])
            compare(announcements.heard(), [lines.name, lines.look], "each is said once")
            page().change(data.row, data.values)
            compare(refusedRows(), [data.left], "only its own goes")
            tryCompare(updateSpy, "count", 3)
            compare(updateSpy.signalArguments[2][1], "ok")
            wait(20)
            compare(refusedRows(), [data.left])
            compare(refusal(data.left).text, lines[data.left])
            compare(announcements.heard().length, 2, "and nothing is said again")
        }

        // Each is read at every size with the focus on its own row, and from Name both at once: whole, at full strength, the
        // row too. The one exception is 200 % with the 10 % edge: the page has room for one row and its sentence there.
        function test_two_refusals_are_readable_at_every_size_data() { return sizes() }
        function test_two_refusals_are_readable_at_every_size(data) {
            resize(data.h, data.size, data.edge)
            openOwn()
            refuseBoth()
            const view = find("editProfileRows").viewport
            const both = !(data.size === 200 && data.edge === 0.1)
            // The scroll that brings the last sentence in is the last thing that moves: only then are the others looked at.
            tryVerify(() => isWhole(refusal("name"), view), 1000, "the name's sentence is whole")
            verify(isWhole(find("rowEditName"), view), "the row with the focus is whole")
            compare(isWhole(refusal("look"), view), both, "the look's sentence beside it")
            for (const row of both ? ["look", "name"] : ["name"])
                tryVerify(() => refusal(row).opacity === 1, 1000, row + ": at full strength, not " + refusal(row).opacity)
            goTo("rowEditLook", Qt.Key_Up)
            tryVerify(() => isWhole(refusal("look"), view) && isWhole(find("rowEditLook"), view), 1000, "the look's, on its own row")
            tryVerify(() => refusal("look").opacity === 1, 1000)
        }
        // The look first, then the name, as a person does it; the focus ends on Name.
        function refuseBoth() {
            openLook()
            Profiles.mockFailGuests("updateProfile", "failed", 1)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryVerify(() => refusal("look").visible, 2000)
            keyClick(Qt.Key_Escape)
            verify(!look().shown)
            retype("rowEditName", "Ada")
            tryVerify(() => refusal("name").visible, 2000)
            compare(refusedRows(), ["look", "name"])
        }

        // The disc and the player name stand centred on the card and the name is whole, whatever it changes to in place.
        function test_the_player_name_on_the_card_is_whole_and_centred() {
            openOwn()
            const text = find("editProfileCardPlayer")
            const row = text.parent
            const room = text.width
            for (const name of ["", "Al", "Nova", "WWWWWWWWWWWWWWWW", "Al", ""]) {
                page().change("player_name", { player_name: name })
                tryCompare(text, "text", name || "Player 1")
                compare(text.width, room, "the room is the card's, not the text's")
                const disc = row.children[0]
                const right = row.width - text.x - text.contentWidth
                verify(Math.abs(disc.x - right) <= 1.5, text.text + ": " + disc.x + " left, " + right + " right")
                verify(disc.x >= 0 && (name.length > 10 || !text.truncated), text.text)
            }
        }

        // Back right after the last press loses nothing.
        function test_leaving_sends_what_waits() {
            openOwn()
            openLook()
            Profiles.mockHoldTries(true)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            const first = page().changes.request
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Escape)
            compare(tc.shell.currentPage, "settings")
            tryVerify(() => page() === null, 3000, "the page is gone before the first answer comes")
            Profiles.mockHoldTries(false)
            Profiles.mockAnswerTry(first)
            Profiles.mockAnswerTry(first + 1)
            tryVerify(() => person("p1").avatar === "cat", 2000)
            compare(updateSpy.count, 2)
        }

        // One press, one choice.
        function test_a_held_key_acts_once() {
            openOwn()
            openLook()
            const win = tc.shell.Window.window
            keyClick(Qt.Key_Right)
            keySender.hold(win, Qt.Key_Return, 5)
            tryVerify(() => person("p1").avatar === "fox", 2000)
            wait(20)
            compare(updateSpy.count, 1)
            keySender.hold(win, Qt.Key_Escape, 5)
            verify(!look().shown)
            compare(tc.shell.currentPage, "editProfile", "a held Back closes the sheet alone")
        }

        // ---- what closes it ----

        function test_it_closes_with_what_is_open_over_it_data() {
            const rows = []
            const ways = [{ name: "a lock", go: () => Profiles.lock(), left: "" },
                          { name: "a switch", go: () => Profiles.switchTo("p2", ""), left: "settings" },
                          { name: "a lost role", go: other => Profiles.mockSetRole("p1", other ? "standard" : "guest"), left: "settings" },
                          { name: "deleted", go: () => Profiles.deleteProfile("p1", "1234", "p2"), left: "settings", otherOnly: true }]
            for (const way of ways)
                for (const over of ["nothing", "the sheet", "the keyboard"])
                    for (const other of [true, false])
                        if (other || !way.otherOnly)
                            rows.push(Object.assign({ tag: way.name + ", " + over + (other ? ", somebody else" : ", my own"), over: over, other: other }, way))
            return rows
        }
        function test_it_closes_with_what_is_open_over_it(data) {
            data.other ? openOther() : openOwn()
            backSpy.target = page()
            backSpy.clear()
            if (data.other) {
                personSpy.target = find("page_managedProfile")
                personSpy.clear()
            }
            Profiles.mockHoldTries(true)
            page().change("look", { avatar: "fox" })
            page().change("look", { avatar: "cat" })            // it waits, and is dropped
            Profiles.mockHoldTries(false)
            if (data.over === "the sheet") {
                keyClick(Qt.Key_Return)
                verify(look().shown)
            } else if (data.over === "the keyboard") {
                goTo("rowEditName")
                keyClick(Qt.Key_Return)
                verify(entry().shown)
            }
            const sheet = look()
            const keyboard = entry()
            data.go(data.other)
            if (data.left === "") {
                tryVerify(() => find("page_editProfile") === null && find("page_settings") === null, 3000, "a lock closes them all")
                tryVerify(() => find("profileList").activeFocus, 2000, "the picker has the focus, not " + focusName())
                return
            }
            tryCompare(tc.shell, "currentPage", "settings")
            compare(backSpy.count, 1, "it asked once")
            if (data.other)
                compare(personSpy.count, 1, "and the person's page once")
            verify(!(sheet?.shown ?? false) && !(keyboard?.shown ?? false), "nothing is left over it")
            wait(Theme.pageMs + 50)
            compare(tc.shell.currentPage, "settings", "Settings stays")
            const settings = find("page_settings")
            tryVerify(() => settings.activeFocus, 2000, "with the focus, not " + focusName())
            const landed = Window.activeFocusItem
            verify(landed.visible && landed.enabled, "on something that shows: " + focusName())
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Up)
            verify(settings.activeFocus && Window.activeFocusItem.visible, "and the keys work from there")
            compare(updateSpy.count, 0)
            compare(tc.shell.focusRepairs, 0)
        }

        // Another admin signs in: the page of what the first one began closes, the person's page may stay.
        function test_another_admin_closes_it() {
            openOther("p2")
            Profiles.mockSetRole("p3", "admin")
            tryVerify(() => person("p3").role === "admin")
            compare(tc.shell.currentPage, "editProfile")
            Profiles.switchTo("p3", "")
            tryCompare(tc.shell, "currentPage", "managedProfile")
            wait(Theme.pageMs + 50)
            compare(tc.shell.currentPage, "managedProfile")
            tryVerify(() => find("rowManagedEdit").activeFocus, 2000)
        }

        // The list told again, with another person changed, closes and moves nothing.
        function test_a_new_list_keeps_the_page_and_the_focus() {
            openOwn()
            openLook()
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Right)
            const disc = find("lookAvatar_cat")
            Profiles.mockSetName("p2", "Zoe")
            tryVerify(() => person("p2").name === "Zoe")
            verify(look().shown && disc.activeFocus && disc === find("lookAvatar_cat"))
        }

        // ---- the words ----

        function test_the_colours_have_spoken_names_data() {
            return [{ tag: "en", names: ["Red", "Orange", "Gold", "Green", "Teal", "Sky blue", "Blue", "Violet", "Pink", "Brown"] },
                    { tag: "tr", names: ["Kırmızı", "Turuncu", "Altın", "Yeşil", "Turkuaz", "Gök mavisi", "Mavi", "Mor", "Pembe", "Kahverengi"] }]
        }
        function test_the_colours_have_spoken_names(data) {
            DeviceSettings.language = data.tag
            compare(Profiles.colors.map(c => c.name), data.names)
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
        function resize(h, size, edge) {
            host.width = h * 16 / 9
            host.height = h
            Display.setUiScale(size)
            DeviceSettings.overscan = edge
        }
        // The page has come in, and the card's Column is laid out. Until its first polish the card has the height of u = 1 with
        // the place and width of the real one: 148 px too tall at 720p. No frame shows that, but a test can measure it.
        function stands() {
            const slot = tc.shell.slots[tc.shell.slots.length - 1]
            const column = find("editProfileCardName").parent
            tryVerify(() => slot.settled && !isPolishScheduled(column), 2000, "the page stands")
        }
        function isWhole(item, view) {
            const at = item.mapToItem(view, 0, 0)
            return at.y >= -1 && at.y + item.height <= view.height + 1
        }

        function test_the_page_at_every_size_data() { return sizes() }
        function test_the_page_at_every_size(data) {
            resize(data.h, data.size, data.edge)
            openOwn()
            const u = tc.shell.u
            const card = find("editProfileCard")
            const rows = find("editProfileRows")
            const wide = data.h * 16 / 9 * (1 - 2 * data.edge) >= 1500 * u
            compare(wide, data.size === 100)
            tryCompare(card, "visible", wide)
            stands()
            const title = findChild(page(), "pageTitle")
            if (wide) {
                fuzzyCompare(card.width, 480 * u, 0.5)
                fuzzyCompare(rows.x, 544 * u, 0.5)
                compare(find("editProfileTitleDisc"), null)
                const top = card.mapToItem(tc.shell, 0, 0).y
                const end = Theme.bandBottom(tc.shell.height, u)
                verify(top + card.height <= end + 1, "the card ends over the hints: " + top + " + " + card.height + ", hints at " + end)
            } else {
                compare(rows.x, 0)
                const disc = find("editProfileTitleDisc")
                verify(disc !== null)
                const at = disc.mapToItem(tc.shell, 0, 0)
                fuzzyCompare(at.x, data.h * 16 / 9 * data.edge, 1)
                fuzzyCompare(disc.width, 64 * u, 0.5)
                fuzzyCompare(title.mapToItem(tc.shell, 0, 0).x, at.x + (64 + Theme.spaceM) * u, 1)
                fuzzyCompare(at.y + disc.height / 2, title.mapToItem(tc.shell, 0, title.height / 2).y, 1)
            }
            for (const name of ["rowEditLook", "rowEditName", "rowEditPlayerName"]) {
                verify(find(name).activeFocus)
                tryVerify(() => isWhole(find(name), rows.viewport), 1000, name + " is whole")
                const value = findChild(find(name), "value")
                verify(!value.truncated, name + ": " + value.text)
                keyClick(Qt.Key_Down)
            }
            tryVerify(() => isWhole(find("editProfileLine"), rows.viewport), 1000, "the line comes with the Player name row")
        }

        // The focused disc stands whole inside the sheet's view, at full strength.
        function wholeInSheet(where) {
            const view = find("lookView")
            const item = Window.activeFocusItem
            const y = item.mapToItem(view, item.width / 2, item.height / 2).y
            verify(y - item.height / 2 >= view.margin - 1 && y + item.height / 2 <= view.height - view.margin + 1,
                   where + ": " + item.objectName + " at " + y)
            compare(item.opacity, 1, where + ": " + item.objectName)
        }

        function test_the_sheet_at_every_size_data() { return sizes() }
        function test_the_sheet_at_every_size(data) {
            resize(data.h, data.size, data.edge)
            openOwn()
            openLook()
            const u = tc.shell.u
            const card = find("lookCard")
            const top = Theme.bandTop(tc.shell.height)
            const bottom = Theme.bandBottom(tc.shell.height, u)
            verify(card.y >= top - 1 && card.y + card.height <= bottom + 1,
                   card.y + " to " + (card.y + card.height) + " in " + top + " to " + bottom)
            fuzzyCompare(card.y + card.height / 2, (top + bottom) / 2, 1)
            verify(card.width <= Math.min(1296 * u, tc.shell.width - 96 * u) + 1)
            compare(look().previewShown, data.size <= 125)
            compare(find("lookSmallPreview").visible, data.size > 125)
            if (data.size === 100 && data.edge === 0.05)
                verify(!look().scrolls, "all 34 fit at 100 %")
            const view = find("lookView")
            const content = view.mapToItem(card, view.width, 0)
            verify(content.x <= card.width - (Theme.spaceXl - Theme.spaceM / 2) * u + 1, "inside the padding")
            const last = find("lookColor_brown")
            verify(last.x + last.width <= look().gridWidth * u + 1, "ten colours fit in the row")
            wholeInSheet("opening")
            for (let i = 0; i < 12 && !look().onColors; ++i) {
                keyClick(Qt.Key_Down)
                wholeInSheet("down " + i)
            }
            verify(look().onColors)
            fuzzyCompare(look().scrollY % look().rowStep, 0, 0.01)
            compare(find("lookColorLabel").opacity, 1, "with their label")
            for (let i = 0; i < 12 && look().avatarAt > look().columns - 1; ++i) {
                keyClick(Qt.Key_Up)
                wholeInSheet("up " + i)
            }
        }

        // The image's set may grow, or be missing: whole rows, and the letter alone.
        function test_any_number_of_avatars_data() {
            return [{ tag: "none", more: 0 }, { tag: "35", more: 34 }, { tag: "36", more: 35 }, { tag: "80", more: 79 }]
        }
        function test_any_number_of_avatars(data) {
            const fox = ProfileLooks.avatar("fox").picture
            const list = [ProfileLooks.avatars[0]]
            for (let i = 0; i < data.more; ++i)
                list.push({ id: "a" + i, name: "Avatar " + i, picture: fox })
            host.width = 1920
            host.height = 1080
            const alone = createTemporaryObject(sheetComponent, host, { avatars: list })
            alone.open()
            compare(alone.rowCount, Math.ceil(list.length / 7))
            compare(alone.scrolls, data.more > 34)
            verify(findChild(alone, "lookAvatar_").activeFocus)
            compare(findChild(alone, "lookWord").text, "Your letter")
            avatarSpy.target = alone
            avatarSpy.clear()
            keyClick(Qt.Key_Return)
            compare(avatarSpy.signalArguments[0][0], "")
            let steps = 0
            for (; steps < 20 && !alone.onColors; ++steps) {
                keyClick(Qt.Key_Down)
                fuzzyCompare(alone.scrollY % alone.rowStep, 0, 0.01)
            }
            compare(steps, alone.rowCount)
            verify(findChild(alone, "lookColor_red").activeFocus)
            fuzzyCompare(Theme.bandTop(1080) + (Theme.bandBottom(1080, 1) - Theme.bandTop(1080)) / 2,
                         findChild(alone, "lookCard").y + findChild(alone, "lookCard").height / 2, 1)
            alone.close()
        }

        // ---- screenshots (the boards of docs/design/profile-look) ----

        function shoot(name) {
            wait(600)
            Discs.settle(tc, tc.shell, "edit-profile-" + name)
            grabImage(tc.shell).save(shotsDir + "/41-edit-profile-" + name + ".png")
        }
        function test_zz_screenshots_data() {
            const rows = []
            for (const lang of ["en", "tr"])
                for (const size of [[1080, 100], [720, 100], [1080, 150], [1080, 200]])
                    rows.push({ lang: lang, h: size[0], size: size[1], theme: "dreamglass", edge: 0.05 })
            for (const lang of ["en", "tr"])                // the least room there is
                for (const edge of [0.05, 0.1])
                    rows.push({ lang: lang, h: 720, size: 200, theme: "dreamglass", edge: edge })
            rows.push({ lang: "en", h: 1080, size: 100, theme: "daylight", edge: 0.05 })
            for (const row of rows)
                row.tag = row.lang + "-" + row.h + "p-" + row.size + (row.edge === 0.1 ? "-edge10" : "") + (row.theme === "daylight" ? "-daylight" : "")
            return rows
        }
        function test_zz_screenshots(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            resize(data.h, data.size, data.edge)
            DeviceSettings.language = data.lang
            DeviceSettings.theme = data.theme
            Profiles.mockSetAvatar("p1", "rocket")
            Profiles.mockSetAvatar("p2", "cat")
            tryVerify(() => person("p1").avatar === "rocket" && person("p2").avatar === "cat")
            openOwn()
            retype("rowEditPlayerName", "Nova")
            tryCompare(find("rowEditPlayerName"), "value", "Nova")
            goTo("rowEditLook", Qt.Key_Up)
            shoot("Edit-" + data.tag)
            goTo("rowEditPlayerName")
            shoot("Edit-end-" + data.tag)
            keyClick(Qt.Key_Return)
            shoot("Player-name-" + data.tag)
            keyClick(Qt.Key_Enter)
            goTo("rowEditName", Qt.Key_Up)
            retype("rowEditName", "Ada")
            tryVerify(() => refusal("name").visible, 2000)
            shoot("Name-taken-" + data.tag)
            openLook()
            keyClick(Qt.Key_Right)
            shoot("Look-" + data.tag)
            keyClick(Qt.Key_Left)
            keyClick(Qt.Key_Left)
            Profiles.mockFailGuests("updateProfile", "failed", 1)
            keyClick(Qt.Key_Return)
            tryVerify(() => look().refusal !== "", 2000)
            shoot("Look-refused-" + data.tag)
            verify(look().refusal !== "", "the sentence is on the picture: a key from the desktop would have cleared it")
            for (let i = 0; i < 12 && !look().onColors; ++i)
                keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Right)
            shoot("Look-colour-" + data.tag)
            keyClick(Qt.Key_Escape)
            goTo("rowEditName")             // the name and the look are both refused by now
            shoot("Two-refused-" + data.tag)
            compare(refusedRows(), ["look", "name"], "both sentences are on the picture")
            tc.shell.openPage("editProfile", { id: "p2" })
            shoot("Edit-other-" + data.tag)
        }
    }
}
