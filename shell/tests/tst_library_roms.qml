import QtQuick
import QtTest
import RuyaShell
import "ItemTexts.js" as ItemTexts

// ROM games in the library (RUY-144, ADR-048 point 7) against the mock's "roms" scenario: the default library, nothing
// played, plus two entries of the ROM collection, a two-disc PlayStation set (five files, ONE item) and a Super Nintendo
// cartridge whose drive is absent. They show on Home, in Games and on the game page with "ROM Manager" as their source;
// Play is not startable (no Session1 path) and the game page's Play is dimmed with its reason. Controller keys only.
// Signs in as "Ada" (p2, no PIN).
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    SignalSpy { id: launchSpy; target: Library; signalName: "launchRequested" }
    SignalSpy { id: sessionSpy; target: Session; signalName: "launchFinished" }

    TestCase {
        id: tc
        name: "LibraryRoms"
        when: windowShown

        readonly property string setId: "rom:0123456789abcdef0123456789abcdef"
        readonly property string kartId: "rom:fedcba9876543210fedcba9876543210"
        property Shell shell: null

        function find(name) { return findChild(tc.shell, name) }

        // Signs Ada in with the "roms" library: the Home row is the fallback (nothing played), its first card the set,
        // and Play holds the focus.
        function start() {
            Library.resetMockForTests("roms")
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
            tryVerify(() => Library.items.length === 12, 2000, "ten items and two ROM entries")
            tryVerify(() => find("homePlay").activeFocus, 2000, "Play takes the focus")
        }

        function openGames() {
            keyClick(Qt.Key_PageDown)
            tryCompare(tc.shell, "currentPage", "games")
            tryVerify(() => find("gamesGrid").activeFocus, 2000, "the grid has focus")
        }

        // The Store's mock has an app that plays PlayStation games.
        readonly property string noneLine: "No app on this console plays PlayStation games yet. Get one in the Store."
        function lastToast() { return Notifications.model.get(Notifications.model.count - 1) }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            launchSpy.clear()
            sessionSpy.clear()
            Session.mockReset()
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }

        function cleanup() {
            host.width = 1280
            host.height = 720
            DeviceSettings.language = "en"
        }

        // One item per entry, a set included; "ROM Manager" as the source; no app of its own, but Play (RUY-1703).
        function test_a_rom_entry_is_one_game_with_play_and_no_app() {
            start()
            const set = Library.item(tc.setId)
            compare(set.source, "rom")
            compare(set.kind, "game")
            compare(set.romDiscs, 2)
            compare(set.romMembers, 5)
            compare(Library.items.filter(i => i.id.startsWith("rom:")).length, 2, "five files are one item")
            verify(Library.games.some(g => g.id === tc.setId), "a ROM is a game")
            compare(Library.sessionAppId(tc.setId), "", "no app of its own")
            compare(Library.sessionAppIds(tc.setId).length, 0)
            compare(tc.shell.itemRunState(tc.setId), "")
            compare(tc.shell.gameRows(tc.setId)[0].id, "play")
            compare([InstallationText.romOf(set), InstallationText.romOf(Library.item("steam:620"))], [tc.setId, ""])
            compare(InstallationText.sourceName("rom"), "ROM Manager")
            compare(InstallationText.romLine(set), "PlayStation · 2 discs")
            compare(InstallationText.romLine(Library.item(tc.kartId)), "Super Nintendo", "one disc: the system alone")
            compare(InstallationText.romLine(Library.item("steam:620")), "", "not a ROM")
            verify(InstallationText.unavailable(Library.item(tc.kartId)))
            verify(!InstallationText.unavailable(set))
            // RUY-2329: where each is, the drive's id also while the drive is away.
            compare(set.installations.map(i => i.location), ["internal"])
            verify(/^[0-9a-f]{32}$/.test(Library.item(tc.kartId).installations[0].location))
        }

        // Home: the ROM is the hero (the fallback row by title), without its source or system, and has Play (RUY-1703);
        // Accept on Details opens its page, Back returns to Details.
        function test_home_shows_a_rom_with_its_name_and_play() {
            start()
            compare(find("heroTitle").text, "Ashen Odyssey")
            compare(ItemTexts.wordsIn(find("heroBlock")), ["Ashen Odyssey", "Play", "Details"], "no source, no system, no discs")
            verify(find("homePlay").visible)
            verify(find("homePlay").activeFocus)
            const kart = find("homeCard_continue_" + tc.kartId)
            verify(kart, "the unavailable cartridge is on the row")
            compare(kart.stateText, "Unavailable")
            keyClick(Qt.Key_Right)
            verify(find("homeDetails").activeFocus)
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "appDetail")
            compare(tc.shell.currentParams.id, tc.setId)
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "")
            tryVerify(() => find("homeDetails").activeFocus, 2000, "Back lands on Details again")
            compare(launchSpy.count, 0)
        }

        // Games: a ROM's card is the title alone (RUY-1870: no system line, no disc count), the cartridge's card also
        // its state; the ROM filter shows the two; no app here plays it, so Accept opens the page and starts nothing.
        function test_games_shows_rom_cards_and_filters_them() {
            start()
            openGames()
            const grid = find("gamesGrid")
            compare(grid.count, 10, "eight games and two ROMs")
            compare(grid.ids[0], tc.setId, "unplayed: by title")
            const set = find("gameCard_" + tc.setId)
            compare(set.title, "Ashen Odyssey")
            compare(set.detail, "", "a ROM's card has no system line")
            compare(set.stateText, "")
            verify(!findChild(set, "artCardDetail").visible, "no caption line under the title")
            const kart = find("gameCard_" + tc.kartId)
            compare(kart.detail, "")
            verify(!findChild(kart, "artCardDetail").visible)
            compare(kart.stateText, "Unavailable")
            compare(kart.Accessible.name, "Cosmic Kart (Europe), Unavailable")
            DeviceSettings.language = "tr"
            compare(set.detail, "", "also in Turkish")
            verify(!findChild(set, "artCardDetail").visible)
            DeviceSettings.language = "en"
            verify(!findChild(find("gameCard_steam:730"), "artCardDetail").visible, "no detail line for another game")
            keyClick(Qt.Key_Up)
            tryVerify(() => findChild(find("gamesBar"), "filterButton_0").activeFocus)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("filterSheetRow_source_rom").activeFocus, 2000, "ROM is the first source")
            keyClick(Qt.Key_Return)
            compare(grid.count, 2)
            keyClick(Qt.Key_Escape)
            verify(findChild(find("gamesBar"), "filterButton_0").activeFocus)
            keyClick(Qt.Key_Down)
            verify(grid.activeFocus, "Down returns to the grid")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "appDetail")
            compare(tc.shell.currentParams.id, tc.setId)
            wait(50)
            compare(launchSpy.count, 0, "nothing launched")
            compare(sessionSpy.count, 0)
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "games")
            tryVerify(() => grid.activeFocus && grid.ids[grid.currentIndex] === tc.setId, 2000, "Back lands on the card it left")
        }

        // The game page: source ROM Manager, the system line, the facts; Play is there, dimmed and focused (no app here
        // plays the system: the scenario has no emulator, RUY-1702), and Accept says why instead of starting anything;
        // an absent drive says so.
        function test_the_game_page_dims_play_and_says_why() {
            start()
            tc.shell.openPage("appDetail", { id: tc.setId })
            tryCompare(tc.shell, "currentPage", "appDetail")
            const play = find("detailPrimary")
            tryVerify(() => play && play.activeFocus, 2000, "Play takes the focus")
            compare(play.text, "Play")
            tryVerify(() => play.dimmed, 2000, "dimmed once Play with answered: no app plays PlayStation games here")
            compare(find("detailPlayWith").text, tc.noneLine)
            compare(find("fact_source").value, "ROM Manager")
            compare(find("detailHeader").factsLabel.text, "PlayStation · 2 discs")
            verify(!find("detailUnavailable").visible)
            verify(!find("detailNoLaunch").visible, "not the Steam message")
            compare(find("fact_system").value, "PlayStation")
            compare(find("fact_discs").value, "2")
            verify(!find("detailPermissionsSection").visible, "no Store permissions for a ROM")
            const shown = Notifications.shownCount
            keyClick(Qt.Key_Return)
            tryCompare(Notifications, "shownCount", shown + 1)
            compare(lastToast().text, Library.item(tc.setId).title + " could not start")
            compare([lastToast().kind, lastToast().detail], ["warning", tc.noneLine])
            compare(launchSpy.count, 0)
            compare(sessionSpy.count, 0)
            verify(play.activeFocus, "the focus stays on Play")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "")

            tc.shell.openPage("appDetail", { id: tc.kartId })
            tryCompare(tc.shell, "currentPage", "appDetail")
            tryVerify(() => find("detailPrimary") && find("detailPrimary").activeFocus, 2000)
            verify(find("detailUnavailable").visible, "the drive is absent")
            compare(find("detailUnavailable").text, "Unavailable")
            compare(find("fact_region").value, "Europe")
            verify(!find("fact_discs"), "one disc: no Discs fact")
            keyClick(Qt.Key_Return)
            tryCompare(Notifications, "shownCount", shown + 2)
            compare(lastToast().text, Library.item(tc.kartId).title + " could not start")
            compare(lastToast().detail, "Connect this game's drive.")
            compare(Session.running.length, 0)
        }

        // RUY-1985: the mock's "romports" library serves the port <-> ROM link of Library1 (play_rom_*, rom_ports,
        // rom_size) as the client maps it: a port with two dumps it accepts, in the pick order, each naming the port back;
        // a port the collection has no copy for (no match); and no such key on any other item.
        function test_the_mock_links_ports_and_their_rom_entries() {
            Library.resetMockForTests("romports")
            const dx = "flatpak:play.com.example.lanternfalldx"
            const europe = "rom:1a2b3c4d5e6f708192a3b4c5d6e7f801"
            const usa = "rom:2b3c4d5e6f708192a3b4c5d6e7f8011a"
            tryVerify(() => Library.item(dx).id === dx, 2000, "the port is listed")
            const port = Library.item(dx)
            compare(port.playRomSystem, "megadrive")
            compare(port.playRomSystemName, "Sega Mega Drive / Genesis")
            compare(port.playRomName, "Lanternfall")
            compare(port.playRomSize, 1048576)
            compare(port.playRomMatches, [europe, usa], "the launcher's pick order")
            compare(port.playRomMatchLabels, { [europe]: "Europe, Rev 1", [usa]: "USA, Rev 2" }, "the package's names of the dumps")
            for (const id of [europe, usa]) {
                compare(Library.item(id).romPorts, [dx], id)
                compare(Library.item(id).romSize, 1048576)
            }
            const pong = Library.item("flatpak:play.com.example.pongremix")
            compare(pong.playRomName, "Pong")
            compare(pong.playRomMatches, [], "no copy in the collection")
            compare(pong.playRomMatchLabels, {}, "nothing to label")
            for (const id of [europe, usa])
                verify(!("playRomMatchLabels" in Library.item(id)), "a label is the port's, not the entry's")
            compare(pong.playRomSize, 0, "the package names no size")
            const racer = Library.item("flatpak:org.example.Racer")
            verify(!("playRomMatches" in racer) && !("romPorts" in racer), "keys of ports and ROMs only")
        }

        function settle() { wait(900) }

        function test_zz_screenshots_english_1080() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            host.width = 1920
            host.height = 1080
            start()
            settle()
            grabImage(tc.shell).save(shotsDir + "/roms-home-1080.png")
            openGames()
            settle()
            grabImage(tc.shell).save(shotsDir + "/roms-games-1080.png")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "appDetail")
            tryVerify(() => find("detailPrimary") && find("detailPrimary").activeFocus, 2000)
            settle()
            grabImage(tc.shell).save(shotsDir + "/roms-detail-1080.png")
        }

        function test_zz_screenshots_turkish_720() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            DeviceSettings.language = "tr"
            start()
            openGames()
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Right)                       // the unavailable cartridge
            settle()
            grabImage(tc.shell).save(shotsDir + "/roms-games-tr-720.png")
            tc.shell.openPage("appDetail", { id: tc.kartId })     // Accept on the card says the reason at once (RUY-1703)
            tryCompare(tc.shell, "currentPage", "appDetail")
            tryVerify(() => find("detailPrimary") && find("detailPrimary").activeFocus, 2000)
            keyClick(Qt.Key_Return)                      // the reason toast
            tryVerify(() => Notifications.model.count > 0, 2000)
            settle()
            grabImage(tc.shell).save(shotsDir + "/roms-detail-tr-720.png")
        }
    }
}
