import QtQuick
import QtTest
import RuyaShell

// PinPad's pad line (RUY-628, 04 "PIN pad"): only the player mode with a pad shows it, above the title,
// spaceM apart; the verify, collect, collect-confirm and admin modes (and the player mode without a pad)
// show none, so their geometry is as before: the title is the column's first row. The pad draws its own
// scrim unless its host turns it off.
Item {
    id: host
    width: 1920
    height: 1080

    readonly property string dualSense: "bluetooth-054c-0ce6-3f2a9c41d0b7"

    Component {
        id: padComponent
        PinPad { anchors.fill: parent; u: 1 }
    }
    // A screen of another size than the window.
    Component {
        id: screenComponent
        Item {
            property alias pad: sizedPad
            PinPad { id: sizedPad; anchors.fill: parent }
        }
    }
    // The pictures: the pad as the picker opens it, over the page it lies on.
    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    TestCase {
        id: tc
        name: "PinPad"
        when: windowShown

        property PinPad pad: null
        SignalSpy { id: verifiedSpy; signalName: "verified" }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.language = "en"
            Input.mockResetDevices()
            tryVerify(() => Input.devices.length === 3, 2000)
            tc.pad = createTemporaryObject(padComponent, host)
            verify(tc.pad)
        }

        function line() { return findChild(tc.pad, "pinPadLine") }
        function title() { return findChild(tc.pad, "pinTitle") }

        // The title is the column's first row: nothing above it.
        // (The pad fades in: its rows read visible only once it is.)
        function verifyNoPadLine(what) {
            tryVerify(() => tc.pad.visible, 1000, what + ": the pad shows")
            verify(title().visible, what + ": the title shows")
            verify(!line().visible, what + ": no pad line")
            tryCompare(title(), "y", 0, 1000, what + ": the title is the first row")
        }

        function test_the_other_modes_show_no_pad_line() {
            tc.pad.open({ id: "p1", name: "Player One" })
            verify(tc.pad.shown)
            compare(title().text, "Enter PIN for Player One")
            verifyNoPadLine("verify")
            tc.pad.close()
            tc.pad.collect("New PIN", false)
            verifyNoPadLine("collect")
            tc.pad.close()
            tc.pad.collect("New PIN", true)
            verifyNoPadLine("collect-confirm")
            tc.pad.close()
            tc.pad.verifyAdmin("Enter an admin's PIN", "p1")
            verifyNoPadLine("admin")
            tc.pad.close()
            tc.pad.verifyPlayer({ id: "p1", name: "Player One" }, "")
            compare(title().text, "Enter PIN for Player One")
            verifyNoPadLine("player without a pad")
            verify(findChild(tc.pad, "pinScrim").visible, "its own scrim by default")
        }

        // RUY-2296: the one way to have an admin's word. An admin's own profile gives it at once; anyone else enters an
        // admin's PIN, and nothing is approved before it is right.
        function test_approve_asks_only_who_is_no_admin() {
            verifiedSpy.target = tc.pad
            verifiedSpy.clear()
            Profiles.switchTo("p1", "1234")
            tryCompare(Profiles, "activeProfile", "p1")
            tc.pad.approve()
            compare(verifiedSpy.count, 1)
            verify(!tc.pad.shown, "no pad for an admin")

            Profiles.switchTo("p2", "")
            tryCompare(Profiles, "activeProfile", "p2")
            tc.pad.approve()
            verify(tc.pad.shown)
            compare(tc.pad.mode, "admin")
            compare(title().text, "Enter an admin's PIN")
            compare(verifiedSpy.count, 1, "not before the PIN")
            for (const ch of "1234")
                keyClick(Qt.Key_0 + Number(ch))
            keyClick(Qt.Key_Enter)
            tryCompare(verifiedSpy, "count", 2)
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
        }

        // RUY-2495: a sign-in and a joining player's PIN are about the profile the pad names, whoever is signed in. Every
        // other mode asks for somebody's action and closes (RUY-2128).
        function test_a_person_change_closes_only_a_pad_for_an_action_data() {
            return [{ tag: "verify", stays: true, open: () => tc.pad.open({ id: "p1", name: "Player One" }) },
                    { tag: "player", stays: true, open: () => tc.pad.verifyPlayer({ id: "p1", name: "Player One" }, "") },
                    { tag: "collect", stays: false, open: () => tc.pad.collect("New PIN", false) }]
        }
        function test_a_person_change_closes_only_a_pad_for_an_action(data) {
            Profiles.switchTo("p2", "")
            tryCompare(Profiles, "activeProfile", "p2")
            data.open()
            const person = Profiles.person
            Profiles.switchTo("p3", "")
            tryVerify(() => Profiles.person !== person)
            compare(tc.pad.shown, data.stays)
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
        }

        function test_the_player_mode_shows_the_pad_line_above_the_title() {
            tc.pad.verifyPlayer({ id: "p1", name: "Player One" }, host.dualSense)
            compare(tc.pad.mode, "player")
            tryVerify(() => line().visible, 1000, "the pad line shows")
            compare(title().text, "Enter PIN for Player One")
            const d = Input.devices.find(x => x.id === host.dualSense)
            compare(findChild(tc.pad, "pinPadName").text,
                    Notifications.named(DeviceIcons.padName(d.id, d.name ?? "", d.family ?? "")))
            tryVerify(() => title().y > 0, 1000, "the column is laid out with the line")
            compare(line().y, 0, "the pad line is the first row")
            fuzzyCompare(title().y - (line().y + line().height), Theme.spaceM, 0.5, "spaceM above the title")
            compare(line().spacing, Theme.spaceS)
            verify(findChild(tc.pad, "pinKeys").activeFocus, "the keys have the focus")
            // Back to another mode: the line goes and the title is the first row again.
            tc.pad.close()
            tc.pad.open({ id: "p1", name: "Player One" })
            verifyNoPadLine("verify after player")
        }

        function keyItem(index) {
            const keys = findChild(tc.pad, "pinKeys")
            keys.positionViewAtIndex(index, GridView.Contain)
            return keys.itemAtIndex(index)
        }

        // RUY-662: a longer translation shrinks to stay inside the key (Turkish "Tamam" on the OK key).
        // The floor is typeCaption: on Linux (the console) Inter SemiBold "Tamam" is 107.4 px at typeBody,
        // wider than the 105.6 px box, so a typeBody floor overflowed there (Windows' metrics hid it).
        function test_captions_fit_the_key() {
            DeviceSettings.language = "tr"
            tc.pad.open({ id: "p1", name: "Player One" })
            tryVerify(() => tc.pad.visible, 1000)
            const keys = findChild(tc.pad, "pinKeys")
            for (const idx of [9, 11]) {                  // Del, OK
                const cell = keyItem(idx)
                verify(cell, "key " + idx)
                const label = cell.children[0].children[0]
                verify(label.text === (idx === 9 ? "Sil" : "Tamam"), "translated: " + label.text)
                verify(label.paintedWidth <= 0.88 * keys.key + 0.5, label.text + " fits: " + label.paintedWidth)
                verify(label.fontSizeMode === Text.Fit, "fitted")
                fuzzyCompare(label.minimumPixelSize, Theme.typeCaption * tc.pad.u, 0.5, "the floor is typeCaption")
            }
            DeviceSettings.language = "en"
        }

        // RUY-662: the wrong-PIN line keeps its height, so the keys do not jump when it appears.
        function test_wrong_pin_line_is_reserved() {
            tc.pad.open({ id: "p1", name: "Player One" })
            tryVerify(() => tc.pad.visible, 1000)
            const keys = findChild(tc.pad, "pinKeys")
            const msg = findChild(tc.pad, "pinMessage")
            const y0 = keys.mapToItem(tc.pad, 0, 0).y
            compare(msg.text, "")
            tc.pad.message = "Wrong PIN. 2 attempts left."
            tryVerify(() => msg.text !== "")
            compare(keys.mapToItem(tc.pad, 0, 0).y, y0, "the keypad did not move")
            tc.pad.message = ""
            compare(keys.mapToItem(tc.pad, 0, 0).y, y0)
            const line = findChild(tc.pad, "pinMessageLine")
            const dots = findChild(tc.pad, "pinDots")
            fuzzyCompare(line.height, Math.round(Theme.typeCaption * Theme.lineFactor * tc.pad.u), 0.5, "one line while empty")
            // The Column really leaves the room: the keys start a whole line below the dots (a bare Text
            // left at y 0 by the Column took no room while empty).
            verify(keys.y >= dots.y + dots.height + line.height, "the keys sit below the empty line: " + keys.y + " vs " + dots.y + "/" + line.height)
        }

        // RUY-662: Back deletes a digit while some are typed, and leaves when there are none.
        function test_back_hint_follows_the_digits() {
            tc.pad.open({ id: "p1", name: "Player One" })
            tryVerify(() => tc.pad.visible, 1000)
            compare(tc.pad.modalHints.map(h => h.text), ["Select", "Back"])
            keyClick(Qt.Key_1)
            compare(tc.pad.modalHints[1].text, "Delete")
            compare(tc.pad.modalHints[1].action, "back")
            keyClick(Qt.Key_Backspace)
            compare(tc.pad.modalHints[1].text, "Back")
            DeviceSettings.language = "tr"
            compare(tc.pad.modalHints[1].text, "Geri")
            keyClick(Qt.Key_1)
            compare(tc.pad.modalHints[1].text, "Sil")
            DeviceSettings.language = "en"
        }

        // RUY-2495: the message keeps the window's unit when the keys are fitted smaller, has FormSheet's glyph and an
        // opaque plate, and no key moves when it comes or goes.
        function test_the_message_reads_at_any_size_data() {
            const rows = []
            for (const h of [1080, 720])
                for (const size of [100, 200])
                    for (const lang of ["en", "tr"])
                        rows.push({ tag: h + "p, " + size + " %, " + lang, h: h, size: size, lang: lang })
            return rows
        }
        function test_the_message_reads_at_any_size(data) {
            DeviceSettings.language = data.lang
            const screen = createTemporaryObject(screenComponent, host, { width: data.h * 16 / 9, height: data.h })
            screen.pad.u = data.h / 1080 * data.size / 100
            const u = screen.pad.u
            screen.pad.open({ id: "p1", name: "Player One" })
            tryCompare(screen.pad, "opacity", 1)
            const part = name => findChild(screen.pad, name)
            const keys = part("pinKeys")
            const keysAt = () => keys.mapToItem(screen, 0, 0).y
            tryVerify(() => keys.height > 0)
            const before = keysAt()
            verify(!part("pinMessagePlate").visible, "no plate without a message")

            for (const locked of [false, true]) {
                if (locked)
                    screen.pad.lockSecs = 30
                else
                    screen.pad.message = ProfileStatus.describe("wrong-pin", 4, 0)
                const message = part("pinMessage")
                tryVerify(() => part("pinMessagePlate").visible && message.contentWidth > 1)
                fuzzyCompare(message.font.pixelSize, Theme.typeCaption * u, 1, "the window's unit, not the fitted one")
                if (data.size === 200) {
                    verify(screen.pad.du < u, "the keys are fitted smaller")
                    verify(message.font.pixelSize >= Theme.typeBody * screen.pad.du, "at least typeBody of the pad")
                }
                verify(!message.truncated, "the whole sentence: " + message.text)
                verify(Qt.colorEqual(message.color, Theme.text), "the sentence in text")
                compare(message.Accessible.name, message.text)
                compare(message.Accessible.role, Accessible.StaticText)
                const glyph = part("pinMessageGlyph")
                verify(glyph.visible)
                compare(glyph.name, "error")
                verify(Qt.colorEqual(glyph.color, Theme.errorText), "the glyph in errorText")
                const plate = part("pinMessagePlate")
                verify(Qt.colorEqual(plate.color, Theme.panel))
                compare(plate.color.a, 1, "nothing shines through")
                fuzzyCompare(plate.width, message.x + message.contentWidth + plate.inset, 1.5, "the plate ends with the sentence")
                const at = plate.mapToItem(screen, 0, 0, plate.width, plate.height)
                verify(at.x >= 0 && at.x + at.width <= screen.width, "on the screen")
                fuzzyCompare(at.x + at.width / 2, screen.width / 2, 1, "in the middle")
                verify(at.y + at.height <= keys.mapToItem(screen, 0, 0).y, "above the keys")
                compare(keysAt(), before, "no key moved")
            }
            screen.pad.lockSecs = 0
            screen.pad.message = ""
            compare(keysAt(), before, "nor when it goes")
            DeviceSettings.language = "en"
        }

        // Two lines are fine: a long sentence wraps inside the reserved room.
        function test_a_long_message_wraps_and_moves_no_key() {
            const screen = createTemporaryObject(screenComponent, host, { width: 640, height: 720 })
            screen.pad.u = 4 / 3
            screen.pad.open({ id: "p1", name: "Player One" })
            tryCompare(screen.pad, "opacity", 1)
            const keys = findChild(screen.pad, "pinKeys")
            tryVerify(() => keys.height > 0)
            const before = keys.mapToItem(screen, 0, 0).y
            screen.pad.message = "Something went wrong with that number. Please try again."
            const message = findChild(screen.pad, "pinMessage")
            tryCompare(message, "lineCount", 2)
            const plate = findChild(screen.pad, "pinMessagePlate")
            verify(plate.height <= plate.parent.height + 2 * Theme.spaceXxs * screen.pad.u + 0.5,
                   "its lines inside the room: " + plate.height + " of " + plate.parent.height)
            compare(keys.mapToItem(screen, 0, 0).y, before)
        }

        // ---- screenshots ----

        // The wrong-PIN and the lockout line over the picker (RUY-2495).
        function test_zz_screenshots_message() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            for (const h of [1080, 720]) {
                for (const size of [100, 200]) {
                    for (const lang of ["en", "tr"]) {
                        Profiles.resetMockForTests("seeded")
                        tryVerify(() => Profiles.profiles.length === 3)
                        host.width = h * 16 / 9
                        host.height = h
                        Display.setUiScale(size)
                        DeviceSettings.language = lang
                        const shell = createTemporaryObject(shellComponent, host)
                        shell.forceActiveFocus()
                        tryVerify(() => findChild(shell, "profileList").activeFocus, 2000)
                        keyClick(Qt.Key_Return)             // Player One
                        const shown = findChild(shell, "pinPad")
                        tryCompare(shown, "opacity", 1)
                        for (let attempt = 1; attempt <= 5; ++attempt) {
                            for (const d of "0000")
                                keyClick(d)
                            keyClick(Qt.Key_Enter)
                            tryVerify(() => !shown.busy)
                            const tag = h + "-" + size + "-" + lang
                            if (attempt === 1 || attempt === 5) {
                                wait(600)
                                grabImage(shell).save(shotsDir + "/41-pin-message-" + (attempt === 1 ? "wrong-" : "lockout-") + tag + ".png")
                            }
                        }
                        shell.destroy()
                        wait(50)
                    }
                }
            }
            host.width = 1920
            host.height = 1080
            Display.setUiScale(0)
            DeviceSettings.language = "en"
        }
    }
}
