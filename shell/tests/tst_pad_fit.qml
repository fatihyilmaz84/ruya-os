import QtQuick
import QtTest
import RuyaShell

// The PIN pad and the on-screen keyboard at every UI size (04 §5.15, RUY-2126): title, keys and message lie
// between the top safe edge and the hint bar, the keyboard also inside the screen width less 96 u; at 100 %
// nothing is scaled or moved. Both are hosted as their users host them: filling the screen, the hint bar in
// the safe area's foot. Only `u` changes with the UI size, so a case sets it directly.
Item {
    id: host
    width: 1920
    height: 1080

    readonly property string dualSense: "bluetooth-054c-0ce6-3f2a9c41d0b7"
    readonly property string longName: "Wilhelmina Alexandra Oosterhuis"       // 31 characters

    component Screen: Rectangle {
        id: screen
        property real uiSize: 1
        readonly property real u: height / 1080 * uiSize
        property alias hints: hintBar.hints
        color: Theme.background
        HintBar {
            id: hintBar
            x: screen.width * Theme.safeArea
            y: screen.height * (1 - Theme.safeArea) - height
            z: 1
            u: screen.u
        }
    }
    Component {
        id: pinScreen
        Screen {
            id: pinRoot
            property alias part: pinPad
            hints: pinPad.modalHints
            PinPad { id: pinPad; anchors.fill: parent; u: pinRoot.u }
        }
    }
    Component {
        id: entryScreen
        Screen {
            id: entryRoot
            property alias part: textEntry
            hints: textEntry.entryHints
            TextEntry { id: textEntry; anchors.fill: parent; u: entryRoot.u }
        }
    }

    TestCase {
        id: tc
        name: "PadFit"
        when: windowShown

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.language = "en"
            DeviceSettings.overscan = 0.05
            Input.mockResetDevices()
            tryVerify(() => Input.devices.length === 3, 2000)
        }

        function cleanup() {
            DeviceSettings.language = "en"
            DeviceSettings.overscan = 0.05
        }

        function sizes() {
            const rows = []
            for (const h of [1080, 720])
                for (const size of [100, 125, 150, 200])
                    rows.push({ tag: h + "p, " + size + " %", h: h, size: size })
            return rows
        }

        function screenOf(component, h, size) {
            const screen = createTemporaryObject(component, host, { width: h * 16 / 9, height: h, uiSize: size / 100 })
            verify(screen)
            return screen
        }

        // `item` lies inside the band and 48 u from each side (a pixel of rounding at most).
        function checkInside(screen, item, what) {
            const u = screen.u
            const at = item.mapToItem(screen, 0, 0, item.width, item.height)
            const top = screen.height * Theme.safeArea
            const bottom = screen.height * (1 - Theme.safeArea) - (Theme.glyphSize + Theme.spaceM) * u
            verify(at.y >= top - 1, what + " starts at " + at.y + ", the band at " + top)
            verify(at.y + at.height <= bottom + 1, what + " ends at " + (at.y + at.height) + ", the band at " + bottom)
            verify(at.x >= 48 * u - 1 && at.x + at.width <= screen.width - 48 * u + 1, what + " from " + at.x + ", " + at.width + " wide")
        }

        // The pad with everything it can show: the pad line, a long name and the lockout's sentence.
        function openPad(screen) {
            const pad = screen.part
            pad.verifyPlayer({ id: "p1", name: host.longName }, host.dualSense)
            pad.lockSecs = 30
            tryCompare(pad, "opacity", 1)
            return pad
        }

        function test_pin_pad_data() { return sizes() }
        function test_pin_pad(data) {
            DeviceSettings.language = "tr"
            const screen = screenOf(pinScreen, data.h, data.size)
            const pad = openPad(screen)
            const keys = findChild(pad, "pinKeys")
            const column = keys.parent
            tryVerify(() => column.height > 0 && findChild(pad, "pinPadLine").visible)
            tryVerify(() => Math.abs(column.height - pad.keysHeight) < 1, 1000,
                      "the pad is as high as it says: " + column.height + " vs " + pad.keysHeight)
            for (const name of ["pinPadLine", "pinTitle", "pinDots", "pinMessage", "pinKeys"])
                checkInside(screen, findChild(pad, name), name)
            // Three keys to a row at every size.
            compare(keys.itemAtIndex(2).y, keys.itemAtIndex(0).y)
            verify(keys.itemAtIndex(3).y > keys.itemAtIndex(0).y)
            checkInside(screen, keys.itemAtIndex(11), "the last key")
            if (data.size === 100) {
                compare(pad.fit, 1)
                compare(column.anchors.verticalCenterOffset, 0)
                fuzzyCompare(keys.width, 3 * 140 * screen.u, 0.01)
            } else if (data.size === 200) {
                verify(pad.fit < 1, "it does not fit unscaled")
            }
            // The message's room is reserved: the keys stay where they are when it goes.
            const y = keys.mapToItem(screen, 0, 0).y
            pad.lockSecs = 0
            compare(findChild(pad, "pinMessage").text, "")
            compare(keys.mapToItem(screen, 0, 0).y, y)
        }

        // RUY-2495: at the default safe area the pad is never smaller at 200 % than at 100 % (04 §5.15), also with the pad
        // line of "Who's playing?", and the message reserves one line at these windows.
        function test_the_pad_at_200_is_not_smaller_than_at_100_data() {
            const rows = []
            for (const h of [1080, 720])
                for (const lang of ["en", "tr"])
                    for (const device of [host.dualSense, ""])
                        rows.push({ tag: h + "p, " + lang + (device ? ", pad line" : ""), h: h, lang: lang, device: device })
            return rows
        }
        // The unit the player's pad draws in at this UI size, its message on one reserved line.
        function unitAt(data, size) {
            const screen = screenOf(pinScreen, data.h, size)
            const pad = screen.part
            pad.verifyPlayer({ id: "p1", name: "Player One" }, data.device)
            tryCompare(pad, "opacity", 1)
            compare(pad.messageLines, 1, size + " %")
            return pad.du
        }
        function test_the_pad_at_200_is_not_smaller_than_at_100(data) {
            DeviceSettings.language = data.lang
            const at100 = unitAt(data, 100)
            fuzzyCompare(at100, data.h / 1080, 0.000001, "100 % is not fitted")
            const at200 = unitAt(data, 200)
            verify(at200 >= at100, "at 200 %: " + (at200 / at100) + " of the 100 % size")
        }

        // GridView counts its columns by dividing: at these fitted sizes 3 * w / w fell just under 3 (rows of two keys).
        function test_three_keys_to_a_row_at_any_fit_data() {
            const rows = []
            for (const [h, size] of [[768, 125], [800, 150]])
                for (const line of [false, true])
                    rows.push({ tag: h + "p, " + size + " %" + (line ? ", pad line" : ""), h: h, size: size, line: line })
            return rows
        }
        function test_three_keys_to_a_row_at_any_fit(data) {
            const screen = screenOf(pinScreen, data.h, data.size)
            const pad = screen.part
            if (data.line)
                pad.verifyPlayer({ id: "p1", name: "Ada" }, host.dualSense)
            else
                pad.collect("Enter your PIN", false)
            const keys = findChild(pad, "pinKeys")
            tryVerify(() => keys.activeFocus)
            keys.forceLayout()
            compare(keys.itemAtIndex(2).y, keys.itemAtIndex(0).y)
            verify(keys.itemAtIndex(3).y > keys.itemAtIndex(0).y)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Right)
            compare(keys.currentIndex, 2)
            compare(keys.currentItem.y, keys.itemAtIndex(0).y)
            keyClick(Qt.Key_Left)
            compare(keys.currentIndex, 1)
            keyClick(Qt.Key_Down)
            compare(keys.currentIndex, 4, "the key under it")
        }

        function test_the_band_is_never_negative() {
            compare(Theme.bandFit(0, 1, 800), 1)
            compare(Theme.bandFit(1080, 1, 0), 1)
            compare(Theme.bandFit(50, 1, 800), 0)       // lower than the hint bar and the margins
            compare(Theme.bandShift(0, 1, 800), 0)
        }

        function test_an_empty_name_leaves_no_placeholder() {
            const screen = screenOf(pinScreen, 1080, 100)
            const pad = screen.part
            const title = findChild(pad, "pinTitle")
            pad.open({ id: "p1", name: "" })
            tryCompare(title, "text", "Enter PIN for ")
            compare(title.Accessible.name, "Enter PIN for ")
            pad.close()
            pad.collect("Choose a PIN for %1", false)
            tryCompare(title, "text", "Choose a PIN for ")
        }

        // A safe area larger than the centred pad leaves: it moves up into the band.
        function test_pin_pad_moves_up_for_a_wide_overscan() {
            DeviceSettings.overscan = 0.08
            const screen = screenOf(pinScreen, 1080, 100)
            const pad = openPad(screen)
            const keys = findChild(pad, "pinKeys")
            tryVerify(() => keys.parent.anchors.verticalCenterOffset < 0, 1000, "moved up")
            compare(pad.fit, 1)
            checkInside(screen, keys, "the keys")
            checkInside(screen, findChild(pad, "pinPadLine"), "the pad line")
        }

        function test_collect_cuts_only_the_name_data() { return [{ tag: "100 %", size: 100 }, { tag: "200 %", size: 200 }] }
        function test_collect_cuts_only_the_name(data) {
            DeviceSettings.language = "tr"
            const screen = screenOf(pinScreen, 1080, data.size)
            const pad = screen.part
            const widest = "W".repeat(32)
            pad.collect("%1 için bir PIN seçin", true, widest)
            const title = findChild(pad, "pinTitle")
            tryVerify(() => title.text.indexOf("…") > 0, 1000, "the name is cut: " + title.text)
            verify(title.text.endsWith(" için bir PIN seçin"), title.text)
            verify(title.text.startsWith("WWWW"), title.text)
            tryVerify(() => !title.truncated, 1000, "the instruction is whole")
            compare(title.Accessible.name, widest + " için bir PIN seçin")
            // The second entry has a sentence of its own, without the name.
            keyClick(Qt.Key_1); keyClick(Qt.Key_2); keyClick(Qt.Key_3); keyClick(Qt.Key_4)
            keyClick(Qt.Key_Enter)
            tryCompare(title, "text", "PIN'i tekrar girin")       // "Repeat the PIN"
            pad.close()
            // Without a name the prompt is shown as given.
            pad.collect("Enter your PIN", false)
            tryCompare(title, "text", "Enter your PIN")
        }

        function openEntry(screen) {
            const entry = screen.part
            entry.open("Name of this controller", "Ada")
            tryCompare(entry, "opacity", 1)
            verify(entry.activeFocus)
            return entry
        }

        function test_keyboard_data() { return sizes() }
        function test_keyboard(data) {
            const screen = screenOf(entryScreen, data.h, data.size)
            const entry = openEntry(screen)
            const title = findChild(entry, "entryTitle")
            const field = findChild(entry, "entryField")
            const keys = findChild(entry, "entryKeys")
            const column = keys.parent
            tryVerify(() => Math.abs(column.height - entry.naturalHeight * entry.fit) < 1, 1000,
                      "the keyboard is as high as it says: " + column.height + " vs " + entry.naturalHeight * entry.fit)
            checkInside(screen, title, "the title")
            checkInside(screen, field, "the field")
            checkInside(screen, keys, "the keys")
            compare(keys.width, field.width)
            if (data.size === 100) {
                compare(entry.fit, 1)
                compare(column.anchors.verticalCenterOffset, 0)
                compare(field.width, 1070 * screen.u)
            } else if (data.size === 200) {
                verify(entry.fit < 1, "it does not fit unscaled")
            }
        }

        // A screen narrower than 16:9: the width decides.
        function test_keyboard_fits_the_width() {
            const screen = createTemporaryObject(entryScreen, host, { width: 1440, height: 1080, uiSize: 1.5 })
            const entry = openEntry(screen)
            const field = findChild(entry, "entryField")
            tryVerify(() => Math.abs(field.width - (1440 - 96 * screen.u)) < 1, 1000, "the screen less 96 u: " + field.width)
            checkInside(screen, field, "the field")
        }

        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            for (const lang of ["en", "tr"]) {
                DeviceSettings.language = lang
                for (const row of sizes()) {
                    const tag = row.h + "-" + row.size + "-" + lang
                    const pin = screenOf(pinScreen, row.h, row.size)
                    openPad(pin)
                    wait(500)
                    grabImage(pin).save(shotsDir + "/fit-pinpad-" + tag + ".png")
                    pin.destroy()
                    wait(50)
                    const entry = screenOf(entryScreen, row.h, row.size)
                    openEntry(entry)
                    wait(500)
                    grabImage(entry).save(shotsDir + "/fit-keyboard-" + tag + ".png")
                    entry.destroy()
                    wait(50)
                }
            }
        }
    }
}
