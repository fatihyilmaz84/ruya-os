import QtQuick
import QtTest
import RuyaShell
import "SettingsNav.js" as SettingsNav

// Settings -> Bluetooth & controllers against the mock backend: power, scanning (a controller
// needs two scans), pairing by keys, a failed pairing, connect/disconnect, forgetting, the
// low-battery toast, and every status string of the contract. Signs in as "Ada" (p2, no PIN).
// The mock is reset before every test.
Item {
    id: host
    width: 1280
    height: 720

    // Every answer of the service, in order: { op, id, status }.
    property var answers: []
    Connections {
        target: Bluetooth
        function onFinished(op, id, status) { host.answers = host.answers.concat([{ op: op, id: id, status: status }]) }
    }

    SignalSpy { id: lowSpy; target: Bluetooth; signalName: "batteryLow" }

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    TestCase {
        id: tc
        name: "Bluetooth"
        when: windowShown

        property Shell shell: null

        function find(name) { return findChild(tc.shell, name) }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            host.width = 1280
            host.height = 720
            DeviceSettings.language = "en"
            Bluetooth.mockReset()
            tryVerify(() => Bluetooth.powered && !Bluetooth.discovering && Bluetooth.devices.length === 3)
            host.answers = []
            lowSpy.clear()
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
            clearToasts()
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
                out.push(Notifications.model.get(i).text)
            return out
        }

        // The detail line of the toast with this title ("" when there is none or no such toast).
        function toastDetail(title) {
            for (let i = 0; i < Notifications.model.count; ++i) {
                if (Notifications.model.get(i).text === title)
                    return Notifications.model.get(i).detail
            }
            return ""
        }

        function openBluetoothPane() {
            keyClick(Qt.Key_Up)                          // the section nav
            for (let i = 0; i < 5; ++i)
                keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)                      // Settings
            tryCompare(tc.shell, "currentPage", "settings")
            const list = find("categoryList")
            tryVerify(() => list.activeFocus, 2000, "category list has focus")
            SettingsNav.select(tc, "bluetooth")
            keyClick(Qt.Key_Right)
            tryVerify(() => find("paneBluetooth").visible)
            tryVerify(() => find("rowBtPower").activeFocus, 2000, "the power switch takes focus")
        }

        // Down (or else up) to the named row (which must exist), asserting that the pane keeps focus.
        function goTo(name) {
            tryVerify(() => find(name) !== null, 3000, name + " exists")
            for (let i = 0; i < 25 && !find(name).activeFocus; ++i)
                keyClick(Qt.Key_Down)
            for (let i = 0; i < 25 && !find(name).activeFocus; ++i)
                keyClick(Qt.Key_Up)                      // the row is above the focused one
            tryVerify(() => find(name).activeFocus, 2000, name + " has focus")
        }

        function scan() {
            goTo("rowBtAdd")
            Bluetooth.mockHoldScan(true)                 // the scan stays up, however slow the machine
            keyClick(Qt.Key_Return)
            tryCompare(Bluetooth, "discovering", true)
            tryCompare(find("rowBtAdd"), "value", "Scanning…")
            Bluetooth.mockHoldScan(false)
            tryCompare(Bluetooth, "discovering", false, 3000)
            tryVerify(() => find("rowBtAdd").activeFocus, 2000, "focus stays on the scan row")
        }

        function device(id) { return Bluetooth.devices.find(d => d.id === id) }

        function inConfirm(name) { return findChild(find("btForgetConfirm"), name) }

        // The confirmation that names the device (after Forget… in its menu): Cancel has focus,
        // Right moves to the red button, Accept forgets.
        function confirmForget(name) {
            tryVerify(() => find("btForgetConfirm").shown, 2000, "the confirmation is up")
            compare(inConfirm("powerConfirmTitle").text, "Forget " + name + "?")
            tryVerify(() => inConfirm("powerCancel").activeFocus, 2000, "Cancel has focus first")
            keyClick(Qt.Key_Right)
            tryVerify(() => inConfirm("powerConfirm").activeFocus)
            compare(inConfirm("powerConfirm").Accessible.name, "Forget " + name)
            keyClick(Qt.Key_Return)
            tryVerify(() => !find("btForgetConfirm").shown, 2000)
        }

        function menu() { return find("optionsMenu") }
        function menuRowIds() { return menu().rows.map(r => r.id) }

        // Accept on a paired device opens its Options menu (RUY-1176: several actions, none main), on the first row.
        function openDeviceMenu(id) {
            goTo("btDev_" + id)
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

        function optionOf(id, action) {
            openDeviceMenu(id)
            chooseOption(action)
        }

        // Accept on a paired device, then Forget… and the confirmation that names it (confirmForget).
        function forgetViaMenu(id, name) {
            openDeviceMenu(id)
            chooseOption("forget")
            confirmForget(name)
        }

        function answerFor(op, id) {
            return host.answers.find(a => a.op === op && a.id === id)
        }

        // Runs one command and returns the status of its answer. A top-level function: qmllint
        // goes blind on a local declared inside a nested one (T-189, scripts/lint-test-members.ps1).
        function runCommand(seen, op, id, call) {
            host.answers = []
            call()
            tryVerify(() => answerFor(op, id) !== undefined, 2000, op + " " + id + " answered")
            const status = answerFor(op, id).status
            seen.add(status)
            return status
        }

        function test_contract_statuses() {
            const seen = new Set()
            const run = (op, id, call) => runCommand(seen, op, id, call)
            compare(run("pair", "", () => Bluetooth.pair("")), "invalid")
            compare(run("pair", "nope", () => Bluetooth.pair("nope")), "unknown-device")
            compare(run("scan", "", () => Bluetooth.startScan()), "ok")
            tryVerify(() => device("bt-flaky") !== undefined && device("bt-sleepy") !== undefined)
            compare(run("pair", "bt-flaky", () => Bluetooth.pair("bt-flaky")), "pairing-failed")
            compare(run("pair", "bt-sleepy", () => Bluetooth.pair("bt-sleepy")), "timeout")
            compare(run("scan", "", () => Bluetooth.startScan()), "ok")
            compare(run("scan", "", () => Bluetooth.startScan()), "ok")
            tryVerify(() => device("bt-keys-new") !== undefined, 2000, "the third scan lists the keyboard")
            compare(run("pair", "bt-keys-new", () => Bluetooth.pair("bt-keys-new")), "not-confirmed")
            compare(run("connect", "bt-flaky", () => Bluetooth.connectDevice("bt-flaky")), "failed")
            compare(run("pair", "bt-buds", () => Bluetooth.pair("bt-buds")), "ok")
            compare(run("disconnect", "bt-buds", () => Bluetooth.disconnectDevice("bt-buds")), "ok")
            compare(run("power", "", () => Bluetooth.setPowered(false)), "ok")
            tryCompare(Bluetooth, "powered", false)
            compare(run("scan", "", () => Bluetooth.startScan()), "unavailable")
            compare(run("pair", "bt-buds", () => Bluetooth.pair("bt-buds")), "unavailable")
            for (const s of ["ok", "unknown-device", "pairing-failed", "not-confirmed", "timeout", "unavailable", "invalid", "failed"])
                verify(seen.has(s), "status " + s + " exercised")
            compare(seen.size, 8, "no status outside the contract")
        }

        // RUY-544: the model role "controller" / "headset" must not land in SettingRow.kind (the row kind).
        function test_device_rows_have_a_valid_row_kind() {
            openBluetoothPane()
            const row = find("btDev_bt-pad-main")
            verify(row !== null)
            verify(["item", "action", "page", "info"].indexOf(row.kind) >= 0, "row kind is " + row.kind)
            compare(row.deviceKind, "controller")
        }

        // RUY-513: the kinds set by the pane (devices stay items; the verbs are actions). No device has loose
        // Pair again / Rename / Forget rows any more (RUY-1176): they are in its menu.
        function test_row_kinds() {
            openBluetoothPane()
            compare(find("btDev_bt-pad-main").kind, "item")
            compare(find("rowBtAdd").kind, "action")
            compare(find("rowBtPairController").kind, "action")
            verify(find("btDev_bt-pad-main").current === false, "several can be connected: no current mark")
            Bluetooth.setPowered(false)
            tryCompare(find("rowBtOff"), "visible", true)
            compare(find("rowBtOff").kind, "info")
        }

        function test_power_off_hides_and_stops_scan() {
            openBluetoothPane()
            verify(find("rowBtAdd").visible)
            verify(find("btDev_bt-pad-main").visible)
            verify(!find("rowBtOff").visible)
            keyClick(Qt.Key_Down)
            tryVerify(() => find("rowBtAdd").activeFocus)
            Bluetooth.mockHoldScan(true)                 // a scan that surely runs ...
            keyClick(Qt.Key_Return)                      // start it ...
            tryCompare(Bluetooth, "discovering", true)
            keyClick(Qt.Key_Up)
            tryVerify(() => find("rowBtPower").activeFocus)
            keyClick(Qt.Key_Return)                      // ... and switch off while it runs
            tryCompare(Bluetooth, "powered", false)
            compare(Bluetooth.discovering, false, "scanning stops")
            tryVerify(() => !find("rowBtAdd").visible)
            tryVerify(() => find("rowBtOff").visible, 2000, "the pane says Bluetooth is off")
            tryCompare(find("rowBtOff"), "label", "Bluetooth is off")
            tryVerify(() => find("btDev_bt-pad-main") === null || !find("btDev_bt-pad-main").visible)
            tryVerify(() => find("rowBtPower").activeFocus, 2000, "focus stays on the switch")
            compare(find("rowBtPower").checked, false)
            keyClick(Qt.Key_Down)                        // nothing else to focus
            tryVerify(() => find("rowBtPower").activeFocus)

            keyClick(Qt.Key_Return)                      // on again
            tryCompare(Bluetooth, "powered", true)
            tryVerify(() => find("rowBtAdd").visible)
            tryVerify(() => find("btDev_bt-pad-main") !== null && find("btDev_bt-pad-main").visible)
            tryVerify(() => !find("rowBtOff").visible)
            tryVerify(() => find("rowBtPower").activeFocus)
            compare(find("rowBtPower").checked, true)
            keyClick(Qt.Key_Down)
            tryVerify(() => find("rowBtAdd").activeFocus)
            tryCompare(find("btDev_bt-pad-main"), "value", "Connected · Battery 80%", 2000,
                       "the paired controller reconnects")
        }

        function test_scan_and_pair_a_controller() {
            openBluetoothPane()
            scan()
            verify(device("bt-flaky"), "first scan finds the flaky pad")
            verify(device("bt-buds"))
            verify(!device("bt-pad-new"), "the controller needs a second scan")
            scan()
            tryVerify(() => device("bt-pad-new") !== undefined, 2000, "second scan finds the controller")
            goTo("btDev_bt-pad-new")
            compare(find("btDev_bt-pad-new").value, "Not paired")
            keyClick(Qt.Key_Return)
            tryVerify(() => device("bt-pad-new").paired && device("bt-pad-new").connected, 2000)
            tryCompare(find("btDev_bt-pad-new"), "value", "Connected · Battery 64%")
            verify(device("bt-pad-new").trusted)
            tryVerify(() => find("btDev_bt-pad-new").activeFocus, 2000, "focus stays on the paired device")
            compare(toastTexts().length, 0, "no error shown")
            tryVerify(() => find("btDev_bt-pad-new").hasOptions, 2000, "paired: it has its menu now")
            tryCompare(find("btDev_bt-pad-new"), "acceptOpensOptions", true)
        }

        function inKeyboardConfirm(name) { return findChild(find("btKeyboardConfirm"), name) }

        function scanForKeyboard() {
            openBluetoothPane()
            scan()
            scan()
            verify(!device("bt-keys-new"), "the keyboard needs a third scan")
            scan()
            tryVerify(() => device("bt-keys-new") !== undefined, 2000, "third scan finds the keyboard")
            verify(device("bt-keys-new").keyboard, "it announces a keyboard class")
            verify(!device("bt-pad-new").keyboard, "a pad does not")
            verify(!device("bt-buds").keyboard, "a headset does not")
            goTo("btDev_bt-keys-new")
        }

        // RUY-411: a keyboard-class device asks a second time; Cancel has focus, Back cancels.
        function test_keyboard_asks_twice_back_cancels() {
            scanForKeyboard()
            keyClick(Qt.Key_Return)
            tryVerify(() => find("btKeyboardConfirm").shown, 2000, "the second confirmation is up")
            compare(inKeyboardConfirm("powerConfirmTitle").text, "This is a keyboard. Pair it?")
            compare(inKeyboardConfirm("powerConfirmDetail").text, "Slim Keyboard could type anywhere on this console.")
            tryVerify(() => inKeyboardConfirm("powerCancel").activeFocus, 2000, "Cancel has focus first")
            compare(Bluetooth.mockPairCalls(), 0, "nothing paired yet")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("btKeyboardConfirm").shown, 2000)
            tryVerify(() => find("btDev_bt-keys-new").activeFocus, 2000, "focus is back on the row")
            compare(Bluetooth.mockPairCalls(), 0, "Back did not pair")
            verify(!device("bt-keys-new").paired)
        }

        function test_keyboard_accept_pairs() {
            scanForKeyboard()
            keyClick(Qt.Key_Return)
            tryVerify(() => find("btKeyboardConfirm").shown, 2000)
            keyClick(Qt.Key_Right)
            tryVerify(() => inKeyboardConfirm("powerConfirm").activeFocus)
            compare(inKeyboardConfirm("powerConfirm").Accessible.name, "Pair Slim Keyboard")
            keyClick(Qt.Key_Return)
            tryVerify(() => device("bt-keys-new").paired, 2000, "Accept pairs it")
            tryVerify(() => find("btDev_bt-keys-new").activeFocus, 2000, "focus stays on the paired device")
        }

        // RUY-422: the service is the gate, so Accept on the keyboard question sends the confirmation for
        // that device with Pair, and the service (here the mock) refuses the same Pair without it.
        function test_keyboard_accept_sends_the_confirmation_for_that_address() {
            scanForKeyboard()
            compare(Bluetooth.mockPairLog(), [], "nothing sent before the answer")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("btKeyboardConfirm").shown, 2000)
            compare(Bluetooth.mockPairLog(), [], "the question itself sends nothing")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryVerify(() => device("bt-keys-new").paired, 2000, "Accept pairs it")
            compare(Bluetooth.mockPairLog(), ["bt-keys-new:confirmed"], "Pair carried the confirmation")
        }

        function test_an_unconfirmed_pair_of_a_keyboard_is_refused_but_a_pad_is_not() {
            scanForKeyboard()
            const seen = new Set()
            const run = (op, id, call) => runCommand(seen, op, id, call)
            compare(run("pair", "bt-keys-new", () => Bluetooth.pair("bt-keys-new")), "not-confirmed")
            verify(!device("bt-keys-new").paired, "nothing was paired")
            compare(run("pair", "bt-keys-new", () => Bluetooth.pair("bt-keys-new", true)), "ok")
            verify(device("bt-keys-new").paired)
            // A pad is paired without any confirmation, with or without the flag.
            compare(run("pair", "bt-pad-new", () => Bluetooth.pair("bt-pad-new")), "ok")
            compare(Bluetooth.mockPairLog(), ["bt-keys-new:plain", "bt-keys-new:confirmed", "bt-pad-new:plain"])
        }

        // A keyboard bonded before the confirmation existed was never confirmed: Pair again asks too.
        function test_pair_again_asks_for_a_keyboard() {
            Bluetooth.mockPopulate()
            tryVerify(() => device("bt-gallery-keyboard") !== undefined, 2000)
            Bluetooth.mockSetBonded("bt-gallery-keyboard", false)
            openBluetoothPane()
            tryVerify(() => find("btDev_bt-gallery-keyboard") !== null && find("btDev_bt-gallery-keyboard").visible, 2000)
            optionOf("bt-gallery-keyboard", "repair")
            tryVerify(() => find("btKeyboardConfirm") !== null && find("btKeyboardConfirm").shown, 4000, "the repair asks")
            compare(Bluetooth.mockPairCalls(), 0, "nothing paired before the answer")
            tryVerify(() => inKeyboardConfirm("powerCancel").activeFocus)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("btKeyboardConfirm").shown, 2000)
            compare(Bluetooth.mockPairCalls(), 0, "Back did not pair")
        }

        // RUY-444: Connect of a paired keyboard that was never confirmed (not trusted) goes through the
        // keyboard question; the service refuses it otherwise ("not-confirmed").
        function test_connect_of_an_untrusted_keyboard_asks_the_question() {
            const run = (op, id, call) => runCommand(new Set(), op, id, call)
            Bluetooth.mockPopulate()
            tryVerify(() => device("bt-gallery-keyboard") !== undefined, 2000)
            Bluetooth.mockSetTrusted("bt-gallery-keyboard", false)
            compare(run("connect", "bt-gallery-keyboard", () => Bluetooth.connectDevice("bt-gallery-keyboard")), "not-confirmed")
            openBluetoothPane()
            tryVerify(() => find("btDev_bt-gallery-keyboard") !== null && find("btDev_bt-gallery-keyboard").visible, 2000)
            optionOf("bt-gallery-keyboard", "connect")
            tryVerify(() => find("btKeyboardConfirm") !== null && find("btKeyboardConfirm").shown, 4000, "Connect asks")
            compare(Bluetooth.mockPairCalls(), 0, "nothing sent before the answer")
            verify(!device("bt-gallery-keyboard").connected)
            tryVerify(() => inKeyboardConfirm("powerCancel").activeFocus)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("btKeyboardConfirm").shown, 2000)
            tryVerify(() => find("btDev_bt-gallery-keyboard").activeFocus, 2000, "focus is back on the row")
            verify(!device("bt-gallery-keyboard").connected, "Back did not connect")
            // Connect again, and Accept sends Pair with the confirmation, which trusts and connects it
            optionOf("bt-gallery-keyboard", "connect")
            tryVerify(() => find("btKeyboardConfirm").shown, 2000)
            keyClick(Qt.Key_Right)
            tryVerify(() => inKeyboardConfirm("powerConfirm").activeFocus)
            keyClick(Qt.Key_Return)
            tryVerify(() => device("bt-gallery-keyboard").connected, 2000, "Accept trusts and connects it")
            tryVerify(() => find("btDev_bt-gallery-keyboard").activeFocus, 2000, "focus is on the row")
            compare(Bluetooth.mockPairLog(), ["bt-gallery-keyboard:confirmed"])
        }

        function test_keyboard_confirmation_closes_when_the_device_leaves() {
            scanForKeyboard()
            keyClick(Qt.Key_Return)
            tryVerify(() => find("btKeyboardConfirm").shown, 2000)
            Bluetooth.setPowered(false)                  // the list empties
            tryVerify(() => !find("btKeyboardConfirm").shown, 2000, "the confirmation closed")
            tryVerify(() => find("paneBluetooth").activeFocus, 2000, "focus is back in the pane")
            compare(Bluetooth.mockPairCalls(), 0)
        }

        function test_pad_pairs_without_a_second_confirmation() {
            openBluetoothPane()
            scan()
            scan()
            tryVerify(() => device("bt-pad-new") !== undefined, 2000)
            goTo("btDev_bt-pad-new")
            keyClick(Qt.Key_Return)
            tryVerify(() => device("bt-pad-new").paired, 2000)
            verify(find("btKeyboardConfirm") === null || !find("btKeyboardConfirm").shown)
        }

        function test_failed_pairing_keeps_focus() {
            openBluetoothPane()
            scan()
            goTo("btDev_bt-flaky")
            keyClick(Qt.Key_Return)
            tryVerify(() => toastTexts().includes("Pairing failed"), 2000, "the message is shown")
            compare(toastDetail("Pairing failed"), "Put the device in pairing mode and try again.")
            verify(!device("bt-flaky").paired)
            tryCompare(find("btDev_bt-flaky"), "value", "Not paired")
            tryVerify(() => find("btDev_bt-flaky").activeFocus, 2000, "focus stays on the row")

            goTo("btDev_bt-sleepy")
            keyClick(Qt.Key_Return)
            tryVerify(() => toastTexts().includes("The device did not answer"), 2000)
            tryVerify(() => find("btDev_bt-sleepy").activeFocus, 2000, "focus stays on the row")
        }

        function test_second_accept_while_pairing_does_not_pair_again() {
            openBluetoothPane()
            scan()
            goTo("btDev_bt-buds")
            Bluetooth.mockHoldPairing(true)              // a pairing that takes a while
            keyClick(Qt.Key_Return)
            tryVerify(() => Bluetooth.mockPairCalls() === 1, 2000, "pair sent")
            tryCompare(find("btDev_bt-buds"), "value", "Pairing…")
            keyClick(Qt.Key_Return)                      // a second Accept, a key repeat
            keyClick(Qt.Key_Return)
            wait(100)                                    // a second call would have arrived by now
            compare(Bluetooth.mockPairCalls(), 1, "still one pair call")
            Bluetooth.mockHoldPairing(false)             // the answer comes
            tryVerify(() => device("bt-buds").paired, 2000)
            tryVerify(() => find("btDev_bt-buds").value.startsWith("Connected"), 2000, "connected")
            compare(Bluetooth.mockPairCalls(), 1)
            optionOf("bt-buds", "disconnect")            // free again: paired, so A opens its menu
            tryVerify(() => find("btDev_bt-buds").value === "Paired", 2000, "disconnected")
        }

        function test_failed_disconnect_says_so() {
            openBluetoothPane()
            Bluetooth.disconnectDevice("bt-nobody-paired")   // unknown device
            tryVerify(() => toastTexts().includes("That device is no longer available"), 2000)
            clearToasts()
            scan()
            Bluetooth.disconnectDevice("bt-flaky")       // found but not paired: the mock answers "failed"
            tryVerify(() => answerFor("disconnect", "bt-flaky") !== undefined, 2000)
            compare(answerFor("disconnect", "bt-flaky").status, "failed")
            tryVerify(() => toastTexts().includes("Could not disconnect"), 2000, "the disconnect message")
            verify(!toastTexts().includes("Could not connect"))
        }

        function test_connect_and_disconnect() {
            openBluetoothPane()
            compare(find("btDev_bt-pad-main").value, "Connected · Battery 80%")
            compare(find("btDev_bt-soundbar").value, "Connected", "no battery shown when unknown")
            compare(find("btDev_bt-pad-old").value, "Reconnects automatically")
            openDeviceMenu("bt-pad-old")
            compare(menuRowIds(), ["connect", "rename", "forget"], "a pad that is off: Connect first")
            chooseOption("connect")
            tryCompare(find("btDev_bt-pad-old"), "value", "Connected")
            tryVerify(() => find("btDev_bt-pad-old").activeFocus)
            openDeviceMenu("bt-pad-old")
            compare(menuRowIds(), ["disconnect", "rename", "forget"], "connected: Disconnect in its place")
            chooseOption("disconnect")
            tryCompare(find("btDev_bt-pad-old"), "value", "Reconnects automatically")
            tryVerify(() => find("btDev_bt-pad-old").activeFocus)
            compare(toastTexts().length, 0)
        }

        // The on-screen keyboard key with this value gets focus (a top-level function: T-189).
        function keyboardGoTo(entry, value) {
            let target = null
            for (let r = 0; r < entry.rows.length && !target; ++r) {
                const c = entry.rows[r].keys.findIndex(k => k.value === value)
                if (c >= 0)
                    target = { row: r, col: c }
            }
            verify(target !== null, "keyboard has '" + value + "'")
            for (let step = 0; step < 60; ++step) {
                if (entry.focusRow === target.row && entry.focusCol === target.col)
                    return
                if (entry.focusRow !== target.row) {
                    keyClick(entry.focusRow < target.row ? Qt.Key_Down : Qt.Key_Up)
                } else {
                    const n = entry.rows[target.row].keys.length
                    const right = (target.col - entry.focusCol + n) % n
                    keyClick(right <= n - right ? Qt.Key_Right : Qt.Key_Left)
                }
            }
            fail("could not reach '" + value + "'")
        }

        // T-260: the paired list. A paired controller's menu offers Rename… (the on-screen keyboard, stored
        // as BlueZ's alias) and Forget… (after a confirmation); other kinds only Forget….
        function test_rename_a_controller() {
            openBluetoothPane()
            openDeviceMenu("bt-soundbar")
            verify(!menuRowIds().includes("rename"), "a speaker has no Rename… row")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !menu().shown, 2000)
            openDeviceMenu("bt-pad-old")
            compare(menu().rows.find(r => r.id === "rename").label, "Rename…")
            chooseOption("rename")
            tryVerify(() => find("btRenameEntry").shown, 2000)
            compare(find("btRenameEntry").text, "Retro Pad", "pre-filled with the current name")
            compare(find("btRenameEntry").title, "Retro Pad", "titled with the name the row shows, not 'Controller name'")
            keyboardGoTo(find("btRenameEntry"), "x")
            keyClick(Qt.Key_Return)
            keyboardGoTo(find("btRenameEntry"), "done")
            keyClick(Qt.Key_Return)
            tryVerify(() => device("bt-pad-old").name === "Retro Padx", 2000, "the service has the new name")
            verify(device("bt-pad-old").paired, "still paired")
            tryCompare(find("btDev_bt-pad-old"), "label", "Retro Padx")
            tryVerify(() => find("btDev_bt-pad-old").activeFocus, 2000, "focus is back on the row")
            compare(toastTexts().length, 0)
        }

        // T-300: ListDevices tells whether a paired device is bonded (BlueZ's Bonded) and what the device
        // calls itself (BlueZ's Name) while `name` stays the alias. A client that gets neither key (an older
        // service) reads bonded=true and deviceName="" (the D-Bus client's defaults); the mock sends both.
        function test_bonded_flag_from_mock() {
            verify(device("bt-pad-old").paired)
            compare(device("bt-pad-old").bonded, true, "a normal pairing keeps its keys")
            compare(device("bt-pad-old").deviceName, "Retro Pad", "the device's own name")
            Bluetooth.mockSetBonded("bt-pad-old", false)
            tryVerify(() => device("bt-pad-old").bonded === false, 2000, "paired but not bonded")
            verify(device("bt-pad-old").paired)
            compare(device("bt-pad-main").bonded, true, "the others are untouched")
            // A rename changes the alias only.
            Bluetooth.rename("bt-pad-old", "Living room pad")
            tryVerify(() => device("bt-pad-old").name === "Living room pad", 2000)
            compare(device("bt-pad-old").deviceName, "Retro Pad", "the model stays what the device advertises")
            compare(device("bt-pad-old").bonded, false)
            // Forgetting and pairing again bonds it.
            Bluetooth.forget("bt-pad-old")
            tryVerify(() => device("bt-pad-old") === undefined, 2000, "forgotten")
            Bluetooth.mockReveal("bt-pad-old")
            tryVerify(() => device("bt-pad-old") !== undefined, 2000)
            compare(device("bt-pad-old").bonded, false, "found again: not paired, so not bonded")
            Bluetooth.pair("bt-pad-old")
            tryVerify(() => device("bt-pad-old").paired && device("bt-pad-old").bonded, 2000, "pairing again bonds")
        }

        // T-336: ListDevices names the adapter that holds each device ("hci0"); no screen shows it. The
        // mock has one pad on a second adapter. A client that gets no key (an older service) reads "".
        function test_adapter_field_reaches_the_model() {
            compare(device("bt-pad-main").adapter, "hci0")
            compare(device("bt-pad-old").adapter, "hci1", "bonded on the second adapter")
            Bluetooth.forget("bt-pad-old")
            tryVerify(() => device("bt-pad-old") === undefined, 2000, "forgotten")
            Bluetooth.mockReveal("bt-pad-old")
            tryVerify(() => device("bt-pad-old") !== undefined, 2000)
            compare(device("bt-pad-old").adapter, "hci1", "found again under the same adapter")
        }

        // T-301: a paired device that is not bonded says "Not fully paired" (in warningText) and offers "Pair again"
        // first in its menu: Forget, a scan that finds it again, then Pair. A bonded device has no such row.
        function test_pair_again_for_unbonded() {
            openBluetoothPane()
            tryCompare(find("btDev_bt-pad-old"), "value", "Reconnects automatically")
            compare(find("btDev_bt-pad-old").valueColor, Theme.text, "no warning on a bonded device")
            Bluetooth.mockSetBonded("bt-pad-old", false)
            tryCompare(find("btDev_bt-pad-old"), "value", "Not fully paired")
            compare(find("btDev_bt-pad-old").valueColor, Theme.warningText, "the state to fix is in warningText")
            tryCompare(find("btDev_bt-pad-main"), "value", "Connected · Battery 80%")
            openDeviceMenu("bt-pad-main")
            verify(!menuRowIds().includes("repair"), "the bonded pad is untouched: no Pair again")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !menu().shown, 2000)
            openDeviceMenu("bt-pad-old")
            compare(menu().rows[0].id, "repair", "Pair again is the first row, and focused")
            compare(menu().current, 0)
            compare(menu().rows[0].label, "Pair again")
            compare(menu().note, "Pair again: put the device in pairing mode first.", "it says what the device must do")
            host.answers = []
            chooseOption("repair")
            tryVerify(() => device("bt-pad-old") !== undefined && device("bt-pad-old").paired && device("bt-pad-old").bonded,
                      3000, "forgotten, found again and paired")
            compare(Bluetooth.mockPairCalls(), 1, "one Pair call")
            const ops = host.answers.map(a => a.op + ":" + a.id)
            verify(ops.indexOf("forget:bt-pad-old") >= 0 && ops.indexOf("pair:bt-pad-old") > ops.indexOf("forget:bt-pad-old"),
                   "Forget first, then Pair: " + ops)
            compare(answerFor("pair", "bt-pad-old").status, "ok")
            tryCompare(find("btDev_bt-pad-old"), "value", "Connected")
            tryVerify(() => find("paneBluetooth").activeFocus, 2000, "focus stays in the pane")
            compare(toastTexts().length, 0)
        }

        // T-301: if the scan does not find the device again (it is not in pairing mode) the repair ends with
        // a toast and nothing is paired; the device is just a normal unpaired one to pair by hand.
        function test_pair_again_when_the_device_is_not_found() {
            openBluetoothPane()
            Bluetooth.mockSetBonded("bt-pad-old", false)
            Bluetooth.mockSetSilent("bt-pad-old", true)
            tryCompare(find("btDev_bt-pad-old"), "value", "Not fully paired")
            optionOf("bt-pad-old", "repair")
            tryVerify(() => toastTexts().includes("Could not find it"), 3000)
            compare(toastDetail("Could not find it"), "Put the device in pairing mode and try again.")
            compare(Bluetooth.mockPairCalls(), 0, "nothing to pair")
            verify(device("bt-pad-old") === undefined, "it is gone from the list")
            tryVerify(() => find("paneBluetooth").activeFocus, 2000, "focus stays in the pane")
            // A later try with the device found: Accept pairs it as any new device.
            Bluetooth.mockSetSilent("bt-pad-old", false)
            scan()
            tryVerify(() => device("bt-pad-old") !== undefined && !device("bt-pad-old").paired, 2000)
            goTo("btDev_bt-pad-old")
            keyClick(Qt.Key_Return)
            tryVerify(() => device("bt-pad-old").paired && device("bt-pad-old").bonded, 3000)
        }

        // T-301: the pane and the pairing screen use one mapping from a status to words (BluetoothText); the
        // controller screen says "controller" where the pane says "device" and nothing else changes.
        function test_status_text_single_mapping() {
            openBluetoothPane()
            const pane = find("paneBluetooth")
            goTo("rowBtPairController")                  // the pairing screen is built when it first opens (T-349)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("controllerOnboarding") !== null && find("controllerOnboarding").shown, 2000)
            const onb = find("controllerOnboarding")
            verify(pane !== null && onb !== null)
            const words = {
                "pairing-failed": ["Pairing failed. Put the device in pairing mode and try again.",
                                   "Pairing failed. Put the controller in pairing mode again."],
                "timeout": ["The device did not answer.", "The controller did not answer."],
                "unavailable": ["Bluetooth is off.", "Bluetooth is off."],
                "unknown-device": ["That device is no longer available.", "The controller went away."],
                "failed": ["Could not pair the device.", "Could not pair the controller."],
                "invalid": ["Could not pair the device.", "Could not pair the controller."]
            }
            for (const status in words) {
                compare(onb.reasonText(status), words[status][1], "the pairing screen, " + status)
                compare(BluetoothText.statusText("pair", status, "device"), words[status][0])
                compare(BluetoothText.statusText("pair", status, "controller"), words[status][1])
            }
            compare(BluetoothText.statusText("connect", "failed", "device"), "Could not connect.")
            compare(BluetoothText.statusText("disconnect", "failed", "device"), "Could not disconnect.")
            compare(BluetoothText.statusText("connect", "unavailable", "device"), onb.reasonText("unavailable"), "the same words where they do not name the device")
            // The toast splits the same words into a title with no full stop and the next step under it (04 section 6).
            compare(BluetoothText.toast("pair", "pairing-failed", "device").title, "Pairing failed")
            compare(BluetoothText.toast("pair", "pairing-failed", "device").detail, "Put the device in pairing mode and try again.")
            compare(BluetoothText.toast("pair", "timeout", "controller").title, "The controller did not answer")
            compare(BluetoothText.toast("pair", "timeout", "controller").detail, "")
        }

        // T-300: DeviceIcons.plain (QML) and pairing::is_format_char (Rust) strip the same characters, and
        // both are held to services/ruya-devices/tests/fixtures/format-chars.txt. Every Basic Multilingual
        // Plane code point (control characters are stripped as a class on both sides) is run through plain().
        function test_format_characters_are_the_services_fixture() {
            const xhr = new XMLHttpRequest()
            xhr.open("GET", Qt.resolvedUrl("../../services/ruya-devices/tests/fixtures/format-chars.txt"), false)
            xhr.send()
            const ranges = []
            for (const raw of xhr.responseText.split("\n")) {
                const line = raw.trim()
                if (line === "" || line.startsWith("#"))
                    continue
                const parts = line.split("-")
                ranges.push([parseInt(parts[0], 16), parseInt(parts[parts.length - 1], 16)])
            }
            verify(ranges.length >= 7, "the fixture was read: " + xhr.responseText.length + " bytes")
            const bad = []
            for (let code = 0; code <= 0xFFFF; ++code) {
                if (code < 32 || (code >= 127 && code <= 159) || (code >= 0xD800 && code <= 0xDFFF))
                    continue
                const listed = ranges.some(r => code >= r[0] && code <= r[1])
                const ch = String.fromCharCode(code)
                const expected = listed ? "a b" : "a" + ch + "b"
                if (DeviceIcons.plain("a" + ch + "b") !== expected)
                    bad.push("U+" + code.toString(16).toUpperCase().padStart(4, "0"))
            }
            compare(bad.join(" "), "", "DeviceIcons.plain and the fixture disagree on these characters")
        }

        function test_a_name_the_service_refuses_says_so() {
            openBluetoothPane()
            Bluetooth.rename("bt-pad-old", "   ")
            tryVerify(() => toastTexts().includes("That name does not work"), 2000)
            compare(toastDetail("That name does not work"), "Try another.")
            Bluetooth.rename("bt-pad-old", "a" + String.fromCharCode(7) + "b")      // a control character
            tryVerify(() => host.answers.filter(a => a.op === "rename" && a.status === "invalid").length === 2, 2000)
            Bluetooth.rename("bt-flaky", "Pad")                                      // found, not paired
            Bluetooth.rename("nope", "Pad")
            tryVerify(() => toastTexts().includes("Could not rename the controller"), 2000)
            compare(device("bt-pad-old").name, "Retro Pad")
        }

        function test_cancelling_the_forget_confirmation_keeps_the_pairing() {
            openBluetoothPane()
            optionOf("bt-pad-old", "forget")
            tryVerify(() => find("btForgetConfirm").shown, 2000)
            tryVerify(() => inConfirm("powerCancel").activeFocus, 2000)
            keyClick(Qt.Key_Return)                      // Cancel
            tryVerify(() => !find("btForgetConfirm").shown, 2000)
            tryVerify(() => find("btDev_bt-pad-old").activeFocus, 2000, "focus is back on the row")
            verify(device("bt-pad-old") !== undefined && device("bt-pad-old").paired)
            // B cancels as well
            optionOf("bt-pad-old", "forget")
            tryVerify(() => find("btForgetConfirm").shown, 2000)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("btForgetConfirm").shown, 2000)
            verify(device("bt-pad-old").paired)
            tryVerify(() => find("btDev_bt-pad-old").activeFocus, 2000)
        }

        function test_forget_moves_focus_to_a_valid_row() {
            openBluetoothPane()
            forgetViaMenu("bt-pad-old", "Retro Pad")
            tryVerify(() => device("bt-pad-old") === undefined, 2000, "the device is gone")
            tryVerify(() => find("btDev_bt-pad-old") === null, 2000, "its row is gone")
            tryVerify(() => find("btDev_bt-soundbar").activeFocus, 2000, "focus moves to the next row")
            verify(find("paneBluetooth").activeFocus)
            forgetViaMenu("bt-soundbar", "Soundbar")     // the last paired device but one
            tryVerify(() => device("bt-soundbar") === undefined, 2000)
            tryVerify(() => find("btDev_bt-pad-main").activeFocus, 2000, "focus moves up from the last row")
            // A forgotten device has to be found again.
            scan()
            tryVerify(() => device("bt-pad-old") !== undefined && !device("bt-pad-old").paired, 2000)
        }

        // T-334: two DualSense pads are both "Wireless Controller". Each row, its Rename and Forget
        // rows and the confirmation say which one by the end of the address; the alias itself (what
        // Rename pre-fills) stays "Wireless Controller", and a device with a name of its own is
        // not touched.
        // The user's alias is typed text: "%2" or "$&" in it must not be read as a placeholder.
        function test_shown_name_keeps_an_alias_with_placeholders_as_typed() {
            const list = [{ id: "AA:00:00:00:00:04", name: "Pad %2" }, { id: "AA:00:00:00:00:05", name: "Pad %2" }]
            compare(DeviceIcons.shownName(list, list[0]), "Pad %2 (00:04)")
            compare(DeviceIcons.shownName(list, list[1]), "Pad %2 (00:05)")
            const odd = [{ id: "AA:00:00:00:00:06", name: "$& %1" }, { id: "AA:00:00:00:00:07", name: "$& %1" }]
            compare(DeviceIcons.shownName(odd, odd[0]), "$& %1 (00:06)")
            compare(DeviceIcons.shownName([list[0]], list[0]), "Pad %2")
        }

        function test_two_controllers_same_name_two_rows() {
            Bluetooth.mockTwoPads()
            tryVerify(() => Bluetooth.devices.length === 5, 2000, "both pads are listed")
            openBluetoothPane()
            const a = "AA:00:00:00:00:04"
            const b = "AA:00:00:00:00:05"
            tryVerify(() => find("btDev_" + a) !== null && find("btDev_" + b) !== null, 2000, "a row for each pad")
            compare(find("btDev_" + a).label + find("btDev_" + a).labelTail, "Wireless Controller (00:04)")
            compare(find("btDev_" + b).label + find("btDev_" + b).labelTail, "Wireless Controller (00:05)")
            const nameA = find("btDev_" + a).Accessible.name
            const nameB = find("btDev_" + b).Accessible.name
            compare(nameA, "Wireless Controller (00:04), PlayStation controller, Connected · Battery 80%")
            compare(nameB, "Wireless Controller (00:05), PlayStation controller, Connected · Battery 55%")
            verify(nameA !== nameB, "a screen reader can tell them apart")
            compare(find("btDev_bt-pad-main").label, "Ruya Pad Pro", "a name nobody shares stays as it is")
            // The menu is titled with the name the row shows: which pad it is about.
            openDeviceMenu(a)
            compare(menu().title + menu().titleTail, "Wireless Controller (00:04)")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !menu().shown, 2000)
            // Rename starts from the alias, not from the suffixed text.
            optionOf(b, "rename")
            tryVerify(() => find("btRenameEntry").shown, 2000)
            compare(find("btRenameEntry").text, "Wireless Controller", "pre-filled with the alias")
            compare(find("btRenameEntry").title, "Wireless Controller (00:05)", "titled with the shown name: which pad is being renamed")
            for (let i = 0; i < 25 && find("btRenameEntry").shown; ++i)
                keyClick(Qt.Key_Escape)                  // Back deletes a letter; on an empty field it cancels
            tryVerify(() => !find("btRenameEntry").shown, 2000)
            tryVerify(() => find("btDev_" + b).activeFocus, 2000, "focus is back on the row")
            // The confirmation names the pad it is about; Back leaves the pane.
            optionOf(a, "forget")
            tryVerify(() => find("btForgetConfirm").shown, 2000)
            compare(inConfirm("powerConfirmTitle").text, "Forget Wireless Controller (00:04)?")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("btForgetConfirm").shown, 2000)
            tryVerify(() => find("btDev_" + a).activeFocus, 2000)
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("categoryList").activeFocus, 2000, "Back leaves the pane")
        }

        // T-359: the Rename keyboard's title is a name from outside: one line, as wide as the keys at most, and a
        // too long alias is cut before the end of the address ("WWWW... (00:05)"), never after it (04 section 3).
        function test_rename_title_of_a_long_alias_keeps_the_address_tail() {
            failOnWarning(/Binding loop detected for property "text"/)   // RUY-1220: the row's label tail cut
            Bluetooth.mockTwoPads()
            tryVerify(() => Bluetooth.devices.length === 5, 2000)
            const wide = "W".repeat(48)
            Bluetooth.mockSetName("AA:00:00:00:00:04", wide)
            Bluetooth.mockSetName("AA:00:00:00:00:05", wide)
            tryVerify(() => device("AA:00:00:00:00:05").name === wide, 2000)
            openBluetoothPane()
            optionOf("AA:00:00:00:00:05", "rename")
            tryVerify(() => find("btRenameEntry").shown, 2000)
            const title = findChild(find("btRenameEntry"), "entryTitle")
            compare(find("btRenameEntry").title, wide + " (00:05)", "the entry keeps the full title")
            verify(title.text.endsWith(" (00:05)"), "the tail is whole: " + title.text)
            verify(title.text.indexOf("\u2026") > 0 && title.text.length < find("btRenameEntry").title.length, "the name is cut: " + title.text)
            verify(title.paintedWidth <= title.width + 0.5, "one line inside its width: " + title.paintedWidth + " > " + title.width)
            verify(title.width <= (10 * (find("btRenameEntry").keyUnit + find("btRenameEntry").keyGap) - find("btRenameEntry").keyGap)
                   * find("btRenameEntry").u + 0.5, "no wider than the keys")
            compare(title.Accessible.name, wide + " (00:05)", "the screen reader gets the whole name")
            if (shotsDir) {
                wait(500)
                grabImage(host).save(shotsDir + "/T359-rename-long-title.png")
            }
            for (let i = 0; i < 60 && find("btRenameEntry").shown; ++i)
                keyClick(Qt.Key_Escape)
            tryVerify(() => !find("btRenameEntry").shown, 2000, "Back cancels")
            tryVerify(() => find("btDev_AA:00:00:00:00:05").activeFocus, 2000, "focus is back on the row")
        }

        // RUY-21: an elided Settings row and the title of its menu keep the last 5 characters of the address of a
        // like-named pad.
        function test_settings_rows_keep_the_address_tail_when_the_name_is_cut() {
            failOnWarning(/Binding loop detected for property "text"/)   // RUY-1220: labelWanted read the cut label
            Bluetooth.mockTwoPads()
            tryVerify(() => Bluetooth.devices.length === 5, 2000)
            const wide = "W".repeat(60)
            Bluetooth.mockSetName("AA:00:00:00:00:04", wide)
            Bluetooth.mockSetName("AA:00:00:00:00:05", wide)
            tryVerify(() => device("AA:00:00:00:00:05").name === wide, 2000)
            openBluetoothPane()
            tryVerify(() => find("btDev_AA:00:00:00:00:05") !== null, 2000)
            const row = find("btDev_AA:00:00:00:00:05")
            const label = findChild(row, "label")
            verify(label.text.indexOf("…") > 0, "the name is cut: " + label.text)
            verify(label.text.endsWith(" (00:05)"), "the tail is whole: " + label.text)
            verify(label.paintedWidth <= label.width + 0.5, "one line inside its width")
            verify(row.Accessible.name.indexOf(wide) >= 0 && row.Accessible.name.indexOf("(00:05)") > 0, "the screen reader gets it whole")
            openDeviceMenu("AA:00:00:00:00:05")
            const title = findChild(menu(), "optionsTitle")
            compare(menu().title, wide)
            compare(menu().titleTail, " (00:05)")
            verify(title.text.indexOf("…") > 0, "the title is cut: " + title.text)
            verify(title.text.endsWith(" (00:05)"), "the title's tail is whole: " + title.text)
            verify(title.paintedWidth <= title.width + 0.5, "one line inside its width")
            compare(title.Accessible.name, wide + " (00:05)", "the screen reader gets the whole name")
        }

        // RUY-21: the low-battery toast names the device by the alias the player knows, with the end of its
        // address when another device has the same name.
        function test_low_battery_toast_names_the_paired_alias() {
            Bluetooth.mockSetName("bt-soundbar", "Living room bar")
            tryVerify(() => device("bt-soundbar").name === "Living room bar", 2000)
            Bluetooth.batteryLow("bt-soundbar", "upower-id-7", 10, "other", "")
            tryVerify(() => toastTexts().includes("Living room bar battery low"), 2000)
            compare(toastDetail("Living room bar battery low"), "10% left")
            compare(toastTexts().filter(t => t.includes("upower-id-7")).length, 0)
            Bluetooth.mockTwoPads()
            tryVerify(() => Bluetooth.devices.length === 5, 2000)
            Bluetooth.batteryLow("AA:00:00:00:00:05", "Wireless Controller", 9, "controller", "playstation")
            tryVerify(() => toastTexts().includes("Wireless Controller (00:05) battery low"), 2000)
            // A device the list does not know keeps the name it came with.
            Bluetooth.batteryLow("AA:FF:FF:FF:FF:FF", "Stranger", 9, "other", "")
            tryVerify(() => toastTexts().includes("Stranger battery low"), 2000)
        }

        // RUY-21: the main adapter is off and another one is on: the words name the adapter, "Bluetooth is off"
        // stays for a radio that is off.
        function test_primary_adapter_off_names_the_adapter() {
            openBluetoothPane()
            compare(BluetoothText.statusText("pair", "unavailable", "device"), "Bluetooth is off.")
            Bluetooth.mockSetPrimaryOff("usb", "built-in")
            tryCompare(Bluetooth, "primaryAdapterOff", "usb")
            compare(Bluetooth.adapterInUse, "built-in")
            compare(BluetoothText.statusText("pair", "unavailable", "device"), "The USB adapter is off. Bluetooth uses the built-in adapter.")
            Bluetooth.mockSetPrimaryOff("built-in", "usb")
            tryCompare(Bluetooth, "primaryAdapterOff", "built-in")
            compare(BluetoothText.statusText("pair", "unavailable", "device"), "The built-in adapter is off. Bluetooth uses the USB adapter.")
            Bluetooth.mockSetPrimaryOff("hci1", "hci0")
            tryCompare(Bluetooth, "primaryAdapterOff", "hci1")
            compare(BluetoothText.statusText("pair", "unavailable", "device"), "hci1 is off. Bluetooth uses hci0.")
            clearToasts()
            Bluetooth.startControllerPairing()
            tryVerify(() => toastTexts().includes("hci1 is off"), 2000)
            compare(toastDetail("hci1 is off"), "Bluetooth uses hci0.")
            Bluetooth.mockReset()
            tryCompare(Bluetooth, "primaryAdapterOff", "")
            compare(BluetoothText.statusText("pair", "unavailable", "device"), "Bluetooth is off.")
        }

        // T-334: forgetting one of two like pads leaves the other: its row stays (and loses the suffix,
        // nobody shares its name now) and focus lands on a row that exists.
        function test_forget_one_keeps_the_other_row() {
            Bluetooth.mockTwoPads()
            tryVerify(() => Bluetooth.devices.length === 5, 2000)
            openBluetoothPane()
            const a = "AA:00:00:00:00:04"
            const b = "AA:00:00:00:00:05"
            tryVerify(() => find("btDev_" + a) !== null && find("btDev_" + b) !== null, 2000)
            forgetViaMenu(a, "Wireless Controller (00:04)")
            tryVerify(() => device(a) === undefined, 2000, "pad A is gone")
            tryVerify(() => find("btDev_" + a) === null, 2000, "its row is gone")
            verify(device(b) !== undefined && device(b).paired && device(b).connected, "pad B is as it was")
            tryVerify(() => find("btDev_" + b) !== null, 2000, "its row stays")
            tryCompare(find("btDev_" + b), "label", "Wireless Controller")
            compare(find("btDev_" + b).Accessible.name, "Wireless Controller, PlayStation controller, Connected · Battery 55%")
            tryVerify(() => find("btDev_" + b).activeFocus, 2000, "focus moves to the next row, which is pad B's")
            verify(find("paneBluetooth").activeFocus)
            // The other way round: the second pad is forgotten, the first stays.
            forgetViaMenu(b, "Wireless Controller")
            tryVerify(() => device(b) === undefined, 2000)
            tryVerify(() => find("btDev_bt-soundbar").activeFocus, 2000, "focus moves up from the last row")
            verify(find("paneBluetooth").activeFocus)
        }

        function test_low_battery_toast_once_per_crossing() {
            // The soundbar stands for any connected device that is not a controller; controllers
            // are reported by Batteries (UPower), see tst_battery.qml.
            Bluetooth.mockSetBattery("bt-soundbar", 20)
            tryVerify(() => device("bt-soundbar").battery === 20)
            compare(lowSpy.count, 0, "above the limit")
            Bluetooth.mockSetBattery("bt-soundbar", 16)
            tryVerify(() => device("bt-soundbar").battery === 16)
            compare(lowSpy.count, 0, "16 % is not low")
            Bluetooth.mockSetBattery("bt-soundbar", 15)   // exactly the limit: low, like the status cluster's alert
            tryCompare(lowSpy, "count", 1)
            tryVerify(() => toastTexts().includes("Soundbar battery low"), 2000)
            Bluetooth.mockSetBattery("bt-soundbar", 14)
            Bluetooth.mockSetBattery("bt-soundbar", 12)
            tryVerify(() => device("bt-soundbar").battery === 12)
            Bluetooth.mockSetBattery("bt-soundbar", 9)
            tryVerify(() => device("bt-soundbar").battery === 9)
            compare(lowSpy.count, 1, "still low: no second toast")
            compare(toastTexts().filter(t => t.includes("battery low")).length, 1)
            Bluetooth.mockSetBattery("bt-soundbar", 40)  // recharged ...
            tryVerify(() => device("bt-soundbar").battery === 40)
            Bluetooth.mockSetBattery("bt-soundbar", 10)  // ... and low again
            tryCompare(lowSpy, "count", 2)
            // An unconnected or unknown battery never toasts.
            Bluetooth.mockSetBattery("bt-pad-old", 3)
            tryVerify(() => device("bt-pad-old").battery === 3)
            compare(lowSpy.count, 2)
            // A controller never toasts here: Batteries owns it.
            Bluetooth.mockSetBattery("bt-pad-main", 5)
            tryVerify(() => device("bt-pad-main").battery === 5)
            compare(lowSpy.count, 2)
        }

        function test_back_leaves_the_pane() {
            openBluetoothPane()
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("categoryList").activeFocus, 2000, "back to the category list")
            tryCompare(tc.shell, "currentPage", "settings")
        }

        function test_an_older_reply_arriving_late_is_dropped() {
            // Powered, three devices. Ask again (the replies, a snapshot of that, are held back),
            // then Bluetooth is switched off: the late replies must not power it on again or bring
            // the devices back. The state and the list are two kinds of reply.
            Bluetooth.mockRefreshDelayed(150)
            compare(Bluetooth.mockPendingReplies(), 1)
            Bluetooth.setPowered(false)
            tryCompare(Bluetooth, "powered", false)
            tryVerify(() => Bluetooth.devices.length === 0)
            tryVerify(() => Bluetooth.mockPendingReplies() === 0)
            compare(Bluetooth.powered, false, "the late powered state was dropped")
            compare(Bluetooth.devices.length, 0, "the late device list was dropped")
        }

        // ---- T-203: the controller pairing window ----

        function test_pair_a_new_controller_row_opens_the_guided_screen_and_its_window() {
            Bluetooth.mockPairingScript("wait")
            openBluetoothPane()
            goTo("rowBtPairController")
            compare(find("rowBtPairController").label, "Pair a new controller")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("controllerOnboarding").shown, 2000)
            tryCompare(Bluetooth, "controllerPairing", "open")
            compare(Bluetooth.mockPairingStarts(), 1)
            tryVerify(() => find("onbChip_playstation").activeFocus, 2000, "focus is in the screen, on the first family")
            tryVerify(() => host.answers.some(a => a.op === "controller-pairing" && a.status === "ok"))
            compare(toastTexts().length, 0, "no error shown")
            keyClick(Qt.Key_Escape)                      // B closes the screen and the window
            tryVerify(() => !find("controllerOnboarding").shown, 2000)
            tryCompare(Bluetooth, "controllerPairing", "idle")
            tryVerify(() => find("rowBtPairController").activeFocus, 2000, "focus is back on the row")
        }

        function test_a_controller_that_pairs_in_the_window_is_listed() {
            Bluetooth.mockPairingScript("success")
            openBluetoothPane()
            goTo("rowBtPairController")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("onbRow_bt-pad-new") !== null, 3000, "the pad shows in the screen's list")
            tryCompare(find("onbRowState_bt-pad-new"), "text", "Connected, remembered · A: try its buttons")
            tryVerify(() => device("bt-pad-new") !== undefined && device("bt-pad-new").paired, 2000)
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("btDev_bt-pad-new") !== null, 2000, "the pad is a row of the pane")
            tryVerify(() => find("rowBtPairController").activeFocus, 2000, "focus is back on the row")
            compare(toastTexts().length, 0)
        }

        function test_a_timed_out_window_says_so_and_can_be_opened_again() {
            Bluetooth.mockPairingScript("timeout")
            openBluetoothPane()
            goTo("rowBtPairController")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("onboardingSearchAgain").visible, 3000)
            keyClick(Qt.Key_Return)                      // again (focus is on a family chip)
            tryVerify(() => Bluetooth.mockPairingStarts() === 2)
            tryVerify(() => find("onboardingSearchAgain").visible, 3000)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("controllerOnboarding").shown, 2000)
        }

        function test_a_rejected_device_is_toasted_and_the_window_stays_open() {
            Bluetooth.mockPairingScript("rejected")
            openBluetoothPane()
            goTo("rowBtPairController")
            keyClick(Qt.Key_Return)
            tryVerify(() => toastTexts().indexOf("Another device tried to pair and was turned away") >= 0, 3000)
            tryVerify(() => find("onboardingHintIgnored").visible, 2000, "and the screen says so")
            compare(Bluetooth.controllerPairing, "open")
        }

        function test_leaving_the_pane_closes_the_window() {
            Bluetooth.mockPairingScript("wait")
            openBluetoothPane()
            goTo("rowBtPairController")
            keyClick(Qt.Key_Return)
            tryCompare(Bluetooth, "controllerPairing", "open")
            tryVerify(() => find("controllerOnboarding").shown)
            // The pane goes away under the open screen without B (another category is selected from
            // code, as a stray event could): the screen and the window must go with it. The pane is
            // only hidden, not destroyed, so nothing else would close them.
            find("categoryList").currentIndex = find("page_settings").categories.findIndex(c => c.key === "network")
            tryVerify(() => !find("paneBluetooth").visible, 3000, "the pane is hidden")
            tryVerify(() => !find("controllerOnboarding").shown, 2000, "the screen closed with it")
            tryCompare(Bluetooth, "controllerPairing", "idle")
        }

        function test_B_closes_the_screen_and_the_window_and_the_pane_stays() {
            Bluetooth.mockPairingScript("wait")
            openBluetoothPane()
            goTo("rowBtPairController")
            keyClick(Qt.Key_Return)
            tryCompare(Bluetooth, "controllerPairing", "open")
            keyClick(Qt.Key_Escape)
            tryCompare(Bluetooth, "controllerPairing", "idle")
            tryVerify(() => find("rowBtPairController").activeFocus, 2000)
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("categoryList").activeFocus, 2000)
            keyClick(Qt.Key_Up)                           // Network: the Bluetooth pane is hidden
            tryVerify(() => !find("paneBluetooth").visible, 2000)
            tryCompare(Bluetooth, "controllerPairing", "idle")
        }

        // A name a device chose is text, never markup (T-260): in the toast and in the pane's rows.
        function test_a_pad_named_with_markup_is_shown_as_it_is() {
            Bluetooth.mockGamepad(true, "usb-7", "<b>x</b>", "", "usb")
            tryVerify(() => toastTexts().some(t => t.startsWith("<b>x</b> connected")), 4000)
            tryVerify(() => find("toastText") !== null, 2000)
            compare(find("toastText").textFormat, Text.PlainText)
            Bluetooth.mockSetName("bt-pad-old", "<font size=7>big</font>")
            openBluetoothPane()
            tryVerify(() => find("btDev_bt-pad-old") !== null)
            tryCompare(findChild(find("btDev_bt-pad-old"), "label"), "textFormat", Text.PlainText)
            compare(find("btDev_bt-pad-old").label, "<font size=7>big</font>")
        }

        // T-260: the Shell hosts the toasts and tells them about every key, so "disconnected" is for a pad in use.
        function test_the_shell_announces_a_pad_and_its_departure_after_use() {
            Bluetooth.mockGamepad(true, "usb-1", "Wireless Controller", "playstation", "usb")
            tryVerify(() => toastTexts().some(t => t.startsWith("PlayStation controller connected")), 4000)
            keyClick(Qt.Key_Down)                         // somebody used the console
            Bluetooth.mockGamepad(false, "usb-1", "Wireless Controller", "playstation", "usb")
            tryVerify(() => toastTexts().includes("PlayStation controller disconnected"), 4000)
        }

        function test_the_window_statuses() {
            const seen = new Set()
            const run = (id, call) => runCommand(seen, "controller-pairing", id, call)
            compare(run("start", () => Bluetooth.startControllerPairing()), "ok")
            tryCompare(Bluetooth, "controllerPairing", "open")
            compare(run("start", () => Bluetooth.startControllerPairing()), "busy")
            compare(run("stop", () => Bluetooth.stopControllerPairing()), "ok")
            tryCompare(Bluetooth, "controllerPairing", "idle")
            compare(run("stop", () => Bluetooth.stopControllerPairing()), "ok")
            Bluetooth.setPowered(false)
            tryCompare(Bluetooth, "powered", false)
            compare(run("start", () => Bluetooth.startControllerPairing()), "unavailable")
            verify(seen.has("ok") && seen.has("busy") && seen.has("unavailable"))
            compare(seen.size, 3, "no status outside the contract")
        }

        // T-199: the icon of every kind and controller family, in the pane and in toasts.
        function rowIcon(id) {
            const row = find("btDev_" + id)
            return row ? findChild(row, "rowIcon") : null
        }

        function chipGlyph(id) {
            const chip = find("batteryChip_" + id)
            return chip ? findChild(chip, "batteryKindIcon").name : ""
        }

        // T-260 (owner bug, Dell 0.0.50): the same device had a different glyph in the status cluster
        // than in Settings. One table (DeviceIcons) now serves the chip, the pane's rows (the paired
        // list), the toasts and the pairing screens; this walks every kind and family through all of
        // them. A family-less Batteries record would give the generic pad here and fail the first row.
        function test_one_glyph_per_device_everywhere() {
            const table = [
                // [kind, family, id, glyph, model]: the model (RUY-491) is what the service names; the gallery's
                // pads all have one, and the glyph is the model's silhouette.
                ["controller", "playstation", "bt-gallery-ps", "pad_dualsense", "dualsense"],
                ["controller", "xbox", "bt-gallery-xbox", "pad_xbox_series", "xbox_series"],
                ["controller", "nintendo", "bt-gallery-switch", "pad_switch_pro", "switch_pro"],
                ["controller", "generic", "bt-gallery-8bitdo", "pad_8bitdo_pro2", "8bitdo_pro2"],
                ["controller", "generic", "bt-gallery-pad", "sports_esports", ""],
                ["headset", "", "bt-gallery-headset", "headphones", ""],
                ["speaker", "", "bt-gallery-speaker", "speaker", ""],
                ["keyboard", "", "bt-gallery-keyboard", "keyboard", ""],
                ["mouse", "", "bt-gallery-mouse", "mouse", ""],
            ]
            Bluetooth.mockPopulate()
            tryVerify(() => device("bt-gallery-8bitdo") !== undefined, 2000)
            openBluetoothPane()
            for (let i = 0; i < table.length; ++i) {
                const [kind, family, id, glyph, model] = table[i]
                compare(DeviceIcons.iconFor(kind, family, model), glyph, "the table: " + id)
                // the paired list in Settings
                tryVerify(() => rowIcon(id) !== null, 2000, id + " has a row")
                compare(rowIcon(id).name, glyph, "pane row of " + id)
                // the chip in the status cluster, for a Batteries record of the same kind and family
                const bat = "bat-" + i
                Batteries.mockClear()
                Batteries.mockSet(bat, 50, "discharging", kind, "Device " + i, family, "", model)
                tryVerify(() => chipGlyph(bat) === glyph, 2000, "chip of " + id + ": " + chipGlyph(bat))
                // the low-battery toast (controllers: Batteries; the other kinds: Bluetooth)
                clearToasts()
                if (kind === "controller")
                    Batteries.mockSet(bat, 10, "discharging", kind, "Device " + i, family, "", model)
                else
                    Bluetooth.mockSetBattery(id, 10)
                tryVerify(() => Notifications.model.count === 1 && Notifications.model.get(0).iconName === glyph, 3000,
                          "low-battery toast of " + id)
                // the connected toast and the pad's glyph there (controllers)
                if (kind === "controller") {
                    clearToasts()
                    Bluetooth.mockGamepad(true, id, "Pad", family, "bluetooth", model)
                    tryVerify(() => Notifications.model.count === 1 && Notifications.model.get(0).iconName === glyph, 4000,
                              "connected toast of " + id)
                }
            }
            Batteries.mockReset()
        }

        function test_every_kind_and_family_has_its_icon_in_the_pane() {
            Bluetooth.mockPopulate()
            tryVerify(() => device("bt-gallery-gizmo") !== undefined, 2000)
            openBluetoothPane()
            const expected = [
                ["bt-gallery-ps", "pad_dualsense", "PlayStation controller"],
                ["bt-gallery-xbox", "pad_xbox_series", "Xbox controller"],
                ["bt-gallery-switch", "pad_switch_pro", "Nintendo controller"],
                ["bt-gallery-pad", "sports_esports", "Controller"],
                ["bt-gallery-headset", "headphones", "Headset"],
                ["bt-gallery-speaker", "speaker", "Speaker"],
                ["bt-gallery-keyboard", "keyboard", "Keyboard"],
                ["bt-gallery-mouse", "mouse", "Mouse"],
                ["bt-gallery-phone", "smartphone", "Phone"],
                ["bt-gallery-other", "bluetooth", "Bluetooth device"],
                ["bt-gallery-gizmo", "bluetooth", "Bluetooth device"],   // a kind no shell knows: the generic glyph
                ["bt-soundbar", "speaker", "Speaker"],                   // the service's word for a sound bar
                ["bt-pad-main", "sports_esports", "Controller"],         // no family told: the generic gamepad
            ]
            for (const [id, icon, word] of expected) {
                tryVerify(() => rowIcon(id) !== null, 2000, id + " has an icon")
                compare(rowIcon(id).name, icon, id)
                verify(rowIcon(id).visible, id + " draws it")
                verify(rowIcon(id).known, id + " is a glyph the font has")
                const row = find("btDev_" + id)
                verify(row.Accessible.name.startsWith(row.label + ", " + word + ", "),
                       id + " is named: " + row.Accessible.name)
            }
            // The state still follows the kind in the name.
            compare(find("btDev_bt-gallery-ps").Accessible.name, "DualSense, PlayStation controller, Connected")
        }

        function test_rows_of_the_other_panes_have_no_icon() {
            openBluetoothPane()
            compare(find("rowBtAdd").hasIcon, false)
            compare(find("rowBtPower").hasIcon, false)
        }

        function test_a_device_toast_carries_the_devices_icon() {
            Bluetooth.mockPopulate()
            tryVerify(() => device("bt-gallery-headset") !== undefined, 2000)
            Bluetooth.mockSetBattery("bt-gallery-headset", 12)
            tryCompare(lowSpy, "count", 1)
            compare(lowSpy.signalArguments[0][3], "headset", "the signal says what the device is")
            compare(lowSpy.signalArguments[0][4], "", "and its family")
            tryVerify(() => toastTexts().includes("WH-1000XM4 battery low"), 2000)
            compare(toastDetail("WH-1000XM4 battery low"), "12% left")
            tryVerify(() => find("toastIcon") !== null && find("toastIcon").visible, 2000)
            compare(find("toastIcon").name, "headphones")
            compare(Notifications.model.get(0).iconName, "headphones")
        }

        function test_a_toast_without_an_icon_name_shows_its_text_glyph() {
            Notifications.show("Plain", "info", "i")
            tryVerify(() => Notifications.model.count === 1)
            compare(Notifications.model.get(0).iconName, "")
            tryVerify(() => find("toastIcon") !== null)
            compare(find("toastIcon").visible, false)
        }

        // ---- RUY-1176: a paired device's Options menu (02 section 1.7: several actions, none main; A opens it) ----

        // One Bluetooth pad that Devices1 knows too (one gamepad, one paired device): ControllerPads matches them, so
        // the device has a controller page to open.
        readonly property string matchedPad: "bluetooth-054c-0ce6-aa0000000004"
        function addMatchedPad() {
            Input.mockResetDevices()
            Bluetooth.mockTwoPads()
            tryVerify(() => Bluetooth.devices.length === 5, 2000)
            Bluetooth.disconnectDevice("AA:00:00:00:00:05")      // the second like pad would make the match ambiguous
            tryVerify(() => !Bluetooth.gamepads.some(g => g.id === "AA:00:00:00:00:05"))
            Bluetooth.mockGamepad(true, "AA:00:00:00:00:04", "Wireless Controller", "playstation", "bluetooth")
            Input.mockAddDevice({ id: tc.matchedPad, name: "Wireless Controller", family: "playstation", model: "dualsense", connection: "bluetooth" })
            tryVerify(() => ControllerPads.controllers().some(p => p.id === tc.matchedPad && p.btId !== ""), 2000)
            tryVerify(() => find("whosPlaying").shown, 3000, "the new pad asks who plays")
            keyClick(Qt.Key_Escape)                      // Not now
            tryVerify(() => !find("whosPlaying").shown, 3000)
            tryVerify(() => find("paneBluetooth").activeFocus, 2000, "the pane has its focus back")
        }

        function iconsOf(rows) { return rows.map(r => r.icon).join(" ") }

        // The rows per condition, in order, with the glyphs and the divider before the destructive one.
        function test_a_paired_devices_menu_has_the_rows_of_its_conditions() {
            openBluetoothPane()
            // a controller that is off (not matched to a pad): Connect, Rename…, Forget…
            openDeviceMenu("bt-pad-old")
            compare(menuRowIds(), ["connect", "rename", "forget"])
            compare(menu().rows.map(r => r.label), ["Connect", "Rename…", "Forget…"])
            compare(iconsOf(menu().rows), "link edit delete")
            compare(menu().rows.map(r => r.divider === true), [false, false, true], "a divider before Forget…")
            compare(menu().current, 0)
            compare(menu().title, "Retro Pad")
            compare(menu().note, "", "a bonded device has no note")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !menu().shown, 2000)
            // a controller that is connected, no pad of Input1 for it: Disconnect first
            openDeviceMenu("bt-pad-main")
            compare(menuRowIds(), ["disconnect", "rename", "forget"])
            compare(iconsOf(menu().rows), "link_off edit delete")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !menu().shown, 2000)
            // a speaker: no pad, no Rename…
            openDeviceMenu("bt-soundbar")
            compare(menuRowIds(), ["disconnect", "forget"])
            keyClick(Qt.Key_Escape)
            tryVerify(() => !menu().shown, 2000)
            // not bonded: Pair again first and focused, and the note says what the device must do
            Bluetooth.mockSetBonded("bt-pad-old", false)
            tryCompare(find("btDev_bt-pad-old"), "value", "Not fully paired")
            openDeviceMenu("bt-pad-old")
            compare(menuRowIds(), ["repair", "connect", "rename", "forget"])
            compare(iconsOf(menu().rows), "link link edit delete")
            compare(menu().current, 0)
            compare(menu().rows[0].label, "Pair again")
            verify(menu().note.length > 0)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !menu().shown, 2000)
            // a pad that is connected and matched: Controller settings after Disconnect
            addMatchedPad()
            tryVerify(() => find("btDev_AA:00:00:00:00:04") !== null, 2000)
            openDeviceMenu("AA:00:00:00:00:04")
            compare(menuRowIds(), ["disconnect", "settings", "rename", "forget"])
            compare(iconsOf(menu().rows), "link_off settings edit delete")
            compare(menu().title, "Wireless Controller")
        }

        // Controller settings opens that pad's page (Settings > Controllers does the same on its row).
        function test_controller_settings_opens_the_pads_page() {
            openBluetoothPane()
            addMatchedPad()
            tryVerify(() => find("btDev_AA:00:00:00:00:04") !== null, 2000)
            optionOf("AA:00:00:00:00:04", "settings")
            tryCompare(tc.shell, "currentPage", "controller")
            compare(find("page_controller").padId, tc.matchedPad)
        }

        // RUY-1230: a device that leaves while its controller page covers Settings: Back lands on the row now at its
        // place (the pane's `focus` row is gone, so SettingsPane has to take the place from before the page opened).
        function test_a_device_that_leaves_while_its_page_covers_settings_hands_the_focus_to_a_neighbour() {
            openBluetoothPane()
            addMatchedPad()
            tryVerify(() => find("btDev_AA:00:00:00:00:04") !== null, 2000)
            const names = find("paneBluetooth").focusableRows().map(r => r.objectName)
            const at = names.indexOf("btDev_AA:00:00:00:00:04")
            verify(at > 0 && at < names.length - 1, "the pad's row is between others: " + names.join(","))
            optionOf("AA:00:00:00:00:04", "settings")
            tryCompare(tc.shell, "currentPage", "controller")
            Bluetooth.forget("AA:00:00:00:00:04")
            tryVerify(() => find("btDev_AA:00:00:00:00:04") === null, 2000, "the row is gone")
            tryVerify(() => find(names[at + 1]).focus, 2000, "the row now at its place holds the pane's focus while the page covers it")
            compare(tc.shell.currentPage, "controller")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "settings")
            tryVerify(() => find(names[at + 1]).activeFocus, 2000, "the row now at its place, not the first row")
        }

        // Pair again, Connect, Disconnect, Rename… and Forget… run what the loose rows ran: each on the mock.
        function test_each_row_runs_its_action_on_the_mock() {
            openBluetoothPane()
            optionOf("bt-pad-old", "connect")
            tryVerify(() => device("bt-pad-old").connected, 2000, "Connect")
            optionOf("bt-pad-old", "disconnect")
            tryVerify(() => !device("bt-pad-old").connected, 2000, "Disconnect")
            optionOf("bt-pad-old", "rename")
            tryVerify(() => find("btRenameEntry").shown, 2000, "Rename… opens the keyboard on the alias")
            compare(find("btRenameEntry").text, "Retro Pad")
            find("btRenameEntry").close()
            tryVerify(() => !find("btRenameEntry").shown, 2000)
            optionOf("bt-pad-old", "forget")
            tryVerify(() => find("btForgetConfirm").shown, 2000, "Forget… asks first")
            verify(device("bt-pad-old") !== undefined, "nothing forgotten before the answer")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("btForgetConfirm").shown, 2000)
            Bluetooth.mockSetBonded("bt-pad-old", false)
            tryCompare(find("btDev_bt-pad-old"), "value", "Not fully paired")
            host.answers = []
            optionOf("bt-pad-old", "repair")
            tryVerify(() => device("bt-pad-old") !== undefined && device("bt-pad-old").paired && device("bt-pad-old").bonded, 3000, "Pair again")
            verify(host.answers.some(a => a.op === "forget" && a.id === "bt-pad-old"), "it forgot first")
        }

        // An unpaired device has one action: A pairs it, and there is no menu.
        function test_an_unpaired_device_pairs_on_a_with_no_menu() {
            openBluetoothPane()
            scan()
            goTo("btDev_bt-buds")
            compare(find("btDev_bt-buds").hasOptions, false)
            compare(find("btDev_bt-buds").acceptOpensOptions, false)
            compare(find("paneBluetooth").hints.map(h => h.text).join("|"), "Select|Back", "the hint says Select, not Options")
            keyClick(Qt.Key_Return)
            tryVerify(() => device("bt-buds").paired, 2000, "A pairs it")
            compare(Bluetooth.mockPairCalls(), 1)
            compare(menu().shown, false, "no menu opened")
            tryVerify(() => find("btDev_bt-buds").activeFocus, 2000, "focus stays on the row")
        }

        // A paired device says "A Options" (A opens the menu on press, no hold, no ring).
        function test_a_paired_device_says_a_options() {
            openBluetoothPane()
            goTo("btDev_bt-pad-main")
            compare(find("paneBluetooth").hints.map(h => (h.action ?? h.actions.join("_")) + " " + h.text).join("|"), "accept Options|back Back")
            compare(find("btDev_bt-pad-main").acceptOpensOptions, true)
            keyPress(Qt.Key_Return)
            tryVerify(() => menu().shown, 2000, "A opens it on the press, without waiting for a hold")
            keyRelease(Qt.Key_Return)
            verify(menu().shown, "its release does not close it or choose a row")
            compare(menu().current, 0)
            compare(findChild(find("btDev_bt-pad-main"), "rowHoldRing"), null, "no Hold ring where A opens the menu")
        }

        // The options button (Start) opens the same menu.
        function test_start_opens_the_menu_too() {
            openBluetoothPane()
            goTo("btDev_bt-soundbar")
            keyClick(Qt.Key_Menu)
            tryVerify(() => menu().shown, 2000)
            compare(menu().title, "Soundbar")
        }

        // While the menu is open the row is the anchor (selectedFill, DemiBold, no ring); Back closes it with the focus on the row.
        function test_the_anchor_look_and_back_to_the_row() {
            openBluetoothPane()
            goTo("btDev_bt-pad-main")
            const row = find("btDev_bt-pad-main")
            const fill = findChild(row, "rowFill")
            compare(row.anchored, false)
            compare(findChild(row, "label").font.weight, Font.Normal)
            keyClick(Qt.Key_Return)
            tryVerify(() => menu().shown, 2000)
            compare(row.anchored, true)
            tryCompare(fill, "color", Theme.selectedFill)
            compare(findChild(row, "label").font.weight, Theme.weightDemiBold)
            verify(!row.activeFocus, "the menu has the focus: one ring on screen")
            compare(fill.border.width, 0, "no focus ring on the row")
            compare(menu().placedSide, "edge", "a row's menu sits at the right screen edge")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !menu().shown, 2000)
            tryVerify(() => row.activeFocus, 2000, "Back: the focus is on the row")
            tryCompare(row, "anchored", false)
            compare(findChild(row, "label").font.weight, Font.Normal)
            tryCompare(tc.shell, "currentPage", "settings")
        }

        // The device leaves while its menu is open (forgotten from elsewhere): the menu closes and the pane puts
        // the focus on the row now at its place, else the last one.
        function test_the_device_going_away_closes_its_menu() {
            openBluetoothPane()
            openDeviceMenu("bt-pad-old")
            Bluetooth.forget("bt-pad-old")
            tryVerify(() => !menu().shown, 2000, "the menu closed")
            tryVerify(() => device("bt-pad-old") === undefined, 2000)
            tryVerify(() => find("btDev_bt-soundbar") !== null && find("btDev_bt-soundbar").activeFocus, 2000, "focus: the row now at its place")
            verify(find("paneBluetooth").activeFocus)
            openDeviceMenu("bt-soundbar")
            Bluetooth.forget("bt-soundbar")
            tryVerify(() => !menu().shown, 2000)
            tryVerify(() => find("btDev_bt-pad-main").activeFocus, 2000, "focus: the last row, up from the one that went")
            // Bluetooth switched off under an open menu
            openDeviceMenu("bt-pad-main")
            Bluetooth.setPowered(false)
            tryVerify(() => !menu().shown, 2000, "the list empties: the menu closes")
            tryVerify(() => find("rowBtPower").activeFocus, 2000, "focus: the power switch, the one row left")
        }

        // The device's state changes while the menu is open: its rows follow, the focus stays on the same action.
        function test_the_rows_follow_the_device_while_it_is_open() {
            openBluetoothPane()
            openDeviceMenu("bt-pad-old")
            compare(menuRowIds(), ["connect", "rename", "forget"])
            keyClick(Qt.Key_Down)
            compare(menu().rows[menu().current].id, "rename")
            Bluetooth.connectDevice("bt-pad-old")
            tryVerify(() => menuRowIds()[0] === "disconnect", 2000, "Connect became Disconnect")
            compare(menu().rows[menu().current].id, "rename", "the focus stays on Rename…")
            Bluetooth.mockSetBonded("bt-pad-old", false)
            tryVerify(() => menuRowIds()[0] === "repair", 2000, "Pair again appeared")
            compare(menu().rows[menu().current].id, "rename")
            verify(menu().note.length > 0)
        }

        // No device has loose rows under it any more.
        function test_no_loose_per_device_rows_remain() {
            Bluetooth.mockPopulate()
            tryVerify(() => device("bt-gallery-keyboard") !== undefined, 2000)
            Bluetooth.mockSetBonded("bt-pad-old", false)
            openBluetoothPane()
            tryVerify(() => find("btDev_bt-pad-old") !== null, 2000)
            const pane = find("paneBluetooth")
            const rows = pane.focusableRows().map(r => r.objectName)
            verify(rows.length > 0)
            verify(rows.every(n => n === "rowBtPower" || n === "rowBtAdd" || n === "rowBtPairController" || n.startsWith("btDev_")),
                   "only the page's rows and one row per device: " + rows)
            for (const id of Bluetooth.devices.map(d => d.id)) {
                for (const prefix of ["btRepair_", "btRename_", "btForget_"])
                    compare(find(prefix + id), null, prefix + id)
            }
        }

        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            openBluetoothPane()
            goTo("rowBtPairController")
            keyClick(Qt.Key_Return)
            tryCompare(Bluetooth, "controllerPairing", "open")
            Bluetooth.mockReveal("bt-flaky")
            tryVerify(() => find("onbRow_bt-flaky") !== null, 2000)
            wait(800)
            grabImage(tc.shell).save(shotsDir + "/26b-settings-bluetooth-pair-controller.png")
            keyClick(Qt.Key_Escape)
            tryCompare(Bluetooth, "controllerPairing", "idle")
            scan()
            scan()
            goTo("btDev_bt-pad-new")
            keyClick(Qt.Key_Return)
            tryCompare(find("btDev_bt-pad-new"), "value", "Connected · Battery 64%")
            goTo("btDev_bt-buds")
            wait(800)
            grabImage(tc.shell).save(shotsDir + "/26-settings-bluetooth.png")
        }

        // RUY-1176: the pane with a paired device's menu open, as the player has it ("default": a connected pad that
        // has a page; "not bonded": Pair again first, its note and the value in warningText), in both languages at both sizes.
        function menuShot(dir, state, lang, w, h) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            host.width = w
            host.height = h
            DeviceSettings.language = lang
            const id = state === "bonded" ? "AA:00:00:00:00:04" : "bt-pad-old"
            if (state === "bonded") {
                openBluetoothPane()
                addMatchedPad()
            } else {
                Bluetooth.mockSetBonded("bt-pad-old", false)
                openBluetoothPane()
                tryVerify(() => find("btDev_bt-pad-old") !== null && find("btDev_bt-pad-old").bonded === false, 2000)
            }
            tryVerify(() => find("btDev_" + id) !== null, 2000)
            openDeviceMenu(id)
            wait(600)
            grabImage(tc.shell)                          // the first grab of a window makes it lay the pane out
            wait(600)
            grabImage(tc.shell).save(dir + "bt-options-" + state + "-" + lang + (h === 720 ? "-720p" : "") + ".png")
        }
        // The row that needs attention, menu closed: "Not fully paired" in warningText (the menu covers the value).
        function test_zz_not_fully_paired_row_shot() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            host.width = 1920
            host.height = 1080
            Bluetooth.mockSetBonded("bt-pad-old", false)
            openBluetoothPane()
            tryCompare(find("btDev_bt-pad-old"), "value", "Not fully paired")
            goTo("btDev_bt-pad-old")
            wait(600)
            grabImage(tc.shell)                          // the first grab of a window makes it lay the pane out
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/bt-not-fully-paired-row.png")
        }
        function test_zz_menu_shot_default_en() { menuShot(shotsDir + "/", "bonded", "en", 1920, 1080) }
        function test_zz_menu_shot_default_tr_720p() { menuShot(shotsDir + "/", "bonded", "tr", 1280, 720) }
        function test_zz_menu_shot_default_en_720p() { menuShot(shotsDir + "/", "bonded", "en", 1280, 720) }
        function test_zz_menu_shot_default_tr() { menuShot(shotsDir + "/", "bonded", "tr", 1920, 1080) }
        function test_zz_menu_shot_not_bonded_en() { menuShot(shotsDir + "/", "not-bonded", "en", 1920, 1080) }
        function test_zz_menu_shot_not_bonded_tr_720p() { menuShot(shotsDir + "/", "not-bonded", "tr", 1280, 720) }
        function test_zz_menu_shot_not_bonded_en_720p() { menuShot(shotsDir + "/", "not-bonded", "en", 1280, 720) }
        function test_zz_menu_shot_not_bonded_tr() { menuShot(shotsDir + "/", "not-bonded", "tr", 1920, 1080) }

        function test_zz_keyboard_confirmation_screenshot() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            scanForKeyboard()
            keyClick(Qt.Key_Return)
            tryVerify(() => find("btKeyboardConfirm").shown, 2000)
            wait(600)
            grabImage(tc.shell)                          // the first grab of a window makes it lay the pane out
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/bt-keyboard-confirm.png")
        }

        // T-199: the pane with a device of every kind and family, and a toast that names a device.
        function test_zz_device_icon_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            Bluetooth.mockPopulate()
            tryVerify(() => device("bt-gallery-gizmo") !== undefined, 2000)
            openBluetoothPane()
            goTo("btDev_bt-gallery-ps")
            wait(600)
            grabImage(tc.shell)                          // the first grab of a window makes it lay the pane out
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/bt-icons-1-controllers.png")
            goTo("btDev_bt-gallery-mouse")
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/bt-icons-2-others.png")
            Bluetooth.mockSetBattery("bt-gallery-headset", 12)
            tryVerify(() => Notifications.model.count === 1, 2000)
            grabImage(tc.shell)                          // a real window lays the toast list out on its next frame
            tryVerify(() => find("toastIcon") !== null && find("toastIcon").visible, 2000)
            wait(800)
            grabImage(tc.shell).save(shotsDir + "/bt-icons-3-toast.png")
        }
    }
}
