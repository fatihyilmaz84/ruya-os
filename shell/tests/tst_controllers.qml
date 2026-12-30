import QtQuick
import QtTest
import RuyaShell
import "LiveRows.js" as LiveRows
import "PadPrompt.js" as PadPrompt
import "SettingsNav.js" as SettingsNav

// Settings -> Controllers, the controller page and the Button test (RUY-39 / T-368) against the
// Input mock's three pads (a DualSense over Bluetooth, an Xbox pad over USB, a Pro Controller over
// Bluetooth whose motion node does not open). Signs in as "Ada" (p2, no PIN). Each test resets the
// mock's pads.
Item {
    id: host
    width: 1920
    height: 1080

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    TestCase {
        id: tc
        name: "Controllers"
        when: windowShown

        property Shell shell: null

        readonly property string ds: "bluetooth-054c-0ce6-3f2a9c41d0b7"
        readonly property string xbox: "usb-045e-0b12-8e01c2d4a9f3"
        readonly property string pro: "bluetooth-057e-2009-b7c0e1f2a3d4"

        function find(name) { return findChild(tc.shell, name) }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            host.width = 1920
            host.height = 1080
            DeviceSettings.language = "en"
            Input.mockResetDevices()
            Input.mockResetProfiles()
            Input.mockActiveInput("", "")
            tryVerify(() => Input.devicesState === "ok" && Input.devices.length === 3)
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            tryVerify(() => find("profileList").activeFocus, 2000, "picker has focus on start")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(Profiles, "activeProfile", "p2")
            tryVerify(() => find("homePlay").activeFocus, 2000, "Play takes focus after sign-in")
            clearToasts()
        }

        function cleanup() {
            Input.mockNameOwned(true)
            Bluetooth.mockReset()
            clearToasts()
            DeviceSettings.language = "en"
            DeviceSettings.theme = "dreamglass"
        }

        function clearToasts() {
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }

        function toastTexts() {
            const out = []
            for (let i = 0; i < Notifications.model.count; ++i)
                out.push(Notifications.model.get(i).text + " / " + Notifications.model.get(i).detail)
            return out
        }

        // Settings on Controllers, the focus in the pane.
        function openPane() { return SettingsNav.openPane(tc, "controllers") }

        // A fourth pad with no player connects at Home, and its "Who's playing?" is answered with Not now.
        function addPad(device) {
            Input.mockAddDevice(device)
            tryVerify(() => Input.devices.some(d => d.id === device.id), 2000, device.id + " is listed")
            PadPrompt.notNow(tc)
            tryVerify(() => find("homePlay").activeFocus, 2000, "the focus is back on Play")
        }

        function padRow(id) { return find("pad_" + id) }

        function hintVerbs() {
            return find("page_settings").hints.map(h => (h.action ?? h.actions.join("_")) + " " + h.text).join("|")
        }

        // The pane's focusable rows, top to bottom, by objectName.
        function rowNames() {
            return find("paneControllers").focusableRows().map(r => r.objectName)
        }

        function openController(id) {
            const pane = openPane()
            for (let i = 0; i < 6 && !padRow(id).activeFocus; ++i)
                keyClick(Qt.Key_Down)
            verify(padRow(id).activeFocus, "on the pad row")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "controller")
            tryVerify(() => find("rowButtonTest") !== null && find("rowButtonTest").activeFocus, 2000,
                      "the Button test row has the focus")
            return pane
        }

        function openTest(id) {
            openController(id)
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "buttonTest")
            tryVerify(() => find("buttonTestKeys").activeFocus, 2000, "the test takes every key")
            tryVerify(() => Input.mockTestRunning(id), 2000, "the stream starts when the page opens")
        }

        // ---- the pane ------------------------------------------------------------------------------------------

        // The capability rows of the controller page, top to bottom.
        function capRows() {
            return findChild(find("page_controller"), "controllerBody").focusableRows().filter(r => r.objectName.startsWith("cap_"))
        }

        // RUY-513: the kinds of the pane's rows and of the controller page's.
        function test_row_kinds() {
            openPane()
            compare(padRow(ds).kind, "page")
            compare(find("rowControlsInGames").kind, "page")
            compare(find("rowPadsPair").kind, "action")
            compare(find("rowPadsRetry").kind, "action")
            compare(find("rowControlsInGamesLast").kind, "page")
            compare(hintVerbs(), "accept Open|back Back", "a pad row opens its page")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "controller")
            tryVerify(() => find("rowButtonTest") !== null && find("rowButtonTest").activeFocus, 2000)
            compare(find("rowButtonTest").kind, "page")
            compare(findChild(find("page_controller"), "rowControlsInGames").kind, "page")
            const heading = find("capsHeading")
            verify(heading !== null && heading.visible, "the heading is there")
            compare(heading.text, "What it can do")
            verify(heading.focusable === undefined, "a group label is never focusable")
            verify(heading.Accessible.role === Accessible.Heading)
            for (const name of ["cap_buttons", "cap_gyro"])
                compare(find(name).kind, "info", name)
            // The last fact of the run has no hairline (04 section 5), also after the rows came late and in Turkish.
            tryVerify(() => capRows().length > 1)
            tryCompare(capRows()[capRows().length - 1], "ruleBelow", false)
            verify(capRows().slice(0, -1).every(r => r.ruleBelow), "the others have one")
            DeviceSettings.language = "tr"
            wait(100)
            tryCompare(capRows()[capRows().length - 1], "ruleBelow", false)
            DeviceSettings.language = "en"
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            verify(findChild(find("page_controller"), "rowConfirmButton").activeFocus,
                   "Confirm in menus follows Controls in games (RUY-603)")
            keyClick(Qt.Key_Down)
            verify(findChild(find("page_controller"), "rowGamesLayout").activeFocus, "Button layout in games follows it (RUY-500)")
            keyClick(Qt.Key_Down)
            verify(find("cap_buttons").activeFocus, "Down from Button layout in games skips the heading")
            compare(find("page_controller").hints.map(h => (h.action ?? h.actions.join("_")) + " " + h.text).join("|"), "back Back")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "settings")
        }

        function test_the_list_shows_every_connected_pad() {
            openPane()
            compare(rowNames(), ["pad_" + ds, "pad_" + pro, "pad_" + xbox, "rowControlsInGames", "rowPadsPair"],
                    "sorted by name, then Controls in games (RUY-465) and Pair")
            const pane = find("paneControllers")
            verify(findChild(pane, "rowConfirmButton") === null && findChild(pane, "rowConfirmButtonUnavailable") === null
                   && findChild(pane, "confirmNote") === null, "the Confirm button is on each controller's page (RUY-603)")
            verify(padRow(ds).activeFocus, "focus enters on the first row")
            compare(padRow(ds).label, "DualSense Wireless Controller")
            compare(padRow(ds).detail, "Bluetooth · Battery 62 %, charging")
            compare(padRow(pro).detail, "Bluetooth · Battery 12 %, low")
            compare(padRow(xbox).detail, "USB · Battery not reported")
            compare(padRow(ds).value, "", "no player in the record: no value")
            compare(padRow(ds).iconName, "pad_dualsense", "the record names the model: its own silhouette")
            compare(padRow(ds).Accessible.name,
                    "DualSense Wireless Controller, PlayStation controller, Bluetooth · Battery 62 %, charging")
            compare(hintVerbs(), "accept Open|back Back")
            keyClick(Qt.Key_Down)
            verify(padRow(pro).activeFocus)
            keyClick(Qt.Key_Down)
            verify(padRow(xbox).activeFocus)
            keyClick(Qt.Key_Down)
            verify(find("rowControlsInGames").activeFocus)
            compare(hintVerbs(), "accept Open|back Back", "Controls in games opens a page")
            keyClick(Qt.Key_Down)
            verify(find("rowPadsPair").activeFocus)
            compare(hintVerbs(), "accept Select|back Back")
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("categoryList").activeFocus, 2000, "Back returns to the category list")
            compare(find("page_settings").current.key, "controllers", "on Controllers")
        }

        function test_the_detail_line_is_one_line_under_the_label() {
            openPane()
            const row = padRow(ds)
            const label = findChild(row, "label")
            const detail = findChild(row, "detail")
            verify(detail.visible)
            compare(detail.font.pixelSize, Theme.typeCaption * tc.shell.u)
            verify(detail.y >= label.y + label.height, "under the label")
            // The pair is centred in the row.
            const top = label.y
            const bottom = detail.y + detail.height
            verify(Math.abs((top + bottom) / 2 - row.height / 2) <= 1, "centred: " + top + ".." + bottom + " in " + row.height)
            verify(detail.x + detail.width <= row.width, "inside the row")
        }

        // RUY-491: the record's model names the silhouette (the pane's row and the controller page's glyph);
        // a pad with no model, or one this shell has no glyph for, is drawn as its family's; one with
        // neither is the generic gamepad.
        function test_a_pad_is_drawn_as_its_model_else_its_family() {
            const wiiu = "bluetooth-057e-0330-c1d2e3f4a5b6"
            addPad({ id: wiiu, name: "Nintendo RVL-CNT-01-UC", family: "nintendo", model: "wiiu_pro",
                    connection: "bluetooth", battery: 80 })
            const newer = "usb-1234-0001-aaaaaaaaaaaa"
            addPad({ id: newer, name: "Pad from the future", family: "xbox", model: "no_such_model",
                    connection: "usb" })
            const plain = "usb-1234-0002-aaaaaaaaaaaa"
            addPad({ id: plain, name: "Plain pad", family: "generic", connection: "usb" })
            openPane()
            tryVerify(() => padRow(plain) !== null, 2000)
            compare(padRow(ds).iconName, "pad_dualsense")
            compare(padRow(wiiu).iconName, "pad_wiiu_pro", "its own silhouette, not the Switch Pro of its family")
            compare(padRow(newer).iconName, "pad_xbox_series", "a model this shell does not know: the family's")
            compare(padRow(plain).iconName, "sports_esports", "no model, no family: the generic gamepad")
            for (let i = 0; i < 6 && !padRow(wiiu).activeFocus; ++i)
                keyClick(Qt.Key_Down)
            verify(padRow(wiiu).activeFocus, "on the pad row")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "controller")
            compare(find("controllerGlyph").name, "pad_wiiu_pro", "the controller page draws the same silhouette")
        }

        function test_a_player_shows_when_the_record_has_one() {
            Input.mockAddDevice({ id: "usb-2dc8-6001-aaaaaaaaaaaa", name: "8BitDo Pro 2", family: "generic",
                                  connection: "usb", slot: 2 })
            openPane()
            tryVerify(() => padRow("usb-2dc8-6001-aaaaaaaaaaaa") !== null, 2000)
            compare(padRow("usb-2dc8-6001-aaaaaaaaaaaa").value, "Player 2")
            compare(rowNames()[0], "pad_usb-2dc8-6001-aaaaaaaaaaaa", "a player sorts first")
        }

        function test_a_battery_change_updates_the_row_in_place() {
            openPane()
            keyClick(Qt.Key_Down)
            verify(padRow(pro).activeFocus)
            const before = LiveRows.track(padRow(pro))
            Input.mockAddDevice({ id: pro, name: "Pro Controller", family: "nintendo", connection: "bluetooth", battery: 50 })
            tryCompare(padRow(pro), "detail", "Bluetooth · Battery 50 %")
            LiveRows.verifySame(tc, before, "a battery change")
            verify(padRow(pro).activeFocus, "the focus did not move")
        }

        function test_a_focused_pad_that_goes_hands_the_focus_to_the_row_before() {
            openPane()
            keyClick(Qt.Key_Down)
            verify(padRow(pro).activeFocus)
            Input.mockRemoveDevice(pro)
            tryVerify(() => padRow(pro) === null, 2000)
            tryVerify(() => padRow(ds).activeFocus, 2000, "the row before it")
            // The first row going: the next one.
            Input.mockRemoveDevice(ds)
            tryVerify(() => padRow(ds) === null, 2000)
            tryVerify(() => padRow(xbox).activeFocus, 2000, "the row now at its place")
        }

        function test_a_focused_last_pad_that_goes_hands_the_focus_to_the_pad_before_not_the_first() {
            openPane()
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            verify(padRow(xbox).activeFocus, "the last pad row")
            Input.mockRemoveDevice(xbox)
            tryVerify(() => padRow(xbox) === null, 2000)
            tryVerify(() => padRow(pro).activeFocus, 2000, "the row before it, not the first row")
        }

        function test_no_pad_says_so_and_offers_pairing() {
            openPane()
            for (const id of [ds, xbox, pro])
                Input.mockRemoveDevice(id)
            tryVerify(() => find("rowPadsNone").visible, 2000)
            compare(find("rowPadsNone").label, "No controllers connected.")
            verify(!find("rowPadsNone").enabled, "an unavailable line takes no focus")
            tryVerify(() => find("rowPadsPair").activeFocus, 2000, "Pair a new controller has the focus")
            compare(rowNames(), ["rowPadsPair", "rowControlsInGamesLast"], "Pair first, then Controls in games (RUY-465)")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("controllerOnboardingControllers") !== null
                            && find("controllerOnboardingControllers").shown, 2000, "the pairing screen opens")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("controllerOnboardingControllers").shown, 2000)
            tryVerify(() => find("rowPadsPair").activeFocus, 2000, "back on Pair")
        }

        function test_a_failed_list_offers_try_again() {
            openPane()
            for (let i = 0; i < 5; ++i)
                keyClick(Qt.Key_Down)
            verify(find("rowPadsPair").activeFocus, "on Pair, which stays")
            Input.mockListFail(true)
            Input.refreshDevices()
            tryCompare(Input, "devicesState", "failed")
            tryVerify(() => find("rowPadsFailed").visible, 2000)
            compare(find("rowPadsFailed").label, "Controllers can't be read right now.")
            verify(!padRow(ds).visible, "no stale pad rows")
            tryVerify(() => find("rowPadsRetry").activeFocus, 2000, "Try again has the focus")
            compare(rowNames(), ["rowPadsRetry", "rowControlsInGames", "rowPadsPair"],
                    "Controls in games stays, dimmed (RUY-465)")
            keyClick(Qt.Key_Return)                      // still failing
            tryCompare(Input, "devicesState", "failed")
            verify(find("rowPadsRetry").activeFocus)
            Input.mockListFail(false)
            keyClick(Qt.Key_Return)
            tryCompare(Input, "devicesState", "ok")
            tryVerify(() => padRow(ds).visible && !find("rowPadsFailed").visible, 2000)
            tryVerify(() => find("paneControllers").focusableRows().some(r => r.activeFocus), 2000, "a row has the focus")
        }

        function test_the_hub_row_opens_controllers() {
            // The Hub's "Controller settings" (tst_hub_controllers) asks for this category.
            tc.shell.openPage("settings", { category: "controllers" })
            tryCompare(tc.shell, "currentPage", "settings")
            compare(find("page_settings").labelFor("bluetooth"), "Bluetooth")
            compare(find("page_settings").labelFor("controllers"), "Controllers")
            const keys = find("page_settings").categories.map(c => c.key)
            compare(keys.indexOf("controllers"), keys.indexOf("bluetooth") + 1, "directly after Bluetooth")
        }

        // ---- the controller page ---------------------------------------------------------------------------------

        function test_the_controller_page_lists_what_the_pad_can_do() {
            openController(ds)
            compare(find("page_controller").title, "DualSense Wireless Controller")
            compare(find("page_controller").hints.map(h => (h.action ?? h.actions.join("_")) + " " + h.text).join("|"), "accept Open|back Back")
            tryVerify(() => find("cap_buttons") !== null, 2000, "the capabilities arrived")
            compare(find("cap_buttons").value, "Works")
            compare(find("cap_analog_triggers").value, "Works")
            compare(find("cap_rumble").value, "Works")
            compare(find("cap_gyro").value, "Not passed to games")
            compare(find("cap_touchpad").value, "Not passed to games")
            compare(find("cap_adaptive_triggers").value, "Not supported yet")
            compare(find("cap_microphone").value, "Not supported yet")
            verify(find("cap_battery") === null, "the battery is in the left column")
            verify(find("cap_sticks") === null && find("cap_dpad") === null, "one row for buttons and sticks")
            verify(find("cap_trigger_rumble") === null, "what the model does not have has no row")
            verify(find("capsHeading").visible)
            keyClick(Qt.Key_Down)
            verify(findChild(find("page_controller"), "rowControlsInGames").activeFocus, "Controls in games after Button test (RUY-465)")
            compare(find("page_controller").hints.map(h => (h.action ?? h.actions.join("_")) + " " + h.text).join("|"), "accept Open|back Back")
            keyClick(Qt.Key_Down)
            verify(findChild(find("page_controller"), "rowConfirmButton").activeFocus, "Confirm in menus after it (RUY-603)")
            compare(find("page_controller").hints.map(h => (h.action ?? h.actions.join("_")) + " " + h.text).join("|"), "left_right Change|accept Next|back Back")
            keyClick(Qt.Key_Down)
            verify(findChild(find("page_controller"), "rowGamesLayout").activeFocus, "Button layout in games after Confirm in menus (RUY-500)")
            compare(find("page_controller").hints.map(h => (h.action ?? h.actions.join("_")) + " " + h.text).join("|"), "left_right Change|accept Next|back Back")
            keyClick(Qt.Key_Down)
            verify(find("cap_buttons").activeFocus, "the capability rows take the focus, for scrolling")
            compare(find("page_controller").hints.map(h => (h.action ?? h.actions.join("_")) + " " + h.text).join("|"), "back Back")
            keyClick(Qt.Key_Return)                      // read-only: nothing happens
            compare(tc.shell.currentPage, "controller")
            verify(find("cap_buttons").activeFocus)
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "settings")
            tryVerify(() => padRow(ds).activeFocus, 2000, "Back lands on that pad's row")
        }

        function test_a_node_that_does_not_open_is_not_available_now() {
            openController(pro)
            tryVerify(() => find("cap_gyro") !== null, 2000)
            compare(find("cap_gyro").value, "Not available now")
            compare(find("cap_accelerometer").value, "Not available now")
            verify(find("cap_analog_triggers") === null, "digital triggers: no analog row")
            compare(find("cap_player_leds").value, "Not supported yet")
        }

        function test_the_pad_going_closes_the_controller_page() {
            openController(pro)
            Input.mockRemoveDevice(pro)
            tryCompare(tc.shell, "currentPage", "settings")
            tryVerify(() => padRow(ds).activeFocus, 2000, "focus on the nearest pad row")
            tryVerify(() => toastTexts().includes("Controller disconnected / Pro Controller"), 2000, toastTexts().join(";"))
        }

        function test_a_pad_going_after_its_page_was_left_keeps_settings_open() {
            openController(pro)
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "settings")
            Input.mockRemoveDevice(pro)
            tryVerify(() => padRow(pro) === null, 2000)
            wait(Theme.pageMs + 100)
            compare(tc.shell.currentPage, "settings", "the closed controller page does not close Settings")
            verify(find("paneControllers").activeFocus, "the pane keeps the focus")
            verify(!toastTexts().some(t => t.startsWith("Controller disconnected")), "no toast for a page that is gone")
        }

        // RUY-504: Rename and Forget for a Bluetooth pad.
        function page(name) { return findChild(find("page_controller"), name) }
        function hintsOf(p) { return p.hints.map(h => (h.action ?? h.actions.join("_")) + " " + h.text).join("|") }

        readonly property string wc: "bluetooth-054c-0ce6-aa0000000004"
        // A Bluetooth pad that Devices1 knows too (one gamepad, one paired device): the page matches it.
        function addMatchedPad() {
            Bluetooth.mockReset()
            Bluetooth.mockTwoPads()
            Bluetooth.disconnectDevice("AA:00:00:00:00:05")   // the second like pad would make the match ambiguous
            tryVerify(() => !Bluetooth.gamepads.some(g => g.id === "AA:00:00:00:00:05"))
            Bluetooth.mockGamepad(true, "AA:00:00:00:00:04", "Wireless Controller", "playstation", "bluetooth")
            addPad({ id: tc.wc, name: "Wireless Controller", family: "playstation", model: "dualsense", connection: "bluetooth" })
            tryVerify(() => Input.devices.length === 4 && ControllerPads.controllers().some(p => p.id === tc.wc && p.btId !== ""), 2000)
        }

        function test_a_usb_pad_and_an_unmatched_one_have_neither_row() {
            openController(xbox)
            tryVerify(() => find("capsHeading").visible, 2000)
            verify(!page("rowPadRename").visible && !page("rowPadForget").visible, "USB: neither row")
        }

        function test_an_unmatched_bluetooth_pad_has_neither_row() {
            openController(ds)           // the mock lists it on Input1 only: no Bluetooth device to name
            tryVerify(() => find("capsHeading").visible, 2000)
            verify(!page("rowPadRename").visible && !page("rowPadForget").visible, "no match: neither row")
        }

        function test_a_matched_bluetooth_pad_has_rename_and_forget_in_order() {
            addMatchedPad()
            openController(tc.wc)
            tryVerify(() => find("capsHeading").visible, 2000)
            tryVerify(() => page("rowPadRename").visible && page("rowPadForget").visible, 2000, "Bluetooth: both rows")
            tryVerify(() => page("rowPadRename").label.startsWith("Rename "), 2000, "the Rename label")
            tryVerify(() => page("rowPadForget").label.startsWith("Forget "), 2000, "the Forget label")
            verify(page("rowPadRename").y < find("capsHeading").y && page("rowPadForget").y > page("rowPadRename").y, "before the group")
            tryVerify(() => page("rowGamesLayout").visible, 2000, "the layout row is shown")
            page("rowGamesLayout").forceActiveFocus()
            tryVerify(() => page("rowGamesLayout").activeFocus, 2000, "the layout row has the focus")
            keyClick(Qt.Key_Down)
            tryVerify(() => page("rowPadRename").activeFocus, 2000, "Rename after the settings rows")
            tryVerify(() => hintsOf(find("page_controller")) === "accept Select|back Back", 2000, "the hints are Select and Back")
            keyClick(Qt.Key_Down)
            tryVerify(() => page("rowPadForget").activeFocus, 2000, "Forget after Rename")
        }

        function test_rename_opens_the_keyboard_and_calls_the_service() {
            addMatchedPad()
            openController(tc.wc)
            tryVerify(() => page("rowPadRename").visible, 2000)
            const btId = ControllerPads.controllers().find(p => p.id === tc.wc).btId
            verify(btId !== "", "the pad is matched to a Bluetooth device")
            page("rowPadRename").forceActiveFocus()
            keyClick(Qt.Key_Return)
            tryVerify(() => find("btRenameEntry") !== null && find("btRenameEntry").shown, 2000)
            compare(find("btRenameEntry").text, Bluetooth.devices.find(d => d.id === btId).name, "starts with the alias")
            find("btRenameEntry").accepted("Couch Pad")
            tryVerify(() => Bluetooth.devices.find(d => d.id === btId).name === "Couch Pad", 2000, "Bluetooth.rename ran")
            find("btRenameEntry").close()
            tryVerify(() => !find("btRenameEntry").shown, 2000)
            tryVerify(() => page("rowPadRename").activeFocus, 2000, "focus returns to the row")
            tryCompare(find("page_controller"), "title", "Couch Pad")
        }

        function test_forget_asks_with_cancel_focused_and_back_cancels() {
            addMatchedPad()
            openController(tc.wc)
            tryVerify(() => page("rowPadForget").visible, 2000)
            page("rowPadForget").forceActiveFocus()
            keyClick(Qt.Key_Return)
            tryVerify(() => find("btForgetConfirm") !== null && find("btForgetConfirm").shown, 2000)
            compare(findChild(find("btForgetConfirm"), "powerConfirmTitle").text.startsWith("Forget "), true)
            verify(findChild(find("btForgetConfirm"), "powerCancel").activeFocus, "Cancel is focused")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("btForgetConfirm").shown, 2000)
            compare(tc.shell.currentPage, "controller")
            verify(page("rowPadForget").activeFocus, "focus returns to the row")
        }

        function test_forgetting_closes_the_page_without_the_disconnect_toast() {
            addMatchedPad()
            openController(tc.wc)
            tryVerify(() => page("rowPadForget").visible, 2000)
            const btId = ControllerPads.controllers().find(p => p.id === tc.wc).btId
            page("rowPadForget").forceActiveFocus()
            keyClick(Qt.Key_Return)
            tryVerify(() => find("btForgetConfirm") !== null && find("btForgetConfirm").shown, 2000)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryVerify(() => Bluetooth.devices.find(d => d.id === btId) === undefined, 2000, "the service forgot it")
            Input.mockRemoveDevice(tc.wc)                  // the pad leaves the bus with it
            tryCompare(tc.shell, "currentPage", "settings")
            tryVerify(() => padRow(tc.wc) === null, 2000)
            wait(300)
            verify(!toastTexts().some(t => t.startsWith("Controller disconnected")), "forgetting is the player's own act: " + toastTexts().join(";"))
        }

        // ---- the button test ---------------------------------------------------------------------------------------

        function test_the_button_test_lights_the_pressed_control() {
            openTest(ds)
            const south = find("padCtl_south")
            compare(south.look, "idle")
            compare(find("raw_last").text, "None")
            compare(find("raw_source").text, "—")
            Input.mockTestInput(ds, "south", 1, "raw:pad:1:304")
            tryCompare(south, "look", "held")
            compare(south.color, Theme.primaryFill)
            compare(find("raw_last").text, "Cross (bottom)")
            compare(find("raw_source").text, "raw:pad:1:304")
            Input.mockTestInput(ds, "south", 0, "raw:pad:1:304")
            tryCompare(south, "look", "tried")
            compare(south.color, Theme.selectedFill)
            compare(find("padCtl_north").look, "idle", "only what was pressed")
            // A stick moves its dot and shows its raw values.
            const dot = find("padStickDot_left")
            const rest = dot.x
            Input.mockTestInput(ds, "left_x", 32767, "raw:pad:3:0")
            Input.mockTestInput(ds, "left_y", -1204, "raw:pad:3:1")
            tryVerify(() => dot.x > rest + 40 * tc.shell.u, 2000, "the dot follows the axis")
            compare(find("raw_left").text, "x 32 767  y −1 204")
            // A trigger fills its track.
            Input.mockTestInput(ds, "right_trigger", 24250, "raw:pad:3:5")
            tryVerify(() => find("padTrackFill_right_trigger").height > 0, 2000)
            compare(find("raw_triggers").text, "0 · 24 250")
            compare(find("padCtl_right_trigger").look, "held")
            // A raw input without a normal name is shown by its source.
            Input.mockTestInput(ds, "raw:pad:1:704", 1, "raw:pad:1:704")
            tryCompare(find("raw_last"), "text", "raw:pad:1:704")
            verify(find("buttonTestKeys").activeFocus, "the focus stayed on the test")
        }

        // RUY-2084: a pad that connects while the player goes into the pane asks "Who's playing?" over it; Not now gives the pane
        // its focus back. The pane is entered in the pad list's change itself: the prompt is due then, and not open yet.
        function test_a_pad_that_connects_as_the_pane_is_entered_gives_it_back() {
            let entered = false
            const enter = () => {
                Input.devicesChanged.disconnect(enter)
                tc.shell.openPage("settings", { category: "controllers" })
                find("page_settings").enterPane()
                entered = find("paneControllers").activeFocus && !find("whosPlaying").shown
            }
            Input.devicesChanged.connect(enter)
            Input.mockAddDevice({ id: "usb-2dc8-6001-aaaaaaaaaaaa", name: "8BitDo Pro 2", family: "generic", connection: "usb" })
            tryVerify(() => find("whosPlaying").shown, 2000, "the prompt opens")
            verify(entered, "the pane had the focus before it")
            verify(!find("paneControllers").activeFocus, "the prompt has it now")
            PadPrompt.notNow(tc)
            tryVerify(() => find("paneControllers").activeFocus, 2000, "and gives it back")
        }

        function test_a_wii_u_pro_gets_its_layout_and_its_minus_plus_and_home_light() {
            const wiiu = "bluetooth-057e-0330-c1d2e3f4a5b6"
            addPad({ id: wiiu, name: "Nintendo Wii Remote Pro Controller", family: "nintendo",
                    layout: "nintendo-wiiu", connection: "bluetooth", battery: 80 })
            openTest(wiiu)
            const d = find("padDiagram")
            compare(d.kind, "nintendo-wiiu")
            for (const [input, word] of [["select", "−"], ["start", "+"], ["guide", "Home"]]) {
                const k = find("padCtl_" + input)
                compare(k.children.filter(c => c.text !== undefined)[0].text, word)
                Input.mockTestInput(wiiu, input, 1, "raw:pad:1:0")
                tryCompare(k, "look", "held")
            }
            Input.mockTestInput(wiiu, "dpad_left", 1, "raw:pad:1:0")
            tryCompare(find("padCtl_dpad_left"), "look", "held")
            Input.mockTestInput(wiiu, "left_trigger", 32767, "raw:pad:1:0")
            tryCompare(find("padCtl_left_trigger"), "look", "held")
            compare(find("padTrackFill_left_trigger").height, 0, "ZL is a button: its track stays empty")
        }

        function test_a_wii_u_pro_names_its_face_buttons_the_nintendo_way() {
            const wiiu = "bluetooth-057e-0330-c1d2e3f4a5b6"
            addPad({ id: wiiu, name: "Nintendo Wii Remote Pro Controller", family: "nintendo",
                    layout: "nintendo-wiiu", connection: "bluetooth", battery: 80 })
            openTest(wiiu)
            const letter = (pos) => find("padCtl_" + pos).children.filter(c => c.text !== undefined)[0].text
            compare(letter("north"), "X")
            compare(letter("east"), "A")
            compare(letter("south"), "B")
            compare(letter("west"), "Y")
            const last = [["south", "B (bottom)"], ["east", "A (right)"], ["west", "Y (left)"], ["north", "X (top)"],
                          ["l1", "L"], ["r1", "R"], ["left_trigger", "ZL"], ["right_trigger", "ZR"]]
            for (const [input, text] of last) {
                Input.mockTestInput(wiiu, input, input.endsWith("trigger") ? 32767 : 1, "raw:pad:1:0")
                tryCompare(find("raw_last"), "text", text)
            }
        }

        // RUY-502: In menus (the Confirm rule) and In games (layout and remaps) for the newest press.
        function test_the_button_test_says_what_a_press_does_in_menus_and_games() {
            openTest(ds)
            compare(find("raw_menus").text, "—", "nothing pressed yet")
            compare(find("raw_games").text, "—")
            compare(find("raw_menus").parent.children[0].text, "In menus")
            compare(find("raw_games").parent.children[0].text, "In games")
            // A DualSense: Cross confirms, Circle goes back.
            Input.mockTestInput(ds, "south", 1, "raw:pad:1:304")
            tryCompare(find("raw_menus"), "text", "Confirm")
            compare(find("raw_games").text, "A")
            Input.mockTestInput(ds, "east", 1, "raw:pad:1:305")
            tryCompare(find("raw_menus"), "text", "Back")
            compare(find("raw_games").text, "B")
            const table = [["start", "Options menu", "Menu"], ["select", "View", "View"], ["guide", "Ruya Hub", "—"],
                           ["l1", "Previous tab", "LB"], ["r1", "Next tab", "RB"], ["dpad_up", "Move", "D-pad up"],
                           ["l3", "—", "Left stick click"], ["west", "—", "X"], ["north", "—", "Y"]]
            for (const [input, menus, games] of table) {
                Input.mockTestInput(ds, input, 1, "raw:pad:1:0")
                tryCompare(find("raw_menus"), "text", menus, 2000, input)
                compare(find("raw_games").text, games, input)
            }
            Input.mockTestInput(ds, "left_trigger", 32767, "raw:pad:1:0")
            tryCompare(find("raw_menus"), "text", "Previous page")
            compare(find("raw_games").text, "LT")
            Input.mockTestInput(ds, "right_x", 32767, "raw:pad:1:0")
            tryCompare(find("raw_menus"), "text", "—")
            compare(find("raw_games").text, "Right stick")
            Input.mockTestInput(ds, "left_y", 32767, "raw:pad:1:0")
            tryCompare(find("raw_menus"), "text", "Move")
            compare(find("raw_games").text, "Left stick")
        }

        function test_the_button_test_follows_the_confirm_choice_the_layout_and_remaps() {
            const wiiu = "bluetooth-057e-0330-c1d2e3f4a5b6"
            addPad({ id: wiiu, name: "Nintendo Wii Remote Pro Controller", family: "nintendo",
                    layout: "nintendo-wiiu", connection: "bluetooth", battery: 80 })
            openTest(wiiu)
            // As on the controller, By position: the right button (A) confirms; games see it as B.
            Input.mockTestInput(wiiu, "east", 1, "raw:pad:1:0")
            tryCompare(find("raw_last"), "text", "A (right)")
            compare(find("raw_menus").text, "Confirm")
            compare(find("raw_games").text, "B")
            Input.mockTestInput(wiiu, "south", 1, "raw:pad:1:0")
            tryCompare(find("raw_last"), "text", "B (bottom)")
            compare(find("raw_menus").text, "Back")
            compare(find("raw_games").text, "A")
            // A remap to none is "Nothing".
            verify(GameControls.setTarget("west", "none"))
            Input.mockTestInput(wiiu, "west", 1, "raw:pad:1:0")
            tryCompare(find("raw_last"), "text", "Y (left)")
            compare(find("raw_games").text, "Nothing")
        }

        function test_the_button_test_in_menus_follows_the_confirm_row() {
            openTest(ds)
            Input.setConfirmButton(ds, "east")
            tryCompare(Input.confirmButtons, ds, "east")
            Input.mockTestInput(ds, "east", 1, "raw:pad:1:0")
            tryCompare(find("raw_menus"), "text", "Confirm")
            Input.mockTestInput(ds, "south", 1, "raw:pad:1:0")
            tryCompare(find("raw_menus"), "text", "Back")
        }

        function test_a_switch_pro_takes_the_nintendo_drawing() {
            openTest(pro)
            compare(find("padDiagram").kind, "nintendo")
            compare(find("padCtl_guide").children.filter(c => c.text !== undefined)[0].text, "Home")
        }

        function test_back_twice_leaves_the_test() {
            openTest(ds)
            keyClick(Qt.Key_Escape)
            compare(tc.shell.currentPage, "buttonTest", "one Back press does not leave")
            compare(find("testMessage").text, "Press Circle again to leave.", "the back button of this PlayStation pad (RUY-41)")
            compare(find("testMessageGlyph").shape, "circle")
            verify(find("buttonTestKeys").activeFocus)
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "controller")
            tryVerify(() => find("rowButtonTest").activeFocus, 2000, "back on Button test")
            tryVerify(() => !Input.mockTestRunning(ds), 2000, "the stream stops when the page closes")
        }

        function test_two_slow_back_presses_do_not_leave() {
            openTest(ds)
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("testMessage").text.startsWith("Press any button"), 3000, "the wait for the second press ends")
            keyClick(Qt.Key_Escape)
            compare(tc.shell.currentPage, "buttonTest", "the second press came after 1 s")
            verify(find("buttonTestKeys").activeFocus)
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "controller")
        }

        function test_holding_back_for_a_second_leaves_the_test() {
            openTest(ds)
            keyPress(Qt.Key_Escape)
            wait(500)
            compare(tc.shell.currentPage, "buttonTest", "not before 1 s")
            tryCompare(tc.shell, "currentPage", "controller", 2000)
            keyRelease(Qt.Key_Escape)
            tryVerify(() => find("rowButtonTest").activeFocus, 2000, "back on Button test")
            tryVerify(() => !Input.mockTestRunning(ds), 2000)
        }

        function test_other_keys_do_not_leave() {
            openTest(ds)
            for (const key of [Qt.Key_Left, Qt.Key_Up, Qt.Key_Return, Qt.Key_PageDown, Qt.Key_Menu, Qt.Key_Backspace])
                keyClick(key)
            compare(tc.shell.currentPage, "buttonTest")
            verify(find("buttonTestKeys").activeFocus)
        }

        // RUY-463: under the Hub the test stops; what was held is not lit, what was tried stays.
        function test_the_hub_over_the_button_test_stops_it_until_it_closes() {
            openTest(ds)
            Input.mockTestInput(ds, "south", 1, "raw:pad:1:304")
            tryCompare(find("padCtl_south"), "look", "held")
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemPanel").open, 2000, "the Hub opens over the page")
            tryVerify(() => !Input.mockTestRunning(ds), 2000, "the stream stops")
            compare(find("padCtl_south").look, "tried", "not lit any more")
            Input.mockTestInput(ds, "east", 1, "raw:pad:1:305")          // nothing reads the pad now
            keyClick(Qt.Key_HomePage)
            tryVerify(() => !find("systemPanel").open, 2000)
            tryVerify(() => Input.mockTestRunning(ds), 2000, "and starts again on return")
            tryVerify(() => find("buttonTestKeys").activeFocus, 2000, "the test has the focus again")
            compare(find("padCtl_east").look, "idle")
            compare(find("padCtl_south").look, "tried")
            Input.mockTestInput(ds, "north", 1, "raw:pad:1:307")
            tryCompare(find("padCtl_north"), "look", "held")
        }

        // RUY-463: a page about the pad and Devices1's own toast both see it leave: one says so.
        function test_a_matched_pad_going_from_its_page_gives_one_toast() {
            const toasts = find("controllerToasts")
            toasts.debounceMs = 50
            addMatchedPad()
            tryVerify(() => "AA:00:00:00:00:04" in toasts.shown, 2000, "Devices1's pad was announced")
            openController(tc.wc)
            clearToasts()
            Input.mockRemoveDevice(tc.wc)
            Bluetooth.mockGamepad(false, "AA:00:00:00:00:04", "Wireless Controller", "playstation", "bluetooth")
            tryCompare(tc.shell, "currentPage", "settings")
            tryVerify(() => toasts.waiting.length === 0, 2000, "Devices1's departure was handled")
            compare(toastTexts().filter(t => t.indexOf("disconnected") >= 0),
                    ["Controller disconnected / Wireless Controller"])
        }

        // Two pads alike: the page's announcement answers one departure of Devices1, not every pad of the name.
        function test_the_second_of_two_alike_pads_still_says_it_left() {
            const toasts = find("controllerToasts")
            toasts.debounceMs = 50
            const first = "bluetooth-054c-0ce6-aaaaaaaaaaaa"
            const second = "bluetooth-054c-0ce6-bbbbbbbbbbbb"
            addPad({ id: first, name: "Twin Pad", family: "playstation", connection: "bluetooth" })
            addPad({ id: second, name: "Twin Pad", family: "playstation", connection: "bluetooth" })
            Bluetooth.mockGamepad(true, "AA:00:00:00:00:11", "Twin Pad", "playstation", "bluetooth")
            Bluetooth.mockGamepad(true, "AA:00:00:00:00:12", "Twin Pad", "playstation", "bluetooth")
            tryVerify(() => "AA:00:00:00:00:12" in toasts.shown, 2000)
            openController(first)
            clearToasts()
            const gone = () => toastTexts().filter(t => t.indexOf("disconnected") >= 0)
            Input.mockRemoveDevice(first)
            Bluetooth.mockGamepad(false, "AA:00:00:00:00:11", "Twin Pad", "playstation", "bluetooth")
            tryCompare(tc.shell, "currentPage", "settings")
            tryVerify(() => toasts.waiting.length === 0, 2000)
            compare(gone().length, 1, gone().join(";"))
            clearToasts()
            keyClick(Qt.Key_Down)                   // the pad in use: a key reached the shell
            Input.mockRemoveDevice(second)
            Bluetooth.mockGamepad(false, "AA:00:00:00:00:12", "Twin Pad", "playstation", "bluetooth")
            tryVerify(() => gone().length === 1, 2000, "the second pad's own toast: " + toastTexts().join(";"))
        }

        // RUY-463: Devices1's battery is the one the status cluster shows, so it is the one shown here too.
        function test_a_matched_pad_shows_devices1s_battery_and_an_unmatched_one_input1s() {
            addMatchedPad()
            const shown = () => ControllerPads.controllers().find(p => p.id === tc.wc).percent
            tryVerify(() => ControllerPads.hubPads().some(p => p.btId !== "" && p.percent >= 0), 2000)
            const devices1 = ControllerPads.hubPads().find(p => p.id === "aa:00:00:00:00:04").percent
            Input.mockAddDevice({ id: tc.wc, name: "Wireless Controller", family: "playstation", model: "dualsense",
                                  connection: "bluetooth", battery: devices1 - 7 })
            tryVerify(() => Input.devices.some(d => d.id === tc.wc && d.battery === devices1 - 7), 2000)
            compare(shown(), devices1)
            compare(ControllerPads.controllers().find(p => p.id === ds).percent, 62, "Devices1 does not know it")
        }

        // Shell.openPage binds `covered` after it has made the page: the test still starts once.
        function test_opening_the_button_test_starts_it_once() {
            openTest(ds)
            wait(Theme.pageMs + 100)
            compare(Input.mockTestStarts(ds), 1)
        }

        function test_a_test_of_another_client_is_said_not_shown() {
            Input.startTest(ds, false)
            tryVerify(() => Input.mockTestRunning(ds), 2000)
            openController(ds)
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "buttonTest")
            tryVerify(() => toastTexts().some(t => t.startsWith("Controllers can't be read right now")), 2000,
                      toastTexts().join(";"))
            clearToasts()
            Input.mockAddDevice(Object.assign({}, Input.devices.find(d => d.id === ds), { battery: 42 }))
            tryVerify(() => Input.mockTestStarts(ds) === 3, 2000, "a changed pad list asks again")
            wait(100)
            verify(!toastTexts().some(t => t.startsWith("Controllers can't be read")), "said once: " + toastTexts().join(";"))
        }

        function test_a_pad_back_before_the_list_was_read_is_tested_again() {
            openTest(ds)
            Input.mockEndTest(ds, "gone")
            tryVerify(() => !Input.mockTestRunning(ds), 2000)
            // Back as a new connection, so the list differs (the record's `instance`).
            Input.mockAddDevice(Object.assign({}, Input.devices.find(d => d.id === ds), { instance: ds + "#2" }))
            tryVerify(() => Input.mockTestRunning(ds), 2000, "the page is not left dead")
            compare(tc.shell.currentPage, "buttonTest")
        }

        function test_a_restarted_service_lights_nothing_from_before() {
            openTest(ds)
            Input.mockTestInput(ds, "south", 1, "raw:pad:1:304")
            tryCompare(find("padCtl_south"), "look", "held")
            Input.mockNameOwned(false)
            tryCompare(find("padCtl_south"), "look", "tried")
            wait(100)
            compare(Input.mockTestStarts(ds), 1, "nothing is asked of a service that is not there")
            verify(!toastTexts().some(t => t.startsWith("Controllers can't be read")), toastTexts().join(";"))
            Input.mockNameOwned(true)
            tryVerify(() => Input.mockTestRunning(ds), 2000, "and reads again when it is back")
            compare(Input.mockTestStarts(ds), 2)
        }

        // RUY-463: Back held or pressed once does not count behind the Hub.
        function test_back_held_as_the_hub_opens_does_not_leave_the_test() {
            openTest(ds)
            keyPress(Qt.Key_Escape)
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemPanel").open, 2000)
            wait(1200)                              // past the hold that leaves (1000 ms, no token)
            keyRelease(Qt.Key_Escape)
            keyClick(Qt.Key_HomePage)
            tryVerify(() => !find("systemPanel").open, 2000)
            compare(tc.shell.currentPage, "buttonTest")
            tryVerify(() => find("buttonTestKeys").activeFocus, 2000)
        }

        function test_two_idle_minutes_end_the_test() {
            openTest(ds)
            Input.mockEndTest(ds, "idle")
            tryCompare(tc.shell, "currentPage", "controller")
            tryVerify(() => find("rowButtonTest").activeFocus, 2000)
            tryVerify(() => toastTexts().includes("Button test ended / No input for 2 minutes."), 2000, toastTexts().join(";"))
        }

        function test_the_pad_going_closes_the_test_and_its_page() {
            openTest(pro)
            Input.mockRemoveDevice(pro)
            tryCompare(tc.shell, "currentPage", "settings")
            tryVerify(() => padRow(ds).activeFocus, 2000, "focus on the nearest pad row")
            tryVerify(() => toastTexts().includes("Controller disconnected / Pro Controller"), 2000, toastTexts().join(";"))
            compare(toastTexts().filter(t => t.startsWith("Controller disconnected")).length, 1, "one toast")
        }

        // RUY-701: the controller page and its Controls in games share one rule and one toast.
        function test_the_pad_going_closes_the_controller_page_and_its_controls_in_games_with_one_toast() {
            openController(pro)
            tc.shell.openPage("controls", { id: pro })
            tryCompare(tc.shell, "currentPage", "controls")
            Input.mockRemoveDevice(pro)
            tryCompare(tc.shell, "currentPage", "settings")
            tryVerify(() => toastTexts().includes("Controller disconnected / Pro Controller"), 2000, toastTexts().join(";"))
            wait(Theme.pageMs + 100)
            compare(tc.shell.currentPage, "settings", "both pages closed, not Settings")
            compare(toastTexts().filter(t => t.startsWith("Controller disconnected")).length, 1, "one toast")
        }

        function test_the_test_needs_the_shell_route() {
            // The route "app" ends the test; back in "shell" it starts again. An overlay with a game's instance
            // (a game frozen or closing behind Home, RUY-611) keeps it: before, any route but "shell" ended it.
            openTest(ds)
            Input.setRoute("overlay", "i1", "org.example.Racer", "flatpak:org.example.Racer", "p2", "xbox")
            tryCompare(Input, "status", "ok")
            verify(Input.mockTestRunning(ds), "an overlay keeps the test")
            Input.setRoute("app", "i1", "org.example.Racer", "flatpak:org.example.Racer", "p2", "xbox")
            tryVerify(() => !Input.mockTestRunning(ds), 2000, "a route change to the app ends the test")
            compare(tc.shell.currentPage, "buttonTest", "the page stays")
            Input.setRoute("shell", "", "", "", "p2", "")
            tryVerify(() => Input.mockTestRunning(ds), 2000, "started again in the shell")
            // Also when the route comes back as an overlay with the held game (the test page stays open at Home).
            Input.setRoute("app", "i1", "org.example.Racer", "flatpak:org.example.Racer", "p2", "xbox")
            tryVerify(() => !Input.mockTestRunning(ds), 2000, "ended again by the app route")
            Input.setRoute("overlay", "i1", "org.example.Racer", "flatpak:org.example.Racer", "p2", "xbox")
            tryVerify(() => Input.mockTestRunning(ds), 2000, "started again under the overlay")
        }

        // ---- Confirm in menus, per controller (RUY-40, RUY-603) ----------------------------------------------------

        function confirmRow() { return findChild(find("page_controller"), "rowConfirmButton") }
        function pageFind(name) { return findChild(find("page_controller"), name) }

        // The controller page of `id`, the focus on its Confirm in menus row.
        function openConfirm(id) {
            openController(id)
            for (let i = 0; i < 3 && !confirmRow().activeFocus; ++i)
                keyClick(Qt.Key_Down)
            verify(confirmRow().activeFocus, "on the Confirm in menus row")
            return confirmRow()
        }

        // Back from the controller page onto its pad row.
        function closeController(id) {
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "settings")
            tryVerify(() => padRow(id).activeFocus, 2000, "Back lands on the pad's row")
        }

        // From a pad row of the pane (after closeController) to another pad's Confirm in menus row.
        function reopenConfirm(id) {
            const names = rowNames()
            const target = names.indexOf("pad_" + id)
            let at = names.findIndex(n => padRow(n.slice(4)) !== null && padRow(n.slice(4)).activeFocus)
            verify(target >= 0 && at >= 0, "on a pad row: " + names.join(","))
            for (; at < target; ++at)
                keyClick(Qt.Key_Down)
            for (; at > target; --at)
                keyClick(Qt.Key_Up)
            verify(padRow(id).activeFocus, "on the pad row")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "controller")
            tryVerify(() => find("rowButtonTest") !== null && find("rowButtonTest").activeFocus, 2000)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            verify(confirmRow().activeFocus, "on the Confirm in menus row")
            return confirmRow()
        }

        function test_the_confirm_row_applies_at_once_and_keeps_the_focus() {
            const row = openConfirm(ds)
            compare(row.label, "Confirm in menus")
            compare(row.currentLabel, "As on the controller")
            compare(find("page_controller").hints.map(h => (h.action ?? h.actions.join("_")) + " " + h.text).join("|"), "left_right Change|accept Next|back Back")
            Input.mockClearProfileCalls()
            keyClick(Qt.Key_Right)
            compare(row.currentLabel, "Bottom")
            compare(Input.confirmButtons[ds], "south", "shown at once")
            tryVerify(() => Input.mockConfirmButton("p2", ds) === "south", 2000, "the service holds it, per pad")
            const calls = Input.mockProfileCalls().filter(c => c.method === "SetConfirmButton")
            compare(calls.length, 1)
            compare(calls[0].args, { profile: "p2", device: ds, mode: "south" })
            keyClick(Qt.Key_Right)
            compare(row.currentLabel, "Right")
            tryVerify(() => Input.mockConfirmButton("p2", ds) === "east", 2000)
            keyClick(Qt.Key_Return)                      // Accept = Next, as on a ChoiceRow
            compare(row.currentLabel, "As on the controller")
            tryVerify(() => Input.mockConfirmButton("p2", ds) === "family", 2000)
            verify(row.activeFocus, "the row keeps the focus while its value changes")
            keyClick(Qt.Key_Left)
            compare(row.currentLabel, "Right")
            verify(row.activeFocus)
            tryVerify(() => Input.mockConfirmButton("p2", ds) === "east", 2000)
            for (const other of [xbox, pro])
                compare(Input.mockConfirmButton("p2", other), "family", "the row sets this pad only")
            closeController(ds)
        }

        function test_each_controller_page_shows_its_own_pad() {
            let row = openConfirm(ds)
            keyClick(Qt.Key_Left)                        // Right
            compare(row.currentLabel, "Right")
            tryVerify(() => Input.mockConfirmButton("p2", ds) === "east", 2000)
            closeController(ds)
            row = reopenConfirm(xbox)
            compare(row.currentLabel, "As on the controller", "another pad: its own choice")
            compare(pageFind("confirmNoteAccept").shown, "A")
            keyClick(Qt.Key_Right)                       // Bottom
            tryVerify(() => Input.mockConfirmButton("p2", xbox) === "south", 2000)
            compare(Input.mockConfirmButton("p2", ds), "east", "the first pad keeps its choice")
            closeController(xbox)
            row = reopenConfirm(ds)
            compare(row.currentLabel, "Right", "the first pad's page shows its own")
            compare(pageFind("confirmNoteAccept").shape, "circle", "Circle (east) confirms on it")
            compare(pageFind("confirmNoteBack").shape, "cross")
        }

        function test_the_note_names_the_buttons_of_this_pad() {
            let row = openConfirm(pro)
            // RUY-41: the pad's printed letters; A on a Pro Controller is the right button (east).
            compare(pageFind("confirmNoteAccept").shown, "A", "A on a Pro Controller is the right button")
            compare(pageFind("confirmNoteBack").shown, "B")
            compare(row.Accessible.name.indexOf("Confirm in menus"), 0)
            verify(row.Accessible.name.endsWith("On this controller: A confirms, B goes back."), row.Accessible.name)
            keyClick(Qt.Key_Right)                       // Bottom: the bottom button is B on a Nintendo pad
            compare(pageFind("confirmNoteAccept").shown, "B")
            compare(pageFind("confirmNoteBack").shown, "A")
            keyClick(Qt.Key_Right)                       // Right
            compare(pageFind("confirmNoteAccept").shown, "A")
            Input.mockActiveInput(ds, "playstation")     // another pad pressing does not change this page's note
            tryCompare(Input, "activeFamily", "playstation")
            compare(pageFind("confirmNoteAccept").shown, "A")
            compare(pageFind("confirmNoteAccept").kind, "text", "still the Nintendo letter, not a PlayStation shape")
            verify(row.Accessible.name.endsWith("On this controller: A confirms, B goes back."), "the sentence too: " + row.Accessible.name)
            closeController(pro)
            const dsRow = reopenConfirm(ds)
            compare(pageFind("confirmNoteAccept").shape, "cross", "a PlayStation pad as on the controller: Cross")
            compare(pageFind("confirmNoteBack").shape, "circle")
            verify(dsRow.Accessible.name.endsWith("On this controller: Cross confirms, Circle goes back."), dsRow.Accessible.name)
        }

        function test_a_refused_change_puts_the_stored_value_back() {
            const row = openConfirm(ds)
            Input.mockSetProfileStatus("SetConfirmButton", "failed")
            keyClick(Qt.Key_Right)
            tryVerify(() => toastTexts().some(t => t === "Could not change the confirm button / Try again."), 2000,
                      toastTexts().join(" | "))
            tryCompare(row, "currentLabel", "As on the controller")
            compare(Input.confirmButtons[ds], undefined, "no choice for the pad")
            compare(Input.mockConfirmButton("p2", ds), "family")
            verify(row.activeFocus)
            Input.mockResetProfiles()
            keyClick(Qt.Key_Right)
            tryVerify(() => Input.mockConfirmButton("p2", ds) === "south", 2000)
            compare(row.currentLabel, "Bottom")
            // A refusal after a stored choice puts that one back, not the default.
            clearToasts()
            Input.mockSetProfileStatus("SetConfirmButton", "invalid")
            keyClick(Qt.Key_Right)
            tryVerify(() => toastTexts().some(t => t === "Could not change the confirm button / Try again."), 2000)
            tryCompare(row, "currentLabel", "Bottom")
            compare(Input.confirmButtons[ds], "south")
        }

        // "failed" is not surely "nothing written": the choices are read again (RUY-2486).
        function test_a_failed_change_shows_what_the_service_holds() {
            const row = openConfirm(ds)
            Input.mockStoreConfirmButton("p2", ds, "east")    // the file the service could not flush
            Input.mockSetProfileStatus("SetConfirmButton", "failed")
            keyClick(Qt.Key_Right)                       // asks for Bottom
            tryCompare(row, "currentLabel", "Right")
            compare(Input.confirmButtons[ds], "east")
        }

        function test_the_setting_follows_the_profile() {
            const row = openConfirm(ds)
            keyClick(Qt.Key_Left)                        // Right
            tryVerify(() => Input.mockConfirmButton("p2", ds) === "east", 2000)
            Input.setRoute("shell", "", "", "", "p1", "")
            tryCompare(row, "currentLabel", "As on the controller")
            compare(Input.mockConfirmButton("p1", ds), "family", "p1 has no choice for the pad")
            Input.setRoute("shell", "", "", "", "p2", "")
            tryCompare(row, "currentLabel", "Right")
        }

        // ConfirmButton (Input.confirmButton) is the mode of the pad that pressed last (RUY-603).
        function test_the_property_follows_the_active_pad() {
            openConfirm(ds)
            keyClick(Qt.Key_Left)                        // Right
            tryVerify(() => Input.mockConfirmButton("p2", ds) === "east", 2000)
            compare(Input.confirmButton, "family", "no pad has pressed")
            Input.mockActiveInput(ds, "playstation")
            tryCompare(Input, "confirmButton", "east")
            Input.mockActiveInput(xbox, "xbox")
            tryCompare(Input, "confirmButton", "family")
            Input.mockActiveInput(ds, "playstation")
            tryCompare(Input, "confirmButton", "east")
            keyClick(Qt.Key_Return)                      // As on the controller, on the active pad
            tryCompare(Input, "confirmButton", "family")
        }

        // A late GetConfirmButtons answer never takes a newer choice back (RequestSequence).
        function test_a_late_answer_does_not_take_a_newer_choice_back() {
            const row = openConfirm(ds)
            Input.mockDelayConfirmButtons(true)
            Input.refreshConfirmButtons()                 // answers late, with no choice
            Input.mockDelayConfirmButtons(false)
            keyClick(Qt.Key_Right)                       // Bottom
            tryVerify(() => Input.mockConfirmButton("p2", ds) === "south", 2000)
            Input.refreshConfirmButtons()                 // answers now, with Bottom
            wait(500)                                    // the late answer has landed (300 ms, not a token)
            compare(row.currentLabel, "Bottom")
            compare(Input.confirmButtons[ds], "south")
        }

        function test_the_service_failing_dims_the_row() {
            openController(ds)
            verify(confirmRow().visible)
            verify(!pageFind("rowConfirmButtonUnavailable").visible)
            Input.mockFail(true)
            Input.mockRestart()                          // the service is back, but every call fails
            tryVerify(() => !Input.confirmButtonsAvailable, 2000)
            tryVerify(() => pageFind("rowConfirmButtonUnavailable").visible, 2000)
            verify(!confirmRow().visible)
            verify(!pageFind("confirmNote").visible, "no note without the row")
            const dimmed = pageFind("rowConfirmButtonUnavailable")
            compare(dimmed.label, "Confirm in menus")
            compare(dimmed.value, "Not available")
            verify(dimmed.dimmed)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            verify(dimmed.activeFocus, "the dimmed row takes the focus")
            keyClick(Qt.Key_Return)
            tryVerify(() => toastTexts().some(t => t === "Confirm in menus: Not available / "), 2000, toastTexts().join(" | "))
            Input.mockFail(false)
            Input.mockRestart()
            tryVerify(() => confirmRow().visible, 2000)
        }

        // ---- Button layout in games, per controller (RUY-500) ---------------------------------------------------------

        function layoutRow() { return pageFind("rowGamesLayout") }

        // The controller page of `id`, the focus on its Button layout in games row.
        function openLayout(id) {
            openConfirm(id)
            keyClick(Qt.Key_Down)
            verify(layoutRow().activeFocus, "on the Button layout in games row")
            tryCompare(GameControls, "loadState", "ok")
            return layoutRow()
        }

        function test_the_games_note_of_a_nintendo_pad_follows_the_layout() {
            const row = openLayout(pro)
            compare(row.currentLabel, "By position")
            compare(row.label, "Button layout in games")
            compare(pageFind("confirmNoteAccept").shown, "A", "menus: the right button, printed A")
            compare(pageFind("confirmNoteBack").shown, "B")
            compare(pageFind("gamesNoteA").shown, "B", "games: the bottom button, printed B, is A")
            compare(pageFind("gamesNoteB").shown, "A")
            compare(pageFind("gamesNote").sentence, "Games see B as A and A as B, unlike menus.")
            verify(row.Accessible.name.endsWith("By position. Games see B as A and A as B, unlike menus."), row.Accessible.name)
            keyClick(Qt.Key_Right)
            compare(row.currentLabel, "Nintendo labels")
            compare(GameControls.layout, "nintendo")
            compare(pageFind("gamesNoteA").shown, "A")
            compare(pageFind("gamesNoteB").shown, "B")
            compare(pageFind("gamesNote").sentence, "Games see A as A and B as B.")
            verify(row.Accessible.name.endsWith("Nintendo labels. Games see A as A and B as B."), row.Accessible.name)
            verify(row.activeFocus, "the row keeps the focus")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "settings")
        }

        function test_the_games_note_of_other_pads() {
            openLayout(xbox)
            compare(pageFind("gamesNoteA").shown, "A")
            compare(pageFind("gamesNoteB").shown, "B")
            compare(pageFind("gamesNote").sentence, "Games see A as A and B as B.", "Xbox, by position: same as menus")
            closeController(xbox)
            reopenConfirm(ds)
            keyClick(Qt.Key_Left)                        // Confirm in menus: Right
            tryCompare(pageFind("confirmNoteAccept"), "shape", "circle")
            keyClick(Qt.Key_Down)
            tryCompare(GameControls, "loadState", "ok")
            compare(pageFind("gamesNoteA").shape, "cross")
            compare(pageFind("gamesNoteB").shape, "circle")
            compare(pageFind("gamesNote").sentence, "Games see Cross as A and Circle as B, unlike menus.")
            // Nintendo labels swap them: Circle is A, and Right confirms: as menus.
            keyClick(Qt.Key_Right)
            compare(pageFind("gamesNoteA").shape, "circle")
            compare(pageFind("gamesNote").sentence, "Games see Circle as A and Cross as B.")
        }

        function test_a_remapped_away_button_hides_the_games_note() {
            openLayout(ds)
            verify(pageFind("gamesNote").visible)
            verify(GameControls.setTarget("south", "none"))
            verify(!pageFind("gamesNote").visible, "south gives nothing")
            verify(GameControls.setTarget("east", "none"))
            verify(!pageFind("gamesNote").visible, "south and east give nothing")
            verify(layoutRow().visible, "the row stays")
            verify(!layoutRow().Accessible.name.includes("Games see"), layoutRow().Accessible.name)
        }

        function test_a_swapped_remap_is_followed() {
            openLayout(ds)
            verify(GameControls.setTarget("south", "east"))
            verify(GameControls.setTarget("east", "south"))
            compare(pageFind("gamesNoteA").shape, "circle", "Circle now reaches A")
            compare(pageFind("gamesNoteB").shape, "cross")
        }

        function test_a_refused_layout_goes_back_and_toasts() {
            const row = openLayout(pro)
            Input.mockSetProfileStatus("ValidateProfile", "invalid")
            keyClick(Qt.Key_Right)
            tryVerify(() => toastTexts().includes("Could not save the change / Try again."), 2000, toastTexts().join(" | "))
            tryCompare(row, "currentLabel", "By position")
            compare(GameControls.layout, "standard")
            verify(row.activeFocus, "focus stays on the row")
            Input.mockSetProfileStatus("ValidateProfile", "ok")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "settings")
        }

        function test_the_unreadable_profiles_dim_the_layout_row() {
            openController(ds)
            verify(layoutRow().visible)
            Input.mockFail(true)
            Input.mockRestart()
            tryVerify(() => pageFind("rowGamesLayoutUnavailable").visible, 2000)
            verify(!layoutRow().visible)
            verify(!pageFind("gamesNote").visible, "no note without the row")
            const dimmed = pageFind("rowGamesLayoutUnavailable")
            compare(dimmed.label, "Button layout in games")
            compare(dimmed.value, "Not available")
            verify(dimmed.dimmed)
            for (let i = 0; i < 4 && !dimmed.activeFocus; ++i)
                keyClick(Qt.Key_Down)
            verify(dimmed.activeFocus, "the dimmed row takes the focus")
            keyClick(Qt.Key_Return)
            tryVerify(() => toastTexts().some(t => t === "Button layout in games: Not available / "), 2000, toastTexts().join(" | "))
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "settings")
            Input.mockFail(false)
            Input.mockRestart()
        }

        // ---- screenshots --------------------------------------------------------------------------------------------

        function settle() {
            wait(600)
            grabImage(tc.shell)                          // the first grab lays the pane out
            wait(400)
        }

        function shots(dir, lang) {
            openPane()
            settle()
            grabImage(tc.shell).save(dir + "27-settings-controllers-" + lang + ".png")
            verify(padRow(ds).activeFocus)
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "controller")
            tryVerify(() => find("cap_buttons") !== null, 2000)
            settle()
            grabImage(tc.shell).save(dir + "27-controller-page-" + lang + ".png")
            // Confirm in menus on this pad's page (RUY-603): Right on a PlayStation pad, Circle confirms.
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            verify(confirmRow().activeFocus)
            settle()
            grabImage(tc.shell).save(dir + "40-confirm-button-" + lang + ".png")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Right)
            tryVerify(() => Input.mockConfirmButton("p2", ds) === "east", 2000)
            settle()
            grabImage(tc.shell).save(dir + "40-confirm-button-right-playstation-" + lang + ".png")
            keyClick(Qt.Key_Left)
            keyClick(Qt.Key_Left)
            tryVerify(() => Input.mockConfirmButton("p2", ds) === "family", 2000)
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Up)
            verify(find("rowButtonTest").activeFocus)
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "buttonTest")
            tryVerify(() => Input.mockTestRunning(ds), 2000)
            settle()
            grabImage(tc.shell).save(dir + "27-button-test-idle-" + lang + ".png")
            Input.mockTestInput(ds, "south", 1, "raw:pad:1:304")
            Input.mockTestInput(ds, "east", 1, "raw:pad:1:305")
            Input.mockTestInput(ds, "east", 0, "raw:pad:1:305")
            Input.mockTestInput(ds, "l1", 1, "raw:pad:1:310")
            Input.mockTestInput(ds, "l1", 0, "raw:pad:1:310")
            Input.mockTestInput(ds, "left_x", -1204, "raw:pad:3:0")
            Input.mockTestInput(ds, "left_y", 18090, "raw:pad:3:1")
            Input.mockTestInput(ds, "right_trigger", 24250, "raw:pad:3:5")
            Input.mockTestInput(ds, "south", 1, "raw:pad:1:304")
            settle()
            keyClick(Qt.Key_Escape)                      // one Back press: the message asks for the second
            wait(300)
            verify(find("testMessage").text.startsWith(lang === "en" ? "Press Circle again" : "Çıkmak için Daire"))
            grabImage(tc.shell).save(dir + "27-button-test-pressed-" + lang + ".png")
            tryVerify(() => !find("page_buttonTest").awaitingSecondBack, 3000)
            keyClick(Qt.Key_Escape)                      // the wait for the second press is over: two presses
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "controller")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "settings")
            for (const id of [ds, xbox, pro])
                Input.mockRemoveDevice(id)
            tryVerify(() => find("rowPadsNone") !== null && find("rowPadsNone").visible, 2000)
            settle()
            grabImage(tc.shell).save(dir + "27-settings-controllers-empty-" + lang + ".png")
            Input.mockListFail(true)
            Input.refreshDevices()
            tryVerify(() => find("rowPadsFailed").visible, 2000)
            settle()
            grabImage(tc.shell).save(dir + "27-settings-controllers-error-" + lang + ".png")
            Input.mockListFail(false)
        }

        function padActionsShots(dir, lang, w, h, withDialog) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const tag = lang + (h === 720 ? "-720p" : "")
            host.width = w
            host.height = h
            DeviceSettings.language = lang
            addMatchedPad()
            wait(800)
            openController(tc.wc)
            tryVerify(() => page("rowPadRename").visible, 2000)
            page("rowPadRename").forceActiveFocus()
            settle()
            if (!withDialog) {
                grabImage(tc.shell).save(dir + "51-pad-rename-forget-" + tag + ".png")
                return
            }
            page("rowPadForget").forceActiveFocus()
            keyClick(Qt.Key_Return)
            tryVerify(() => find("btForgetConfirm") !== null && find("btForgetConfirm").shown, 2000)
            verify(findChild(find("btForgetConfirm"), "powerCancel").activeFocus)
            settle()
            grabImage(tc.shell).save(dir + "51-pad-forget-confirm-" + tag + ".png")
        }

        function test_zz_screenshots_pad_actions() { padActionsShots(shotsDir + "/", "en", 1920, 1080, false) }
        function test_zz_screenshots_pad_actions_tr() { padActionsShots(shotsDir + "/", "tr", 1920, 1080, false) }
        function test_zz_screenshots_pad_forget() { padActionsShots(shotsDir + "/", "en", 1920, 1080, true) }
        function test_zz_screenshots_pad_forget_720p_tr() { padActionsShots(shotsDir + "/", "tr", 1280, 720, true) }

        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            shots(shotsDir + "/", "en")
        }

        function test_zz_screenshots_tr() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            DeviceSettings.language = "tr"
            shots(shotsDir + "/", "tr")
        }

        // RUY-500: the controller page with Button layout in games and its note: the Wii U Pro and the
        // DualSense, default and with the focus on the row, and the row unavailable.
        function gamesLayoutShots(dir, lang, w, h) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const tag = lang + (h === 720 ? "-720p" : "")
            host.width = w
            host.height = h
            DeviceSettings.language = lang
            openConfirm(pro)
            settle()
            grabImage(tc.shell).save(dir + "50-games-layout-wiiu-default-" + tag + ".png")
            keyClick(Qt.Key_Down)
            verify(layoutRow().activeFocus)
            settle()
            grabImage(tc.shell).save(dir + "50-games-layout-wiiu-focus-" + tag + ".png")
            keyClick(Qt.Key_Right)
            settle()
            grabImage(tc.shell).save(dir + "50-games-layout-wiiu-nintendo-" + tag + ".png")
            closeController(pro)
            reopenConfirm(ds)
            keyClick(Qt.Key_Left)                        // Confirm in menus: Right
            keyClick(Qt.Key_Down)
            verify(layoutRow().activeFocus)
            settle()
            grabImage(tc.shell).save(dir + "50-games-layout-dualsense-focus-" + tag + ".png")
            Input.mockFail(true)
            Input.mockRestart()
            tryVerify(() => pageFind("rowGamesLayoutUnavailable").visible, 2000)
            settle()
            grabImage(tc.shell).save(dir + "50-games-layout-unavailable-" + tag + ".png")
            Input.mockFail(false)
            Input.mockRestart()
        }
        function test_zz_screenshots_games_layout() { gamesLayoutShots(shotsDir + "/", "en", 1920, 1080) }
        function test_zz_screenshots_games_layout_tr() { gamesLayoutShots(shotsDir + "/", "tr", 1920, 1080) }
        function test_zz_screenshots_games_layout_720p() { gamesLayoutShots(shotsDir + "/", "en", 1280, 720) }
        function test_zz_screenshots_games_layout_720p_tr() { gamesLayoutShots(shotsDir + "/", "tr", 1280, 720) }

        // The Button test of one pad with a few inputs pressed, for the layout shots (RUY-486).
        function layoutShot(dir, device, name, inputs, lang) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            DeviceSettings.language = lang || "en"
            if (device.id !== ds && device.id !== xbox && device.id !== pro)
                addPad(device)
            openTest(device.id)
            for (const i of inputs) {
                Input.mockTestInput(device.id, i, 1, "raw:pad:1:0")
                Input.mockTestInput(device.id, i, 0, "raw:pad:1:0")
            }
            for (const i of inputs.slice(0, 3))
                Input.mockTestInput(device.id, i, 1, "raw:pad:1:0")
            settle()
            grabImage(tc.shell).save(dir + "27-button-test-layout-" + name + "-" + (lang || "en") + ".png")
        }

        function test_zz_screenshots_layout_playstation() { layoutShot(shotsDir + "/", { id: ds }, "playstation", ["select", "dpad_left", "l3", "guide"]) }
        function test_zz_screenshots_layout_xbox() { layoutShot(shotsDir + "/", { id: xbox }, "xbox", ["start", "dpad_down", "r3", "guide"]) }
        // RUY-1165: the printed names (Create, Options, View, Menu) stay as printed in Turkish.
        function test_zz_screenshots_layout_playstation_tr() { layoutShot(shotsDir + "/", { id: ds }, "playstation", ["select", "dpad_left", "l3", "guide"], "tr") }
        function test_zz_screenshots_layout_xbox_tr() { layoutShot(shotsDir + "/", { id: xbox }, "xbox", ["start", "dpad_down", "r3", "guide"], "tr") }
        function test_zz_screenshots_layout_nintendo() { layoutShot(shotsDir + "/", { id: pro }, "nintendo", ["select", "dpad_right", "l3", "guide"]) }
        function test_zz_screenshots_layout_wiiu() {
            layoutShot(shotsDir + "/", { id: "bluetooth-057e-0330-c1d2e3f4a5b6", name: "Nintendo Wii Remote Pro Controller", family: "nintendo",
                         layout: "nintendo-wiiu", connection: "bluetooth", battery: 80 }, "nintendo-wiiu", ["select", "start", "dpad_up", "r3", "guide"])
        }
        function test_zz_screenshots_layout_generic() {
            layoutShot(shotsDir + "/", { id: "usb-2dc8-3106-aabbccddeeff", name: "8BitDo Pro 2", family: "generic", connection: "usb", battery: -1 },
                       "generic", ["select", "start", "dpad_down", "l3", "guide"])
        }

        function test_zz_screenshots_720p() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            host.width = 1280
            host.height = 720
            openController(ds)
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "buttonTest")
            Input.mockTestInput(ds, "north", 1, "raw:pad:1:307")
            settle()
            grabImage(tc.shell).save(shotsDir + "/27-button-test-720p-en.png")
            openPaneShot720(shotsDir + "/")
        }

        // RUY-502: the Button test's readings (In menus, In games) in Turkish at 720p, the tightest fit.
        function test_zz_screenshots_720p_tr() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            host.width = 1280
            host.height = 720
            DeviceSettings.language = "tr"
            openController(ds)
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "buttonTest")
            Input.mockTestInput(ds, "start", 1, "raw:pad:1:307")
            settle()
            grabImage(tc.shell).save(shotsDir + "/27-button-test-720p-tr.png")
        }

        // RUY-512: the pane's rows in the light theme (the facts, the page rows and the choice arrows read against it).
        function test_zz_screenshots_daylight() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            DeviceSettings.theme = "daylight"
            host.width = 1280
            host.height = 720
            openPane()
            settle()
            grabImage(tc.shell).save(shotsDir + "/27-settings-controllers-720p-daylight.png")
        }

        function openPaneShot720(dir) {
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "controller")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "settings")
            settle()
            grabImage(tc.shell).save(dir + "27-settings-controllers-720p-en.png")
        }
    }
}
