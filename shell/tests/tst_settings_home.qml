import QtQuick
import QtTest
import RuyaShell
import "SettingsNav.js" as SettingsNav

// Settings > Home (RUY-1883, 02 §1.10, 04 §5.7) in the Shell: the profile's rows with a switch, the hidden items, and what
// Home shows after each change. Against the Library mock, which keeps Library1's rules. Signs in as "Ada" (p2, no PIN)
// unless a test says Guest.
Item {
    id: host
    width: 1920
    height: 1080

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    SignalSpy { id: homeCallSpy; target: Library; signalName: "homeCallFinished" }

    TestCase {
        id: tc
        name: "SettingsHome"
        when: windowShown

        property Shell shell: null
        property SettingsPane pane: null

        readonly property string puzzleRow: "app:org.example.Puzzle"        // the Store mock has "Block Puzzle" installed
        readonly property var fourRows: [{ id: "added", hidden: false }, { id: "continue", hidden: false },
                                         { id: puzzleRow, hidden: false }, { id: "pinned", hidden: true }]

        function find(name) { return findChild(tc.shell, name) }
        function row(id) { return findChild(pane, "rowHome_" + id) }
        function hiddenRow(id) { return findChild(pane, "rowHomeHidden_" + id) }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            host.width = 1920
            host.height = 1080
            homeCallSpy.clear()
            clearToasts()
            Session.mockReset()
            Store.mockReset()
            Library.resetMockForTests("home:" + artFixtures)
        }
        function cleanup() {
            Library.resetMockForTests("")
            Profiles.lock()
            DeviceSettings.language = "en"
        }

        function start(profile) {
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => find("profileList").activeFocus, 2000, "the picker has the focus")
            Profiles.switchTo(profile ?? "p2", "")
            tryCompare(Profiles, "activeProfile", profile ?? "p2")
            tryVerify(() => find("homePlay").activeFocus, 2000, "Home after the sign-in")
            tryVerify(() => Library.homeLoaded && Library.itemsLoaded)
        }
        function open() { pane = SettingsNav.openPane(tc, "home") }

        function change(call, calls) {
            const n = homeCallSpy.count
            call()
            tryVerify(() => homeCallSpy.count === n + (calls ?? 1) && Library.mockPendingReplies() === 0, 2000)
        }
        function accept() { change(() => keyClick(Qt.Key_Return)) }
        function lastCall() {
            const a = homeCallSpy.signalArguments[homeCallSpy.count - 1]
            return a[0] + " " + a[1] + (a[3] ? " hide" : " show")
        }
        // What the pane lists, top to bottom; "-" before a row that is switched off.
        function listed() {
            return pane.focusableRows().map(r => (r.checked === false ? "-" : "") + r.label)
        }
        function homeRowIds() { return find("homeColumn").rows.map(r => r.id).join(",") }
        function hints() { return tc.shell.hintList.map(h => h.text).join(",") }
        function clearToasts() {
            Notifications.pending = []
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
        }
        function toasts() {
            const out = []
            for (let i = 0; i < Notifications.model.count; ++i)
                out.push(Notifications.model.get(i).text + "/" + Notifications.model.get(i).detail)
            return out
        }

        // ---- the rows ----

        function test_the_rows_follow_the_stored_order() {
            start()
            open()
            compare(listed(), ["Continue playing", "Pinned", "Recently added"])
            verify(row("continue").activeFocus)
            compare(hints(), "Toggle,Back")
            change(() => Library.moveHomeRow("continue", 2))
            compare(listed(), ["Pinned", "Recently added", "Continue playing"])
            tryVerify(() => row("continue").y > row("added").y)
            verify(row("continue").activeFocus, "the focus stays on the row that moved")
            Library.mockSetHomeRows("p2", fourRows.concat([{ id: "someday", hidden: false }]))
            tryVerify(() => pane.focusableRows().length === 4)
            compare(listed(), ["Recently added", "Continue playing", "Block Puzzle", "-Pinned"], "a row this shell does not know is not listed")
        }

        function test_an_app_row_has_a_second_line_and_is_taller() {
            Library.mockSetHomeRows("p2", fourRows)
            start()
            open()
            const app = row(puzzleRow)
            compare(app.detail, "App row")
            compare(app.height, 112)
            compare(row("added").height, 84)
            compare(app.cornerRadius, row("added").cornerRadius)
            const line = findChild(app, "detail")
            fuzzyCompare(findChild(app, "label").y, app.height - line.y - line.height, 1, "the two lines are centred")
        }

        // An app the Store does not know is listed by its id; a long name ends before the switch.
        function test_a_long_name_ends_before_the_switch() {
            const id = "app:org.example.An_application_with_a_name_that_is_much_too_long_for_one_row_of_this_pane"
            Library.mockSetHomeRows("p2", [{ id: id, hidden: false }])
            start()
            open()
            compare(row(id).label, id.slice(4))
            const label = findChild(row(id), "label")
            verify(label.truncated)
            verify(label.x + label.width < findChild(row(id), "switchTrack").x)
        }

        function test_the_switch_hides_and_shows_the_row() {
            start()
            const before = homeRowIds()
            open()
            accept()
            compare(lastCall(), "SetHomeRowHidden continue hide")
            compare(listed(), ["-Continue playing", "Pinned", "Recently added"], "it stays in its place")
            verify(row("continue").activeFocus)
            verify(!homeRowIds().includes("continue"), "Home does not show it")
            compare(toasts(), [], "the switch shows it; the toast names this very page")
            accept()
            compare(lastCall(), "SetHomeRowHidden continue show")
            compare(homeRowIds(), before)
            verify(row("continue").checked)
        }

        // A row that is hidden is on no list of Home: the toast has its name all the same.
        function test_a_refused_switch_goes_back_and_says_so_data() {
            return [{ tag: "hide", row: "continue", at: 1, on: true, name: "Continue playing" },
                    { tag: "show", row: "pinned", at: 3, on: false, name: "Pinned" },
                    { tag: "an app's row", row: "app:org.example.Puzzle", at: 2, on: true, name: "Block Puzzle" }]
        }
        function test_a_refused_switch_goes_back_and_says_so(data) {
            Library.mockSetHomeRows("p2", fourRows)
            start()
            open()
            for (let i = 0; i < data.at; ++i)
                keyClick(Qt.Key_Down)
            verify(row(data.row).activeFocus)
            Library.mockFailHomeCalls(["SetHomeRowHidden"])
            accept()
            compare(row(data.row).checked, data.on)
            verify(row(data.row).activeFocus)
            tryVerify(() => toasts().length === 1)
            compare(toasts(), [data.name + " was not changed/Try again."])
            Library.mockFailHomeCalls([])
            accept()
            compare(row(data.row).checked, !data.on, "it still follows the switch")
        }

        // ---- the hidden items ----

        function hideThree() {
            const items = Library.items.slice(0, 3)
            change(() => items.forEach(i => Library.setItemHidden(i.id, true)), 3)
            clearToasts()                               // these were hidden on Home
            return items.sort((a, b) => a.title.localeCompare(b.title))
        }

        // A hidden Steam game is listed when the library has read it: until then the pane does not say that nothing is hidden.
        function test_the_pane_waits_for_the_library() {
            start()
            const steam = Library.items.find(i => i.source === "steam")
            change(() => Library.setItemHidden(steam.id, true))
            Library.mockHoldFirstRead("p2", true)
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            Profiles.switchTo("p2", "")
            tryCompare(Profiles, "activeProfile", "p2")
            tryVerify(() => Library.homeLoaded && !Library.itemsLoaded)
            open()
            const line = findChild(pane, "rowHomeNothingHidden")
            verify(line.visible)
            compare(line.label, "Loading…")
            Library.mockHoldFirstRead("p2", false)
            tryVerify(() => hiddenRow(steam.id) !== null, 2000, "the game is listed")
            verify(!line.visible)
            change(() => Library.setItemHidden(steam.id, false))
            compare(line.label, "Nothing is hidden.")
        }

        // Shown again: the next one has the focus, else the previous, else the last row above.
        function test_a_hidden_item_is_shown_again() {
            start()
            const items = hideThree()
            open()
            compare(listed().slice(3), items.map(i => i.title), "by title")
            verify(!findChild(pane, "rowHomeNothingHidden").visible)
            for (let i = 0; i < 4; ++i)
                keyClick(Qt.Key_Down)
            verify(hiddenRow(items[1].id).activeFocus)
            compare(hiddenRow(items[1].id).value, "Show on Home")
            compare(hints(), "Show,Back")
            accept()
            compare(lastCall(), "SetItemHidden " + items[1].id + " show")
            tryVerify(() => hiddenRow(items[2].id).activeFocus, 2000, "the next")
            accept()
            tryVerify(() => hiddenRow(items[0].id).activeFocus, 2000, "the previous")
            accept()
            tryVerify(() => row("added").activeFocus, 2000, "the last row above")
            compare(Library.hiddenItemIds, [])
            verify(findChild(pane, "rowHomeNothingHidden").visible)
            compare(findChild(pane, "rowHomeNothingHidden").label, "Nothing is hidden.")
            compare(toasts(), [])
        }

        function test_a_refused_show_keeps_the_item() {
            start()
            const items = hideThree()
            open()
            for (let i = 0; i < 3; ++i)
                keyClick(Qt.Key_Down)
            Library.mockFailHomeCalls(["SetItemHidden"])
            accept()
            verify(hiddenRow(items[0].id).activeFocus)
            tryVerify(() => toasts().length === 1)
            compare(toasts(), [items[0].title + " was not changed/Try again."])
        }

        // ---- focus ----

        function test_the_focus_path_is_clamped() {
            start()
            const items = hideThree()
            open()
            keyClick(Qt.Key_Up)
            verify(row("continue").activeFocus)
            keyClick(Qt.Key_Right)
            verify(row("continue").activeFocus, "nothing right of the switch before RUY-2077")
            for (const next of ["pinned", "added"]) {
                keyClick(Qt.Key_Down)
                verify(row(next).activeFocus, next)
            }
            for (const item of items) {
                keyClick(Qt.Key_Down)
                verify(hiddenRow(item.id).activeFocus, item.title)
            }
            keyClick(Qt.Key_Down)
            verify(hiddenRow(items[2].id).activeFocus, "the last row")
            keyClick(Qt.Key_Left)
            verify(find("categoryList").activeFocus)
            keyClick(Qt.Key_Right)
            verify(hiddenRow(items[2].id).activeFocus, "where it was")
            keyClick(Qt.Key_Escape)
            verify(find("categoryList").activeFocus)
        }

        // The app of a row is removed while the pane is open.
        function test_a_row_that_goes_gives_the_focus_to_its_neighbour_data() {
            return [{ tag: "to the next", rows: ["added", "app", "pinned"], to: "pinned" },
                    { tag: "the last one, to the previous", rows: ["added", "pinned", "app"], to: "pinned" }]
        }
        function test_a_row_that_goes_gives_the_focus_to_its_neighbour(data) {
            const rows = data.rows.map(id => ({ id: id === "app" ? puzzleRow : id, hidden: false }))
            Library.mockSetHomeRows("p2", rows)
            start()
            open()
            for (let i = 0; i < data.rows.indexOf("app"); ++i)
                keyClick(Qt.Key_Down)
            verify(row(puzzleRow).activeFocus)
            Library.mockSetHomeRows("p2", rows.filter(r => r.id !== puzzleRow))
            tryVerify(() => row(data.to).activeFocus)
            compare(pane.focusableRows().length, 2)
        }

        // ---- who, and the words ----

        function test_a_guest_has_no_home_category() {
            start("p3")
            tc.shell.openPage("settings", {})
            tryCompare(tc.shell, "currentPage", "settings")
            const keys = find("page_settings").categories.map(c => c.key)
            verify(!keys.includes("home"))
            verify(keys.includes("display"))
        }

        function test_the_category_comes_after_display() {
            start()
            open()
            const keys = find("page_settings").categories.map(c => c.key)
            compare(keys.indexOf("home"), keys.indexOf("display") + 1)
        }

        // The toast after a hide says where to look: the names of this page and of its category as they are on the screen.
        function test_the_hide_toast_names_this_page_data() { return [{ tag: "en" }, { tag: "tr" }] }
        function test_the_hide_toast_names_this_page(data) {
            DeviceSettings.language = data.tag
            start()
            change(() => Library.setItemHidden(Library.items[0].id, true))
            tryVerify(() => toasts().length === 1)
            open()
            const page = find("page_settings")
            const path = page.title + " > " + page.labelFor("home")
            verify(toasts()[0].includes(path), toasts()[0] + " has " + path)
        }

        function test_accessible_names() {
            Library.mockSetHomeRows("p2", fourRows)
            start()
            const items = hideThree()
            open()
            compare(row("added").Accessible.name, "Recently added")
            compare(row(puzzleRow).Accessible.name, "Block Puzzle, App row")
            compare([row("added").Accessible.checked, row("pinned").Accessible.checked], [true, false])
            compare(hiddenRow(items[0].id).Accessible.name, items[0].title + ", Show on Home")
        }

        // ---- screenshots ----

        function test_zz_shots_data() {
            return [{ tag: "1080", w: 1920, h: 1080, lang: "en" }, { tag: "tr", w: 1920, h: 1080, lang: "tr" },
                    { tag: "720", w: 1280, h: 720, lang: "en" }]
        }
        function test_zz_shots(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const save = name => {
                wait(1700)
                grabImage(tc.shell).save(shotsDir + "/settings-home-" + name + "-" + data.tag + ".png")
            }
            host.width = data.w
            host.height = data.h
            DeviceSettings.language = data.lang
            Library.mockSetHomeRows("p2", ["continue", "pinned", "added", puzzleRow].map(id => ({ id: id, hidden: false })))
            start()
            open()
            save("rest")
            for (let i = 0; i < 3; ++i)
                keyClick(Qt.Key_Down)
            accept()
            save("app-off")
            change(() => Library.items.slice(0, 2).forEach(i => Library.setItemHidden(i.id, true)), 2)
            keyClick(Qt.Key_Down)
            save("hidden-items")
            change(() => ["continue", "pinned", "added"].forEach(id => Library.setHomeRowHidden(id, true)), 3)
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "")
            save("everything-hidden")
        }
    }
}
