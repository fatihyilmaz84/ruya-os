import QtQuick
import QtTest
import RuyaShell

// "Buttons and sticks" (RUY-2454; 02 §1.8, 06 §7.1): the row on a game's options page, its value, and the Controls in
// games pages for one game: their words, the line about another controller, Reset. The editor's own rules:
// tst_game_controls. Racer is a Linux game, DuckStation an emulator, Ashen Odyssey a ROM it plays. Controller keys only;
// signs in as Ada (p2, no PIN).
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    SignalSpy { id: assignedSpy; target: Input; signalName: "profileAssigned" }
    SignalSpy { id: storedSpy; target: Library; signalName: "playWithSet" }

    TestCase {
        id: tc
        name: "GameControlsPage"
        when: windowShown

        readonly property string ds: "bluetooth-054c-0ce6-3f2a9c41d0b7"
        readonly property string xbox: "usb-045e-0b12-8e01c2d4a9f3"
        readonly property string pro: "bluetooth-057e-2009-b7c0e1f2a3d4"
        readonly property string racer: "flatpak:org.example.Racer"
        readonly property string puzzle: "flatpak:org.example.Puzzle"
        readonly property string duckApp: "org.example.DuckStation"
        readonly property string duck: "flatpak:" + duckApp
        readonly property string rom: "rom:0123456789abcdef0123456789abcdef"
        property Shell shell: null

        function find(name) { return findChild(tc.shell, name) }
        function row() { return find("gameControlsRow") }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.language = "en"
            Session.mockReset()
            Input.mockFail(false)
            Input.mockResetDevices()
            Input.mockActiveInput("", "")
            Input.mockResetProfiles()
            clearToasts()
        }
        function cleanup() {
            Input.mockResetProfiles()
            DeviceSettings.language = "en"
            DeviceSettings.theme = "dreamglass"
            DeviceSettings.overscan = 0.05
            Display.setUiScale(100)
            host.width = 1280
            host.height = 720
        }
        function clearToasts() {
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }

        function start(scenario) {
            Library.resetMockForTests(scenario ?? "playwith")
            // The Library's ROM is in the collection (ManageList). Else the shell's sweep of removed games takes it for
            // gone and forgets the controls a test gave it, whenever its turn comes (on a loaded PC: after given()).
            GameData.mockReset()
            GameData.mockSetEntries({ [rom.slice("rom:".length)]: 10 })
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
            tryCompare(Library, "profile", "p2")
            tryVerify(() => Library.items.length >= 10, 2000)
            tryVerify(() => find("homeDetails").activeFocus || find("homePlay").activeFocus, 2000, "Home has the focus")
            wait(50)                // the Return that signed in has been released
            Input.mockClearProfileCalls()
        }

        // Without StoredItems: the shell's sweep of removed games reads it at any time, asked by no page.
        function methods() {
            return Input.mockProfileCalls().map(c => c.method).filter(m => m !== "StoredItems")
        }
        function to(source, target) {
            return { from: source, to: { type: "button", code: target } }
        }
        // A profile stored and assigned past the pages: `item` "" is all games.
        function given(item, id, slot, extra) {
            const p = Object.assign({ schema_version: 1, id: id, name: "Given " + id,
                                      scope: item === "" ? { type: "global" } : { type: "game", game_id: item } }, extra)
            const at = slot.indexOf(":")
            if (at > 0)
                p.match = { [slot.slice(0, at)]: slot.slice(at + 1) }
            const before = assignedSpy.count
            Input.saveProfile("p2", JSON.stringify(p))
            Input.assignProfile("p2", item === "" ? "global" : item, slot, id)
            tryCompare(assignedSpy, "count", before + 1)
            compare(assignedSpy.signalArguments[before][4], "ok", id)
        }
        // Ashen Odyssey starts with DuckStation.
        function playWithDuck() {
            const before = storedSpy.count
            Library.setPlayWith("item:" + rom, duckApp, false)
            tryCompare(storedSpy, "count", before + 1)
        }

        // The options page of an item, the focus on Buttons and sticks.
        function openOptions(id) {
            tc.shell.openPage("gameOptions", { id: id })
            tryCompare(tc.shell, "currentPage", "gameOptions")
            tryVerify(() => row() && row().visible && row().value !== "", 3000, "the row has its value")
            tryVerify(() => find("gameOptionsBody").activeFocus, 2000)
            for (let i = 0; i < 6 && !row().activeFocus; ++i)
                keyClick(Qt.Key_Down)
            verify(row().activeFocus, "on Buttons and sticks")
        }
        function closeOptions() {
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("page_gameOptions") === null, 3000, "the page has gone")
        }
        function openControls() {
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "controls")
            tryVerify(() => find("rowAppliesTo") && find("rowAppliesTo").activeFocus, 2000, "the focus is on Applies to")
            tryVerify(() => GameControls.ready, 3000)
        }
        function focusRow(name, key) {
            for (let i = 0; i < 8 && !find(name).activeFocus; ++i)
                keyClick(key ?? Qt.Key_Down)
            verify(find(name).activeFocus, name + " has the focus")
        }
        function settled() {
            tryVerify(() => !GameControls.busy && GameControls.ready, 3000)
        }

        // ---- the row -----------------------------------------------------------------------------------

        function test_which_items_have_the_row() {
            start()
            const itemOf = id => GameOptions.controlsItem(Library.item(id))
            compare(itemOf(racer), racer)
            compare(itemOf(duck), duck, "an emulator")
            compare(itemOf(rom), rom)
            compare(itemOf("steam:730"), "")
            compare(itemOf("flatpak:org.example.Browser"), "", "a plain app")
            // The key is what runs, never the game's own id.
            Library.linkInstallations(racer, puzzle)
            tryVerify(() => Library.item(racer).installations.length === 2)
            Library.setPreferredInstallation(racer, puzzle)
            tryVerify(() => itemOf(racer) === puzzle, 2000)
            Library.resetMockForTests("firstparty")
            tryVerify(() => Library.item("flatpak:org.ruyaos.RomManager").id !== undefined)
            compare(itemOf("flatpak:org.ruyaos.RomManager"), "")
        }

        function test_the_row_says_what_applies_and_asks_for_the_list_only() {
            start()
            openOptions(racer)
            compare(row().label, "Buttons and sticks")
            compare(row().value, "Same as all games")
            compare(methods(), ["ListProfiles"], "one call, whatever is listed")
            compare(find("gameOptionsBody").focusableRows().map(r => r.objectName), ["gameControllerRow", "gameControlsRow"])
            verify(!find("romControllerNote").visible)
            // The same as below, and still this game's own.
            given(racer, "own", "device:" + ds, { mappings: [to("l1", "l1")] })
            tryCompare(row(), "value", "Same as all games")
            Input.mockActiveInput(ds, "playstation")
            tryCompare(row(), "value", "Changed")
            Input.mockActiveInput(xbox, "xbox")
            tryCompare(row(), "value", "Same as all games", 2000, "the row follows the pad in the hand")
        }

        function test_a_roms_row_names_its_emulator() {
            start()
            given(duck, "emu", "", { mappings: [to("l1", "west")] })
            openOptions(rom)
            compare(row().value, "Same as all games", "no app is chosen")
            verify(!find("romControllerNote").visible)
            closeOptions()
            playWithDuck()
            openOptions(rom)
            compare(row().value, "Same as DuckStation")
            compare(find("romControllerNote").text, "What kind of controller this game sees is set on DuckStation's page.")
            verify(find("romControllerNote").visible)
            closeOptions()
            openOptions(duck)
            compare(row().value, "Changed", "the emulator's own page edits its own")
        }

        function test_controls_that_cannot_be_read_dim_the_row() {
            start()
            Input.mockSetProfileStatus("ListProfiles", "failed")
            openOptions(racer)
            compare(row().value, "Not available")
            verify(row().dimmed)
            keyClick(Qt.Key_Return)
            compare(tc.shell.currentPage, "gameOptions")
            compare(Notifications.model.get(0).text, "Controllers can't be read right now")
            Input.mockSetProfileStatus("ListProfiles", "")
            keyClick(Qt.Key_Return)
            tryCompare(row(), "value", "Same as all games", 2000, "it asked again")
        }

        // The list is all the row needs: a game's page that could not read more than that leaves it as it is.
        function test_the_row_stays_when_only_the_games_page_could_not_read() {
            start()
            openOptions(racer)
            Input.mockSetProfileStatus("GetEffectiveProfile", "failed")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "controls")
            tryVerify(() => findChild(find("page_controls"), "rowControlsRetry").activeFocus, 3000)
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "gameOptions")
            tryVerify(() => row().activeFocus, 2000, "Back lands on the row")
            compare(GameControls.loadState, "failed")
            compare(row().value, "Same as all games")
            verify(!row().dimmed)
        }

        // The line about the emulator's page is whole, with the row under it, where there is least room.
        function test_a_roms_line_fits_data() {
            const out = []
            for (const lang of ["en", "tr"])
                for (const scale of [100, 150, 200])
                    for (const h of [720, 1080])
                        out.push({ tag: lang + " " + h + " " + scale, lang: lang, scale: scale, h: h })
            return out
        }
        function test_a_roms_line_fits(data) {
            host.width = data.h * 16 / 9
            host.height = data.h
            DeviceSettings.language = data.lang
            start()
            Display.setUiScale(data.scale)
            tryCompare(Theme, "uiScale", data.scale / 100)
            playWithDuck()
            openOptions(rom)
            const note = find("romControllerNote")
            compare(note.text, data.lang === "tr" ? "Oyunun hangi kontrolcüyü gördüğü DuckStation sayfasında ayarlanır."
                                                  : "What kind of controller this game sees is set on DuckStation's page.")
            const view = find("gameOptionsBody").viewport
            const inView = item => item.mapToItem(view, 0, 0).y >= -0.5
                                   && item.mapToItem(view, 0, item.height).y <= view.height + 0.5
            tryVerify(() => inView(row()), 2000, "the row is whole in the pane")
            tryVerify(() => inView(note), 2000, "the line under it is whole in the pane")
            verify(note.mapToItem(view, 0, 0).y >= row().mapToItem(view, 0, row().height).y - 0.5, "under the row")
            verify(note.width <= view.width + 0.5 && note.implicitWidth > 0)
        }

        // The pad in the hand is never a guest's or another player's.
        function test_the_pad_in_the_hand() {
            start()
            compare(GameControls.padInHand.id, ControllerPads.controllers()[0].id, "a keyboard: the first one")
            Input.mockActiveInput(pro, "nintendo")
            tryVerify(() => GameControls.padInHand.id === pro)
            Input.joinPlayer(pro, "p3")
            tryVerify(() => Input.devices.find(d => d.id === pro).profile === "p3")
            verify(GameControls.padInHand.id !== pro, "Sam's now")
            for (const id of [ds, xbox])
                Input.mockRemoveDevice(id)
            tryVerify(() => Input.devices.length === 1)
            compare(GameControls.padInHand, null)
        }

        // ---- the pages ---------------------------------------------------------------------------------

        function test_a_games_page() {
            start()
            openOptions(racer)
            Input.mockClearProfileCalls()
            openControls()
            compare(methods().sort(), ["GetEffectiveProfile", "ListProfiles"], "a game without controls")
            compare(find("page_controls").title, "Turbo Racer · Buttons and sticks")
            compare(find("controlsGamesOnly").text, "Changes here count for Turbo Racer only. Menus keep their buttons.")
            compare(find("controlsBody").focusableRows().map(r => r.objectName),
                    ["rowAppliesTo", "rowLayout", "rowRemap", "rowLeftStick", "rowRightStick"], "no Export, Import or Reset")
            verify(!find("rowNoDrive").visible)
            compare(find("rowLayout").options.map(o => o.label), ["Same as all games", "By position", "Nintendo labels"])
            compare(find("rowLayout").currentLabel, "Same as all games")
            for (const name of ["rowRemap", "rowLeftStick", "rowRightStick"])
                compare(find(name).value, "Same as all games", name)
            focusRow("rowLayout")
            keyClick(Qt.Key_Right)
            settled()
            compare(find("rowLayout").currentLabel, "By position", "stored, though it is the same")
            tryVerify(() => find("rowReset").visible)
            compare(find("rowReset").label, "Reset these controls")
            // The stick page of the same game, and back.
            focusRow("rowLeftStick")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "controlsStick")
            tryVerify(() => find("rowInner") && find("rowInner").activeFocus, 2000)
            compare(find("page_controlsStick").title, "Turbo Racer · Left stick")
            settled()
            compare(methods().filter(m => m === "GetEffectiveProfile").length, 1, "what lies below is asked once")
            keyClick(Qt.Key_Right)
            settled()
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "controls")
            tryCompare(find("rowLeftStick"), "value", "Changed")
            compare(GameControls.item, racer)
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "gameOptions")
            tryVerify(() => row().activeFocus, 2000, "Back lands on the row")
            compare(row().value, "Changed")
            compare(tc.shell.focusRepairs, 0)
        }

        // L1 is made L1 over an L1 that all games changed: a button pressed for itself is a value here.
        function test_a_button_can_be_set_to_itself() {
            start()
            given("", "controls-all", "", { mappings: [to("l1", "west")] })
            openOptions(racer)
            openControls()
            focusRow("rowRemap")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "controlsRemap")
            tryVerify(() => find("remap_south") && find("remap_south").activeFocus, 2000)
            compare(find("controlsGamesOnly") !== null, true)
            tryVerify(() => GameControls.ready)
            focusRow("remap_l1")
            compare(find("remap_l1").targetName, GameControls.buttonName("west", GameControls.pad.family), "all games'")
            verify(!find("remap_l1").changed, "not set here")
            keyClick(Qt.Key_Return)
            const pad = GameControls.pad.id
            tryVerify(() => find("remapCapture") && find("remapCapture").shown && Input.mockTestRunning(pad), 2000)
            Input.mockTestInput(pad, "l1", 1, "raw:pad:1:310")
            Input.mockTestInput(pad, "l1", 0, "raw:pad:1:310")
            tryVerify(() => find("remap_l1").activeFocus, 3000)
            compare(find("remap_l1").targetName, GameControls.buttonName("l1", GameControls.pad.family))
            verify(find("remap_l1").changed)
            settled()
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "controls")
            tryCompare(find("rowRemap"), "value", "1 changed")
        }

        function test_the_values_name_the_emulator_where_it_has_its_own() {
            start()
            playWithDuck()
            given(duck, "emu", "", { inherits: "nintendo", settings: { left_stick: { inner_deadzone: 0.2 } } })
            openOptions(rom)
            openControls()
            compare(find("controlsGamesOnly").text, "Changes here count for " + Library.item(rom).title + " only. Menus keep their buttons.")
            compare(find("rowLayout").currentLabel, "Same as DuckStation")
            compare(find("rowRemap").value, "Same as all games")
            compare(find("rowLeftStick").value, "Same as DuckStation")
            compare(find("rowRightStick").value, "Same as all games")
        }

        // The title is the only place a stick's page has for the name: the whole of it at every size.
        function test_a_sticks_title_has_room_for_the_games_name_data() {
            return [{ tag: "en", lang: "en", stick: "Left stick" }, { tag: "tr", lang: "tr", stick: "Sol çubuk" }]
        }
        function test_a_sticks_title_has_room_for_the_games_name(data) {
            host.width = 1920
            host.height = 1080
            DeviceSettings.language = data.lang
            start()
            Display.setUiScale(200)
            tryCompare(Theme, "uiScale", 2)
            tc.shell.openPage("controlsStick", { id: ds, side: "left", item: racer, title: "Turbo Racer" })
            tryCompare(tc.shell, "currentPage", "controlsStick")
            const page = find("page_controlsStick")
            const heading = findChild(page, "pageTitle")
            tryCompare(heading, "text", "Turbo Racer · " + data.stick)
            verify(heading.width <= page.width - 2 * page.marginX, "in the safe area")
        }

        function test_an_emulators_page_speaks_of_its_games() {
            start()
            openOptions(duck)
            openControls()
            compare(find("controlsGamesOnly").text,
                    "Changes here count for DuckStation and the games it runs. Menus keep their buttons.")
            given(duck, "other", "device:" + (GameControls.pad.id === pro ? ds : pro), { mappings: [to("l1", "west")] })
            tryVerify(() => find("otherPadNote").visible, 2000)
            compare(find("otherPadNote").text, "Changes here don't reach " + ControllerPads.controllers().find(p => p.id !== GameControls.pad.id && p.id === (GameControls.pad.id === pro ? ds : pro)).name + ".")
        }

        // Rows that could do nothing are not shown: each page says why, and asks again.
        function test_a_page_that_cannot_read_the_controls_says_so_data() {
            return [{ tag: "controls", page: "controls", pane: "controlsBody", first: "rowAppliesTo", method: "GetEffectiveProfile" },
                    { tag: "remap", page: "controlsRemap", pane: "remapBody", first: "remap_south", method: "GetEffectiveProfile" },
                    { tag: "stick", page: "controlsStick", pane: "stickBody", first: "rowInner", method: "GetEffectiveProfile" },
                    { tag: "no list", page: "controlsStick", pane: "stickBody", first: "rowInner", method: "ListProfiles" }]
        }
        function test_a_page_that_cannot_read_the_controls_says_so(data) {
            start()
            given(racer, "own", "", { mappings: [to("l1", "west")] })
            GameControls.show(ds, puzzle)           // nothing of the game's page is known or on its way
            tryVerify(() => GameControls.ready && GameControls.profiles.some(r => r.id === "own" && r.assigned))
            Input.mockSetProfileStatus(data.method, "failed")
            tc.shell.openPage(data.page, { id: ds, item: racer, side: "left", title: "Turbo Racer" })
            tryCompare(tc.shell, "currentPage", data.page)
            tryVerify(() => find("rowControlsRetry") && find("rowControlsRetry").activeFocus, 3000, "the focus is on Try again")
            verify(!find(data.pane).visible)
            if (data.page === "controlsStick") {
                verify(!find("stickPreview").visible, "no curve that was not read")
                verify(!Input.mockTestRunning(ds), "and nothing reads the stick")
            }
            compare(find("rowControlsUnread").label, "Controllers can't be read right now.")
            compare(find("page_" + data.page).hints.map(h => h.text), ["Select", "Back"])
            keyClick(Qt.Key_Return)
            tryVerify(() => find("rowControlsRetry").activeFocus)
            Input.mockSetProfileStatus(data.method, "")
            keyClick(Qt.Key_Return)
            tryVerify(() => find(data.first).activeFocus, 3000, "the rows are back, with the focus")
            verify(!find("controlsUnread").visible)
            if (data.page === "controlsStick")
                tryVerify(() => find("stickPreview").visible && Input.mockTestRunning(ds), 2000, "the preview is back")
            settled()
            compare(tc.shell.focusRepairs, 0)
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("page_" + data.page) === null, 3000)
        }

        // Something over the page took the editor to all games: the page takes it back.
        function test_the_page_is_on_its_game_again_when_it_is_uncovered() {
            start()
            openOptions(racer)
            openControls()
            tc.shell.openPage("controller", { id: pro })
            tryCompare(tc.shell, "currentPage", "controller")
            tryCompare(GameControls, "item", "")
            tc.shell.closePage()
            tryCompare(tc.shell, "currentPage", "controls")
            tryCompare(GameControls, "item", racer)
            settled()
            GameControls.setTarget("l1", "west")
            settled()
            verify(GameControls.profiles.some(r => r.scope_id === racer && r.assigned))
            verify(!GameControls.profiles.some(r => r.scope === "global"))
        }

        // Another pad's controls, or a game's, lay over a controller's own page: its layout row works again after them.
        function test_a_controllers_page_is_on_its_pad_again_when_it_is_uncovered() {
            start()
            tc.shell.openPage("controller", { id: pro })
            tryCompare(tc.shell, "currentPage", "controller")
            tryVerify(() => find("page_controller").layoutAvailable, 2000)
            for (const over of [{ id: ds }, { id: pro, item: racer }]) {
                tc.shell.openPage("controls", over)
                tryCompare(tc.shell, "currentPage", "controls")
                tryVerify(() => GameControls.padId === over.id && GameControls.item === (over.item ?? "") && GameControls.ready)
                tc.shell.closePage()
                tryCompare(tc.shell, "currentPage", "controller")
                tryVerify(() => GameControls.padId === pro && GameControls.item === "" && GameControls.ready, 2000)
                tryVerify(() => find("page_controller").layoutAvailable, 2000)
            }
            GameControls.setLayout("nintendo")
            settled()
            compare(GameControls.profiles.filter(r => r.assigned).map(r => r.scope + " " + r.slot), ["global device:" + pro])
        }

        // ---- another controller ------------------------------------------------------------------------

        function test_the_line_about_another_controller() {
            start()
            Input.mockActiveInput(ds, "playstation")
            openOptions(racer)
            openControls()
            const line = () => find("otherPadNote").visible
            verify(!line(), "no controls at all")
            given(racer, "all", "", { mappings: [to("l1", "west")] })
            tryVerify(() => GameControls.hasProfile)
            verify(!line(), "the same one for every controller")
            given(racer, "theirs", "device:" + xbox, { mappings: [to("l1", "north")] })
            tryVerify(line, 2000)
            compare(GameControls.appliesValue, "all")
            compare(find("otherPadNote").text, ControllerPads.controllers().find(p => p.id === xbox).name
                                               + " has its own settings; changes here don't reach it.")
            given(racer, "theirs", "device:" + xbox, {})
            Input.assignProfile("p2", racer, "device:" + xbox, "")
            tryVerify(() => !line(), 2000)
            given(racer, "empty", "device:" + ds, {})
            tryVerify(line, 2000, "the others have another")
            tryVerify(() => GameControls.appliesValue === "device:" + ds, 2000)
            compare(find("otherPadNote").text, "Changes here don't reach " + [ds, xbox, pro].filter(id => id !== GameControls.pad.id).map(id => ControllerPads.controllers().find(p => p.id === id)).sort((a, b) => ControllerPads.controllers().findIndex(p => p.id === a.id) - ControllerPads.controllers().findIndex(p => p.id === b.id)).map(p => p.name).join(", ") + ".")
            Input.joinPlayer(xbox, "p1")
            Input.joinPlayer(pro, "p3")
            tryVerify(() => !line(), 2000, "another player's controller has that player's controls")
        }

        function test_a_guests_controller_counts_by_the_guests_rule() {
            start()
            Input.mockActiveInput(ds, "playstation")
            Input.mockRemoveDevice(pro)
            Profiles.createGuest()
            tryVerify(() => Profiles.guests.length === 1)
            const guest = Profiles.guests[0].id
            Input.mockGuest(guest, true)
            Input.joinPlayer(xbox, guest)
            tryVerify(() => Input.devices.find(d => d.id === xbox).profile === guest)
            openOptions(racer)
            openControls()
            given(racer, "all", "", { mappings: [to("l1", "west")] })
            given(racer, "pad", "device:" + xbox, { mappings: [to("l1", "north")] })
            tryVerify(() => GameControls.profiles.some(r => r.id === "pad" && r.assigned))
            verify(!find("otherPadNote").visible, "the guest has the one for all controllers, as this pad")
            given(racer, "family", "family:xbox", {})
            tryVerify(() => find("otherPadNote").visible, 2000)
            Profiles.removeGuest(guest)
        }

        // ---- one button back (RUY-2500) -----------------------------------------------------------------

        function openRemap() {
            focusRow("rowRemap")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "controlsRemap")
            tryVerify(() => find("remap_south") && find("remap_south").activeFocus, 2000)
            tryVerify(() => GameControls.ready)
        }
        function openCapture() {
            keyClick(Qt.Key_Return)
            const pad = GameControls.pad.id
            tryVerify(() => find("remapCapture") && find("remapCapture").shown && Input.mockTestRunning(pad), 2000)
            return pad
        }

        // A button the game stores, made through the capture: L1 as Square.
        function storeL1(pad) {
            Input.mockTestInput(pad, "west", 1, "raw:pad:1:308")
            Input.mockTestInput(pad, "west", 0, "raw:pad:1:308")
            tryVerify(() => find("remap_l1").activeFocus, 3000)
            settled()
            verify(find("remap_l1").changed)
        }
        function hintTexts() {
            return find("page_controlsRemap").hints.map(h => h.text)
        }

        function test_options_takes_one_button_back_data() {
            return [{ tag: "a game en", item: racer, lang: "en", hint: "Same as all games", toast: "L1: same as all games",
                      value: "Same as all games" },
                    { tag: "a game tr", item: racer, lang: "tr", hint: "Tüm oyunlarla aynı", toast: "L1: tüm oyunlarla aynı",
                      value: "Tüm oyunlarla aynı" },
                    { tag: "a ROM", item: rom, lang: "en", hint: "Same as DuckStation", toast: "L1: same as DuckStation",
                      value: "Same as DuckStation" }]
        }
        function test_options_takes_one_button_back(data) {
            DeviceSettings.language = data.lang
            start()
            if (data.item === rom) {
                playWithDuck()
                given(duck, "emu", "", { mappings: [to("r1", "west")] })
            }
            openOptions(data.item)
            openControls()
            openRemap()
            focusRow("remap_l1")
            verify(!hintTexts().includes(data.hint), "nothing is stored for the button yet")
            keyClick(Qt.Key_Menu)
            verify(find("remap_l1").activeFocus && !GameControls.busy, "Options does nothing then")
            storeL1(openCapture())
            compare(hintTexts().length, 3)
            compare(hintTexts()[1], data.hint)
            clearToasts()
            keyClick(Qt.Key_Menu)
            settled()
            verify(find("remap_l1").activeFocus, "the focus stays on the row")
            verify(!find("remap_l1").changed)
            compare(hintTexts().length, 2)
            tryVerify(() => Notifications.model.count > 0, 2000)
            compare(Notifications.model.get(0).text, data.toast)
            compare(GameControls.profiles.filter(r => GameControls.isOf(r, data.item)).length, 0, "nothing stays stored")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "controls")
            tryCompare(find("rowRemap"), "value", data.value)
            compare(tc.shell.focusRepairs, 0)
        }

        // A face button of a game with its own layout goes back to that layout, not to all games.
        function test_a_face_button_goes_back_to_the_games_own_layout() {
            start()
            given(racer, "own", "", { inherits: "nintendo", mappings: [to("south", "west")] })
            openOptions(racer)
            openControls()
            openRemap()
            verify(find("remap_south").activeFocus)
            compare(hintTexts()[1], "Same as the button layout")
            keyClick(Qt.Key_Menu)
            settled()
            compare(find("remap_south").targetPosition, "east", "the game's Nintendo labels")
            tryVerify(() => Notifications.model.count > 0, 2000)
            compare(Notifications.model.get(0).text, GameControls.buttonName("south", GameControls.pad.family)
                                                     + ": same as the button layout")
        }

        // No pad: the row is dimmed, names no way back and takes no Options, though the game stores the button.
        function test_without_a_pad_a_row_takes_nothing_back() {
            start()
            given(racer, "own", "", { mappings: [to("l1", "west")] })
            for (const id of [ds, xbox, pro])
                Input.mockRemoveDevice(id)
            tryVerify(() => Input.devices.length === 0)
            tc.shell.openPage("controlsRemap", { item: racer, title: "Turbo Racer" })
            tryCompare(tc.shell, "currentPage", "controlsRemap")
            tryVerify(() => find("remap_l1") !== null && GameControls.ownMapping("l1") !== null, 3000)
            focusRow("remap_l1")
            verify(find("remap_l1").dimmed)
            verify(!hintTexts().includes("Same as all games"), hintTexts().join(", "))
            Input.mockClearProfileCalls()
            keyClick(Qt.Key_Menu)
            wait(100)                           // nothing to wait for: nothing is asked
            compare(methods(), [])
            compare(GameControls.profiles.filter(r => GameControls.isOf(r, racer)).length, 1, "still stored")
        }

        // ---- whose controls (RUY-2500) -----------------------------------------------------------------

        function test_the_pages_say_whose_controls_these_are_data() {
            return [{ tag: "en a game", item: racer, lang: "en", text: "These are Ada's controls. Yours don't change here." },
                    { tag: "tr all games", item: "", lang: "tr", text: "Kontroller: Ada. Sizinkiler burada değişmez." }]
        }
        function test_the_pages_say_whose_controls_these_are(data) {
            DeviceSettings.language = data.lang
            start()
            const own = ControllerPads.controllers()[0].id
            Input.joinPlayer(pro, "p3")
            tryVerify(() => Input.devices.find(d => d.id === pro).profile === "p3")
            const pages = [["controls", "controlsBody", "rowAppliesTo"], ["controlsRemap", "remapBody", "remap_south"],
                           ["controlsStick", "stickBody", "rowInner"]]
            for (const [key, body, first] of pages) {
                tc.shell.openPage(key, { id: ds, item: data.item, side: "left", title: data.item === "" ? "" : "Turbo Racer" })
                tryCompare(tc.shell, "currentPage", key)
                tryVerify(() => find(first) && find(first).activeFocus, 3000, "the focus is on the first row")
                const note = () => findChild(find("page_" + key), key === "controlsStick" ? "whoseLine" : "controlsWhose")
                const profile = () => key === "controlsStick" ? null : findChild(find("page_" + key), "controlsProfileName")
                verify(!note().visible, key + ": player 1 navigates")
                verify(profile() === null || profile().visible)
                Input.setNavigator(pro)
                tryVerify(() => note().visible, 2000, key)
                compare(note().text, data.text)
                verify(profile() === null || !profile().visible, "no Profile line beside it")
                verify(find(first).activeFocus, "the focus stays")
                Input.setNavigator("")
                tryVerify(() => !note().visible, 2000, key)
                keyClick(Qt.Key_Escape)
                tryVerify(() => find("page_" + key) === null, 3000)
            }
        }

        // ---- stored here, or from below (RUY-2500) ------------------------------------------------------

        function test_a_sticks_page_says_which_values_are_stored_here_data() {
            return [{ tag: "en", lang: "en", here: "Changed · Ignores small moves", below: "Same as all games · Full tilt before the edge" },
                    { tag: "tr", lang: "tr", here: "Değiştirildi · Küçük kıpırtıyı yok sayar", below: "" }]
        }
        function test_a_sticks_page_says_which_values_are_stored_here(data) {
            DeviceSettings.language = data.lang
            start()
            given(racer, "own", "", { settings: { left_stick: { inner_deadzone: 0.2 } } })
            tc.shell.openPage("controlsStick", { id: ds, side: "left", item: racer, title: "Turbo Racer" })
            tryCompare(tc.shell, "currentPage", "controlsStick")
            tryVerify(() => find("rowInner") && find("rowInner").activeFocus, 3000)
            tryVerify(() => find("rowInner").detail !== "", 2000)
            wait(100)
            compare(find("rowInner").detail, data.here, find("rowInner").detail)
            if (data.below !== "")
                compare(find("rowOuter").detail, data.below)
            else
                verify(find("rowOuter").detail.startsWith("Tüm oyunlarla aynı · "), find("rowOuter").detail)
            focusRow("rowOuter")
            keyClick(Qt.Key_Right)
            tryVerify(() => find("rowOuter").detail.startsWith(data.lang === "tr" ? "Değiştirildi · " : "Changed · "), 3000)
        }

        // ---- Applies to asks (RUY-2500) ----------------------------------------------------------------

        function test_applies_to_asks_with_the_focus_on_cancel_data() {
            return [{ tag: "a game en", item: racer, lang: "en", title: "Replace the settings for All controllers?",
                      detail: "What you see here takes their place. This can't be undone.", button: "Replace" },
                    { tag: "all games tr", item: "", lang: "tr", title: "Tüm kontrolcüler için ayarların üzerine yazılsın mı?",
                      detail: "Burada gördükleriniz onların yerini alır. Bu geri alınamaz.", button: "Üzerine yaz" }]
        }
        function test_applies_to_asks_with_the_focus_on_cancel(data) {
            DeviceSettings.language = data.lang
            start()
            const wide = data.item === "" ? "controls-all" : "wide"
            given(data.item, wide, "", { mappings: [to("l1", "south")] })
            given(data.item, "own", "device:" + ds, { mappings: [to("l1", "west")] })
            tc.shell.openPage("controls", { id: ds, item: data.item, title: data.item === "" ? "" : "Turbo Racer" })
            tryCompare(tc.shell, "currentPage", "controls")
            tryVerify(() => find("rowAppliesTo") && find("rowAppliesTo").activeFocus, 3000)
            tryVerify(() => GameControls.ready && GameControls.appliesValue === "device:" + ds, 3000)
            Input.mockClearProfileCalls()
            keyClick(Qt.Key_Right)          // past the last choice: All controllers
            const dialog = () => find("controlsResetConfirm")
            tryVerify(() => dialog() && dialog().shown, 2000)
            compare(findChild(dialog(), "powerConfirmTitle").text, data.title)
            compare(findChild(dialog(), "powerConfirmDetail").text, data.detail)
            compare(findChild(dialog(), "powerConfirmLabel").text, data.button)
            verify(findChild(dialog(), "powerCancel").activeFocus, "the safe answer has the focus")
            keyClick(Qt.Key_Return)
            tryVerify(() => !dialog().shown && find("rowAppliesTo").activeFocus, 2000)
            compare(GameControls.appliesValue, "device:" + ds)
            compare(find("rowAppliesTo").value, "device:" + ds, "the row shows what is so")
            compare(methods().filter(m => m === "SaveProfile").length, 0)
            keyClick(Qt.Key_Right)
            tryVerify(() => dialog().shown, 2000)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(GameControls, "appliesValue", "all", 3000)
            settled()
            tryVerify(() => find("rowAppliesTo").activeFocus, 2000)
            compare(find("rowAppliesTo").value, "all")
        }

        // A Hub opened before the answer: no question under it, and the row shows what is so.
        function test_a_hub_over_the_page_leaves_no_value_that_was_not_applied() {
            start()
            given(racer, "wide", "", { mappings: [to("l1", "south")] })
            given(racer, "own", "device:" + ds, { mappings: [to("l1", "west")] })
            tc.shell.openPage("controls", { id: ds, item: racer, title: "Turbo Racer" })
            tryCompare(tc.shell, "currentPage", "controls")
            tryVerify(() => find("rowAppliesTo") && find("rowAppliesTo").activeFocus, 3000)
            tryVerify(() => GameControls.ready && GameControls.appliesValue === "device:" + ds, 3000)
            Input.mockHoldGets(true)
            keyClick(Qt.Key_Right)
            compare(find("rowAppliesTo").value, "all", "the step, while the other profile is read")
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("page_controls").covered, 2000)
            Input.mockHoldGets(false)
            tryCompare(find("rowAppliesTo"), "value", "device:" + ds, 2000)
            verify(find("controlsResetConfirm") === null || !find("controlsResetConfirm").shown)
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("rowAppliesTo").activeFocus, 3000)
            compare(GameControls.appliesValue, "device:" + ds)
        }

        // ---- Reset -------------------------------------------------------------------------------------

        function test_reset_names_what_applies_then_data() {
            return [
                { tag: "a game", item: racer, app: false, title: "Reset controls for this game?",
                  detail: "This game then uses your controls for all games, on every controller." },
                { tag: "a ROM over its emulator", item: rom, app: true, title: "Reset controls for this game?",
                  detail: "This game then uses the controls of DuckStation, on every controller." },
                { tag: "an emulator", item: duck, app: false, title: "Reset controls for DuckStation?",
                  detail: "DuckStation and the games it runs then use your controls for all games. Games with their own controls keep them." }
            ]
        }
        function test_reset_names_what_applies_then(data) {
            start()
            playWithDuck()
            if (data.app)
                given(duck, "emu", "", { mappings: [to("l1", "west")] })
            given(data.item, "own", "", { mappings: [to("l1", "north")] })
            openOptions(data.item)
            compare(row().value, "Changed")
            openControls()
            focusRow("rowReset")
            keyClick(Qt.Key_Return)
            const dialog = find("controlsResetConfirm")
            tryVerify(() => dialog.shown, 2000)
            compare(findChild(dialog, "powerConfirmTitle").text, data.title)
            compare(findChild(dialog, "powerConfirmDetail").text, data.detail)
            compare(findChild(dialog, "powerConfirmLabel").text, "Reset controls")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !dialog.shown && find("rowReset").activeFocus, 2000)
            compare(methods().filter(m => m === "ForgetItemControls").length, 0)
            keyClick(Qt.Key_Return)
            tryVerify(() => dialog.shown, 2000)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            // The row goes with the profile it was for: the focus is on the row above.
            tryVerify(() => !find("rowReset").visible, 3000)
            tryVerify(() => find("rowRightStick").activeFocus, 2000, "never on a row that is gone")
            compare(methods().filter(m => m === "ForgetItemControls").length, 1)
            settled()
            compare(find("rowRemap").value, data.app ? "Same as DuckStation" : "Same as all games")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "gameOptions")
            tryVerify(() => row().activeFocus, 2000, "Back lands on the row")
            compare(row().value, data.app ? "Same as DuckStation" : "Same as all games")
        }

        // ---- a full store ------------------------------------------------------------------------------

        function test_the_title_of_a_full_store_is_whole_data() {
            return [{ tag: "en", title: "No room for more controls" }, { tag: "tr", title: "Kontroller için yer kalmadı" }]
        }
        function test_the_title_of_a_full_store_is_whole(data) {
            DeviceSettings.language = data.tag
            start()
            GameControls.showRefusedToast(GameControls.padKey, "full")
            tryVerify(() => find("toastText") !== null, 2000)
            const title = find("toastText")
            tryCompare(title, "text", data.title)
            tryVerify(() => title.width > 0)
            verify(title.implicitWidth <= title.width + 0.5 && !title.truncated, title.implicitWidth + " in " + title.width)
        }

        // ---- the cost ----------------------------------------------------------------------------------

        function test_forty_games_with_controls_cost_no_call_more() {
            start()
            for (let i = 0; i < 40; ++i)
                given("flatpak:org.example.Game" + i, "g" + i, "", { mappings: [to("l1", "west")] })
            given("", "controls-all", "", { mappings: [to("r1", "west")] })     // nothing is read of it for the row
            given(racer, "own", "", { mappings: [to("l1", "west")] })
            Input.mockClearProfileCalls()
            openOptions(racer)
            compare(methods(), ["ListProfiles"])
            Input.mockClearProfileCalls()
            openControls()
            compare(methods().sort(), ["GetEffectiveProfile", "GetProfile", "ListProfiles"])
        }

        // ---- Screenshots (dev.ps1 shots) ---------------------------------------------------------------

        function settle() { wait(700) }

        // RUY-2500's states: the other controller named, whose controls, a stick's stored values, the capture's offer and
        // the Applies to question.
        function test_zz_one_game_screenshots_data() {
            return [{ tag: "en-100", lang: "en", scale: 100, edge: 0.05 }, { tag: "tr-100-edge", lang: "tr", scale: 100, edge: 0.1 },
                    { tag: "tr-200-edge", lang: "tr", scale: 200, edge: 0.1 }]
        }
        function test_zz_one_game_screenshots(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const shot = name => {
                settle()
                grabImage(tc.shell).save(shotsDir + "/gamecontrols-" + name + "-" + data.tag + ".png")
            }
            host.width = 1920
            host.height = 1080
            DeviceSettings.language = data.lang
            DeviceSettings.overscan = data.edge
            start()
            Display.setUiScale(data.scale)
            tryCompare(Theme, "uiScale", data.scale / 100)
            given(racer, "wide", "", { mappings: [to("l1", "south")], settings: { left_stick: { inner_deadzone: 0.2 } } })
            given(racer, "own", "device:" + ds, { mappings: [to("l1", "west")], settings: { left_stick: { inner_deadzone: 0.2 } } })
            Input.joinPlayer(pro, "p3")
            tryVerify(() => Input.devices.find(d => d.id === pro).profile === "p3")
            Input.setNavigator(pro)
            tc.shell.openPage("controls", { id: ds, item: racer, title: "Turbo Racer" })
            tryCompare(tc.shell, "currentPage", "controls")
            tryVerify(() => find("rowAppliesTo") && find("rowAppliesTo").activeFocus && GameControls.ready, 3000)
            tryVerify(() => find("otherPadNote").visible, 2000)
            shot("whose-other")
            keyClick(Qt.Key_Right)
            tryVerify(() => find("controlsResetConfirm") && find("controlsResetConfirm").shown, 3000)
            shot("replace")
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("rowAppliesTo").activeFocus, 2000)
            focusRow("rowRemap")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "controlsRemap")
            tryVerify(() => find("remap_south") && find("remap_south").activeFocus && GameControls.ready, 3000)
            focusRow("remap_l1")
            shot("remap-back")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "controls")
            tryVerify(() => find("rowRemap").activeFocus, 2000)
            focusRow("rowLeftStick")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "controlsStick")
            tryVerify(() => find("rowInner") && find("rowInner").activeFocus && GameControls.ready, 3000)
            shot("stick-origin")
            focusRow("rowCurve")
            shot("stick-origin-low")
        }

        function test_zz_screenshots_data() {
            return [{ tag: "en-1080", lang: "en", w: 1920, h: 1080, scale: 100 }, { tag: "tr-1080", lang: "tr", w: 1920, h: 1080, scale: 100 },
                    { tag: "en-720", lang: "en", w: 1280, h: 720, scale: 100 }, { tag: "tr-720", lang: "tr", w: 1280, h: 720, scale: 100 },
                    { tag: "en-200", lang: "en", w: 1920, h: 1080, scale: 200 }, { tag: "tr-200", lang: "tr", w: 1920, h: 1080, scale: 200 },
                    { tag: "daylight-en-1080", lang: "en", w: 1920, h: 1080, scale: 100, theme: "daylight" },
                    { tag: "daylight-tr-200", lang: "tr", w: 1920, h: 1080, scale: 200, theme: "daylight" }]
        }
        function test_zz_screenshots(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const shot = name => {
                settle()
                grabImage(tc.shell).save(shotsDir + "/gamecontrols-" + name + "-" + data.tag + ".png")
            }
            const askReset = name => {
                focusRow("rowReset")
                keyClick(Qt.Key_Return)
                tryVerify(() => find("controlsResetConfirm").shown, 2000)
                shot(name)
                keyClick(Qt.Key_Escape)
                tryVerify(() => find("rowReset").activeFocus, 2000)
            }
            const leave = () => {
                keyClick(Qt.Key_Escape)
                tryCompare(tc.shell, "currentPage", "gameOptions")
                tryVerify(() => row().activeFocus, 2000)
                closeOptions()
            }
            host.width = data.w
            host.height = data.h
            DeviceSettings.language = data.lang
            DeviceSettings.theme = data.theme ?? "dreamglass"
            start()
            Display.setUiScale(data.scale)
            tryCompare(Theme, "uiScale", data.scale / 100)
            Input.mockActiveInput(ds, "playstation")
            playWithDuck()
            openOptions(racer)
            shot("row-same")
            openControls()
            shot("game")
            GameControls.setTarget("l1", "west")
            settled()
            given(racer, "wide", "", { mappings: [to("l1", "north")] })
            tryVerify(() => find("otherPadNote").visible)
            shot("other-pad")
            askReset("reset-all-games")
            Input.mockSetProfileStatusOnce("SaveProfile", "full")
            focusRow("rowLayout", Qt.Key_Up)
            keyClick(Qt.Key_Right)
            tryVerify(() => Notifications.model.count > 0, 2000)
            shot("full")
            clearToasts()
            leave()
            openOptions(racer)
            shot("row-changed")
            closeOptions()
            given(duck, "emu", "", { mappings: [to("l1", "west")] })
            openOptions(rom)
            shot("row-emulator")
            openControls()
            GameControls.setTarget("l1", "north")
            settled()
            shot("rom")
            focusRow("rowLeftStick")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "controlsStick")
            shot("stick")
            Input.mockSetProfileStatus("ListProfiles", "failed")
            GameControls.refresh()
            tryVerify(() => find("page_controlsStick").unread)
            shot("stick-unread")
            Input.mockSetProfileStatus("ListProfiles", "")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("rowInner").activeFocus, 2000)
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "controls")
            askReset("reset-emulator")
            leave()
            openOptions(duck)
            openControls()
            shot("emulator")
            given(duck, "pad", "device:" + pro, { mappings: [to("l1", "south")] })
            tryVerify(() => find("otherPadNote").visible)
            shot("emulator-other-pad")
            askReset("reset-app")
        }
    }
}
