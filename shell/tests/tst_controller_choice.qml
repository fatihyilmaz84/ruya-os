import QtQuick
import QtTest
import RuyaShell

// "Controller in this game" on the game options page (RUY-2303; 04 §5.6, 02 §1.8): the row, the words under it, storing a
// choice, a running game, and which items have it. Racer is a Linux game (Automatic matches), Star Hopper a .play for
// Proton (Automatic is Xbox). Controller keys only; signs in as Ada (p2, no PIN).
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    SignalSpy { id: answeredSpy; target: Library; signalName: "controllerChoiceAnswered" }
    SignalSpy { id: setSpy; target: Library; signalName: "controllerChoiceSet" }
    SignalSpy { id: launchedSpy; target: Session; signalName: "launchFinished" }

    TestCase {
        id: tc
        name: "ControllerChoice"
        when: windowShown

        readonly property string racer: "flatpak:org.example.Racer"
        readonly property string puzzle: "flatpak:org.example.Puzzle"
        readonly property string hopper: "flatpak:play.com.example.starhopper"
        readonly property string duck: "flatpak:org.example.DuckStation"
        readonly property string matches: "The game sees a PlayStation controller as PlayStation when it can. For now, other controllers are seen as Xbox."
        readonly property string windows: "Windows games may still show Xbox buttons."
        readonly property string xbox: "The game sees an Xbox controller."
        readonly property string byKind: "Chosen for this kind of game."
        readonly property string nextStart: "The change counts the next time the game starts."
        property Shell shell: null

        function find(name) { return findChild(tc.shell, name) }
        function row() { return find("gameControllerRow") }
        function note() { return find("gameControllerNote").visible ? find("gameControllerNote").text : "" }
        function error() { return find("gameControllerError").visible ? find("gameControllerError").text : "" }
        function lastToast() { return Notifications.model.get(Notifications.model.count - 1) }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.language = "en"
            Session.mockReset()
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }
        function cleanup() {
            DeviceSettings.language = "en"
            Display.setUiScale(100)
            host.width = 1280
            host.height = 720
        }

        function start(scenario) {
            Library.resetMockForTests(scenario ?? "")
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
            wait(50)
            answeredSpy.clear()
            setSpy.clear()
            launchedSpy.clear()
        }

        // Opens the options page of `id` and waits for Library1's answer.
        function open(id) {
            tc.shell.openPage("gameOptions", { id: id })
            tryCompare(tc.shell, "currentPage", "gameOptions")
            tryVerify(() => row() && row().visible && row().currentLabel !== "", 2000, "the row is answered")
        }
        function close() {
            tc.shell.closePage()
            tryVerify(() => find("page_gameOptions") === null, 3000, "the page has gone")
        }
        function choose(id, choice) {
            const n = setSpy.count
            Library.setControllerChoice(id, choice)
            tryVerify(() => setSpy.count === n + 1)
            compare(setSpy.signalArguments[n][2], "ok")
        }

        // ---- The row and its words ----

        // A plain Linux game has a gear now, and the row is its page: focus, value, note, Back to the gear. One question.
        function test_a_linux_game_has_the_row() {
            start()
            tc.shell.openPage("appDetail", { id: tc.racer })
            tryVerify(() => find("detailPrimary") && find("detailPrimary").activeFocus, 2000)
            keyClick(Qt.Key_Right)
            verify(find("detail_options").activeFocus, "the gear")
            answeredSpy.clear()
            keyClick(Qt.Key_Return)
            tryVerify(() => row() && row().activeFocus, 2000, "the row has the focus")
            compare(row().label, "Controller in this game")
            tryCompare(row(), "currentLabel", "Automatic")
            compare(row().options.map(o => o.label), ["Automatic", "Match my controller", "Xbox"])
            compare(note(), tc.matches + " " + tc.byKind)
            compare(error(), "")
            wait(100)
            compare(answeredSpy.count, 1, "one GetControllerChoice for the page")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "appDetail")
            tryVerify(() => find("detail_options").activeFocus, 2000, "Back returns to the gear")
            compare(tc.shell.focusRepairs, 0)
        }

        function test_the_note_says_what_and_why() {
            start("play")
            open(tc.hopper)
            verify(find("gameCompatRow").visible, "beside Compatibility")
            compare(note(), tc.xbox + " " + tc.byKind, "a Windows game")
            close()
            Library.mockSetControllerPads(tc.hopper, "match")
            open(tc.hopper)
            compare(note(), tc.matches + " " + tc.windows + " Chosen by the game's maker.")
            close()
            choose(tc.hopper, "match")
            open(tc.hopper)
            compare([row().currentLabel, note()], ["Match my controller", tc.matches + " " + tc.windows], "the player's own: no why")
            close()
            choose(tc.hopper, "xbox")
            open(tc.hopper)
            compare([row().currentLabel, note()], ["Xbox", tc.xbox])
        }

        // ---- Storing ----

        function test_a_choice_is_stored_at_once_for_the_profile() {
            start()
            open(tc.racer)
            tryVerify(() => row().activeFocus, 2000)
            keyClick(Qt.Key_Right)
            tryCompare(setSpy, "count", 1)
            compare(Array.from(setSpy.signalArguments[0]).slice(0, 3), [tc.racer, "match", "ok"])
            tryVerify(() => note() === tc.matches, 2000, note())
            compare(row().currentLabel, "Match my controller")
            keyClick(Qt.Key_Return)                         // Accept steps too
            tryCompare(setSpy, "count", 2)
            tryVerify(() => note() === tc.xbox, 2000, note())
            compare(row().currentLabel, "Xbox")
            keyClick(Qt.Key_Right)                          // around to Automatic: what it comes to is asked
            tryCompare(setSpy, "count", 3)
            tryVerify(() => note() === tc.matches + " " + tc.byKind, 2000, note())
            compare(row().currentLabel, "Automatic")
            keyClick(Qt.Key_Left)
            tryCompare(setSpy, "count", 4)
            close()
            open(tc.racer)
            compare(row().currentLabel, "Xbox", "it is kept")
            Library.profile = "p1"
            tryVerify(() => row().currentLabel === "Automatic", 2000, "another profile has its own")
        }

        // A press before Library1 has answered has no list to step in.
        function test_nothing_is_stored_before_the_answer() {
            start()
            Library.mockControllerDelayMs(-1)
            tc.shell.openPage("gameOptions", { id: tc.racer })
            tryVerify(() => row() && row().activeFocus, 2000)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            wait(50)
            compare([setSpy.count, row().currentLabel, note()], [0, "", ""])
        }

        // An answer from before the store says the old choice: it does not put the row back.
        function test_an_answer_from_before_the_store_is_dropped() {
            start()
            open(tc.racer)
            tryVerify(() => row().activeFocus, 2000)
            Library.mockControllerDelayMs(200)
            find("page_gameOptions").controller.ask()       // asked: "auto"
            Library.mockControllerDelayMs(400)
            answeredSpy.clear()
            keyClick(Qt.Key_Left)
            tryCompare(setSpy, "count", 1)
            tryCompare(answeredSpy, "count", 1)
            compare([answeredSpy.signalArguments[0][2], row().currentLabel], ["auto", "Xbox"], "the old answer came")
            tryCompare(answeredSpy, "count", 2)
            compare([row().currentLabel, note()], ["Xbox", tc.xbox])
        }

        function test_a_refused_store_goes_back_and_says_so() {
            start()
            open(tc.racer)
            tryVerify(() => row().activeFocus, 2000)
            Library.mockFailRunnerCalls(["setcontroller"])
            keyClick(Qt.Key_Right)
            tryVerify(() => error() === "The choice could not be saved. Try again.", 2000)
            compare(row().currentLabel, "Automatic")
            verify(row().activeFocus)
            Library.mockFailRunnerCalls([])
            keyClick(Qt.Key_Right)
            tryVerify(() => row().currentLabel === "Match my controller" && error() === "", 2000, "the next one is stored")
        }

        function test_library1_does_not_answer() {
            start()
            Library.mockFailRunnerCalls(["getcontroller"])
            open(tc.racer)
            tryVerify(() => row().activeFocus, 2000)
            compare([row().currentLabel, row().dimmed, note()], ["Not available", true, ""])
            Library.mockFailRunnerCalls([])
            const shown = Notifications.shownCount
            keyClick(Qt.Key_Return)
            tryCompare(Notifications, "shownCount", shown + 1)
            compare(lastToast().text, "Controller: the library isn't responding")
            tryVerify(() => row().currentLabel === "Automatic" && !row().dimmed, 2000, "A asked again")
            compare(setSpy.count, 0, "nothing was stored")
        }

        function test_a_change_from_elsewhere_shows() {
            start()
            open(tc.racer)
            choose(tc.racer, "xbox")
            tryVerify(() => row().currentLabel === "Xbox" && note() === tc.xbox, 2000)
        }

        // The row is about the installation Play uses.
        function test_the_row_follows_the_installation_play_uses() {
            start()
            choose(tc.puzzle, "xbox")
            Library.linkInstallations(tc.racer, tc.puzzle)
            tryVerify(() => Library.item(tc.racer).installations.length === 2)
            open(tc.racer)
            compare(row().currentLabel, "Automatic", "Racer's own")
            Library.setPreferredInstallation(tc.racer, tc.puzzle)
            tryVerify(() => row().currentLabel === "Xbox", 2000, "Puzzle's own")
        }

        // The running game is the other installation now: nothing waits for its next start.
        function test_what_runs_follows_the_installation_play_uses() {
            start()
            choose(tc.puzzle, "xbox")
            Library.linkInstallations(tc.racer, tc.puzzle)
            tryVerify(() => Library.item(tc.racer).installations.length === 2)
            Library.launch(tc.racer)
            tryCompare(launchedSpy, "count", 1, 3000)
            const instance = launchedSpy.signalArguments[0][3]
            tryVerify(() => Session.running.some(r => r.instance === instance))
            tc.shell.endLaunch(true)
            open(tc.racer)
            compare(note(), tc.matches + " " + tc.byKind)
            Library.setPreferredInstallation(tc.racer, tc.puzzle)
            tryVerify(() => row().currentLabel === "Xbox", 2000, "Puzzle's own")
            tryVerify(() => note() === tc.xbox, 2000, "Puzzle does not run: " + note())
        }

        // ---- While the game runs ----

        function test_a_running_game_keeps_its_pads_and_the_note_says_so() {
            start()
            Library.launch(tc.racer)
            tryCompare(launchedSpy, "count", 1, 3000)
            const instance = launchedSpy.signalArguments[0][3]
            tryVerify(() => Session.running.some(r => r.instance === instance))
            tc.shell.endLaunch(true)
            open(tc.racer)
            tryVerify(() => row().activeFocus, 2000)
            compare(note(), tc.matches + " " + tc.byKind, "it runs with what the row says")
            keyClick(Qt.Key_Left)
            tryVerify(() => note() === tc.xbox + " " + tc.nextStart, 2000, note())
            compare(setSpy.signalArguments[0][2], "ok", "stored now")
            close()
            open(tc.racer)
            compare(note(), tc.xbox + " " + tc.nextStart, "also when the page is opened again")
            keyClick(Qt.Key_Left)
            tryVerify(() => note() === tc.matches, 2000, "the same as it runs with: nothing waits")
            keyClick(Qt.Key_Right)
            tryVerify(() => note() === tc.xbox + " " + tc.nextStart, 2000)
            Session.mockEndFromOutside(instance)
            tryVerify(() => note() === tc.xbox, 2000, "it has ended: the next start is the next one")
        }

        // ---- Which items have it ----

        function test_who_has_no_row_data() {
            return [
                { tag: "a Steam game", scenario: "", id: "steam:730" },
                { tag: "a plain app", scenario: "", id: "flatpak:org.example.Browser" },
                { tag: "the console's own app", scenario: "firstparty", id: "flatpak:org.ruyaos.RomManager" }
            ]
        }
        function test_who_has_no_row(data) {
            start(data.scenario)
            tryVerify(() => Library.item(data.id).id === data.id)
            verify(!GameOptions.controller(Library.item(data.id)))
            verify(!GameOptions.has(Library.item(data.id)), "no page, no gear")
            tc.shell.openPage("appDetail", { id: data.id })
            tryVerify(() => find("page_appDetail") && find("page_appDetail").atRest, 2000)
            compare(find("detail_options"), null)
        }

        // A ROM's page has Play with only; its emulator's page has the row.
        function test_a_rom_has_no_row_and_its_emulator_has() {
            start("playwith")
            tc.shell.openPage("gameOptions", { id: "rom:0123456789abcdef0123456789abcdef" })
            tryVerify(() => find("playWithRow") && find("playWithRow").activeFocus, 2000)
            wait(50)
            compare([row().visible, find("gameControllerNote").visible, answeredSpy.count], [false, false, 0], "and asks nothing")
            close()
            open(tc.duck)
            compare(row().label, "Controller in its games")
        }

        // An emulator's choice counts for every game it runs, and every sentence says so.
        function test_an_emulators_page_speaks_of_its_games() {
            start("playwith")
            open(tc.duck)
            tryVerify(() => row().activeFocus, 2000)
            compare([row().label, note()], ["Controller in its games",
                    "Its games see an Xbox controller. Chosen for this kind of app."])
            close()
            Library.launch(tc.duck)
            tryCompare(launchedSpy, "count", 1, 3000)
            tryVerify(() => Session.running.length === 1)
            tc.shell.endLaunch(true)
            Library.mockSetControllerPads(tc.duck, "match")
            open(tc.duck)
            compare(note(), "Its games see a PlayStation controller as PlayStation when they can. For now, other "
                    + "controllers are seen as Xbox. The change counts the next time it starts.")
        }

        // Down from the row above: the pane scrolls on to the note, also where the screen has room for two rows only.
        function reach() {
            tryVerify(() => find("gameCompatRow").activeFocus, 2000)
            keyClick(Qt.Key_Down)
            verify(row().activeFocus)
        }
        // The row is in view and its note ends above the hint shade (04 §5, "Note under a row").
        function noteClear() {
            const foot = find("gameControllerNote").mapToItem(tc.shell, 0, find("gameControllerNote").height).y
            const view = find("gameOptionsBody").viewport
            return foot <= find("hintShade").mapToItem(tc.shell, 0, 0).y + 0.5 && row().mapToItem(view, 0, 0).y >= -0.5
        }
        // The whole note is in the pane's view, so above the hint shade, with its row in view too.
        function noteWhole() {
            const view = find("gameOptionsBody").viewport
            const text = find("gameControllerNote")
            return noteClear() && text.visible && text.mapToItem(view, 0, text.height).y <= view.height + 0.5
        }

        // Every note the page can show, for a Windows game, a Linux game and an emulator: matching or Xbox pads, decided
        // by the kind, the package or the player, the app not running or running with the other pads.
        function test_every_note_is_whole_at_200_percent_data() {
            const words = {
                en: { match: tc.matches, xbox: tc.xbox, windows: tc.windows, maker: "Chosen by the game's maker.",
                      kind: tc.byKind, next: tc.nextStart,
                      itsMatch: "Its games see a PlayStation controller as PlayStation when they can. For now, other controllers are seen as Xbox.",
                      itsXbox: "Its games see an Xbox controller.", itsMaker: "Chosen by its maker.",
                      itsKind: "Chosen for this kind of app.", itsNext: "The change counts the next time it starts." },
                tr: { match: "Oyun, mümkün olduğunda PlayStation kontrolcüsünü PlayStation olarak görür. Şimdilik diğer kontrolcüler Xbox olarak görünür.",
                      xbox: "Oyun bir Xbox kontrolcüsü görür.",
                      windows: "Windows oyunları yine de Xbox düğmelerini gösterebilir.",
                      maker: "Oyunun yapımcısı seçti.", kind: "Bu tür oyunlar için seçildi.",
                      next: "Değişiklik, oyunun bir sonraki açılışında geçerli olur.",
                      itsMatch: "Oyunları, mümkün olduğunda PlayStation kontrolcüsünü PlayStation olarak görür. Şimdilik diğer kontrolcüler Xbox olarak görünür.",
                      itsXbox: "Oyunları bir Xbox kontrolcüsü görür.", itsMaker: "Geliştiricisi tarafından seçildi.",
                      itsKind: "Bu tür uygulamalar için seçildi.",
                      itsNext: "Değişiklik, bir sonraki açılışında geçerli olur." }
            }
            const apps = [
                { name: "windows", id: tc.hopper, scenario: "play", windows: true, emulator: false, byKind: "xbox" },
                { name: "linux", id: tc.racer, scenario: "play", windows: false, emulator: false, byKind: "match" },
                { name: "emulator", id: tc.duck, scenario: "playwith", windows: false, emulator: true, byKind: "xbox" }
            ]
            const rows = []
            for (const lang of ["en", "tr"]) {
                const w = words[lang]
                for (const app of apps) {
                    for (const by of ["kind", "package", "player"]) {
                        for (const pads of by === "kind" ? [app.byKind] : ["match", "xbox"]) {
                            for (const running of [false, true]) {
                                const its = key => w[app.emulator ? "its" + key[0].toUpperCase() + key.slice(1) : key]
                                const said = [its(pads)]
                                if (running) {
                                    said.push(its("next"))
                                } else {
                                    if (pads === "match" && app.windows)
                                        said.push(w.windows)
                                    if (by !== "player")
                                        said.push(its(by === "kind" ? "kind" : "maker"))
                                }
                                rows.push({ tag: [lang, app.name, by, pads, running ? "running" : "idle"].join("-"), lang: lang,
                                            id: app.id, scenario: app.scenario, by: by, pads: pads, running: running,
                                            note: said.join(" "),
                                            // The one note too long for the pane with its row.
                                            stop: lang === "tr" && app.name === "windows" && by === "package" && pads === "match" && !running })
                            }
                        }
                    }
                }
            }
            return rows
        }
        function test_every_note_is_whole_at_200_percent(data) {
            host.width = 1920
            host.height = 1080
            DeviceSettings.language = data.lang
            Display.setUiScale(200)
            tryCompare(Theme, "uiScale", 2)
            start(data.scenario)
            if (data.running) {                             // it starts with the other pads
                choose(data.id, data.pads === "match" ? "xbox" : "match")
                Library.launch(data.id)
                tryCompare(launchedSpy, "count", 1, 3000)
                tryVerify(() => Session.running.length === 1)
                tc.shell.endLaunch(true)
            }
            if (data.by === "package")
                Library.mockSetControllerPads(data.id, data.pads)
            choose(data.id, data.by === "player" ? data.pads : "auto")
            open(data.id)
            if (find("gameCompatRow").visible)
                reach()
            tryVerify(() => row().activeFocus, 2000)
            tryVerify(() => note() === data.note, 2000, note())
            tryCompare(row(), "opacity", 1)
            // A note that does not fit into the pane with its row is a stop of its own under it (04 §5.20).
            const text = find("gameControllerNote")
            compare(text.stop, data.stop)
            if (data.stop) {
                keyClick(Qt.Key_Down)
                tryVerify(() => text.activeFocus, 2000, "the note has the focus")
                const view = find("gameOptionsBody").viewport
                tryVerify(() => text.mapToItem(view, 0, 0).y >= -0.5 && text.mapToItem(view, 0, text.height).y <= view.height + 0.5,
                          2000, "the whole note is in the pane")
            } else {
                tryVerify(() => noteWhole(), 2000)
            }
        }

        // The longest note left: matching pads, a Windows game and who chose (the package asks for them).
        function openLongest() {
            Library.mockSetControllerPads(tc.hopper, "match")
            open(tc.hopper)
            reach()
        }

        // ---- Screenshots (dev.ps1 shots) ----

        function settle() { wait(700) }

        function test_zz_screenshots_data() {
            return [{ tag: "en-1080", lang: "en", w: 1920, h: 1080, text: 100 }, { tag: "tr-1080", lang: "tr", w: 1920, h: 1080, text: 100 },
                    { tag: "en-720", lang: "en", w: 1280, h: 720, text: 100 }, { tag: "tr-720", lang: "tr", w: 1280, h: 720, text: 100 },
                    { tag: "en-200", lang: "en", w: 1920, h: 1080, text: 200 }, { tag: "tr-200", lang: "tr", w: 1920, h: 1080, text: 200 }]
        }
        function shot(name, data) {
            settle()
            grabImage(tc.shell).save(shotsDir + "/controllerchoice-" + name + "-" + data.tag + ".png")
        }
        function startShots(data, scenario) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            host.width = data.w
            host.height = data.h
            DeviceSettings.language = data.lang
            Display.setUiScale(data.text)
            tryCompare(Theme, "uiScale", data.text / 100)
            start(scenario)
        }
        function test_zz_screenshots(data) {
            startShots(data, "play")
            open(tc.racer)
            shot("automatic", data)
            close()
            Library.launch(tc.racer)
            tryCompare(launchedSpy, "count", 1, 3000)
            tryVerify(() => Session.running.length === 1)
            tc.shell.endLaunch(true)
            open(tc.racer)
            tryVerify(() => row().activeFocus, 2000)
            keyClick(Qt.Key_Left)
            tryVerify(() => find("page_gameOptions").controller.later !== "", 2000)
            shot("next-start", data)
            close()
            open(tc.hopper)
            reach()
            shot("windows", data)
            keyClick(Qt.Key_Right)
            tryVerify(() => find("page_gameOptions").controller.choice === "match", 2000)
            shot("match", data)
            close()
            Library.mockFailRunnerCalls(["getcontroller"])
            open(tc.hopper)
            reach()
            shot("not-available", data)
        }

        function test_zz_screenshots_longest_data() { return test_zz_screenshots_data() }
        function test_zz_screenshots_longest(data) {
            startShots(data, "play")
            openLongest()
            tryVerify(() => noteWhole(), 2000)
            shot("longest", data)
        }

        function test_zz_screenshots_emulator_data() { return test_zz_screenshots_data() }
        function test_zz_screenshots_emulator(data) {
            startShots(data, "playwith")
            open(tc.duck)
            tryVerify(() => row().activeFocus && noteClear(), 2000)
            shot("emulator", data)
        }
    }
}
