import QtQuick
import QtTest
import RuyaShell

// A ROM game's options (RUY-1415, PW-3a; 04 §5.6, 02 §1.8): the gear beside Play on the game page, the game options
// page with its Play with row, and the Play with picker, against the mock's "playwith" scenario: Ashen Odyssey
// (PlayStation) has two candidates, DuckStation and Mednafen; Cosmic Kart (Super Nintendo) one, Mednafen. Choices go
// through Library1 SetPlayWith (the mock keeps Library1's layers and order). Controller keys only. Signs in as "Ada"
// (p2, no PIN).
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    SignalSpy { id: storedSpy; target: Library; signalName: "playWithSet" }
    SignalSpy { id: answeredSpy; target: Library; signalName: "playWithAnswered" }
    SignalSpy { id: launchSpy; target: Library; signalName: "launchRequested" }

    TestCase {
        id: tc
        name: "GameOptions"
        when: windowShown

        readonly property string setId: "rom:0123456789abcdef0123456789abcdef"
        readonly property string kartId: "rom:fedcba9876543210fedcba9876543210"
        readonly property string duck: "org.example.DuckStation"
        readonly property string mednafen: "org.example.Mednafen"
        property Shell shell: null

        function find(name) { return findChild(tc.shell, name) }
        function optionsPage() { return find("page_gameOptions") }
        function picker() { return find("playWithPicker") }
        function row() { return find("playWithRow") }
        // The key, app, all and status of the `i`th playWithSet as an array (a SignalSpy keeps an Arguments object).
        function stored(i) { return Array.from(storedSpy.signalArguments[i]).slice(0, 4) }
        function lastToast() { return Notifications.model.get(Notifications.model.count - 1) }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.language = "en"
            Library.resetMockForTests("playwith")
            Session.mockReset()
            storedSpy.clear()
            answeredSpy.clear()
            launchSpy.clear()
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }

        function cleanup() {
            DeviceSettings.language = "en"
            host.width = 1280
            host.height = 720
        }

        function start(scenario) {
            Library.resetMockForTests(scenario ?? "playwith")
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
            tryVerify(() => Library.items.length >= 12, 2000, "the library with its ROM entries")
            tryVerify(() => find("homeDetails").activeFocus || find("homePlay").activeFocus, 2000, "Home has the focus")
            wait(50)                // the Return that signed in has been released
        }

        function hintVerbs() {
            const bar = find("hintBar")
            const parts = []
            for (const b of ["accept", "back", "options"]) {
                const h = findChild(bar, "hint_" + b)
                if (h)
                    parts.push(b + " " + h.verb)
            }
            return parts.join("|")
        }

        // Stores a choice as the test's set-up (not through the UI) and waits for its "ok".
        function store(key, app, all) {
            const n = storedSpy.count
            Library.setPlayWith(key, app, all)
            tryVerify(() => storedSpy.count === n + 1)
            compare(storedSpy.signalArguments[n][3], "ok", "set-up " + key + " " + app)
        }

        // [status, app, origin] of Library1 PlayWith for the signed-in profile now.
        function resolved(item) {
            const n = answeredSpy.count
            Library.playWith(item)
            tryVerify(() => answeredSpy.signalArguments.slice(n).some(a => a[0] === item))
            const a = answeredSpy.signalArguments.slice(n).filter(x => x[0] === item).pop()
            return [a[1], a[2], a[3]]
        }

        function openGamePage(id) {
            tc.shell.openPage("appDetail", { id: id })
            tryCompare(tc.shell, "currentPage", "appDetail")
            tryVerify(() => find("detailPrimary") && find("detailPrimary").activeFocus, 2000, "Play has the focus")
        }

        // Opens the options page of `id` and waits for Library1's two answers.
        function openOptions(id) {
            tc.shell.openPage("gameOptions", { id: id })
            tryCompare(tc.shell, "currentPage", "gameOptions")
            tryVerify(() => optionsPage() && optionsPage().playWith.ready, 2000, "Play with answered")
            tryVerify(() => row().activeFocus, 2000, "the Play with row has the focus")
            return optionsPage()
        }

        function closeOptions() {
            keyClick(Qt.Key_Escape)
            tryVerify(() => tc.shell.currentPage !== "gameOptions", 2000)
        }

        // [value, detail, kind] of the Play with row of `id`, on a page opened for it.
        function rowOf(id) {
            openOptions(id)
            const shown = [row().value, row().detail, row().kind]
            closeOptions()
            return shown
        }

        function openPicker() {
            keyClick(Qt.Key_Return)
            tryVerify(() => picker() && picker().shown, 2000, "the picker opens")
            tryVerify(() => picker().activeFocus, 2000)
            tryCompare(picker(), "opacity", 1)          // faded in: its rows are visible
            return picker()
        }

        function pickerRow(app) { return findChild(picker(), "playWithRow_" + app) }
        function focusedApp() {
            const rows = picker().rows
            return rows.find(a => pickerRow(a) && pickerRow(a).activeFocus)
                ?? (find("playWithAllProfiles").activeFocus ? "toggle" : find("playWithStore").activeFocus ? "store" : "")
        }

        // ---- The gear on the game page ----

        // Play, then the gear `spaceM` after it; Left/Right between them; Down from either continues to the same stop;
        // the gear names its verb; Accept opens the options page; Back returns to the gear.
        function test_the_gear_follows_play_and_opens_the_options_page() {
            start()
            openGamePage(tc.setId)
            const play = find("detailPrimary")
            const gear = find("detail_options")
            verify(gear, "a ROM game has the gear")
            compare(gear.iconName, "settings")
            compare(gear.Accessible.name, "Game options")
            fuzzyCompare(gear.width, Theme.rowHeight * tc.shell.u, 0.01, "the circle")
            fuzzyCompare(gear.x - (play.x + play.width), Theme.spaceM * tc.shell.u, 0.01, "spaceM after Play")
            keyClick(Qt.Key_Right)
            verify(gear.activeFocus, "Right moves to the gear")
            tryVerify(() => hintVerbs() === "accept Game options|back Back", 2000, "the gear names its verb: " + hintVerbs())
            keyClick(Qt.Key_Right)
            verify(gear.activeFocus, "the gear is the last button")
            keyClick(Qt.Key_Left)
            verify(play.activeFocus, "Left back to Play")
            keyClick(Qt.Key_Down)
            verify(find("fact_source").activeFocus, "Down from Play: the first fact")
            keyClick(Qt.Key_Right)
            verify(find("fact_system").activeFocus)
            keyClick(Qt.Key_Up)
            verify(play.activeFocus, "Up from the second fact enters the buttons on Play")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Down)
            verify(find("fact_source").activeFocus, "Down from the gear continues as from Play")
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Right)
            verify(gear.activeFocus)
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "gameOptions")
            compare(tc.shell.currentParams.id, tc.setId)
            tryVerify(() => row() && row().activeFocus, 2000, "the Play with row has the focus")
            compare(optionsPage().title, "Ashen Odyssey")
            compare(row().label, "Play with")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "appDetail")
            tryVerify(() => gear.activeFocus, 2000, "Back returns to the gear")
            compare(tc.shell.focusRepairs, 0)
            compare(launchSpy.count, 0, "nothing started")
        }

        function test_a_game_that_is_not_a_rom_has_no_gear() {
            start()
            openGamePage("flatpak:org.example.Racer")
            compare(find("detail_options"), null)
        }

        // ---- The Play with row by origin ----

        function test_the_row_follows_each_origin() {
            start()
            compare(rowOf(tc.setId), ["Choose", "Not chosen yet", "page"], "two candidates, nothing stored: choose")
            compare(rowOf(tc.kartId), ["Choose", "Not chosen yet", "page"], "the only candidate is no choice (Session1 does not start it)")
            store("system:psx", tc.duck, false)
            compare(rowOf(tc.setId), ["DuckStation", "Default for PlayStation", "page"], "system")
            store("system:psx", tc.duck, true)
            store("system:psx", "", false)
            compare(resolved(tc.setId), ["ok", tc.duck, "system_all"])
            compare(rowOf(tc.setId), ["DuckStation", "Default for PlayStation", "page"], "system_all")
            store("item:" + tc.setId, tc.mednafen, false)
            compare(rowOf(tc.setId), ["Mednafen", "This game only · default: DuckStation", "page"], "item")
            store("item:" + tc.setId, "", false)
            store("item:" + tc.setId, tc.mednafen, true)
            compare(resolved(tc.setId), ["ok", tc.mednafen, "item_all"])
            compare(rowOf(tc.setId), ["Mednafen", "This game only · default: DuckStation", "page"], "item_all")
            store("item:" + tc.kartId, tc.mednafen, false)
            compare(rowOf(tc.kartId), ["Mednafen", "This game only", "page"], "the only candidate chosen: no other default to name")
        }

        // RUY-1685: nothing installed, Accept opens the Store's apps that play the system (no picker); Back returns to
        // the row.
        function test_no_candidate_is_none_installed_and_opens_the_store() {
            start("roms")
            openOptions(tc.setId)
            compare(row().value, "None installed")
            compare(row().detail, "No app here plays PlayStation games")
            compare(row().kind, "page", "it leads to the Store")
            verify(find("playWithNote").visible)
            compare(find("playWithNote").text, "Install an app that plays PlayStation games to play this one.")
            compare(hintVerbs(), "accept Open|back Back")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "storeSystem")
            verify(!picker(), "no picker: nothing to pick")
            const store = find("page_storeSystem")
            compare(store.params.system, "psx")
            compare(store.title, "Apps that play PlayStation")
            tryVerify(() => find("appCard_" + tc.mednafen) && find("appCard_" + tc.mednafen).focused, 2000, "on the first card")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "gameOptions")
            tryVerify(() => row().activeFocus, 2000, "Back lands on Play with")
        }

        // RUY-1685: the picker's "Find more apps in the Store" (after the apps, before the toggle) closes it and opens
        // the Store's apps that play the system; Back returns to the options page with the focus on Play with.
        function test_the_store_row_opens_the_apps_that_play_the_system() {
            start()
            openOptions(tc.kartId)
            const p = openPicker()
            compare(p.rows, [tc.mednafen])
            const storeRow = find("playWithStore")
            verify(storeRow.visible)
            compare(storeRow.label, "Find more apps in the Store")
            compare(storeRow.detail, "Apps that play Super Nintendo")
            compare(storeRow.kind, "page")
            keyClick(Qt.Key_Down)
            compare(focusedApp(), "store")
            tryVerify(() => hintVerbs() === "accept Open|back Close", 2000, "the Store row opens a page: " + hintVerbs())
            keyClick(Qt.Key_Return)
            tryVerify(() => !picker().shown, 2000, "the picker closes")
            tryCompare(tc.shell, "currentPage", "storeSystem")
            compare(storedSpy.count, 0, "nothing stored")
            const store = find("page_storeSystem")
            compare(store.params.system, "snes")
            compare(store.title, "Apps that play Super Nintendo")
            tryVerify(() => find("appCard_" + tc.mednafen) && find("appCard_" + tc.mednafen).focused, 2000, "on the first card")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "gameOptions")
            tryVerify(() => row().activeFocus, 2000, "Back lands on Play with")
        }

        // ---- The picker ----

        // RUY-1706: A names what Accept does on each row: Select on an app, Open on "Find more apps in the Store" (it opens
        // a page), Toggle on "Use for all profiles".
        function test_the_hint_names_what_accept_does_on_each_row() {
            start()
            openOptions(tc.kartId)
            const p = openPicker()
            compare(focusedApp(), tc.mednafen)
            tryVerify(() => hintVerbs() === "accept Select|back Close", 2000, "an app row: " + hintVerbs())
            keyClick(Qt.Key_Down)
            compare(focusedApp(), "store")
            tryVerify(() => hintVerbs() === "accept Open|back Close", 2000, "the Store row: " + hintVerbs())
            keyClick(Qt.Key_Down)
            compare(focusedApp(), "toggle")
            tryVerify(() => hintVerbs() === "accept Toggle|back Close", 2000, "the toggle: " + hintVerbs())
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Up)
            compare(focusedApp(), tc.mednafen)
            tryVerify(() => hintVerbs() === "accept Select|back Close", 2000, "an app row again: " + hintVerbs())
            keyClick(Qt.Key_Escape)
            tryVerify(() => !p.shown)
        }

        function test_the_picker_lists_the_default_first_and_opens_on_the_current_row() {
            start()
            store("system:psx", tc.mednafen, false)
            openOptions(tc.setId)
            compare(hintVerbs(), "accept Change|back Back")
            const p = openPicker()
            compare(p.rows, [tc.mednafen, tc.duck], "the default first, then the others by name")
            compare(findChild(p, "playWithTitle").text, "Play with")
            compare(findChild(p, "playWithGame").text, "Ashen Odyssey · PlayStation")
            fuzzyCompare(findChild(p, "playWithPanel").width, 996 * tc.shell.u, 0.01)
            fuzzyCompare(pickerRow(tc.duck).width, 900 * tc.shell.u, 0.01)
            compare(pickerRow(tc.mednafen).label, "Mednafen")
            compare(pickerRow(tc.mednafen).detail, "Emulator · default for PlayStation")
            compare(pickerRow(tc.duck).detail, "Emulator")
            verify(pickerRow(tc.mednafen).current, "check_circle on the one in use")
            verify(findChild(pickerRow(tc.mednafen), "currentMark").visible)
            verify(!pickerRow(tc.duck).current)
            compare(focusedApp(), tc.mednafen, "the focus opens on it")
            const toggle = find("playWithAllProfiles")
            verify(toggle.visible)
            compare(toggle.label, "Use for all profiles")
            compare(toggle.detail, "Otherwise only for Ada")
            verify(!toggle.checked)
            compare(hintVerbs(), "accept Select|back Close")
            keyClick(Qt.Key_Up)
            compare(focusedApp(), tc.mednafen, "Up stops at the first row")
            keyClick(Qt.Key_Down)
            compare(focusedApp(), tc.duck)
            keyClick(Qt.Key_Down)
            compare(focusedApp(), "store", "the Store row after the apps")
            keyClick(Qt.Key_Down)
            compare(focusedApp(), "toggle")
            keyClick(Qt.Key_Down)
            compare(focusedApp(), "toggle", "Down stops at the toggle")
            tryVerify(() => hintVerbs() === "accept Toggle|back Close", 2000, "the toggle names its verb: " + hintVerbs())
            keyClick(Qt.Key_Up)
            compare(focusedApp(), "store")
            tryVerify(() => hintVerbs() === "accept Open|back Close", 2000, "the Store row opens a page: " + hintVerbs())
            keyClick(Qt.Key_Up)
            compare(focusedApp(), tc.duck, "Up from the Store row: the last app")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !picker().shown)
            closeOptions()

            store("item:" + tc.setId, tc.duck, false)
            openOptions(tc.setId)
            openPicker()
            verify(pickerRow(tc.duck).current)
            verify(!pickerRow(tc.mednafen).current)
            compare(focusedApp(), tc.duck, "the focus opens on the game's own choice")
        }

        // ---- A .play port made for the ROM (RUY-2095), the "romports" library ----

        readonly property string europe: "rom:1a2b3c4d5e6f708192a3b4c5d6e7f801"     // Lanternfall, megadrive
        readonly property string portDx: "play.com.example.lanternfalldx"
        readonly property string genx: "org.example.GenX"

        // The port beside the system's only app: both by title, neither a default. Choosing the emulator stores it (it
        // is no default to go back to), the port is stored for this game and never for the system.
        function test_the_picker_offers_the_port_made_for_the_rom() {
            start("romports")
            Library.mockAddEmulator(tc.genx, "GenX", ["megadrive"])
            openOptions(tc.europe)
            compare([row().value, row().detail], ["Choose", "Not chosen yet"])
            openPicker()
            compare(picker().rows, [tc.genx, tc.portDx])
            compare([pickerRow(tc.genx).label, pickerRow(tc.genx).detail], ["GenX", "Emulator"])
            compare([pickerRow(tc.portDx).label, pickerRow(tc.portDx).detail],
                    ["Lanternfall DX", "Made for this game's file (recomp)"])
            compare(focusedApp(), tc.genx, "nothing in use: the first row")
            storedSpy.clear()
            keyClick(Qt.Key_Return)
            tryCompare(storedSpy, "count", 1)
            compare(stored(0), ["item:" + tc.europe, tc.genx, false, "ok"])
            tryVerify(() => !picker().shown && row().activeFocus, 2000)

            openPicker()
            keyClick(Qt.Key_Down)
            compare(focusedApp(), tc.portDx)
            keyClick(Qt.Key_Return)
            tryCompare(storedSpy, "count", 2)
            compare(stored(1), ["item:" + tc.europe, tc.portDx, false, "ok"])
            tryVerify(() => !picker().shown && row().activeFocus, 2000)
            tryCompare(row(), "value", "Lanternfall DX")
            compare(row().detail, "This game only", "the system's only app is no default to name")
            compare(resolved("system:megadrive"), ["ok", tc.genx, "only"], "the system keeps its own")

            // With a stored default it is the first row again, and choosing it clears the game's choice.
            store("system:megadrive", tc.genx, false)
            closeOptions()
            openOptions(tc.europe)
            compare(row().detail, "This game only · default: GenX")
            openPicker()
            compare(pickerRow(tc.genx).detail, "Emulator · default for Sega Mega Drive / Genesis")
            compare(focusedApp(), tc.portDx, "the focus opens on the port in use")
        }

        // Back closes the picker, stores nothing, and the focus is back on the row.
        function test_back_changes_nothing() {
            start()
            openOptions(tc.setId)
            openPicker()
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !picker().shown, 2000)
            tryVerify(() => row().activeFocus, 2000, "the focus is back on Play with")
            compare(storedSpy.count, 0, "nothing stored")
            compare(row().value, "Choose")
        }

        // Accept on an app stores it for this game in the profile's layer; Play then uses it (origin "item").
        function test_choosing_an_app_stores_it_for_this_game() {
            start()
            openOptions(tc.setId)
            openPicker()
            compare(picker().rows, [tc.duck, tc.mednafen], "no default: by name")
            compare(focusedApp(), tc.duck, "nothing in use: the first row")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            tryCompare(storedSpy, "count", 1)
            compare(stored(0), ["item:" + tc.setId, tc.mednafen, false, "ok"])
            tryVerify(() => !picker().shown, 2000, "it closes")
            tryVerify(() => row().activeFocus, 2000, "the focus is back on the row")
            tryCompare(row(), "value", "Mednafen")
            compare(row().detail, "This game only")
            compare(resolved(tc.setId), ["ok", tc.mednafen, "item"])
        }

        // With two or more candidates the default row clears the game's choice (it follows the system again).
        function test_the_default_row_clears_the_game_choice() {
            start()
            store("system:psx", tc.duck, false)
            store("item:" + tc.setId, tc.mednafen, false)
            openOptions(tc.setId)
            openPicker()
            compare(picker().rows, [tc.duck, tc.mednafen])
            compare(focusedApp(), tc.mednafen)
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Return)
            tryVerify(() => storedSpy.count === 3)
            compare(stored(2), ["item:" + tc.setId, "", false, "ok"], "a clear of the game's key")
            tryVerify(() => !picker().shown, 2000)
            tryCompare(row(), "value", "DuckStation")
            compare(row().detail, "Default for PlayStation")
            compare(resolved(tc.setId), ["ok", tc.duck, "system"])
        }

        // With one candidate there is no default row: choosing it stores it (Session1 does not start an "only").
        function test_the_only_candidate_is_stored() {
            start()
            openOptions(tc.kartId)
            const p = openPicker()
            compare(p.rows, [tc.mednafen])
            compare(pickerRow(tc.mednafen).detail, "Emulator", "no default row with one candidate")
            verify(!pickerRow(tc.mednafen).current, "nothing is stored yet")
            keyClick(Qt.Key_Return)
            tryCompare(storedSpy, "count", 1)
            compare(stored(0), ["item:" + tc.kartId, tc.mednafen, false, "ok"])
            compare(resolved(tc.kartId), ["ok", tc.mednafen, "item"])
            tryCompare(row(), "value", "Mednafen")
        }

        // The toggle moves the game's choice to the all-profiles layer and back, and keeps the sheet open.
        function test_the_toggle_moves_the_choice_and_back() {
            start()
            store("item:" + tc.setId, tc.mednafen, false)
            storedSpy.clear()
            openOptions(tc.setId)
            openPicker()
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            compare(focusedApp(), "toggle")
            const toggle = find("playWithAllProfiles")
            verify(!toggle.checked)
            keyClick(Qt.Key_Return)
            tryCompare(storedSpy, "count", 2)
            compare(stored(0), ["item:" + tc.setId, tc.mednafen, true, "ok"], "set in the new layer")
            compare(stored(1), ["item:" + tc.setId, "", false, "ok"], "then clear the old one")
            tryCompare(optionsPage().playWith, "origin", "item_all")
            verify(toggle.checked)
            verify(picker().shown, "the sheet stays open")
            verify(toggle.activeFocus)
            compare(resolved(tc.setId), ["ok", tc.mednafen, "item_all"])
            keyClick(Qt.Key_Return)
            tryCompare(storedSpy, "count", 4)
            compare(stored(2), ["item:" + tc.setId, tc.mednafen, false, "ok"])
            compare(stored(3), ["item:" + tc.setId, "", true, "ok"])
            tryCompare(optionsPage().playWith, "origin", "item")
            verify(!toggle.checked)
            compare(resolved(tc.setId), ["ok", tc.mednafen, "item"])
        }

        // With nothing stored for the game, the toggle says where the next choice goes.
        function test_the_toggle_sets_the_layer_of_the_next_choice() {
            start()
            openOptions(tc.setId)
            openPicker()
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            verify(find("playWithAllProfiles").checked)
            compare(storedSpy.count, 0, "nothing to move")
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Up)
            compare(focusedApp(), tc.mednafen)
            keyClick(Qt.Key_Return)
            tryCompare(storedSpy, "count", 1)
            compare(stored(0), ["item:" + tc.setId, tc.mednafen, true, "ok"])
            compare(resolved(tc.setId), ["ok", tc.mednafen, "item_all"])
        }

        // A refused SetPlayWith keeps the sheet open on the row and says so in `errorText`.
        function test_a_refused_choice_shows_its_caption() {
            start()
            Library.mockSetTemporaryGuests(["p2"])          // the mock refuses Ada's all-profiles layer
            openOptions(tc.setId)
            openPicker()
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)                         // the next choice for all profiles
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Return)
            tryCompare(storedSpy, "count", 1)
            compare(storedSpy.signalArguments[0][3], "not_allowed")
            const caption = findChild(picker(), "playWithError")
            tryVerify(() => caption.visible, 2000)
            compare(caption.text, "The choice could not be saved. Try again.")
            compare(caption.color, Theme.errorText)
            verify(picker().shown, "the sheet stays")
            compare(focusedApp(), tc.mednafen, "on the row")
            compare(resolved(tc.setId), ["no_app", "", ""], "nothing stored")
        }

        // A temporary guest has no all-profiles layer: no toggle; a game with an all-profiles choice shows it checked and
        // the other rows dimmed, and Accept says why (lead decision 3). The shell never fronts a temporary guest today
        // (02 §1.1: a guest only joins), so the test makes one the Library's profile by hand: the rule guards Library1's
        // "not_allowed" for whoever is signed in.
        function test_a_temporary_guest_gets_no_toggle() {
            start()
            store("item:" + tc.setId, tc.mednafen, true)
            Profiles.createGuest()
            tryVerify(() => Profiles.guests.length === 1)
            const guest = Profiles.guests[0].id
            Library.mockSetTemporaryGuests([guest])
            Library.profile = guest
            openOptions(tc.setId)
            compare(row().value, "Mednafen")
            const p = openPicker()
            verify(!find("playWithAllProfiles").visible, "no toggle")
            verify(pickerRow(tc.mednafen).current)
            verify(pickerRow(tc.duck).dimmed, "the other row is dimmed")
            verify(!pickerRow(tc.mednafen).dimmed)
            compare(focusedApp(), tc.mednafen)
            keyClick(Qt.Key_Down)
            compare(focusedApp(), "store")
            keyClick(Qt.Key_Down)
            compare(focusedApp(), "store", "the toggle is not a stop")
            keyClick(Qt.Key_Up)
            compare(focusedApp(), tc.mednafen)
            tryVerify(() => hintVerbs() === "accept Select|back Close", 2000, "the row in use: " + hintVerbs())
            keyClick(Qt.Key_Up)
            compare(focusedApp(), tc.duck)
            tryVerify(() => hintVerbs() === "back Close", 2000, "a dimmed row names no A (RUY-1709): " + hintVerbs())
            const shown = Notifications.shownCount
            keyClick(Qt.Key_Return)
            tryCompare(Notifications, "shownCount", shown + 1)
            compare(lastToast().text, "Chosen for all profiles")
            verify(lastToast().answersPlayer, "it shows over the app the manager's door opens it on, too (RUY-1877)")
            compare(storedSpy.count, 1, "nothing more stored")
            verify(p.shown)
        }

        // A guest's own choice (no all-profiles one) is stored in its layer.
        function test_a_temporary_guest_chooses_for_itself() {
            start()
            Profiles.createGuest()
            tryVerify(() => Profiles.guests.length === 1)
            const guest = Profiles.guests[0].id
            Library.mockSetTemporaryGuests([guest])
            Library.profile = guest
            openOptions(tc.setId)
            openPicker()
            verify(!find("playWithAllProfiles").visible)
            verify(!pickerRow(tc.duck).dimmed)
            keyClick(Qt.Key_Return)
            tryCompare(storedSpy, "count", 1)
            compare(stored(0), ["item:" + tc.setId, tc.duck, false, "ok"])
        }

        // ---- The card's Options menu ----

        // A Flatpak game with one installation that is not a .play: nothing to set.
        function plainFlatpak(id) {
            const it = Library.item(id)
            return it.source === "flatpak" && (it.installations ?? []).length === 1 && !Play.isPlayApp(Library.sessionAppId(id))
        }

        // RUY-1711: the item goes while the options page is open (the Library no longer lists it): the page has no row
        // left, so it goes back by itself, once, to the page below.
        function test_the_page_goes_back_when_the_item_goes() {
            start()
            openGamePage(tc.setId)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryVerify(() => optionsPage() && optionsPage().playWith.ready && row().activeFocus, 2000)
            Library.mockRemoveItem(tc.setId)
            tryCompare(tc.shell, "currentPage", "appDetail")
            tryVerify(() => optionsPage() === null, 3000, "the options page has gone")
            wait(200)
            compare(tc.shell.currentPage, "appDetail", "asked once: the game page stays")
        }

        function test_the_options_menu_opens_the_same_page() {
            start()
            keyClick(Qt.Key_PageDown)
            tryCompare(tc.shell, "currentPage", "games")
            const grid = find("gamesGrid")
            tryVerify(() => grid.activeFocus, 2000)
            for (let i = 0; i < 20 && grid.ids[grid.currentIndex] !== tc.setId; ++i)
                keyClick(Qt.Key_Right)
            compare(grid.ids[grid.currentIndex], tc.setId)
            keyClick(Qt.Key_Menu)
            const menu = find("optionsMenu")
            tryVerify(() => menu.shown && menu.activeFocus, 2000)
            const ids = menu.rows.map(r => r.id)
            verify(ids.indexOf("gameOptions") === ids.indexOf("details") + 1, "after Details: " + ids.join(","))
            compare(menu.rows[ids.indexOf("gameOptions")].label, "Game options")
            compare(menu.rows[ids.indexOf("gameOptions")].icon, "settings")
            for (let i = 0; i < 20 && menu.current < ids.indexOf("gameOptions"); ++i)
                keyClick(Qt.Key_Down)
            compare(menu.current, ids.indexOf("gameOptions"))
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "gameOptions")
            compare(tc.shell.currentParams.id, tc.setId)
            tryVerify(() => row() && row().activeFocus, 2000)
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "games")
            tryVerify(() => grid.activeFocus && grid.ids[grid.currentIndex] === tc.setId, 2000, "Back lands on the card")
            // A plain Flatpak game (one installation, not a .play) has nothing to set: no Game options row (RUY-1684).
            for (let i = 0; i < 20 && !plainFlatpak(grid.ids[grid.currentIndex]); ++i)
                keyClick(Qt.Key_Right)
            verify(plainFlatpak(grid.ids[grid.currentIndex]), grid.ids[grid.currentIndex])
            keyClick(Qt.Key_Menu)
            tryVerify(() => menu.shown, 2000)
            verify(menu.rows.every(r => r.id !== "gameOptions"))
            keyClick(Qt.Key_Escape)
        }

        // ---- Screenshots (dev.ps1 shots): every state at both sizes in both languages ----

        function settle() { wait(700) }

        function test_zz_screenshots_data() {
            return [{ tag: "en-1080", lang: "en", w: 1920, h: 1080 }, { tag: "tr-720", lang: "tr", w: 1280, h: 720 },
                    { tag: "en-720", lang: "en", w: 1280, h: 720 }, { tag: "tr-1080", lang: "tr", w: 1920, h: 1080 }]
        }
        function test_zz_screenshots(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const dir = shotsDir + "/gameoptions-"
            const at = "-" + data.tag + ".png"
            host.width = data.w
            host.height = data.h
            DeviceSettings.language = data.lang
            start()
            openGamePage(tc.setId)
            keyClick(Qt.Key_Right)
            verify(find("detail_options").activeFocus)
            settle()
            grabImage(tc.shell).save(dir + "gear" + at)
            keyClick(Qt.Key_Return)
            tryVerify(() => optionsPage() && optionsPage().playWith.ready && row().activeFocus, 2000)
            settle()
            grabImage(tc.shell).save(dir + "choose" + at)
            store("system:psx", tc.duck, false)
            closeOptions()
            keyClick(Qt.Key_Return)                          // the gear again
            tryVerify(() => optionsPage() && optionsPage().playWith.state === "default" && row().activeFocus, 2000)
            settle()
            grabImage(tc.shell).save(dir + "default" + at)
            openPicker()
            settle()
            grabImage(tc.shell).save(dir + "picker" + at)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            settle()
            grabImage(tc.shell).save(dir + "picker-store" + at)
            keyClick(Qt.Key_Down)
            settle()
            grabImage(tc.shell).save(dir + "picker-toggle" + at)
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Return)                          // Mednafen, for this game
            tryVerify(() => !picker().shown && optionsPage().playWith.state === "override" && row().activeFocus, 2000)
            settle()
            grabImage(tc.shell).save(dir + "override" + at)
            Library.mockRemoveItem("flatpak:" + tc.duck)
            Library.mockRemoveItem("flatpak:" + tc.mednafen)
            tryVerify(() => optionsPage().playWith.state === "none", 2000)
            settle()
            grabImage(tc.shell).save(dir + "none" + at)
        }

        function test_zz_port_screenshots_data() { return test_zz_screenshots_data() }
        function test_zz_port_screenshots(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            host.width = data.w
            host.height = data.h
            DeviceSettings.language = data.lang
            start("romports")
            Library.mockAddEmulator(tc.genx, "GenX", ["megadrive"])
            store("system:megadrive", tc.genx, false)
            store("item:" + tc.europe, tc.portDx, false)
            openOptions(tc.europe)
            openPicker()
            settle()
            grabImage(tc.shell).save(shotsDir + "/gameoptions-picker-port-" + data.tag + ".png")
        }
    }
}
