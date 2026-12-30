import QtQuick
import QtTest
import RuyaShell
import "SettingsNav.js" as SettingsNav

// Controls in games (RUY-465, 06 §7, RUY-42's design comment): the page from Settings > Controllers
// and from a controller page, Remap buttons with the capture dialog, the stick editor, export to and
// import from a USB drive, Reset; against the Input mock's three pads and profiles and the Storage
// mock's stick. Signs in as "Ada" (p2, no PIN). Each test resets the pads, the profiles and the drives.
Item {
    id: host
    width: 1920
    height: 1080

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    SignalSpy { id: effectiveSpy; target: Input; signalName: "effectiveProfileFetched" }

    TestCase {
        id: tc
        name: "ControlsInGames"
        when: windowShown

        property Shell shell: null

        readonly property string ds: "bluetooth-054c-0ce6-3f2a9c41d0b7"
        readonly property string xbox: "usb-045e-0b12-8e01c2d4a9f3"
        readonly property string pro: "bluetooth-057e-2009-b7c0e1f2a3d4"
        // The DualSense's own profile (RUY-545: an edit on its page makes it).
        readonly property string dsOwn: "controls-device-" + ds

        function find(name) { return findChild(tc.shell, name) }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            host.width = 1920
            host.height = 1080
            DeviceSettings.language = "en"
            Input.mockFail(false)
            Input.mockResetDevices()
            Input.mockActiveInput("", "")                // no last input yet: the capture hint is the pad's
            Input.mockResetProfiles()
            Input.mockClearProfileCalls()
            Storage.mockReset()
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
            DeviceSettings.overscan = 0.05
            Display.setUiScale(100)
            Input.mockFail(false)
            IdleClock.reset()
            clearToasts()
            Input.mockHoldSaves(false)
            Input.mockHoldGets(false)
            Input.mockResetProfiles()
            DeviceSettings.language = "en"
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
        function hasToast(text) {
            return toastTexts().indexOf(text) >= 0
        }

        function calls(method) {
            return Input.mockProfileCalls().filter(c => c.method === method)
        }

        function hintVerbs() {
            return tc.shell.hintList.map(h => (h.action ?? h.actions.join("_")) + " " + h.text).join("|")
        }

        function plugStick() {
            Storage.mockPlugStick()
            tryVerify(() => Storage.volumes.some(v => v.id === "vol-stick" && v.mounted))
        }

        // Settings on Controllers, the focus on its Controls in games row.
        function openPaneOnControls() {
            SettingsNav.openPane(tc, "controllers")
            for (let i = 0; i < 6 && !find("rowControlsInGames").activeFocus; ++i)
                keyClick(Qt.Key_Down)
            verify(find("rowControlsInGames").activeFocus, "on Controls in games")
        }

        // The page, opened from Settings > Controllers; the focus on Applies to.
        function openControls() {
            openPaneOnControls()
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "controls")
            tryVerify(() => find("rowAppliesTo") !== null && find("rowAppliesTo").activeFocus, 2000, "focus enters on row 1")
            tryCompare(GameControls, "loadState", "ok")
        }

        // Down on the page's pane until `name` has the focus.
        function focusRow(pane, name) {
            const rows = find(pane).focusableRows()
            const at = rows.findIndex(r => r.objectName === name)
            verify(at >= 0, name + " is a focusable row of " + pane)
            for (let i = 0; i < rows.length && !find(name).activeFocus; ++i)
                keyClick(rows.findIndex(r => r.activeFocus) < at ? Qt.Key_Down : Qt.Key_Up)
            verify(find(name).activeFocus, name + " has the focus")
        }

        function openRemap() {
            openControls()
            focusRow("controlsBody", "rowRemap")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "controlsRemap")
            tryVerify(() => find("remap_south") !== null && find("remap_south").activeFocus, 2000, "focus on the first button")
        }

        function openCapture(source) {
            focusRow("remapBody", "remap_" + source)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("remapCapture") !== null && find("remapCapture").shown && find("remapCapture").activeFocus,
                      2000, "the capture dialog takes the keys")
            tryVerify(() => Input.mockTestRunning(ds), 2000, "it reads the pad's stream")
        }

        function openStick(side) {
            openControls()
            focusRow("controlsBody", side === "right" ? "rowRightStick" : "rowLeftStick")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "controlsStick")
            tryVerify(() => find("rowInner") !== null && find("rowInner").activeFocus, 2000, "focus on Inner dead zone")
        }

        // The profile the last SaveProfile carried.
        function lastSaved() {
            const saves = calls("SaveProfile")
            verify(saves.length > 0, "a save reached the service")
            return JSON.parse(saves[saves.length - 1].args.json)
        }

        function rowNames(pane) {
            return find(pane).focusableRows().map(r => r.objectName)
        }

        // ---- the entries and the page --------------------------------------------------------------------------

        // RUY-513: the kinds of the page's rows, and the hints they now give by themselves.
        function test_row_kinds_and_hints() {
            openControls()
            const kinds = { rowRemap: "page", rowLeftStick: "page", rowRightStick: "page", rowExport: "action",
                            rowImport: "action", rowReset: "action", rowNoDrive: "info" }
            for (const name in kinds)
                compare(find(name).kind, kinds[name], name)
            compare(hintVerbs(), "left_right Change|accept Next|back Back", "a choice")
            focusRow("controlsBody", "rowRemap")
            compare(hintVerbs(), "accept Open|back Back")
            focusRow("controlsBody", "rowReset")
            compare(hintVerbs(), "accept Select|back Back")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "settings")
        }

        function test_the_stick_pages_reset_row_is_an_action_with_the_default_hints() {
            openStick("left")
            compare(find("rowResetStick").kind, "action")
            compare(hintVerbs(), "left_right Adjust|back Back", "a slider")
            focusRow("stickBody", "rowResetStick")
            compare(hintVerbs(), "accept Select|back Back")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "controls")
        }

        function test_the_settings_row_opens_the_page_and_back_returns() {
            openPaneOnControls()
            compare(find("paneControllers").focusableRows().map(r => r.objectName),
                    ["pad_" + ds, "pad_" + pro, "pad_" + xbox, "rowControlsInGames", "rowPadsPair"],
                    "after the pads, before Pair (the Confirm button is on each controller page, RUY-603)")
            tryCompare(find("rowControlsInGames"), "value", "Default")
            compare(hintVerbs(), "accept Open|back Back")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "controls")
            tryVerify(() => find("rowAppliesTo").activeFocus, 2000, "focus enters on Applies to")
            compare(find("page_controls").title, "Controls in games")
            compare(hintVerbs(), "left_right Change|accept Next|back Back")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "settings")
            tryVerify(() => find("rowControlsInGames").activeFocus, 2000, "Back lands on the row that opened it")
        }

        function test_the_controller_page_row_opens_the_page_for_that_pad() {
            tc.shell.openPage("controller", { id: pro })
            tryCompare(tc.shell, "currentPage", "controller")
            tryVerify(() => find("rowButtonTest").activeFocus, 2000)
            keyClick(Qt.Key_Down)
            const row = findChild(find("page_controller"), "rowControlsInGames")
            verify(row && row.activeFocus, "Controls in games follows Button test")
            compare(row.value, "Default")
            compare(hintVerbs(), "accept Open|back Back")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "controls")
            tryVerify(() => find("rowAppliesTo").activeFocus, 2000)
            compare(find("controlsGlyph").name, DeviceIcons.iconFor("controller", "nintendo"), "the Pro Controller's glyph")
            compare(find("rowAppliesTo").options.map(o => o.label),
                    ["All controllers", "Nintendo controllers", "This Pro Controller"])
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "controller")
            tryVerify(() => row.activeFocus, 2000, "back on the controller page's row")
        }

        function test_the_main_rows_and_their_values() {
            openControls()
            compare(rowNames("controlsBody"), ["rowAppliesTo", "rowLayout", "rowRemap", "rowLeftStick", "rowRightStick",
                                               "rowReset"], "no drive: no Export and Import")
            verify(find("rowNoDrive").visible && !find("rowNoDrive").enabled, "the unavailable line, without focus")
            compare(find("rowNoDrive").label, "Plug in a USB drive first.")
            compare(find("controlsGamesOnly").text, "Changes here reach games only. Menus keep their buttons.")
            compare(find("controlsProfileName").text, "Profile: Ada")
            compare(find("controlsGlyph").name, DeviceIcons.iconFor("controller", "playstation"), "the first pad: the DualSense")
            compare(find("rowAppliesTo").currentLabel, "All controllers")
            compare(find("rowAppliesTo").options.map(o => o.label), ["All controllers", "PlayStation controllers", "This DualSense"])
            compare(find("rowLayout").currentLabel, "By position")
            compare(find("rowRemap").value, "Default")
            compare(find("rowLeftStick").value, "Default")
            compare(find("rowRightStick").value, "Default")
            plugStick()
            tryVerify(() => find("rowExport").visible && find("rowImport").visible && !find("rowNoDrive").visible)
            compare(find("rowExport").value, "Ruya Stick", "the drive's label")
            compare(rowNames("controlsBody"), ["rowAppliesTo", "rowLayout", "rowRemap", "rowLeftStick", "rowRightStick",
                                               "rowExport", "rowImport", "rowReset"])
            focusRow("controlsBody", "rowRemap")
            compare(hintVerbs(), "accept Open|back Back")
            focusRow("controlsBody", "rowExport")
            compare(hintVerbs(), "accept Select|back Back")
            focusRow("controlsBody", "rowReset")
            compare(hintVerbs(), "accept Select|back Back")
            keyClick(Qt.Key_Left)
            tryCompare(tc.shell, "currentPage", "settings")
            tryVerify(() => find("rowControlsInGames").activeFocus, 2000, "Left leaves the page too")
        }

        // RUY-502: what the virtual pad sends for an input, in Xbox names, after the layout and remaps.
        function test_what_games_get_for_an_input_follows_the_layout_and_remaps() {
            openControls()
            compare(GameControls.gameInput("south"), "A")
            compare(GameControls.gameInput("l1"), "LB")
            compare(GameControls.gameInput("right_trigger"), "RT")
            compare(GameControls.gameInput("start"), "Menu")
            compare(GameControls.gameInput("left_y"), "Left stick")
            compare(GameControls.gameInput("guide"), "", "Guide never reaches a game")
            verify(GameControls.setTarget("north", "none"))
            compare(GameControls.gameInput("north"), "Nothing")
            verify(GameControls.setTarget("l3", "r3"))
            compare(GameControls.gameInput("l3"), "Right stick click")
            focusRow("controlsBody", "rowLayout")
            keyClick(Qt.Key_Right)
            tryCompare(GameControls, "layout", "nintendo")
            compare(GameControls.gameInput("south"), "B", "the Nintendo layout swaps the face buttons")
            compare(GameControls.gameInput("east"), "A")
        }

        function test_the_nintendo_layout_is_saved_and_shown() {
            openControls()
            focusRow("controlsBody", "rowLayout")
            keyClick(Qt.Key_Right)
            compare(find("rowLayout").currentLabel, "Nintendo labels", "shown at once")
            tryVerify(() => calls("AssignProfile").length === 1, 2000, "saved and assigned")
            compare(calls("ValidateProfile").length, 1, "validated first")
            const saved = lastSaved()
            compare(saved.inherits, "nintendo")
            // RUY-545: nothing applied to the DualSense, so the edit is a profile of its own.
            compare(saved.id, dsOwn)
            compare(saved.match, { device: ds })
            compare(saved.scope, { type: "global" })
            compare(calls("AssignProfile")[0].args, { profile: "p2", scope: "global", scope_id: "device:" + ds, profile_id: dsOwn })
            compare(find("rowAppliesTo").currentLabel, "This DualSense", "Applies to says whose it is")
            tryVerify(() => GameControls.changed, 2000, "the service says the controls changed")
            verify(find("rowLayout").activeFocus, "the row keeps the focus")
            compare(find("rowRemap").value, "Default", "a layout is not a remap")
            keyClick(Qt.Key_Return)                      // Accept is Next
            compare(find("rowLayout").currentLabel, "By position")
            tryVerify(() => calls("SaveProfile").length === 2, 2000)
            verify(lastSaved().inherits === undefined, "Standard inherits the default")
            tryVerify(() => !GameControls.changed, 2000)
            keyClick(Qt.Key_Right)
            tryVerify(() => calls("SaveProfile").length === 3 && GameControls.changed, 2000)
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "settings")
            tryCompare(find("rowControlsInGames"), "value", "Changed")
        }

        // RUY-545: each choice saves the pad's settings under that slot's id and assigns that slot;
        // a wider one also empties the pad's narrower slots, so the pad takes it.
        function test_applies_to_limits_the_profile() {
            openControls()
            keyClick(Qt.Key_Right)
            compare(find("rowAppliesTo").currentLabel, "PlayStation controllers")
            tryVerify(() => calls("AssignProfile").length === 1, 2000)
            compare(lastSaved().match, { family: "playstation" })
            compare(lastSaved().id, "controls-family-playstation")
            compare(calls("AssignProfile")[0].args.scope_id, "family:playstation")
            keyClick(Qt.Key_Right)
            compare(find("rowAppliesTo").currentLabel, "This DualSense")
            tryVerify(() => calls("SaveProfile").length === 2, 2000)
            compare(lastSaved().match, { device: ds })
            compare(lastSaved().id, dsOwn)
            tryVerify(() => calls("AssignProfile").length === 2, 2000)
            compare(calls("AssignProfile")[1].args.scope_id, "device:" + ds, "a narrower slot empties nothing")
            keyClick(Qt.Key_Right)                       // wraps
            compare(find("rowAppliesTo").currentLabel, "All controllers")
            tryVerify(() => calls("SaveProfile").length === 3, 2000)
            verify(lastSaved().match === undefined, "all controllers: no match")
            compare(lastSaved().id, "controls-all")
            tryVerify(() => calls("AssignProfile").length === 5, 2000)
            compare(calls("AssignProfile").slice(2).map(c => c.args.scope_id + "=" + c.args.profile_id),
                    ["=controls-all", "device:" + ds + "=", "family:playstation="])
            tryCompare(find("rowAppliesTo"), "currentLabel", "All controllers")
            verify(find("rowAppliesTo").activeFocus)
        }

        // The pad's own profile stays stored when its slot is emptied: the next change of that profile puts
        // it in force again (RUY-2452).
        function emptiedOwnSlot() {
            openControls()
            GameControls.setAppliesTo("device:" + ds)
            tryVerify(() => !GameControls.busy && GameControls.appliesTo === "device", 3000)
            GameControls.setAppliesTo("all")
            tryVerify(() => !GameControls.busy && GameControls.appliesTo === "all", 3000)
            compare(chainOf(ds)[0], "controls-all")
        }
        function test_this_pad_after_all_controllers_counts_again() {
            emptiedOwnSlot()
            GameControls.setAppliesTo("device:" + ds)
            tryVerify(() => !GameControls.busy, 3000)
            compare(chainOf(ds)[0], dsOwn)
            tryCompare(find("rowAppliesTo"), "currentLabel", "This DualSense")
        }
        function test_the_pairing_layout_counts_after_the_own_slot_was_emptied() {
            emptiedOwnSlot()
            verify(GameControls.setOwnLayout("nintendo"))
            tryVerify(() => !GameControls.busy, 3000)
            compare(chainOf(ds).slice(0, 2), [dsOwn, "nintendo"])
        }

        // What the service would apply to a pad: its chain, most specific first.
        function chainOf(device) {
            const before = effectiveSpy.count
            Input.getEffectiveProfile("p2", device, "", "")
            tryCompare(effectiveSpy, "count", before + 1)
            const a = effectiveSpy.signalArguments[before]
            compare(a[4], "ok")
            return a[6]
        }

        // A controller page's Controls in games row, with the focus on it.
        function openControllerRow(id) {
            tc.shell.openPage("controller", { id: id })
            tryCompare(tc.shell, "currentPage", "controller")
            tryVerify(() => find("rowButtonTest").activeFocus, 2000)
            keyClick(Qt.Key_Down)
            const row = findChild(find("page_controller"), "rowControlsInGames")
            verify(row && row.activeFocus, "on Controls in games")
            return row
        }

        // From a controller page's row onto that pad's Controls in games page.
        function openControlsFrom(row) {
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "controls")
            tryVerify(() => find("rowAppliesTo") !== null && find("rowAppliesTo").activeFocus, 2000, "focus on Applies to")
            tryCompare(GameControls, "loadState", "ok")
        }

        // RUY-538 / RUY-545: with two pads, a change on one pad's page reaches only that pad, until
        // Applies to = All controllers gives it to the other one too.
        function test_a_change_on_one_pad_leaves_the_other() {
            // The DualSense's left stick: inner dead zone 8 % -> 9 %.
            let row = openControllerRow(ds)
            compare(row.value, "Default")
            openControlsFrom(row)
            compare(find("rowAppliesTo").currentLabel, "All controllers", "nothing applies yet")
            focusRow("controlsBody", "rowLeftStick")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "controlsStick")
            tryVerify(() => find("rowInner") !== null && find("rowInner").activeFocus, 2000)
            keyClick(Qt.Key_Right)
            tryVerify(() => calls("AssignProfile").length === 1, 2000, "saved and assigned once it rests")
            compare(lastSaved().id, dsOwn)
            compare(lastSaved().settings, { left_stick: { inner_deadzone: 0.09 } })
            compare(calls("AssignProfile")[0].args.scope_id, "device:" + ds)
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "controls")
            tryVerify(() => find("rowLeftStick").activeFocus, 2000, "Back lands on Left stick")
            tryCompare(find("rowLeftStick"), "value", "Changed")
            compare(find("rowAppliesTo").currentLabel, "This DualSense")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "controller")
            tryVerify(() => row.activeFocus, 2000, "back on the DualSense's row")
            tryCompare(row, "value", "Changed")
            compare(chainOf(ds), [dsOwn, "default"])
            compare(chainOf(pro), ["default"], "the Pro Controller's effective profile is unchanged")

            // The Pro Controller: Default on its controller page and on its Controls in games page.
            keyClick(Qt.Key_Escape)
            row = openControllerRow(pro)
            tryCompare(row, "value", "Default")
            openControlsFrom(row)
            compare(GameControls.pad.id, pro, "the page edits the Pro Controller")
            compare(find("rowLeftStick").value, "Default")
            compare(find("rowAppliesTo").currentLabel, "All controllers")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "controller")
            tryVerify(() => row.activeFocus, 2000)
            keyClick(Qt.Key_Escape)

            // Back on the DualSense: still Changed; Applies to = All controllers gives it to the Pro too.
            row = openControllerRow(ds)
            tryCompare(row, "value", "Changed")
            openControlsFrom(row)
            compare(find("rowLeftStick").value, "Changed")
            compare(find("rowAppliesTo").currentLabel, "This DualSense")
            const before = calls("AssignProfile").length
            keyClick(Qt.Key_Right)                       // wraps to All controllers
            compare(find("rowAppliesTo").currentLabel, "All controllers")
            tryVerify(() => calls("AssignProfile").length === before + 2, 2000, "assigned, and the pad's own slot emptied")
            compare(lastSaved().id, "controls-all")
            compare(lastSaved().settings, { left_stick: { inner_deadzone: 0.09 } }, "the DualSense's settings")
            verify(find("rowAppliesTo").activeFocus, "the row keeps the focus")
            tryVerify(() => chainOf(pro)[0] === "controls-all", 2000, "the Pro Controller now takes them")
            compare(chainOf(ds), ["controls-all", "default"])
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "controller")
            keyClick(Qt.Key_Escape)
            row = openControllerRow(pro)
            tryCompare(row, "value", "Changed")
            openControlsFrom(row)
            compare(find("rowLeftStick").value, "Changed")
            compare(find("rowAppliesTo").currentLabel, "All controllers")
            // An edit there now changes all controllers' profile in place (the page put it there).
            focusRow("controlsBody", "rowLayout")
            keyClick(Qt.Key_Right)
            tryVerify(() => calls("SaveProfile").length > 0 && lastSaved().inherits === "nintendo", 2000)
            compare(lastSaved().id, "controls-all")
            tryVerify(() => chainOf(ds)[1] === "nintendo", 2000, "the DualSense follows")
        }

        // Saves and assigns a profile through the mock before the pages open, and waits for it.
        function given(id, extra, slot, device) {
            Input.saveProfile("p2", profileText(id, extra))
            Input.assignProfile("p2", "global", slot, id)
            tryVerify(() => chainOf(device)[0] === id, 2000, id + " applies to " + device)
        }

        // A game's own profile (06 section 7.1) has the same slots: these pages show and clear only what
        // is for all games.
        function test_a_games_own_profile_is_not_the_one_for_all_games() {
            const item = "flatpak:org.example.Racer"
            Input.saveProfile("p2", profileText("racer", { scope: { type: "game", game_id: item }, match: { device: ds },
                                                           inherits: "nintendo" }))
            Input.assignProfile("p2", item, "device:" + ds, "racer")
            openControls()
            compare(chainOf(ds), ["default"])
            compare(find("rowAppliesTo").currentLabel, "All controllers")
            compare(find("rowLayout").currentLabel, "By position")
            focusRow("controlsBody", "rowAppliesTo")
            keyClick(Qt.Key_Right)
            tryVerify(() => chainOf(ds)[0] === "controls-family-playstation", 2000, "a wider slot than the game's")
            focusRow("controlsBody", "rowLayout")
            keyClick(Qt.Key_Right)
            tryVerify(() => chainOf(ds)[1] === "nintendo", 2000)
            verify(calls("AssignProfile").every(c => c.args.profile_id !== ""), "no slot is emptied")
        }

        // The saves that reached the service for one profile id, parsed.
        function savesOf(id) {
            return calls("SaveProfile").map(c => JSON.parse(c.args.json)).filter(p => p.id === id)
        }

        // Round 2: a pad's profile that arrives while another pad's change waits is the one shown
        // and edited (it was dropped and the next edit overwrote it), and both pads' changes are saved.
        function test_a_profile_that_arrives_during_another_pad_s_save_is_the_one_edited() {
            const proOwn = "controls-device-" + pro
            given(proOwn, { match: { device: pro }, settings: { left_stick: { inner_deadzone: 0.12 } } }, "device:" + pro, pro)
            Input.mockClearProfileCalls()
            openStick("left")                            // the DualSense (the first pad)
            keyClick(Qt.Key_Right)                       // a slider step: its save waits for the rest
            verify(GameControls.busy, "the DualSense's change waits")
            GameControls.show(pro)                       // the Pro Controller's page meanwhile
            tryVerify(() => GameControls.stored !== null && GameControls.stored.id === proOwn, 2000)
            verify(GameControls.busy, "its profile arrived while the other change still waited")
            compare(GameControls.stick("left").inner_deadzone, 0.12, "the Pro Controller's own value is shown")
            GameControls.setStick("left", "outer_deadzone", 0.05, false)
            tryVerify(() => savesOf(proOwn).length === 1, 3000, "the Pro Controller's change is saved")
            compare(savesOf(proOwn)[0].settings, { left_stick: { inner_deadzone: 0.12, outer_deadzone: 0.05 } },
                    "nothing of its own is lost")
            compare(savesOf(proOwn)[0].match, { device: pro })
            tryVerify(() => savesOf(dsOwn).length === 1, 3000, "the DualSense's waiting change is saved too")
            compare(savesOf(dsOwn)[0].settings, { left_stick: { inner_deadzone: 0.09 } })
            tryVerify(() => !GameControls.busy, 3000)
            compare(chainOf(ds)[0], dsOwn)
            compare(chainOf(pro)[0], proOwn)
        }

        // RUY-571: a refused save drops that pad's waiting change only; the other pad's is saved next.
        function test_a_refused_save_keeps_the_other_pads_waiting_change() {
            const proOwn = "controls-device-" + pro
            Input.mockClearProfileCalls()
            openStick("left")                            // the DualSense
            keyClick(Qt.Key_Right)
            verify(GameControls.busy, "the DualSense's change waits")
            Input.mockSetProfileStatusOnce("ValidateProfile", "invalid")    // the first save is refused
            GameControls.show(pro)
            GameControls.setStick("left", "outer_deadzone", 0.05, false)
            tryVerify(() => hasToast("Not saved for DualSense / Try again."), 3000, toastTexts().join("; "))
            verify(!hasToast("Could not save the change / Try again."), "the refused pad is named, not the shown one")
            tryVerify(() => savesOf(proOwn).length === 1, 3000, "the other pad's change is saved")
            tryVerify(() => !GameControls.busy, 3000)
            compare(savesOf(proOwn).length + savesOf(dsOwn).length, 1, "only the refused pad's change is lost")
        }

        // RUY-586: the shown pad's own refusal keeps the plain toast.
        function test_a_refused_save_of_the_shown_pad_keeps_the_plain_toast() {
            openStick("left")                            // the DualSense, shown
            Input.mockSetProfileStatusOnce("ValidateProfile", "invalid")
            GameControls.setStick("left", "outer_deadzone", 0.05, false)
            tryVerify(() => hasToast("Could not save the change / Try again."), 3000, toastTexts().join("; "))
            tryVerify(() => !GameControls.busy, 3000)
            compare(toastTexts().filter(t => t.indexOf(" for ") >= 0).length, 0, toastTexts().join("; "))
        }

        // RUY-595: an import drops the pad's waiting change (it would be saved after the import).
        function test_an_import_drops_the_pads_waiting_change() {
            plugStick()
            Storage.mockSetFile("vol-stick", "mine.json", profileText("mine", { inherits: "nintendo" }), 1731456000)
            openControls()
            GameControls.setStick("left", "inner_deadzone", 0.2, true)   // waits 300 ms
            verify(GameControls.busy, "the change waits")
            GameControls.importFrom("vol-stick", "mine.json")
            tryVerify(() => !GameControls.importing && !GameControls.busy, 3000)
            compare(savesOf(dsOwn).length, 1, "only the import is saved")
            compare(savesOf(dsOwn)[0].inherits, "nintendo")
            tryVerify(() => chainOf(ds)[0] === dsOwn, 2000)
        }

        // RUY-595: an import starts after the save in flight; a new edit waits behind the import.
        function test_an_import_waits_for_the_save_in_flight() {
            plugStick()
            Storage.mockSetFile("vol-stick", "mine.json", profileText("mine", { inherits: "nintendo" }), 1731456000)
            openControls()
            Input.mockHoldSaves(true)
            GameControls.setStick("left", "inner_deadzone", 0.2, false)
            tryCompare(GameControls, "phase", "save")
            GameControls.importFrom("vol-stick", "mine.json")
            verify(GameControls.pendingImport !== null, "the import waits")
            GameControls.setStick("left", "outer_deadzone", 0.05, false)   // behind the import
            verify(GameControls.busy)
            compare(calls("ValidateProfile").length, 1, "the import did not start")
            Input.mockHoldSaves(false)
            tryVerify(() => !GameControls.importing && !GameControls.busy, 3000)
            const saves = savesOf(dsOwn)
            compare(saves.length, 2, "the first edit and the import; the edit made meanwhile is dropped")
            compare(saves[0].inherits, undefined)
            compare(saves[1].inherits, "nintendo", "the import is what the service ends with")
            compare(saves[1].settings, undefined)
        }

        // RUY-595: while the import runs, the pad's new edit is held; an accepted import drops it.
        function test_an_edit_during_a_running_import_is_held_and_dropped_when_accepted() {
            plugStick()
            Storage.mockSetFile("vol-stick", "mine.json", profileText("mine", { inherits: "nintendo" }), 1731456000)
            openControls()
            Input.mockHoldSaves(true)
            GameControls.importFrom("vol-stick", "mine.json")
            compare(GameControls.phase, "", "no save in flight: the import runs at once")
            tryVerify(() => calls("SaveProfile").length === 1, 3000, "the import's save is held")
            const validates = calls("ValidateProfile").length
            GameControls.setStick("left", "outer_deadzone", 0.05, false)
            compare(GameControls.queue.length, 1, "the edit waits behind the import")
            compare(GameControls.phase, "", "and does not start")
            compare(calls("ValidateProfile").length, validates)
            Input.mockHoldSaves(false)
            tryVerify(() => !GameControls.importing && !GameControls.busy, 3000)
            compare(savesOf(dsOwn).length, 1, "only the import was saved")
            compare(savesOf(dsOwn)[0].inherits, "nintendo")
        }

        // RUY-595: after a refused import the held edit is saved as usual.
        function test_an_edit_during_a_refused_import_is_saved_after_it() {
            plugStick()
            Storage.mockSetFile("vol-stick", "bad.json", "not json at all", 1731456000)
            openControls()
            GameControls.importFrom("vol-stick", "bad.json")
            GameControls.setStick("left", "outer_deadzone", 0.05, false)
            compare(GameControls.queue.length, 1, "the edit waits behind the import")
            tryVerify(() => hasToast("That file can't be used / It isn't a RuyaOS controls file."), 3000, toastTexts().join("; "))
            tryVerify(() => savesOf(dsOwn).length === 1, 3000, "the edit is saved")
            tryVerify(() => !GameControls.busy, 3000)
        }

        function test_an_import_without_room_says_what_helps() {
            const full = "No room for more controls / Reset the controls of a game you no longer play, then try again."
            const big = "That file can't be used / It is too big for a controls file."
            plugStick()
            Storage.mockSetFile("vol-stick", "mine.json", profileText("mine", { inherits: "nintendo" }), 1731456000)
            openControls()
            for (const [status, toast] of [["full", full], ["too-large", big]]) {
                Input.mockSetProfileStatus("SaveProfile", status)
                GameControls.importFrom("vol-stick", "mine.json")
                tryVerify(() => hasToast(toast), 3000, toastTexts().join("; "))
                tryVerify(() => !GameControls.importing, 3000)
            }
            Input.mockSetProfileStatus("SaveProfile", "ok")
        }

        // RUY-595: an import on one pad's page leaves another pad's waiting change to be saved.
        function test_an_import_keeps_another_pads_waiting_change() {
            const proOwn = "controls-device-" + pro
            plugStick()
            Storage.mockSetFile("vol-stick", "mine.json", profileText("mine", { inherits: "nintendo" }), 1731456000)
            openControls()
            GameControls.show(pro)
            GameControls.setStick("left", "outer_deadzone", 0.05, true)    // the Pro Controller's change waits
            GameControls.show(ds)
            GameControls.importFrom("vol-stick", "mine.json")
            tryVerify(() => savesOf(proOwn).length === 1, 3000, "the other pad's change is saved")
            tryVerify(() => !GameControls.importing && !GameControls.busy, 3000)
            compare(savesOf(dsOwn).length, 1, "the DualSense has only the import")
            compare(savesOf(dsOwn)[0].inherits, "nintendo")
        }

        // RUY-596: a game-scope file with another pad's controls-device id is refused; that pad's profile stays.
        function test_an_import_may_not_take_another_pads_reserved_id() {
            const proOwn = "controls-device-" + pro
            plugStick()
            given(proOwn, { match: { device: pro }, settings: { left_stick: { inner_deadzone: 0.12 } } }, "device:" + pro, pro)
            Storage.mockSetFile("vol-stick", "steal.json",
                                profileText(proOwn, { scope: { type: "game", game_id: "quake" } }), 1731456000)
            openControls()
            const before = calls("SaveProfile").length
            GameControls.importFrom("vol-stick", "steal.json")
            tryVerify(() => hasToast("That file can't be used / It isn't a RuyaOS controls file."), 3000, toastTexts().join("; "))
            tryVerify(() => !GameControls.importing && !GameControls.busy, 3000)
            compare(calls("SaveProfile").length, before, "nothing was saved")
            compare(chainOf(pro)[0], proOwn, "the other pad keeps its profile")
        }

        // RUY-595: a new owner does not inherit the old one's import hold.
        function test_an_owner_change_ends_the_import_hold() {
            plugStick()
            Storage.mockSetFile("vol-stick", "mine.json", profileText("mine", { inherits: "nintendo" }), 1731456000)
            openControls()
            Input.mockHoldSaves(true)
            GameControls.importFrom("vol-stick", "mine.json")
            tryVerify(() => calls("SaveProfile").length === 1, 3000, "the import's save is held")
            verify(GameControls.importing)
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            verify(!GameControls.importing, "the hold ended with the owner")
            verify(GameControls.pendingImport === null)
        }

        // RUY-595: an export that waited for the save in flight still runs after the import that went first.
        function test_an_export_waiting_behind_an_import_still_runs() {
            plugStick()
            Storage.mockSetFile("vol-stick", "mine.json", profileText("mine", { inherits: "nintendo" }), 1731456000)
            given(dsOwn, { match: { device: ds } }, "device:" + ds, ds)
            openControls()
            tryVerify(() => GameControls.stored !== null, 2000)
            Input.mockHoldSaves(true)
            GameControls.setStick("left", "inner_deadzone", 0.2, false)
            tryCompare(GameControls, "phase", "save")
            GameControls.importFrom("vol-stick", "mine.json")
            GameControls.exportTo("vol-stick")
            compare(GameControls.exportVolume, "vol-stick", "the export waits")
            Input.mockHoldSaves(false)
            tryVerify(() => hasToast("Saved to the USB drive / " + Input.exportFileName("p2")), 4000, toastTexts().join("; "))
            tryVerify(() => !GameControls.importing && !GameControls.busy, 3000)
            compare(GameControls.exportVolume, "")
        }

        function confirmReset() {
            focusRow("controlsBody", "rowReset")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("controlsResetConfirm").shown, 2000)
            keyClick(Qt.Key_Right)
            verify(findChild(find("controlsResetConfirm"), "powerConfirm").activeFocus)
            keyClick(Qt.Key_Return)
            tryVerify(() => !find("controlsResetConfirm").shown, 2000)
            tryVerify(() => find("rowReset").activeFocus, 2000, "the focus returns to Reset")
        }

        // Reset with a changed profile for all controllers under the pad's own: the pad's own is saved
        // empty (deleting it would hand the pad all controllers' changes), the all slot stays.
        function test_reset_empties_the_own_profile_when_a_wider_one_would_apply() {
            given("controls-all", { inherits: "nintendo" }, "", xbox)
            given(dsOwn, { match: { device: ds }, settings: { left_stick: { inner_deadzone: 0.2 } } }, "device:" + ds, ds)
            Input.mockClearProfileCalls()
            openControls()
            compare(find("rowAppliesTo").currentLabel, "This DualSense")
            confirmReset()
            tryVerify(() => savesOf(dsOwn).length === 1, 2000)
            compare(calls("DeleteProfile").length, 0, "not deleted")
            const saved = savesOf(dsOwn)[0]
            compare(saved.match, { device: ds })
            verify(saved.settings === undefined && saved.inherits === undefined && saved.mappings === undefined,
                   "nothing in it: " + JSON.stringify(saved))
            tryVerify(() => !GameControls.changed, 2000, "the DualSense is back to the default")
            compare(chainOf(ds), [dsOwn, "default"])
            compare(chainOf(xbox), ["controls-all", "nintendo", "default"], "all controllers' profile stays")
            compare(find("rowLayout").currentLabel, "By position")
        }

        // Reset when what applies is an all-controllers profile the page did not put there (an
        // import): a copy for This <pad> with nothing in it, so the other pads keep the import.
        function test_reset_on_a_shared_import_makes_an_empty_copy_for_the_pad() {
            given("imported", { inherits: "nintendo" }, "", ds)
            Input.mockClearProfileCalls()
            openControls()
            compare(find("rowAppliesTo").currentLabel, "All controllers")
            compare(find("rowLayout").currentLabel, "Nintendo labels")
            confirmReset()
            tryVerify(() => calls("AssignProfile").length === 1, 2000)
            compare(calls("DeleteProfile").length, 0, "the import stays")
            compare(savesOf("imported").length, 0, "and is not rewritten")
            const saved = savesOf(dsOwn)[0]
            compare(saved.match, { device: ds })
            verify(saved.inherits === undefined && saved.settings === undefined, "nothing in it")
            compare(calls("AssignProfile")[0].args, { profile: "p2", scope: "global", scope_id: "device:" + ds, profile_id: dsOwn })
            tryVerify(() => !GameControls.changed, 2000)
            tryCompare(find("rowAppliesTo"), "currentLabel", "This DualSense")
            compare(chainOf(pro), ["imported", "nintendo", "default"], "the Pro Controller keeps the import")
        }

        // ---- Button layout in games on the controller page (RUY-500) ----------------------------------------------

        // The Pro Controller's page, the focus on its Button layout in games row.
        function openProLayout() {
            tc.shell.openPage("controller", { id: pro })
            tryCompare(tc.shell, "currentPage", "controller")
            tryVerify(() => find("rowButtonTest") !== null && find("rowButtonTest").activeFocus, 2000)
            const row = findChild(find("page_controller"), "rowGamesLayout")
            for (let i = 0; i < 4 && !row.activeFocus; ++i)
                keyClick(Qt.Key_Down)
            verify(row.activeFocus, "on Button layout in games")
            tryCompare(GameControls, "loadState", "ok")
            return row
        }

        // Item 5 (RUY-506): a layout chosen on the pad's page goes to the pad's own profile, never to
        // All controllers by default; and Controls in games shows the same value and the same note.
        function test_the_layout_of_the_controller_page_is_stored_for_that_pad() {
            const proOwn = "controls-device-" + pro
            const row = openProLayout()
            keyClick(Qt.Key_Right)
            compare(row.currentLabel, "Nintendo labels")
            tryVerify(() => calls("AssignProfile").length === 1, 2000, "saved and assigned")
            const saved = lastSaved()
            compare(saved.id, proOwn, "the Pro Controller's own profile")
            compare(saved.match, { device: pro })
            compare(saved.inherits, "nintendo")
            compare(calls("AssignProfile")[0].args.scope_id, "device:" + pro)
            compare(savesOf("controls-all").length, 0, "never All controllers")
            tryVerify(() => GameControls.changed, 2000)
            tc.shell.openPage("controller", { id: xbox })
            tryCompare(tc.shell, "currentPage", "controller")
            tryCompare(GameControls, "padId", xbox)
            tryCompare(GameControls, "layout", "standard")
            compare(findChild(find("page_controller"), "rowGamesLayout").currentLabel, "By position", "an Xbox pad is untouched")
            tc.shell.openPage("controller", { id: pro })
            tryCompare(GameControls, "padId", pro)
            tc.shell.openPage("controls", { id: pro })
            tryCompare(tc.shell, "currentPage", "controls")
            tryVerify(() => find("rowLayout") !== null && find("rowLayout").currentLabel === "Nintendo labels", 2000)
            compare(find("gamesNote").sentence, "Games see A as A and B as B.", "the same note on Controls in games")
        }

        function test_applies_to_all_sends_the_layout_to_all_controllers() {
            tc.shell.openPage("controls", { id: pro })
            tryCompare(tc.shell, "currentPage", "controls")
            tryVerify(() => find("rowAppliesTo") !== null && find("rowAppliesTo").activeFocus, 2000)
            tryCompare(GameControls, "loadState", "ok")
            GameControls.setAppliesTo("device:" + pro)
            tryVerify(() => !GameControls.busy && GameControls.appliesTo === "device", 3000)
            GameControls.setAppliesTo("all")
            tryVerify(() => !GameControls.busy && GameControls.appliesTo === "all", 3000)
            tryCompare(find("rowAppliesTo"), "currentLabel", "All controllers")
            Input.mockClearProfileCalls()
            tc.shell.openPage("controller", { id: pro })
            tryCompare(tc.shell, "currentPage", "controller")
            const row = findChild(find("page_controller"), "rowGamesLayout")
            for (let i = 0; i < 4 && !row.activeFocus; ++i)
                keyClick(Qt.Key_Down)
            tryCompare(GameControls, "appliesTo", "all")
            keyClick(Qt.Key_Right)
            tryVerify(() => calls("SaveProfile").length === 1, 2000)
            compare(lastSaved().id, "controls-all", "Applies to = All: the change goes to All controllers")
        }

        // ---- the window before the shown pad's GetProfile has answered (RUY-714) --------------------------------

        readonly property var inheritedRemap: [{ from: "west", to: { type: "button", code: "north" } }]

        // An imported all-controllers profile holds a remap (an edit copies it for the pad); a pad's page is open (Xbox, loaded), then the answer of the
        // next pad's GetProfile is held and its page opens.
        function holdProsProfile() {
            given("imported-all", { mappings: inheritedRemap }, "", pro)
            tryVerify(() => Input.confirmButtonsAvailable, 2000)
            GameControls.show(xbox)
            tryCompare(GameControls, "padId", xbox)
            tryVerify(() => GameControls.ready, 2000)
            chainOf(xbox)                                // a round trip: the answers still on their way have arrived
            Input.mockClearProfileCalls()
            Input.mockHoldGets(true)
            tc.shell.openPage("controller", { id: pro })
            tryCompare(tc.shell, "currentPage", "controller")
            tryCompare(GameControls, "padId", pro)
            tryVerify(() => calls("GetProfile").length > 0, 2000, "its GetProfile is on its way")
            verify(!GameControls.ready, "not ready before the answer")
            compare(GameControls.stored, null)
        }

        function test_a_layout_edit_waits_for_the_pads_profile_and_keeps_the_inherited_remaps() {
            holdProsProfile()
            tryVerify(() => find("rowButtonTest").activeFocus, 2000)
            const row = findChild(find("page_controller"), "rowGamesLayout")
            for (let i = 0; i < 4 && !row.activeFocus; ++i)
                keyClick(Qt.Key_Down)
            verify(row.activeFocus, "on Button layout in games")
            const before = row.value
            keyClick(Qt.Key_Right)
            wait(300)
            compare(calls("SaveProfile").length, 0, "nothing is saved before the answer")
            compare(row.value, before, "and the step is not shown (RUY-2499)")
            verify(!GameControls.busy)
            Input.mockHoldGets(false)
            tryVerify(() => GameControls.ready, 2000)
            keyClick(Qt.Key_Right)
            tryVerify(() => calls("SaveProfile").length >= 1 && lastSaved().inherits === "nintendo", 2000, "the edit works after the answer")
            compare(lastSaved().id, "controls-device-" + pro)
            compare(lastSaved().inherits, "nintendo")
            compare(lastSaved().mappings, inheritedRemap, "the inherited remaps are kept")
        }

        function test_an_edit_on_controls_in_games_waits_for_the_pads_profile() {
            holdProsProfile()
            tc.shell.openPage("controls", { id: pro })
            tryCompare(tc.shell, "currentPage", "controls")
            tryVerify(() => calls("GetProfile").length > 0, 2000)
            verify(!GameControls.ready)
            verify(!GameControls.setTarget("east", "south"), "a remap is not taken")
            GameControls.setStick("left", "inner_deadzone", 0.2, false)
            GameControls.setAppliesTo("device:" + pro)
            GameControls.resetAll()
            wait(300)
            compare(calls("SaveProfile").length, 0, "nothing is saved before the answer")
            compare(calls("DeleteProfile").length, 0)
            Input.mockHoldGets(false)
            tryVerify(() => GameControls.ready, 2000)
            verify(GameControls.setTarget("east", "south"))
            tryVerify(() => calls("SaveProfile").length === 1, 2000)
            compare(lastSaved().id, "controls-device-" + pro)
            compare(lastSaved().mappings.length, 2, "the inherited remap and the new one")
        }

        function test_the_layout_row_is_unavailable_while_another_pad_is_shown() {
            tc.shell.openPage("controller", { id: pro })
            tryCompare(tc.shell, "currentPage", "controller")
            tryCompare(GameControls, "padId", pro)
            tryVerify(() => GameControls.ready, 2000)
            const page = find("page_controller")
            tryVerify(() => Input.confirmButtonsAvailable, 2000)
            verify(page.layoutAvailable)
            GameControls.show(xbox)
            tryCompare(GameControls, "padId", xbox)
            verify(!page.layoutAvailable, "GameControls shows another pad")
            verify(findChild(page, "rowGamesLayoutUnavailable").visible)
            GameControls.show(pro)
            tryVerify(() => page.layoutAvailable, 2000)
        }

        // ---- remap -----------------------------------------------------------------------------------------------

        function test_the_remap_list_names_the_family_buttons() {
            openRemap()
            compare(rowNames("remapBody").map(n => n.slice(6)), GameControls.sources)
            compare(GameControls.sources, ["south", "east", "west", "north", "l1", "r1", "left_trigger", "right_trigger",
                                           "l3", "r3", "dpad_up", "dpad_down", "dpad_left", "dpad_right", "select", "start"])
            const south = find("remap_south")
            compare(south.label, "Cross")
            compare(south.glyphPosition, "south", "the button's position in the icon slot")
            compare(findChild(south, "rowGlyph").shape, "cross", "drawn as this PlayStation pad's own Cross (RUY-41)")
            verify(findChild(south, "rowGlyph").visible, "a ButtonGlyph in the icon slot")
            compare(south.targetName, "Cross", "every button as itself")
            verify(!south.changed)
            compare(find("remap_left_trigger").label, "L2")
            compare(find("remap_start").label, "Options")
            compare(hintVerbs(), "accept Change|back Back")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "controls")
            tryVerify(() => find("rowRemap").activeFocus, 2000, "Back lands on Remap buttons")
        }

        function test_a_capture_sets_the_target_and_the_row_keeps_the_focus() {
            openRemap()
            Input.mockKeyFrom("AT Translated Set 2 keyboard", Qt.Key_Down)     // a keyboard opened it
            tryCompare(Input, "activeFamily", "keyboard")
            openCapture("south")
            const dialog = find("remapCapture")
            compare(findChild(dialog, "remapCaptureTitle").text, "Press the new button for Cross")
            compare(findChild(dialog, "remapCaptureDetail").text, "Any button on the DualSense.")
            compare(findChild(dialog, "remapCaptureSource").height, 80, "the source glyph at 80 u")
            compare(hintVerbs(), "back Cancel")
            compare(tc.shell.hintList[0].family, "keyboard", "the keyboard's Esc: every pad button is captured")
            compare(findChild(find("hintBar"), "hint_back").children.filter(c => c.kind !== undefined)[0].shown, "Esc")
            compare(findChild(dialog, "remapCaptureSource").shape, "cross", "the source is this PlayStation pad's Cross (RUY-41)")
            keyClick(Qt.Key_Down)                        // navigation keys do nothing here
            verify(dialog.activeFocus && dialog.shown, "every key is taken")
            Input.mockTestInput(ds, "east", 1, "raw:pad:1:305")
            tryVerify(() => !dialog.shown, 2000, "the first press closes it")
            Input.mockTestInput(ds, "east", 0, "raw:pad:1:305")
            tryVerify(() => find("remap_south").activeFocus, 2000, "the row keeps the focus")
            compare(find("remap_south").targetName, "Circle", "updated in place")
            verify(find("remap_south").changed, "DemiBold")
            tryVerify(() => hasToast("Cross now acts as Circle / DualSense Wireless Controller"), 2000, toastTexts().join("; "))
            compare(lastSaved().mappings, [{ from: "south", to: { type: "button", code: "east" } }])
            tryVerify(() => !Input.mockTestRunning(ds), 2000, "the stream stops")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "controls")
            tryCompare(find("rowRemap"), "value", "1 changed")
        }

        // RUY-480: a pad has no Esc: the hint bar says how to cancel, in words, with no glyph.
        function test_capture_hint_follows_the_last_input() {
            openRemap()
            Input.mockActiveInput(ds, "playstation")
            tryCompare(Input, "activeFamily", "playstation")
            openCapture("south")
            compare(hintVerbs(), " Any button counts. Wait 5 seconds to cancel.")
            const sentence = findChild(find("hintBar"), "hint_text")
            verify(sentence !== null && sentence.visible, "the sentence is in the hint bar")
            compare(sentence.children.filter(c => c.kind !== undefined).length, 0, "no glyph")
            DeviceSettings.language = "tr"
            tryCompare(tc.shell.hintList[0], "text", "Her düğme sayılır. İptal için 5 saniye bekleyin.")
            DeviceSettings.language = "en"
            Input.mockKeyFrom("AT Translated Set 2 keyboard", Qt.Key_Down)
            tryCompare(Input, "activeFamily", "keyboard")
            tryVerify(() => hintVerbs() === "back Cancel", 2000, hintVerbs())
            compare(tc.shell.hintList[0].family, "keyboard", "Esc after a keyboard key")
            Input.mockActiveInput(ds, "playstation")
            tryVerify(() => hintVerbs() === " Any button counts. Wait 5 seconds to cancel.", 2000, hintVerbs())
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("remapCapture").shown, 2000, "Esc still cancels")
        }

        // RUY-480: the capture takes every key; Guide is captured and the overlay stays closed.
        function test_the_capture_takes_every_key_including_guide() {
            openRemap()
            openCapture("south")
            const dialog = find("remapCapture")
            for (const key of [Qt.Key_HomePage, Qt.Key_Super_L, Qt.Key_Meta, Qt.Key_Down, Qt.Key_Return, Qt.Key_Menu,
                               Qt.Key_Left, Qt.Key_Tab, Qt.Key_PageDown]) {
                keyClick(key)
                verify(dialog.shown && dialog.activeFocus, "key " + key + " is taken")
            }
            wait(100)
            verify(!find("systemPanel").open, "the Guide overlay stays closed")
            compare(tc.shell.currentPage, "controlsRemap", "no page change")
            compare(calls("SaveProfile").length, 0)
        }

        // RUY-480: a page torn down with the capture open stops the pad's stream.
        function test_a_destroyed_capture_stops_the_stream() {
            openRemap()
            openCapture("south")
            verify(Input.mockTestRunning(ds))
            tc.shell.destroy()
            tryVerify(() => !Input.mockTestRunning(ds), 2000, "the stream stopped")
        }

        function test_a_trigger_can_be_the_target() {
            openRemap()
            openCapture("south")
            Input.mockTestInput(ds, "left_trigger", 4000, "raw:pad:3:2")      // a light touch is no press
            wait(50)
            verify(find("remapCapture").shown)
            Input.mockTestInput(ds, "left_trigger", 30000, "raw:pad:3:2")
            tryVerify(() => !find("remapCapture").shown, 2000)
            compare(find("remap_south").targetName, "L2")
            tryVerify(() => calls("SaveProfile").length === 1, 2000)
            compare(lastSaved().mappings, [{ from: "south", to: { type: "axis", code: "left_trigger" } }])
        }

        function test_the_same_button_changes_nothing() {
            openRemap()
            openCapture("south")
            Input.mockTestInput(ds, "south", 1, "raw:pad:1:304")
            tryVerify(() => !find("remapCapture").shown, 2000)
            Input.mockTestInput(ds, "south", 0, "raw:pad:1:304")
            tryVerify(() => find("remap_south").activeFocus, 2000, "the row keeps the focus")
            wait(100)
            compare(calls("ValidateProfile").length + calls("SaveProfile").length, 0, "nothing is saved")
            compare(toastTexts(), [], "and nothing is said")
            verify(!find("remap_south").changed)
        }

        function test_esc_cancels_silently() {
            openRemap()
            openCapture("east")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("remapCapture").shown, 2000, "Esc cancels")
            tryVerify(() => find("remap_east").activeFocus, 2000, "back on the row")
            tryVerify(() => !Input.mockTestRunning(ds), 2000)
            compare(tc.shell.currentPage, "controlsRemap", "the page stays")
            compare(calls("SaveProfile").length, 0)
            compare(toastTexts(), [])
        }

        function test_a_pad_b_press_wins_over_its_esc_key() {
            openRemap()
            openCapture("south")
            keyClick(Qt.Key_Escape)                      // a pad's B sends Esc and its press on the stream
            Input.mockTestInput(ds, "east", 1, "raw:pad:1:305")
            tryVerify(() => !find("remapCapture").shown, 2000)
            compare(find("remap_south").targetName, "Circle", "the press, not a cancel")
            tryVerify(() => calls("SaveProfile").length === 1, 2000)
        }

        // A held A (keySender sends the auto-repeats): the repeats alone open nothing, the press opens the capture once.
        function test_a_held_accept_opens_the_capture_once() {
            openRemap()
            const win = tc.shell.Window.window
            focusRow("remapBody", "remap_north")
            keySender.press(win, Qt.Key_Return, true)
            keySender.press(win, Qt.Key_Enter, true)
            keySender.release(win, Qt.Key_Return)
            wait(100)
            verify(find("remapCapture") === null || !find("remapCapture").shown, "repeats alone open nothing")
            keySender.hold(win, Qt.Key_Return, 4)
            tryVerify(() => find("remapCapture") !== null && find("remapCapture").shown, 2000, "the press opens it")
        }

        function test_the_key_of_the_capturing_press_does_not_reopen_it() {
            openRemap()
            openCapture("north")
            Input.mockTestInput(ds, "south", 1, "raw:pad:1:304")
            keyClick(Qt.Key_Return)                      // the Enter the same press of A sent
            tryVerify(() => !find("remapCapture").shown, 2000)
            wait(100)
            verify(!find("remapCapture").shown, "Enter reached nothing")
            Input.mockTestInput(ds, "south", 0, "raw:pad:1:304")
            tryVerify(() => find("remap_north").activeFocus, 2000, "the focus comes back after the release")
            verify(!find("remapCapture").shown)
            compare(find("remap_north").targetName, "Cross")
        }

        function test_five_seconds_without_a_press_cancel() {
            openRemap()
            openCapture("west")
            const dialog = find("remapCapture")
            compare(dialog.timeoutMs, 5000)
            compare(findChild(dialog, "remapCaptureTimer").width, 480, "the 480 u bar")
            wait(1000)
            verify(dialog.shown, "still waiting after a second")
            verify(dialog.remaining < 1 && dialog.remaining > 0.5, "the bar drains: " + dialog.remaining)
            tryVerify(() => !dialog.shown, 6000, "gone after 5 s")
            tryVerify(() => find("remap_west").activeFocus, 2000)
            compare(calls("SaveProfile").length, 0)
            compare(toastTexts(), [])
        }

        function test_a_refused_remap_says_so_and_shows_the_stored_target() {
            openRemap()
            Input.mockSetProfileStatus("SaveProfile", "failed")
            openCapture("south")
            Input.mockTestInput(ds, "west", 1, "raw:pad:1:308")
            tryVerify(() => hasToast("Could not save the change / Try again."), 2000, toastTexts().join("; "))
            compare(find("remap_south").targetName, "Cross", "back to what the service has")
            verify(!hasToast("Cross now acts as Square / DualSense Wireless Controller"), "no success toast")
        }

        function test_without_a_controller_the_rows_say_so() {
            for (const id of [ds, xbox, pro])
                Input.mockRemoveDevice(id)
            tryVerify(() => Input.devices.length === 0)
            tc.shell.openPage("controlsRemap", {})
            tryCompare(tc.shell, "currentPage", "controlsRemap")
            tryVerify(() => find("remap_south") !== null && find("remap_south").activeFocus, 2000)
            verify(find("remap_south").dimmed)
            compare(find("remap_south").label, "A", "no family: the position letters")
            keyClick(Qt.Key_Return)
            tryVerify(() => hasToast("Connect a controller first / "), 2000, toastTexts().join("; "))
            verify(find("remapCapture") === null || !find("remapCapture").shown, "no capture")
            verify(find("remap_south").activeFocus)
        }

        // ---- the shown pad leaves (RUY-701) ------------------------------------------------------------------------

        function disconnectToasts() {
            return toastTexts().filter(t => t.startsWith("Controller disconnected"))
        }

        // Settings > Controllers with the focus on Controls in games, then `name` opened for `ds` over it.
        function openOverPane(name, params) {
            openPaneOnControls()
            tc.shell.openPage(name, params)
            tryCompare(tc.shell, "currentPage", name === "controls" ? "controls" : name)
            tryCompare(GameControls, "padId", ds)
        }

        function test_padFor_is_exact_and_empty_means_the_first_pad() {
            compare(GameControls.padFor("").id, ControllerPads.controllers()[0].id, "the first connected one")
            compare(GameControls.padFor(pro).id, pro)
            verify(GameControls.padFor("bluetooth-dead-beef") === null, "a pad that is not there is not another pad")
            Input.mockRemoveDevice(ds)
            tryVerify(() => GameControls.padFor(ds) === null, 2000)
            verify(GameControls.padFor("") !== null, "empty still gives the first pad that is left")
        }

        function test_the_pad_leaving_closes_controls_in_games_once() {
            openOverPane("controls", { id: ds })
            Input.mockRemoveDevice(ds)
            tryCompare(tc.shell, "currentPage", "settings")
            tryVerify(() => disconnectToasts().length === 1, 2000, toastTexts().join(";"))
            compare(disconnectToasts()[0], "Controller disconnected / DualSense Wireless Controller")
            wait(Theme.pageMs + 100)
            compare(tc.shell.currentPage, "settings", "only the page of the pad closed")
            compare(disconnectToasts().length, 1, "one toast")
            verify(find("paneControllers").focusableRows().some(r => r.activeFocus), "the focus is on the pane again")
        }

        function test_the_pad_leaving_closes_remap_buttons_and_the_page_below_with_one_toast() {
            openOverPane("controls", { id: ds })
            tc.shell.openPage("controlsRemap", { id: ds })
            tryCompare(tc.shell, "currentPage", "controlsRemap")
            Input.mockRemoveDevice(ds)
            tryCompare(tc.shell, "currentPage", "settings")
            tryVerify(() => disconnectToasts().length === 1, 2000, toastTexts().join(";"))
            wait(Theme.pageMs + 100)
            compare(tc.shell.currentPage, "settings")
            compare(disconnectToasts().length, 1, "one toast for two pages")
        }

        function test_the_pad_leaving_closes_the_stick_page() {
            openOverPane("controlsStick", { id: ds, side: "left" })
            Input.mockRemoveDevice(ds)
            tryCompare(tc.shell, "currentPage", "settings")
            tryVerify(() => disconnectToasts().length === 1, 2000, toastTexts().join(";"))
            wait(Theme.pageMs + 100)
            compare(tc.shell.currentPage, "settings")
            compare(disconnectToasts().length, 1)
        }

        function test_a_page_without_a_pad_id_stays_when_a_pad_leaves() {
            openControls()
            Input.mockRemoveDevice(ds)
            tryVerify(() => GameControls.pad === null || GameControls.pad.id !== ds, 2000)
            wait(Theme.pageMs + 100)
            compare(tc.shell.currentPage, "controls", "it follows the first connected pad")
            compare(disconnectToasts().length, 0)
        }

        function test_nothing_is_saved_once_the_pad_is_gone() {
            openOverPane("controls", { id: ds })
            tryCompare(GameControls, "ready", true)
            Input.mockRemoveDevice(ds)
            tryCompare(tc.shell, "currentPage", "settings")
            tryVerify(() => GameControls.loadedKey === GameControls.key)       // the lists are read again for no pad
            verify(GameControls.padGone, "the shown pad is gone")
            verify(!GameControls.ready, "not ready to edit")
            // The pane below and the shell's sweep of removed games (StoredItems) may read at any time; everything else counts.
            const changes = () => Input.mockProfileCalls().map(c => c.method)
                .filter(m => !["ListProfiles", "GetProfile", "GetEffectiveProfile", "StoredItems"].includes(m)).join(" ")
            const before = changes()
            GameControls.setLayout("nintendo")
            GameControls.setTarget("south", "east")
            GameControls.setStick("left", "sensitivity", 1.5, false)
            GameControls.resetAll()
            GameControls.exportTo("vol-stick")
            wait(300)
            compare(changes(), before, "nothing for another pad or controls-all")
            compare(calls("SaveProfile").length, 0)
        }

        function test_an_edit_in_flight_when_the_pad_leaves_saves_only_its_own_profile() {
            openOverPane("controls", { id: ds })
            tryCompare(GameControls, "ready", true)
            Input.mockHoldSaves(true)
            GameControls.setLayout("nintendo")
            Input.mockRemoveDevice(ds)
            tryCompare(tc.shell, "currentPage", "settings")
            Input.mockHoldSaves(false)
            tryVerify(() => calls("SaveProfile").length >= 1, 2000)
            for (const c of calls("SaveProfile"))
                compare(JSON.parse(c.args.json).id, dsOwn, "the pad's own profile, nobody else's")
        }

        // ---- the stick editor ------------------------------------------------------------------------------------

        function test_a_slider_saves_once_it_rests() {
            openStick("left")
            compare(find("page_controlsStick").title, "Left stick")
            compare(rowNames("stickBody"), ["rowInner", "rowOuter", "rowAnti", "rowCurve", "rowSensitivity", "rowInvert",
                                            "rowResetStick"])
            compare(find("rowInner").value, 8, "the default inner dead zone")
            compare(find("rowOuter").value, 2)
            compare(find("rowAnti").value, 0)
            compare(find("rowSensitivity").value, 100)
            compare(find("rowCurve").currentLabel, "Linear")
            compare(hintVerbs(), "left_right Adjust|back Back")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Right)
            compare(find("rowInner").value, 11)
            fuzzyCompare(findChild(find("plotPosition"), "innerZone").width, 2 * 0.11 * 160, 0.01, "the plot follows every step")
            compare(calls("SaveProfile").length + calls("ValidateProfile").length, 0, "nothing saved while the slider moves")
            tryVerify(() => calls("SaveProfile").length === 1, 2000, "one save once it rests")
            compare(lastSaved().settings, { left_stick: { inner_deadzone: 0.11 } })
            wait(400)
            compare(calls("SaveProfile").length, 1, "only one")
            verify(find("rowInner").activeFocus)
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "controls")
            tryVerify(() => find("rowLeftStick").activeFocus, 2000, "Back lands on Left stick")
            compare(find("rowLeftStick").value, "Changed")
            compare(find("rowRightStick").value, "Default")
        }

        function test_a_refused_save_restores_the_stored_value() {
            openStick("left")
            Input.mockSetProfileStatus("ValidateProfile", "invalid")
            // The list cannot be read again either: the stored value comes back without it.
            Input.mockSetProfileStatus("ListProfiles", "failed")
            keyClick(Qt.Key_Right)
            compare(find("rowInner").value, 9)
            tryVerify(() => hasToast("Could not save the change / Try again."), 2000, toastTexts().join("; "))
            tryCompare(find("rowInner"), "value", 8)
            compare(calls("SaveProfile").length, 0, "an invalid profile is never saved")
            // Nothing can be edited without the list: the page says so in place of its rows (RUY-2454).
            tryVerify(() => findChild(find("page_controlsStick"), "rowControlsRetry").activeFocus, 2000)
            Input.mockSetProfileStatus("ListProfiles", "")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("rowInner").activeFocus, 2000, "back on the same row")
            tryVerify(() => GameControls.ready, 2000)
            // A refusal alone: the focus stays.
            clearToasts()
            keyClick(Qt.Key_Right)
            compare(find("rowInner").value, 9)
            tryVerify(() => hasToast("Could not save the change / Try again."), 2000, toastTexts().join("; "))
            tryCompare(find("rowInner"), "value", 8)
            verify(find("rowInner").activeFocus, "the focus stays")
        }

        function test_the_curve_inversion_and_the_stick_reset() {
            openStick("right")
            compare(find("page_controlsStick").title, "Right stick")
            focusRow("stickBody", "rowCurve")
            compare(hintVerbs(), "left_right Change|accept Next|back Back")
            keyClick(Qt.Key_Right)
            compare(find("rowCurve").currentLabel, "Precise")
            tryVerify(() => calls("SaveProfile").length === 1, 2000, "a choice saves at once")
            compare(lastSaved().settings, { right_stick: { curve: "precise" } })
            focusRow("stickBody", "rowInvert")
            compare(hintVerbs(), "accept Toggle|back Back")
            keyClick(Qt.Key_Return)
            verify(find("rowInvert").checked)
            tryVerify(() => calls("SaveProfile").length === 2, 2000)
            compare(lastSaved().settings, { right_stick: { curve: "precise", invert_y: true } })
            focusRow("stickBody", "rowResetStick")
            compare(hintVerbs(), "accept Select|back Back")
            keyClick(Qt.Key_Return)
            tryVerify(() => hasToast("Right stick reset / "), 2000, toastTexts().join("; "))
            verify(lastSaved().settings === undefined, "the stick's settings are gone")
            compare(find("rowCurve").currentLabel, "Linear")
            verify(!find("rowInvert").checked)
            verify(find("rowResetStick").activeFocus)
        }

        function test_every_stick_row_says_what_it_does() {
            openStick("left")
            const details = {
                rowInner: "Ignores small moves", rowOuter: "Full tilt before the edge",
                rowAnti: "Skips a game's dead zone", rowCurve: "Same all the way",
                rowSensitivity: "Higher: full tilt sooner", rowInvert: "Push up to look down"
            }
            for (const name in details) {
                compare(find(name).detail, details[name], name)
                verify(find(name).hasDetail, name)
                verify(find(name).Accessible.name.indexOf(details[name]) >= 0, name + " accessible name")
            }
            verify(!find("rowResetStick").hasDetail, "Reset this stick has none")
            focusRow("stickBody", "rowCurve")
            keyClick(Qt.Key_Right)
            compare(find("rowCurve").currentLabel, "Precise")
            compare(find("rowCurve").detail, "Slow near the centre")
            keyClick(Qt.Key_Right)
            compare(find("rowCurve").detail, "Quick near the centre")
            DeviceSettings.language = "tr"
            compare(find("rowCurve").detail, "Merkezde hızlı")
            compare(find("rowInvert").detail, "Yukarı itince aşağı bakar")
        }

        function test_the_preview_follows_the_stream() {
            openStick("left")
            tryVerify(() => Input.mockTestRunning(ds), 2000, "the stream runs while the page is open")
            verify(find("stickPreviewLive").visible && !find("stickPreviewEmpty").visible)
            Input.mockTestInput(ds, "left_x", Math.round(0.53 * 32767), "raw:pad:3:0")
            Input.mockTestInput(ds, "right_x", 32767, "raw:pad:3:3")          // the other stick: not this page's
            tryCompare(find("stickReadout"), "text", "In 0.53 · Out 0.50")
            const dot = findChild(find("plotPosition"), "outputDot")
            fuzzyCompare(dot.x + dot.width / 2 - 160, 0.5 * 160, 0.5, "the output dot at radius out")
            const ring = findChild(find("plotPosition"), "rawRing")
            fuzzyCompare(ring.x + ring.width / 2 - 160, 0.53 * 160, 0.5, "the raw ring at radius r")
            DeviceSettings.language = "tr"
            tryCompare(find("stickReadout"), "text", "Giriş 0,53 · Çıkış 0,50")
            const left = find("axisStick")
            const right = find("axisGameSees")
            tryCompare(right, "text", "↑ Oyunun gördüğü")
            verify(right.x >= left.x + left.width + 16 - 0.5,
                   "the axis captions keep apart: " + (left.x + left.width) + " / " + right.x)
            DeviceSettings.language = "en"
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "controls")
            tryVerify(() => !Input.mockTestRunning(ds), 2000, "the stream stops when the page closes")
        }

        // RUY-463: one rule for every reader of the stream (PadTest): covered, it stops.
        function test_the_hub_over_the_stick_page_stops_the_stream_until_it_closes() {
            openStick("left")
            tryVerify(() => Input.mockTestRunning(ds), 2000)
            Input.mockTestInput(ds, "left_x", 32767, "raw:pad:3:0")
            tryCompare(find("stickReadout"), "text", "In 1.00 · Out 1.00")
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemPanel").open, 2000)
            tryVerify(() => !Input.mockTestRunning(ds), 2000, "the stream stops under the Hub")
            tryCompare(find("stickReadout"), "text", "In 0.00 · Out 0.00")
            keyClick(Qt.Key_HomePage)
            tryVerify(() => !find("systemPanel").open, 2000)
            tryVerify(() => Input.mockTestRunning(ds), 2000, "and starts again on return")
            verify(Input.mockTestHoldsLeftStick(ds))
            tryVerify(() => find("rowInner").activeFocus, 2000)
        }

        function test_opening_the_stick_page_starts_its_test_once() {
            openStick("left")
            tryVerify(() => Input.mockTestRunning(ds), 2000)
            wait(Theme.pageMs + 100)
            compare(Input.mockTestStarts(ds), 1)
        }

        // RUY-463: under the screen saver no test runs, so the service does not tick for one all night.
        function test_the_screen_saver_stops_the_stick_page_s_test() {
            openStick("left")
            tryVerify(() => Input.mockTestRunning(ds), 2000)
            IdleClock.enter("saver")
            tryVerify(() => !Input.mockTestRunning(ds), 2000, "the stream stops")
            const starts = Input.mockTestStarts(ds)
            // A changed pad list makes the page look again: still nothing under the saver.
            Input.mockAddDevice(Object.assign({}, Input.devices.find(d => d.id === ds), { battery: 42 }))
            tryVerify(() => Input.devices.find(d => d.id === ds).battery === 42, 2000)
            wait(100)
            compare(Input.mockTestStarts(ds), starts, "nothing asks again")
            IdleClock.wake("test")
            tryVerify(() => Input.mockTestRunning(ds), 2000, "and reads again after it")
        }

        // RUY-463: Guide does not open the Hub over a dialog, but the power card (Guide held) comes over the capture.
        function test_a_covered_capture_reads_nothing_and_waits() {
            openRemap()
            openCapture("south")
            const dialog = find("remapCapture")
            tc.shell.openPowerCard()
            tryVerify(() => !Input.mockTestRunning(ds), 2000, "the stream stops")
            const left = dialog.remaining
            wait(200)
            compare(dialog.remaining, left, "the 5 s wait")
            verify(dialog.shown)
            keyClick(Qt.Key_Escape)
            tryVerify(() => Input.mockTestRunning(ds), 2000, "and reads again on return")
            tryVerify(() => dialog.activeFocus, 2000, "with the keys")
            Input.mockTestInput(ds, "east", 1, "raw:pad:1:305")
            tryVerify(() => !dialog.shown, 2000)
            Input.mockTestInput(ds, "east", 0, "raw:pad:1:305")
            tryVerify(() => find("remap_south").activeFocus, 2000, "the row has the focus")
            compare(find("remap_south").targetName, "Circle")
        }

        function test_the_left_stick_page_holds_the_stick_s_arrow_keys_and_the_right_page_does_not() {
            // The mock plays the service's stick-to-arrow path (off for every other test): a pushed
            // left stick is an arrow key unless the running test holds it (RUY-479).
            Input.mockStickNavigates(true)
            openStick("left")
            tryVerify(() => Input.mockTestRunning(ds), 2000)
            verify(Input.mockTestHoldsLeftStick(ds), "the Left stick page starts its test holding the stick")
            compare(find("rowInner").value, 8)
            Input.mockTestInput(ds, "left_x", 32767, "raw:pad:3:0")
            Input.mockTestInput(ds, "left_x", 0, "raw:pad:3:0")
            Input.mockTestInput(ds, "left_y", 32767, "raw:pad:3:1")
            Input.mockTestInput(ds, "left_y", 0, "raw:pad:3:1")
            compare(find("rowInner").value, 8, "the slider did not move")
            verify(find("rowInner").activeFocus, "the focus did not move")
            tryCompare(find("stickReadout"), "text", "In 0.00 · Out 0.00")      // the stream still reached the preview
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "controls")
            tryVerify(() => !Input.mockTestRunning(ds), 2000)

            focusRow("controlsBody", "rowRightStick")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "controlsStick")
            tryVerify(() => find("rowInner") !== null && find("rowInner").activeFocus, 2000)
            tryVerify(() => Input.mockTestRunning(ds), 2000)
            verify(!Input.mockTestHoldsLeftStick(ds), "the Right stick page does not hold it")
            compare(find("rowInner").value, 8)
            Input.mockTestInput(ds, "left_x", 32767, "raw:pad:3:0")
            compare(find("rowInner").value, 9, "without the hold the same push moves the slider")
            Input.mockTestInput(ds, "left_y", 32767, "raw:pad:3:1")
            tryVerify(() => find("rowOuter").activeFocus, 2000, "and the focus")
        }

        function test_the_stick_editor_without_a_controller() {
            for (const id of [ds, xbox, pro])
                Input.mockRemoveDevice(id)
            tryVerify(() => Input.devices.length === 0)
            tc.shell.openPage("controlsStick", { side: "left" })
            tryCompare(tc.shell, "currentPage", "controlsStick")
            tryVerify(() => find("rowInner") !== null && find("rowInner").activeFocus, 2000)
            verify(find("stickPreviewEmpty").visible && !find("stickPreviewLive").visible)
            compare(find("stickPreviewEmptyText").text, "Connect a controller to see the stick move.")
            keyClick(Qt.Key_Right)
            tryVerify(() => calls("SaveProfile").length === 1, 2000, "the rows still work")
        }

        // ---- export and import -----------------------------------------------------------------------------------

        function test_export_writes_the_file_and_says_so() {
            plugStick()
            openControls()
            focusRow("controlsBody", "rowExport")
            keyClick(Qt.Key_Return)
            const name = Input.exportFileName("p2")
            tryVerify(() => hasToast("Saved to the USB drive / " + name), 2000, toastTexts().join("; "))
            verify(Object.keys(Storage.mockSavedFiles()).indexOf(name) >= 0, "the file is on the stick")
            compare(JSON.parse(Storage.mockSavedFiles()[name]).id, dsOwn, "the pad's controls (RUY-545)")
            verify(find("rowExport").activeFocus)
            clearToasts()
            Storage.mockSetSaveStatus("read-only")
            keyClick(Qt.Key_Return)
            tryVerify(() => hasToast("Could not save to the USB drive / Try again."), 2000, toastTexts().join("; "))
        }

        function openImport() {
            plugStick()
            openControls()
            focusRow("controlsBody", "rowImport")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("controlsImport") !== null && find("controlsImport").shown, 2000, "the picker opens")
            tryVerify(() => find("controlsImport").listState !== "loading" && find("controlsImport").opacity >= 1, 2000)
            return find("controlsImport")
        }

        function profileText(id, extra) {
            const p = { schema_version: 1, id: id, name: "From " + id, scope: { type: "global" } }
            for (const k in (extra || {}))
                p[k] = extra[k]
            return JSON.stringify(p)
        }

        function test_import_lists_the_files_and_imports_one() {
            Storage.mockSetFile("vol-stick", "old-controls.json", profileText("old"), 1731412800)       // 12 Nov 2024, midday UTC
            Storage.mockSetFile("vol-stick", "my-controls.json", profileText("mine", { inherits: "nintendo" }), 1731456000)
            Storage.mockSetFile("vol-stick", "notes.txt", "x", 1731456100)
            const picker = openImport()
            compare(findChild(picker, "controlsImportTitle").text, "Import from USB drive")
            compare(findChild(picker, "controlsImportDrive").text, "Ruya Stick")
            compare(picker.files.map(f => f.name), ["my-controls.json", "old-controls.json"], "the .json files, newest first")
            tryVerify(() => find("controlsImportFile_0").activeFocus, 2000, "focus on the first")
            tryVerify(() => find("controlsImportFile_1") !== null, 2000)
            compare(find("controlsImportFile_1").value,
                    Qt.locale("en").toString(new Date(1731412800 * 1000), "hh:mm, d MMM"))
            compare(hintVerbs(), "accept Import|back Cancel")
            keyClick(Qt.Key_Up)
            verify(find("controlsImportFile_0").activeFocus, "Up clamps")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            verify(find("controlsImportFile_1").activeFocus, "Down clamps")
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Return)
            tryVerify(() => hasToast("Controls imported / my-controls.json"), 2000, toastTexts().join("; "))
            tryVerify(() => !picker.shown, 2000, "the sheet closes")
            tryVerify(() => find("rowImport").activeFocus, 2000, "back on the Import row")
            tryCompare(find("rowLayout"), "currentLabel", "Nintendo labels")
            tryVerify(() => GameControls.changed)
        }

        // RUY-572: an import on a pad's page lands in the slot that page edits, not in all controllers.
        function test_an_import_on_one_pad_s_page_changes_only_that_pad() {
            Storage.mockSetFile("vol-stick", "mine.json", profileText("mine", { inherits: "nintendo" }), 1731456000)
            const picker = openImport()
            tryVerify(() => find("controlsImportFile_0").activeFocus, 2000)
            compare(GameControls.pad.id, ds, "the DualSense's page")
            keyClick(Qt.Key_Return)
            tryVerify(() => hasToast("Controls imported / mine.json"), 2000, toastTexts().join("; "))
            tryVerify(() => !picker.shown, 2000)
            const saved = savesOf(dsOwn)
            compare(saved.length, 1, "saved as the DualSense's own profile")
            compare(saved[0].match, { device: ds })
            compare(savesOf("mine").length, 0, "not under the file's own id")
            tryVerify(() => chainOf(ds)[0] === dsOwn, 2000, "the DualSense takes it")
            compare(chainOf(ds)[1], "nintendo")
            compare(chainOf(pro), ["default"], "the Pro Controller is untouched")
            tryCompare(find("rowAppliesTo"), "currentLabel", "This DualSense")
        }

        function test_an_import_with_applies_to_all_controllers_goes_to_the_all_slot() {
            given("controls-all", {}, "", ds)
            Storage.mockSetFile("vol-stick", "mine.json", profileText("mine", { inherits: "nintendo" }), 1731456000)
            const picker = openImport()
            compare(find("rowAppliesTo").currentLabel, "All controllers")
            tryVerify(() => find("controlsImportFile_0").activeFocus, 2000)
            keyClick(Qt.Key_Return)
            tryVerify(() => hasToast("Controls imported / mine.json"), 2000, toastTexts().join("; "))
            tryVerify(() => !picker.shown, 2000)
            compare(savesOf("controls-all").length, 2, "the given one and the import")
            verify(savesOf("controls-all")[1].match === undefined, "no slot narrower than all")
            tryVerify(() => chainOf(pro)[0] === "controls-all", 2000, "the Pro Controller takes it too")
            compare(chainOf(pro)[1], "nintendo")
            compare(savesOf(dsOwn).length, 0, "no copy for the DualSense")
        }

        function test_a_refused_import_keeps_the_sheet_open() {
            Storage.mockSetFile("vol-stick", "big.json", profileText("big") + " ".repeat(65536), 1731456000)
            Storage.mockSetFile("vol-stick", "bad.json", '{"schema_version":2}', 1731369600)
            const picker = openImport()
            tryVerify(() => find("controlsImportFile_0").activeFocus, 2000)
            keyClick(Qt.Key_Return)
            tryVerify(() => hasToast("That file can't be used / It is too big for a controls file."), 2000, toastTexts().join("; "))
            verify(picker.shown, "the sheet stays")
            tryVerify(() => find("controlsImportFile_0").activeFocus, 2000, "on that file")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            tryVerify(() => hasToast("That file can't be used / It isn't a RuyaOS controls file."), 2000, toastTexts().join("; "))
            verify(picker.shown)
            verify(find("controlsImportFile_1").activeFocus)
            compare(calls("SaveProfile").length, 0, "nothing saved")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !picker.shown, 2000)
            tryVerify(() => find("rowImport").activeFocus, 2000, "Back returns the focus to Import")
        }

        // RUY-480: the sheet says that importing replaces the controls; it takes no focus.
        function test_the_import_sheet_says_it_replaces_the_controls() {
            Storage.mockSetFile("vol-stick", "mine.json", profileText("mine"), 1731456000)
            const picker = openImport()
            const note = findChild(picker, "controlsImportNote")
            compare(note.text, "Importing replaces your controls in games.")
            verify(note.visible)
            tryVerify(() => find("controlsImportFile_0").activeFocus, 2000, "the focus is on the first file")
            DeviceSettings.language = "tr"
            tryCompare(note, "text", "İçe aktarmak oyunlardaki kontrollerini değiştirir.")
            DeviceSettings.language = "en"
            keyClick(Qt.Key_Escape)
            tryVerify(() => !picker.shown, 2000)
        }

        // RUY-480: the drive goes while the sheet is open: it closes and the focus is back on Import.
        function test_a_vanished_drive_closes_the_picker() {
            Storage.mockSetFile("vol-stick", "mine.json", profileText("mine"), 1731456000)
            const picker = openImport()
            tryVerify(() => find("controlsImportFile_0").activeFocus, 2000)
            Storage.eject("vol-stick")
            tryVerify(() => !Storage.volumes.some(v => v.id === "vol-stick" && v.mounted), 2000, "the drive is gone")
            tryVerify(() => !picker.shown, 2000, "the sheet closes")
            tryVerify(() => find("controlsBody").focusableRows().some(r => r.activeFocus), 2000,
                      "the Import row went with the drive: the pane settles the focus on a row")
            verify(find("rowNoDrive").visible, "the page says to plug a drive in")
            compare(calls("ImportProfile").length, 0, "nothing imported")
        }

        // RUY-480: with another drive left the Import row stays and takes the focus back.
        function test_a_vanished_drive_with_another_one_left_returns_to_import() {
            Storage.mockPlug(["vol-stick-2"])
            Storage.mockSetFile("vol-stick", "mine.json", profileText("mine"), 1731456000)
            const picker = openImport()
            compare(picker.volumeId, "vol-stick")
            Storage.eject("vol-stick")
            tryVerify(() => !picker.shown, 2000, "the sheet closes")
            tryVerify(() => find("rowImport").activeFocus, 2000, "back on the Import row")
        }

        function test_a_drive_without_controls_files_says_so() {
            const picker = openImport()
            tryVerify(() => find("controlsImportNone").visible, 2000, "the unavailable line")
            verify(!find("controlsImportNone").enabled, "it takes no focus")
            compare(find("controlsImportNone").label, "No controls files on this drive.")
            verify(picker.activeFocus, "the sheet holds the keys")
            compare(hintVerbs(), "back Cancel")
            keyClick(Qt.Key_Return)
            verify(picker.shown, "nothing to import")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !picker.shown, 2000)
            tryVerify(() => find("rowImport").activeFocus, 2000)
        }

        // ---- reset -------------------------------------------------------------------------------------------------

        // RUY-480: a reset asked for during a save is not dropped: it runs when the save ends.
        function test_a_reset_during_a_save_runs_after_it() {
            openControls()
            Input.mockHoldSaves(true)
            GameControls.setStick("left", "inner_deadzone", 0.2, false)
            tryCompare(GameControls, "phase", "save")
            GameControls.resetAll()
            compare(GameControls.pendingReset, GameControls.padKey, "the reset waits")
            compare(calls("DeleteProfile").length, 0, "not yet")
            Input.mockHoldSaves(false)
            tryVerify(() => calls("DeleteProfile").length === 1, 3000, "the reset ran after the save")
            tryVerify(() => !GameControls.busy, 3000)
            compare(GameControls.pendingReset, "")
            verify(!GameControls.changed, "back to the default")
        }

        // RUY-480: a refused save does not eat the reset either.
        function test_a_reset_during_a_refused_save_still_runs() {
            given(dsOwn, { match: { device: ds }, settings: { left_stick: { inner_deadzone: 0.2 } } }, "device:" + ds, ds)
            openControls()
            tryVerify(() => GameControls.stored !== null, 2000)
            Input.mockHoldSaves(true)
            Input.mockSetProfileStatus("SaveProfile", "failed")
            GameControls.setStick("left", "outer_deadzone", 0.05, false)
            tryCompare(GameControls, "phase", "save")
            GameControls.resetAll()
            Input.mockHoldSaves(false)
            tryVerify(() => hasToast("Could not save the change / Try again."), 3000, toastTexts().join("; "))
            tryVerify(() => calls("DeleteProfile").length === 1, 3000, "the reset ran after the refusal")
            tryVerify(() => !GameControls.busy, 3000)
            compare(GameControls.pendingReset, "")
        }

        // RUY-480: a reset queued on one pad is not lost when the page moved to another: the toast says so.
        function test_a_reset_queued_on_another_pad_says_so() {
            openControls()
            Input.mockHoldSaves(true)
            GameControls.setStick("left", "inner_deadzone", 0.2, false)
            tryCompare(GameControls, "phase", "save")
            GameControls.resetAll()
            verify(GameControls.pendingReset !== "")
            GameControls.show(pro)
            Input.mockHoldSaves(false)
            tryVerify(() => hasToast("Not saved for DualSense / Try again."), 3000, toastTexts().join("; "))
            compare(GameControls.pendingReset, "")
            compare(calls("DeleteProfile").length, 0, "not run on the other pad")
        }

        // RUY-480: an owner change takes the old owner's waiting export and reset with it.
        function test_an_owner_change_clears_the_export_and_the_reset() {
            plugStick()
            openControls()
            Input.mockHoldSaves(true)
            GameControls.setStick("left", "inner_deadzone", 0.2, false)
            tryCompare(GameControls, "phase", "save")
            GameControls.exportTo("vol-stick")
            GameControls.resetAll()
            compare(GameControls.exportVolume, "vol-stick")
            verify(GameControls.pendingReset !== "")
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            compare(GameControls.exportVolume, "", "no export for the next owner")
            compare(GameControls.pendingReset, "")
        }

        function test_reset_asks_first_and_puts_everything_back() {
            openControls()
            focusRow("controlsBody", "rowLayout")
            keyClick(Qt.Key_Right)
            tryVerify(() => GameControls.changed, 2000)
            focusRow("controlsBody", "rowReset")
            keyClick(Qt.Key_Return)
            const dialog = find("controlsResetConfirm")
            tryVerify(() => dialog.shown, 2000)
            compare(findChild(dialog, "powerConfirmTitle").text, "Reset controls in games?")
            compare(findChild(dialog, "powerConfirmDetail").text, "Every button, stick and curve goes back to the default.")
            compare(findChild(dialog, "powerConfirmLabel").text, "Reset controls")
            verify(findChild(dialog, "powerCancel").activeFocus, "Cancel first")
            compare(hintVerbs(), "accept Select|back Cancel")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !dialog.shown, 2000)
            tryVerify(() => find("rowReset").activeFocus, 2000, "Back is Cancel: focus on Reset")
            compare(calls("DeleteProfile").length, 0)
            keyClick(Qt.Key_Return)
            tryVerify(() => dialog.shown, 2000)
            keyClick(Qt.Key_Right)
            verify(findChild(dialog, "powerConfirm").activeFocus)
            keyClick(Qt.Key_Return)
            tryVerify(() => calls("DeleteProfile").length === 1, 2000)
            compare(calls("DeleteProfile")[0].args, { profile: "p2", profile_id: dsOwn }, "the pad's own profile (RUY-545)")
            tryVerify(() => !GameControls.changed, 2000)
            compare(find("rowLayout").currentLabel, "By position")
            tryVerify(() => find("rowReset").activeFocus, 2000, "the focus returns to Reset")
        }

        // ---- the Settings pane's states ----------------------------------------------------------------------

        function test_no_pad_puts_the_row_after_pair() {
            tc.shell.openPage("settings", { category: "controllers" })
            tryCompare(tc.shell, "currentPage", "settings")
            keyClick(Qt.Key_Right)
            for (const id of [ds, xbox, pro])
                Input.mockRemoveDevice(id)
            tryVerify(() => find("rowPadsNone").visible, 2000)
            tryVerify(() => find("rowPadsPair").activeFocus, 2000)
            compare(rowNames("paneControllers"), ["rowPadsPair", "rowControlsInGamesLast"])
            keyClick(Qt.Key_Down)
            verify(find("rowControlsInGamesLast").activeFocus)
            compare(find("rowControlsInGamesLast").value, "Default")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "controls")
            tryVerify(() => find("rowAppliesTo").activeFocus, 2000)
            compare(find("rowAppliesTo").options.map(o => o.label), ["All controllers"], "no pad: one choice")
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("rowControlsInGamesLast").activeFocus, 2000)
        }

        function test_a_failed_list_dims_the_row() {
            tc.shell.openPage("settings", { category: "controllers" })
            tryCompare(tc.shell, "currentPage", "settings")
            keyClick(Qt.Key_Right)
            Input.mockListFail(true)
            Input.refreshDevices()
            tryCompare(Input, "devicesState", "failed")
            tryVerify(() => find("rowPadsRetry").activeFocus, 2000)
            compare(rowNames("paneControllers"),
                    ["rowPadsRetry", "rowControlsInGames", "rowPadsPair"])
            keyClick(Qt.Key_Down)
            verify(find("rowControlsInGames").activeFocus)
            verify(find("rowControlsInGames").dimmed)
            compare(find("rowControlsInGames").value, "Not available")
            keyClick(Qt.Key_Return)
            tryVerify(() => hasToast("Controls in games: Not available / "), 2000, toastTexts().join("; "))
            compare(tc.shell.currentPage, "settings", "nothing opens")
            Input.mockListFail(false)
        }

        // ---- screenshots ------------------------------------------------------------------------------------------

        function settle() {
            wait(600)
            grabImage(tc.shell)                          // the first grab lays the pane out
            wait(400)
        }

        function shots(dir, lang, suffix) {
            plugStick()
            wait(Storage.groupWindowMs + 300)            // the "Drive inserted" toast is not what these shots show
            clearToasts()
            openControls()
            focusRow("controlsBody", "rowRemap")
            settle()
            grabImage(tc.shell).save(dir + "28-controls-" + lang + suffix + ".png")
            focusRow("controlsBody", "rowReset")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("controlsResetConfirm").shown, 2000)
            settle()
            grabImage(tc.shell).save(dir + "28-controls-reset-" + lang + suffix + ".png")
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("rowReset").activeFocus, 2000)
            // The import picker, then a refused file.
            Storage.mockSetFile("vol-stick", "RuyaOS-controls-p2-2026-11-12.json", profileText("mine"), 1762905600)
            Storage.mockSetFile("vol-stick", "racing-wheel-layout.json", '{"schema_version":2}', 1762819200)
            focusRow("controlsBody", "rowImport")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("controlsImport").shown && find("controlsImportFile_0") !== null, 2000)
            settle()
            grabImage(tc.shell).save(dir + "28-controls-import-" + lang + suffix + ".png")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            tryVerify(() => Notifications.model.count > 0, 2000)
            settle()
            grabImage(tc.shell).save(dir + "28-controls-import-refused-" + lang + suffix + ".png")
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("rowImport").activeFocus, 2000)
            clearToasts()
            // Remap: the list after one change, then the capture dialog.
            focusRow("controlsBody", "rowRemap")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("remap_south") !== null && find("remap_south").activeFocus, 2000)
            openCapture("south")
            Input.mockTestInput(ds, "east", 1, "raw:pad:1:305")
            Input.mockTestInput(ds, "east", 0, "raw:pad:1:305")
            tryVerify(() => find("remap_south").activeFocus, 2000)
            clearToasts()
            settle()
            grabImage(tc.shell).save(dir + "28-controls-remap-" + lang + suffix + ".png")
            openCapture("west")
            Theme.motionFactor = 1.0                     // the bar mid-drain, as on the console
            wait(1500)
            grabImage(tc.shell).save(dir + "28-controls-capture-" + lang + suffix + ".png")
            Input.mockKeyFrom("AT Translated Set 2 keyboard", Qt.Key_Down)     // RUY-480: after a key, Esc Cancel
            tryCompare(Input, "activeFamily", "keyboard")
            grabImage(tc.shell).save(dir + "28-controls-capture-keyboard-" + lang + suffix + ".png")
            Input.mockActiveInput("", "")
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("remap_west").activeFocus, 2000)
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "controls")
            // RUY-572: the page after an edit: Applies to = This DualSense, a Remap count.
            tryCompare(GameControls, "appliesTo", "device")
            focusRow("controlsBody", "rowAppliesTo")
            clearToasts()
            settle()
            grabImage(tc.shell).save(dir + "28-controls-edited-" + lang + suffix + ".png")
            // The stick editor: default, then inner 12 % and Precise with the stick pushed.
            focusRow("controlsBody", "rowLeftStick")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("rowInner") !== null && find("rowInner").activeFocus, 2000)
            tryVerify(() => Input.mockTestRunning(ds), 2000)
            Input.mockTestInput(ds, "left_x", 18000, "raw:pad:3:0")
            Input.mockTestInput(ds, "left_y", -16000, "raw:pad:3:1")
            settle()
            grabImage(tc.shell).save(dir + "28-controls-stick-" + lang + suffix + ".png")
            for (let i = 0; i < 4; ++i)
                keyClick(Qt.Key_Right)
            focusRow("stickBody", "rowCurve")
            keyClick(Qt.Key_Right)
            tryVerify(() => calls("SaveProfile").length > 0 && lastSaved().settings?.left_stick?.curve === "precise", 3000)
            clearToasts()
            settle()
            grabImage(tc.shell).save(dir + "28-controls-stick-changed-" + lang + suffix + ".png")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "controls")
            // No drive, then no controller.
            Storage.mockReset()
            tryVerify(() => find("rowNoDrive").visible, 2000)
            settle()
            grabImage(tc.shell).save(dir + "28-controls-no-drive-" + lang + suffix + ".png")
            for (const id of [ds, xbox, pro])
                Input.mockRemoveDevice(id)
            focusRow("controlsBody", "rowLeftStick")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("stickPreviewEmpty") !== null && find("stickPreviewEmpty").visible, 2000)
            settle()
            grabImage(tc.shell).save(dir + "28-controls-stick-no-controller-" + lang + suffix + ".png")
            Theme.motionFactor = 1.0
        }

        // The reset question and the import picker at the largest text and safe area (RUY-2499).
        function test_zz_screenshots_large_data() {
            return [{ tag: "en", language: "en" }, { tag: "tr", language: "tr" }]
        }
        function test_zz_screenshots_large(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            DeviceSettings.language = data.language
            DeviceSettings.overscan = 0.1
            Display.setUiScale(200)
            plugStick()
            wait(Storage.groupWindowMs + 300)
            clearToasts()
            openControls()
            Storage.mockSetFile("vol-stick", "RuyaOS-controls-p2-2026-11-12.json", profileText("mine"), 1762905600)
            focusRow("controlsBody", "rowReset")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("controlsResetConfirm").shown, 2000)
            settle()
            grabImage(tc.shell).save(shotsDir + "/28-controls-reset-" + data.tag + "-edge-200.png")
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("rowReset").activeFocus, 2000)
            focusRow("controlsBody", "rowImport")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("controlsImport").shown && find("controlsImportFile_0") !== null, 2000)
            settle()
            grabImage(tc.shell).save(shotsDir + "/28-controls-import-" + data.tag + "-edge-200.png")
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("rowImport").activeFocus, 2000)
        }
        // A read the service never answers ends in an error (QtDBus gives a call 25 s): the page then says so.
        function test_a_read_that_fails_late_shows_try_again() {
            holdProsProfile()
            wait(300)
            Input.mockFail(true)
            Input.mockHoldGets(false)
            tryVerify(() => GameControls.loadState === "failed", 2000)
            verify(!GameControls.ready)
            compare(calls("SaveProfile").length, 0)
            tc.shell.openPage("controls", { id: pro })
            tryCompare(tc.shell, "currentPage", "controls")
            tryVerify(() => find("rowControlsRetry") !== null && find("rowControlsRetry").visible, 2000, "Try again")
            Input.mockFail(false)
        }

        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            shots(shotsDir + "/", "en", "")
        }

        function test_zz_screenshots_tr() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            DeviceSettings.language = "tr"
            shots(shotsDir + "/", "tr", "")
        }

        function test_zz_screenshots_720p() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            host.width = 1280
            host.height = 720
            shots(shotsDir + "/", "en", "-720p")
        }

        function test_zz_screenshots_720p_tr() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            host.width = 1280
            host.height = 720
            DeviceSettings.language = "tr"
            shots(shotsDir + "/", "tr", "-720p")
        }
    }
}
