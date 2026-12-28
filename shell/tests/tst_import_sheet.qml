import QtQuick
import QtTest
import RuyaShell
import "HubKeys.js" as HubKeys

// RUY-1740 (ADR-048 A12.6, A16; 04 §5.6 "Import sheet"): a manager app's start-import opens the import sheet over that
// app, by the Shell's RomDoorHost. The drive is read only after the sheet showed (one drive: straight to the scan; two:
// the choose step; none: the unplugged message); the preview shows a ToggleRow per group, the Not imported lines, To
// copy and the free space; Import answers the request ok with the job and shows the toast; Back answers cancelled;
// Import's own refusal stays on its message until the player closes it, then answers that word. The sheet never
// freezes the app; its pads go to "overlay". Its own file: ImportSession is a singleton.
// Mock profiles: p1 Player One (admin, PIN 1234), p2 Ada (standard). The stand-in ROM Manager is org.example.Retro
// ("Retro Station"). Mock drives: vol-stick "Ruya Stick" (exFAT, 64 GB), vol-card "Camera Card" (FAT32). The mock
// scan: Super Nintendo 3 games 12 MiB, PlayStation 2 games (one set) 1950 MiB, needs a system 1 game 700 MiB, a
// duplicate, 2 files that are not games, an incomplete set "Mock Chronicle", 2 files the import would refuse
// (zip/Locked.zip, a member of snes/Pack.7z); 64 GiB free.
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    // An app window with the pid of its client; it takes every key and counts the presses.
    Component {
        id: appComponent
        Rectangle {
            objectName: "standInApp"
            property string appId: "org.example.Retro"
            property int pid: 0
            property int presses: 0
            color: "steelblue"
            Rectangle { anchors { left: parent.left; right: parent.right; bottom: parent.bottom } height: parent.height / 3; color: "darkgreen" }
            Keys.onPressed: event => { presses += 1; event.accepted = true }
        }
    }

    SignalSpy { id: launchedSpy; target: Session; signalName: "launchFinished" }
    SignalSpy { id: finishedSpy; target: ImportSession; signalName: "finished" }

    TestCase {
        id: tc
        name: "ImportSheet"
        when: windowShown

        readonly property string manager: "org.example.Retro"
        readonly property double mib: 1024 * 1024
        property Shell shell: null

        function find(name) { return findChild(tc.shell, name) }
        function door() { return find("romDoor") }
        function sheet() { return find("importSheet") }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.language = "en"
            DeviceSettings.pauseGamesInHub = true
            NotificationCentre.setDontInterruptGames(true)
            ImportSession.cancel()
            Platform.mockReset()
            GameData.mockReset()
            Storage.mockReset()
            Library.resetMockForTests("")
            Session.mockReset()
            launchedSpy.clear()
            clearToasts()
        }

        function cleanup() {
            DeviceSettings.language = "en"
            NotificationCentre.setDontInterruptGames(true)
            GameData.mockFault("")
            GameData.mockReplyDelay(0)
            GameData.mockHoldScan(false)
            Display.setUiScale(0)
            host.width = 1280
            host.height = 720
        }

        function clearToasts() {
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }

        // The Shell, with `who` (Player One by default) signed in at Home.
        function start(who, pin) {
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            Profiles.switchTo(who ?? "p1", who ? (pin ?? "") : "1234")
            tryCompare(Profiles, "activeProfile", who ?? "p1")
            tryVerify(() => find("homePlay").activeFocus, 2000, "the profile starts at Home")
        }

        // Runs the manager for the active profile and puts its window in front. Returns { app, instance }.
        function openApp(appId) {
            const n = launchedSpy.count
            Session.launch(appId, Profiles.activeProfile)
            tryCompare(launchedSpy, "count", n + 1)
            const instance = launchedSpy.signalArguments[n][3]
            tryVerify(() => Session.running.some(r => r.instance === instance && r.state === "running"))
            const app = createTemporaryObject(appComponent, host, { appId: appId, pid: Session.mockPidOf(instance) })
            tc.shell.addApp(app, Profiles.activeProfile)
            tryVerify(() => tc.shell.apps.some(r => r.item === app && r.instance === instance), 2000,
                      "the window takes the instance of its process")
            tryVerify(() => app.activeFocus || door().shown, 2000, "the app takes the focus")
            return { app: app, instance: instance }
        }

        function plug(ids) {
            Storage.mockPlug(ids)
            tryVerify(() => ids.every(id => Storage.volumes.some(v => v.id === id && v.mounted)))
        }

        function ask() {
            return Platform.mockManageRequest(Profiles.activeProfile, manager, "start-import", { location: "internal" })
        }

        // The sheet shows `view` and is on screen: `visible` is false until the first frame of its fade-in, which a
        // scan's result can overtake, and nothing in it is visible before.
        function waitView(view) {
            tryVerify(() => door().shown && sheet() !== null && sheet().shown && sheet().visible && sheet().view === view, 3000,
                      "the sheet shows " + view + ": " + (sheet() ? sheet().view : "no sheet"))
            // The view's rows get their places in the next frame's layout: nothing is measured before it.
            const window = sheet().Window.window
            for (let i = 0; i < 10 && isPolishScheduled(window); ++i)
                verify(waitForPolish(window, 2000))
        }

        // Signed in, the manager in front with a stick plugged in, the request asked, the preview up.
        function openPreview(ids) {
            start()
            plug(ids ?? ["vol-stick"])
            const run = openApp(manager)
            const id = ask()
            waitView("preview")
            tryVerify(() => GameData.mockPendingReplies() === 0)
            return { id: id, run: run }
        }

        function answers() { return Platform.mockManageAnswers() }
        function calls(op) { return GameData.mockCalls().filter(c => c.op === op) }
        function text(name) { return find(name).text }
        // A size as a sentence of the sheet says it: the number and its unit never break apart.
        function size(bytes) { return Storage.formatBytes(bytes).replace(" ", "\u00a0") }
        function row(system) { return find("importSheetRow_" + system) }
        function skipTexts() {
            const out = []
            const block = find("importSheetSkips")
            for (let i = 0; i < block.children.length; ++i) {
                const t = block.children[i]
                if (t.objectName === "importSheetSkip")
                    out.push(t.text)
            }
            return out
        }
        function toastTexts() {
            const out = []
            for (let i = 0; i < Notifications.model.count; ++i)
                out.push(Notifications.model.get(i).text + " / " + Notifications.model.get(i).detail)
            for (const t of Notifications.pending)
                out.push(t.text + " / " + t.detail)
            return out
        }
        function hintTexts() { return tc.shell.hintList.map(h => h.action + " " + h.text) }

        // ---- opening ----

        // One drive: no choose step, the scan starts once the sheet showed; the words of the preview's header.
        function test_one_drive_skips_choose() {
            start()
            plug(["vol-stick"])
            openApp(manager)
            GameData.mockHoldScan(true)
            tryVerify(() => !GameDrives.reading)         // what the shell asks for a new drive (RUY-2297) is not the sheet's
            const before = GameData.mockCalls().length
            ask()
            waitView("scan")
            tryVerify(() => find("importSheetScanCancel").activeFocus, 2000, "Cancel has the focus while it scans")
            compare(text("importSheetTitle"), "Import from Ruya Stick")
            compare(hintTexts(), ["accept Select", "back Cancel"])
            tryVerify(() => GameData.mockPendingReplies() === 0)
            compare(calls("scan").length, 1)
            compare(calls("scan")[0].volume, "vol-stick")
            GameData.mockFinishScan()
            waitView("preview")
            compare(text("importSheetCaption"), "exFAT · " + Storage.formatBytes(64 * 1000 * 1000 * 1000) + " · 14 files in 3 folders")
            // Cost of one opening: the systems' names, Scan, ListLocations, ScanResult (and one more ScanResult for
            // the held scan).
            compare(GameData.mockCalls().slice(before).map(c => c.op).filter(op => op !== "listJobs" && op !== "importAvailable"),
                    ["systems", "scan", "locations", "scanResult", "scanResult"])
        }

        // Two drives: choose first (nothing is read before the pick), then the chosen one is scanned.
        function test_two_drives_choose_first() {
            start()
            plug(["vol-stick", "vol-card"])
            openApp(manager)
            ask()
            waitView("choose")
            compare(text("importSheetTitle"), "Import from USB")
            compare(text("importSheetCaption"), "More than one drive is plugged in.")
            const first = find("importSheetDrive_vol-stick")
            tryVerify(() => first.activeFocus, 2000, "the first drive has the focus")
            compare(first.detail, "exFAT · " + Storage.formatBytes(64e9) + " · " + Storage.formatBytes(44.5e9) + " free")
            compare(hintTexts(), ["accept Select", "back Cancel"])
            compare(calls("scan").length, 0, "no drive is read before the player picks one")
            keyClick(Qt.Key_Down)
            const card = find("importSheetDrive_vol-card")
            verify(card.activeFocus)
            keyClick(Qt.Key_Down)
            verify(card.activeFocus, "Down from the last drive stays")
            keyClick(Qt.Key_Return)
            waitView("preview")
            compare(calls("scan").length, 1)
            compare(calls("scan")[0].volume, "vol-card")
            compare(text("importSheetTitle"), "Import from Camera Card")
        }

        // No drive at all: the unplugged message, Close answers cancelled.
        function test_no_drive_is_the_unplugged_message() {
            start()
            openApp(manager)
            const id = ask()
            waitView("gone")
            compare(text("importSheetMessageText"), "The drive was unplugged.")
            compare(text("importSheetMessageCaption"), "Plug it in again to import from it.")
            tryVerify(() => find("importSheetClose").activeFocus)
            compare(calls("scan").length, 0)
            keyClick(Qt.Key_Return)
            tryVerify(() => answers().length === 1)
            compare([answers()[0].request, answers()[0].status, answers()[0].job], [id, "cancelled", ""])
            tryVerify(() => !door().shown)
        }

        // ---- the preview ----

        // One row per group in the scan's order, "" last; a set counted once; the Not imported lines; Import first.
        function test_the_preview_rows_and_lines() {
            openPreview()
            compare(find("importSheetRows").count, 3)
            compare(row("snes").label, "Super Nintendo")
            compare(row("snes").detail, "3 games · " + Storage.formatBytes(12 * mib))
            compare(row("psx").label, "PlayStation")
            compare(row("psx").detail, "2 games · 1 has several discs · " + Storage.formatBytes(1950 * mib))
            compare(row("needs").label, "Needs a system")
            compare(row("needs").detail, "1 game · " + Storage.formatBytes(700 * mib))
            verify(row("snes").checked && row("psx").checked && row("needs").checked, "every group on at first")
            compare(skipTexts(), ["1 is already in your library and is skipped.",
                                  "2 files are not games and stay on the drive.",
                                  "1 set is missing files and is skipped: Mock Chronicle.",
                                  "2 files can't be imported."])
            compare(text("importSheetToCopy"), Storage.formatBytes((12 + 1950 + 700) * mib))
            compare(text("importSheetFree"), size(64 * 1024 * mib) + " free on this console")
            compare(text("importSheetImport"), "Import 6 games")
            verify(find("importSheetNeedsNote").visible)
            tryVerify(() => find("importSheetImport").activeFocus, 2000, "Import has the focus first")
            compare(hintTexts(), ["accept Import", "back Cancel"])
        }

        // A toggle updates To copy and the Import label at once; the needs-a-system note follows its row.
        function test_toggling_a_row_updates_the_sums() {
            openPreview()
            tryVerify(() => find("importSheetImport").activeFocus)
            keyClick(Qt.Key_Left)
            verify(row("snes").activeFocus, "Left from Import goes to the first row")
            compare(hintTexts(), ["accept Toggle", "back Cancel"])
            keyClick(Qt.Key_Down)
            verify(row("psx").activeFocus)
            keyClick(Qt.Key_Return)
            verify(!row("psx").checked)
            compare(ImportSession.selected, ["snes", ""])
            compare(text("importSheetImport"), "Import 4 games")
            compare(text("importSheetToCopy"), Storage.formatBytes((12 + 700) * mib))
            keyClick(Qt.Key_Down)
            verify(row("needs").activeFocus)
            keyClick(Qt.Key_Down)
            verify(find("importSheetShowProblems").activeFocus, "Down from the last row reaches Show problems")
            keyClick(Qt.Key_Up)
            verify(row("needs").activeFocus, "Up goes back to the last row")
            keyClick(Qt.Key_Return)
            verify(!find("importSheetNeedsNote").visible, "no note while the group is off")
            compare(text("importSheetImport"), "Import 3 games")
            keyClick(Qt.Key_Right)
            verify(find("importSheetImport").activeFocus)
            keyClick(Qt.Key_Down)
            verify(find("importSheetCancel").activeFocus)
            keyClick(Qt.Key_Left)
            verify(row("needs").activeFocus, "Left goes back to the row last focused")
            compare(calls("import").length, 0, "a toggle calls nothing")
        }

        // Every group off: Import is dimmed and says "Import"; Accept on it sends nothing.
        function test_every_group_off_dims_import() {
            openPreview()
            keyClick(Qt.Key_Left)
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            compare(ImportSession.selected, [])
            const button = find("importSheetImport")
            verify(button.dimmed)
            compare(button.text, "Import")
            keyClick(Qt.Key_Right)
            verify(button.activeFocus)
            compare(hintTexts(), ["back Cancel"], "a dimmed Import shows no A")
            keyClick(Qt.Key_Return)
            wait(50)
            compare(calls("import").length, 0)
            compare(answers().length, 0)
        }

        // Not enough space: the free line in errorText words it, Import is dimmed, the focus starts on the first row,
        // no needs-a-system note; turning a big group off brings Import back.
        function test_not_enough_space() {
            start()
            plug(["vol-stick"])
            openApp(manager)
            GameData.mockSetFree(500 * mib)
            ask()
            waitView("preview")
            tryVerify(() => row("snes").activeFocus, 2000, "the first row has the focus")
            compare(text("importSheetFree"), "Only " + size(500 * mib)
                    + " is free on this console. Turn a system off, or free some space.")
            compare(find("importSheetFree").color, Theme.errorText)
            verify(find("importSheetImport").dimmed)
            verify(!find("importSheetNeedsNote").visible)
            keyClick(Qt.Key_Right)
            verify(find("importSheetImport").activeFocus)
            compare(hintTexts(), ["back Cancel"], "a dimmed Import shows no A (no space)")
            keyClick(Qt.Key_Left)
            verify(row("snes").activeFocus)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)                 // PlayStation off: 712 MiB
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)                 // needs a system off: 12 MiB
            verify(!find("importSheetImport").dimmed)
            verify(row("needs").activeFocus, "the focus stays where the player is")
        }

        // RUY-2204: too little space for a reason "To copy" does not show (the games already there are copied too) is said
        // in the one line, with the need; not when only the files' whole blocks make the difference.
        function test_the_room_an_import_needs_is_said() {
            const needs = (needed, free, end) => "Importing needs " + size(needed) + ", but only " + size(free)
                + " is free. Games you already have are also copied for a moment, to compare them. " + end
            const snes = { system: "snes", games: 1, multi_disc: 0, bytes: 4 * mib, duplicates: 28, room: 900 * mib }
            const result = { files: 30, duplicates: 28 }
            start()
            plug(["vol-stick"])
            openApp(manager)
            GameData.mockSetScan({ systems: [snes, { system: "psx", games: 1, multi_disc: 0, bytes: 50 * mib }], result: result })
            GameData.mockSetFree(500 * mib)
            ask()
            waitView("preview")
            tryVerify(() => row("snes").activeFocus)
            compare(text("importSheetToCopy"), Storage.formatBytes(54 * mib))
            compare(text("importSheetFree"), needs(950 * mib, 500 * mib, "Turn a system off, or free some space."))
            verify(find("importSheetImport").dimmed)
            // The paragraph is longest in Turkish: the buttons below it stay inside the sheet's padding.
            DeviceSettings.language = "tr"
            tryVerify(() => text("importSheetFree").startsWith("İçe aktarma için"))
            const cancel = find("importSheetCancel"), panel = find("importSheetPanel")
            tryVerify(() => cancel.mapToItem(panel, 0, cancel.height).y <= panel.height - sheet().padding + 0.5)
            DeviceSettings.language = "en"
            tryVerify(() => text("importSheetFree").startsWith("Importing"))
            keyClick(Qt.Key_Return)                 // Super Nintendo off: 50 MiB
            verify(!find("importSheetImport").dimmed)
            compare(text("importSheetFree"), size(500 * mib) + " free on this console")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !door().shown)

            GameData.mockSetScan({ systems: [snes], result: result })
            ask()
            waitView("preview")
            compare(text("importSheetFree"), needs(900 * mib, 500 * mib, "Free some space first."))
            keyClick(Qt.Key_Escape)
            tryVerify(() => !door().shown)

            GameData.mockSetScan({ systems: [{ system: "snes", games: 90000, multi_disc: 0, bytes: 600 * mib, room: 900 * mib }], result: result })
            ask()
            waitView("preview")
            compare(text("importSheetFree"), "Only " + size(500 * mib) + " is free on this console. Free some space first.")
        }

        // One group only and too big: no system to turn off.
        function test_one_group_too_big_says_free_some_space() {
            start()
            plug(["vol-stick"])
            openApp(manager)
            GameData.mockSetScan({ systems: [{ system: "", games: 3, multi_disc: 2, bytes: 900 * mib }],
                                   result: { files: 19, folders: 3, not_games: 14 } })
            GameData.mockSetFree(100 * mib)
            ask()
            waitView("preview")
            compare(text("importSheetFree"), "Only " + size(100 * mib)
                    + " is free on this console. Free some space first.")
            compare(row("needs").detail, "3 games · 2 have several discs · " + Storage.formatBytes(900 * mib))
            tryVerify(() => row("needs").activeFocus)
        }

        // ---- importing ----

        // Import answers the request ok with the job, closes, and the info toast shows at once over the ROM Manager that
        // asked, without the line that names it.
        function test_import_answers_ok_with_the_job_and_toasts() {
            const open = openPreview()
            tryVerify(() => find("importSheetImport").activeFocus)
            keyClick(Qt.Key_Return)
            tryVerify(() => answers().length === 1)
            const sent = calls("import")
            compare(sent.length, 1)
            compare(sent[0].volume, "vol-stick")
            compare(sent[0].owner, "p1")
            compare(sent[0].args.systems, ["snes", "psx", ""])
            compare(answers()[0].request, open.id)
            compare(answers()[0].status, "ok")
            verify(answers()[0].job.startsWith("job-"), answers()[0].job)
            compare(answers()[0].job, ImportSession.job.id, "the job Import started")
            tryVerify(() => !door().shown, 2000, "the sheet closes")
            // The answer to the player's own press: on screen at once over the app (RUY-1877, `answersPlayer`).
            verify(Notifications.dontInterrupt && Notifications.appInFront)
            verify(toastTexts().some(t => t.startsWith("Importing from Ruya Stick")), JSON.stringify(toastTexts()))
            verify(!toastTexts().some(t => t.includes("Follow it")), JSON.stringify(toastTexts()))
            verify(!Notifications.pending.some(t => t.text === "Importing from Ruya Stick"), "not held")
            tryVerify(() => open.run.app.activeFocus, 2000, "the app has the focus back")
            tryVerify(() => calls("cancelScan").length === 0 && ImportSession.state === "idle")
        }

        // Import's own refusal stays on its message (nothing answered yet); closing answers what the message says: "not-found"
        // only when the drive went.
        function test_an_import_refusal_stays_then_close_answers_it_data() {
            return [{ tag: "busy", fault: "busy", word: "busy", view: "failed", text: "The game library is busy. Try again in a moment." },
                    { tag: "failed", fault: "failed", word: "failed", view: "failed", text: "Something went wrong. Try again." },
                    { tag: "not-allowed", fault: "not-allowed", word: "failed", view: "failed", text: "Something went wrong. Try again." },
                    { tag: "not-found", fault: "not-found", word: "failed", view: "failed", text: "Something went wrong. Try again." },
                    { tag: "drive-went", fault: "not-found", pull: true, word: "not-found", view: "gone", text: "The drive was unplugged." },
                    { tag: "busy-then-drive-went", fault: "busy", pull: true, word: "not-found", view: "gone", text: "The drive was unplugged." }]
        }
        function test_an_import_refusal_stays_then_close_answers_it(data) {
            const open = openPreview()
            GameData.mockFault(data.fault)
            tryVerify(() => find("importSheetImport").activeFocus)
            keyClick(Qt.Key_Return)
            if (data.pull) {
                waitView("failed")
                Storage.eject("vol-stick")
                GameData.mockUnplug("vol-stick")
            }
            waitView(data.view)
            compare(text("importSheetMessageText"), data.text)
            compare(answers().length, 0, "nothing is answered while the message shows")
            GameData.mockFault("")
            keyClick(Qt.Key_Escape)
            tryVerify(() => answers().length === 1)
            compare([answers()[0].request, answers()[0].status, answers()[0].job], [open.id, data.word, ""])
            tryVerify(() => !door().shown)
            verify(!toastTexts().some(t => t.startsWith("Importing")), "no toast: " + JSON.stringify(toastTexts()))
        }

        // While Import is on its way, Back, a toggle and Import do nothing; its answer then closes the sheet.
        function test_nothing_acts_while_import_is_on_its_way() {
            openPreview()
            tryVerify(() => find("importSheetImport").activeFocus)
            GameData.mockReplyDelay(300)
            keyClick(Qt.Key_Return)
            verify(find("importSheet").sending)
            verify(find("importSheetImport").dimmed, "Import is dimmed while on its way")
            compare(hintTexts(), [], "neither A nor B acts: no hint")
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Left)
            keyClick(Qt.Key_Return)
            compare(answers().length, 0, "Back answered nothing")
            compare(ImportSession.selected, ["snes", "psx", ""], "the toggle did nothing")
            verify(door().shown)
            tryVerify(() => answers().length === 1, 3000)
            compare(answers()[0].status, "ok")
            compare(calls("import").length, 1, "one Import")
        }

        // The request ends (ManageClosed) while Import is on its way: the job runs, nothing is answered, no toast; the
        // late finished() of the detached Import is not the sheet's.
        // ... and its late answer is not the next request's: a sheet opened again meanwhile stays open, unanswered.
        function test_a_request_closed_while_sending_gets_no_answer() {
            const open = openPreview()
            tryVerify(() => find("importSheetImport").activeFocus)
            GameData.mockReplyDelay(1500)
            keyClick(Qt.Key_Return)
            Platform.mockCloseRequest(open.id, true, "timeout")
            tryVerify(() => !door().shown)
            verify(!sheet().sending)
            finishedSpy.clear()
            const next = ask()
            tryVerify(() => sheet().requestId === next && sheet().shown, 3000, "the next request's sheet")
            tryVerify(() => finishedSpy.count >= 1, 5000, "the first Import's late answer")
            compare(finishedSpy.signalArguments[0][0], "ok")
            tryVerify(() => GameData.mockPendingReplies() === 0, 5000)
            // The next scan meets the running job (busy, as the service); the sheet stays open for the next request.
            verify(door().shown && sheet().shown && sheet().requestId === next)
            compare(answers().length, 0, "neither request is answered by the late job")
            verify(!toastTexts().some(t => t.startsWith("Importing")), "no toast for a gone request: " + JSON.stringify(toastTexts()))
            keyClick(Qt.Key_Escape)
            tryVerify(() => answers().length === 1)
            compare([answers()[0].request, answers()[0].status], [next, "cancelled"])
        }

        // Back from the preview answers cancelled; the held scan is dropped.
        function test_back_answers_cancelled() {
            const open = openPreview()
            const scan = ImportSession.scanId
            keyClick(Qt.Key_Escape)
            tryVerify(() => answers().length === 1)
            compare([answers()[0].request, answers()[0].status, answers()[0].job], [open.id, "cancelled", ""])
            tryVerify(() => !door().shown)
            tryVerify(() => calls("cancelScan").some(c => c.scan === scan), 2000, "the scan is dropped")
            compare(ImportSession.state, "idle")
            compare(calls("import").length, 0)
        }

        // ---- messages ----

        // `head`: the caption under the title after the filesystem and size ("" for none: nothing was counted).
        function test_messages_data() {
            return [{ tag: "empty", scan: { systems: [], incomplete: [], result: { files: 5, folders: 1, not_games: 5 } },
                      view: "empty", text: "No games found on this drive.", head: "5 files in 1 folder",
                      caption: "Every folder was searched. 5 files are not games and stay on the drive.", retry: false },
                    { tag: "duplicates", scan: { systems: [], incomplete: [], result: { files: 4, folders: 1, duplicates: 4 } },
                      view: "duplicates", text: "Everything on this drive is already in your library.", head: "4 files in 1 folder",
                      caption: "Every folder was searched.", retry: false },
                    { tag: "unreadable", scan: { systems: [], result: { status: "failed", reason: "drive-unreadable" } },
                      view: "unreadable", text: "Ruya Stick can't be read.", head: "",
                      caption: "Try plugging it in again, or use another drive.", retry: true },
                    { tag: "failed", scan: { systems: [], result: { status: "failed", reason: "io-error" } },
                      view: "failed", text: "Something went wrong. Try again.", head: "", caption: "", retry: true }]
        }
        function test_messages(data) {
            start()
            plug(["vol-stick"])
            openApp(manager)
            GameData.mockSetScan(data.scan)
            const id = ask()
            waitView(data.view)
            compare(text("importSheetMessageText"), data.text)
            compare(text("importSheetMessageCaption"), data.caption)
            const stick = Storage.volumes.find(v => v.id === "vol-stick")
            compare(text("importSheetCaption"), ["exFAT", Storage.formatBytes(stick.sizeBytes)].concat(data.head ? [data.head] : []).join(" · "),
                    "the counts only where the scan counted")
            compare(find("importSheetTryAgain").visible, data.retry)
            tryVerify(() => find(data.retry ? "importSheetTryAgain" : "importSheetClose").activeFocus)
            if (data.retry) {
                compare(hintTexts(), ["accept Select", "back Close"])
                keyClick(Qt.Key_Right)
                verify(find("importSheetClose").activeFocus)
                keyClick(Qt.Key_Left)
                GameData.mockSetScan({})
                keyClick(Qt.Key_Return)
                waitView("preview")
                compare(calls("scan").length, 2, "Try again scans again")
                keyClick(Qt.Key_Escape)
            } else {
                compare(hintTexts(), ["accept Close", "back Close"])
                keyClick(Qt.Key_Return)
            }
            tryVerify(() => answers().length === 1)
            compare([answers()[0].request, answers()[0].status], [id, "cancelled"])
        }

        // The service refuses a drive the console lists as mounted (RUY-2203): it can't be read, never "unplugged"; Try
        // again reads it again, and once it is really pulled the message says so.
        function test_a_refused_drive_that_is_plugged_in_cannot_be_read() {
            start()
            plug(["vol-stick"])
            openApp(manager)
            GameData.mockFault("not-found")
            ask()
            waitView("unreadable")
            compare(text("importSheetMessageText"), "Ruya Stick can't be read.")
            tryVerify(() => find("importSheetTryAgain").activeFocus)
            const scans = calls("scan").length
            keyClick(Qt.Key_Return)
            tryVerify(() => calls("scan").length === scans + 1)
            waitView("unreadable")
            Storage.eject("vol-stick")
            waitView("gone")
            compare(text("importSheetMessageText"), "The drive was unplugged.")
        }

        // The drive is pulled while the preview shows: the unplugged message.
        function test_a_drive_pulled_while_open_shows_the_unplugged_message() {
            openPreview()
            Storage.eject("vol-stick")
            GameData.mockUnplug("vol-stick")
            waitView("gone")
            compare(text("importSheetMessageText"), "The drive was unplugged.")
            tryVerify(() => find("importSheetClose").activeFocus)
            compare(answers().length, 0)
        }

        // At most two set titles, then how many more.
        function test_incomplete_sets_name_two_then_more() {
            start()
            plug(["vol-stick"])
            openApp(manager)
            GameData.mockSetScan({ systems: [{ system: "snes", games: 1, multi_disc: 0, bytes: 4 * mib }],
                                   incomplete: [{ title: "Saga", missing: ["Saga (Disc 2).chd"] },
                                                { title: "Quest", missing: ["Quest (Disc 3).chd"] },
                                                { title: "Kart", missing: ["Kart (Disc 2).chd"] }],
                                   result: { incomplete: 3 } })
            ask()
            waitView("preview")
            compare(skipTexts(), ["3 sets are missing files and are skipped.", "Saga", "Quest", "and 1 more"])
        }

        // ---- the problems (RUY-1898) ----

        function problemRow(i) { return find("importSheetProblem_" + i) }
        function problemPart(i, name) { return findChild(problemRow(i), name) }
        function problemRecord(file, reason, code, member) {
            return { file: file, member: member ?? "", reason: reason, code: code ?? reason }
        }
        function oneGame() { return [{ system: "snes", games: 1, multi_disc: 0, bytes: 4 * mib }] }
        // A preview (or a message) of a scan that carries `problems`; `served` of the `count` named.
        function openWithProblems(problems, count, view, systems) {
            start()
            plug(["vol-stick"])
            openApp(manager)
            GameData.mockSetScan({ systems: systems ?? oneGame(), problems: problems,
                                   result: { files: 9, folders: 2, problems: count ?? problems.length } })
            ask()
            waitView(view ?? "preview")
            tryVerify(() => GameData.mockPendingReplies() === 0)
        }

        // The preview names the count in the Not imported lines and has one row to the list; the row, Down and Return
        // open it, Escape comes back to that row and a second Escape cancels the sheet.
        function test_the_problems_view_lists_each_file_and_why() {
            openPreview()
            compare(skipTexts()[3], "2 files can't be imported.")
            const entry = find("importSheetShowProblems")
            verify(entry.visible)
            compare(entry.label, "Show problems")
            tryVerify(() => find("importSheetImport").activeFocus)
            keyClick(Qt.Key_Left)
            for (let i = 0; i < 2; ++i)
                keyClick(Qt.Key_Down)
            verify(row("needs").activeFocus)
            keyClick(Qt.Key_Down)
            verify(entry.activeFocus, "Down from the last group reaches Show problems")
            compare(hintTexts(), ["accept Select", "back Cancel"])
            keyClick(Qt.Key_Return)
            waitView("problems")
            tryVerify(() => problemRow(0).activeFocus, 2000, "the first file has the focus")
            compare(hintTexts(), ["back Back"])
            compare(find("importSheetProblemList").count, 2)
            compare(problemPart(0, "importSheetProblemFile").text, "zip/Locked.zip")
            compare(problemPart(0, "importSheetProblemReason").text, "This archive is locked or packed in a way the console can't open.")
            compare(problemPart(0, "importSheetProblemDetails").text, "Details: unsupported-archive")
            compare(problemPart(1, "importSheetProblemFile").text, "snes/Pack.7z · Mock Quest (USA).sfc")
            compare(problemPart(1, "importSheetProblemReason").text, "This file is too big to import.")
            verify(!find("importSheetProblemsMore").visible, "all of them are named: no \"and N more\"")
            keyClick(Qt.Key_Down)
            verify(problemRow(1).activeFocus)
            keyClick(Qt.Key_Down)
            verify(problemRow(1).activeFocus, "Down from the last file stays")
            keyClick(Qt.Key_Up)
            verify(problemRow(0).activeFocus)
            keyClick(Qt.Key_Escape)
            waitView("preview")
            tryVerify(() => entry.activeFocus, 2000, "Back lands on Show problems")
            compare(answers().length, 0, "Back from the list does not leave the sheet")
            keyClick(Qt.Key_Right)
            verify(find("importSheetImport").activeFocus)
            keyClick(Qt.Key_Left)
            verify(entry.activeFocus, "Left from the buttons goes back to Show problems")
            keyClick(Qt.Key_Escape)
            tryVerify(() => answers().length === 1)
            compare(answers()[0].status, "cancelled")
        }

        // A scan with no problem has neither the line nor the row; Down from the last group stays.
        function test_no_problem_no_line_and_no_row() {
            start()
            plug(["vol-stick"])
            openApp(manager)
            GameData.mockSetScan({ systems: oneGame() })
            ask()
            waitView("preview")
            verify(!find("importSheetShowProblems").visible)
            compare(skipTexts(), [])
            keyClick(Qt.Key_Left)
            verify(row("snes").activeFocus)
            keyClick(Qt.Key_Down)
            verify(row("snes").activeFocus, "Down from the last group stays")
        }

        // The name is plain text, a member follows its archive, the drive as a whole is named, an unknown reason has words.
        function test_names_are_plain_text_and_the_drive_has_a_name() {
            openWithProblems([problemRecord("<b>x</b>.zip", "damaged", "bad-archive"),
                              problemRecord("games/pack.7z", "unreadable", "unreadable", "<i>m</i>.sfc"),
                              problemRecord("", "too-many-files"),
                              problemRecord("odd.bin", "mystery", "odd-code")], 4, "preview")
            keyClick(Qt.Key_Left)
            keyClick(Qt.Key_Down)
            verify(find("importSheetShowProblems").activeFocus)
            keyClick(Qt.Key_Return)
            waitView("problems")
            const first = problemPart(0, "importSheetProblemFile")
            compare(first.text, "<b>x</b>.zip")
            compare(first.textFormat, Text.PlainText, "a file name never renders as markup")
            compare(first.elide, Text.ElideMiddle)
            compare(problemPart(1, "importSheetProblemFile").text, "games/pack.7z · <i>m</i>.sfc")
            compare(problemPart(2, "importSheetProblemFile").text, "The drive", "the drive as a whole is never an empty row")
            compare(problemPart(2, "importSheetProblemReason").text, "Too many files or folders here. The rest was not looked at.")
            compare(problemPart(3, "importSheetProblemReason").text, "This file can't be imported.", "an unknown word still has words")
            compare(problemPart(3, "importSheetProblemDetails").text, "Details: odd-code")
        }

        // One sentence per reason, keyed off the reason (never the code), in English and in Turkish.
        function test_every_reason_has_its_words_in_both_languages() {
            const reasons = ["unreadable", "damaged", "unsupported", "too-large", "bad-name", "not-a-file", "bad-set",
                             "too-many-files", "duplicate"]
            const english = ["This file can't be read.", "This file is damaged.",
                             "This archive is locked or packed in a way the console can't open.", "This file is too big to import.",
                             "This name can't be used. Rename it on a computer.",
                             "This is a link or a special file, not a game file.",
                             "This disc list (cue, gdi or m3u) doesn't match the files beside it.",
                             "Too many files or folders here. The rest was not looked at.", "This file is on the drive twice."]
            openWithProblems(reasons.map((r, i) => problemRecord("f" + i + ".zip", r, "code-" + i)), 9, "preview")
            const s = sheet()
            for (let i = 0; i < reasons.length; ++i)
                compare(s.reasonText(reasons[i]), english[i], reasons[i])
            DeviceSettings.language = "tr"
            const turkish = reasons.map(r => s.reasonText(r))
            for (let i = 0; i < reasons.length; ++i)
                verify(turkish[i] !== "" && turkish[i] !== english[i], reasons[i] + " is translated: " + turkish[i])
            compare(new Set(turkish).size, reasons.length, "each reason reads differently")
            compare(s.reasonText("mystery"), "Bu dosya içe aktarılamıyor.")
            compare(s.problemName({ file: "", member: "" }), "Sürücü")
            compare(skipTexts()[skipTexts().length - 1], "9 dosya içe aktarılamıyor.")
            DeviceSettings.language = "en"
        }

        // More than the 16 served: the rest is counted in a last line; the list scrolls by whole rows with a peek.
        function test_more_than_served_says_and_n_more() {
            const many = []
            for (let i = 0; i < 16; ++i)
                many.push(problemRecord("zip/Pack " + (i + 1) + ".zip", "damaged"))
            openWithProblems(many, 20, "preview")
            compare(skipTexts(), ["20 files can't be imported."])
            keyClick(Qt.Key_Left)
            keyClick(Qt.Key_Down)
            verify(find("importSheetShowProblems").activeFocus)
            keyClick(Qt.Key_Return)
            waitView("problems")
            const list = find("importSheetProblemList")
            compare(list.count, 16)
            const more = find("importSheetProblemsMore")
            verify(more.visible)
            compare(more.text, "and 4 more")
            verify(list.scrolls, "16 rows do not fit the sheet")
            compare(list.peekIndex, list.fullRows)
            compare(problemRow(list.fullRows).opacity, Theme.peekOpacity, "the next file peeks")
            for (let i = 0; i < 15; ++i)
                keyClick(Qt.Key_Down)
            verify(problemRow(15).activeFocus, "Down reaches the 16th file")
            compare(list.firstRow, 16 - list.fullRows)
            compare(list.peekIndex, -1)
            const panel = find("importSheetPanel")
            verify(panel.y + panel.height <= sheet().bandBottom + 0.5, "the sheet ends above the hint bar")
            const moreBottom = more.mapToItem(panel, 0, more.height).y
            verify(moreBottom <= panel.height, "the last line is inside the sheet")
            keyClick(Qt.Key_Escape)
            waitView("preview")
            verify(find("importSheetShowProblems").activeFocus)
        }

        // The Not imported lines and the row grow the preview: with six groups it still ends above the hint bar.
        function test_the_row_fits_beside_many_groups() {
            start()
            plug(["vol-stick"])
            openApp(manager)
            const ids = ["snes", "n64", "psx", "megadrive", "gba", ""]
            GameData.mockSetScan({ systems: ids.map(s => ({ system: s, games: 2, multi_disc: 0, bytes: mib })),
                                   incomplete: [{ title: "Saga", missing: [] }, { title: "Quest", missing: [] }],
                                   problems: [problemRecord("a.zip", "damaged")],
                                   result: { duplicates: 1, not_games: 2, incomplete: 2, problems: 1 } })
            ask()
            waitView("preview")
            const panel = find("importSheetPanel")
            const entry = find("importSheetShowProblems")
            verify(entry.visible)
            verify(panel.y + panel.height <= sheet().bandBottom + 0.5, "the sheet ends above the hint bar")
            verify(entry.mapToItem(panel, 0, entry.height).y <= panel.height, "Show problems is inside the sheet")
            verify(find("importSheetRows").height > 0)
        }

        // The empty and the all-duplicates messages say it too, with the way in beside Close.
        function test_the_messages_name_the_problems_data() {
            return [{ tag: "empty", view: "empty", result: { files: 5, folders: 1, not_games: 5 } },
                    { tag: "duplicates", view: "duplicates", result: { files: 4, folders: 1, duplicates: 4 } }]
        }
        function test_the_messages_name_the_problems(data) {
            start()
            plug(["vol-stick"])
            openApp(manager)
            const result = Object.assign({ problems: 1 }, data.result)
            GameData.mockSetScan({ systems: [], incomplete: [], problems: [problemRecord("zip/Locked.zip", "unsupported")], result: result })
            const id = ask()
            waitView(data.view)
            const line = find("importSheetMessageProblems")
            verify(line.visible)
            compare(line.text, "1 file can't be imported.")
            const button = find("importSheetShowProblemsButton")
            verify(button.visible)
            tryVerify(() => find("importSheetClose").activeFocus, 2000, "Close keeps the focus first")
            compare(hintTexts(), ["accept Close", "back Close"])
            keyClick(Qt.Key_Left)
            verify(button.activeFocus)
            compare(hintTexts(), ["accept Select", "back Close"])
            keyClick(Qt.Key_Return)
            waitView("problems")
            tryVerify(() => problemRow(0).activeFocus)
            compare(problemPart(0, "importSheetProblemFile").text, "zip/Locked.zip")
            keyClick(Qt.Key_Escape)
            waitView(data.view)
            tryVerify(() => button.activeFocus, 2000, "Back lands on Show problems")
            keyClick(Qt.Key_Right)
            verify(find("importSheetClose").activeFocus)
            keyClick(Qt.Key_Return)
            tryVerify(() => answers().length === 1)
            compare([answers()[0].request, answers()[0].status], [id, "cancelled"])
        }

        // Without problems the messages are as they were: no line, no button.
        function test_a_message_without_problems_has_no_line_and_no_button() {
            start()
            plug(["vol-stick"])
            openApp(manager)
            GameData.mockSetScan({ systems: [], incomplete: [], result: { files: 5, folders: 1, not_games: 5 } })
            ask()
            waitView("empty")
            verify(!find("importSheetMessageProblems").visible)
            verify(!find("importSheetShowProblemsButton").visible)
        }

        // Guide holds the sheet on the problems view; it comes back there, on the file it was on.
        function test_guide_keeps_the_problems_view() {
            openPreview()
            keyClick(Qt.Key_Left)
            for (let i = 0; i < 3; ++i)
                keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            waitView("problems")
            keyClick(Qt.Key_Down)
            tryVerify(() => problemRow(1).activeFocus)
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemPanel").open, 2000, "Guide opens the Hub")
            tryVerify(() => !door().shown, 2000, "the sheet is held")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("systemPanel").open)
            waitView("problems")
            tryVerify(() => problemRow(1).activeFocus, 2000, "back on the file it was on")
        }

        // Five groups and more: a viewport of three whole rows and a peek, scrolled by whole rows.
        function test_many_groups_scroll_by_whole_rows() {
            start()
            plug(["vol-stick"])
            openApp(manager)
            const ids = ["snes", "n64", "psx", "megadrive", "gba", ""]
            GameData.mockSetScan({ systems: ids.map(s => ({ system: s, games: 2, multi_disc: 0, bytes: mib })) })
            ask()
            waitView("preview")
            const list = find("importSheetRows")
            const u = tc.shell.u
            compare(list.fullRows, 3)
            compare(list.height, 368 * u)
            compare(list.peekIndex, 3)
            compare(row("megadrive").opacity, Theme.peekOpacity)
            keyClick(Qt.Key_Left)
            for (let i = 0; i < 5; ++i)
                keyClick(Qt.Key_Down)
            verify(row("needs").activeFocus)
            compare(list.firstRow, 3)
            tryCompare(list, "contentY", list.originY + 3 * list.rowStep)
            compare(list.peekIndex, -1)
            const sheetPanel = find("importSheetPanel")
            verify(sheetPanel.y + sheetPanel.height <= sheet().bandBottom + 0.5, "the sheet ends above the hint bar")
        }

        // ---- the host ----

        // A key held from before the sheet opened (the app's A that asked) sends only repeats: they do nothing.
        function test_held_keys_do_nothing() {
            start()
            plug(["vol-stick"])
            openApp(manager)
            GameData.mockHoldScan(true)
            ask()
            waitView("scan")
            tryVerify(() => find("importSheetScanCancel").activeFocus)
            const w = tc.shell.Window.window
            for (let i = 0; i < 3; ++i) {
                keySender.press(w, Qt.Key_Return, true)
                keySender.press(w, Qt.Key_Escape, true)
            }
            keySender.release(w, Qt.Key_Return)
            keySender.release(w, Qt.Key_Escape)
            wait(50)
            verify(door().shown, "repeats neither cancel nor close")
            compare(answers().length, 0)
            GameData.mockFinishScan()
            waitView("preview")
            tryVerify(() => find("importSheetImport").activeFocus)
            keySender.hold(w, Qt.Key_Return, 4)
            tryVerify(() => answers().length === 1)
            compare(calls("import").length, 1, "a held Accept imports once")
        }

        // Over the app, never frozen, its pads to "overlay".
        function test_the_app_is_not_frozen_and_its_pads_go_to_the_overlay() {
            const open = openPreview()
            compare(find("inputRoute").route, "overlay")
            verify(!Session.mockCalls().some(c => c.startsWith("freeze")), "the sheet does not freeze the app")
            verify(Session.running.find(r => r.instance === open.run.instance).frozen !== true)
            compare(open.run.app.presses, 0, "the app got no key")
        }

        // Guide holds the sheet (the Hub opens) and keeps the scan; it comes back where it was.
        function test_guide_holds_the_sheet_and_keeps_the_scan() {
            openPreview()
            keyClick(Qt.Key_Left)
            keyClick(Qt.Key_Down)
            verify(row("psx").activeFocus)
            const scans = calls("scan").length
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemPanel").open, 2000, "Guide opens the Hub")
            tryVerify(() => !door().shown, 2000, "the sheet is held")
            compare(ImportSession.state, "ready", "the scan is kept")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("systemPanel").open)
            waitView("preview")
            tryVerify(() => row("psx").activeFocus, 2000, "back on the row it was on")
            compare(calls("scan").length, scans, "nothing scanned again")
            compare(answers().length, 0)
        }

        // A standard profile gets the sheet (no admin needed); a guest never does (answered not-allowed).
        function test_a_standard_profile_gets_the_sheet_and_a_guest_does_not() {
            start("p2", "")
            plug(["vol-stick"])
            openApp(manager)
            ask()
            waitView("preview")
            keyClick(Qt.Key_Return)
            tryVerify(() => answers().length === 1)
            compare(answers()[0].status, "ok")
            compare(calls("import")[0].owner, "p2")
            tc.shell.destroy()
            wait(50)
            Platform.mockReset()
            start("p3", "")
            openApp(manager)
            ask()
            tryVerify(() => answers().length === 1)
            compare(answers()[0].status, "not-allowed")
            verify(sheet() === null || !sheet().shown)
        }

        // A profile switch ends the request (the service closes it): the sheet goes quietly and drops its scan.
        function test_a_switch_closes_the_sheet_quietly() {
            openPreview()
            const scan = ImportSession.scanId
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tryVerify(() => !door().shown)
            tryVerify(() => calls("cancelScan").some(c => c.scan === scan), 2000, "the scan is dropped")
            wait(50)
            compare(answers().length, 0, "the shell answers nothing: the service ended it")
        }

        // ---- screenshots: EN and TR at 720p and 1080p (04 §5.6 boards i-*) ----
        function showBoard(b, pause) {
            Platform.mockReset()
            GameData.mockReset()
            Storage.mockReset()
            ImportSession.cancel()
            clearToasts()
            plug(b.drives)
            if (b.scan)
                GameData.mockSetScan(b.scan)
            if (b.free)
                GameData.mockSetFree(b.free)
            if (b.hold)
                GameData.mockHoldScan(true)
            ask()
            waitView(b.view)
            tryVerify(() => GameData.mockPendingReplies() === 0)
            if (b.delay)
                GameData.mockReplyDelay(b.delay)
            const large = Theme.uiScale > 1
            for (const k of (large ? b.largeKeys : undefined) ?? b.keys ?? [])
                keyClick(k)
            if (b.after)
                waitView(b.after)           // the view the keys open (the problems list)
            if (b.pull) {
                Storage.eject(b.drives[0])
                GameData.mockUnplug(b.drives[0])
                waitView("gone")
            }
            if (b.started) {
                // An info toast waits while the app is in front: Home (from the Hub) is where the player meets it.
                keyClick(Qt.Key_Return)
                tryVerify(() => !door().shown)
                keyClick(Qt.Key_HomePage)
                tryVerify(() => find("systemActions").activeFocus, 2000, "the Hub opens")
                HubKeys.goTo(tc, "home")
                keyClick(Qt.Key_Return)
                tryVerify(() => !tc.shell.appOpen, 2000, "Home is in front")
                tryVerify(() => Notifications.model.count > 0, 3000, "the toast shows at Home")
            }
            wait(pause ?? 900)
        }

        // Every state of the sheet, as the player reaches it (for the screenshots and the fit table below).
        function boards() {
            const four = [{ system: "snes", games: 18, multi_disc: 0, bytes: 38e6 }, { system: "gba", games: 15, multi_disc: 0, bytes: 96e6 },
                          { system: "", games: 3, multi_disc: 2, bytes: 2.9e9 }]
            const preview = { systems: four, result: { files: 51, folders: 6, duplicates: 2, not_games: 14, incomplete: 1 },
                              incomplete: [{ title: "Hollow Lantern", missing: ["Hollow Lantern (Disc 2).chd"] }] }
            // Little to copy, much to compare: the games already in the library.
            const known = { systems: [{ system: "snes", games: 2, multi_disc: 0, bytes: 4e6, duplicates: 8, room: 38e6 },
                                      { system: "psx", games: 1, multi_disc: 0, bytes: 7e8, duplicates: 29, room: 9.3e9 }],
                            result: { files: 40, folders: 6, duplicates: 37 } }
            const many = { systems: ["snes", "n64", "psx", "megadrive", "gba", ""].map((s, i) => ({ system: s, games: 9 + i, multi_disc: 0, bytes: (i + 1) * 40e6 })),
                           result: { files: 120, folders: 9 } }
            const named = [{ file: "zip/Locked.zip", member: "", reason: "unsupported", code: "unsupported-archive" },
                           { file: "snes/Pack.7z", member: "Hollow Lantern (USA).sfc", reason: "too-large", code: "member-too-large" },
                           { file: "<b>Nintendo 64</b>/Super Long Game Name With Many Words In It (Europe) (Rev 2).z64", member: "", reason: "damaged", code: "bad-header" },
                           { file: "psx/Tidepool Tennis.cue", member: "", reason: "bad-set", code: "set-empty" },
                           { file: "", member: "", reason: "too-many-files", code: "too-many-files" }]
            const withProblems = { systems: four, result: { files: 51, folders: 6, duplicates: 2, not_games: 14, incomplete: 1, problems: 5 },
                                   incomplete: preview.incomplete, problems: named }
            const sixteen = Array.from({ length: 16 }, (_, i) => ({ file: "zip/Pack " + (i + 1) + ".zip", member: "", reason: "damaged", code: "bad-archive" }))
            const toList = [Qt.Key_Left, Qt.Key_Down, Qt.Key_Down, Qt.Key_Down, Qt.Key_Return]
            const toListLarge = toList.concat([Qt.Key_Return])      // by the Not imported row's view
            // Every line of "Not imported" at once, with names as long as a drive may have them.
            const every = { systems: four, result: { files: 60, folders: 7, duplicates: 12, not_games: 14, incomplete: 12, problems: 3 },
                            incomplete: [{ title: "The Long Voyage of the Hollow Lantern (Europe)", missing: [] },
                                         { title: "Tidepool Tennis Championship Edition (Japan)", missing: [] }],
                            problems: named.slice(0, 3) }
            const boards = [
                { name: "i-one", drives: ["vol-stick"], view: "preview",
                  scan: { systems: four.slice(0, 1), result: { files: 18, folders: 1 } } },
                { name: "i-every", drives: ["vol-stick"], view: "preview", scan: every },
                { name: "i-every-full", drives: ["vol-stick"], view: "preview", scan: every, free: 1.1e9 },
                // Two sets: the other sentence with names, and both may be long.
                { name: "i-why-two", drives: ["vol-stick"], view: "preview", after: "why", large: true,
                  scan: { systems: four, incomplete: every.incomplete, problems: every.problems,
                          result: { files: 60, folders: 7, duplicates: 12, not_games: 14, incomplete: 2, problems: 3 } },
                  keys: [Qt.Key_Left, Qt.Key_Down, Qt.Key_Down, Qt.Key_Down, Qt.Key_Return] },
                { name: "i-line-needs", drives: ["vol-stick"], view: "preview",
                  scan: { systems: four, result: { files: 40, folders: 4, duplicates: 37 } } },
                { name: "i-games-120", drives: ["vol-stick"], view: "preview",
                  scan: { systems: [{ system: "snes", games: 120, multi_disc: 0, bytes: 96e6 }], result: { files: 120, folders: 3 } } },
                { name: "i-games-1240", drives: ["vol-stick"], view: "preview",
                  scan: { systems: [{ system: "snes", games: 1240, multi_disc: 0, bytes: 96e7 }], result: { files: 1240, folders: 12 } } },
                // Large text only: A on the Not imported row, the list's last.
                { name: "i-why", drives: ["vol-stick"], view: "preview", scan: every, after: "why", large: true,
                  keys: [Qt.Key_Left, Qt.Key_Down, Qt.Key_Down, Qt.Key_Down, Qt.Key_Return] },
                { name: "i-choose", drives: ["vol-stick", "vol-card"], view: "choose" },
                { name: "i-scan", drives: ["vol-stick"], view: "scan", hold: true },
                { name: "i-preview", drives: ["vol-stick"], view: "preview", scan: preview },
                { name: "i-rows", drives: ["vol-stick"], view: "preview", scan: preview,
                  keys: [Qt.Key_Left, Qt.Key_Down, Qt.Key_Down, Qt.Key_Return] },
                { name: "i-needs", drives: ["vol-stick"], view: "preview", scan: preview, keys: [Qt.Key_Left, Qt.Key_Down, Qt.Key_Down] },
                { name: "i-space", drives: ["vol-stick"], view: "preview", scan: preview, free: 1.1e9 },
                { name: "i-space-room", drives: ["vol-stick"], view: "preview", scan: known, free: 1.1e9 },
                { name: "i-space-room-one", drives: ["vol-stick"], view: "preview", free: 1.1e9,
                  scan: { systems: known.systems.slice(1), result: known.result } },
                { name: "i-many-top", drives: ["vol-stick"], view: "preview", scan: many, keys: [Qt.Key_Left] },
                { name: "i-many", drives: ["vol-stick"], view: "preview", scan: many,
                  keys: [Qt.Key_Left, Qt.Key_Down, Qt.Key_Down, Qt.Key_Down, Qt.Key_Down, Qt.Key_Down] },
                { name: "i-preview-problems", drives: ["vol-stick"], view: "preview", scan: withProblems },
                { name: "i-problems-row", drives: ["vol-stick"], view: "preview", scan: withProblems,
                  keys: [Qt.Key_Left, Qt.Key_Down, Qt.Key_Down, Qt.Key_Down] },
                { name: "i-problems", drives: ["vol-stick"], view: "preview", scan: withProblems, keys: toList, largeKeys: toListLarge, after: "problems" },
                { name: "i-problems-more", drives: ["vol-stick"], view: "preview", after: "problems", keys: toList, largeKeys: toListLarge,
                  scan: { systems: four, result: { files: 51, folders: 6, problems: 20 }, problems: sixteen } },
                { name: "i-problems-many", drives: ["vol-stick"], view: "preview",
                  scan: Object.assign({}, many, { problems: named.slice(0, 2), result: { files: 120, folders: 9, problems: 2 } }),
                  keys: [Qt.Key_Left, Qt.Key_Down, Qt.Key_Down, Qt.Key_Down, Qt.Key_Down, Qt.Key_Down, Qt.Key_Down],
                  largeKeys: [Qt.Key_Left, Qt.Key_Down, Qt.Key_Down, Qt.Key_Down, Qt.Key_Down, Qt.Key_Down, Qt.Key_Down] },
                { name: "i-empty-problems", drives: ["vol-stick"], view: "empty",
                  scan: { systems: [], result: { files: 14, folders: 2, not_games: 13, problems: 1 }, problems: named.slice(0, 1) } },
                { name: "i-incomplete", drives: ["vol-stick"], view: "preview",
                  scan: { systems: four.slice(0, 2), result: { files: 40, folders: 4, incomplete: 3 },
                          incomplete: [{ title: "Hollow Lantern", missing: [] }, { title: "Tidepool Tennis", missing: [] }, { title: "Kart", missing: [] }] } },
                { name: "i-empty", drives: ["vol-stick"], view: "empty", scan: { systems: [], result: { files: 14, folders: 2, not_games: 14 } } },
                { name: "i-duplicates", drives: ["vol-stick"], view: "duplicates", scan: { systems: [], result: { files: 4, folders: 1, duplicates: 4 } } },
                { name: "i-error", drives: ["vol-stick"], view: "unreadable", scan: { systems: [], result: { status: "failed", reason: "drive-unreadable" } } },
                { name: "i-gone", drives: ["vol-stick"], view: "preview", scan: preview, pull: true },
                { name: "i-started", drives: ["vol-stick"], view: "preview", scan: preview, started: true },
                // Last: its reply is on the way while it is looked at.
                { name: "i-importing", drives: ["vol-stick"], view: "preview", scan: preview, delay: 1500, keys: [Qt.Key_Return] }
            ]
            return boards
        }

        // ---- every state at every UI size (RUY-2408) ----
        function box(item) { return item.mapToItem(null, 0, 0, item.width, item.height) }
        function textsIn(item, out) {
            for (const c of item.children) {
                if (!c.visible)
                    continue
                if (c.truncated !== undefined && c.text !== "")
                    out.push(c)
                textsIn(c, out)
            }
            return out
        }
        // Nothing of `item` reaches out of `frame` (both in window pixels).
        function inside(item, frame) {
            const r = box(item)
            return r.x >= frame.x - 0.5 && r.y >= frame.y - 0.5 && r.x + r.width <= frame.x + frame.width + 0.5
                && r.y + r.height <= frame.y + frame.height + 0.5
        }
        // What is wrong with the picture on screen: the sheet above the hint shade, its content inside it, every button
        // whole and no text cut. A set's and a file's long name, and the short line of the Not imported row, may elide
        // (of the sentences, only one with such a name: looked at in test_why_reads_the_sentences_in_full).
        function faults() {
            const out = [], s = sheet(), shade = find("hintShade")
            let panel = box(find("importSheetPanel")), floor = 0
            // The shade ends where the card on screen does, and follows it there: wait for that before judging.
            for (let i = 0; i < 30; ++i) {
                panel = box(find("importSheetPanel"))
                floor = Math.min(s.bandBottom, shade.visible ? box(shade).y : s.bandBottom)
                if (panel.y + panel.height <= floor + 0.5)
                    break
                wait(50)
            }
            if (panel.y + panel.height > floor + 0.5)
                out.push("the sheet ends at " + Math.round(panel.y + panel.height) + ", under " + Math.round(floor))
            const content = find("importSheetContent")
            const frame = Qt.rect(panel.x, panel.y, panel.width, panel.height)
            const bottom = box(content).y + box(content).height
            if (bottom > panel.y + panel.height - s.padding + 0.5)
                out.push("content ends at " + Math.round(bottom) + ", the sheet's padding at " + Math.round(panel.y + panel.height - s.padding))
            const names = ["importSheetImport", "importSheetCancel", "importSheetScanCancel", "importSheetTryAgain", "importSheetClose",
                           "importSheetShowProblemsButton", "importSheetShowProblems", "importSheetDrive_vol-stick", "importSheetDrive_vol-card"]
            for (const name of names) {
                const b = find(name)
                if (b && b.visible && !inside(b, frame))
                    out.push(name + " is not whole: " + Math.round(box(b).y) + ".." + Math.round(box(b).y + box(b).height))
            }
            for (const t of textsIn(content, [])) {
                if (t.objectName === "buttonLabel" && t.width + 2 * Theme.spaceXxs * s.u > t.parent.width + 0.5)
                    out.push("wider than its button: " + t.text + " " + Math.round(t.width) + " of " + Math.round(t.parent.width))
                const mayElide = t.objectName === "importSheetProblemFile"
                               || (t.objectName === "detail" && t.parent && t.parent.objectName === "importSheetRow_skips")
                if (t.truncated && !mayElide && t.objectName !== "importSheetSkip")
                    out.push("cut: " + t.text)
                // A text in a list is the list's to scroll; the walk below looks at those.
                let p = t.parent
                while (p && p !== content && p.objectName !== "importSheetRows" && p.objectName !== "importSheetProblemList")
                    p = p.parent
                if (p === content && !inside(t, frame))
                    out.push("outside the sheet: " + t.text)
            }
            return out
        }
        // What has the focus is noted in `seen`; it must be whole, a list's row inside the list.
        function lookAtFocus(seen, out) {
            const item = sheet().Window.activeFocusItem
            seen.add(item.objectName)
            const frame = item.objectName.startsWith("importSheetRow_") ? find("importSheetRows") : find("importSheetPanel")
            if (!inside(item, box(frame)))
                out.push("focused " + item.objectName + " is not whole")
        }
        function press(key, times, seen, out) {
            for (let i = 0; i < times; ++i) {
                keyClick(key)
                tryVerify(() => !find("importSheetRows").moving)
                lookAtFocus(seen, out)
            }
        }
        // The pad reaches every row and button of the preview, and each is whole when it has the focus.
        function walkPreview() {
            const out = [], seen = new Set(), rows = find("importSheetRows")
            lookAtFocus(seen, out)
            press(Qt.Key_Left, 1, seen, out)
            press(Qt.Key_Up, rows.count + 1, seen, out)
            press(Qt.Key_Down, rows.count + 1, seen, out)
            press(Qt.Key_Right, 1, seen, out)
            press(Qt.Key_Up, 1, seen, out)
            press(Qt.Key_Down, 1, seen, out)
            const wanted = []
            for (let i = 0; i < rows.count; ++i)
                wanted.push(i < sheet().groups.length ? "importSheetRow_" + (sheet().groups[i].system || "needs") : "importSheetRow_skips")
            wanted.push("importSheetImport")
            if (find("importSheetCancel").visible)
                wanted.push("importSheetCancel")
            for (const name of wanted) {
                if (!seen.has(name))
                    out.push("the pad does not reach " + name)
            }
            return out
        }

        // The preview with large text on a 1080p screen, for a scan of `scan` and `free` bytes free.
        function openLarge(scan, free) {
            host.width = 1920
            host.height = 1080
            Display.setUiScale(200)
            tryCompare(Theme, "uiScale", 2)
            start()
            plug(["vol-stick"])
            openApp(manager)
            GameData.mockSetScan(scan)
            if (free)
                GameData.mockSetFree(free)
            const id = ask()
            waitView("preview")
            tryVerify(() => GameData.mockPendingReplies() === 0)
            return id
        }

        // Large text (RUY-2408): "Not imported" is the list's last row; A reads the sentences in full, warnings first, with
        // Show problems under them; Back goes back one step at a time, to that row.
        function test_why_reads_the_sentences_in_full() {
            const problem = { file: "zip/Locked.zip", member: "", reason: "unsupported", code: "unsupported-archive" }
            openLarge({ systems: [{ system: "snes", games: 18, multi_disc: 0, bytes: 38e6 }],
                        result: { files: 40, folders: 4, duplicates: 2, not_games: 5, incomplete: 12, problems: 1 },
                        incomplete: [{ title: "Hollow Lantern", missing: [] }, { title: "Tidepool Tennis", missing: [] }],
                        problems: [problem] })
            compare(text("importSheetTitle"), "Ruya Stick")
            verify(text("importSheetCaption").startsWith("38 MB to copy · exFAT · "), text("importSheetCaption"))
            tryVerify(() => find("importSheetImport").activeFocus)
            keyClick(Qt.Key_Left)
            keyClick(Qt.Key_Down)
            const skips = find("importSheetRow_skips")
            verify(skips.activeFocus, "the row after the systems")
            compare(skips.detail, "12 sets incomplete · 1 can't be imported · 2 already in library · 5 not games")
            compare(hintTexts(), ["accept Read", "back Cancel"])
            keyClick(Qt.Key_Return)
            waitView("why")
            compare(text("importSheetTitle"), "Not imported")
            compare(skipTexts(), ["12 sets are missing files and are skipped: Hollow Lantern, Tidepool Tennis and 10 more.",
                                  "1 file can't be imported.", "2 are already in your library and are skipped.",
                                  "5 files are not games and stay on the drive."])
            for (const t of textsIn(find("importSheetSkips"), []))
                verify(!t.truncated, t.text)
            tryVerify(() => find("importSheetShowProblems").activeFocus)
            compare(hintTexts(), ["accept Select", "back Back"])
            keyClick(Qt.Key_Return)
            waitView("problems")
            keyClick(Qt.Key_Escape)
            waitView("why")
            tryVerify(() => find("importSheetShowProblems").activeFocus)
            keyClick(Qt.Key_Escape)
            waitView("preview")
            tryVerify(() => find("importSheetRow_skips").activeFocus, 2000, "back on the row it was opened from")
            compare(answers().length, 0)
            keyClick(Qt.Key_Escape)
            tryVerify(() => answers().length === 1)
            compare(answers()[0].status, "cancelled")
        }

        // Without a file the import would refuse, the view has nothing to press: B goes back.
        function test_why_without_problems_has_only_back() {
            openLarge({ systems: [{ system: "snes", games: 2, multi_disc: 0, bytes: mib }], result: { files: 3, folders: 1, duplicates: 1 } })
            keyClick(Qt.Key_Left)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            waitView("why")
            verify(!find("importSheetShowProblems").visible)
            compare(hintTexts(), ["back Back"])
            verify(!find("importSheetRow_skips").activeFocus, "not on the row that opened it, which is out of sight")
            compare(sheet().Window.activeFocusItem.objectName, "importSheetNoFocus")
            keyClick(Qt.Key_Return)
            compare(sheet().view, "why")
            keyClick(Qt.Key_Escape)
            waitView("preview")
            tryVerify(() => find("importSheetRow_skips").activeFocus)
        }

        // The UI size changes while the Show problems row of the 100 % form has the focus: that row is gone in the other
        // form, so the focus is placed again.
        function test_a_size_change_places_the_focus_again() {
            host.width = 1920
            host.height = 1080
            start()
            plug(["vol-stick"])
            openApp(manager)
            GameData.mockSetScan({ systems: [{ system: "snes", games: 2, multi_disc: 0, bytes: mib }],
                                   result: { files: 3, folders: 1, problems: 1 },
                                   problems: [{ file: "a.zip", member: "", reason: "damaged", code: "bad-archive" }] })
            ask()
            waitView("preview")
            tryVerify(() => find("importSheetImport").activeFocus)
            keyClick(Qt.Key_Left)
            keyClick(Qt.Key_Down)
            verify(find("importSheetShowProblems").activeFocus)
            Display.setUiScale(200)
            tryCompare(Theme, "uiScale", 2)
            tryVerify(() => find("importSheetImport").activeFocus, 2000, "Import, not the row that went")
            verify(!find("importSheetShowProblems").visible)
        }

        // Problems opened from "Not imported", then the size goes to 100 %, where that view is not: Back goes to the preview.
        function test_back_from_problems_after_the_size_went_to_100() {
            openLarge({ systems: [{ system: "snes", games: 2, multi_disc: 0, bytes: mib }],
                        result: { files: 3, folders: 1, problems: 1 },
                        problems: [{ file: "a.zip", member: "", reason: "damaged", code: "bad-archive" }] }, 0)
            sheet().openWhy()
            waitView("why")
            sheet().openProblems()
            waitView("problems")
            Display.setUiScale(100)
            tryCompare(Theme, "uiScale", 1)
            keyClick(Qt.Key_Escape)
            waitView("preview")
        }

        // The one line above Import, by priority: no room, something left out, games that wait for a system, the drive.
        function test_the_line_above_import_by_priority_data() {
            const snes = { system: "snes", games: 2, multi_disc: 0, bytes: 4 * mib }
            const needs = { system: "", games: 1, multi_disc: 0, bytes: 4 * mib }
            const room = "Only " + size(mib) + " is free on this console. Turn a system off, or free some space."
            const out = []
            const add = (tag, language, scan, free, line, colour) => out.push({ tag: tag, language: language, scan: scan, free: free,
                                                                              line: line, colour: colour })
            const all = { systems: [snes, needs], result: { files: 4, folders: 1, incomplete: 1 } }
            const waits = { systems: [snes, needs], result: { files: 3, folders: 1, duplicates: 1, not_games: 2 } }
            const plain = { systems: [snes], result: { files: 2, folders: 1 } }
            add("no room beats the rest", "en", all, mib, room, "errorText")
            add("left out", "en", all, 0, "Some files are not imported.", "warningText")
            add("a refused file", "en", { systems: [snes], result: { files: 2, folders: 1, problems: 1 } }, 0,
                "Some files are not imported.", "warningText")
            add("left out tr", "tr", all, 0, "Baz\u0131 dosyalar i\u00e7e aktar\u0131lm\u0131yor.", "warningText")
            add("waits", "en", waits, 0, "Games that need a system wait in ROM Manager.", "textDim")
            add("waits tr", "tr", waits, 0, "Sistem gereken oyunlar ROM Y\u00f6neticisi\u2019nde bekler.", "textDim")
            add("the drive", "en", plain, 0, "The drive is not changed, and nothing on it is run.", "textDim")
            return out
        }
        function test_the_line_above_import_by_priority(data) {
            DeviceSettings.language = data.language
            openLarge(data.scan, data.free)
            tryCompare(find("importSheetLine"), "text", data.line)
            verify(Qt.colorEqual(find("importSheetLine").color, Theme[data.colour]))
        }

        // The compact column is narrow: a count that does not fit Import's pill is not said there.
        function test_a_count_too_long_for_import_is_left_out_data() {
            return [{ tag: "36 tr", language: "tr", games: 36, says: "36 oyunu i\u00e7e aktar" },
                    { tag: "1240 tr", language: "tr", games: 1240, says: "\u0130\u00e7e aktar" },
                    { tag: "1240 en", language: "en", games: 1240, says: "Import" }]
        }
        function test_a_count_too_long_for_import_is_left_out(data) {
            DeviceSettings.language = data.language
            openLarge({ systems: [{ system: "snes", games: data.games, multi_disc: 0, bytes: 4 * mib }], result: { files: data.games, folders: 1 } })
            tryCompare(find("importSheetImport"), "text", data.says)
        }

        // The one line above Import says what the "To copy" card says at 100 %; Import and Cancel stay where they are
        // while it changes.
        function test_the_line_above_import() {
            const snes = { system: "snes", games: 2, multi_disc: 0, bytes: 4e6, duplicates: 8, room: 38e6 }
            const psx = { system: "psx", games: 1, multi_disc: 0, bytes: 7e8, duplicates: 29, room: 9.3e9 }
            openLarge({ systems: [snes, psx], result: { files: 40, folders: 6, duplicates: 37 } }, 1.1e9)
            const line = () => find("importSheetLine"), at = () => box(find("importSheetImport")).y
            const free = size(1.1e9), needed = size(ImportSession.neededBytes)
            compare(line().text, "Only " + free + " is free, and " + needed
                                 + " is needed: games you have are copied too. Turn a system off, or free some space.")
            verify(Qt.colorEqual(line().color, Theme.errorText))
            verify(find("importSheetImport").dimmed)
            const before = at()
            tryVerify(() => find("importSheetRow_snes").activeFocus, 2000, "the first system when nothing can be imported")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)      // PlayStation off: it fits
            tryCompare(line(), "text", "The drive is not changed, and nothing on it is run.")
            verify(Qt.colorEqual(line().color, Theme.textDim))
            verify(!find("importSheetImport").dimmed)
            compare(at(), before, "Import has not moved")
            verify(!find("importSheetSummary").visible && !find("importSheetNeedsNote").visible)
        }

        function test_every_state_fits_data() {
            const out = []
            for (const size of [[1920, 1080], [1280, 720]]) {
                for (const scale of [100, 125, 150, 200]) {
                    for (const lang of ["en", "tr"])
                        out.push({ tag: size[1] + "p " + scale + " " + lang, size: size, scale: scale, lang: lang })
                }
            }
            return out
        }
        function test_every_state_fits(data) {
            host.width = data.size[0]
            host.height = data.size[1]
            DeviceSettings.language = data.lang
            Display.setUiScale(data.scale)
            tryCompare(Theme, "uiScale", data.scale / 100)
            start()
            openApp(manager)
            const bad = []
            for (const b of boards()) {
                if (b.started || b.large && data.scale === 100)
                    continue        // Home with a toast is no state of the sheet
                showBoard(b, 0)
                const found = faults()
                // A line of text is a pixel higher on Linux: a view that fits to the pixel here does not there.
                const preview = find("importSheetPreview")
                if (b.after === "why" && preview.height > preview.room - Theme.spaceXxs * sheet().u)
                    found.push("no slack: " + Math.round(preview.height) + " of " + Math.round(preview.room))
                if (b.view === "preview" && !b.after && !b.pull && !b.delay)
                    found.push(...walkPreview(), ...faults())
                bad.push(...found.map(f => b.name + ": " + f))
                GameData.mockHoldScan(false)
                if (b.delay) {
                    GameData.mockReplyDelay(0)
                    tryVerify(() => !door().shown, 3000)
                }
            }
            compare(bad.join("\n"), "")
        }

        function test_zz_screenshots_import_sheet() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            for (const v of [[1280, 720, 100], [1920, 1080, 100], [1920, 1080, 200]]) {      // the fit table measures 150 %
                host.width = v[0]
                host.height = v[1]
                Display.setUiScale(v[2])
                tryCompare(Theme, "uiScale", v[2] / 100)
                const size = v[2] === 100 ? "" : "-" + v[2]
                for (const lang of ["en", "tr"]) {
                    DeviceSettings.language = lang
                    Session.mockReset()         // i-started left the manager paused at Home
                    launchedSpy.clear()
                    start()
                    openApp(manager)
                    for (const b of boards()) {
                        if (b.name === "i-importing" || b.large && v[2] === 100)
                            continue
                        showBoard(b)
                        grabImage(tc.shell).save(shotsDir + "/import-sheet-" + b.name + "-" + lang + "-" + host.height + "p" + size + ".png")
                        GameData.mockHoldScan(false)
                    }
                    tc.shell.destroy()
                    wait(100)
                }
            }
        }
    }
}
