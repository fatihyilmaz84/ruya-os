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
            Display.setUiScale(0)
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
            verifyOnRow("continue")
            keyClick(Qt.Key_Right)
            verify(chip("continue").activeFocus)
            keyClick(Qt.Key_Right)
            verify(chip("continue").activeFocus, "nothing to the right of it")
            keyClick(Qt.Key_Left)
            verifyOnRow("continue")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Down)
            verifyOnRow("pinned")
            keyClick(Qt.Key_Up)
            verifyOnRow("continue")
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

        // Back and the Hub from the chip: to the list, and back on the chip.
        function test_leaving_the_chip() {
            start()
            open()
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemActions").activeFocus)
            keyClick(Qt.Key_Escape)
            tryVerify(() => chip("continue").activeFocus)
            keyClick(Qt.Key_Escape)
            verify(find("categoryList").activeFocus)
            keyClick(Qt.Key_Right)
            verifyOnRow("continue")
        }

        // ---- moving a row (RUY-2077; the rules of a move on Home: tst_home_rows) ----

        function chip(id) { return findChild(pane, "rowHomeMove_" + id) }
        // On the row itself, not on its chip.
        function verifyOnRow(id) {
            verify(row(id).activeFocus && !chip(id).activeFocus, "on " + id)
        }
        function order() { return pane.focusableRows().filter(r => r.checked !== undefined).map(r => r.itemId) }
        function stored() { return Library.homeRows.map(r => r.id) }
        function topOf(item) { return item.mapToItem(tc.shell, 0, item.height / 2).y - item.height / 2 }

        function test_the_chip() {
            Library.mockSetHomeRows("p2", fourRows)
            start()
            open()
            const c = chip("added")
            compare(c.height, 76)
            compare(row("added").width - c.x - c.width, 8, "spaceXs inside the row's end")
            const track = findChild(row("added"), "switchTrack")
            compare(c.x - track.x - track.width, 16)
            compare(chip(puzzleRow).y, (112 - 76) / 2)
            compare(findChild(row("added"), "rowFill").border.width, 4)
            keyClick(Qt.Key_Right)
            compare(c.border.width, 4)
            compare(findChild(row("added"), "rowFill").border.width, 0, "one ring")
            compare(hints(), "Move,Back")
            compare(c.Accessible.name, "Recently added, Move")
            compare(homeCallSpy.count, 0)
        }

        function inRow(id, item) {
            const u = tc.shell.u
            const p = item.mapToItem(row(id), 0, 0)
            return Qt.rect(p.x / u, p.y / u, item.width / u, item.height / u)
        }
        // The row's name is whole, and beside `right`, or over it in a narrow row (there a long one is as wide as the row).
        function verifyName(id, right, narrow) {
            const label = findChild(row(id), "label")
            const l = inRow(id, label)
            const r = inRow(id, right)
            verify(!label.truncated || narrow && l.x + l.width >= row(id).width / tc.shell.u - 37, id + " is whole: " + l)
            if (narrow) {
                const d = inRow(id, findChild(row(id), "detail"))
                verify((row(id).hasDetail ? d.y + d.height : l.y + l.height) <= r.y, id + ": over it: " + l + d + r)
            } else {
                verify(l.x + l.width <= r.x, id + ": before it: " + l + r)
            }
        }

        // Every name is whole, at rest and lifted: at 200 % it has a line of its own over the switch and the chip, and only a
        // name that is wider than the row is cut.
        function test_the_names_at_every_size_data() {
            const out = []
            for (const lang of ["en", "tr"]) {
                for (const scale of [100, 150, 200])
                    out.push({ tag: scale + " " + lang, scale: scale, lang: lang, narrow: scale === 200 })
            }
            return out
        }
        function test_the_names_at_every_size(data) {
            Library.mockSetHomeRows("p2", ["continue", "pinned", "added", puzzleRow].map(id => ({ id: id, hidden: false })))
            Display.setUiScale(data.scale)
            DeviceSettings.language = data.lang
            start()
            open()
            const u = tc.shell.u
            for (const id of ["continue", "pinned", "added", puzzleRow]) {
                const track = findChild(row(id), "switchTrack")
                verifyName(id, track, data.narrow)
                verifyName(id, chip(id), data.narrow)
                const c = inRow(id, chip(id))
                fuzzyCompare(c.x + c.width, row(id).width / u - 8, 0.01)
                fuzzyCompare(c.height, 76, 0.01)
                fuzzyCompare(inRow(id, track).y + 24, c.y + 38, 0.01, "on one line")
                fuzzyCompare(row(id).height / u, (id === puzzleRow ? 112 : 84) + (data.narrow ? 56 : 0), 0.01)
            }
            compare(findChild(pane, "rowHomeMoveIcon_pinned").visible, data.narrow)
            for (const id of ["continue", "pinned"]) {
                keyClick(Qt.Key_Right)
                keyClick(Qt.Key_Return)
                verify(row(id).lifted)
                const badge = findChild(pane, "rowHomeMoving_" + id)
                verify(badge.visible && (badge.wordsShown || badge.shortShown && data.tag === "150 tr" && id === "continue"), id + ": the words, or the numbers where the name needs the room: " + badge.wordsWidth + " in " + badge.maxWidth)
                verifyName(id, badge, data.narrow)
                const b = inRow(id, badge)
                verify(b.x + b.width <= row(id).width / u - 7)
                const track = findChild(row(id), "switchTrack")
                compare(track.visible, !data.narrow, "the badge is in the place of both")
                if (track.visible)
                    verify(inRow(id, track).x + 96 <= b.x)
                keyClick(Qt.Key_Escape)
                keyClick(Qt.Key_Down)
            }
        }

        // The view follows the lifted row where a row is as high as the pane.
        function test_a_lifted_row_stays_in_view_data() { return [{ tag: "200", scale: 200 }, { tag: "150", scale: 150 }] }
        function test_a_lifted_row_stays_in_view(data) {
            Library.mockSetHomeRows("p2", ["continue", "pinned", "added", puzzleRow].map(id => ({ id: id, hidden: false })))
            Display.setUiScale(data.scale)
            start()
            open()
            const held = row("continue")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            const inView = () => held.y >= pane.scrollY - 0.5 && held.y + held.height <= pane.scrollY + pane.viewport.height + 0.5
            for (const key of [Qt.Key_Down, Qt.Key_Down, Qt.Key_Down, Qt.Key_Up, Qt.Key_Up, Qt.Key_Up]) {
                const was = held.y
                keyClick(key)
                tryVerify(() => held.y !== was)
                verify(inView(), "at " + order().indexOf("continue") + ": " + held.y + " in " + pane.scrollY + " + " + pane.viewport.height)
            }
            verify(pane.viewport.height < 4 * held.height, "the pane is too short for all")
        }

        // On its way too, a cancel included: the view does not run ahead of it, and the row it passes glides by.
        function test_a_lifted_row_glides_inside_a_short_pane() {
            Library.mockSetHomeRows("p2", ["continue", "pinned", "added", puzzleRow].map(id => ({ id: id, hidden: false })))
            Display.setUiScale(200)
            start()
            open()
            const held = row("continue")
            const room = 16 * tc.shell.u                // its raise and its scale
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(held, "raise", 8 * tc.shell.u)
            Theme.motionFactor = 1.0                    // the glide is the subject
            const seen = ({})
            for (const id of ["pinned", "added", puzzleRow])
                row(id).placeChanged.connect(() => seen[id].push(row(id).place))
            for (const key of [Qt.Key_Down, Qt.Key_Down, Qt.Key_Down, Qt.Key_Up, Qt.Key_Escape]) {
                const was = held.y
                const drawn = ({})
                const at = order().indexOf("continue")
                const passed = order()[key === Qt.Key_Down ? at + 1 : at - 1]
                for (const id of ["pinned", "added", puzzleRow]) {
                    seen[id] = []
                    drawn[id] = row(id).place
                }
                keyClick(key)
                tryVerify(() => held.y !== was)
                for (let i = 0; i < 25; ++i) {
                    const top = held.mapToItem(pane.viewport, 0, 0).y
                    verify(top >= -room && top + held.height <= pane.viewport.height + room, "after key " + key + ": " + top + " of " + pane.viewport.height)
                    wait(16)
                }
                const end = row(passed).place
                verify(seen[passed].some(p => (p - drawn[passed]) * (p - end) < 0), "after key " + key + " it glided: " + drawn[passed] + " " + seen[passed])
            }
        }

        // Dropped, and the changed Home is not read yet: the chip is dim and picks nothing up, without a sound.
        function test_no_second_move_before_the_first_is_in() {
            start()
            open()
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Down)
            homeCallSpy.clear()
            Library.mockHoldHome(true)
            keyClick(Qt.Key_Return)
            tryCompare(homeCallSpy, "count", 1)
            verify(chip("continue").activeFocus && !chip("continue").usable)
            compare(hints(), "Back")
            const selects = SoundPlayer.selectCount
            keyClick(Qt.Key_Return)
            verify(!row("continue").lifted)
            compare(SoundPlayer.selectCount, selects)
            Library.mockHomeDelayed("p2", 1)            // it is read now
            tryVerify(() => chip("continue").usable)
            compare(hints(), "Move,Back")
            keyClick(Qt.Key_Return)
            verify(row("continue").lifted)
            compare(SoundPlayer.selectCount, selects + 1)
        }

        // One step passes a hidden row too: it is listed here.
        function test_the_chip_moves_the_row() {
            Library.mockSetHomeRows("p2", fourRows)
            start()
            const items = hideThree()
            open()
            homeCallSpy.clear()
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Right)
            const held = row("continue")
            keyClick(Qt.Key_Return)
            verify(chip("continue").activeFocus)
            compare(hints(), "Move,Drop,Cancel")
            compare(tc.shell.hintList[0].actions, ["up", "down"])
            const badge = findChild(pane, "rowHomeMoving_continue")
            verify(badge.visible)
            compare(badge.text, "Moving · 2/4", "the hidden row is listed here, so it counts")
            const track = findChild(held, "switchTrack")
            const at = track.x
            tryCompare(held, "scale", 1.02)
            tryCompare(held, "raise", 8)
            compare(findChild(held, "rowFill").border.width, 4, "the ring is the row's")
            tryVerify(() => Qt.colorEqual(findChild(held, "rowFill").color, Theme.glassOpaque))
            compare(held.opacity, 1)
            tryCompare(row("added"), "opacity", Theme.peekOpacity)
            tryCompare(hiddenRow(items[0].id), "opacity", Theme.peekOpacity)
            compare(chip("continue").Accessible.name, "Continue playing, moving, 2 of 4. Up and down to move, A to drop, B to cancel")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            compare(order(), ["added", puzzleRow, "pinned", "continue"])
            compare(badge.text, "Moving · 4/4")
            compare(track.x, at, "the badge pushes nothing")
            keyClick(Qt.Key_Down)
            compare(order(), ["added", puzzleRow, "pinned", "continue"], "the last place: not into the hidden items")
            keyClick(Qt.Key_Up)
            compare(order(), ["added", puzzleRow, "continue", "pinned"], "above the hidden row")
            verify(row("continue") === held && chip("continue").activeFocus)
            compare(homeCallSpy.count, 0)
            accept()
            compare(lastCall(), "MoveHomeRow continue show")
            compare(homeCallSpy.count, 1)
            compare(stored(), ["added", puzzleRow, "continue", "pinned"])
            compare(order(), stored())
            verify(chip("continue").activeFocus)
            compare(hints(), "Move,Back")
            tryCompare(held, "scale", 1)
            tryCompare(row("added"), "opacity", 1)
            tryVerify(() => topOf(held) > topOf(row(puzzleRow)) && topOf(held) < topOf(row("pinned")))
            verify(held.checked, "its switch was not touched")
        }

        function test_a_cancelled_move_data() {
            return [{ tag: "Back" }, { tag: "the Hub" }, { tag: "refused" }, { tag: "sign-out" }]
        }
        function test_a_cancelled_move(data) {
            start()
            open()
            const before = order()
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Down)
            compare(order(), ["pinned", "continue", "added"])
            if (data.tag === "sign-out") {
                Profiles.lock()
                tryCompare(Profiles, "activeProfile", "")
                compare(homeCallSpy.count, 0)
                return
            }
            if (data.tag === "Back") {
                keySender.hold(host.Window.window, Qt.Key_Escape, 4)
            } else if (data.tag === "the Hub") {
                keyClick(Qt.Key_HomePage)
                tryVerify(() => find("systemActions").activeFocus)
                compare(order(), before)
                keyClick(Qt.Key_Escape)
            } else {
                Library.mockFailHomeCalls(["MoveHomeRow"])
                accept()
                tryVerify(() => toasts().length === 1)
                compare(toasts(), ["Continue playing was not changed/Try again."])
            }
            tryVerify(() => chip("continue").activeFocus)
            compare(order(), before)
            compare(stored(), before)
            compare(homeCallSpy.count, data.tag === "refused" ? 1 : 0)
            tryCompare(row("pinned"), "opacity", 1)
            compare(hints(), "Move,Back")
        }

        // It takes every other key: no switch, no section, no way out of the pane.
        function test_a_lifted_row_takes_every_other_key() {
            start()
            open()
            const before = order()
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            for (const key of [Qt.Key_Left, Qt.Key_Right, Qt.Key_Menu, Qt.Key_PageUp, Qt.Key_PageDown, Qt.Key_Tab]) {
                keyClick(key)
                verify(chip("continue").activeFocus && row("continue").lifted, "after key " + key)
            }
            compare(order(), before)
            compare(tc.shell.currentPage, "settings")
        }

        // The rows glide, and what the lifted one draws outside itself is not cut at the pane's edge.
        function test_a_lifted_row_glides_uncut() {
            start()
            open()
            const held = row("continue")
            const first = topOf(held)
            const clip = held.parent.parent.parent.parent
            verify(clip.clip)
            compare(clip.mapToItem(pane, 0, 0).x, 0)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryVerify(() => topOf(held) === first - 8)
            verify(clip.mapToItem(pane, 0, 0).x <= -held.width * 0.01, "the sides")
            verify(clip.mapToItem(pane, 0, 0).y <= -9, "the top")
            Theme.motionFactor = 1.0                    // the glide is the subject
            const seen = []
            held.placeChanged.connect(() => seen.push(held.place))
            keyClick(Qt.Key_Down)
            tryVerify(() => topOf(held) === first + 100 - 8)
            verify(seen.some(p => p > 0 && p < 100), "it glided: " + seen)
            keyClick(Qt.Key_Return)
            tryVerify(() => clip.mapToItem(pane, 0, 0).x === 0, 2000, "cut at the edge again")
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
                    { tag: "720", w: 1280, h: 720, lang: "en" }, { tag: "150", w: 1920, h: 1080, lang: "en", scale: 150 },
                    { tag: "200", w: 1920, h: 1080, lang: "en", scale: 200 },
                    { tag: "200-tr", w: 1920, h: 1080, lang: "tr", scale: 200 }]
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
            Display.setUiScale(data.scale ?? 0)
            Library.mockSetHomeRows("p2", ["continue", "pinned", "added", puzzleRow].map(id => ({ id: id, hidden: false })))
            start()
            open()
            save("rest")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Right)
            save("chip")
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Up)
            save("lifted")
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Left)
            keyClick(Qt.Key_Up)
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
