import QtQuick
import QtTest
import RuyaShell
import "ItemTexts.js" as ItemTexts
import "HubKeys.js" as HubKeys

// One game, several installations (RUY-137, Library1 games): with the mock's "installations" scenario a
// .play "Turbo Racer" sits next to the Flatpak one. Two games with one title until the player links them
// (the "Same game as" row); then one game whose game options page (its "App options" row, RUY-1684) has
// Play with, whose picker says which one Play starts; "Separate" splits it again. The menu opens on Home's
// Recent card, and the focus is back on that card after each row. The game page says how many installations
// there are and which one Play uses. Signs in as "Ada" (p2).
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    SignalSpy { id: launchSpy; target: Library; signalName: "launchRequested" }
    SignalSpy { id: answerSpy; target: Library; signalName: "installationCallFinished" }
    SignalSpy { id: runnerSpy; target: Library; signalName: "runnerChoiceAnswered" }
    SignalSpy { id: launchedSpy; target: Session; signalName: "launchFinished" }

    Component {
        id: appComponent
        Item {
            property string appId: "play.com.example.racer"
            property int pid: 0
            objectName: "standInApp"
            Keys.onPressed: event => { event.accepted = true }
        }
    }

    TestCase {
        id: tc
        name: "LibraryInstallations"
        when: windowShown

        readonly property string racer: "flatpak:org.example.Racer"
        readonly property string play: "flatpak:play.com.example.racer"
        property Shell shell: null

        function find(name) { return findChild(tc.shell, name) }
        function menu() { return find("optionsMenu") }
        function rowIds() { return menu().rows.map(r => r.id) }
        function rowLabel(id) { return menu().rows.find(r => r.id === id)?.label ?? "" }
        function game() { return Library.item(racer) }
        function installIds() { return (game().installations ?? []).map(i => i.id) }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.reducedMotion = false
            DeviceSettings.language = "en"
            Library.resetMockForTests("installations")
            Session.mockReset()
            Store.mockReset()
            launchSpy.clear()
            answerSpy.clear()
            runnerSpy.clear()
            launchedSpy.clear()
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }

        function cleanup() {
            Library.resetMockForTests("")
            DeviceSettings.language = "en"
        }

        function start() {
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
            tryVerify(() => Library.available)
            tryVerify(() => Library.items.length === 11)
            tryVerify(() => Store.available)
            tryVerify(() => find("homePlay").activeFocus, 2000, "Play takes focus after sign-in")
            wait(50)                                    // the Return that signed in has been released
            launchSpy.clear()
            keyClick(Qt.Key_Down)
            tryVerify(() => find("homeRow_continue").focused, 2000)
            compare(tc.shell.heroItem.id, racer, "the Flatpak Turbo Racer is the first Recent card")
        }

        // Opens the card's menu and runs the row `id` (the focus moves down to it).
        function runRow(id) {
            keyClick(Qt.Key_Menu)
            verify(menu().shown)
            const at = rowIds().indexOf(id)
            verify(at >= 0, id + " in " + rowIds())
            for (let i = 0; i < at; ++i)
                keyClick(Qt.Key_Down)
            compare(menu().currentId, id)
            const n = answerSpy.count
            keyClick(Qt.Key_Return)
            return n
        }

        function focusOnTheCard() {
            verify(!menu().shown)
            verify(find("homeRow_continue").focused, "the focus is back on the card")
            compare(tc.shell.heroItem.id, racer, "on the same game")
        }

        function link() {
            const n = runRow("link:" + play)
            tryCompare(answerSpy, "count", n + 1)
            compare(answerSpy.signalArguments[n][1], "ok")
            tryVerify(() => Library.items.length === 10, 2000)
            focusOnTheCard()
        }

        function test_one_title_two_ids_are_two_games_and_a_question() {
            start()
            compare(Library.item(play).title, "Turbo Racer")
            compare(game().confidence, "single")
            compare(game().suggestions, [play])
            compare(Library.item(play).suggestions, [racer])
            keyClick(Qt.Key_Menu)
            compare(rowIds(), ["play", "details", "gameOptions", "activity", "link:" + play, "pin", "hide", "uninstall"])
            compare(rowLabel("link:" + play), "Same game as the .play version?")
            keyClick(Qt.Key_Escape)
            focusOnTheCard()
        }

        // The most a card has: Pin, Hide and Uninstall… keep their places, the last Separate is left out (04 §5.7).
        function test_the_menu_of_a_game_of_three_installations_stays_at_eight_rows() {
            start()
            link()
            const n = answerSpy.count
            Library.linkInstallations(racer, "flatpak:org.example.Puzzle")
            tryCompare(answerSpy, "count", n + 1)
            tryVerify(() => installIds().length === 3)
            keyClick(Qt.Key_Menu)
            const ids = rowIds()
            compare(ids.length, 8)
            compare(ids.filter((id, i) => i !== 4), ["play", "details", "gameOptions", "activity", "pin", "hide", "uninstall"])
            verify(ids[4].startsWith("separate:"), ids[4])
        }

        function test_a_suggestion_links_and_the_library_shows_one_game() {
            start()
            link()
            compare(installIds(), [play, racer], "Library1's order: .play first")
            compare(game().confidence, "confirmed")
            compare(game().suggestions, [])
            compare(Library.item(play).id, undefined, "no game of its own any more")
            compare(game().launch, racer, "a link never changes what Play starts")
            keyClick(Qt.Key_Menu)
            compare(rowIds(), ["play", "details", "gameOptions", "activity", "separate:" + play, "pin", "hide", "uninstall"],
                    "App options after Details (two installations); no Choose installation (RUY-1684)")
            compare(rowLabel("gameOptions"), "App options")
            keyClick(Qt.Key_Escape)
            DeviceSettings.language = "tr"
            tryVerify(() => tc.shell.gameRows(racer).find(r => r.id === "gameOptions").label === "Uygulama seçenekleri", 2000)
            verify(tc.shell.gameRows(racer).every(r => r.label !== "Kurulumu seç"), "no Choose installation in Turkish either")
            DeviceSettings.language = "en"
            focusOnTheCard()
            keyClick(Qt.Key_Menu)
            compare(rowLabel("separate:" + play), "Separate .play")
            keyClick(Qt.Key_Return)                     // Play
            tryCompare(launchSpy, "count", 1)
            compare(launchSpy.signalArguments[0][1], racer)
        }

        // ---- Play with on the game options page (RUY-1684): the installations in the picker ----

        function optionsPage() { return find("page_gameOptions") }
        function playWithRow() { return find("playWithRow") }
        function compatRow() { return find("gameCompatRow") }
        function controllerRow() { return find("gameControllerRow") }
        function picker() { return find("playWithPicker") }
        function pickerRow(id) { return findChild(picker(), "playWithRow_" + id) }

        // The card's App options row: the page opens with the focus on Play with.
        function openOptionsFromTheCard() {
            runRow("gameOptions")
            tryCompare(tc.shell, "currentPage", "gameOptions")
            compare(tc.shell.currentParams.id, racer)
            tryVerify(() => playWithRow() && playWithRow().activeFocus, 2000, "Play with has the focus")
        }

        function openThePicker() {
            keyClick(Qt.Key_Return)
            tryVerify(() => picker() && picker().shown && picker().activeFocus, 2000, "the picker opens")
            tryCompare(picker(), "opacity", 1)
        }

        // What the options page's hint bar shows now, "accept Change|back Back": the Shell's, after the one resolver (ADR-054).
        function pageHints() {
            return tc.shell.hintList.map(h => h.action + " " + h.text).join("|")
        }

        function pickerHints() {
            return picker().modalHints.map(h => h.action + " " + h.text).join("|")
        }

        function test_play_with_lists_the_installations_and_changes_what_play_launches() {
            start()
            link()
            openOptionsFromTheCard()
            compare(optionsPage().title, "Turbo Racer")
            compare(playWithRow().label, "Play with")
            compare(playWithRow().value, "Flatpak", "the installation Play uses")
            compare(playWithRow().detail, "2 installations")
            verify(!playWithRow().dimmed)
            verify(!compatRow().visible, "Play uses the Flatpak: no Compatibility row")
            compare(runnerSpy.count, 0, "no runner call without the row")
            openThePicker()
            compare(find("playWithTitle").text, "Play with")
            compare(find("playWithGame").text, "Turbo Racer", "no system for an installed game")
            compare(picker().rows, [play, racer], "Library1's order")
            compare(pickerRow(play).label, ".play · 1.4.2")
            compare(pickerRow(racer).label, "Flatpak")
            compare(pickerRow(play).detail, "Installed copy")
            compare(pickerRow(racer).detail, "Installed copy")
            verify(pickerRow(racer).current, "the preferred one has check_circle")
            verify(!pickerRow(play).current)
            verify(pickerRow(racer).activeFocus, "the focus opens on the preferred one")
            verify(!find("playWithAllProfiles").visible, "no Use for all profiles: SetPreferredInstallation is per profile")
            verify(!find("playWithStore").visible, "no Store row")
            compare(pickerHints(), "accept Select|back Close")
            keyClick(Qt.Key_Down)
            verify(pickerRow(racer).activeFocus, "Down stops at the last row")
            keyClick(Qt.Key_Up)
            verify(pickerRow(play).activeFocus)
            keyClick(Qt.Key_Up)
            verify(pickerRow(play).activeFocus, "Up stops at the first row")
            const n = answerSpy.count
            keyClick(Qt.Key_Return)                     // the .play
            tryCompare(answerSpy, "count", n + 1)
            compare(answerSpy.signalArguments[n][0], "SetPreferredInstallation")
            compare(answerSpy.signalArguments[n][1], "ok")
            tryVerify(() => !picker().shown, 2000, "a stored choice closes the picker")
            tryVerify(() => playWithRow().activeFocus, 2000, "the focus is back on Play with")
            compare(playWithRow().value, ".play · 1.4.2", "the value follows")
            tryVerify(() => game().launch === play, 2000)
            compare(game().installations.map(i => i.preferred), [true, false])
            // Play now starts the .play copy: its Compatibility row appears live, below Play with.
            tryVerify(() => compatRow().visible, 2000, "the .play is the one Play uses: Compatibility")
            tryCompare(compatRow(), "value", "Package default", 2000, "its runner choice's word")
            keyClick(Qt.Key_Down)
            verify(compatRow().activeFocus, "Down walks to Compatibility")
            keyClick(Qt.Key_Down)
            verify(controllerRow().activeFocus, "then to Controller in this game, the last row")
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Up)
            verify(playWithRow().activeFocus, "Up back to Play with")
            openThePicker()
            verify(pickerRow(play).current && pickerRow(play).activeFocus, "the new one is checked and focused")
            keyClick(Qt.Key_Down)
            const m = answerSpy.count
            keyClick(Qt.Key_Return)                     // the Flatpak again
            tryCompare(answerSpy, "count", m + 1)
            tryVerify(() => !picker().shown && playWithRow().activeFocus, 2000)
            compare(playWithRow().value, "Flatpak")
            tryVerify(() => !compatRow().visible, 2000, "the row goes when Play uses the Flatpak again")
            verify(playWithRow().activeFocus)
            openThePicker()
            keyClick(Qt.Key_Up)
            const k = answerSpy.count
            keyClick(Qt.Key_Return)                     // the .play, for Play below
            tryCompare(answerSpy, "count", k + 1)
            tryVerify(() => !picker().shown && playWithRow().activeFocus, 2000)
            keyClick(Qt.Key_Escape)                     // opened from the card: Back returns to it
            tryVerify(() => tc.shell.currentPage !== "gameOptions", 2000)
            tryVerify(() => find("homeRow_continue").focused, 2000)
            focusOnTheCard()
            runRow("play")
            tryCompare(launchSpy, "count", 1)
            compare(launchSpy.signalArguments[0][1], play, "Play launches the chosen one")
            compare(Notifications.model.count, 0, "no toast on the way")
        }

        function test_back_from_the_picker_stores_nothing_and_accept_on_the_current_one_closes() {
            start()
            link()
            openOptionsFromTheCard()
            openThePicker()
            keyClick(Qt.Key_Up)
            const n = answerSpy.count
            keyClick(Qt.Key_Escape)
            tryVerify(() => !picker().shown && playWithRow().activeFocus, 2000, "Back closes it, focus on Play with")
            compare(tc.shell.currentPage, "gameOptions", "Back closed the picker, not the page")
            wait(50)
            compare(answerSpy.count, n, "Back stores nothing")
            compare(game().launch, racer)
            openThePicker()
            keyClick(Qt.Key_Return)                     // the Flatpak, in use already
            tryVerify(() => !picker().shown && playWithRow().activeFocus, 2000)
            compare(answerSpy.count, n, "nothing to store")
        }

        function test_a_refused_choice_stays_open_with_its_caption_and_no_toast() {
            start()
            link()
            openOptionsFromTheCard()
            openThePicker()
            Library.mockFailInstallationCalls(["SetPreferredInstallation"])
            keyClick(Qt.Key_Up)
            const n = answerSpy.count
            keyClick(Qt.Key_Return)
            tryCompare(answerSpy, "count", n + 1)
            compare(answerSpy.signalArguments[n][1], "failed")
            const caption = findChild(picker(), "playWithError")
            tryVerify(() => caption.visible, 2000)
            compare(caption.text, "The choice could not be saved. Try again.")
            verify(picker().shown && pickerRow(play).activeFocus, "it stays open on the row")
            verify(pickerRow(racer).current, "nothing changed")
            wait(100)
            compare(Notifications.model.count, 0, "the caption, no toast")
            Library.mockFailInstallationCalls([])
            keyClick(Qt.Key_Return)
            tryVerify(() => !picker().shown, 2000, "a second try stores it")
            tryVerify(() => game().launch === play, 2000)
        }

        // The game page's gear opens the same page; Back returns to the gear.
        function test_the_gear_of_a_game_with_two_installations() {
            start()
            link()
            tc.shell.openPage("appDetail", { id: racer })
            tryCompare(tc.shell, "currentPage", "appDetail")
            const gear = find("detail_options")
            tryVerify(() => gear && gear.visible, 2000, "two installations: the gear")
            tryVerify(() => find("detailPrimary").activeFocus, 2000)
            keyClick(Qt.Key_Right)
            verify(gear.activeFocus, "Right from Play to the gear")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "gameOptions")
            tryVerify(() => playWithRow().activeFocus, 2000)
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "appDetail")
            tryVerify(() => gear.activeFocus, 2000, "Back returns to the gear")
        }

        function test_separate_splits_the_game_again() {
            start()
            link()
            const n = runRow("separate:" + play)
            tryCompare(answerSpy, "count", n + 1)
            compare(answerSpy.signalArguments[n][0], "UnlinkInstallation")
            tryVerify(() => Library.items.length === 11, 2000)
            focusOnTheCard()
            compare(installIds(), [racer])
            compare(game().suggestions, [play], "the question again")
            compare(Library.item(play).installations.length, 1)
        }

        // Home's hero does not (owner, 2026-12-22).
        function test_home_does_not_say_which_installation_play_uses() {
            start()
            Library.linkInstallations(racer, play)
            Library.setPreferredInstallation(racer, play)
            tryVerify(() => Library.item(racer).installations.some(i => i.id === play && i.preferred))
            compare(find("homeColumn").currentId, racer)
            compare(ItemTexts.wordsIn(find("heroBlock")), ["Turbo Racer", "Play", "Details"])
        }

        function test_the_game_page_says_which_installation_play_uses() {
            start()
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Up)
            tryVerify(() => find("homePlay").activeFocus)
            keyClick(Qt.Key_Right)                      // Details
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "appDetail")
            const line = () => find("detailInstallations")
            tryVerify(() => line() !== null)
            verify(!line().visible, "one installation: no line: " + line().text)
            Library.linkInstallations(racer, play)
            tryVerify(() => line().visible && line().text === "2 installations, Play uses Flatpak", 2000, line().text)
            Library.setPreferredInstallation(racer, play)
            tryVerify(() => line().text === "2 installations, Play uses .play", 2000, line().text)
            DeviceSettings.language = "tr"
            tryVerify(() => line().text === "2 kurulum, Oyna: .play", 2000, line().text)
        }

        function test_a_refused_change_toasts_and_leaves_the_focus() {
            start()
            const n = answerSpy.count
            tc.shell.runOption("home", racer, "separate:flatpak:org.example.Puzzle")
            tryCompare(answerSpy, "count", n + 1)
            compare(answerSpy.signalArguments[n][1], "invalid")
            tryVerify(() => Notifications.model.count > 0)
            compare(Notifications.model.get(0).text, "Turbo Racer was not changed")
            compare(Notifications.model.get(0).detail, "Try again.", "the next step is the detail line")
            focusOnTheCard()
        }

        // The runner calls name the .play installation even when the game's id is the Flatpak one's.
        function test_the_runner_calls_follow_the_preferred_installation() {
            start()
            Library.linkInstallations(racer, play)
            tryVerify(() => Library.items.length === 10, 2000)
            Library.setPreferredInstallation(racer, play)
            tryVerify(() => game().play === true, 2000, "the .play is preferred: the game has its keys")
            const spy = createTemporaryObject(signalSpyComponent, tc, { target: Library, signalName: "runnerChoiceAnswered" })
            Library.runnerChoice(racer)
            tryCompare(spy, "count", 1)
            compare(spy.signalArguments[0][0], racer, "answered under the game's id")
            compare(spy.signalArguments[0][1], "ok", "asked for the .play")
        }

        Component { id: signalSpyComponent; SignalSpy {} }

        // ---- a game that runs from an installation Play does not use (Shell.itemRuns) ----

        function runningFromThePlay() {
            start()
            link()                                      // Play uses the Flatpak
            const n = launchedSpy.count
            Session.launch("play.com.example.racer", "p2")
            tryCompare(launchedSpy, "count", n + 1)
            const instance = launchedSpy.signalArguments[n][3]
            tryVerify(() => Session.running.some(r => r.instance === instance && r.state === "running"), 2000)
            return instance
        }

        function test_itemForApp_finds_the_game_by_an_installation_play_does_not_use() {
            start()
            link()
            compare(Library.itemForApp("org.example.Racer").id, racer)
            compare(Library.itemForApp("play.com.example.racer").id, racer, "the other installation")
            compare(Library.sessionAppIds(racer), ["org.example.Racer", "play.com.example.racer"], "Play's first")
        }

        function test_a_running_installation_play_does_not_use_reads_as_running_everywhere() {
            runningFromThePlay()
            const card = find("homeRow_continue").currentItem
            tryVerify(() => card.running, 2000, "the Recent card")
            verify(tc.shell.heroRunning, "the hero")
            compare(find("homePlay").text, "Resume")
            keyClick(Qt.Key_Menu)
            compare(rowIds(), ["details", "close", "gameOptions", "activity", "pin", "hide"], "no Play, and the game cannot change while it runs")
            keyClick(Qt.Key_Escape)
            focusOnTheCard()
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Up)
            tryVerify(() => find("homePlay").activeFocus)
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)                     // Games: its first card is the game
            tryCompare(tc.shell, "currentPage", "games")
            tryVerify(() => find("gamesGrid").activeFocus, 2000)
            wait(50)                                    // the Return that opened it is released
            keyClick(Qt.Key_Menu)
            compare(menu().title, "Turbo Racer")
            compare(rowIds(), ["details", "close", "gameOptions", "activity", "pin", "hide"], "the Games card too")
            keyClick(Qt.Key_Escape)
        }

        // Play's installation is a Steam game the shell cannot start (no session app id), while the .play
        // runs: the hero still shows Resume (lead review of round 2, Shell.qml primaryShown).
        function test_the_hero_shows_resume_when_play_uses_an_installation_the_shell_cannot_start() {
            start()
            link()
            const steam = "steam:367520"
            let n = answerSpy.count
            Library.linkInstallations(racer, steam)
            tryCompare(answerSpy, "count", n + 1)
            compare(answerSpy.signalArguments[n][1], "ok")
            n = answerSpy.count
            Library.setPreferredInstallation(racer, steam)
            tryCompare(answerSpy, "count", n + 1)
            compare(answerSpy.signalArguments[n][1], "ok")
            tryVerify(() => Library.sessionAppId(racer) === "", 2000, "Play uses the Steam installation")
            const started = launchedSpy.count
            Session.launch("play.com.example.racer", "p2")
            tryCompare(launchedSpy, "count", started + 1)
            tryVerify(() => Session.running.some(r => r.appId === "play.com.example.racer"), 2000)
            tryCompare(tc.shell.heroItem, "id", racer)
            verify(tc.shell.heroRunning, "the game runs from its .play")
            tryVerify(() => find("homePlay").visible, 2000, "the hero's button is shown")
            compare(find("homePlay").text, "Resume")
        }

        // While an installation runs (or closes), Play with cannot change which one Play uses: the row is dimmed and
        // Accept says why (the Shell's rule, Page.itemRunState); the game closed, it opens the picker again.
        function test_play_with_is_dimmed_while_an_installation_runs() {
            runningFromThePlay()
            openOptionsFromTheCard()
            verify(playWithRow().dimmed, "dimmed while the .play runs")
            compare(playWithRow().value, "Flatpak")
            compare(pageHints(), "back Back", "a dimmed row names no A (RUY-1709): Accept only says why")
            const n = answerSpy.count
            keyClick(Qt.Key_Return)
            tryVerify(() => Notifications.model.count > 0, 2000, "Accept says why")
            compare(Notifications.model.get(0).text, "Close the game to change this")
            verify(!picker() || !picker().shown, "no picker")
            verify(playWithRow().activeFocus)
            Session.mockReset()
            tryVerify(() => !playWithRow().dimmed, 2000, "the game has gone")
            compare(pageHints(), "accept Change|back Back", "the game closed: A changes it again")
            openThePicker()
            keyClick(Qt.Key_Escape)
            compare(answerSpy.count, n)
            DeviceSettings.language = "tr"
            Session.launch("play.com.example.racer", "p2")
            tryVerify(() => playWithRow().dimmed, 2000)
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            keyClick(Qt.Key_Return)
            tryVerify(() => Notifications.model.count > 0, 2000)
            compare(Notifications.model.get(0).text, "Değiştirmek için oyunu kapatın")
            compare(playWithRow().detail, "2 kurulum")
        }

        function test_resume_brings_back_the_running_installation_and_starts_no_second() {
            const instance = runningFromThePlay()
            const app = createTemporaryObject(appComponent, host, { pid: Session.mockPidOf(instance) })
            tc.shell.addApp(app, "p2")
            tryVerify(() => app.activeFocus, 2000)
            app.focus = false
            tc.shell.forceActiveFocus()
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemActions").activeFocus, 2000, "the Hub opens")
            HubKeys.goTo(tc, "home")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("homeRow_continue").focused, 2000)
            keyClick(Qt.Key_Menu)
            compare(rowIds(), ["resume", "close", "details", "gameOptions", "activity", "pin", "hide"])
            const n = launchedSpy.count
            keyClick(Qt.Key_Return)                     // Resume
            tryVerify(() => app.activeFocus, 2000, "the .play's window is back")
            compare(launchedSpy.count, n, "no second installation started")
        }

        function test_same_game_is_not_offered_while_the_other_game_runs() {
            start()
            const n = launchedSpy.count
            Session.launch("play.com.example.racer", "p2")
            tryCompare(launchedSpy, "count", n + 1)
            tryVerify(() => Session.running.some(r => r.appId === "play.com.example.racer"), 2000)
            // The running .play game comes first in the Recent row; the Flatpak game's card is further on.
            for (let i = 0; i < 8 && tc.shell.heroItem.id !== racer; ++i)
                keyClick(Qt.Key_Right)
            compare(tc.shell.heroItem.id, racer)
            keyClick(Qt.Key_Menu)
            compare(rowIds(), ["play", "details", "gameOptions", "activity", "pin", "hide", "uninstall"], "no Same game while the other game runs")
            keyClick(Qt.Key_Escape)
        }

        function settle() { wait(900) }

        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            for (const v of [[1280, 720, "720p"], [1920, 1080, "1080p"]]) {
                host.width = v[0]
                host.height = v[1]
                for (const lang of ["en", "tr"]) {
                    Library.resetMockForTests("installations")
                    DeviceSettings.language = lang
                    const tag = v[2] + "-" + lang
                    start()
                    keyClick(Qt.Key_Menu)               // two games, one title: the question
                    tryVerify(() => menu().opacity >= 1, 2000)
                    settle()
                    grabImage(tc.shell).save(shotsDir + "/137-installations-question-" + tag + ".png")
                    keyClick(Qt.Key_Escape)
                    link()
                    Library.setPreferredInstallation(racer, play)
                    tryVerify(() => game().launch === play, 2000)
                    openOptionsFromTheCard()            // Play with and Compatibility (Opt-multi)
                    tryVerify(() => compatRow().visible && compatRow().value !== "", 2000)
                    settle()
                    grabImage(tc.shell).save(shotsDir + "/1684-options-multi-" + tag + ".png")
                    openThePicker()                     // the installations, the .play checked (Pick-multi)
                    settle()
                    grabImage(tc.shell).save(shotsDir + "/1684-picker-multi-" + tag + ".png")
                    keyClick(Qt.Key_Escape)
                    tryVerify(() => !picker().shown && playWithRow().activeFocus, 2000)
                    Session.launch("play.com.example.racer", "p2")
                    tryVerify(() => playWithRow().dimmed, 2000)
                    settle()
                    grabImage(tc.shell).save(shotsDir + "/1684-options-running-" + tag + ".png")
                    Session.mockReset()
                    tryVerify(() => !playWithRow().dimmed, 2000)
                    keyClick(Qt.Key_Escape)
                    tryVerify(() => find("homeRow_continue").focused, 2000)
                    keyClick(Qt.Key_Menu)               // the linked game's rows
                    tryVerify(() => menu().opacity >= 1, 2000)
                    settle()
                    grabImage(tc.shell).save(shotsDir + "/137-installations-rows-" + tag + ".png")
                    keyClick(Qt.Key_Escape)
                    keyClick(Qt.Key_Up)
                    keyClick(Qt.Key_Up)
                    keyClick(Qt.Key_Right)              // Details: the game page's line
                    keyClick(Qt.Key_Return)
                    tryCompare(tc.shell, "currentPage", "appDetail")
                    settle()
                    grabImage(tc.shell).save(shotsDir + "/137-installations-page-" + tag + ".png")
                    tc.shell.destroy()
                    wait(100)
                }
            }
            host.width = 1280
            host.height = 720
        }
    }
}
