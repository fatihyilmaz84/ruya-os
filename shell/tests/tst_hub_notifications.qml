import QtQuick
import QtTest
import RuyaShell
import "SettingsNav.js" as SettingsNav
import "HubKeys.js" as HubKeys

// The Hub's Notifications tab and Settings > Notifications (RUY-2035, RUY-414, 02 §1.2/§1.6): the tab's rows, focus and keys
// (every item in the page's order, the first one focused; A, the Options menu, clearing), what makes the items read, the whole
// text, an app's action going back to the app, quiet hours on a fake clock, the per-source switches, the settings rows (Show each
// for drives the toast time, Clear history asks first). Mock backends; signs in as Ada (p2); controller keys only.
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    // A window of an app that takes every key, like a game.
    Component {
        id: appComponent
        Item {
            objectName: "standInApp"
            property string appId: "org.example.Racer"
            Keys.onPressed: event => event.accepted = true
        }
    }

    // A "game" with something to look at behind the Hub (screenshots).
    Component {
        id: pictureAppComponent
        Rectangle {
            objectName: "standInApp"
            property string appId: "org.example.Racer"
            color: "steelblue"
            Keys.onPressed: event => event.accepted = true
            Rectangle { anchors { left: parent.left; right: parent.right; bottom: parent.bottom } height: parent.height / 3; color: "darkgreen" }
            Rectangle { x: parent.width * 0.55; y: parent.height * 0.2; width: parent.width * 0.2; height: width; radius: width / 2; color: "gold" }
        }
    }

    // The Hub's list alone, with rows that do nothing.
    Component {
        id: listComponent
        HubRowList {
            property var names: []
            width: 688
            height: 700
            rows: names.map(n => ({ key: n, label: n, kind: "action", activate: () => {} }))
        }
    }

    SignalSpy { id: launchedSpy; target: Session; signalName: "launchFinished" }
    SignalSpy { id: settingSpy; target: NotificationCentre; signalName: "settingFinished" }

    TestCase {
        id: tc
        name: "HubNotifications"
        when: windowShown

        property Shell shell: null
        // 2026-11-13 15:00 UTC: a fixed day for the ages and the quiet hours.
        readonly property double t0: Date.UTC(2026, 10, 13, 15, 0, 0)

        function find(name) { return findChild(tc.shell, name) }
        function menu() { return find("systemPanel") }
        function focusedKey() { return menu().currentKey }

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
            tryVerify(() => Library.available)
            tryVerify(() => Library.items.length === 10)
            tryVerify(() => find("homePlay").activeFocus, 2000, "Play takes focus after sign-in")
            tryCompare(NotificationCentre, "profile", "p2")
            tryCompare(NotificationCentre, "loaded", true)
        }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.reducedMotion = false
            DeviceSettings.language = "en"
            DeviceSettings.pauseGamesInHub = true
            Library.resetMockForTests("")
            Session.mockReset()
            NotificationCentre.mockReset()
            NotificationCentre.mockSetNow(-1)
            TimeZone.mockSetNow(-1)
            tryCompare(NotificationCentre, "quiet", false)
            launchedSpy.clear()
            clearToasts()
        }

        function cleanup() {
            Notifications.front = ""
            Notifications.overlayOpen = false
            DeviceSettings.language = "en"
            DeviceSettings.overscan = 0.05
            Display.setUiScale(0)
            NotificationCentre.mockReset()
            NotificationCentre.mockSetNow(-1)
            TimeZone.mockSetNow(-1)
            clearToasts()
        }

        function clearToasts() {
            const keys = Object.keys(Notifications.keyed)
            for (let i = 0; i < keys.length; ++i)
                Notifications.remove(keys[i])
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }

        // The toasts only: the keyed states (the pinned item) stay.
        function dropToasts() {
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }

        function playRacer(component) {
            keyClick(Qt.Key_Return)
            tryCompare(launchedSpy, "count", 1)
            tryVerify(() => Session.running.length === 1 && Session.running[0].state === "running")
            const app = createTemporaryObject(component ?? appComponent, host)
            verify(app)
            tc.shell.addApp(app, "p2")
            tryVerify(() => app.activeFocus, 2000, "the app takes the focus")
            return app
        }

        function openHub() {
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemActions").activeFocus, 2000, "the Hub opens")
            tryCompare(menu(), "settled", true)
        }

        function itemTitled(title) { return NotificationCentre.items.find(i => i.title === title) }
        function post(title, at, options, detail) {
            NotificationCentre.mockSetNow(at)
            Notifications.show(title, "info", "", "", detail ?? "", options ?? {})
            tryVerify(() => itemTitled(title) !== undefined, 2000, title + " is kept")
        }
        function hintText() {
            return find("hintBar").hints.map(h => (h.action ?? h.actions.join("_")) + " " + h.text).join(", ")
        }

        // The minute of the day `hhmm` in the console's zone, on the day of t0 (the zone is whatever the mock has).
        function clockAt(hhmm) {
            for (let m = 0; m < 1440; ++m) {
                const ms = tc.t0 - 12 * 3600000 + m * 60000
                if (TimeZone.formatClock(ms) === hhmm)
                    return ms
            }
            return -1
        }
        function setClock(hhmm) {
            const ms = clockAt(hhmm)
            verify(ms > 0, hhmm + " exists")
            NotificationCentre.mockSetNow(ms)
            TimeZone.mockSetNow(ms)
            tryCompare(Notifications, "clockNow", hhmm)
        }
        function setQuietHours(on, from, to) {
            NotificationCentre.setSetting("QuietHours", ({ enabled: on, from: from, to: to }))
            tryVerify(() => NotificationCentre.quietHours.enabled === on && NotificationCentre.quietHours.from === from, 2000)
        }

        // ---- the tab ------------------------------------------------------------------------------------

        function rowFocused(id) { return HubKeys.rowOf(tc, keyOf(id))?.focused === true && focusedKey() === keyOf(id) }
        function keyOf(id) { return "notifications:n:" + id }
        function idOf(title) { return itemTitled(title).id }
        // The NotificationRow of the item with that title.
        function noteOf(title) { return findChild(HubKeys.rowOf(tc, keyOf(idOf(title))), "hubNotification") }
        function titles() { return menu().itemKeys.slice(1).map(k => NotificationCentre.items.find(i => keyOf(i.id) === k).title) }
        function options() { return find("optionsMenu") }
        function dot() { return findChild(find("hubTabBar"), "navDot_notifications").visible }
        function openTab() {
            openHub()
            HubKeys.openTab(tc, "notifications")
        }
        function pin(title, body, extra) {
            Notifications.keep("pin", title, "warning", "", body ?? "", Object.assign({ pinned: true, source: "updates" }, extra ?? {}))
            tryVerify(() => itemTitled(title) !== undefined, 2000)
        }
        // Chooses `id` in the Options menu of the focused item.
        function choose(id) {
            keyClick(Qt.Key_Menu)
            tryVerify(() => options().shown && options().activeFocus, 2000, "its menu is open")
            const at = options().rows.findIndex(r => r.id === id)
            verify(at >= 0, id)
            for (let i = 0; i < at; ++i)
                keyClick(Qt.Key_Down)
            compare(options().currentId, id)
            keyClick(Qt.Key_Return)
            verify(!options().shown)
        }

        // The focused row is whole in the list.
        function rowInView() {
            const list = find("hubRows"), item = list.currentItem, y = item.y - list.contentY
            return item.focused && y >= -0.5 && y + item.height <= list.height + 0.5
        }
        // The lines of the item's detail that stand clear of the list's edges and their fades now.
        function readableLines(note) {
            const body = findChild(note, "notificationBody"), list = find("hubRows"), above = find("hubMoreAbove"), below = find("hubMoreBelow")
            const from = above.visible ? above.height : 0, to = list.height - (below.visible ? below.height : 0), lines = []
            for (let i = 0; i < body.lineCount; ++i) {
                if (body.mapToItem(list, 0, i * note.detailLine).y >= from - 0.5 && body.mapToItem(list, 0, (i + 1) * note.detailLine).y <= to + 0.5)
                    lines.push(i)
            }
            return lines
        }

        function test_the_whole_list_in_the_pages_order() {
            start()
            for (let i = 0; i < 6; ++i)
                post("Item " + i, tc.t0 - (10 - i) * 60000, {}, "Detail")
            pin("Restarting soon", "To finish the update")
            dropToasts()
            playRacer()
            openHub()
            verify(dot(), "unread items: the tab carries a dot")
            HubKeys.openTab(tc, "notifications")
            compare(menu().itemKeys[0], "notifications:quiet")
            compare(titles(), ["Restarting soon", "Item 5", "Item 4", "Item 3", "Item 2", "Item 1", "Item 0"], "pinned first, then the newest; all of them")
            verify(rowFocused(idOf("Restarting soon")), "the focus comes to the first item, not to Quiet mode")
            compare(find("hubRows").contentY, find("hubRows").originY, "with Quiet mode over it")
            const u = tc.shell.u, row = HubKeys.rowOf(tc, focusedKey()), note = noteOf("Item 5")
            fuzzyCompare(row.height, 112 * u, 0.5)
            fuzzyCompare(HubKeys.rowOf(tc, "notifications:quiet").height, 76 * u, 0.5)
            fuzzyCompare(row.width, 688 * u, 0.5)
            fuzzyCompare(HubKeys.rowOf(tc, keyOf(idOf("Item 5"))).y - row.y - row.height, 16 * u, 0.5, "16 apart")
            fuzzyCompare(findChild(note, "notificationCard").radius, Theme.radiusL * u, 0.01)
            const title = findChild(note, "notificationTitle"), detail = findChild(note, "notificationBody")
            const above = title.mapToItem(note, 0, 0).y, below = note.height - detail.mapToItem(note, 0, detail.height).y
            verify(above >= 20 * u && Math.abs(above - below) <= 2, "free space above and below: " + above + ", " + below)
            // Every one is reached with Down, whole, and Up leads back over Quiet mode to the bar.
            for (let i = 1; i < menu().itemKeys.length; ++i) {
                compare(focusedKey(), menu().itemKeys[i])
                tryVerify(() => rowInView(), 2000, focusedKey() + " is in view")
                keyClick(Qt.Key_Down)
            }
            compare(focusedKey(), keyOf(idOf("Item 0")), "the last one")
            for (let i = 0; i < 7; ++i)
                keyClick(Qt.Key_Up)
            compare(focusedKey(), "notifications:quiet")
            compare(hintText(), "accept Toggle, back Resume, tabPrev_tabNext Tabs")
            keyClick(Qt.Key_Up)
            verify(find("hubTabBar").activeFocus)
            keyClick(Qt.Key_Return)
            verify(rowFocused(idOf("Restarting soon")), "from the bar too: the first item")
            compare(tc.shell.focusRepairs, 0)
        }

        // As many as the centre keeps: the last one is reached.
        function test_fifty_items() {
            start()
            for (let i = 0; i < 50; ++i)
                NotificationCentre.mockAppNotify({ appId: "org.example.Game", title: "Item " + i, body: "Detail", kind: "info" })
            tryCompare(NotificationCentre, "count", 50)
            dropToasts()
            openHub()
            keyClick(Qt.Key_PageDown)
            compare(menu().itemKeys.length, 51)
            for (let i = 0; i < 60; ++i)
                keyClick(Qt.Key_Down)
            compare(focusedKey(), menu().itemKeys[50])
            tryVerify(() => rowInView(), 2000, "in view")
        }

        function test_quiet_mode_in_the_tab() {
            start()
            openTab()
            const row = HubKeys.rowOf(tc, "notifications:quiet")
            compare(findChild(row, "hubValueText").text, "Off")
            keyClick(Qt.Key_Return)
            tryCompare(NotificationCentre, "quiet", true)
            compare(findChild(row, "hubValueText").text, "On")
            keyClick(Qt.Key_Return)
            tryCompare(NotificationCentre, "quiet", false)
        }

        function test_the_empty_tab_data() {
            return [{ tag: "100 %", percent: 100 }, { tag: "150 %", percent: 150 }, { tag: "200 %, edge 10 %", percent: 200, overscan: 0.1 }]
        }
        function test_the_empty_tab(data) {
            DeviceSettings.language = "tr"
            DeviceSettings.overscan = data.overscan ?? 0.05
            Display.setUiScale(data.percent)
            tryCompare(Theme, "uiScale", data.percent / 100)
            start()
            openHub()
            verify(!dot(), "nothing unread: no dot")
            HubKeys.openTab(tc, "notifications")
            compare(menu().itemKeys, ["notifications:quiet"])
            compare(focusedKey(), "notifications:quiet")
            const words = find("hubNotificationsEmpty"), title = findChild(words, "hubEmptyTitle"), quiet = HubKeys.rowOf(tc, "notifications:quiet")
            compare(title.text, "Bildirim yok")
            verify(words.visible && title.visible)
            tryVerify(() => quiet.focused, 2000)
            const panel = find("guidePanel")
            verify(words.mapToItem(panel, 0, 0).y >= quiet.mapToItem(panel, 0, quiet.height).y - 0.5, "under Quiet mode")
            verify(words.mapToItem(panel, 0, words.height).y <= panel.height + 0.5, "inside the panel")
            compare(findChild(words, "hubEmptyLine").visible && findChild(words, "hubEmptyIcon").visible, data.percent < 200, "without the glyph and the second line where they have no room")
            keyClick(Qt.Key_Down)
            compare(focusedKey(), "notifications:quiet", "the words are no stop")
            post("Late", tc.t0)
            tryVerify(() => !words.visible && menu().itemKeys.length === 2, 2000)
            compare(focusedKey(), "notifications:quiet", "an arrival leaves the focus where it is")
            keyClick(Qt.Key_Escape)
            tryCompare(menu(), "open", false)
        }

        // ---- read or not --------------------------------------------------------------------------------

        // LB and RB through the tab: nothing is read, whatever way he goes.
        function test_passing_the_tab_reads_nothing() {
            start()
            post("One", tc.t0)
            dropToasts()
            openHub()
            for (const key of [Qt.Key_PageDown, Qt.Key_PageDown, Qt.Key_PageUp, Qt.Key_PageUp]) {
                keyClick(key)
                if (menu().currentTab === "notifications")
                    verify(find("hubNotificationsLook").running, "it has not been looked at yet")
            }
            compare(menu().currentTab, "apps")
            compare(NotificationCentre.unreadCount, 1)
            verify(dot())
            compare(NotificationCentre.mockCalls("markRead"), 0)
            keyClick(Qt.Key_Escape)
            tryCompare(menu(), "visible", false)
            compare(NotificationCentre.unreadCount, 1, "nor by closing the Hub on another tab")
        }

        function test_what_reads_the_items_data() {
            return [{ tag: "Down", key: Qt.Key_Down }, { tag: "Up", key: Qt.Key_Up }, { tag: "A", key: Qt.Key_Return }, { tag: "Menu", key: Qt.Key_Menu, menu: true },
                    { tag: "B", key: Qt.Key_Escape, closes: true }, { tag: "Guide", key: Qt.Key_HomePage, closes: true }, { tag: "a look", key: 0 }]
        }
        function test_what_reads_the_items(data) {
            start()
            post("Two", tc.t0 - 1000)
            post("One", tc.t0)
            dropToasts()
            openHub()
            keyClick(Qt.Key_PageDown)
            const look = find("hubNotificationsLook")
            compare(look.interval, 1500)
            tryVerify(() => noteOf("One")?.fresh === true && noteOf("Two")?.fresh === true, 1000, "both rows are drawn, and new")
            if (data.key !== 0) {
                look.interval = 60000                   // the key alone is the subject
                compare(NotificationCentre.unreadCount, 2)
                keyClick(data.key)
            }
            tryCompare(NotificationCentre, "unreadCount", 0, data.key === 0 ? 4000 : 1000)
            compare(NotificationCentre.count, 2, "nothing went")
            if (data.closes) {
                tryCompare(menu(), "open", false)
                return
            }
            verify(noteOf("One").fresh && noteOf("Two").fresh, "what was new keeps its dot while the tab shows")
            if (data.menu)
                keyClick(Qt.Key_Escape)
            // From then on what arrives is new, and read.
            post("Three", tc.t0 + 1000)
            tryVerify(() => noteOf("Three")?.fresh === true, 2000)
            tryCompare(NotificationCentre, "unreadCount", 0)
            keyClick(Qt.Key_PageUp)
            verify(!dot(), "the dot does not come back")
            keyClick(Qt.Key_PageDown)
            tryVerify(() => noteOf("One") !== null && !noteOf("One").fresh, 2000, "and the next visit has no new ones")
        }

        // ---- A, Menu and clearing -------------------------------------------------------------------------

        // "Read it" does not lose it: A on an item without an action does nothing, and Menu asks.
        function test_a_never_clears() {
            start()
            post("Plain", tc.t0)
            dropToasts()
            openTab()
            compare(hintText(), "options Options, back Close, tabPrev_tabNext Tabs")
            const selects = SoundPlayer.selectCount
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Delete)
            wait(100)
            compare(SoundPlayer.selectCount, selects, "silent")
            compare(NotificationCentre.count, 1)
            verify(menu().open && rowFocused(idOf("Plain")))
            keyClick(Qt.Key_Menu)
            tryVerify(() => options().shown && options().activeFocus, 2000)
            compare(options().rows.map(r => r.label), ["Clear", "Clear all"])
            compare(NotificationCentre.count, 1, "the menu asks")
            const row = HubKeys.rowOf(tc, keyOf(idOf("Plain")))
            verify(row.anchored && noteOf("Plain").anchored && !row.focused, "the row keeps its look without the ring")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !options().shown && rowFocused(idOf("Plain")), 2000, "B closes the menu alone")
            verify(menu().open)
            // Holding A opens it too, and its release does nothing.
            keyPress(Qt.Key_Return)
            tryVerify(() => options().shown, 3000)
            keyRelease(Qt.Key_Return)
            verify(options().shown && NotificationCentre.count === 1)
        }

        function test_a_pinned_item_with_nothing_to_run_is_silent() {
            start()
            pin("Restarting soon", "To finish")
            dropToasts()
            openTab()
            verify(rowFocused(idOf("Restarting soon")))
            compare(hintText(), "back Close, tabPrev_tabNext Tabs", "no A and no menu")
            const selects = SoundPlayer.selectCount
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Menu)
            wait(100)
            compare(SoundPlayer.selectCount, selects, "no select cue")
            compare(NotificationCentre.count, 1)
            verify(menu().open && !options().shown)
        }

        function test_the_focus_after_clearing_data() {
            return [{ tag: "the first", clear: "Three", next: "Two" }, { tag: "a middle one", clear: "Two", next: "One" },
                    { tag: "the last", clear: "One", next: "Two" }]
        }
        function test_the_focus_after_clearing(data) {
            start()
            post("One", tc.t0 - 2000)
            post("Two", tc.t0 - 1000)
            post("Three", tc.t0)
            dropToasts()
            openTab()
            HubKeys.goTo(tc, keyOf(idOf(data.clear)))
            choose("clear")
            tryCompare(NotificationCentre, "count", 2)
            tryVerify(() => rowFocused(idOf(data.next)), 2000, "on " + data.next + ", not " + focusedKey())
            compare(tc.shell.focusRepairs, 0)
        }
        function test_the_focus_after_the_only_one_and_after_clear_all_data() {
            return [{ tag: "the only one", ids: ["One"], choice: "clear" }, { tag: "Clear all", ids: ["One", "Two", "Three"], choice: "clearAll" },
                    { tag: "Clear all with pinned ones", ids: ["One", "Two", "Three"], choice: "clearAll", pinned: true }]
        }
        function test_the_focus_after_the_only_one_and_after_clear_all(data) {
            start()
            data.ids.forEach((title, i) => post(title, tc.t0 + i * 1000))
            if (data.pinned) {
                pin("Pinned 1", "")
                Notifications.keep("pin2", "Pinned 2", "warning", "", "", { pinned: true, source: "updates" })
                tryVerify(() => itemTitled("Pinned 2") !== undefined, 2000)
            }
            dropToasts()
            openTab()
            HubKeys.goTo(tc, keyOf(idOf(data.ids[data.ids.length >> 1])))
            choose(data.choice)
            tryCompare(NotificationCentre, "count", data.pinned ? 2 : 0)
            tryVerify(() => HubKeys.rowOf(tc, focusedKey())?.focused === true, 2000)
            compare(focusedKey(), data.pinned ? menu().itemKeys[1] : "notifications:quiet")
            compare(find("hubNotificationsEmpty").visible, !data.pinned)
            compare(tc.shell.focusRepairs, 0)
        }

        // An A straight after Clear all is not meant for the row that has the focus then, whichever that is; Up or Down ends it.
        function test_a_second_a_after_clear_all_does_nothing_data() { return [{ tag: "Quiet mode next" }, { tag: "a pinned update next", pinned: true }] }
        function test_a_second_a_after_clear_all_does_nothing(data) {
            start()
            post("One", tc.t0)
            post("Two", tc.t0 + 1000)
            if (data.pinned)
                pin("Update ready", "", { actions: [{ id: "restart", label: "Restart now" }] })
            dropToasts()
            openTab()
            HubKeys.goTo(tc, keyOf(idOf("Two")))
            const next = data.pinned ? keyOf(idOf("Update ready")) : "notifications:quiet"
            choose("clearAll")
            keyClick(Qt.Key_Return)
            verify(find("hubAcceptGuard").running, "that A was within its time")
            compare(focusedKey(), next)
            tryCompare(NotificationCentre, "count", data.pinned ? 1 : 0)
            keyClick(Qt.Key_Return)
            verify(find("hubAcceptGuard").running)
            wait(50)
            verify(!NotificationCentre.quiet && !find("overlayPowerConfirm").shown)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            tryVerify(() => data.pinned ? find("overlayPowerConfirm").shown : NotificationCentre.quiet, 2000, "a wanted one acts")
        }
        // The pinned item is often the first one, and Clear all is there too, while there is something to clear.
        function test_clear_all_from_a_pinned_item() {
            start()
            pin("Update ready", "", { actions: [{ id: "restart", label: "Restart now" }] })
            post("One", tc.t0)
            dropToasts()
            openTab()
            verify(rowFocused(idOf("Update ready")))
            compare(hintText(), "accept Restart now, options Options, back Close, tabPrev_tabNext Tabs")
            keyClick(Qt.Key_Menu)
            tryVerify(() => options().shown, 2000)
            compare(options().rows.map(r => r.label), ["Restart now", "Clear all"], "no Clear: it is pinned")
            verify(options().rows[1].divider)
            keyClick(Qt.Key_Escape)
            choose("clearAll")
            keyClick(Qt.Key_Return)
            verify(find("hubAcceptGuard").running && rowFocused(idOf("Update ready")))
            tryCompare(NotificationCentre, "count", 1)
            compare(hintText(), "accept Restart now, back Close, tabPrev_tabNext Tabs", "nothing more to clear: no menu")
            wait(50)
            verify(!find("overlayPowerConfirm").shown, "the A after it did not ask to restart")
        }
        // Its menu goes when it has nothing left to offer: the last item that could be cleared went while it was open.
        function test_the_menu_of_a_pinned_item_goes_with_its_last_row() {
            start()
            pin("Update ready", "", { actions: [{ id: "restart", label: "Restart now" }] })
            post("One", tc.t0)
            dropToasts()
            openTab()
            keyClick(Qt.Key_Menu)
            tryVerify(() => options().shown, 2000)
            NotificationCentre.dismiss(idOf("One"))
            tryVerify(() => !options().shown, 2000, "no empty menu")
            tryVerify(() => rowFocused(idOf("Update ready")), 2000)
        }
        // Several rows go in one change, the focused one among them: the focus is on the next one that is still there.
        function test_the_focus_when_rows_go_together_data() {
            return [{ tag: "with those above", at: 2, left: ["D", "E"], next: "D" }, { tag: "with those below", at: 2, left: ["A", "B"], next: "B" },
                    { tag: "with one above", at: 2, left: ["A", "D", "E"], next: "D" }, { tag: "with a new one on top", at: 2, left: ["N", "A", "B", "D", "E"], next: "D" },
                    { tag: "another in its place", at: 2, left: ["A", "B", "X", "D", "E"], next: "X" }, { tag: "all but one", at: 4, left: ["A"], next: "A" },
                    { tag: "itself stays", at: 2, left: ["C", "E"], next: "C" }]
        }
        function test_the_focus_when_rows_go_together(data) {
            const list = createTemporaryObject(listComponent, host, { names: ["A", "B", "C", "D", "E"] })
            list.forceActiveFocus()
            for (let i = 0; i < data.at; ++i)
                keyClick(Qt.Key_Down)
            compare(list.currentKey, "ABCDE"[data.at])
            list.names = data.left
            compare(list.currentKey, data.next)
        }

        // The list changes under an item's menu: an arrival leaves it on its row, and it goes with its item.
        function test_the_list_changes_under_the_menu() {
            start()
            post("One", tc.t0 - 60000)
            post("Two", tc.t0)
            dropToasts()
            openTab()
            const two = idOf("Two"), one = idOf("One")
            keyClick(Qt.Key_Menu)
            tryVerify(() => options().shown && options().activeFocus, 2000)
            const row = HubKeys.rowOf(tc, keyOf(two))
            post("Three", tc.t0 + 1000)
            dropToasts()
            tryVerify(() => menu().itemKeys.length === 4, 2000)
            verify(options().shown && options().activeFocus, "an arrival leaves the menu open")
            verify(row.anchored && options().anchor === row, "on its row")
            NotificationCentre.dismiss(two)
            tryVerify(() => !options().shown, 2000, "the item went, and its menu with it")
            tryVerify(() => rowFocused(one), 2000, "the focus is on the next item")
            // An A of that moment is not meant for the row that is there now; Up or Down chooses a row.
            verify(find("hubAcceptGuard").running)
            keyClick(Qt.Key_Up)
            verify(!find("hubAcceptGuard").running)
            compare(tc.shell.focusRepairs, 0)
        }

        // ---- the texts ----------------------------------------------------------------------------------

        // The focused item shows every line it has; one higher than the list is read with Down and Up before they leave it.
        function test_the_whole_text_can_be_read_data() {
            return [{ tag: "a long one", words: 60, percent: 100, tall: false }, { tag: "higher than the list", words: 260, percent: 100, tall: true },
                    { tag: "200 %", words: 40, percent: 200, tall: true }]
        }
        function test_the_whole_text_can_be_read(data) {
            Display.setUiScale(data.percent)
            tryCompare(Theme, "uiScale", data.percent / 100)
            start()
            post("Before", tc.t0 + 1000)
            post("After", tc.t0 - 1000)
            post("Long", tc.t0, {}, Array(data.words).fill("notice").join(" "))
            dropToasts()
            openTab()
            const note = noteOf("Long"), body = findChild(note, "notificationBody"), list = find("hubRows"), badge = findChild(note, "notificationBadge")
            verify(body.truncated, "one line at rest")
            compare(body.lineCount, 1)
            HubKeys.goTo(tc, keyOf(idOf("Long")))
            verify(!body.truncated && body.lineCount > 3, "whole: " + body.lineCount + " lines")
            tryCompare(note, "height", note.wholeHeight)
            compare(note.height > list.height, data.tall)
            fuzzyCompare(note.height - body.mapToItem(note, 0, body.lineCount * note.detailLine).y, findChild(note, "notificationTitle").mapToItem(note, 0, 0).y, 2,
                         "as much space under the last line as over the first")
            // Every line stands clear of the edges and their fades at one of the stops.
            const lines = body.lineCount
            waitForRendering(tc.shell)
            let read = readableLines(note)
            compare(read[0], 0, "its first line is in view")
            const top = badge.mapToItem(list, 0, 0).y
            verify(top >= 0 && top + badge.height <= list.height, "and so is its badge")
            for (let i = 0; i < 40 && rowFocused(idOf("Long")); ++i) {
                keyClick(Qt.Key_Down)
                if (rowFocused(idOf("Long")))
                    read = read.concat(readableLines(note))
            }
            verify(rowFocused(idOf("After")), "and then the next item")
            compare(new Set(read).size, lines, "every line was in view, clear of the fades")
            keyClick(Qt.Key_Up)
            verify(rowFocused(idOf("Long")))
            tryVerify(() => readableLines(note)[0] === 0, 2000, "from its first line again")
        }

        // ---- the actions ----------------------------------------------------------------------------------

        function join(appId, title) {
            NotificationCentre.mockAppNotify({ appId: appId, title: title ?? "Match found", body: "Ready in 30 s", kind: "success",
                                               actions: [{ id: "accept", label: "Join" }, { id: "later", label: "Later" }] })
            tryVerify(() => itemTitled(title ?? "Match found") !== undefined, 2000)
            dropToasts()
        }
        // The app in front asked: its action resumes it.
        function test_an_apps_action_returns_to_the_app_in_front() {
            start()
            const app = playRacer()
            join("org.example.Racer")
            openTab()
            tryVerify(() => Session.running[0].frozen === true, 2000, "the game is paused under the Hub")
            compare(hintText(), "accept Join, options Options, back Resume, tabPrev_tabNext Tabs")
            keyClick(Qt.Key_Return)
            tryCompare(menu(), "open", false)
            tryVerify(() => app.activeFocus && Session.running[0].frozen === false, 2000, "back in the game")
            compare(NotificationCentre.mockCalls("invoke"), 1)
            tryCompare(NotificationCentre, "count", 0)
        }
        // Another running one: it comes to the front, and the one that was there stays paused.
        function test_an_apps_action_switches_to_the_app() {
            start()
            const racer = playRacer()
            Session.launch("org.example.Puzzle", "p2")
            tryVerify(() => Session.running.some(r => r.appId === "org.example.Puzzle" && r.state === "running"), 2000)
            const puzzle = createTemporaryObject(appComponent, host, { appId: "org.example.Puzzle" })
            tc.shell.addApp(puzzle, "p2")
            tryVerify(() => puzzle.activeFocus, 2000)
            const frozen = appId => Session.running.find(r => r.appId === appId).frozen === true
            join("org.example.Racer")
            openTab()
            tryVerify(() => frozen("org.example.Puzzle"), 2000)
            choose("action:1")
            tryCompare(menu(), "open", false)
            tryVerify(() => racer.activeFocus, 2000)
            wait(100)
            verify(frozen("org.example.Puzzle") && !frozen("org.example.Racer"))
            compare(NotificationCentre.mockCalls("invoke"), 1)
        }
        function openWindow(appId) {
            const app = createTemporaryObject(appComponent, host, { appId: appId })
            tc.shell.addApp(app, "p2")
            tryVerify(() => app.activeFocus, 2000, appId + " is in front")
            return app
        }
        // The item with an action of its own, or one that Open opens.
        function item(data, appId) {
            if (data.action)
                join(appId, "Race starts")
            else
                NotificationCentre.mockAppNotify({ appId: appId, title: "Race starts", kind: "info" })
            tryCompare(NotificationCentre, "count", 1)
            dropToasts()
        }
        // The item was not answered: it is there, and nothing asked for it to go.
        function itemStays() {
            wait(50)
            return itemTitled("Race starts") !== undefined && NotificationCentre.mockCalls("invoke") === 0 && NotificationCentre.mockCalls("dismiss") === 0
        }

        // One that does not run starts, and is answered when it is there.
        function test_an_app_that_does_not_run_starts_data() { return [{ tag: "Open", action: false }, { tag: "an action", action: true }] }
        function test_an_app_that_does_not_run_starts(data) {
            start()
            item(data, "org.example.Racer")
            openTab()
            compare(hintText(), "accept " + (data.action ? "Join" : "Open") + ", options Options, back Close, tabPrev_tabNext Tabs")
            keyClick(Qt.Key_Return)
            tryCompare(menu(), "open", false)
            tryCompare(launchedSpy, "count", 1)
            verify(itemStays(), "its window is not there yet")
            openWindow("org.example.Racer")
            tryCompare(NotificationCentre, "count", 0)
            compare(NotificationCentre.mockCalls("invoke"), data.action ? 1 : 0)
        }

        // Over a paused game: it stays paused behind the app, or behind Home when the start fails.
        function test_a_start_over_a_game_leaves_it_paused_data() {
            return [{ tag: "Open", action: false }, { tag: "an action", action: true }, { tag: "it fails", action: true, fails: true },
                    { tag: "Open, it fails", action: false, fails: true }]
        }
        function test_a_start_over_a_game_leaves_it_paused(data) {
            start()
            const racer = playRacer(), instance = Session.running[0].instance
            const paused = () => Session.running.find(r => r.instance === instance).frozen === true && !Session.mockCalls().includes("thaw " + instance)
            item(data, "org.example.Puzzle")
            openTab()
            tryVerify(() => paused(), 2000)
            keyClick(Qt.Key_Return)
            tryCompare(menu(), "open", false)
            verify(tc.shell.launching && !racer.activeFocus)
            if (data.fails) {
                failLaunch()
                tryVerify(() => find("home").shown && hasFocusIn(find("home")), 2000, "Home is in front")
                verify(itemStays(), "the item is there for another try")
            } else {
                openWindow("org.example.Puzzle")
                tryCompare(NotificationCentre, "count", 0)
            }
            wait(100)
            verify(paused(), "it never ran without its player")
            // It comes back as from Home.
            tc.shell.launchApp("org.example.Racer", "Racer", null)
            tryVerify(() => racer.activeFocus && Session.running.find(r => r.instance === instance).frozen === false, 2000)
        }
        function hasFocusIn(item) {
            for (let i = tc.shell.Window.activeFocusItem; i; i = i.parent) {
                if (i === item)
                    return true
            }
            return false
        }
        // One that may not start now, as it is closing: the Hub stays over the paused game, and says why.
        function test_a_refused_start_over_a_game_leaves_the_hub_open() {
            start()
            const racer = playRacer(), instance = Session.running[0].instance
            Session.launch("org.example.Puzzle", "p2")
            tryVerify(() => Session.running.some(r => r.appId === "org.example.Puzzle" && r.state === "running"), 2000)
            item({ action: true }, "org.example.Puzzle")
            Session.mockStopDelay(3000)
            tc.shell.askToClose(Session.running.find(r => r.appId === "org.example.Puzzle").instance)
            openTab()
            tryVerify(() => Session.running.find(r => r.instance === instance).frozen === true, 2000)
            keyClick(Qt.Key_Return)
            tryVerify(() => Notifications.model.count === 1, 2000)
            compare(Notifications.model.get(0).text, "Block Puzzle is closing")
            verify(menu().open && rowFocused(idOf("Race starts")) && itemStays())
            verify(!Session.mockCalls().includes("thaw " + instance) && tc.shell.focusedApp === racer)
        }
        // One that runs without a window yet: as with Switch to, the Hub stays and says so; nothing is handed over.
        function test_an_app_without_a_window_is_not_ready() {
            start()
            playRacer()
            Session.launch("org.example.Puzzle", "p2")
            tryVerify(() => Session.running.some(r => r.appId === "org.example.Puzzle" && r.state === "running"), 2000)
            item({ action: true }, "org.example.Puzzle")
            openTab()
            keyClick(Qt.Key_Return)
            tryVerify(() => Notifications.model.count === 1, 2000)
            compare(Notifications.model.get(0).text, "Block Puzzle is not ready")
            verify(menu().open && !tc.shell.launching && itemStays())
            // Its window comes under the Hub: now the action goes to it.
            const puzzle = createTemporaryObject(appComponent, host, { appId: "org.example.Puzzle" })
            tc.shell.addApp(puzzle, "p2")
            keyClick(Qt.Key_Return)
            tryVerify(() => !menu().open && puzzle.activeFocus, 2000)
            compare(NotificationCentre.mockCalls("invoke"), 1)
        }

        // The profile leaves while the tab shows: the Hub closes, the items are gone, and nothing of theirs is read.
        function test_a_lock_with_the_tab_open() {
            start()
            post("Ada's", tc.t0)
            dropToasts()
            openTab()
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tryVerify(() => !menu().open && find("profileList").activeFocus, 2000, "the picker has the focus")
            compare(NotificationCentre.count, 0)
            wait(50)
            compare(NotificationCentre.mockCalls("markRead"), 0)
        }
        // And while an item's app starts: nobody is there to go to it, and the item is there at the next sign-in.
        function test_a_lock_while_the_app_starts() {
            start()
            item({ action: true }, "org.example.Racer")
            openTab()
            keyClick(Qt.Key_Return)
            verify(tc.shell.launching)
            Profiles.lock()
            tryVerify(() => Profiles.activeProfile === "" && !tc.shell.launching, 2000)
            wait(50)
            compare(NotificationCentre.mockCalls("invoke"), 0)
        }

        // The launch the splash is for fails in its launcher (Session1 LaunchFailed, then the app's end).
        function failLaunch() {
            tryVerify(() => (tc.shell.launchState?.instance ?? "") !== "", 5000, "a launch is under way")
            Session.mockLaunchFailed(tc.shell.launchState.instance, "launch.failed")
            tryVerify(() => tc.shell.launchState === null, 5000, "and it failed")
        }

        // An app that may not open now (another one is starting) leaves the item, with Open and with an action of its own.
        function test_a_refused_start_keeps_the_item_data() { return [{ tag: "Open", action: false }, { tag: "an action", action: true }] }
        function test_a_refused_start_keeps_the_item(data) {
            start()
            item(data, "org.example.Racer")
            openTab()
            verify(tc.shell.launchApp("org.example.Other", "Other", null))
            keyClick(Qt.Key_Return)
            tryVerify(() => Notifications.model.count === 1, 2000)
            compare(Notifications.model.get(0).text, "Other is not ready", "it says what it waits for")
            verify(menu().open)
            failLaunch()
            verify(itemStays())
        }

        function test_a_settings_action_from_the_hub_leaves_the_hub_for_settings() {
            start()
            post("Drive inserted", tc.t0, { source: "devices", actions: [{ id: "settings:storage", label: "Open Settings" }] }, "STICK")
            dropToasts()
            openTab()
            compare(hintText(), "accept Open Settings, options Options, back Close, tabPrev_tabNext Tabs")
            keyClick(Qt.Key_Return)
            tryCompare(menu(), "open", false)
            tryCompare(tc.shell, "currentPage", "settings")
            tryCompare(NotificationCentre, "count", 0)
        }

        // "Restart now" asks over the Hub; B gives the focus back to its row, and the item stays.
        function test_restart_now_asks_over_the_hub() {
            start()
            post("Other", tc.t0)
            pin("Restarting soon", "", { actions: [{ id: "restart", label: "Restart now" }] })
            dropToasts()
            openTab()
            compare(hintText(), "accept Restart now, options Options, back Close, tabPrev_tabNext Tabs")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("overlayPowerConfirm").shown, 2000)
            verify(menu().open)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("overlayPowerConfirm").shown && rowFocused(idOf("Restarting soon")), 2000)
            compare(NotificationCentre.count, 2)
        }

        function test_the_minute_timer_runs_only_with_quiet_hours_on() {
            start()
            compare(Notifications.clockTimer.running, false, "no schedule: no timer")
            setQuietHours(true, "22:00", "07:00")
            tryCompare(Notifications.clockTimer, "running", true)
            setQuietHours(false, "22:00", "07:00")
            tryCompare(Notifications.clockTimer, "running", false)
        }

        // ---- quiet hours (a fake clock) -----------------------------------------------------------------

        function test_quiet_hours_function() {
            const night = { enabled: true, from: "22:00", to: "07:00" }
            verify(Notifications.quietNow(night, "23:30"), "over midnight: the evening")
            verify(Notifications.quietNow(night, "00:00"))
            verify(Notifications.quietNow(night, "06:59"))
            verify(!Notifications.quietNow(night, "07:00"), "to is not in")
            verify(!Notifications.quietNow(night, "12:00"))
            verify(Notifications.quietNow(night, "22:00"), "from is in")
            const day = { enabled: true, from: "09:00", to: "17:00" }
            verify(Notifications.quietNow(day, "09:00") && Notifications.quietNow(day, "16:59"))
            verify(!Notifications.quietNow(day, "17:00") && !Notifications.quietNow(day, "08:59") && !Notifications.quietNow(day, "23:00"))
            verify(!Notifications.quietNow({ enabled: false, from: "00:00", to: "23:59" }, "12:00"), "off")
            verify(!Notifications.quietNow({ enabled: true, from: "10:00", to: "10:00" }, "10:00"), "an empty span")
            verify(!Notifications.quietNow({ enabled: true, from: "bad", to: "10:00" }, "10:00"), "a bad time")
        }

        function test_quiet_hours() {
            start()
            setClock("12:00")
            setQuietHours(true, "22:00", "07:00")
            compare(Notifications.inQuietHours, false)
            compare(Notifications.quiet, false)
            // Outside the span a toast shows.
            Notifications.show("Day toast", "info")
            tryCompare(Notifications.model, "count", 1)
            clearToasts()
            // Inside it (before midnight): no toast, the item is kept and counted, the manual flag stays off.
            setClock("23:15")
            tryCompare(Notifications, "inQuietHours", true)
            compare(Notifications.quiet, true)
            compare(NotificationCentre.quiet, false, "quiet hours never write the manual flag")
            const quieted = Notifications.quietedCount
            Notifications.show("Night toast", "info")
            tryVerify(() => itemTitled("Night toast") !== undefined, 2000, "the item is kept")
            compare(Notifications.model.count, 0, "no toast")
            compare(Notifications.quietedCount, quieted + 1)
            // After midnight, still inside; the one timer is armed for the next minute.
            setClock("03:00")
            compare(Notifications.inQuietHours, true)
            verify(Notifications.clockTimer.running, "the single-shot timer is armed")
            compare(Notifications.clockTimer.interval, TimeZone.msToNextTick(NotificationCentre.nowMs()))
            // The end of the span: toasts again.
            setClock("07:00")
            tryCompare(Notifications, "inQuietHours", false)
            Notifications.show("Morning toast", "info")
            tryCompare(Notifications.model, "count", 1)
            // Switching the schedule off, and a span that changes under a running clock.
            setClock("23:15")
            tryCompare(Notifications, "inQuietHours", true)
            setQuietHours(false, "22:00", "07:00")
            tryCompare(Notifications, "inQuietHours", false)
            setQuietHours(true, "23:00", "23:30")
            tryCompare(Notifications, "inQuietHours", true)
            setQuietHours(true, "00:00", "01:00")
            tryCompare(Notifications, "inQuietHours", false)
            // RUY-709: a time with a trailing line feed is not a time ("$" alone would accept it).
            settingSpy.clear()
            NotificationCentre.setSetting("QuietHours", ({ enabled: true, from: "22:00\n", to: "07:00" }))
            tryCompare(settingSpy, "count", 1)
            compare(settingSpy.signalArguments[0][1], "invalid")
            compare(NotificationCentre.quietHours.from, "00:00")
        }

        function test_quiet_hours_in_the_hub_and_settings() {
            start()
            setClock("23:15")
            setQuietHours(true, "22:00", "07:00")
            tryCompare(Notifications, "inQuietHours", true)
            openHub()
            HubKeys.goTo(tc, "notifications:quiet")
            compare(findChild(find("quickMenuItem_notifications:quiet"), "hubValueText").text, "Quiet hours until 07:00",
                    "the manual flag is off; the row says the schedule holds")
            compare(NotificationCentre.quiet, false)
            keyClick(Qt.Key_Return)
            tryCompare(NotificationCentre, "quiet", true)
            compare(findChild(find("quickMenuItem_notifications:quiet"), "hubValueText").text, "On")
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Escape)
            tryCompare(menu(), "open", false)
        }

        // ---- the sources --------------------------------------------------------------------------------

        function test_sources() {
            start()
            // A source that is off makes no toast and keeps no item (the shell's own post).
            NotificationCentre.setSetting("SourcesEnabled", ({ devices: false }))
            tryVerify(() => NotificationCentre.sourcesEnabled.devices === false, 2000)
            Notifications.show("Drive inserted", "info", "", "usb", "", { source: "devices" })
            Notifications.show("System note", "info")
            tryVerify(() => itemTitled("System note") !== undefined, 2000)
            compare(itemTitled("Drive inserted"), undefined, "a device item is not kept")
            compare(Notifications.model.count, 1, "only the system toast shows")
            compare(Notifications.model.get(0).text, "System note")
            // A lasting state of a source that is off is dropped too.
            Notifications.showSticky("devices-state", "Pad missing", "warning", "", "", "", "", { source: "devices" })
            compare(Notifications.keyed["devices-state"], undefined)
            // An app's item (through the bridge, the mock's post path) is dropped when its app is off.
            NotificationCentre.setSetting("SourcesEnabled", ({ devices: false, "app:org.example.Game": false }))
            tryVerify(() => NotificationCentre.sourcesEnabled["app:org.example.Game"] === false, 2000)
            NotificationCentre.mockAppNotify({ appId: "org.example.Game", title: "Match found", kind: "info" })
            NotificationCentre.mockAppNotify({ appId: "org.example.Other", title: "Other app", kind: "info" })
            tryVerify(() => itemTitled("Other app") !== undefined, 2000, "another app still posts")
            compare(itemTitled("Match found"), undefined, "the app that is off is dropped")
            // On again: it is kept.
            NotificationCentre.setSetting("SourcesEnabled", ({ devices: true }))
            tryVerify(() => NotificationCentre.sourcesEnabled.devices === true, 2000)
            Notifications.show("Drive inserted", "info", "", "usb", "", { source: "devices" })
            tryVerify(() => itemTitled("Drive inserted") !== undefined, 2000, "a source that is on keeps its items")
        }

        // ---- Settings > Notifications -------------------------------------------------------------------

        function openPane() { return SettingsNav.openPane(tc, "notifications") }
        function rowFocus(name) {
            for (let i = 0; i < 30 && !find(name).activeFocus; ++i)
                keyClick(Qt.Key_Down)
            verify(find(name).activeFocus, name + " has the focus")
        }

        function test_settings_rows() {
            start()
            openPane()
            // The category sits after Audio.
            const keys = findChild(tc.shell, "categoryList").model.map(c => c.key)
            compare(keys[keys.indexOf("audio") + 1], "notifications", "after Audio")
            compare(find("rowNotifQuiet").activeFocus, true, "the first row has the focus")
            // Quiet mode, Don't interrupt games, Notification sounds toggle the settings.
            keyClick(Qt.Key_Return)
            tryCompare(NotificationCentre, "quiet", true)
            keyClick(Qt.Key_Return)
            tryCompare(NotificationCentre, "quiet", false)
            rowFocus("rowNotifDontInterrupt")
            keyClick(Qt.Key_Return)
            tryCompare(NotificationCentre, "dontInterruptGames", false)
            rowFocus("rowNotifSounds")
            compare(NotificationCentre.sounds, true)
            keyClick(Qt.Key_Return)
            tryCompare(NotificationCentre, "sounds", false)
            // With the sound off a toast makes no notification cue.
            const cues = SoundPlayer.notificationCount
            Notifications.show("Quiet cue", "info")
            tryCompare(Notifications.model, "count", 1)
            compare(SoundPlayer.notificationCount, cues, "no cue with Notification sounds off")
            clearToasts()
            keyClick(Qt.Key_Return)
            tryCompare(NotificationCentre, "sounds", true)
            Notifications.show("Cue", "info")
            tryCompare(Notifications.model, "count", 1)
            compare(SoundPlayer.notificationCount, cues + 1, "and a cue with it on")
        }

        // Named to run first: the file never assigns `durationMs`, so the product's own binding is what is read.
        function test_a_show_each_for_drives_the_toast_time() {
            start()
            compare(Notifications.durationMs, 4000, "the default is 4 s")
            openPane()
            rowFocus("rowNotifToastSeconds")
            compare(find("rowNotifToastSeconds").valueText.text, "4 s")
            keyClick(Qt.Key_Right)
            tryCompare(NotificationCentre, "toastSeconds", 6)
            tryCompare(Notifications, "durationMs", 6000)
            keyClick(Qt.Key_Right)
            tryCompare(NotificationCentre, "toastSeconds", 8)
            keyClick(Qt.Key_Right)
            tryCompare(NotificationCentre, "toastSeconds", 12)
            tryCompare(Notifications, "durationMs", 12000)
            keyClick(Qt.Key_Right)
            tryCompare(NotificationCentre, "toastSeconds", 4, 2000, "wraps")
            keyClick(Qt.Key_Left)
            tryCompare(NotificationCentre, "toastSeconds", 12)
            compare(find("rowNotifToastSeconds").valueText.text, "12 s")
        }

        function test_quiet_hours_rows() {
            start()
            openPane()
            rowFocus("rowNotifQuietHours")
            verify(!find("rowNotifQuietFrom").visible && !find("rowNotifQuietTo").visible, "off: no times")
            keyClick(Qt.Key_Right)
            tryCompare(NotificationCentre.quietHours, "enabled", true)
            tryVerify(() => find("rowNotifQuietFrom").visible && find("rowNotifQuietTo").visible, 2000, "on: from and to")
            compare(find("rowNotifQuietFrom").valueText.text, "22:00")
            compare(find("rowNotifQuietTo").valueText.text, "07:00")
            rowFocus("rowNotifQuietFrom")
            keyClick(Qt.Key_Right)
            tryCompare(NotificationCentre.quietHours, "from", "23:00")
            rowFocus("rowNotifQuietTo")
            keyClick(Qt.Key_Left)
            tryCompare(NotificationCentre.quietHours, "to", "06:00")
            compare(NotificationCentre.quietHours.enabled, true)
            // The span is read by the toasts: inside, quiet; and the pane says so.
            setClock("23:30")
            tryCompare(Notifications, "inQuietHours", true)
            tryVerify(() => find("notifQuietHoursNote").visible, 2000)
            compare(find("notifQuietHoursNote").text, "Quiet hours until 06:00")
            compare(find("rowNotifQuiet").checked, false, "the manual switch stays off")
        }

        function test_source_rows_and_apps() {
            start()
            NotificationCentre.mockAppNotify({ appId: "org.example.Game", title: "Match found", kind: "info" })
            tryCompare(NotificationCentre, "count", 1)
            openPane()
            tryVerify(() => find("rowNotifSource_app:org.example.Game") !== null, 2000, "an app that sent one has a row")
            for (const k of ["system", "updates", "devices", "store"])
                verify(find("rowNotifSource_" + k) !== null, k)
            rowFocus("rowNotifSource_devices")
            compare(find("rowNotifSource_devices").checked, true)
            keyClick(Qt.Key_Return)
            tryCompare(NotificationCentre.sourcesEnabled, "devices", false)
            compare(find("rowNotifSource_devices").checked, false)
            rowFocus("rowNotifSource_app:org.example.Game")
            keyClick(Qt.Key_Return)
            tryVerify(() => NotificationCentre.sourcesEnabled["app:org.example.Game"] === false, 2000)
            keyClick(Qt.Key_Return)
            tryVerify(() => NotificationCentre.sourcesEnabled["app:org.example.Game"] === true, 2000)
        }

        function test_clear_history_asks_first() {
            start()
            post("One", tc.t0 - 60000)
            Notifications.showSticky("update-restart", "Restarting soon", "warning", "", "", "", "", { source: "updates", pinned: true })
            tryCompare(NotificationCentre, "count", 2)
            openPane()
            verify(find("notifClearConfirm") === null, "the confirmation is built on the first opening")
            rowFocus("rowNotifClearHistory")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("notifClearConfirm") !== null && find("notifClearConfirm").shown, 2000)
            compare(find("notifClearConfirm").confirmName, "Clear history", "the confirm button names the action")
            compare(NotificationCentre.count, 2, "nothing is cleared before the answer")
            // Cancel is focused: B and A both leave the history alone.
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("notifClearConfirm").shown, 2000)
            compare(NotificationCentre.count, 2)
            tryVerify(() => find("rowNotifClearHistory").activeFocus, 2000, "the focus returns to the row")
            // Confirm: right to the confirm button, A.
            keyClick(Qt.Key_Return)
            tryVerify(() => find("notifClearConfirm").shown, 2000)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(NotificationCentre, "count", 1)
            compare(NotificationCentre.items[0].pinned, true, "pinned stays")
            tryVerify(() => find("rowNotifClearHistory").activeFocus, 2000)
        }

        // ---- screenshots --------------------------------------------------------------------------------

        function fill(t) {
            NotificationCentre.mockSetNow(tc.t0 - 25 * 3600000)
            Notifications.show(t.wallpaper, "success")
            NotificationCentre.mockSetNow(tc.t0 - 3 * 3600000)
            Notifications.show(t.battery, "warning", "", "pad_dualsense", "DualSense · 12%", { source: "devices" })
            NotificationCentre.mockSetNow(tc.t0 - 600000)
            Notifications.showSticky("update-restart", t.restart, "warning", "", t.restartDetail, "", "",
                                     { source: "updates", urgency: "critical", pinned: true,
                                       actions: [{ id: "restart", label: t.restartNow }] })
            NotificationCentre.mockSetNow(tc.t0 - 120000)
            Notifications.show(t.drive, "info", "", "usb", "SANDISK 64GB", { source: "devices" })
            NotificationCentre.mockSetNow(tc.t0)
            NotificationCentre.mockAppNotify({ appId: "org.example.Game", title: t.match, body: t.matchDetail, kind: "success",
                                               actions: [{ id: "accept", label: t.join }, { id: "later", label: t.later }] })
            tryCompare(NotificationCentre, "count", 5, 2000)
            dropToasts()
        }

        function shots(dir, suffix, t) {
            start()
            fill(t)
            // Settings > Notifications first (the game comes later and would keep the keys).
            NotificationCentre.setSetting("QuietHours", ({ enabled: true, from: "22:00", to: "07:00" }))
            tryCompare(NotificationCentre.quietHours, "enabled", true)
            openPane()
            wait(400)
            waitForRendering(tc.shell)
            grabImage(tc.shell).save(dir + "settings-notifications-1" + suffix + ".png")
            rowFocus("rowNotifSource_devices")
            wait(300)
            waitForRendering(tc.shell)
            grabImage(tc.shell).save(dir + "settings-notifications-2-sources" + suffix + ".png")
            rowFocus("rowNotifClearHistory")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("notifClearConfirm") !== null && find("notifClearConfirm").shown, 2000)
            wait(400)
            waitForRendering(tc.shell)
            grabImage(tc.shell).save(dir + "settings-notifications-3-clear" + suffix + ".png")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("notifClearConfirm").shown, 2000)
            keyClick(Qt.Key_Escape)                     // the category list
            keyClick(Qt.Key_Escape)                     // Home
            tryCompare(tc.shell, "currentPage", "")
            tryVerify(() => find("homePlay").activeFocus, 3000, "Home has the focus again")
            NotificationCentre.setSetting("QuietHours", ({ enabled: false, from: "22:00", to: "07:00" }))
        }

        // The tab over a game, on a screen `lines` high: the list, the pinned item's menu, scrolled, a long text, an item's menu,
        // quiet mode, empty.
        function tabShots(path, end, t, percent, overscan, lines) {
            if (tc.shell)
                tc.shell.destroy()
            wait(50)
            init()
            DeviceSettings.language = t.language
            DeviceSettings.overscan = overscan
            Display.setUiScale(percent)
            tryCompare(Theme, "uiScale", percent / 100)
            host.width = lines * 16 / 9
            host.height = lines
            start()
            fill(t)
            NotificationCentre.mockSetNow(tc.t0 - 240000)
            Notifications.show(t.longTitle, "error", "", "", t.longDetail, { source: "store" })
            tryCompare(NotificationCentre, "count", 6)
            dropToasts()
            NotificationCentre.mockSetNow(tc.t0)
            const save = name => {
                wait(500)
                waitForRendering(tc.shell)
                grabImage(tc.shell).save(path + name + end + ".png")
            }
            playRacer(pictureAppComponent)
            openHub()
            save("1-dot")
            HubKeys.openTab(tc, "notifications")
            save("2-list")
            keyClick(Qt.Key_Menu)
            tryVerify(() => options().shown, 2000)
            save("2b-menu-pinned")
            keyClick(Qt.Key_Escape)
            HubKeys.goTo(tc, keyOf(idOf(t.longTitle)))
            save("3-long")
            keyClick(Qt.Key_Menu)
            tryVerify(() => options().shown, 2000)
            save("4-menu")
            keyClick(Qt.Key_Escape)
            for (let i = 0; i < 12; ++i)
                keyClick(Qt.Key_Down)
            save("5-scrolled")
            HubKeys.goTo(tc, "notifications:quiet")
            keyClick(Qt.Key_Return)
            tryCompare(NotificationCentre, "quiet", true)
            save("6-quiet")
            NotificationCentre.setQuiet(false)
            tryCompare(NotificationCentre, "quiet", false)
            NotificationCentre.dismissAll()
            Notifications.remove("update-restart")
            tryCompare(NotificationCentre, "count", 0, 3000)
            save("7-empty")
        }
        readonly property var wordsEn: ({ language: "en", wallpaper: "Wallpaper added", battery: "Controller battery low", restart: "Restarting in 2 minutes",
                        restartDetail: "To finish the update", restartNow: "Restart now", drive: "Drive inserted",
                        match: "Match found", matchDetail: "Ready in 30 s", join: "Join", later: "Later",
                        longTitle: "Harbour of the Long Winter Nights could not be installed",
                        longDetail: "The download was damaged on its way here and has been removed. Check the connection of the console, "
                                    + "then start the download again from the Store. What you had saved in the game before is still there and was not touched." })
        readonly property var wordsTr: ({ language: "tr", wallpaper: "Duvar kağıdı eklendi", battery: "Kontrolcü pili zayıf", restart: "2 dakikada yeniden başlıyor",
                        restartDetail: "Güncellemeyi bitirmek için", restartNow: "Şimdi yeniden başlat", drive: "Sürücü takıldı",
                        match: "Maç bulundu", matchDetail: "30 sn içinde hazır", join: "Katıl", later: "Sonra",
                        longTitle: "Uzun Kış Gecelerinin Limanı yüklenemedi",
                        longDetail: "İndirme buraya gelirken bozuldu ve kaldırıldı. Konsolun bağlantısını denetleyin, ardından indirmeyi "
                                    + "Mağaza'dan yeniden başlatın. Oyunda daha önce kaydettikleriniz duruyor, onlara dokunulmadı." })

        function test_zz_screenshots_tab() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const to = shotsDir + "/hub-notifications-"
            for (const t of [wordsEn, wordsTr]) {
                tabShots(to, "-" + t.language, t, 100, 0.05, 1080)
                tabShots(to, "-200-edge-10-" + t.language, t, 200, 0.1, 1080)
                tabShots(to, "-720-" + t.language, t, 100, 0.05, 720)
            }
            host.width = 1280
            host.height = 720
        }

        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            shots(shotsDir + "/", "", wordsEn)
        }

        function test_zz_screenshots_tr() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            DeviceSettings.language = "tr"
            shots(shotsDir + "/", "-tr", wordsTr)
            DeviceSettings.language = "en"
        }
    }
}
