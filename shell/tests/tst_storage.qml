import QtQuick
import QtTest
import RuyaShell
import "LiveRows.js" as LiveRows
import "SettingsNav.js" as SettingsNav

// Settings -> Storage against the mock backend: the console's own storage ("This console", T-196:
// numbers, rows updated in place, the low-space bar, a late reply), the size formatter, every status string of the
// contract, a drive appearing (one toast, the list updates, focus stays valid), eject by keys
// ("Safe to remove"), a busy drive staying listed with a message, and Back on the unsupported
// drive. Signs in as "Ada" (p2, no PIN). The mock is reset before every test (the USB stick
// is not plugged in until a test asks for it).
Item {
    id: host
    width: 1280
    height: 720

    // Every answer of the service, in order: { op, id, status }.
    property var answers: []
    Connections {
        target: Storage
        function onFinished(op, id, status) { host.answers = host.answers.concat([{ op: op, id: id, status: status }]) }
    }

    SignalSpy { id: addedSpy; target: Storage; signalName: "driveAdded" }
    SignalSpy { id: goneSpy; target: Storage; signalName: "volumeGone" }
    SignalSpy { id: listedSpy; target: Storage; signalName: "volumesChanged" }
    SignalSpy { id: drivesSpy; target: Storage; signalName: "formatDrivesChanged" }
    SignalSpy { id: answeredSpy; target: Storage; signalName: "formatAnswered" }
    SignalSpy { id: answers; target: Storage; signalName: "finished" }

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    TestCase {
        id: tc
        name: "Storage"
        when: windowShown

        property Shell shell: null

        function find(name) { return findChild(tc.shell, name) }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            Storage.mockReset()
            GameDriveAway.ejects = []                    // an eject whose answer the reset took
            tryVerify(() => Storage.volumes.length === 2)
            host.answers = []
            addedSpy.clear()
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
            DeviceSettings.language = "en"
            Display.setUiScale(0)
            clearToasts()
        }

        function clearToasts() {
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }

        function toastTexts() {
            const out = []
            for (let i = 0; i < Notifications.model.count; ++i)
                out.push(Notifications.model.get(i).text + (Notifications.model.get(i).detail !== "" ? ": " + Notifications.model.get(i).detail : ""))
            return out
        }

        function toastCount(text) { return toastTexts().filter(t => t === text).length }

        function openStoragePane() {
            keyClick(Qt.Key_Up)                          // the section nav
            for (let i = 0; i < 5; ++i)
                keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)                      // Settings
            tryCompare(tc.shell, "currentPage", "settings")
            const list = find("categoryList")
            tryVerify(() => list.activeFocus, 2000, "category list has focus")
            SettingsNav.select(tc, "storage")
            keyClick(Qt.Key_Right)
            tryVerify(() => find("paneStorage").visible)
            tryVerify(() => find("storageInternal").activeFocus, 2000, "the first row (This console) takes focus")
        }

        // Down (or else up) to the named row (which must exist), asserting that the pane keeps focus.
        function goTo(name) {
            tryVerify(() => find(name) !== null && find(name).visible, 3000, name + " exists")
            for (let i = 0; i < 25 && !find(name).activeFocus; ++i)
                keyClick(Qt.Key_Down)
            for (let i = 0; i < 25 && !find(name).activeFocus; ++i)
                keyClick(Qt.Key_Up)                      // the row is above the focused one
            tryVerify(() => find(name).activeFocus, 2000, name + " has focus")
        }

        function volume(id) { return Storage.volumes.find(v => v.id === id) }

        function menu() { return find("optionsMenu") }
        function menuRowIds() { return menu().rows.map(r => r.id) }

        // Accept on a mounted removable drive opens its Options menu (RUY-1178: several actions, none main).
        function openDriveMenu(id) {
            goTo("storageVol_" + id)
            keyClick(Qt.Key_Return)
            tryVerify(() => menu().shown, 2000, "A opens the menu of " + id)
            tryVerify(() => menu().activeFocus, 2000, "the menu has the focus")
        }

        // Down to the row of this action in the open menu, then Accept: the menu closes first, then the action runs.
        function chooseOption(action) {
            for (let i = 0; i < 8 && menu().rows[menu().current].id !== action; ++i)
                keyClick(Qt.Key_Down)
            compare(menu().rows[menu().current].id, action)
            keyClick(Qt.Key_Return)
            tryVerify(() => !menu().shown, 2000, "the menu closed")
        }

        function answerFor(op, id) {
            return host.answers.find(a => a.op === op && a.id === id)
        }

        // RUY-2318: a drive's row says what is free beside its name while that fits, else on a second line: never cut.
        function test_a_drives_free_space_is_never_cut_data() {
            const out = []
            for (const lang of ["en", "tr"])
                for (const scale of [100, 150, 200])
                    out.push({ tag: lang + " " + scale, lang: lang, scale: scale })
            return out
        }
        function test_a_drives_free_space_is_never_cut(data) {
            Storage.mockPlugStick()
            tryVerify(() => volume("vol-stick") !== undefined)
            openStoragePane()
            DeviceSettings.language = data.lang
            Display.setUiScale(data.scale === 100 ? 0 : data.scale)
            tryCompare(Theme, "uiScale", data.scale / 100)
            for (const v of Storage.volumes.filter(x => x.mounted)) {
                const name = "storageVol_" + v.id
                tryVerify(() => find(name) !== null && find(name).width > 0)
                const row = find(name)
                waitForRendering(tc.shell)
                const shown = findChild(row, row.twoLines ? "detail" : "value")
                tryVerify(() => shown.text !== "" && !shown.truncated, 2000, name + " is cut: " + shown.text)
                verify(!findChild(row, "label").truncated, name + ": the name is whole")
                if (data.scale === 100)
                    verify(!row.twoLines, name + ": one line where the value fits")
            }
        }

        function test_format_bytes() {
            DeviceSettings.language = "en"
            compare(Storage.formatBytes(1500000000), "1.5 GB")
            compare(Storage.formatBytes(32000000000), "32 GB", "a trailing .0 is dropped")
            compare(Storage.formatBytes(0), "0 bytes")
            compare(Storage.formatBytes(-5), "0 bytes", "negative sizes are shown as 0")
            compare(Storage.formatBytes(1023), "1 kB", "1023 B is 1.0 kB (SI)")
            DeviceSettings.language = "tr"
            compare(Storage.formatBytes(1500000000), "1,5 GB", "the shell language, not the system's")
            compare(Storage.formatBytes(32000000000), "32 GB")
        }

        function test_eject_in_flight_sends_one_eject() {
            Storage.mockPlugStick()
            tryVerify(() => volume("vol-stick") !== undefined)
            openStoragePane()
            openDriveMenu("vol-stick")
            Storage.mockHoldEject(true)                  // an unmount that takes a while
            chooseOption("eject")
            tryVerify(() => Storage.mockEjectCalls() === 1, 2000, "one eject sent")
            tryVerify(() => find("storageVol_vol-stick").activeFocus, 2000, "the menu gave the focus back to the drive's row")
            compare(find("storageVol_vol-stick").kind, "info", "a drive being ejected is a fact until it leaves (RUY-1240)")
            compare(shownHints(), "back Back", "A does nothing while it is ejected, so no A hint (RUY-1240)")
            keyClick(Qt.Key_Return)                      // a second Accept, a key repeat: the drive being ejected has no menu
            wait(100)                                    // a menu would have opened by now
            verify(!menu().shown, "no menu for a drive that is being ejected")
            keyClick(Qt.Key_Return)
            GameDriveAway.eject("vol-stick")             // and who asks for it once more sends nothing
            wait(100)                                    // a second call would have arrived by now
            compare(tc.shell.currentPage, "settings", "no row of a stale menu ran (Packages would have opened a page)")
            compare(Storage.mockEjectCalls(), 1, "still one eject")
            Storage.mockHoldEject(false)                 // the answer comes
            tryVerify(() => volume("vol-stick") === undefined, 2000, "ejected")
            tryVerify(() => toastTexts().includes("Safe to remove"), 2000)
            compare(Storage.mockEjectCalls(), 1)
        }

        function test_republished_list_keeps_one_inserted_toast() {
            Storage.mockPlugStick()
            tryVerify(() => toastCount("Drive inserted: Ruya Stick") === 1, 2000, "one toast")
            compare(addedSpy.count, 1)
            listedSpy.clear()
            Storage.mockRepublish()
            tryCompare(listedSpy, "count", 1, 2000, "the list was published again")
            compare(addedSpy.count, 1, "no second driveAdded")
            compare(toastCount("Drive inserted: Ruya Stick"), 1, "still one toast")
        }

        // A stick with two partitions: one toast naming the first and counting the second.
        // A volume's id is a place: whoever kept it hears when its drive went, also when the next drive has the id at once.
        function test_a_volume_is_gone_when_its_drive_is() {
            Storage.mockPlugStick()
            tryVerify(() => Storage.volumes.some(v => v.id === "vol-stick"))
            goneSpy.clear()
            listedSpy.clear()
            Storage.mockSetLabel("vol-stick", "Renamed")
            Storage.mockSetFree("vol-stick", 1000)
            tryVerify(() => Storage.volumes.some(v => v.id === "vol-stick" && v.label === "Renamed" && v.freeBytes === 1000))
            compare(goneSpy.count, 0, "the same drive")
            Storage.mockSwapVolume("vol-stick", "KINGSTON")
            tryCompare(goneSpy, "count", 1)
            compare(goneSpy.signalArguments[0][0], "vol-stick")
            verify(Storage.volumes.some(v => v.id === "vol-stick" && v.label === "KINGSTON"), "the new list is there")
            Storage.eject("vol-stick")
            tryCompare(goneSpy, "count", 2)
            Storage.mockPlugStick()
            tryVerify(() => Storage.volumes.some(v => v.id === "vol-stick"))
            compare(goneSpy.count, 2)
        }
        // ---- formatting (RUY-56): the backend's side; the screens are RUY-57

        function formatDrive(drive) { return Storage.formatDrives.find(d => d.drive === drive) }
        function askFormatDrives(count) {
            drivesSpy.clear()
            Storage.refreshFormatDrives()
            tryCompare(drivesSpy, "count", 1)
            compare(Storage.formatDrives.length, count)
        }
        function askFormat(token, label, admin, pin) {
            answeredSpy.clear()
            Storage.format(token, "exfat", label, admin, pin)
            tryCompare(answeredSpy, "count", 1)
            compare(answeredSpy.signalArguments[0][0], token)
            return answeredSpy.signalArguments[0][1]
        }

        function test_a_format_makes_one_new_volume_of_the_whole_drive() {
            Storage.mockPlug(["vol-stick", "vol-stick-2"])
            tryVerify(() => Storage.volumes.length === 4)
            askFormatDrives(2)
            const drive = formatDrive("drive-stick")
            const token = drive.token     // `drive` reads the live list
            compare(drive.volumes.length, 2)
            compare(drive.recommended, "exfat")
            compare(drive.maxLabel, 11)
            Storage.mockHoldFormat(true)
            compare(askFormat(token, "GAMES", "p1", "1234"), "ok", "it has started")
            tryVerify(() => Storage.formatState.state === "working")
            compare(Storage.formatState.drive, "drive-stick")
            answers.clear()
            Storage.eject("vol-stick-2")
            tryCompare(answers, "count", 1)
            compare(answers.signalArguments[0][2], "busy")
            askFormatDrives(2)
            verify(Storage.formatDrives.every(d => d.refused === "busy" && d.token === ""))
            compare(askFormat(token, "GAMES", "p1", "1234"), "busy")
            Storage.mockHoldFormat(false)
            tryVerify(() => Storage.formatState.state === "ok")
            tryVerify(() => Storage.volumes.length === 3)
            const made = Storage.volumes.find(v => v.id === Storage.formatState.volume)
            compare(made.label, "GAMES")
            compare(made.drive, "drive-stick")
            verify(made.mounted && Storage.formatState.erased)
            compare(askFormat(token, "GAMES", "p1", "1234"), "changed", "a token is used once")
        }

        function test_a_format_is_refused_by_the_services_rules() {
            askFormatDrives(1)
            const token = Storage.formatDrives[0].token
            compare(askFormat(token, "TWELVE UNITS", "p1", "1234"), "invalid")
            compare(askFormat(token, "a/b", "p1", "1234"), "invalid")
            compare(askFormat("", "GAMES", "p1", "1234"), "invalid")
            compare(askFormat(token, "GAMES", "p2", "1234"), "forbidden")
            compare(askFormat("another", "GAMES", "p1", ""), "changed", "the drive before the PIN")
            compare(askFormat(token, "GAMES", "p1", ""), "pin-required")
            compare(askFormat(token, "GAMES", "p1", "9999"), "wrong-pin")
            compare(answeredSpy.signalArguments[0][2], 4)
            compare(Storage.formatState.state, "idle")
            compare(Storage.volumes.length, 2)
        }

        function test_a_failed_format_says_whether_the_drive_is_empty() {
            for (const erased of [false, true]) {
                Storage.mockReset()
                Storage.mockPlugBlank(true)
                tryVerify(() => Storage.formatState.state === "idle")
                askFormatDrives(2)
                compare(formatDrive("drive-blank").volumes.length, 0)
                Storage.mockFailFormat(erased ? "failed" : "busy", erased)
                compare(askFormat(formatDrive("drive-old").token, "GAMES", "p1", "1234"), "ok")
                tryVerify(() => Storage.formatState.state === "failed")
                compare(Storage.formatState.reason, erased ? "failed" : "busy")
                compare(Storage.formatState.erased, erased)
                tryVerify(() => Storage.volumes.length === (erased ? 1 : 2))
            }
        }

        function test_a_late_answer_does_not_bring_an_old_token_back() {
            Storage.mockRefreshFormatDrivesDelayed(60)
            Storage.mockPlugStick()
            askFormatDrives(2)
            tryVerify(() => Storage.mockPendingReplies() === 0)
            compare(Storage.formatDrives.length, 2)
        }

        function test_two_partitions_of_one_drive_give_one_toast() {
            verify(Storage.groupWindowMs > 0, "the window is visible to QML (the waits below depend on it)")
            Storage.mockPlug(["vol-stick", "vol-stick-2"])
            tryVerify(() => toastCount("Drive inserted: Ruya Stick (and 1 more)") === 1, 2000, "one toast")
            wait(Storage.groupWindowMs + 200)            // a second toast would have come by now
            compare(addedSpy.count, 1, "one driveAdded")
            compare(addedSpy.signalArguments[0][0], "drive-stick")
            compare(addedSpy.signalArguments[0][2], 2)
            compare(toastTexts().filter(t => t.startsWith("Drive inserted")).length, 1, "no other drive toast")
            verify(volume("vol-stick") !== undefined && volume("vol-stick-2") !== undefined, "both listed")
            compare(volume("vol-stick-2").drive, volume("vol-stick").drive)
        }

        // Partitions that arrive in separate lists, inside the window, still join the first.
        function test_a_partition_that_follows_inside_the_window_joins_the_toast() {
            Storage.mockPlug(["vol-stick"])
            Storage.mockPlug(["vol-stick-2"])
            tryVerify(() => toastCount("Drive inserted: Ruya Stick (and 1 more)") === 1, 2000, "one toast")
            wait(Storage.groupWindowMs + 200)
            compare(addedSpy.count, 1)
        }

        function test_two_different_drives_give_two_toasts() {
            Storage.mockPlug(["vol-stick", "vol-card"])
            tryVerify(() => toastCount("Drive inserted: Ruya Stick") === 1, 2000, "the stick")
            tryVerify(() => toastCount("Drive inserted: Camera Card") === 1, 2000, "the card")
            wait(Storage.groupWindowMs + 200)
            compare(addedSpy.count, 2)
            compare(toastTexts().filter(t => t.startsWith("Drive inserted")).length, 2)
        }

        // A partition we do not mount stays listed but is not counted; a drive that has nothing
        // else gives no toast.
        function test_unsupported_partitions_are_listed_but_not_counted() {
            Storage.mockPlug(["vol-stick", "vol-stick-raw"])
            tryVerify(() => toastCount("Drive inserted: Ruya Stick") === 1, 2000, "no count for the raw partition")
            tryVerify(() => volume("vol-stick-raw") !== undefined, 2000, "still listed")
            compare(volume("vol-stick-raw").filesystem, "unknown")
            compare(addedSpy.signalArguments[0][2], 1)
            addedSpy.clear()
            Storage.mockPlug(["vol-odd"])
            tryVerify(() => volume("vol-odd") !== undefined, 2000, "listed")
            wait(Storage.groupWindowMs + 200)
            compare(addedSpy.count, 0, "no driveAdded")
            compare(toastTexts().filter(t => t.startsWith("Drive inserted")).length, 1, "no toast for the unsupported drive")
        }

        // A stick pulled again inside the grouping window is never announced.
        function test_a_drive_ejected_inside_the_window_gives_no_toast() {
            Storage.mockPlugStick()
            Storage.eject("vol-stick")
            tryVerify(() => answerFor("eject", "vol-stick") !== undefined, 2000, "ejected")
            wait(Storage.groupWindowMs + 200)
            compare(addedSpy.count, 0, "no driveAdded")
            compare(toastTexts().filter(t => t.startsWith("Drive inserted")).length, 0, "no toast")
            verify(volume("vol-stick") === undefined)
        }

        // Without a mark of an eject (a shell that was restarted, an eject that ended elsewhere) a volume that was not mounted was not pulled.
        function test_a_volume_that_is_not_mounted_is_not_pulled_data() { return [{ tag: "vol-odd", ejected: true }, { tag: "vol-stick", ejected: false }] }
        function test_a_volume_that_is_not_mounted_is_not_pulled(data) {
            Storage.mockPlug([data.tag])
            tryVerify(() => volume(data.tag) !== undefined)
            compare(volume(data.tag).mounted, !data.ejected)
            goneSpy.clear()
            Storage.mockUnplug(data.tag)
            tryCompare(goneSpy, "count", 1)
            compare(Array.from(goneSpy.signalArguments[0]), [data.tag, data.ejected])
        }

        // Plugged in, pulled and plugged in again inside the window: one volume, not "and 1 more".
        function test_a_volume_plugged_in_twice_inside_the_window_counts_once() {
            Storage.mockPlugStick()
            Storage.eject("vol-stick")
            Storage.mockPlugStick()
            tryVerify(() => toastCount("Drive inserted: Ruya Stick") === 1, 2000, "one toast")
            wait(Storage.groupWindowMs + 200)
            compare(addedSpy.count, 1)
            compare(addedSpy.signalArguments[0][2], 1, "one volume")
            compare(toastTexts().filter(t => t.startsWith("Drive inserted")).length, 1)
            verify(volume("vol-stick") !== undefined)
        }

        // Ejects `id` and returns the status of the answer. A top-level function: qmllint goes
        // blind on a local declared inside a nested one (T-189, scripts/lint-test-members.ps1).
        function ejectStatus(seen, id) {
            host.answers = []
            Storage.eject(id)
            tryVerify(() => answerFor("eject", id) !== undefined, 2000, "eject " + id + " answered")
            const status = answerFor("eject", id).status
            seen.add(status)
            return status
        }

        function test_contract_statuses() {
            const seen = new Set()
            const run = (id) => ejectStatus(seen, id)
            compare(run(""), "invalid")
            compare(run("nope"), "unknown-volume")
            compare(run("vol-stick"), "unknown-volume", "not plugged in yet")
            compare(run("vol-internal"), "failed", "an internal disk cannot be ejected")
            compare(run("vol-old"), "unsupported")
            Storage.mockPlugStick()
            tryVerify(() => volume("vol-stick") !== undefined)
            Storage.mockSetBusy("vol-stick", true)
            compare(run("vol-stick"), "busy")
            verify(volume("vol-stick") !== undefined, "a busy volume stays listed")
            Storage.mockSetBusy("vol-stick", false)
            compare(run("vol-stick"), "ok")
            tryVerify(() => volume("vol-stick") === undefined)
            for (const s of ["ok", "unknown-volume", "busy", "unsupported", "invalid", "failed"])
                verify(seen.has(s), "status " + s + " exercised")
            compare(seen.size, 6, "no status outside the contract")
        }

        // RUY-544: the entry kind ("volume" | "scan" | "eject") must not land in SettingRow.kind (the row kind).
        function test_storage_rows_have_a_valid_row_kind() {
            openStoragePane()
            const row = find("storageVol_vol-internal")
            verify(row !== null)
            verify(["item", "action", "page", "info"].indexOf(row.kind) >= 0, "row kind is " + row.kind)
            compare(row.entryKind, "volume")
        }

        function test_volume_appears_toast_once_and_focus_stays() {
            openStoragePane()
            goTo("storageVol_vol-old")
            compare(find("storageVol_vol-internal").value, "ext4 · " + Storage.formatBytes(318000000000)
                    + " free of " + Storage.formatBytes(512000000000))
            verify(find("storageVol_vol-stick") === null || !find("storageVol_vol-stick").visible)
            Storage.mockPlugStick()
            tryVerify(() => find("storageVol_vol-stick") !== null, 2000, "the list gains the stick")
            tryCompare(addedSpy, "count", 1)
            tryVerify(() => toastCount("Drive inserted: Ruya Stick") === 1, 2000, "one toast")
            compare(find("storageVol_vol-stick").value, "exFAT · " + Storage.formatBytes(44500000000)
                    + " free of " + Storage.formatBytes(64000000000))
            tryVerify(() => find("storageVol_vol-old").activeFocus, 2000, "focus stays on its row")
            verify(find("paneStorage").activeFocus)
            tryVerify(() => find("storageVol_vol-stick").hasOptions, 2000, "the stick has its menu (Eject)")
            wait(150)                                    // a duplicate toast would have come by now
            compare(toastCount("Drive inserted: Ruya Stick"), 1, "once")
            compare(addedSpy.count, 1)
        }

        function test_delayed_insert_like_a_fresh_start() {
            Storage.mockReset(true)                      // the stick comes by itself after a delay
            tryCompare(addedSpy, "count", 1, 3000)
            tryVerify(() => toastCount("Drive inserted: Ruya Stick") === 1, 2000)
            compare(Storage.volumes.map(v => v.id).join(), "vol-internal,vol-old,vol-stick")
        }

        function test_eject_by_keys() {
            Storage.mockPlugStick()
            tryVerify(() => volume("vol-stick") !== undefined)
            openStoragePane()
            clearToasts()
            openDriveMenu("vol-stick")                   // Accept opens the drive's menu: Packages, Rescan, Eject
            tryVerify(() => menuRowIds().join() === "packages,rescan,eject", 2000)
            compare(menu().title, "Ruya Stick")
            compare(menu().rows.map(r => r.label).join("|"), "Packages on this drive|Measure space again|Eject")
            compare(menu().rows.map(r => r.divider === true).join(), "false,false,true", "Eject comes last, after a divider")
            chooseOption("eject")
            tryVerify(() => volume("vol-stick") === undefined, 2000, "the volume is gone")
            tryVerify(() => find("storageVol_vol-stick") === null, 2000, "its row is gone")
            tryVerify(() => toastTexts().includes("Safe to remove"), 2000, "safe to remove")
            tryVerify(() => find("storageVol_vol-old").activeFocus, 2000, "focus moves to a valid row")
            verify(find("paneStorage").activeFocus)
        }

        function test_busy_volume_shows_message_and_stays() {
            Storage.mockPlugStick()
            tryVerify(() => volume("vol-stick") !== undefined)
            Storage.mockSetBusy("vol-stick", true)
            openStoragePane()
            clearToasts()
            openDriveMenu("vol-stick")
            chooseOption("eject")
            tryVerify(() => toastTexts().includes("Ruya Stick is still in use. Close what uses it and try again."),
                      2000, "the message is shown")
            verify(!toastTexts().includes("Safe to remove"))
            verify(volume("vol-stick") !== undefined, "still listed")
            verify(find("storageVol_vol-stick") !== null)
            tryVerify(() => find("storageVol_vol-stick").activeFocus, 2000, "focus stays on the drive's row")
            Storage.mockSetBusy("vol-stick", false)      // closed meanwhile: it works now
            openDriveMenu("vol-stick")                   // the menu is back once the answer has come
            chooseOption("eject")
            tryVerify(() => volume("vol-stick") === undefined, 2000)
            tryVerify(() => toastTexts().includes("Safe to remove"), 2000)
        }

        function test_unsupported_drive_explains_and_back_leaves() {
            openStoragePane()
            goTo("storageVol_vol-old")
            compare(find("storageVol_vol-old").value, "Not supported")
            verify(!find("storageVol_vol-old").hasOptions, "no menu on a drive that is not supported")
            keyClick(Qt.Key_Return)
            tryVerify(() => toastTexts().includes("This drive's format is not supported. Format it as exFAT on a computer to use it here."),
                      2000, "the reason is shown")
            tryVerify(() => find("storageVol_vol-old").activeFocus, 2000, "focus stays on the row")
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("categoryList").activeFocus, 2000, "Back returns to the category list")
            tryCompare(tc.shell, "currentPage", "settings")
            compare(find("categoryList").currentItem.objectName, "category_storage")
        }

        // RUY-1227: the language changes while the pane is open (and its drive menu is closed): the rows' texts are made by
        // `desiredRows()` into a model, so they must be made again on the change, with focus staying where it is.
        function test_the_rows_retranslate_when_the_language_changes_while_the_pane_is_open() {
            Storage.mockPlug(["vol-stick", "vol-card"])
            tryVerify(() => volume("vol-card") !== undefined)
            openStoragePane()
            tryVerify(() => find("storageScan_vol-stick_cat:games") !== null && find("storageScan_vol-card_none") !== null, 3000)
            goTo("storageScan_vol-stick_cat:games")
            verify(find("storageVol_vol-stick").value.indexOf("free of") > 0)
            compare(find("storageVol_vol-old").value, "Not supported")
            compare(find("storageScan_vol-card_none").label, "Nothing found here")
            DeviceSettings.language = "tr"
            tryVerify(() => find("storageVol_vol-old").value === "Desteklenmiyor", 2000, "the unsupported drive's value")
            tryVerify(() => find("storageVol_vol-stick").value.indexOf("içinde") > 0 && find("storageVol_vol-stick").value.indexOf("free of") < 0,
                      2000, "the volume's value")
            compare(find("storageScan_vol-stick_cat:games").label, "Oyunlar")
            compare(find("storageScan_vol-stick_other").label, "Diğer")
            compare(find("storageScan_vol-card_none").label, "Burada bir şey bulunamadı")
            verify(find("storageScan_vol-stick_cat:games").activeFocus, "focus stays on its row")
            DeviceSettings.language = "en"
            tryVerify(() => find("storageVol_vol-old").value === "Not supported", 2000, "and back")
            compare(find("storageScan_vol-stick_cat:games").label, "Games")
            verify(find("storageScan_vol-stick_cat:games").activeFocus, "focus stays on its row")
        }

        function test_unplugged_drive_while_focused() {
            // A drive that goes away under the focus (eject from elsewhere) must not strand it.
            Storage.mockPlugStick()
            tryVerify(() => volume("vol-stick") !== undefined)
            openStoragePane()
            goTo("storageVol_vol-stick")
            Storage.eject("vol-stick")
            tryVerify(() => find("storageVol_vol-stick") === null, 2000)
            tryVerify(() => find("storageVol_vol-old").activeFocus, 2000, "focus moves to a valid row")
        }

        // RUY-1178: the drive is unplugged while its menu is open: the menu closes and the pane's rule puts the
        // focus on the row now at that place.
        function test_unplugging_a_drive_closes_its_menu() {
            Storage.mockPlugStick()
            tryVerify(() => volume("vol-stick") !== undefined)
            openStoragePane()
            openDriveMenu("vol-stick")
            verify(find("storageVol_vol-stick").anchored, "the drive's row keeps its look while its menu is open")
            Storage.mockReset()                          // the stick is gone
            tryVerify(() => volume("vol-stick") === undefined, 2000, "unplugged")
            tryVerify(() => !menu().shown, 2000, "the menu closed")
            tryVerify(() => find("storageVol_vol-stick") === null, 2000, "its row is gone")
            tryVerify(() => find("storageVol_vol-old").activeFocus, 2000, "focus lands on a valid row")
            verify(find("paneStorage").activeFocus)
        }

        // RUY-1230: the drive is unplugged while its Packages page covers Settings: the pane's `focus` row is gone, and
        // Back lands on the row now at its place (the next drive, not the last row and not the first).
        function test_unplugging_a_drive_while_its_packages_page_covers_settings() {
            Storage.mockPlug(["vol-stick", "vol-card"])
            tryVerify(() => volume("vol-stick") !== undefined && volume("vol-card") !== undefined)
            openStoragePane()
            openDriveMenu("vol-stick")
            chooseOption("packages")
            tryCompare(tc.shell, "currentPage", "installSources")
            Storage.eject("vol-stick")                   // the stick is gone, the card's row is after it
            tryVerify(() => volume("vol-stick") === undefined, 2000, "unplugged")
            tryVerify(() => find("storageVol_vol-stick") === null, 2000, "its row is gone")
            tryVerify(() => find("storageVol_vol-card")?.focus === true, 2000, "the row now at its place holds the pane's focus while the page covers it")
            compare(tc.shell.currentPage, "installSources", "the page stays, it only has no packages from that drive")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "settings")
            tryVerify(() => find("storageVol_vol-card").activeFocus, 2000, "focus lands on the row at its place, not the first row")
        }

        // Ejecting from the menu: it closes at once (the drive counts as gone), the focus is on the drive's row until
        // the drive leaves, then on the row at its place.
        function test_ejecting_from_the_menu_closes_it_and_the_focus_settles() {
            Storage.mockPlugStick()
            tryVerify(() => volume("vol-stick") !== undefined)
            openStoragePane()
            openDriveMenu("vol-stick")
            Storage.mockHoldEject(true)
            chooseOption("eject")
            tryVerify(() => Storage.mockEjectCalls() === 1, 2000)
            tryVerify(() => find("storageVol_vol-stick").activeFocus, 2000, "back on the drive's row while it unmounts")
            Storage.mockHoldEject(false)
            tryVerify(() => find("storageVol_vol-stick") === null, 2000, "its row is gone")
            tryVerify(() => find("storageVol_vol-old").activeFocus, 2000, "focus moves to a valid row")
            verify(find("paneStorage").activeFocus)
        }

        // The service lists the drive unmounted while it powers it off (RUY-2349): its rows stay as they are until the eject is
        // over, and say their state then. Rows built meanwhile say none.
        function test_a_drive_being_powered_off_keeps_its_rows_data() {
            return [{ tag: "it goes", fails: false }, { tag: "it stays", fails: true }]
        }
        function test_a_drive_being_powered_off_keeps_its_rows(data) {
            Storage.mockPlugStick()
            tryVerify(() => volume("vol-stick") !== undefined)
            openStoragePane()
            tryVerify(() => find("storageScan_vol-stick_cat:games") !== null, 3000)
            const before = find("storageVol_vol-stick").value
            openDriveMenu("vol-stick")
            Storage.mockFailPowerOff(data.fails)
            Storage.mockHoldPowerOff(true)
            chooseOption("eject")
            tryVerify(() => volume("vol-stick").mounted === false, 2000, "listed unmounted")
            const row = find("storageVol_vol-stick")
            compare(row.value, before)
            compare(row.kind, "info")
            verify(find("storageScan_vol-stick_cat:games") !== null, "what was found stays too")
            tryVerify(() => row.activeFocus, 2000)
            Storage.mockHoldPowerOff(false)
            if (data.fails) {
                tryCompare(row, "value", "Ejected")
                compare(row.kind, "item")
                compare(find("storageScan_vol-stick_cat:games"), null)
                verify(row.activeFocus)
            } else {
                tryVerify(() => find("storageVol_vol-stick") === null, 2000)
            }
        }

        function test_rows_built_while_a_drive_is_powered_off_say_no_state() {
            Storage.mockPlugStick()
            tryVerify(() => volume("vol-stick") !== undefined)
            Storage.mockHoldPowerOff(true)
            GameDriveAway.eject("vol-stick")
            tryVerify(() => volume("vol-stick").mounted === false, 2000)
            openStoragePane()
            tryVerify(() => find("storageVol_vol-stick") !== null, 2000)
            compare(find("storageVol_vol-stick").value, "")
            compare(find("storageVol_vol-stick").kind, "info")
            Storage.mockHoldPowerOff(false)
            tryVerify(() => find("storageVol_vol-stick") === null, 2000)
        }

        // The service answers after its signal, but the read that the signal starts may still be on its way: the answer waits for
        // a read of its own, also one that fails.
        function test_the_eject_answers_when_the_list_is_current_data() {
            return [{ tag: "a slow list", fails: false }, { tag: "a failed read", fails: true }]
        }
        function test_the_eject_answers_when_the_list_is_current(data) {
            Storage.mockPlugStick()
            tryVerify(() => volume("vol-stick") !== undefined)
            const seen = []
            const note = (op, id, status) => seen.push(status + (volume(id) === undefined ? ", gone" : ", listed"))
            Storage.finished.connect(note)
            Storage.mockSetReplyDelay(200)
            Storage.mockFailListReads(data.fails)
            Storage.eject("vol-stick")
            tryVerify(() => seen.length > 0 && Storage.mockPendingReplies() === 0 && volume("vol-stick") === undefined, 3000)
            wait(50)
            Storage.finished.disconnect(note)
            compare(seen.length, 1, "answered once")
            if (!data.fails)
                compare(seen[0], "ok, gone")
        }

        // Pulled while the power-off runs: it fails, as the service's does, and the drive is mounted when it is back.
        function test_a_drive_pulled_during_its_power_off_answers_failed() {
            Storage.mockPlugStick()
            tryVerify(() => volume("vol-stick") !== undefined)
            answers.clear()
            Storage.mockHoldPowerOff(true)
            Storage.eject("vol-stick")
            tryVerify(() => volume("vol-stick").mounted === false, 2000)
            Storage.mockUnplug("vol-stick")
            tryVerify(() => volume("vol-stick") === undefined, 2000)
            Storage.mockHoldPowerOff(false)
            tryCompare(answers, "count", 1)
            compare(answers.signalArguments[0][2], "failed")
            Storage.mockPlugStick()
            tryVerify(() => volume("vol-stick")?.mounted === true, 2000)
        }

        // The next drive has the same id, mount point and sizes: what was found on the first is not on it.
        function test_a_scan_goes_with_its_drive() {
            Storage.mockPlugStick()
            tryVerify(() => volume("vol-stick") !== undefined)
            Storage.scan("vol-stick")
            tryVerify(() => Storage.scans["vol-stick"]?.state === "done", 3000)
            Storage.mockSwapVolume("vol-stick", "KINGSTON")
            tryVerify(() => volume("vol-stick").label === "KINGSTON")
            compare(Storage.scans["vol-stick"], undefined)
        }
        // Only a mounted removable drive has a menu: the console's own disk and an unsupported drive keep their rows' behaviour.
        function test_only_a_mounted_removable_drive_has_a_menu() {
            Storage.mockPlugStick()
            tryVerify(() => volume("vol-stick") !== undefined)
            openStoragePane()
            verify(find("storageVol_vol-stick").hasOptions)
            verify(!find("storageVol_vol-internal").hasOptions, "the console's own disk")
            verify(!find("storageVol_vol-old").hasOptions, "an unsupported drive")
            goTo("storageVol_vol-old")
            compare(shownHints(), "accept Why|back Back", "A on an unsupported drive says why: the hint names it (RUY-1225)")
            compare(find("storageVol_vol-old").kind, "item", "an unsupported drive is a row A acts on")
            goTo("storageVol_vol-internal")
            compare(find("storageVol_vol-internal").kind, "info", "the console's own disk is a fact (RUY-1233)")
            compare(shownHints(), "back Back", "A does nothing on the console's own disk, so no A hint (RUY-1233)")
            keyClick(Qt.Key_Return)
            wait(100)
            verify(!menu().shown, "Accept on the console's own disk opens nothing")
            keyClick(Qt.Key_Menu)
            wait(100)
            verify(!menu().shown, "nor does Start")
            verify(find("storageVol_vol-internal").activeFocus)
            verify(!toastTexts().includes("This drive's format is not supported. Format it as exFAT on a computer to use it here."), "and says nothing")
            compare(find("paneStorage").surfaceOptions.rows("vol-internal").length, 0)
            compare(find("paneStorage").surfaceOptions.rows("vol-old").length, 0)
            compare(find("paneStorage").surfaceOptions.exists("vol-internal"), false)
            // the menu of the stick, and the hint that says so
            goTo("storageVol_vol-stick")
            compare(shownHints(), "accept Options|back Back")
            keyClick(Qt.Key_Menu)                        // Start opens it too
            tryVerify(() => menu().shown, 2000)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !menu().shown, 2000, "Back closes it")
            tryVerify(() => find("storageVol_vol-stick").activeFocus, 2000, "focus is back on the drive")
        }

        function test_an_older_reply_arriving_late_is_dropped() {
            // Two volumes. Ask again (the reply, a snapshot of that, is held back), then the stick is
            // plugged in: the late reply must not take it off the list again.
            Storage.mockRefreshDelayed(150)
            compare(Storage.mockPendingReplies(), 1)
            Storage.mockPlugStick()
            tryVerify(() => Storage.volumes.length === 3)
            tryVerify(() => Storage.mockPendingReplies() === 0)
            compare(Storage.volumes.length, 3, "the late two-volume reply was dropped")
        }

        // The share of the bar that is filled, 0..1 (the fill eases its width, so callers wait).
        function barFill() {
            return find("usageFill").width / find("usageTrack").width
        }

        function test_internal_storage_numbers_from_the_mock() {
            tryCompare(Storage.internal, "valid", true)
            compare(Storage.internal.totalBytes, 464000000000)
            compare(Storage.internal.freeBytes, 450000000000)
            compare(Storage.internal.appsBytes, 6500000000)
            compare(Storage.internal.dataBytes, -1, "the profile homes cannot be read by the service: unknown")
            compare(Storage.internal.systemBytes, 7500000000, "without the data: everything used that is not apps")
        }

        // The service's answer today: profile data unknown. No "Profile data" row, the rest is "Other".
        function test_pane_shows_this_console_first() {
            tryCompare(Storage.internal, "valid", true)
            openStoragePane()
            compare(find("storageHeadingInternal").text, "This console")
            compare(find("storageInternal").label, "Free space")
            compare(find("storageInternal").value, "450 GB free of 464 GB")
            compare(find("storageApps").label, "Apps and games")
            compare(find("storageApps").value, "6.5 GB")
            verify(!find("storageData").visible, "no Profile data row while it is unknown")
            compare(find("storageSystem").label, "Other")
            compare(find("storageSystem").value, "7.5 GB")
            tryVerify(() => Math.abs(barFill() - 14 / 464) < 0.003, 2000, "the bar shows 14 of 464 GB used")
            compare(find("storageInternal").fillColor, Theme.text, "plenty free: the plain colour")
            verify(find("storageInternal").y < find("storageApps").y && find("storageApps").y < find("storageSystem").y,
                   "in this order")
            verify(find("storageSystem").y < find("storageVol_vol-internal").y, "above the drives")
            compare(find("storageHeadingDrives").text, "Drives")
            verify(findChild(find("storageHeadingDrives"), "groupLabelText"), "Drives is a GroupLabel")
        }

        // With the profile data known (a later root source): its own row, and the rest is "System".
        function test_known_profile_data_has_its_row_and_system_is_the_remainder() {
            tryCompare(Storage.internal, "valid", true)
            Storage.mockSetInternal(464000000000, 450000000000, 6500000000, 3200000000)
            tryCompare(Storage.internal, "dataBytes", 3200000000)
            openStoragePane()
            tryVerify(() => find("storageData").visible, 2000, "the row appears")
            compare(find("storageData").label, "Profile data")
            compare(find("storageData").value, "3.2 GB")
            compare(find("storageSystem").label, "System")
            compare(find("storageSystem").value, "4.3 GB")
            verify(find("storageApps").y < find("storageData").y && find("storageData").y < find("storageSystem").y,
                   "in this order")
            goTo("storageApps")
            keyClick(Qt.Key_Down)
            tryVerify(() => find("storageData").activeFocus, 2000, "Down reaches Profile data")
            keyClick(Qt.Key_Down)
            tryVerify(() => find("storageSystem").activeFocus, 2000, "and then System")
            Storage.mockSetInternal(464000000000, 450000000000, 6500000000, -1)   // unknown again
            tryVerify(() => !find("storageData").visible, 2000, "the row goes")
            compare(find("storageSystem").label, "Other")
            compare(find("storageSystem").value, "7.5 GB")
        }

        // Opening the pane asks for the numbers again (free space has no signal); Settings opening
        // alone does not.
        function test_the_numbers_are_read_again_when_the_pane_is_shown() {
            tryCompare(Storage.internal, "valid", true)
            openStoragePane()
            const shown = Storage.mockUsageCalls()
            keyClick(Qt.Key_Left)                        // back to the category list
            tryVerify(() => find("categoryList").activeFocus, 2000)
            keyClick(Qt.Key_Down)                        // another category: the pane is hidden
            tryVerify(() => !find("paneStorage").visible, 2000)
            compare(Storage.mockUsageCalls(), shown, "hiding it asks for nothing")
            keyClick(Qt.Key_Up)
            tryVerify(() => find("paneStorage").visible, 2000)
            tryVerify(() => Storage.mockUsageCalls() === shown + 1, 2000, "showing it asks once")
        }

        // New numbers change the rows' text and bar in place: the same row objects, focus kept.
        function test_updating_internal_changes_the_rows_in_place_and_focus_stays() {
            tryCompare(Storage.internal, "valid", true)
            Storage.mockSetInternal(464000000000, 450000000000, 6500000000, 3200000000)
            tryCompare(Storage.internal, "dataBytes", 3200000000)
            openStoragePane()
            tryVerify(() => find("storageData").visible, 2000)
            goTo("storageApps")
            const apps = find("storageApps")
            const free = find("storageInternal")
            const data = find("storageData")
            const tracked = [apps, free, data].map(r => LiveRows.track(r))
            Storage.mockSetInternal(464000000000, 300000000000, 100000000000, 50000000000)
            tryCompare(apps, "value", "100 GB")
            compare(free.value, "300 GB free of 464 GB")
            compare(data.value, "50 GB")
            compare(find("storageSystem").value, "14 GB")
            tryVerify(() => Math.abs(barFill() - 164 / 464) < 0.003, 2000, "the bar follows")
            for (const row of tracked)
                LiveRows.verifySame(tc, row, "new numbers")
            verify(apps.activeFocus, "focus stays on the row")
            verify(find("paneStorage").activeFocus)
            keyClick(Qt.Key_Down)                        // and the keys still move on from it
            tryVerify(() => find("storageData").activeFocus, 2000, "Down moves on")
        }

        function test_low_space_turns_the_bar_to_the_warning_colour() {
            tryCompare(Storage.internal, "valid", true)
            openStoragePane()
            compare(find("storageInternal").fillColor, Theme.text)
            Storage.mockLowSpace(true)
            tryCompare(find("storageInternal"), "fillColor", Theme.warningText)
            compare(find("storageInternal").value, "28 GB free of 464 GB")
            tryVerify(() => Math.abs(barFill() - 436 / 464) < 0.003, 2000, "nearly full")
            verify(find("storageInternal").activeFocus, "focus stays")
            // Exactly 10 % free is not low yet; just under is.
            Storage.mockSetInternal(464000000000, 46500000000, 1000000000, 1000000000)
            tryCompare(find("storageInternal"), "fillColor", Theme.text)
            Storage.mockSetInternal(464000000000, 46300000000, 1000000000, 1000000000)
            tryCompare(find("storageInternal"), "fillColor", Theme.warningText)
            Storage.mockLowSpace(false)
            tryCompare(find("storageInternal"), "fillColor", Theme.text)
        }

        function test_unknown_parts_show_a_dash() {
            tryCompare(Storage.internal, "valid", true)
            Storage.mockSetInternal(464000000000, 450000000000, -1, -1)  // not measured yet
            tryCompare(Storage.internal, "appsBytes", -1)
            openStoragePane()
            compare(find("storageInternal").value, "450 GB free of 464 GB")
            compare(find("storageApps").value, "—")
            compare(find("storageSystem").value, "—")
            verify(!find("storageData").visible)
            Storage.mockSetInternal(464000000000, 450000000000, 6500000000, -1)
            tryCompare(find("storageApps"), "value", "6.5 GB")
            compare(find("storageSystem").value, "7.5 GB", "without the data: used and not apps")
            // The data known but not the apps: the rest cannot be told.
            Storage.mockSetInternal(464000000000, 450000000000, -1, 3200000000)
            tryVerify(() => find("storageData").visible, 2000)
            compare(find("storageData").value, "3.2 GB")
            tryCompare(find("storageApps"), "value", "—")
            compare(find("storageSystem").value, "—", "the rest is not known while the apps are missing")
        }

        // The answer to an older question must not put old numbers back (T-191).
        function test_a_late_usage_reply_is_dropped() {
            tryCompare(Storage.internal, "valid", true)
            compare(Storage.internal.freeBytes, 450000000000)
            Storage.mockRefreshInternalDelayed(300)       // a snapshot with 450 GB free is on its way
            compare(Storage.mockPendingReplies(), 1)
            Storage.mockLowSpace(true)                    // the service says SystemUsageChanged: 28 GB
            tryCompare(Storage.internal, "freeBytes", 28000000000)
            tryVerify(() => Storage.mockPendingReplies() === 0, 2000)
            compare(Storage.internal.freeBytes, 28000000000, "the late snapshot was dropped")
            Storage.mockLowSpace(false)
        }

        // ---- what RuyaOS finds on a removable drive (T-331) ----

        // The scan state of a volume, "" while it has no entry (an entry goes when its volume changes).
        function scanState(id) { return Storage.scans[id] ? Storage.scans[id].state : "" }

        function scanRowNames(volId) {
            const out = []
            const prefix = "storageScan_" + volId + "_"
            for (const r of find("paneStorage").focusableRows()) {
                if (r.objectName.indexOf(prefix) === 0)
                    out.push(r.objectName.substring(prefix.length))
            }
            return out
        }

        function test_removable_breakdown() {
            Storage.mockPlugStick()
            tryVerify(() => volume("vol-stick") !== undefined)
            openStoragePane()
            tryVerify(() => find("storageScan_vol-stick_cat:games") !== null, 3000, "the scan ends in rows")
            compare(find("storageScan_vol-stick_cat:games").label, "Games")
            compare(find("storageScan_vol-stick_cat:games").value, "12 GB")
            compare(find("storageScan_vol-stick_cat:backups").label, "Backups")
            compare(find("storageScan_vol-stick_cat:backups").value, "2 GB")
            compare(find("storageScan_vol-stick_cat:captures").label, "Captures")
            compare(find("storageScan_vol-stick_cat:captures").value, "1.5 GB")
            compare(find("storageScan_vol-stick_cat:pictures").label, "Pictures")
            compare(find("storageScan_vol-stick_cat:pictures").value, "300 MB")
            compare(find("storageScan_vol-stick_other").label, "Other")
            compare(find("storageScan_vol-stick_other").value, "3.7 GB")
            compare(find("storageScan_vol-stick_wait"), null, "no Scanning row once it is done")
            compare(scanRowNames("vol-stick").join(), "cat:games,cat:backups,cat:captures,cat:pictures,other")
            // Under the drive's own row, in the order of the service.
            verify(find("storageVol_vol-stick").y < find("storageScan_vol-stick_cat:games").y)
            // A step in from the drive's row, and still inside the pane.
            const vol = find("storageVol_vol-stick")
            const games = find("storageScan_vol-stick_cat:games")
            verify(games.x > vol.x, "indented")
            compare(games.x + games.width, vol.x + vol.width, "ends where the drive's row ends")
            verify(find("storageScan_vol-stick_cat:games").y < find("storageScan_vol-stick_cat:backups").y)
            // No loose per-drive rows (Packages, Rescan, Eject) any more: they are in the drive's menu.
            for (const prefix of ["storageEject_", "storageRescan_", "storagePackages_"])
                compare(find(prefix + "vol-stick"), null, "no loose " + prefix + " row")
            // The internal disk is not scanned (the "This console" rows tell its story).
            compare(find("storageScan_vol-internal_wait"), null)
            compare(Storage.mockScanCalls().join(), "vol-stick")
            // The parts add up to what the service counted.
            const s = Storage.scans["vol-stick"]
            compare(s.state, "done")
            compare(s.partial, false)
            compare(s.usedBytes, 19500000000)
        }

        function test_nothing_recognised_has_one_line() {
            Storage.mockPlug(["vol-card"])
            tryVerify(() => volume("vol-card") !== undefined)
            openStoragePane()
            tryVerify(() => find("storageScan_vol-card_none") !== null, 3000)
            compare(find("storageScan_vol-card_none").label, "Nothing found here")
            compare(find("storageScan_vol-card_none").value, "")
            compare(scanRowNames("vol-card").join(), "none", "one line, no Other row")
        }

        function test_partial_result_reads_at_least() {
            Storage.mockSetScanPartial(true)
            Storage.mockPlug(["vol-stick", "vol-card"])
            tryVerify(() => volume("vol-card") !== undefined)
            openStoragePane()
            tryVerify(() => find("storageScan_vol-stick_cat:games") !== null, 3000)
            compare(find("storageScan_vol-stick_cat:games").value, "at least 12 GB")
            compare(find("storageScan_vol-stick_other").value, "at least 3.7 GB")
            tryVerify(() => find("storageScan_vol-card_none") !== null, 3000)
            compare(find("storageScan_vol-card_none").label, "Nothing found so far", "a partial walk may not have got to it")
            compare(find("storageScan_vol-card_none").value, "")
            compare(Storage.scans["vol-stick"].partial, true)
        }

        // The Scanning row while the walk runs, then rows in its place; the focus stays where it was.
        function test_scanning_row_then_results_and_focus_stays() {
            Storage.mockHoldScan(true)
            Storage.mockPlugStick()
            tryVerify(() => volume("vol-stick") !== undefined)
            openStoragePane()
            tryVerify(() => find("storageScan_vol-stick_wait") !== null, 3000, "a Scanning row")
            compare(find("storageScan_vol-stick_wait").label, "Scanning…")
            compare(Storage.scans["vol-stick"].state, "running")
            goTo("storageVol_vol-stick")
            Storage.mockHoldScan(false)
            tryVerify(() => find("storageScan_vol-stick_cat:games") !== null, 3000)
            compare(find("storageScan_vol-stick_wait"), null)
            verify(find("storageVol_vol-stick").activeFocus, "focus stays on the drive's row")
            keyClick(Qt.Key_Down)
            tryVerify(() => find("storageScan_vol-stick_cat:games").activeFocus, 2000, "Down reaches the first result")
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("categoryList").activeFocus, 2000, "Back leaves")
        }

        // A second drive's numbers arriving change the rows around the focused one, not the row itself.
        function test_focus_stays_on_its_row_while_another_drive_reports() {
            Storage.mockHoldScan(true)
            Storage.mockPlug(["vol-stick", "vol-card"])
            tryVerify(() => volume("vol-card") !== undefined)
            openStoragePane()
            tryVerify(() => find("storageScan_vol-stick_wait") !== null, 3000)
            Storage.mockHoldScan(false)                  // the stick finishes, then the card is asked
            tryVerify(() => find("storageScan_vol-stick_cat:games") !== null, 3000)
            goTo("storageScan_vol-stick_cat:games")
            const games = find("storageScan_vol-stick_cat:games")
            const tracked = LiveRows.track(games)
            tryVerify(() => find("storageScan_vol-card_none") !== null, 3000, "the card's result appears below")
            LiveRows.verifySame(tc, tracked, "another drive reports")
            verify(games.activeFocus, "focus stays")
            keyClick(Qt.Key_Down)
            tryVerify(() => find("storageScan_vol-stick_cat:backups").activeFocus, 2000, "and the keys move on")
        }

        function test_one_scan_at_a_time_the_second_follows() {
            Storage.mockHoldScan(true)
            Storage.mockPlug(["vol-stick", "vol-card"])
            tryVerify(() => volume("vol-card") !== undefined)
            openStoragePane()
            tryVerify(() => Storage.mockScanCalls().length === 1, 3000)
            wait(100)
            compare(Storage.mockScanCalls().join(), "vol-stick", "the card waits for the stick")
            Storage.mockHoldScan(false)
            tryVerify(() => Storage.mockScanCalls().join() === "vol-stick,vol-card", 3000)
            tryVerify(() => find("storageScan_vol-card_none") !== null, 3000)
        }

        function test_scan_cancelled_when_pane_hides() {
            Storage.mockHoldScan(true)
            Storage.mockPlugStick()
            tryVerify(() => volume("vol-stick") !== undefined)
            openStoragePane()
            tryVerify(() => Storage.mockScanCalls().length === 1, 3000)
            tryVerify(() => scanState("vol-stick") === "running", 3000)
            keyClick(Qt.Key_Left)                        // back to the category list
            tryVerify(() => find("categoryList").activeFocus, 2000)
            keyClick(Qt.Key_Down)                        // another category: the pane is hidden
            tryVerify(() => !find("paneStorage").visible, 2000)
            tryVerify(() => Storage.mockCancelCalls().join() === "vol-stick", 2000, "the walk was stopped")
            tryVerify(() => scanState("vol-stick") === "cancelled", 2000)
            // Shown again: a new scan, and its result.
            Storage.mockHoldScan(false)
            keyClick(Qt.Key_Up)
            tryVerify(() => find("paneStorage").visible, 2000)
            tryVerify(() => Storage.mockScanCalls().length === 2, 3000, "asked again")
            tryVerify(() => scanState("vol-stick") === "done", 3000)
        }

        function test_eject_cancels_the_scan_first() {
            Storage.mockHoldScan(true)
            Storage.mockPlugStick()
            tryVerify(() => volume("vol-stick") !== undefined)
            openStoragePane()
            tryVerify(() => find("storageScan_vol-stick_wait") !== null, 3000)
            openDriveMenu("vol-stick")
            chooseOption("eject")
            tryVerify(() => volume("vol-stick") === undefined, 2000, "the drive is gone")
            compare(Storage.mockCancelCalls().join(), "vol-stick", "its scan was cancelled")
            compare(Storage.mockScanCalls().length, 1, "and not started again")
            tryVerify(() => toastTexts().includes("Safe to remove"), 2000)
            tryVerify(() => find("storageScan_vol-stick_wait") === null, 2000, "its rows are gone")
            tryVerify(() => find("storageVol_vol-old").activeFocus, 2000, "focus lands on a valid row")
            compare(Object.keys(Storage.scans).length, 0, "nothing is kept for a drive that left")
        }

        // The answer to an older question must not put an old state back (RequestSequence).
        function test_late_scan_reply_is_dropped() {
            Storage.mockHoldScan(true)
            Storage.mockPlugStick()
            tryVerify(() => volume("vol-stick") !== undefined)
            openStoragePane()
            tryVerify(() => Storage.scans["vol-stick"] !== undefined, 3000)
            compare(Storage.scans["vol-stick"].state, "running")
            Storage.mockRefreshScanDelayed("vol-stick", 300)   // a snapshot "running" is on its way
            compare(Storage.mockPendingReplies(), 1)
            Storage.mockHoldScan(false)                        // the scan ends: "done"
            tryVerify(() => scanState("vol-stick") === "done", 3000)
            tryVerify(() => Storage.mockPendingReplies() === 0, 2000)
            compare(Storage.scans["vol-stick"].state, "done", "the late snapshot was dropped")
            tryVerify(() => find("storageScan_vol-stick_cat:games") !== null, 2000)
            compare(find("storageScan_vol-stick_wait"), null)
        }

        // The cache is the facade's too: a volume whose free space changed is asked again.
        function test_a_changed_volume_is_scanned_again() {
            Storage.mockPlugStick()
            tryVerify(() => volume("vol-stick") !== undefined)
            openStoragePane()
            tryVerify(() => scanState("vol-stick") === "done", 3000)
            Storage.mockRepublish()                      // unchanged: no new walk
            wait(150)
            compare(Storage.mockScanCalls().length, 1)
            Storage.mockSetLabel("vol-stick", "Renamed")  // a label alone does not change what was scanned
            wait(150)
            compare(Storage.mockScanCalls().length, 1)
            Storage.mockSetFree("vol-stick", 40000000000)
            tryVerify(() => Storage.mockScanCalls().length === 2, 3000, "new free space: scanned again")
            tryVerify(() => scanState("vol-stick") === "done", 3000)
        }

        // Rescan, in the drive's menu, walks a finished drive again (a write that changed no property of the volume).
        function test_rescan_row_rescans() {
            Storage.mockPlugStick()
            tryVerify(() => volume("vol-stick") !== undefined)
            openStoragePane()
            tryVerify(() => scanState("vol-stick") === "done", 3000)
            compare(Storage.mockScanCalls().length, 1)
            const vol = find("storageVol_vol-stick")
            openDriveMenu("vol-stick")
            tryVerify(() => menuRowIds().includes("rescan"), 2000)
            compare(menu().rows.find(r => r.id === "rescan").label, "Measure space again")
            compare(menu().note, "", "a finished drive can be rescanned: nothing to say")
            const tracked = LiveRows.track(vol)
            Storage.mockHoldScan(true)
            chooseOption("rescan")
            tryVerify(() => Storage.mockScanCalls().length === 2, 3000, "asked again")
            tryVerify(() => scanState("vol-stick") === "running", 3000)
            tryVerify(() => find("storageScan_vol-stick_wait") !== null, 3000, "Scanning... again")
            LiveRows.verifySame(tc, tracked, "a rescan starts")
            verify(vol.activeFocus, "focus is back on the drive's row")
            // while it scans: Rescan stays in the menu, says why it does nothing, and asks nothing more
            openDriveMenu("vol-stick")
            compare(menu().note, "Measuring is not available while this drive is being read.")
            chooseOption("rescan")
            wait(100)
            compare(Storage.mockScanCalls().length, 2)
            Storage.mockHoldScan(false)
            tryVerify(() => scanState("vol-stick") === "done", 3000)
            tryVerify(() => find("storageScan_vol-stick_cat:games") !== null, 3000)
            verify(vol.activeFocus, "focus stays on the row when the results are back")
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("categoryList").activeFocus, 2000, "Back leaves")
        }

        // RUY-651: Rescan is one forced call (no CancelScan), the menu is the drive's own (its title names it), a plain
        // cancel keeps a fresh result, and the menu's note says so only while that drive scans (RUY-1178).
        function test_rescan_is_one_call_and_names_its_drive() {
            Storage.mockPlug(["vol-stick", "vol-card"])
            tryVerify(() => volume("vol-card") !== undefined)
            openStoragePane()
            tryVerify(() => scanState("vol-stick") === "done" && scanState("vol-card") === "done", 3000)
            const before = Storage.mockScanCalls().length
            openDriveMenu("vol-card")
            compare(menu().title, "Camera Card")
            compare(menu().note, "", "a finished drive can be rescanned")
            Storage.mockHoldScan(true)
            chooseOption("rescan")
            tryVerify(() => scanState("vol-card") === "running", 3000)
            compare(Storage.mockRescanCalls().join(), "vol-card", "one forced call")
            compare(Storage.mockScanCalls().length, before + 1)
            compare(Storage.mockCancelCalls().length, 0, "no CancelScan before it")
            compare(scanState("vol-stick"), "done", "the other drive's result is untouched")
            verify(find("storageVol_vol-card").activeFocus, "focus is back on the drive's row")
            openDriveMenu("vol-card")
            verify(menu().note.length > 0, "the menu says Rescan is unavailable while that drive scans")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !menu().shown, 2000)
            openDriveMenu("vol-stick")
            compare(menu().title, "Ruya Stick")
            compare(menu().note, "", "the other drive's menu still offers it")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !menu().shown, 2000)
            Storage.mockHoldScan(false)
            tryVerify(() => scanState("vol-card") === "done", 3000)
            openDriveMenu("vol-card")
            compare(menu().note, "", "back once the scan is done")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !menu().shown, 2000)
        }

        function test_rescan_of_one_drive_leaves_another_pending_scan_alone() {
            Storage.mockPlug(["vol-stick", "vol-card"])
            tryVerify(() => volume("vol-card") !== undefined)
            openStoragePane()
            tryVerify(() => scanState("vol-stick") === "done" && scanState("vol-card") === "done", 3000)
            const pane = find("paneStorage")
            pane.scanPending = "vol-other"                // another drive's first reply is awaited
            pane.rescan("vol-card")
            compare(pane.scanPending, "vol-other", "not overwritten")
            compare(Storage.mockRescanCalls().join(), "vol-card", "the call still went out")
            pane.scanPending = ""
        }

        // A plain cancel (the pane closing) keeps a fresh result: coming back does not walk again.
        function test_a_plain_cancel_keeps_a_fresh_result() {
            Storage.mockPlugStick()
            tryVerify(() => volume("vol-stick") !== undefined)
            openStoragePane()
            tryVerify(() => scanState("vol-stick") === "done", 3000)
            const calls = Storage.mockScanCalls().length
            Storage.cancelScan("vol-stick")
            wait(100)                           // the mock publishes the state after a cancel
            compare(scanState("vol-stick"), "done")
            compare(Storage.mockScanCalls().length, calls, "no new walk: the pane saw no lost result")
            compare(Storage.scans["vol-stick"].categories.length > 0, true, "the numbers are still there")
        }

        // Another client scans: the pane asks again after 1.5, 3, 6, then 10 s, not every 1.5 s.
        function test_busy_retry_backs_off() {
            Storage.mockPlug(["vol-stick", "vol-card"])
            tryVerify(() => volume("vol-card") !== undefined)
            openStoragePane()
            tryVerify(() => scanState("vol-stick") === "done" && scanState("vol-card") === "done", 3000)
            const pane = find("paneStorage")
            compare(pane.busyDelays.join(), "1500,3000,6000,10000", "the real steps")
            pane.busyDelays = [150, 300, 600, 1200]          // the same shape, quick
            Storage.mockScanElsewhere("vol-card")        // another client scans; the Rescan is refused
            openDriveMenu("vol-stick")
            chooseOption("rescan")
            tryCompare(pane, "busyRetryInterval", 150)
            tryCompare(pane, "busyRetryInterval", 300, 3000)
            tryCompare(pane, "busyRetryInterval", 600, 3000)
            tryCompare(pane, "busyRetryInterval", 1200, 3000)
            const calls = Storage.mockScanCalls().length
            tryVerify(() => Storage.mockScanCalls().length >= calls + 2, 6000, "still asked")
            compare(pane.busyRetryInterval, 1200, "capped")
            Storage.mockScanElsewhere("")                // the other client is done
            tryVerify(() => scanState("vol-stick") === "done", 3000)
            compare(pane.busyStep, 0, "a scan that goes through starts the steps over")
        }

        function test_zz_screenshots_scan() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            Storage.mockPlug(["vol-stick", "vol-card"])
            tryVerify(() => volume("vol-card") !== undefined)
            openStoragePane()
            tryVerify(() => find("storageScan_vol-card_none") !== null, 3000)
            goTo("storageScan_vol-stick_cat:games")
            wait(800)
            grabImage(tc.shell).save(shotsDir + "/27-settings-storage-scan.png")
        }

        function test_zz_screenshots_scan_partial() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            Storage.mockSetScanPartial(true)
            Storage.mockPlugStick()
            tryVerify(() => volume("vol-stick") !== undefined)
            openStoragePane()
            tryVerify(() => find("storageScan_vol-stick_other") !== null, 3000)
            goTo("storageScan_vol-stick_cat:backups")
            wait(800)
            grabImage(tc.shell).save(shotsDir + "/27-settings-storage-scan-partial.png")
        }

        function shownHints() { return ControlState.resolveHints(host.Window.activeFocusItem, find("paneStorage").hints).map(h => (h.action ?? h.actions.join("_")) + " " + h.text).join("|") }

        // A row that does nothing on Accept says so: the hint bar offers Back only, and Accept is silent.
        function test_scan_rows_offer_back_only_and_accept_does_nothing() {
            Storage.mockPlugStick()
            tryVerify(() => volume("vol-stick") !== undefined)
            openStoragePane()
            tryVerify(() => find("storageScan_vol-stick_cat:games") !== null, 3000)
            compare(shownHints(), "back Back", "the first row (This console) is a fact")
            compare(find("storageApps").kind, "info")
            compare(find("storageSystem").kind, "info")
            compare(find("storageVol_vol-stick").kind, "item")
            goTo("storageVol_vol-stick")
            compare(shownHints(), "accept Options|back Back", "a drive's own row opens its menu")
            keyClick(Qt.Key_Down)
            tryVerify(() => find("storageScan_vol-stick_cat:games").activeFocus, 2000)
            compare(shownHints(), "back Back", "a result row does nothing on Accept")
            const row = find("storageScan_vol-stick_cat:games")
            compare(row.kind, "info")
            let hit = 0
            row.activated.connect(() => { hit++ })
            keyClick(Qt.Key_Return)
            wait(100)
            compare(hit, 0, "Accept on a result row emits nothing")
            verify(row.activeFocus, "and focus stays")
            goTo("storageApps")
            compare(shownHints(), "back Back")
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("categoryList").activeFocus, 2000, "Back leaves")
        }

        // The focused row is inside what the pane shows (rows rebuilt under it must not leave it off screen).
        function focusedRowIsShown() {
            const pane = find("paneStorage")
            const row = pane.focusableRows().find(r => r.activeFocus)
            if (!row)
                return false
            return row.y >= pane.scrollY - 0.5 && row.y + row.height <= pane.scrollY + pane.viewport.height + 0.5
        }

        function test_focus_stays_in_view_when_the_rows_under_it_are_rebuilt() {
            Storage.mockPlug(["vol-card"])
            tryVerify(() => volume("vol-card") !== undefined)
            openStoragePane()
            tryVerify(() => find("storageScan_vol-card_none") !== null, 3000)
            goTo("storageScan_vol-card_none")
            tryVerify(() => focusedRowIsShown(), 2000, "the focused result row is in view")
            Storage.mockSetScanFailed(true)
            Storage.mockSetFree("vol-card", 39000000000)   // the volume changed: scanned again, now unreadable
            tryVerify(() => find("storageScan_vol-card_failed") !== null, 3000)
            tryVerify(() => find("paneStorage").activeFocus, 2000)
            tryVerify(() => focusedRowIsShown(), 2000, "the focused row is still in view")
            keyClick(Qt.Key_Down)
            tryVerify(() => focusedRowIsShown(), 2000, "and Down keeps it in view")
        }

        function test_unreadable_drive_says_so_and_how_to_retry() {
            Storage.mockSetScanFailed(true)
            Storage.mockPlug(["vol-card"])
            tryVerify(() => volume("vol-card") !== undefined)
            openStoragePane()
            tryVerify(() => find("storageScan_vol-card_failed") !== null, 3000)
            compare(find("storageScan_vol-card_failed").label, "Could not read this drive")
            compare(find("storageScan_vol-card_failed").value, "Plug it in again")
            compare(scanRowNames("vol-card").join(), "failed")
            compare(Storage.mockScanCalls().length, 1, "not asked again in a loop")
            wait(200)
            compare(Storage.mockScanCalls().length, 1)
            compare(Storage.scans["vol-card"].state, "failed")
        }

        function test_zz_screenshots_scan_states() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            // Scanning, then nothing recognised, then an unreadable drive; English and Turkish.
            for (const lang of ["en", "tr"]) {
                DeviceSettings.language = lang
                Storage.mockReset()
                tryVerify(() => Storage.volumes.length === 2)
                Storage.mockSetScanFailed(false)
                Storage.mockHoldScan(true)
                Storage.mockPlug(["vol-card"])
                tryVerify(() => volume("vol-card") !== undefined)
                if (lang === "en")
                    openStoragePane()
                tryVerify(() => find("storageScan_vol-card_wait") !== null, 3000)
                goTo("storageScan_vol-card_wait")
                wait(800)
                grabImage(tc.shell).save(shotsDir + "/27-settings-storage-scan-scanning" + (lang === "tr" ? "-tr" : "") + ".png")
                Storage.mockHoldScan(false)
                tryVerify(() => find("storageScan_vol-card_none") !== null, 3000)
                goTo("storageVol_vol-card")
                wait(800)
                grabImage(tc.shell).save(shotsDir + "/27-settings-storage-scan-empty" + (lang === "tr" ? "-tr" : "") + ".png")
                // An unreadable drive: scanned again after the volume changes.
                Storage.mockSetScanFailed(true)
                Storage.mockSetFree("vol-card", 39000000000)
                tryVerify(() => find("storageScan_vol-card_failed") !== null, 3000)
                goTo("storageScan_vol-card_failed")
                wait(800)
                grabImage(tc.shell).save(shotsDir + "/27-settings-storage-scan-failed" + (lang === "tr" ? "-tr" : "") + ".png")
            }
        }

        function test_zz_screenshots_scan_turkish() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            Storage.mockPlug(["vol-stick", "vol-card"])
            tryVerify(() => volume("vol-card") !== undefined)
            DeviceSettings.language = "tr"
            openStoragePane()
            tryVerify(() => find("storageScan_vol-card_none") !== null, 3000)
            goTo("storageScan_vol-stick_cat:games")
            wait(800)
            grabImage(tc.shell).save(shotsDir + "/27-settings-storage-scan-tr.png")
        }

        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            Storage.mockPlugStick()
            tryVerify(() => volume("vol-stick") !== undefined)
            openStoragePane()
            wait(800)
            grabImage(tc.shell).save(shotsDir + "/27-settings-storage.png")
            goTo("storageVol_vol-stick")
            wait(800)
            grabImage(tc.shell).save(shotsDir + "/27-settings-storage-stick.png")
        }

        function test_zz_screenshots_power_off() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            Storage.mockPlugStick()
            tryVerify(() => volume("vol-stick") !== undefined)
            openStoragePane()
            tryVerify(() => find("storageScan_vol-stick_cat:games") !== null, 3000)
            Storage.mockHoldPowerOff(true)
            openDriveMenu("vol-stick")
            chooseOption("eject")
            tryVerify(() => volume("vol-stick").mounted === false, 2000)
            wait(800)
            grabImage(tc.shell).save(shotsDir + "/27-settings-storage-powering-off.png")
        }

        // RUY-1233: the console's own disk focused: a fact row, the hint bar offers Back only.
        function test_zz_screenshots_internal_disk() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            openStoragePane()
            goTo("storageVol_vol-internal")
            wait(800)
            grabImage(tc.shell).save(shotsDir + "/27-settings-storage-internal.png")
        }

        // RUY-1240: the stick while it is being ejected: a fact row, the hint bar offers Back only.
        function test_zz_screenshots_ejecting() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            Storage.mockPlugStick()
            tryVerify(() => volume("vol-stick") !== undefined)
            openStoragePane()
            openDriveMenu("vol-stick")
            Storage.mockHoldEject(true)
            chooseOption("eject")
            tryVerify(() => Storage.mockEjectCalls() === 1, 2000)
            tryVerify(() => find("storageVol_vol-stick").activeFocus, 2000)
            wait(800)
            grabImage(tc.shell).save(shotsDir + "/27-settings-storage-ejecting.png")
            Storage.mockHoldEject(false)
        }

        // RUY-1225: the unsupported drive focused: its hint says "A Why" (the reason toast is not shown, it is not asked for).
        function test_zz_screenshots_unsupported() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            openStoragePane()
            goTo("storageVol_vol-old")
            wait(800)
            grabImage(tc.shell).save(shotsDir + "/27-settings-storage-unsupported.png")
        }

        function test_zz_screenshots_unsupported_tr() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            DeviceSettings.language = "tr"
            openStoragePane()
            goTo("storageVol_vol-old")
            wait(800)
            grabImage(tc.shell).save(shotsDir + "/27-settings-storage-unsupported-tr.png")
        }

        function test_zz_screenshots_low_space() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            Storage.mockPlugStick()
            tryVerify(() => volume("vol-stick") !== undefined)
            Storage.mockLowSpace(true)
            tryCompare(Storage.internal, "freeBytes", 28000000000)
            openStoragePane()
            wait(800)
            grabImage(tc.shell).save(shotsDir + "/27-settings-storage-low.png")
            Storage.mockLowSpace(false)
        }

        function test_zz_screenshots_profile_data_known() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            Storage.mockPlugStick()
            tryVerify(() => volume("vol-stick") !== undefined)
            Storage.mockSetInternal(464000000000, 450000000000, 6500000000, 3200000000)
            tryCompare(Storage.internal, "dataBytes", 3200000000)
            openStoragePane()
            wait(800)
            grabImage(tc.shell).save(shotsDir + "/27-settings-storage-data.png")
        }

        // RUY-1178: a drive's Options menu open over a pane with scan results, or while the drive scans (the Rescan note).
        // The language is set before the pane is built, so the rows behind the menu are in it too. (`shots` finds a
        // function by the `shotsDir + "/` line in its own body, so each one saves its own file.)
        function openDriveMenuForShot(lang, scanning) {
            DeviceSettings.language = lang
            Storage.mockHoldScan(scanning)
            Storage.mockPlug(["vol-stick", "vol-card"])
            tryVerify(() => volume("vol-card") !== undefined)
            openStoragePane()
            if (scanning)
                tryVerify(() => find("storageScan_vol-stick_wait") !== null, 3000, "the stick is being read")
            else
                tryVerify(() => find("storageScan_vol-stick_cat:games") !== null && find("storageScan_vol-card_none") !== null, 3000)
            tryCompare(addedSpy, "count", 2, 5000)       // the service announces a drive after a settle window
            tryVerify(() => Notifications.model.count === 2, 2000, "both toasts are up")
            openDriveMenu("vol-stick")
            tryVerify(() => menuRowIds().join() === "packages,rescan,eject", 2000)
            compare(menu().note !== "", scanning, "the note is there only while the drive is read")
            clearToasts()                                // "Drive inserted" would cover the menu
            wait(800)
        }

        function test_zz_screenshots_menu() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            openDriveMenuForShot("en", false)
            grabImage(tc.shell).save(shotsDir + "/27-settings-storage-menu.png")
        }

        function test_zz_screenshots_menu_tr() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            openDriveMenuForShot("tr", false)
            grabImage(tc.shell).save(shotsDir + "/27-settings-storage-menu-tr.png")
        }

        function test_zz_screenshots_menu_scanning() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            openDriveMenuForShot("en", true)
            grabImage(tc.shell).save(shotsDir + "/27-settings-storage-menu-scanning.png")
            Storage.mockHoldScan(false)
        }

        function test_zz_screenshots_menu_scanning_tr() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            openDriveMenuForShot("tr", true)
            grabImage(tc.shell).save(shotsDir + "/27-settings-storage-menu-scanning-tr.png")
            Storage.mockHoldScan(false)
        }

        function test_zz_screenshots_turkish() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            Storage.mockPlugStick()
            tryVerify(() => volume("vol-stick") !== undefined)
            DeviceSettings.language = "tr"
            openStoragePane()
            wait(800)
            grabImage(tc.shell).save(shotsDir + "/27-settings-storage-tr.png")
        }
    }
}
