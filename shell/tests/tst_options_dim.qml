import QtQuick
import QtTest
import RuyaShell
import "SettingsNav.js" as SettingsNav

// The light dim behind an open Options menu and the options mark on the focused item (04 §5 "Options menu", RUY-2041), on the
// real surfaces: a card of Home, the hero's pill, Games, Apps and a Bluetooth device's row. The dim is measured on the
// picture: the same screen with and without the layer. The menu's own numbers are in tst_options_menu, the mark's on a row in
// tst_setting_row_options. Signs in as "Ada" (p2, no PIN).
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }
    // A window of an app.
    Component { id: windowComponent; Item { property string appId: "org.example.Racer" } }

    TestCase {
        id: tc
        name: "OptionsDim"
        when: windowShown

        property Shell shell: null

        function find(name) { return findChild(tc.shell, name) }
        function menu() { return find("optionsMenu") }
        function dim() { return findChild(menu(), "optionsDim") }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            host.width = 1280
            host.height = 720
            DeviceSettings.reducedMotion = true         // two pictures of one screen: nothing drifts between them
            Library.resetMockForTests("")
            Session.mockReset()
            Store.mockReset()
            Bluetooth.mockReset()
            tryVerify(() => Bluetooth.powered && !Bluetooth.discovering && Bluetooth.devices.length === 3)
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }

        function cleanup() {
            Display.setUiScale(0)
            DeviceSettings.reducedMotion = false
            DeviceSettings.language = "en"
            DeviceSettings.theme = "dreamglass"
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
            tryVerify(() => Library.available && Library.items.length === 10)
            tryVerify(() => find("homePlay").activeFocus, 2000, "Play takes focus after sign-in")
        }

        function goTo(name) {
            tryVerify(() => find(name) !== null, 3000, name + " exists")
            for (let i = 0; i < 25 && !find(name).activeFocus; ++i)
                keyClick(Qt.Key_Down)
            verify(find(name).activeFocus, name + " has the focus")
        }

        // From Home's hero to an item of `surface` that has a menu; the item.
        function toItem(surface) {
            switch (surface) {
            case "home":
                keyClick(Qt.Key_Down)
                tryVerify(() => find("homeRow_continue").focused, 2000)
                return find("homeRow_continue").currentItem
            case "title":
                keyClick(Qt.Key_Down)
                keyClick(Qt.Key_Up)
                tryVerify(() => find("homeRow_continue").titleFocused, 2000)
                return find("homeRowPill_continue")
            case "games":
            case "apps":
                keyClick(Qt.Key_PageDown)
                if (surface === "apps")
                    keyClick(Qt.Key_PageDown)
                tryCompare(tc.shell, "currentPage", surface)
                tryVerify(() => find(surface + "Grid").activeFocus, 2000)
                return find(surface + "Grid").currentItem
            case "bluetooth":
                tc.shell.openPage("settings")
                tryVerify(() => find("categoryList") && find("categoryList").activeFocus, 2000)
                SettingsNav.select(tc, "bluetooth")
                keyClick(Qt.Key_Right)
                tryVerify(() => find("rowBtPower").activeFocus, 2000)
                goTo("btDev_bt-pad-old")
                return find("btDev_bt-pad-old")
            }
            return find("homePlay")
        }

        function openMenu() {
            keyClick(Qt.Key_Menu)
            tryVerify(() => menu().shown && menu().opacity === 1, 2000, "the menu is open")
        }

        // Every options mark on the screen that shows.
        function marksIn(item, found) {
            if (!item.visible)
                return found
            if (item.objectName === "cardOptionsMark" || item.objectName === "rowOptionsMark"
                    || item.objectName.startsWith("homeRowMark_"))
                found.push(item)
            for (const child of item.children)
                marksIn(child, found)
            return found
        }
        function marks() { return marksIn(tc.shell, []).length }
        function hintSaysOptions() { return find("hintBar").hints.some(h => h.text === "Options") }

        // ---- the dim ----

        // How a pixel of the dimmed picture relates to the plain one: "dim" (70 %), "bright" (the same), "black" (no telling).
        function change(before, after, x, y) {
            const a = [before.red(x, y), before.green(x, y), before.blue(x, y)]
            const b = [after.red(x, y), after.green(x, y), after.blue(x, y)]
            if (Math.max(...a) < 20)
                return "black"
            if (a.every((v, i) => Math.abs(b[i] - 0.7 * v) <= 3))
                return "dim"
            return a.every((v, i) => Math.abs(b[i] - v) <= 1) ? "bright" : a + " -> " + b
        }

        function onSheet(sheet, x, y) {
            return x > sheet.x - 2 && x < sheet.x + sheet.width + 2 && y > sheet.y - 2 && y < sheet.y + sheet.height + 2
        }

        // The whole screen but the item, the sheet and the hint bar is 30 % darker, and those are not.
        function verifyDimmed(item) {
            const layer = dim()
            verify(layer.visible)
            // The two pictures tell the dim only if nothing else moved between them (a Settings pane may still glide to
            // the focused row): the plain one is taken again after, and must be the same.
            let before, after, again   // not in the arrow: a local there blinds qmllint for the whole file
            tryVerify(() => {
                layer.visible = false
                before = grabImage(tc.shell)
                layer.visible = true
                after = grabImage(tc.shell)
                layer.visible = false
                again = grabImage(tc.shell)
                layer.visible = true
                return again.equals(before)
            }, 3000, "the page is at rest")

            // The item as it is drawn, worked out from its centre: of a card its art alone, a caption under it is dimmed.
            const card = item as CardBase
            const drawn = card ? Theme.focusScale : 1
            const c = item.mapToItem(tc.shell, item.width / 2, item.height / 2)
            const left = c.x - item.width * drawn / 2
            const right = c.x + item.width * drawn / 2
            const top = c.y - item.height * drawn / 2
            const bottom = top + (card ? card.artHeight : item.height) * drawn
            const middle = (top + bottom) / 2
            const sheet = findChild(menu(), "optionsSheet")
            const floor = find("hintShade").y
            const seen = { dim: 0, bright: 0 }
            for (let y = 3; y < floor; y += 7) {
                for (let x = 3; x < tc.shell.width; x += 11) {
                    if (onSheet(sheet, x, y))
                        continue
                    const out = x < left - 2 || x > right + 2 || y < top - 2 || y > bottom + 2
                    // Inside, clear of the round corners: the middle of the item's height.
                    const inside = x > left + 2 && x < right - 2 && Math.abs(y - middle) < (bottom - top) / 8
                    if (!out && !inside)
                        continue
                    const is = change(before, after, x, y)
                    if (is === "black")
                        continue
                    compare(is, out ? "dim" : "bright", "at " + x + "," + y)
                    seen[is] += 1
                }
            }
            verify(seen.dim > 200, "the page was measured: " + seen.dim)
            verify(seen.bright > 10, "the item was measured: " + seen.bright)
            // To the item's very edge: bright one pixel inside, dim one outside.
            for (const at of [[left + 2, middle, "bright"], [left - 2, middle, "dim"], [c.x, top + 2, "bright"], [c.x, top - 2, "dim"],
                              [c.x, bottom - 2, "bright"], [c.x, bottom + 2, "dim"]]) {
                const x = Math.round(at[0])
                const y = Math.round(at[1])
                if (x < 0 || y < 0 || onSheet(sheet, x, y))
                    continue
                const is = change(before, after, x, y)
                verify(is === at[2] || is === "black", "edge " + at[2] + " at " + x + "," + y + ": " + is)
            }
            // The sheet lies over the dim: only what shows through its own colour (none over art) can be darker.
            const through = (1 - sheet.color.a) * 0.3 * 255 + 1
            for (let y = Math.ceil(sheet.y) + 6; y < sheet.y + sheet.height - 6; y += 7) {
                const x = Math.round(sheet.x + sheet.width / 2)
                verify(before.green(x, y) - after.green(x, y) <= through, "the sheet at " + x + "," + y)
            }
            const glyph = findChild(find("hintBar"), "hint_accept")
            const g = glyph.mapToItem(tc.shell, 0, glyph.height / 2)
            compare(change(before, after, Math.round(g.x + 5), Math.round(g.y)), "bright", "the hint bar")
        }

        function surfaces() {
            return ["home", "title", "hero", "games", "apps", "bluetooth"].map(s => ({ tag: s, surface: s }))
        }

        function test_the_screen_is_dimmed_but_the_item_data() { return surfaces() }
        function test_the_screen_is_dimmed_but_the_item(data) {
            start()
            const item = toItem(data.surface)
            verify(!dim().visible, "no dim without a menu")
            openMenu()
            verifyDimmed(item)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !dim().visible, 2000, "it goes with the sheet")
        }

        function test_the_item_stays_whole_at_125_percent_data() { return surfaces() }
        function test_the_item_stays_whole_at_125_percent(data) {
            start()
            Display.setUiScale(125)
            tryCompare(Theme, "uiScale", 1.25)
            const item = toItem(data.surface)
            openMenu()
            verifyDimmed(item)
        }

        // A row far down its pane, which has scrolled to it.
        function test_a_scrolled_settings_row_stays_whole() {
            Bluetooth.mockPopulate()
            start()
            Display.setUiScale(150)
            tryCompare(Theme, "uiScale", 1.5)
            toItem("bluetooth")
            const first = find("rowBtPower")
            const top = find("paneBluetooth").mapToItem(tc.shell, 0, 0).y
            verify(first.mapToItem(tc.shell, 0, first.height).y <= top, "the pane has scrolled")
            openMenu()
            verifyDimmed(find("btDev_bt-pad-old"))
        }

        // The last card of a row that has scrolled: the hole is where the card came to rest.
        function test_a_card_at_the_end_of_a_scrolled_row_stays_whole() {
            start()
            toItem("home")
            const row = find("homeRow_continue")
            for (let i = 0; i < 12; ++i)
                keyClick(Qt.Key_Right)
            verify(row.offset > 0, "the row has scrolled")
            openMenu()
            verifyDimmed(row.currentItem)
        }

        // ---- the grid's list changes under the open menu ----

        // The menu stays on its item at the item's new place, and the keys work after it.
        function verifyFollowed(grid, id, place) {
            tryCompare(grid, "currentIndex", place, 2000, "the cursor followed the item")
            compare(grid.currentItem.itemId, id)
            verify(menu().shown)
            compare(menu().anchor, grid.currentItem)
            wait(50)                                    // the sheet and the hole follow within a frame
            verifyDimmed(grid.currentItem)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !menu().visible, 2000)
            verify(grid.activeFocus)
            compare(grid.currentItem.itemId, id)
            keyClick(Qt.Key_Left)
            compare(grid.currentIndex, place - 1, "a key works again")
        }

        // Apps lists what runs first: an app that ends goes back behind the item whose menu is open.
        function test_an_app_that_ends_leaves_the_menu_on_its_item() {
            start()
            Library.resetMockForTests("apps")
            Session.launch("org.example.Terminal", "p2")
            tryVerify(() => Session.running.length === 1 && Session.running[0].state === "running")
            toItem("apps")
            const grid = find("appsGrid")
            const last = "flatpak:org.example.Terminal"
            tryVerify(() => grid.count === 11 && grid.ids[0] === last, 2000, "what runs comes first")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Right)
            compare(grid.currentIndex, 2)
            const id = grid.ids[2]
            openMenu()
            const before = grid.ids.join()
            Session.mockEndFromOutside(Session.running[0].instance)
            tryVerify(() => grid.ids.join() !== before, 2000, "the order changed")
            verify(grid.ids.indexOf(last) > 0)
            verifyFollowed(grid, id, grid.ids.indexOf(id))
        }

        function test_a_game_that_leaves_keeps_the_menu_on_its_item() {
            start()
            toItem("games")
            const grid = find("gamesGrid")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Right)
            const id = grid.ids[2]
            openMenu()
            Library.mockRemoveItem(grid.ids[0])
            tryVerify(() => grid.ids.indexOf(id) === 1, 2000, "the list is one shorter")
            verifyFollowed(grid, id, 1)
        }

        function test_the_menus_own_item_leaves_the_grid_data() { return [{ tag: "games" }, { tag: "apps" }] }
        function test_the_menus_own_item_leaves_the_grid(data) {
            start()
            if (data.tag === "apps")
                Library.resetMockForTests("apps")
            toItem(data.tag)
            const grid = find(data.tag + "Grid")
            tryVerify(() => grid.count > 2, 2000)
            keyClick(Qt.Key_Right)
            const next = grid.ids[2]
            openMenu()
            Library.mockRemoveItem(grid.ids[1])
            tryVerify(() => !menu().visible, 2000, "the menu closed with its item")
            tryVerify(() => grid.activeFocus, 2000)
            compare(grid.currentItem.itemId, next, "the next item took its place")
            keyClick(Qt.Key_Left)
            compare(grid.currentIndex, 0, "a key works")
        }

        // ---- never dark without a menu ----

        function test_the_dim_goes_when_the_item_goes_data() { return surfaces() }
        function test_the_dim_goes_when_the_item_goes(data) {
            DeviceSettings.reducedMotion = false
            start()
            toItem(data.surface)
            openMenu()
            verify(dim().visible)
            if (data.surface === "bluetooth")
                Bluetooth.forget("bt-pad-old")
            else
                Library.resetMockForTests("empty")
            tryVerify(() => !menu().shown, 2000, "the menu closed")
            tryVerify(() => !dim().visible, 2000, "and its dim with it")
            verify(!findChild(menu(), "optionsFollow").running, "nothing polls once it is gone")
        }

        function windowComesAndGoes() {
            const app = createTemporaryObject(windowComponent, host)
            tc.shell.addApp(app, "p2")
            verify(!menu().shown, "it closes as the window comes")
            verify(!menu().activeFocus)
            app.destroy()
            tryVerify(() => find("homePlay").activeFocus, 2000, "Home has its keys back")
        }
        function test_no_other_way_out_leaves_the_dim_data() {
            return [
                { tag: "guide", leave: () => keyClick(Qt.Key_HomePage) },
                { tag: "sign-out", leave: () => Profiles.lock() },
                { tag: "a row that opens a page", leave: () => { keyClick(Qt.Key_Down); keyClick(Qt.Key_Return) } },
                { tag: "a window in front", leave: () => windowComesAndGoes() }
            ]
        }
        function test_no_other_way_out_leaves_the_dim(data) {
            DeviceSettings.reducedMotion = false
            start()
            toItem("home")
            openMenu()
            data.leave()
            tryVerify(() => !menu().shown, 2000)
            tryVerify(() => !dim().visible, 2000)
            verify(!findChild(menu(), "optionsFollow").running)
        }

        // ---- the mark ----

        // One mark where the hint bar says Options, none where it does not; the hero's pills never have one (04 §5).
        function verifyMark(where, expected) {
            tryVerify(() => hintSaysOptions() === expected, 2000, where + ": the hint bar's Options is " + expected)
            compare(marks(), expected ? 1 : 0, where)
        }

        function test_the_mark_is_there_where_the_hint_says_options_data() {
            return surfaces().filter(s => s.surface !== "hero")
        }
        function test_the_mark_is_there_where_the_hint_says_options(data) {
            start()
            compare(marks(), 0, "the hero's pill has none")
            toItem(data.surface)
            verifyMark("focused", true)
            openMenu()
            compare(marks(), 0, "it goes while the menu is open")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !menu().visible, 2000)
            verifyMark("after the menu", true)
            keyClick(data.surface === "bluetooth" ? Qt.Key_Up : Qt.Key_Right)
            verifyMark("the next item", true)
            // Off the items: the row or the nav above them.
            for (let i = 0; i < 8 && hintSaysOptions(); ++i)
                keyClick(Qt.Key_Up)
            if (data.surface !== "home")
                verifyMark("above the items", false)
            else
                compare(marks(), 0, "the hero has the focus")
        }

        function test_the_mark_goes_for_the_hold_ring_data() { return [{ tag: "home" }, { tag: "games" }, { tag: "apps" }] }
        function test_the_mark_goes_for_the_hold_ring(data) {
            start()
            const card = toItem(data.tag)
            compare(marks(), 1)
            keyPress(Qt.Key_Return)
            compare(marks(), 1, "not before the ring")
            tryVerify(() => card.holdShown, 2000)
            compare(marks(), 0, "the ring has the same glyph")
            tryVerify(() => menu().shown, 3000)
            keyRelease(Qt.Key_Return)
            compare(marks(), 0)
        }

        // ---- screenshots (dev.ps1 shots) ----

        function test_zz_shot_data() {
            const out = []
            for (const s of ["home", "games", "apps", "bluetooth"]) {
                for (const v of [["dreamglass", "en"], ["dreamglass", "tr"], ["daylight", "en"], ["daylight", "tr"]])
                    out.push({ tag: s + "-" + v[0] + "-" + v[1], surface: s, theme: v[0], lang: v[1] })
            }
            return out
        }
        function test_zz_shot(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            host.width = 1920
            host.height = 1080
            DeviceSettings.reducedMotion = false
            DeviceSettings.theme = data.theme
            DeviceSettings.language = data.lang
            start()
            toItem(data.surface)
            wait(900)
            grabImage(tc.shell).save(shotsDir + "/" + "options-dim-" + data.tag + "-closed.png")
            openMenu()
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/" + "options-dim-" + data.tag + "-open.png")
        }
    }
}
