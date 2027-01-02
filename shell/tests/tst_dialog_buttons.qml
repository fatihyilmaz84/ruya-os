import QtQuick
import QtTest
import RuyaShell
import "DialogPills.js" as DialogPills

// No button of a question is cut (RUY-2534, 04 §5 "Dialog buttons"): every question of `PowerConfirm`, and of
// `UninstallConfirm` and `ManageConfirm`, with its own words, at 720p, 200 % and a 10 % edge, in English and Turkish,
// and at 1080p, 100 %, where the buttons stay side by side. The access card and the game drive cards ask with the same
// row: tst_rom_access and tst_rom_door_drives check it there.
Item {
    id: host
    width: 1280
    height: 720

    Component { id: confirmComponent; PowerConfirm { anchors.fill: parent; u: height / 1080 * Theme.uiScale } }
    Component { id: uninstallComponent; UninstallConfirm { anchors.fill: parent; u: height / 1080 * Theme.uiScale } }
    Component { id: manageComponent; ManageConfirm { anchors.fill: parent; u: height / 1080 * Theme.uiScale } }
    Component { id: shellComponent; Shell { anchors.fill: parent; version: "test"; focus: true } }

    TestCase {
        id: tc
        name: "DialogButtons"
        when: windowShown

        readonly property string longName: "Bartholomew Featherstonehaughs"      // 30 characters
        readonly property string deviceName: "Logitech MX Keys Mini Wireless Keyboard"

        // One entry a question the console asks with PowerConfirm: its words as the caller translates them.
        readonly property var questions: [
            { tag: "sleep", action: "suspend" },
            { tag: "restart", action: "restart" },
            { tag: "turn off", action: "poweroff" },
            { tag: "roll the system back", context: "SystemPane", title: "Roll back to the previous version?", confirm: "Roll back now" },
            { tag: "clear activity", context: "ActivityPage", title: "Clear your activity?", confirm: "Clear my activity" },
            { tag: "delete a sound theme", context: "AudioPane", title: "Delete “%1”?", confirm: "Delete “%1”", name: tc.longName },
            { tag: "forget a device", context: "BluetoothDeviceActions", title: "Forget %1?", confirm: "Forget %1", name: tc.deviceName },
            { tag: "pair a keyboard", context: "BluetoothPane", title: "This is a keyboard. Pair it?", confirm: "Pair %1", name: tc.deviceName },
            { tag: "reset controls", context: "ControlsPage", title: "Reset controls in games?", confirm: "Reset controls" },
            { tag: "replace controls", context: "ControlsPage", title: "Replace the settings for %1?", confirm: "Replace", name: tc.longName },
            { tag: "clear notifications", context: "NotificationsPane", title: "Clear the notification history?", confirm: "Clear history" },
            { tag: "delete a profile", context: "ProfileManageFlow", title: "Delete %1?", confirm: "Delete %1", name: tc.longName },
            { tag: "uninstall", uninstall: "keep" },
            { tag: "uninstall and delete data", uninstall: "wipe" },
            { tag: "roll a game back", uninstall: "2.0" },
            { tag: "undo a game's update", uninstall: "" },
            { tag: "delete a game", games: 1 },
            { tag: "delete games", games: 12 }
        ]

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
        }
        function cleanup() {
            host.width = 1280
            host.height = 720
            DeviceSettings.language = "en"
            DeviceSettings.overscan = 0.05
            Display.setUiScale(100)
            tryCompare(Theme, "uiScale", 1)
        }

        function screen(big, lang) {
            host.width = big ? 1280 : 1920
            host.height = big ? 720 : 1080
            DeviceSettings.language = lang
            DeviceSettings.overscan = big ? 0.1 : 0.05
            Display.setUiScale(big ? 200 : 100)
            tryCompare(Theme, "uiScale", big ? 2 : 1)
            tryCompare(Theme, "safeArea", big ? 0.1 : 0.05)
        }

        // The words of `source` as `context` translates them; a source the screen no longer has is caught in Turkish.
        function words(context, source, name) {
            const text = qsTranslate(context, source)
            if (DeviceSettings.language === "tr")
                verify(text !== source, "no Turkish for " + context + ": " + source)
            return name === undefined ? text : text.arg(name)
        }

        // The question of `q` on the screen, over `on` (the window by default): { dialog, row, panel, safe }.
        function ask(q, on) {
            const parent = on ?? host
            if (q.uninstall !== undefined) {
                const dialog = createTemporaryObject(uninstallComponent, parent)
                if (q.uninstall === "keep" || q.uninstall === "wipe")
                    dialog.open("org.example.Racer", tc.longName)
                else
                    dialog.openRollback("org.example.Racer", tc.longName, q.uninstall)
                findChild(dialog, "uninstallDeleteData").checked = q.uninstall === "wipe"
                return { dialog: dialog, row: findChild(dialog, "uninstallButtons"), panel: findChild(dialog, "uninstallPanel"),
                         safe: findChild(dialog, "uninstallCancel") }
            }
            if (q.games !== undefined) {
                const ids = []
                for (let i = 0; i < q.games; ++i)
                    ids.push("game" + i)
                const dialog = createTemporaryObject(manageComponent, parent, { request: { request: "r1", ids: ids, count: q.games } })
                dialog.shown = true
                dialog.present()
                return { dialog: dialog, row: findChild(dialog, "manageConfirmButtons"), panel: findChild(dialog, "manageConfirmPanel"),
                         safe: findChild(dialog, "manageConfirmCancel") }
            }
            const dialog = createTemporaryObject(confirmComponent, parent)
            if (q.action !== undefined) {
                dialog.open(q.action)
            } else {
                dialog.customTitle = words(q.context, q.title, q.name)
                dialog.customConfirmName = words(q.context, q.confirm, q.name)
                dialog.open("custom")
            }
            return { dialog: dialog, row: findChild(dialog, "powerConfirm").parent, panel: findChild(dialog, "powerConfirmPanel"),
                     safe: findChild(dialog, "powerCancel") }
        }

        function check(big, data) {
            screen(big, data.lang)
            const q = ask(data.question)
            const row = q.row
            tryVerify(() => q.safe.activeFocus, 2000, "the safe choice has the focus")
            compare(DialogPills.problem(tc, row), "")
            const other = row.shown[1]
            verify(row.shown[0] === q.safe && other !== undefined, "two pills, the safe one first")
            verify(q.panel.width <= host.width + 0.5, "the card fits the screen's width")
            verify(q.panel.height * q.panel.scale <= Theme.bandBottom(host.height, q.dialog.u) - Theme.bandTop(host.height) + 0.5,
                   "and the band above the hint bar")

            keyClick(row.stacked ? Qt.Key_Right : Qt.Key_Down)
            verify(q.safe.activeFocus, "the other axis does nothing")
            keyClick(row.stacked ? Qt.Key_Down : Qt.Key_Right)
            verify(other.activeFocus)
            keyClick(row.stacked ? Qt.Key_Down : Qt.Key_Right)
            verify(other.activeFocus, "it stops at the end")
            keyClick(row.stacked ? Qt.Key_Up : Qt.Key_Left)
            verify(q.safe.activeFocus)
            return row
        }

        function rows() {
            const out = []
            for (const question of tc.questions) {
                for (const lang of ["en", "tr"])
                    out.push({ tag: question.tag + " " + lang, question: question, lang: lang })
            }
            return out
        }

        // Whether the confirm button carries a name that can be long.
        function named(question) {
            return (question.confirm ?? "").includes("%1")
        }

        function test_whole_at_200_percent_data() { return rows() }
        function test_whole_at_200_percent(data) {
            const row = check(true, data)
            if (named(data.question))
                verify(row.stacked, "a long name takes its own line")
        }

        function test_whole_at_100_percent_data() { return rows() }
        function test_whole_at_100_percent(data) {
            const row = check(false, data)
            if (!named(data.question))
                verify(!row.stacked, "side by side, as before")
        }

        // The buttons that stack, over the console: the reset of RUY-2534's report and two long names, at 720p, 200 %, 10 %.
        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            screen(true, "en")
            Profiles.lock()
            const shell = createTemporaryObject(shellComponent, host)
            shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            Profiles.switchTo("p2", "")                 // signed in: a question stands over the console, not the picker
            tryVerify(() => findChild(shell, "homePlay") !== null && findChild(shell, "homePlay").activeFocus, 2000)
            for (const shot of [{ tag: "reset-controls-tr", question: "reset controls", lang: "tr" },
                                { tag: "delete-profile-en", question: "delete a profile", lang: "en" },
                                { tag: "forget-device-tr", question: "forget a device", lang: "tr" }]) {
                DeviceSettings.language = shot.lang
                const q = ask(tc.questions.find(question => question.tag === shot.question), findChild(shell, "modalLayer"))
                tryVerify(() => q.safe.activeFocus, 2000)
                tryCompare(q.dialog, "opacity", 1)
                wait(600)
                grabImage(shell).save(shotsDir + "/dialog-buttons-" + shot.tag + ".png")
                q.dialog.close()
                tryVerify(() => !q.dialog.visible, 2000)
            }
        }

        // The edge of the rule: the two pills and the gap stand in one row up to the card's room, not a pixel past it.
        function test_one_row_while_both_fit() {
            const q = ask({ context: "ActivityPage", title: "Clear your activity?", confirm: "Clear my activity" })
            const other = q.row.shown[1]
            q.dialog.customConfirmName = "x".repeat(20)
            const room = q.row.fullWidth - q.safe.implicitWidth - q.row.columnSpacing
            while (other.implicitWidth <= room)
                q.dialog.customConfirmName += "x"
            verify(q.row.stacked)
            compare(DialogPills.problem(tc, q.row), "")
            while (other.implicitWidth > room)
                q.dialog.customConfirmName = q.dialog.customConfirmName.slice(1)
            verify(!q.row.stacked)
            compare(DialogPills.problem(tc, q.row), "")
        }
    }
}
