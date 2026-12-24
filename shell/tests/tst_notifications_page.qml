import QtQuick
import QtTest
import RuyaShell

// The bell's page as it stands on a TV (RUY-2138, 04 §5.5 "Notifications page"): the list and the cover beside it at every UI
// size, the whole rows, and the screenshots. What the keys do is tst_notifications.
Item {
    id: host
    width: 1920
    height: 1080

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    TestCase {
        id: tc
        name: "NotificationsPage"
        when: windowShown

        property Shell shell: null
        readonly property double t0: Date.UTC(2026, 10, 13, 15, 0, 0)
        readonly property string hopper: "play.com.example.starhopper"

        function find(name) { return findChild(tc.shell, name) }
        function part(name) { return findChild(find("page_notifications"), name) }
        function view() { return part("centreView") }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            NotificationCentre.mockReset()
            Library.resetMockForTests("play")
            Notifications.durationMs = 60000
        }
        function cleanup() {
            Display.setUiScale(0)
            tryCompare(Theme, "uiScale", 1)
            DeviceSettings.language = "en"
            DeviceSettings.theme = "dreamglass"
            Notifications.durationMs = Theme.toastMs
            const keys = Object.keys(Notifications.keyed)
            for (let i = 0; i < keys.length; ++i)
                Notifications.remove(keys[i])
            dropToasts()
            NotificationCentre.mockReset()
            NotificationCentre.mockSetNow(-1)
            host.width = 1920
            host.height = 1080
        }
        function dropToasts() {
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }

        // Signed in as Ada (no PIN) with `items`, the oldest first.
        function start(items) {
            tc.shell = createTemporaryObject(shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            tryVerify(() => find("profileList").activeFocus, 2000)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(Profiles, "activeProfile", "p2")
            tryCompare(NotificationCentre, "profile", "p2")
            tryCompare(NotificationCentre, "loaded", true)
            tryVerify(() => Library.item("flatpak:" + tc.hopper).id !== undefined)
            for (let i = 0; i < items.length; ++i) {
                const it = items[i]
                NotificationCentre.mockSetNow(tc.t0 - (items.length - i) * 7 * 60000)
                if (it.pinned)
                    Notifications.keep("pinned" + i, it.title, it.kind, it.icon ?? "", it.body ?? "", { pinned: true, actions: it.actions ?? [] })
                else
                    NotificationCentre.post({ title: it.title, body: it.body ?? "", kind: it.kind, icon: it.icon ?? "", appId: it.appId ?? "",
                                              source: "system", actions: it.actions ?? [] })
            }
            tryCompare(NotificationCentre, "count", items.length)
            NotificationCentre.mockSetNow(tc.t0)
            dropToasts()
        }
        function openPage() {
            tc.shell.openPage("notifications", {})
            tryVerify(() => find("pageSlot_notifications") !== null && find("pageSlot_notifications").settled, 3000)
            tryVerify(() => view().activeFocus, 2000)
        }
        function scaleTo(percent) {
            Display.setUiScale(percent)
            tryCompare(Theme, "uiScale", percent / 100)
        }
        function plain(n) {
            const out = []
            for (let i = n; i > 0; --i)
                out.push({ title: "Item " + i, kind: "info" })
            return out
        }
        function shownRows() {
            const list = part("centreList")
            const out = []
            for (let i = 0; i < list.count; ++i) {
                const row = list.itemAtIndex(i)
                if (row && row.visible && row.y + row.height > list.contentY && row.y < list.contentY + list.height)
                    out.push(row)
            }
            return out
        }

        // The place of the list and the cover, by the numbers of 04 §5.5.
        function test_the_list_and_the_cover_at_1080p() {
            start(plain(7).concat([{ title: "Star Hopper is ready", kind: "success", appId: tc.hopper }]))
            openPage()
            const list = view(), cover = part("notificationsCover")
            compare(list.mapToItem(tc.shell, 0, 0).x, 96)
            compare(list.width, 1251)
            compare(cover.width, 405)
            compare(cover.height, 608)
            compare(cover.mapToItem(tc.shell, cover.width, 0).x, 1824, "on the safe area's edge")
            compare(cover.mapToItem(tc.shell, 0, 0).y, list.mapToItem(tc.shell, 0, 0).y, "top on the list's")
            verify(part("centreQuietRow").visible)
            compare(shownRows().length, 4, "Quiet mode and four items")
            compare(shownRows()[0].height, 112)
        }

        // Quiet mode in view is the top of the list: no cue there, and the last row in view is dimmed while more lie beyond.
        function test_the_cue_at_the_edges() {
            start(plain(5).concat([{ title: "Pinned", kind: "warning", pinned: true }]))
            openPage()
            const list = part("centreList")
            const dimmed = () => shownRows().filter(r => r.opacity < 1).map(r => r.index).join()
            keyClick(Qt.Key_Down)
            compare(list.contentY, list.originY)
            verify(part("centreQuietRow").visible)
            tryVerify(() => dimmed() === "3", 2000, "only the last in view: " + dimmed())
        }

        // The cover is the focused item's; an item without art has a plate with its glyph, Quiet mode nothing.
        function test_the_cover_follows_the_focus() {
            start([{ title: "Drive inserted", kind: "info", icon: "usb" }, { title: "Star Hopper is ready", kind: "success", appId: tc.hopper }])
            openPage()
            const cover = part("notificationsCover")
            const front = () => findChild(cover, "sideCover_" + cover.front)
            tryVerify(() => front().opacity === 1, 2000)
            verify(findChild(front(), "sideCoverArt").visible)
            compare(findChild(front(), "sideCoverArt").appId, "flatpak:" + tc.hopper)
            verify(!findChild(front(), "sideCoverPlate").visible)
            const was = front()
            keyClick(Qt.Key_Down)
            verify(front() !== was, "the next one fades in over it")
            tryVerify(() => findChild(front(), "sideCoverPlate").visible, 2000)
            compare(findChild(front(), "sideCoverGlyph").name, "usb")
            tryVerify(() => front().opacity === 1 && was.opacity === 0, 2000)
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Up)
            compare(view().focusId, "", "Quiet mode")
            tryVerify(() => front().opacity === 0, 2000, "nothing beside it")
            verify(cover.Accessible.ignored && !cover.activeFocusOnTab)
        }

        // From 125 % there is no cover and the list is at most 1200 u; the rows stay whole and inside the page's place.
        function test_ui_sizes_data() {
            return [{ tag: "100", percent: 100, cover: true }, { tag: "125", percent: 125 },
                    { tag: "150", percent: 150 }, { tag: "200", percent: 200, noTitle: true }]
        }
        function test_ui_sizes(data) {
            start(plain(9))
            scaleTo(data.percent)
            openPage()
            const page = find("page_notifications"), list = part("centreList")
            compare(part("notificationsCover").visible, data.cover === true)
            if (!data.cover)
                verify(list.width <= 1200 * page.u + 0.5 && list.width <= page.width - 2 * page.marginX + 0.5, "" + list.width)
            compare(page.titleGone, data.noTitle === true)
            const top = list.mapToItem(tc.shell, 0, 0).y
            if (data.noTitle)
                fuzzyCompare(top, page.topBarFoot + Theme.spaceS * page.u, 1, "right under the top bar")
            else
                verify(top >= page.topBarFoot + 40 * page.u, "under the title")
            verify(shownRows().length + (part("centreQuietRow").visible ? 1 : 0) >= 2, "two rows at least")
            for (let i = 0; i < 8; ++i) {
                keyClick(Qt.Key_Down)
                for (const row of shownRows())
                    verify(row.y >= list.contentY - 0.5 && row.y + row.height <= list.contentY + list.height + 0.5, "whole rows only")
                verify(shownRows().some(r => r.itemId === view().focusId), "the focused row is drawn")
            }
        }

        // The empty state: in the middle of the place, its words clear of the shade over the hint bar at every UI size.
        function test_the_empty_state_data() { return [{ tag: "100", percent: 100, glyph: true }, { tag: "200", percent: 200 }] }
        function test_the_empty_state(data) {
            start([])
            scaleTo(data.percent)
            openPage()
            verify(part("centreEmpty").visible)
            compare(part("centreEmptyGlyph").visible, data.glyph === true)
            const page = find("page_notifications"), words = part("centreEmptyText"), quiet = part("centreQuiet")
            fuzzyCompare(words.mapToItem(tc.shell, words.width / 2, 0).x, 960, 1)
            verify(words.mapToItem(page, 0, words.height).y <= view().mapToItem(page, 0, view().height).y - Theme.spaceXxl * page.u + 0.5)
            verify(part("centreEmptyTitle").mapToItem(page, 0, 0).y >= quiet.mapToItem(page, 0, quiet.height).y, "under Quiet mode")
        }

        // An item that arrives while the list is at its top is in view, above the focused one.
        function test_an_arrival_is_in_view_at_the_top() {
            start(plain(9))
            openPage()
            const list = part("centreList"), focused = view().focusId
            NotificationCentre.post({ title: "Arrived", kind: "info", source: "system" })
            tryCompare(list, "count", 10)
            tryVerify(() => list.itemAtIndex(0) !== null && list.itemAtIndex(0).visible, 2000)
            compare(list.itemAtIndex(0).item.title, "Arrived")
            compare(list.contentY, list.originY)
            compare(view().focusId, focused, "the focus stays on its item")
        }

        // Notes in `seen` the lines of `text` that are whole in the list now, clear of the hint shade.
        function noteLines(text, list, seen) {
            const line = text.height / text.lineCount
            const top = text.mapToItem(list, 0, 0).y
            const foot = list.height - Theme.spaceXxl * tc.shell.u
            for (let i = 0; i < text.lineCount; ++i) {
                if (top + i * line >= -0.5 && top + (i + 1) * line <= foot + 0.5)
                    seen[text.objectName + i] = true
            }
        }

        // A pinned item is never cut, so at 200 % it can be taller than the list: it is drawn from its top, Down and Up scroll
        // through it before they leave it, and every line of it is whole and clear of the hint shade at one of the stops.
        function test_a_row_taller_than_the_list_is_read_whole() {
            const words = n => Array(n).fill("notice").join(" ")
            start(plain(2).concat([{ title: words(19), body: words(40), kind: "warning", pinned: true }]))
            scaleTo(200)
            openPage()
            const list = part("centreList"), row = view().currentRow, tall = view().focusId
            tryVerify(() => row.height > list.height, 2000, row.height + " in " + list.height)
            verify(row.visible && row.focused, "the focused row is drawn")
            tryVerify(() => Math.abs(row.y - list.contentY) <= 0.5, 2000, "from its top")
            const body = findChild(row, "notificationBody"), title = findChild(row, "notificationTitle")
            verify(!body.truncated && !title.truncated)
            const seen = {}
            noteLines(title, list, seen)
            noteLines(body, list, seen)
            for (let i = 0; i < 9; ++i) {
                keyClick(Qt.Key_Down)
                if (view().focusId !== tall)
                    break
                verify(row.visible)
                noteLines(title, list, seen)
                noteLines(body, list, seen)
            }
            compare(Object.keys(seen).length, title.lineCount + body.lineCount, "every line was whole on the screen")
            verify(view().focusId !== tall, "then Down goes on to the next item")
            // Back up: it starts at its top again, and Up from there is Quiet mode.
            keyClick(Qt.Key_Up)
            compare(view().focusId, tall)
            fuzzyCompare(list.contentY, row.y, 0.5)
            keyClick(Qt.Key_Down)
            verify(list.contentY > row.y + 1)
            keyClick(Qt.Key_Up)
            compare(view().focusId, tall)
            fuzzyCompare(list.contentY, row.y, 0.5, "Up reads back first")
            keyClick(Qt.Key_Up)
            compare(view().focusId, "")
        }

        // Rows that go from a list scrolled to its end leave no empty place while more lie above.
        function test_a_scrolled_list_follows_when_rows_go() {
            start(plain(8))
            openPage()
            for (let i = 0; i < 7; ++i)
                keyClick(Qt.Key_Down)
            const list = part("centreList")
            verify(list.contentY > list.originY)
            for (let i = 0; i < 5; ++i) {
                NotificationCentre.dismiss(Number(view().focusId))
                tryCompare(NotificationCentre, "count", 7 - i)
            }
            tryCompare(list, "count", 3)
            tryVerify(() => Math.abs(list.contentY - list.originY) <= 0.5, 2000, "all three fit: the list is at its top")
            compare(shownRows().length, 3)
        }

        // The item's menu: over the big cover it is opaque, its right edge on the safe area, its top on the row's.
        function test_the_menu_beside_the_row() {
            start(plain(3))
            openPage()
            keyClick(Qt.Key_Menu)
            const menu = find("optionsMenu")
            tryVerify(() => menu.shown, 2000)
            verify(menu.overArt)
            const row = view().currentRow
            compare(menu.placedSide, "edge")
            compare(menu.placedX + menu.sheetWidth, 1824)
            fuzzyCompare(menu.placedY, row.mapToItem(tc.shell, 0, 0).y, 1)
            compare(menu.holeRadius, Theme.radiusL, "the hole in the dim has the row's corners")
            compare(menu.hole.height, row.height)
        }

        // ---- screenshots (dev.ps1 shots) ----

        function test_zz_page_data() {
            const out = []
            for (const lang of ["en", "tr"]) {
                for (const theme of ["dreamglass", "daylight"]) {
                    for (const height of [1080, 720])
                        out.push({ tag: theme + "-" + height + "-" + lang, theme: theme, height: height, tr: lang === "tr", percent: 100 })
                }
                out.push({ tag: "dreamglass-1080-200-" + lang, theme: "dreamglass", height: 1080, tr: lang === "tr", percent: 200 })
            }
            out.push({ tag: "aurora-1080-en", theme: "aurora", height: 1080, tr: false, percent: 100 })
            return out
        }
        function test_zz_page(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const say = (en, tr) => data.tr ? tr : en
            host.width = data.height * 16 / 9
            host.height = data.height
            DeviceSettings.theme = data.theme
            DeviceSettings.language = data.tr ? "tr" : "en"
            start([
                { kind: "success", title: say("Wallpaper added", "Duvar kağıdı eklendi") },
                { kind: "error", appId: "org.example.Racer", title: say("Turbo Racer failed", "Turbo Racer indirilemedi"),
                  body: say("Not enough space. Free up 1.2 GB.", "Yeterli alan yok. 1,2 GB yer açın.") },
                { kind: "info", icon: "usb", title: say("Drive inserted", "Sürücü takıldı"), body: "KINGSTON",
                  actions: [{ id: "settings:storage", label: say("Open Settings", "Ayarları aç") }] },
                { kind: "warning", icon: "sports_esports", title: say("DualSense lost its connection unexpectedly", "DualSense yanıt vermeyi bıraktı ve bağlantısı kesildi"),
                  body: say("Hold the PS button to connect it again, or plug it in with a USB cable.", "Yeniden bağlamak için PS düğmesine basılı tutun veya USB kablosuyla takın.") },
                { kind: "success", appId: tc.hopper, title: say("Star Hopper is ready", "Star Hopper hazır"), body: say("Installed", "Yüklendi") },
                { kind: "warning", icon: "system_update", pinned: true, title: say("Restart to finish the update", "Güncelleme için yeniden başlatın"),
                  body: say("RuyaOS 0.0.107 is ready", "RuyaOS 0.0.107 hazır"), actions: [{ id: "restart", label: say("Restart now", "Şimdi yeniden başlat") }] }
            ])
            scaleTo(data.percent)
            openPage()
            const save = what => {
                wait(900)
                grabImage(tc.shell).save(shotsDir + "/" + "notifications-page-" + what + "-" + data.tag + ".png")
            }
            keyClick(Qt.Key_Down)
            save("1-game")
            keyClick(Qt.Key_Menu)
            tryVerify(() => find("optionsMenu").shown, 2000)
            save("2-menu")
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            save("3-plate")
            NotificationCentre.dismissAll()
            Notifications.remove("pinned5")
            tryCompare(NotificationCentre, "count", 0)
            save("4-empty")
        }

        // A pinned item taller than the list at 200 %: its first stop and its last.
        function test_zz_tall_data() { return [{ tag: "en", tr: false }, { tag: "tr", tr: true }] }
        function test_zz_tall(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            DeviceSettings.language = data.tr ? "tr" : "en"
            const once = data.tr ? "Konsol çok ısındı. Havalandırma deliklerini açın ve konsolu serin bir yere koyun."
                                 : "The console is too hot. Clear its vents and move it to a cooler place."
            start(plain(2).concat([{ title: data.tr ? "Konsol çok sıcak" : "The console is too hot", body: Array(6).fill(once).join(" "), kind: "error", icon: "device_thermostat", pinned: true }]))
            scaleTo(200)
            openPage()
            wait(900)
            grabImage(tc.shell).save(shotsDir + "/" + "notifications-page-5-tall-top-" + data.tag + ".png")
            for (let i = 0; i < 8 && part("centreList").readOn(1); ++i)
                wait(50)
            wait(500)
            grabImage(tc.shell).save(shotsDir + "/" + "notifications-page-5-tall-end-" + data.tag + ".png")
        }
    }
}
