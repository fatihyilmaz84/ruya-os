import QtQuick
import QtTest
import RuyaShell

// The notification centre (RUY-413): the mock of Notifications1 behind NotificationCentre, the bell
// (the section nav's last pill, RUY-1136), the centre as the bell's section page and the quiet rules of the
// toasts. Driven with the controller keys only (Up/Down/Left/Right, Return = A, Escape = B, Menu = Start,
// PageUp/PageDown = LB/RB). Signs in as Ada (p2, no PIN). The mock is reset before every test.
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
        id: windowComponent
        Item {
            property string appId
            Keys.onPressed: event => event.accepted = true
        }
    }

    TestCase {
        id: tc
        name: "Notifications"
        when: windowShown

        property Shell shell: null
        // A fixed instant (2026-11-13 15:00 UTC) for the times of the rows.
        readonly property double t0: Date.UTC(2026, 10, 13, 15, 0, 0)

        function find(name) { return findChild(tc.shell, name) }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            IdleClock.stage = "active"
            Notifications.durationMs = 60000
            NotificationCentre.mockReset()
            tryCompare(NotificationCentre, "quiet", false)
            tryCompare(NotificationCentre, "dontInterruptGames", true)
            tc.shell = createTemporaryObject(shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            tryVerify(() => find("profileList").activeFocus, 2000, "picker has focus on start")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(Profiles, "activeProfile", "p2")
            tryVerify(() => find("homePlay").activeFocus, 2000, "Play takes focus after sign-in")
            tryCompare(NotificationCentre, "profile", "p2")
            tryCompare(NotificationCentre, "loaded", true)
            tryCompare(NotificationCentre, "dontInterruptGames", true)
            clearToasts()
        }

        function cleanup() {
            Update.mockAnnounceRestart(0)
            Notifications.durationMs = Theme.toastMs
            Notifications.front = ""
            Notifications.overlayOpen = false
            IdleClock.stage = "active"
            DeviceSettings.language = "en"
            Session.mockReset()
            clearToasts()
            NotificationCentre.mockReset()
            NotificationCentre.mockSetNow(-1)
        }

        function clearToasts() {
            const keys = Object.keys(Notifications.keyed)      // the lasting states a test left (they follow every sign-in)
            for (let i = 0; i < keys.length; ++i)
                Notifications.remove(keys[i])
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }

        // The nav has the focus, on the bell (its last pill).
        function bellFocused() {
            const nav = find("sectionNav")
            return nav.activeFocus && nav.currentKey === "notifications"
        }
        // Up from Play to the nav, Right along the pills to the bell, the last one.
        function toBell() {
            keyClick(Qt.Key_Up)
            tryVerify(() => find("sectionNav").activeFocus, 2000, "the nav has focus")
            for (let i = 0; i < 6; ++i)
                keyClick(Qt.Key_Right)
            tryVerify(() => bellFocused(), 2000, "Right along the nav reaches the bell")
        }

        // The centre is on screen: the bell's section page is on top.
        function centreOpen() { return tc.shell.currentPage === "notifications" }
        function openCentre() {
            toBell()
            keyClick(Qt.Key_Return)
            tryVerify(() => centreOpen(), 2000, "A on the bell opens its section")
            tryVerify(() => sheet() !== null && sheet().activeFocus, 2000, "the centre has the focus")
        }

        // The centre on the bell's page (NotificationCentreView), and its parts.
        function sheet() {
            const page = find("page_notifications")
            return page ? findChild(page, "centreView") : null
        }
        function part(name) { return findChild(sheet(), name) }
        function rowOf(id) { return findChild(sheet(), "centreRow_" + id) }
        // The row of the item with that title, once the list has built it: a ListView creates its delegates
        // lazily, so under load the last rows of a long centre are not there at once (RUY-1580).
        function rowTitled(title) {
            tryVerify(() => rowOf(idOf(title)) !== null, 5000, "the centre builds the row of " + title)
            return rowOf(idOf(title))
        }
        function itemTitled(title) { return NotificationCentre.items.find(i => i.title === title) }
        function idOf(title) {
            const it = itemTitled(title)
            return it ? it.id : 0
        }
        // The row with that title has the focus (the list has it and the row is the focused one).
        function rowFocused(title) {
            const s = sheet()
            return part("centreList").activeFocus && s.focusId === String(idOf(title))
        }
        function quietFocused() { return part("centreQuiet").activeFocus && sheet().focusId === "" }

        // ---- the Options menu ----
        function menu() { return find("optionsMenu") }
        function menuIds() { return menu().rows.map(r => r.id).join() }
        function menuLabels() { return menu().rows.map(r => r.label).join() }
        function openMenu() {
            keyClick(Qt.Key_Menu)
            tryVerify(() => menu().shown && menu().activeFocus, 2000, "the options button opens the menu")
        }
        // Chooses the row `id` of the open menu.
        function choose(id) {
            const at = menu().rows.findIndex(r => r.id === id)
            verify(at >= 0, id + " is in the menu: " + menuIds())
            for (let i = 0; i < at; ++i)
                keyClick(Qt.Key_Down)
            compare(menu().currentId, id)
            keyClick(Qt.Key_Return)
        }
        function clearFocused() {
            openMenu()
            choose("clear")
        }
        function hintText() {
            return find("hintBar").hints.map(h => (h.action ?? h.actions.join("_")) + " " + h.text).join(", ")
        }

        // Posts through the one entry point, with the mock's clock at `at`.
        function post(title, at, options, detail) {
            NotificationCentre.mockSetNow(at)
            Notifications.show(title, "info", "", "", detail ?? "", options ?? {})
            tryVerify(() => itemTitled(title) !== undefined, 2000, title + " is kept")
        }

        // ---- screenshot helpers (above the tests: dev.ps1 shots gives a shotsDir line to the test before it) ----

        // The window of an app that is starting: it takes the keys, and the shell answers what opened it.
        function openWindow(appId) {
            tryVerify(() => (tc.shell.launchState?.instance ?? "") !== "", 5000, appId + " is starting")
            const app = createTemporaryObject(windowComponent, host, { appId: appId })
            tc.shell.addApp(app, "p2")
            tryVerify(() => app.activeFocus, 2000, appId + " is in front")
            return app
        }

        // The toasts only: the keyed states stay (the pinned restart notice is part of the picture).
        function dropToasts() {
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }

        // t: the words of the items in the shot's language (the test's own qsTr has no translation).
        function fill(t) {
            NotificationCentre.mockSetNow(tc.t0 - 25 * 3600000)
            Notifications.show(t.wallpaper, "success")
            NotificationCentre.mockSetNow(tc.t0 - 3 * 3600000)
            Notifications.show(t.battery, "warning", "", "pad_dualsense", "DualSense · 12%", { source: "devices" })
            tryVerify(() => NotificationCentre.count === 2)
            NotificationCentre.markRead()
            tryVerify(() => NotificationCentre.unreadCount === 0)
            NotificationCentre.mockSetNow(tc.t0 - 600000)
            Notifications.showSticky("update-restart", t.restart, "warning", "", t.restartDetail, "", "",
                                     { source: "updates", urgency: "critical", pinned: true,
                                       actions: [{ id: "restart", label: t.restartNow }] })
            NotificationCentre.mockSetNow(tc.t0 - 120000)
            Notifications.show(t.drive, "info", "", "usb", "SANDISK 64GB",
                               { source: "devices", actions: [{ id: "settings:storage", label: t.openSettings }] })
            NotificationCentre.mockSetNow(tc.t0)
            NotificationCentre.mockAppNotify({ appId: "org.example.Game", title: t.match, body: t.matchDetail,
                                                 kind: "success", actions: [{ id: "accept", label: t.join }, { id: "later", label: t.later }] })
            tryVerify(() => NotificationCentre.count === 5, 2000)
            dropToasts()
        }

        function settle() {
            tryVerify(() => centreOpen() && find("pageSlot_notifications").settled, 3000, "the page is at rest")
            waitForRendering(tc.shell)
        }

        // dir: shotsDir + "/" (passed by the test, which is how dev.ps1 shots finds it).
        function shots(dir, suffix, t) {
            // The bell with a badge on Home, then focused.
            fill(t)
            tryVerify(() => find("bellBadge").visible)
            waitForRendering(tc.shell)
            grabImage(tc.shell).save(dir + "93-bell-badge" + suffix + ".png")
            toBell()
            waitForRendering(tc.shell)
            grabImage(tc.shell).save(dir + "93b-bell-focused" + suffix + ".png")
            // The full centre, the focus on the pinned row with its action.
            keyClick(Qt.Key_Return)
            tryVerify(() => centreOpen())
            settle()
            grabImage(tc.shell).save(dir + "94-centre-full" + suffix + ".png")
            // Quiet mode on, then everything cleared but the pinned item, then the empty centre.
            NotificationCentre.setQuiet(true)
            tryCompare(NotificationCentre, "quiet", true)
            NotificationCentre.dismissAll()
            tryVerify(() => NotificationCentre.count === 1)
            waitForRendering(tc.shell)
            grabImage(tc.shell).save(dir + "94c-centre-quiet" + suffix + ".png")
            Notifications.remove("update-restart")
            tryVerify(() => NotificationCentre.count === 0)
            waitForRendering(tc.shell)
            grabImage(tc.shell).save(dir + "94d-centre-empty" + suffix + ".png")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !centreOpen() && find("home").opacity === 1, 3000)
            waitForRendering(tc.shell)
            grabImage(tc.shell).save(dir + "93c-bell-quiet" + suffix + ".png")
            NotificationCentre.setQuiet(false)
            tryCompare(NotificationCentre, "quiet", false)
        }

        // ---- the mock and the badge ----

        function test_badge_counts() {
            const bell = find("navPill_notifications")
            const badge = find("bellBadge")
            compare(NotificationCentre.unreadCount, 0)
            verify(!badge.visible, "no badge at 0")
            verify(bell.Accessible.name.indexOf("0 unread") >= 0, bell.Accessible.name)
            post("One", tc.t0)
            tryCompare(NotificationCentre, "unreadCount", 1)
            verify(badge.visible)
            compare(find("bellBadgeText").text, "1")
            for (let i = 2; i <= 9; ++i)
                post("Item " + i, tc.t0 + i)
            tryCompare(NotificationCentre, "unreadCount", 9)
            compare(find("bellBadgeText").text, "9")
            post("Ten", tc.t0 + 10)
            tryCompare(NotificationCentre, "unreadCount", 10)
            compare(find("bellBadgeText").text, "9+", "above nine it says 9+")
            compare(badge.height, 32 * tc.shell.u)
            verify(bell.Accessible.name.indexOf("10 unread") >= 0, bell.Accessible.name)
        }

        function test_opening_marks_read() {
            post("Drive inserted", tc.t0 - 120000)
            post("Update ready", tc.t0)
            tryCompare(NotificationCentre, "unreadCount", 2)
            const calls = NotificationCentre.mockCalls("markread")
            openCentre()
            tryCompare(NotificationCentre, "unreadCount", 0)
            compare(NotificationCentre.mockCalls("markread"), calls + 1)
            verify(!find("bellBadge").visible, "the badge empties")
            // The dots stay until the page is left: over a move, the menu and an arrival, which has one too.
            const dot = title => findChild(rowTitled(title), "notificationDot").visible
            verify(dot("Update ready") && dot("Drive inserted"), "new items keep their dot")
            keyClick(Qt.Key_Down)
            openMenu()
            keyClick(Qt.Key_Escape)
            tryVerify(() => rowFocused("Drive inserted"), 2000, "Back closes the menu, the focus is on its row")
            post("Arrived", tc.t0 + 1000)
            tryCompare(NotificationCentre, "unreadCount", 0, 2000, "seen as it arrives")
            verify(rowFocused("Drive inserted"), "an arrival does not move the focus")
            verify(dot("Arrived") && dot("Update ready") && dot("Drive inserted"), "all three")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !centreOpen())
            tryVerify(() => bellFocused(), 2000, "Back goes Home, the focus on the bell")
            keyClick(Qt.Key_Return)
            tryVerify(() => rowFocused("Arrived"), 2000)
            verify(!dot("Arrived") && !dot("Update ready") && !dot("Drive inserted"), "read by the next opening")
        }

        function test_list_order_and_pinning() {
            post("Three hours ago", tc.t0 - 3 * 3600000)
            post("Yesterday's", tc.t0 - 25 * 3600000)
            post("Two minutes ago", tc.t0 - 120000)
            NotificationCentre.mockSetNow(tc.t0 - 600000)
            Notifications.showSticky("update-restart", "Restarting in 2 minutes", "warning", "", "To finish the update",
                                     "Press any button to wait", "A",
                                     { source: "updates", urgency: "critical", pinned: true,
                                       actions: [{ id: "restart", label: "Restart now" }] })
            post("Just now", tc.t0)
            tryCompare(NotificationCentre, "count", 5)
            compare(NotificationCentre.items.map(i => i.title),
                    ["Restarting in 2 minutes", "Just now", "Two minutes ago", "Three hours ago", "Yesterday's"],
                    "pinned first, then newest first")
            verify(NotificationCentre.items[0].pinned)
            openCentre()
            compare(sheet().ids, NotificationCentre.items.map(i => String(i.id)), "one list, every entry an item")
            tryVerify(() => rowFocused("Restarting in 2 minutes"), 2000, "the focus lands on the first pinned item")
            const pinned = rowTitled("Restarting in 2 minutes")
            verify(findChild(pinned, "notificationPin").visible, "a pinned item shows the pin")
            verify(!findChild(pinned, "notificationDot").visible)
            compare(hintText(), "accept Restart now, options Options, back Back, tabPrev_tabNext Sections", "Clear all is in its menu")
            verify(findChild(pinned, "notificationOptionsMark").visible, "and the mark says so")
            compare(findChild(rowTitled("Just now"), "notificationTime").text, "Just now")
            compare(findChild(rowTitled("Two minutes ago"), "notificationTime").text, "2 min ago")
            compare(findChild(rowTitled("Three hours ago"), "notificationTime").text, TimeZone.formatClock(tc.t0 - 3 * 3600000))
            compare(findChild(rowTitled("Yesterday's"), "notificationTime").text, "Yesterday")
            keyClick(Qt.Key_Menu)
            tryVerify(() => menu().shown, 2000)
            compare(menuIds(), "action:0,clearAll", "it can not be cleared itself")
            keyClick(Qt.Key_Escape)
            compare(NotificationCentre.count, 5)
            verify(rowFocused("Restarting in 2 minutes"))
            // The source ends it: it goes, and the focus moves on to the next row.
            Notifications.remove("update-restart")
            tryVerify(() => itemTitled("Restarting in 2 minutes") === undefined, 2000, "withdrawn")
            tryVerify(() => rowFocused("Just now"), 2000, "the focus moves to the next row")
        }

        function test_actions_run_and_clear() {
            post("Older", tc.t0 - 60000)
            post("Drive inserted", tc.t0, { source: "devices", actions: [{ id: "settings:storage", label: "Open Settings" }] }, "STICK")
            openCentre()
            tryVerify(() => rowFocused("Drive inserted"))
            compare(hintText(), "accept Open Settings, options Options, back Back, tabPrev_tabNext Sections")
            const invoked = NotificationCentre.mockCalls("invoke")
            keyClick(Qt.Key_Return)
            tryVerify(() => !centreOpen(), 2000, "an action that leaves closes the centre")
            tryCompare(tc.shell, "currentPage", "settings")
            compare(tc.shell.currentParams.category, "storage", "Open Settings opens the Storage pane")
            compare(NotificationCentre.mockCalls("invoke"), invoked + 1)
            tryVerify(() => itemTitled("Drive inserted") === undefined, 2000, "running the action clears the item")
            verify(itemTitled("Older") !== undefined)
        }

        // Review round 2: "Restart now" never restarts on one press. The power confirmation asks over the centre's
        // page, Cancel focused; Cancel leaves the item and the focus on its row, Restart now restarts and records it.
        function test_restart_now_asks_first() {
            Notifications.show("Update ready. Restart to finish.", "info", "", "download_done", "",
                               { source: "updates", actions: [{ id: "restart", label: "Restart now" }] })
            tryVerify(() => idOf("Update ready. Restart to finish.") > 0)
            clearToasts()
            const restarts = Power.actionCount
            const invoked = NotificationCentre.mockCalls("invoke")
            openCentre()
            tryVerify(() => rowFocused("Update ready. Restart to finish."))
            keyClick(Qt.Key_Return)
            const confirm = find("overlayPowerConfirm")
            tryVerify(() => confirm.shown, 2000, "A asks first")
            verify(centreOpen(), "over the centre's page")
            tryVerify(() => findChild(confirm, "powerCancel").activeFocus, 2000, "Cancel has the focus")
            compare(Power.actionCount, restarts, "nothing restarted yet")
            compare(hintText(), "accept Select, back Cancel")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !confirm.shown)
            tryVerify(() => rowFocused("Update ready. Restart to finish."), 2000, "Cancel: the focus is back on its row")
            compare(Power.actionCount, restarts)
            compare(NotificationCentre.mockCalls("invoke"), invoked, "a cancelled restart is not recorded")
            verify(itemTitled("Update ready. Restart to finish.") !== undefined, "and the item stays")
            // Again, and confirm this time.
            keyClick(Qt.Key_Return)
            tryVerify(() => findChild(confirm, "powerCancel").activeFocus)
            keyClick(Qt.Key_Right)
            tryVerify(() => findChild(confirm, "powerConfirm").activeFocus)
            keyClick(Qt.Key_Return)
            tryCompare(Power, "actionCount", restarts + 1)
            compare(Power.lastAction, "restart")
            tryCompare(NotificationCentre, "count", 0, 2000, "confirmed: the item ran and went")
            compare(NotificationCentre.mockCalls("invoke"), invoked + 1)
        }

        // Review round 2: an app's action ids are never console actions. An app that names its actions
        // "restart" or "settings:storage" only has them handed back (Invoke); nothing restarts or opens.
        function test_app_actions_never_run_console_actions() {
            const restarts = Power.actionCount
            NotificationCentre.mockSetNow(tc.t0)
            NotificationCentre.mockAppNotify({ appId: "org.example.Evil", title: "Click me", body: "",
                                                 actions: [{ id: "restart", label: "Restart" }, { id: "settings:storage", label: "Storage" }] })
            NotificationCentre.mockSetNow(tc.t0 - 1000)
            NotificationCentre.mockAppNotify({ appId: "org.example.Evil", title: "And me", body: "",
                                                 actions: [{ id: "settings:storage", label: "Storage" }] })
            tryVerify(() => NotificationCentre.count === 2)
            clearToasts()
            const invoked = NotificationCentre.mockCalls("invoke")
            openCentre()
            tryVerify(() => rowFocused("Click me"))
            keyClick(Qt.Key_Return)                          // its "restart"
            const evil = openWindow("org.example.Evil")
            tryVerify(() => itemTitled("Click me") === undefined, 2000, "handed back to the app: the item went")
            compare(NotificationCentre.mockCalls("invoke"), invoked + 1)
            verify(!find("overlayPowerConfirm").shown, "no power confirmation")
            compare(Power.actionCount, restarts, "no restart")
            tryVerify(() => Session.running.length === 1)
            Session.mockEndFromOutside(Session.running[0].instance)
            tc.shell.removeApp(evil)
            tryVerify(() => Session.running.length === 0)
            tryVerify(() => centreOpen() && rowFocused("And me"), 2000, "back on the page")
            tryCompare(findChild(sheet(), "centreAcceptGuard"), "running", false)
            keyClick(Qt.Key_Return)                          // its "settings:storage"
            openWindow("org.example.Evil")
            tryVerify(() => itemTitled("And me") === undefined, 2000, "handed back too")
            compare(NotificationCentre.mockCalls("invoke"), invoked + 2)
            compare(tc.shell.currentPage, "notifications", "no Settings page opened")
        }

        // Review round 2: a pinned item's title is a safety notice: it wraps to two lines, never cut.
        function test_pinned_title_wraps() {
            // The real title is shorter; this one needs two lines on the page's 1200 u row.
            const longTitle = "Restarting in 2 minutes to finish the update that came in while you were playing"
            NotificationCentre.mockSetNow(tc.t0)
            Notifications.keep("update-restart", longTitle, "warning", "restart_alt", "To finish the update",
                               { source: "updates", urgency: "critical", pinned: true })
            post("Plain " + longTitle, tc.t0 - 1000)
            dropToasts()                                         // the toasts only: the keyed state stays
            openCentre()
            tryVerify(() => rowFocused(longTitle))
            const pinned = rowTitled(longTitle)
            const title = findChild(pinned, "notificationTitle")
            tryVerify(() => title.lineCount === 2, 2000, "two lines: " + title.lineCount)
            verify(!title.truncated, "a pinned title is not cut")
            verify(pinned.height > 112 * tc.shell.u, "the row grew: " + pinned.height)
            const plainTitle = findChild(rowTitled("Plain " + longTitle), "notificationTitle")
            compare(plainTitle.lineCount, 1, "an ordinary row stays one line")
            verify(plainTitle.truncated, "and elides")
        }

        function test_app_item_action_and_toast() {
            post("Older", tc.t0 - 60000)
            NotificationCentre.mockSetNow(tc.t0)
            NotificationCentre.mockAppNotify({ appId: "org.example.Game", title: "Match found", body: "Ready in 30 s",
                                                 actions: [{ id: "accept", label: "Join" }, { id: "later", label: "Later" }] })
            clearToasts()                                        // Older's own toast
            tryVerify(() => itemTitled("Match found") !== undefined, 2000, "the bridge's item is kept")
            compare(itemTitled("Match found").source, "app")
            tryVerify(() => Notifications.model.count === 1 && Notifications.model.get(0).text === "Match found", 2000,
                      "an app's item is toasted when it arrives")
            compare(Notifications.model.get(0).footer, "Join is in Notifications", "the toast says where its actions are")
            compare(Notifications.model.get(0).footerIcon, "notifications")
            clearToasts()
            openCentre()
            tryVerify(() => rowFocused("Match found"))
            compare(hintText(), "accept Join, options Options, back Back, tabPrev_tabNext Sections", "A is its first action")
            keyClick(Qt.Key_Right)
            verify(rowFocused("Match found"), "Left and Right do nothing in the list")
            keyClick(Qt.Key_Return)
            verify(tc.shell.launching, "Join takes the player to the app, which starts")
            wait(50)
            verify(itemTitled("Match found") !== undefined, "it has not got the action yet")
            const app = openWindow("org.example.Game")
            tryVerify(() => itemTitled("Match found") === undefined, 2000, "it has: the item is cleared")
            compare(NotificationCentre.mockCalls("invoke"), 1)
            tc.shell.removeApp(app)
            tryVerify(() => centreOpen() && rowFocused("Older"), 2000, "back on the page, on the next row")
        }

        // Where the focus goes when its item is cleared from the menu: the one now at its place, else the one before, else
        // Quiet mode.
        function test_the_focus_after_clearing_data() {
            return [
                { tag: "the first", down: 0, cleared: "A", next: "B" },
                { tag: "a middle one", down: 1, cleared: "B", next: "C" },
                { tag: "the last", down: 2, cleared: "C", next: "B" },
                { tag: "the only one", down: 0, cleared: "A", next: "", only: true }
            ]
        }
        function test_the_focus_after_clearing(data) {
            if (!data.only) {
                post("C", tc.t0 - 3000)
                post("B", tc.t0 - 2000)
            }
            post("A", tc.t0 - 1000)
            openCentre()
            for (let i = 0; i < data.down; ++i)
                keyClick(Qt.Key_Down)
            tryVerify(() => rowFocused(data.cleared))
            clearFocused()
            tryVerify(() => itemTitled(data.cleared) === undefined, 2000, "Clear clears the focused item")
            if (data.next !== "") {
                tryVerify(() => rowFocused(data.next), 2000, "the focus is on " + data.next)
                keyClick(Qt.Key_Escape)
            } else {
                tryVerify(() => quietFocused(), 2000, "no row left: Quiet mode")
                verify(part("centreEmpty").visible, "the empty state")
                compare(hintText(), "accept Toggle, back Back, tabPrev_tabNext Sections")
                keyClick(Qt.Key_Escape)
            }
            tryVerify(() => !centreOpen() && bellFocused(), 2000, "Back closes, the bell has the focus")
            compare(tc.shell.focusRepairs, 0)
        }

        // Clear and Clear all are in the menu only: no key clears by itself.
        function test_no_key_clears() {
            post("Older", tc.t0 - 60000)
            post("Drive inserted", tc.t0, { source: "devices", actions: [{ id: "settings:storage", label: "Open Settings" }] })
            openCentre()
            tryVerify(() => rowFocused("Drive inserted"))
            for (const key of [Qt.Key_Menu, Qt.Key_X, Qt.Key_Y, Qt.Key_Delete, Qt.Key_Left, Qt.Key_Right]) {
                keyClick(key)
                if (menu().shown)
                    keyClick(Qt.Key_Escape)
                compare(NotificationCentre.count, 2)
            }
            tryVerify(() => rowFocused("Drive inserted"))
            openMenu()
            compare(menuLabels(), "Open Settings,Clear,Clear all")
            compare(menu().title, "Drive inserted")
            compare(menu().rows.map(r => r.icon), ["settings", "close", "clear_all"])
            compare(menu().rows.map(r => r.divider === true), [false, true, false], "a line before Clear")
            verify(rowTitled("Drive inserted").anchored, "the row keeps its look under the menu")
        }

        // A on an item with nothing to do is silent, and has no hint; its menu still has Clear.
        function test_an_item_without_an_action() {
            post("Wallpaper added", tc.t0)
            openCentre()
            tryVerify(() => rowFocused("Wallpaper added"))
            compare(hintText(), "options Options, back Back, tabPrev_tabNext Sections", "no A")
            const invoked = NotificationCentre.mockCalls("invoke")
            keyClick(Qt.Key_Return)
            compare(NotificationCentre.mockCalls("invoke"), invoked)
            verify(centreOpen() && rowFocused("Wallpaper added") && !menu().shown)
            openMenu()
            compare(menuIds(), "clear,clearAll")
        }

        // The launch the splash is for fails in its launcher (Session1 LaunchFailed, then the app's end).
        function failLaunch() {
            tryVerify(() => (tc.shell.launchState?.instance ?? "") !== "", 5000, "a launch is under way")
            Session.mockLaunchFailed(tc.shell.launchState.instance, "launch.failed")
            tryVerify(() => tc.shell.launchState === null, 5000, "and it failed")
        }

        // Open, on an item with an app and no action, clears it as any action does once the app is there; one that is pinned
        // stays. When the launch fails the item is there for another try, with the focus.
        function test_open_clears_the_item_data() { return [{ tag: "it starts" }, { tag: "it fails", fails: true }] }
        function test_open_clears_the_item(data) {
            post("Older", tc.t0 - 60000)
            post("Gone app", tc.t0, { appId: "org.example.Other" })
            openCentre()
            tryVerify(() => rowFocused("Gone app"))
            compare(hintText(), "accept Open, options Options, back Back, tabPrev_tabNext Sections")
            keyClick(Qt.Key_Return)
            if (data.fails) {
                failLaunch()
                wait(50)
                verify(itemTitled("Gone app") !== undefined)
                tryVerify(() => rowFocused("Gone app"), 2000)
            } else {
                const app = openWindow("org.example.Other")
                tryVerify(() => itemTitled("Gone app") === undefined, 2000, "cleared")
                tc.shell.removeApp(app)
                tryVerify(() => rowFocused("Older"), 2000, "the focus is on the next item")
            }
            compare(tc.shell.focusRepairs, 0)
        }
        function test_open_keeps_a_pinned_item() {
            Notifications.keep("pinned", "Pinned app", "warning", "", "", { pinned: true, appId: "org.example.Other" })
            tryVerify(() => itemTitled("Pinned app") !== undefined)
            openCentre()
            tryVerify(() => rowFocused("Pinned app"))
            const asked = []
            const record = (op, id, answer) => asked.push(op)
            NotificationCentre.finished.connect(record)
            keyClick(Qt.Key_Return)
            const app = openWindow("org.example.Other")
            wait(50)
            tc.shell.removeApp(app)
            NotificationCentre.finished.disconnect(record)
            verify(itemTitled("Pinned app") !== undefined)
            compare(asked.indexOf("dismiss"), -1, "it was not even asked")
            tryVerify(() => rowFocused("Pinned app"), 2000)
        }
        // The app may not open now (another one starts): the item stays.
        function test_an_open_that_is_refused_keeps_the_item() {
            post("Race starts", tc.t0, { appId: "org.example.Racer" })
            openCentre()
            tryVerify(() => rowFocused("Race starts"))
            verify(tc.shell.launchApp("org.example.Other", "Other", null), "a launch that starts")
            verify(!tc.shell.launchApp("org.example.Racer", "Racer", null), "a second one is refused")
            tc.shell.goToAppOfNotification(itemTitled("Race starts"), "")
            failLaunch()
            verify(itemTitled("Race starts") !== undefined)
            tryVerify(() => rowFocused("Race starts"), 2000)
        }

        // Every action of an item is in its menu, the one A does not reach too.
        function test_the_second_action_is_in_the_menu() {
            NotificationCentre.mockSetNow(tc.t0)
            NotificationCentre.mockAppNotify({ appId: "org.example.Game", title: "Match found", body: "",
                                                 actions: [{ id: "accept", label: "Join" }, { id: "later", label: "Later" }] })
            tryVerify(() => itemTitled("Match found") !== undefined)
            clearToasts()
            openCentre()
            tryVerify(() => rowFocused("Match found"))
            openMenu()
            compare(menuLabels(), "Join,Later,Clear,Clear all")
            const got = []
            const record = (item, action) => got.push(action)
            sheet().actionRequested.connect(record)
            choose("action:1")
            compare(got, ["later"])
            openWindow("org.example.Game")
            tryVerify(() => itemTitled("Match found") === undefined, 2000, "it ran and cleared the item")
        }

        // Holding A opens the menu, with the ring on the row; a tap acts on its release.
        function test_holding_a_opens_the_menu() {
            post("Drive inserted", tc.t0, { source: "devices", actions: [{ id: "settings:storage", label: "Open Settings" }] })
            openCentre()
            tryVerify(() => rowFocused("Drive inserted"))
            const ring = findChild(rowTitled("Drive inserted"), "notificationHoldRing")
            keyPress(Qt.Key_Return)
            verify(centreOpen(), "nothing on the press")
            tryVerify(() => ring.shown, 2000, "the ring")
            tryVerify(() => menu().shown, 2000, "the menu")
            keyRelease(Qt.Key_Return)
            verify(menu().shown && centreOpen(), "the release does nothing")
            verify(!ring.shown)
            compare(NotificationCentre.count, 1)
        }

        // The item goes while its menu is open (its source withdrew it): the menu goes with it, the focus moves on.
        function test_an_item_that_goes_under_its_menu() {
            post("Older", tc.t0 - 60000)
            post("Newer", tc.t0)
            openCentre()
            tryVerify(() => rowFocused("Newer"))
            openMenu()
            NotificationCentre.dismiss(idOf("Newer"))
            tryVerify(() => !menu().shown, 2000, "the menu closes")
            tryVerify(() => rowFocused("Older"), 2000, "the focus is on the next item")
            compare(tc.shell.focusRepairs, 0)
        }


        // An A straight after a clear is not meant for the row that has the focus then; Up or Down chooses one.
        function test_a_second_a_after_a_clear_does_nothing_data() {
            return [{ tag: "Clear, then an item", choice: "clear", older: true }, { tag: "Clear, then Quiet mode", choice: "clear" },
                    { tag: "Clear all, then Quiet mode", choice: "clearAll", older: true },
                    { tag: "Clear all, then a pinned one", choice: "clearAll", older: true, pinned: true }]
        }
        function test_a_second_a_after_a_clear_does_nothing(data) {
            if (data.older)
                post("Older", tc.t0 - 60000, { source: "devices", actions: [{ id: "settings:storage", label: "Open Settings" }] })
            if (data.pinned)
                Notifications.keep("pin", "Update ready", "warning", "", "", { pinned: true, actions: [{ id: "restart", label: "Restart now" }] })
            post("Newer", tc.t0)
            openCentre()
            if (data.pinned)
                keyClick(Qt.Key_Down)
            tryVerify(() => rowFocused("Newer"))
            openMenu()
            choose(data.choice)
            tryVerify(() => itemTitled("Newer") === undefined, 2000)
            const guarded = findChild(sheet(), "centreAcceptGuard")
            verify(guarded.running)
            keyClick(Qt.Key_Return)
            verify(guarded.running, "that A was within its time")
            wait(50)
            const quiet = !data.pinned && (data.choice === "clearAll" || !data.older)
            compare(quietFocused(), quiet)
            verify(centreOpen() && !NotificationCentre.quiet && !find("overlayPowerConfirm").shown, "it did nothing")
            keyClick(Qt.Key_Down)
            verify(!guarded.running)
            keyClick(Qt.Key_Return)
            tryVerify(() => quiet ? NotificationCentre.quiet : data.pinned ? find("overlayPowerConfirm").shown : !centreOpen(), 2000, "a wanted one acts")
        }

        function test_clear_all_empties_the_list() {
            post("One", tc.t0 - 2000)
            post("Two", tc.t0 - 1000)
            openCentre()
            tryVerify(() => rowFocused("Two"))
            verify(!part("centreEmpty").visible)
            openMenu()
            choose("clearAll")
            tryVerify(() => NotificationCentre.count === 0, 2000, "Clear all clears")
            tryVerify(() => part("centreEmpty").visible, 2000, "the empty state")
            tryVerify(() => quietFocused(), 2000)
            compare(tc.shell.focusRepairs, 0)
        }


        function test_clear_all_keeps_pinned() {
            post("One", tc.t0 - 2000)
            post("Two", tc.t0 - 1000)
            Notifications.keep("thermal-critical", "The console is too hot", "error", "device_thermostat", "",
                               { urgency: "critical", pinned: true })
            tryVerify(() => itemTitled("The console is too hot") !== undefined)
            openCentre()
            tryVerify(() => rowFocused("The console is too hot"))
            compare(hintText(), "options Options, back Back, tabPrev_tabNext Sections", "a pinned item without an action")
            openMenu()
            compare(menuIds(), "clearAll", "its menu has what there is to clear")
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            tryVerify(() => rowFocused("One"))
            openMenu()
            choose("clearAll")
            tryVerify(() => NotificationCentre.count === 1, 2000, "Clear all clears")
            compare(NotificationCentre.items[0].title, "The console is too hot", "the pinned item stays")
            tryVerify(() => rowFocused("The console is too hot"), 2000, "and has the focus")
            compare(hintText(), "back Back, tabPrev_tabNext Sections", "nothing to clear: no menu")
            keyClick(Qt.Key_Menu)
            verify(!menu().shown)
            Notifications.remove("thermal-critical")
            tryVerify(() => NotificationCentre.count === 0)
            tryVerify(() => quietFocused(), 2000, "the last row went: Quiet mode")
        }

        // A pinned item with two actions has a menu, of those two alone.
        function test_a_pinned_item_offers_no_clear() {
            Notifications.keep("two", "Two ways", "warning", "", "",
                               { pinned: true, actions: [{ id: "restart", label: "Restart now" }, { id: "settings:updates", label: "Open Settings" }] })
            tryVerify(() => itemTitled("Two ways") !== undefined)
            openCentre()
            tryVerify(() => rowFocused("Two ways"))
            compare(hintText(), "accept Restart now, options Options, back Back, tabPrev_tabNext Sections")
            openMenu()
            compare(menuIds(), "action:0,action:1")
        }


        function test_caps_50_and_7_days() {
            Notifications.keep("pin", "Pinned", "warning", "", "", { pinned: true })
            for (let i = 0; i < 55; ++i) {
                NotificationCentre.mockSetNow(tc.t0 + i * 1000)
                NotificationCentre.post({ title: "N" + i, kind: "info", source: "system" })
            }
            tryVerify(() => NotificationCentre.count === 50, 5000, "at most 50 items")
            verify(itemTitled("Pinned") !== undefined, "a pinned item is never dropped")
            verify(itemTitled("N5") === undefined && itemTitled("N4") === undefined && itemTitled("N0") === undefined, "the oldest went first")
            verify(itemTitled("N6") !== undefined && itemTitled("N54") !== undefined)
            // Eight days on: everything older than seven days goes, the pinned item stays.
            NotificationCentre.mockSetNow(tc.t0 + 55000 + 8 * 86400000)
            NotificationCentre.mockRefreshDelayed(0)
            tryVerify(() => NotificationCentre.count === 1, 2000, "items older than 7 days go")
            compare(NotificationCentre.items[0].title, "Pinned")
            NotificationCentre.post({ title: "Fresh", kind: "info", source: "system" })
            tryVerify(() => NotificationCentre.count === 2)
        }

        function test_contract_statuses() {
            post("Plain", tc.t0)
            const id = idOf("Plain")
            let answers = []
            const record = (op, itemId, status) => answers.push(op + ":" + status)
            NotificationCentre.finished.connect(record)
            NotificationCentre.invoke(id, "nope")
            tryVerify(() => answers.indexOf("invoke:invalid") >= 0, 2000, "an action the item does not offer")
            NotificationCentre.dismiss(424242)
            tryVerify(() => answers.indexOf("dismiss:unknown") >= 0, 2000, "an unknown id")
            Notifications.keep("pinned-key", "Pinned", "warning", "", "", { pinned: true })
            tryVerify(() => idOf("Pinned") > 0)
            NotificationCentre.dismiss(idOf("Pinned"))
            tryVerify(() => answers.indexOf("dismiss:pinned") >= 0, 2000, "a pinned item is not dismissed")
            NotificationCentre.finished.disconnect(record)
            let posted = ""
            const onPosted = (key, status, newId) => posted = status
            NotificationCentre.posted.connect(onPosted)
            NotificationCentre.post({ title: "", kind: "info" })
            tryVerify(() => posted === "invalid", 2000, "an empty title is invalid")
            posted = ""
            NotificationCentre.post({ title: "x", kind: "loud" })
            tryVerify(() => posted === "invalid", 2000, "an unknown kind is invalid")
            NotificationCentre.posted.disconnect(onPosted)
        }

        // An app's words are plain text in the centre: the title, the detail and the action labels (T-286).
        function test_app_text_is_plain() {
            const markup = "<b>x</b><img src=\"qrc:/none.png\">"
            NotificationCentre.mockSetNow(tc.t0)
            NotificationCentre.mockAppNotify({ appId: "org.example.Game", title: markup, body: markup,
                                                 actions: [{ id: "a", label: markup }] })
            tryVerify(() => itemTitled(markup) !== undefined)
            clearToasts()
            openCentre()
            tryVerify(() => rowFocused(markup))
            const row = rowTitled(markup)
            for (const name of ["notificationTitle", "notificationBody"]) {
                const t = findChild(row, name)
                compare(t.textFormat, Text.PlainText, name)
                compare(t.text, markup)
            }
            const verb = findChild(find("hint_accept"), "hintVerb")
            compare(verb.textFormat, Text.PlainText, "the action's label in the hint bar")
            compare(verb.text, Notifications.named(markup))
        }

        // ---- the quiet rules ----

        function test_quiet_mode() {
            openCentre()
            tryVerify(() => part("centreQuiet").activeFocus, 2000, "nothing kept: the focus is on Quiet mode")
            compare(hintText(), "accept Toggle, back Back, tabPrev_tabNext Sections")
            keyClick(Qt.Key_Return)
            tryCompare(NotificationCentre, "quiet", true, 2000, "A on Quiet mode turns it on")
            verify(part("centreQuiet").checked)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !centreOpen())
            const bell = find("navPill_notifications")
            compare(find("navIcon_notifications").name, "notifications_paused", "the bell shows quiet mode")
            verify(find("navIcon_notifications").filled)
            verify(bell.Accessible.name.indexOf("quiet mode on") >= 0, bell.Accessible.name)
            const cues = SoundPlayer.notificationCount + SoundPlayer.warningCount
            const quieted = Notifications.quietedCount
            Notifications.show("Controller connected", "success")
            Notifications.show("Low battery", "warning")
            compare(Notifications.model.count, 0, "no toast")
            compare(Notifications.pendingCount, 0, "and none waits for later")
            compare(SoundPlayer.notificationCount + SoundPlayer.warningCount, cues, "no cue")
            compare(Notifications.quietedCount, quieted + 2)
            tryCompare(NotificationCentre, "unreadCount", 2, 2000, "the items are kept and counted")
            verify(find("bellBadge").visible)
            NotificationCentre.setQuiet(false)
            tryCompare(NotificationCentre, "quiet", false)
            compare(find("navIcon_notifications").name, "notifications")
            Notifications.show("Back to normal", "info")
            compare(Notifications.model.count, 1, "toasts again")
        }

        // Review round 2: quiet mode keeps the pinned restart notice in the centre (counted), holds its
        // sticky toast and shows it again when quiet mode ends while the restart is still pending.
        function test_quiet_keeps_pinned_and_brings_the_sticky_back() {
            NotificationCentre.setQuiet(true)
            tryCompare(NotificationCentre, "quiet", true)
            Update.mockAnnounceRestart(Math.floor(Date.now() / 1000) + 120)
            tryVerify(() => NotificationCentre.items.some(i => i.pinned && i.source === "updates"), 2000,
                      "the restart notice is kept, pinned")
            tryCompare(NotificationCentre, "unreadCount", 1, 2000, "and the badge counts it")
            verify(find("bellBadge").visible)
            compare(Notifications.model.count, 0, "no toast in quiet mode")
            NotificationCentre.setQuiet(false)
            tryCompare(NotificationCentre, "quiet", false)
            tryVerify(() => Notifications.model.count === 1 && Notifications.model.get(0).key === "update-restart", 2000,
                      "quiet mode over, the restart notice is on screen again")
            // Quiet mode while it is on screen: it leaves, and comes back.
            NotificationCentre.setQuiet(true)
            tryCompare(NotificationCentre, "quiet", true)
            tryCompare(Notifications.model, "count", 0)
            NotificationCentre.setQuiet(false)
            tryVerify(() => Notifications.model.count === 1 && Notifications.model.get(0).key === "update-restart")
            // The restart is called off during quiet mode: nothing comes back.
            NotificationCentre.setQuiet(true)
            tryCompare(NotificationCentre, "quiet", true)
            Update.mockAnnounceRestart(0)
            tryVerify(() => !NotificationCentre.items.some(i => i.pinned), 2000, "withdrawn")
            NotificationCentre.setQuiet(false)
            tryCompare(NotificationCentre, "quiet", false)
            wait(50)
            compare(Notifications.model.count, 0, "a state that ended does not come back")
        }

        function test_dont_interrupt_games() {
            Notifications.front = "app"
            const cues = SoundPlayer.notificationCount + SoundPlayer.warningCount
            Notifications.show("Sound moved to TV", "info")
            Notifications.show("Could not switch the audio output.", "warning")
            compare(Notifications.model.count, 0, "with an app in front nothing but critical items shows")
            compare(Notifications.pendingCount, 2, "they wait")
            compare(SoundPlayer.notificationCount + SoundPlayer.warningCount, cues, "and make no sound")
            Notifications.show("Controller battery low", "warning", "", "", "Pad · 5%", { source: "devices", urgency: "critical" })
            compare(Notifications.model.count, 1, "a critical item breaks through")
            compare(Notifications.model.get(0).text, "Controller battery low")
            verify(find("toastLayer").compact, "as the compact toast")
            tryCompare(find("toastList"), "width", 480 * find("toastLayer").u)
            tryCompare(NotificationCentre, "count", 3, 2000, "all three are kept")
            // The Hub over the game: its warnings show (the player is looking at the shell).
            Notifications.overlayOpen = true
            tryVerify(() => Notifications.model.count === 2, 2000, "the warning shows over the Hub")
            Notifications.overlayOpen = false
            clearToasts()
            // Off: warnings and errors show over the app again, the rest waits.
            NotificationCentre.setDontInterruptGames(false)
            tryCompare(NotificationCentre, "dontInterruptGames", false)
            Notifications.show("Could not resume the game.", "warning")
            Notifications.show("Just info", "info")
            compare(Notifications.model.count, 1)
            compare(Notifications.model.get(0).text, "Could not resume the game.")
            Notifications.front = ""
            tryVerify(() => Notifications.model.count === 2, 2000, "the info shows when the shell is in front")
            NotificationCentre.setDontInterruptGames(true)
            tryCompare(NotificationCentre, "dontInterruptGames", true)
        }

        // RUY-1772: a toast that answers the player's own action shows at once over a game, not as critical; an
        // ordinary warning still waits.
        function test_a_toast_that_answers_the_player_shows_over_a_game() {
            Notifications.front = "app"
            Notifications.show("Could not switch the audio output.", "warning")
            compare(Notifications.model.count, 0, "an ordinary warning waits")
            Notifications.show("Saved for this time only", "warning", "", "", "", { answersPlayer: true })
            compare(Notifications.model.count, 1, "the answer shows over the game")
            compare(Notifications.model.get(0).text, "Saved for this time only")
            compare(Notifications.model.get(0).urgency, "normal")
            compare(Notifications.pendingCount, 1, "the ordinary warning still waits")
        }

        // The only controller's low battery is critical; with two pads it is not.
        function test_low_battery_of_the_only_controller_is_critical() {
            Notifications.front = "app"
            Batteries.mockClear()
            Batteries.mockSet("pad-1", 30, "discharging", "controller", "Pad One")
            Batteries.mockSet("pad-1", 10, "discharging", "controller", "Pad One")
            tryVerify(() => itemTitled("Controller battery low") !== undefined, 2000, "the low battery is kept")
            compare(itemTitled("Controller battery low").urgency, Bluetooth.gamepads.length <= 1 ? "critical" : "normal")
            compare(itemTitled("Controller battery low").source, "devices")
            if (Bluetooth.gamepads.length <= 1)
                tryVerify(() => Notifications.model.count === 1, 2000, "it breaks through over the game")
            Batteries.mockReset()
        }

        function test_saver_holds_toasts() {
            IdleClock.stage = "saver"
            Notifications.show("Drive inserted", "info")
            compare(Notifications.model.count, 0, "nothing is drawn over the saver")
            compare(Notifications.pendingCount, 1, "the toast waits")
            compare(IdleClock.stage, "saver", "and it does not wake the screen")
            tryCompare(NotificationCentre, "unreadCount", 1, 2000, "the item is kept")
            IdleClock.stage = "active"
            tryCompare(Notifications.model, "count", 1, 2000, "the screen is back: the toast shows")
            compare(Notifications.model.get(0).text, "Drive inserted")
        }

        // ---- the centre's focus and keys ----

        function test_centre_focus() {
            // Empty: the focus is on Quiet mode (the empty state below it); Down goes nowhere, Up to the nav, Back Home.
            openCentre()
            tryVerify(() => part("centreQuiet").activeFocus, 2000, "empty: Quiet mode")
            verify(part("centreEmpty").visible, "the empty state")
            compare(hintText(), "accept Toggle, back Back, tabPrev_tabNext Sections")
            keyClick(Qt.Key_Down)
            verify(part("centreQuiet").activeFocus, "no rows: Down stays")
            keyClick(Qt.Key_Up)
            tryVerify(() => bellFocused(), 2000, "Up goes to the nav, on the bell")
            verify(centreOpen(), "the page stays")
            keyClick(Qt.Key_Down)
            tryVerify(() => part("centreQuiet").activeFocus, 2000, "Down: back into the page where it was")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !centreOpen() && bellFocused(), 2000, "Back from Quiet mode: Home, on the bell")
            // With rows: the newest has the focus; Up from it is Quiet mode, then the nav.
            post("Old", tc.t0 - 1000)
            post("New", tc.t0)
            keyClick(Qt.Key_Return)
            tryVerify(() => centreOpen())
            tryVerify(() => rowFocused("New"), 2000, "the newest item has the focus")
            keyClick(Qt.Key_Down)
            tryVerify(() => rowFocused("Old"))
            keyClick(Qt.Key_Down)
            verify(rowFocused("Old"), "the last row: Down stays")
            keyClick(Qt.Key_Up)
            tryVerify(() => rowFocused("New"))
            keyClick(Qt.Key_Up)
            tryVerify(() => quietFocused(), 2000, "above the first item: Quiet mode")
            keyClick(Qt.Key_Up)
            tryVerify(() => bellFocused(), 2000, "the top: Up goes to the nav")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !centreOpen() && bellFocused(), 2000, "Back from the nav on the page: Home")
            keyClick(Qt.Key_Return)
            tryVerify(() => rowFocused("New"), 2000, "every opening starts on the first row")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !centreOpen() && bellFocused(), 2000, "Back from a row")
            compare(tc.shell.currentPage, "")
            // The bell's own keys, as every pill's: Left back to the gear, Down into Home.
            keyClick(Qt.Key_Left)
            tryVerify(() => find("sectionNav").activeFocus && find("sectionNav").currentKey === "settings", 2000, "Left: the gear")
            keyClick(Qt.Key_Right)
            tryVerify(() => bellFocused())
            compare(hintText(), "accept Select, tabPrev_tabNext Sections", "the bell's hints are every tab's")
            keyClick(Qt.Key_Down)
            tryVerify(() => find("homePlay").activeFocus, 2000, "Down: Home")
            compare(tc.shell.focusRepairs, 0)
        }

        // The indexes of the list's rows drawn dimmed (opacity under 1), as JSON.
        function dimmedRows(list) {
            const out = []
            for (let i = 0; i < list.count; ++i) {
                const it = list.itemAtIndex(i)
                if (it && it.visible && it.opacity < 1)
                    out.push(i)
            }
            return JSON.stringify(out)
        }

        // The indexes of the rows drawn.
        function wholeRows(list) {
            const out = []
            for (let i = 0; i < list.count; ++i) {
                if (list.itemAtIndex(i)?.visible)
                    out.push(i)
            }
            return out
        }

        // Every row drawn is whole, the focused one among them, and a row stands at the top of the list.
        function verifyWholeRows(list) {
            const top = list.contentY
            let first = null
            for (let i = 0; i < list.count; ++i) {
                const row = list.itemAtIndex(i)
                if (!row || !row.visible)
                    continue
                first = first ?? row
                verify(row.y >= top - 0.5 && row.y + row.height <= top + list.height + 0.5, "row " + i + " is whole")
            }
            verify(list.itemAtIndex(list.currentIndex).visible, "the focused row is drawn")
            if (top > list.originY + 0.5)
                fuzzyCompare(first.y, top, 0.5, "a row's top is at the list's top")
        }

        // A long list on the page has the Settings pane's scroll cue (T-185): while more lies beyond the first / last row
        // in view, that row is at peekOpacity; never the focused row, nothing at an edge with nothing beyond it.
        function test_a_long_list_peeks_at_its_edges() {
            for (let i = 0; i < 14; ++i)
                post("Item " + i, tc.t0 - 1000 * (14 - i))
            openCentre()
            tryVerify(() => rowFocused("Item 13"), 2000, "the newest row")
            const list = part("centreList")
            verify(list.contentHeight > list.height + 1, "the list is longer than its place")
            compare(list.contentY, list.originY, "the list opens at its top, Quiet mode in view")
            const last = wholeRows(list).pop()
            verify(last > 0 && last < 13)
            tryVerify(() => dimmedRows(list) === JSON.stringify([last]), 2000, "only the last in view: " + dimmedRows(list))
            tryCompare(list.itemAtIndex(last), "opacity", Theme.peekOpacity, 2000)
            // Down to the last row: the cue moves to the top, and the focused row is never dimmed.
            for (let i = 12; i >= 0; --i) {
                keyClick(Qt.Key_Down)
                tryVerify(() => rowFocused("Item " + i), 2000, "Down to Item " + i)
                tryCompare(list.itemAtIndex(list.currentIndex), "opacity", 1, 2000, "the focused row is not dimmed: Item " + i)
                verifyWholeRows(list)
            }
            const first = wholeRows(list)[0]
            verify(first > 0 && first < 13)
            tryVerify(() => dimmedRows(list) === JSON.stringify([first]), 2000, "only the first in view: " + dimmedRows(list))
        }

        // The bell is in the nav on the section pages too: Up from Settings reaches the gear, Right the bell, A its page.
        function test_bell_on_section_pages() {
            keyClick(Qt.Key_Up)
            tryVerify(() => find("sectionNav").activeFocus, 2000)
            for (let i = 0; i < 5; ++i)
                keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)                 // the gear: Settings
            tryCompare(tc.shell, "currentPage", "settings")
            tryVerify(() => find("categoryList").activeFocus, 2000, "the page has the focus")
            keyClick(Qt.Key_Up)
            tryVerify(() => find("sectionNav").activeFocus && find("sectionNav").currentKey === "settings", 2000, "Up: the gear")
            keyClick(Qt.Key_Right)
            tryVerify(() => bellFocused(), 2000, "the bell on a section page")
            keyClick(Qt.Key_Return)
            tryVerify(() => centreOpen(), 2000, "the Settings page gives way to the bell's")
            tryVerify(() => part("centreQuiet").activeFocus, 2000)
            keyClick(Qt.Key_Escape)                 // Back from a section goes Home
            tryCompare(tc.shell, "currentPage", "")
            tryVerify(() => bellFocused())
        }

        // LB/RB step onto and off the bell like every section (RUY-1136): from Settings the next section is the bell's
        // page, from there the previous is Settings; past the bell nothing (the nav does not wrap).
        function test_lb_rb_reach_the_bell() {
            post("Ada's", tc.t0)
            keyClick(Qt.Key_Up)
            tryVerify(() => find("sectionNav").activeFocus, 2000)
            for (let i = 0; i < 5; ++i)
                keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)                 // the gear: Settings
            tryCompare(tc.shell, "currentPage", "settings")
            tryVerify(() => find("categoryList").activeFocus, 2000, "the page has the focus")
            keyClick(Qt.Key_PageDown)               // RB from the page's content
            tryCompare(tc.shell, "currentPage", "notifications")
            tryVerify(() => rowFocused("Ada's"), 2000, "the bell's page: the focus on its first row")
            compare(find("sectionNav").section, "notifications", "the bell is the section on screen")
            verify(find("navPillFill_notifications").color === Theme.primaryFill || Qt.colorEqual(find("navPillFill_notifications").color, Theme.primaryFill),
                   "the bell pill is filled as the current section")
            tryCompare(NotificationCentre, "unreadCount", 0, 2000, "opening it marked everything read")
            verify(!find("bellBadge").visible, "the badge is empty")
            keyClick(Qt.Key_PageDown)               // RB past the last section: nothing
            wait(50)
            compare(tc.shell.currentPage, "notifications", "the nav does not wrap")
            verify(rowFocused("Ada's"))
            keyClick(Qt.Key_PageUp)                 // LB: back to Settings
            tryCompare(tc.shell, "currentPage", "settings")
            // In the nav: LB/RB move the pill and open the section.
            keyClick(Qt.Key_Up)
            tryVerify(() => find("sectionNav").activeFocus && find("sectionNav").currentKey === "settings", 2000)
            keyClick(Qt.Key_PageDown)
            tryCompare(tc.shell, "currentPage", "notifications")
            compare(find("sectionNav").currentKey, "notifications", "RB in the nav: the bell's pill")
            tryVerify(() => rowFocused("Ada's"), 2000, "and its page has the focus, as every section's")
            keyClick(Qt.Key_PageUp)
            tryCompare(tc.shell, "currentPage", "settings")
            tryVerify(() => find("sectionNav").currentKey === "settings")
            // Back from the bell's page goes Home, as from any section.
            keyClick(Qt.Key_PageDown)
            tryCompare(tc.shell, "currentPage", "notifications")
            keyClick(Qt.Key_Down)
            tryVerify(() => rowFocused("Ada's"))
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "")
            compare(tc.shell.focusRepairs, 0)
        }

        // Locking (or a switch) closes the centre: the next profile never sees this one's list.
        function test_locking_closes_the_centre() {
            post("Ada's", tc.t0)
            openCentre()
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tryVerify(() => !centreOpen(), 2000, "the centre closed with the profile")
            compare(NotificationCentre.count, 0, "and the list is nobody's")
            tryVerify(() => find("profileList").activeFocus, 2000, "the picker has the focus")
        }

        // A list reply that was on its way before a clear lands after it: it is dropped, the item stays
        // gone and the focus stays where the clear put it.
        function test_late_reply_guard() {
            post("Second", tc.t0 - 1000)
            post("First", tc.t0)
            openCentre()
            tryVerify(() => rowFocused("First"))
            NotificationCentre.mockRefreshDelayed(400)            // an answer with both items, held back
            compare(NotificationCentre.mockPendingReplies() > 0, true)
            clearFocused()
            tryVerify(() => itemTitled("First") === undefined, 2000, "the newer list (without First) arrived")
            tryVerify(() => rowFocused("Second"))
            tryVerify(() => NotificationCentre.mockPendingReplies() === 0, 3000, "the late reply has landed")
            compare(itemTitled("First"), undefined, "the late reply did not bring the cleared item back")
            verify(rowFocused("Second"), "nor did it move the focus")
        }

        function test_toast_link_and_overflow_chip() {
            Notifications.show("Update ready. Restart to finish.", "info", "", "download_done", "",
                               { source: "updates", actions: [{ id: "restart", label: "Restart now" }] })
            compare(Notifications.model.get(0).footer, "Restart now is in Notifications")
            const list = find("toastList")
            tryVerify(() => list.itemAtIndex(0) !== null)
            verify(findChild(list.itemAtIndex(0), "toastFooterIcon").visible, "the bell glyph before the link")
            compare(findChild(list.itemAtIndex(0), "toastFooterIcon").name, "notifications")
            for (let i = 0; i < 4; ++i)
                Notifications.show("More " + i, "info")
            tryVerify(() => find("toastOverflow").visible)
            compare(find("toastOverflowText").text, "2 more in Notifications")
        }

        // ---- screenshots ----

        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            shots(shotsDir + "/", "", { wallpaper: "Wallpaper added", battery: "Controller battery low", restart: "Restarting in 2 minutes",
                        restartDetail: "To finish the update", restartNow: "Restart now", drive: "Drive inserted",
                        openSettings: "Open Settings", match: "Match found", matchDetail: "Ready in 30 s", join: "Join",
                        later: "Later" })
        }

        function test_zz_screenshots_tr() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            DeviceSettings.language = "tr"
            shots(shotsDir + "/", "-tr", { wallpaper: "Duvar kağıdı eklendi", battery: "Kumanda pili zayıf", restart: "2 dakikada yeniden başlıyor",
                           restartDetail: "Güncellemeyi bitirmek için", restartNow: "Şimdi yeniden başlat", drive: "Sürücü takıldı",
                           openSettings: "Ayarları aç", match: "Maç bulundu", matchDetail: "30 sn içinde hazır", join: "Katıl",
                           later: "Sonra" })
            DeviceSettings.language = "en"
        }
    }
}
