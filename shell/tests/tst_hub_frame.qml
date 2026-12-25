import QtQuick
import QtTest
import RuyaShell
import "HubKeys.js" as HubKeys

// The Ruya Hub's frame (RUY-2033, 02 §1.6, 04 §5.11): one fixed panel with the tab bar, the tab's name and one region. Where the
// panel stands on every tab, the keys of the bar and of the rows, where the focus goes, the hints, a tab that goes while the Hub
// is open, and that Back sends the game one Thaw from anywhere. Signs in as Ada (p2).
Item {
    id: host
    width: 1920
    height: 1080

    readonly property var six: ["apps", "notifications", "performance", "audio", "controllers", "power"]
    readonly property var names: ["Apps", "Notifications", "Performance", "Audio", "Controllers", "Settings & power"]
    readonly property var firstKeys: ({ apps: "app:org.example.Racer", notifications: "notifications:quiet", performance: "performance:overlay",
                                        audio: "audio:output", controllers: "controllers:player:1", power: "settings" })

    Component {
        id: shellComponent
        Shell { version: "test"; focus: true }
    }
    Component {
        id: appComponent
        Rectangle {
            property string appId: "org.example.Racer"
            property int pid: 0
            property int keysSeen: 0
            color: "steelblue"
            Keys.onPressed: event => { ++keysSeen; event.accepted = true }
            Rectangle { anchors { left: parent.left; right: parent.right; bottom: parent.bottom } height: parent.height / 3; color: "darkgreen" }
            Rectangle { x: parent.width * 0.55; y: parent.height * 0.2; width: parent.width * 0.2; height: width; radius: width / 2; color: "gold" }
        }
    }
    SignalSpy { id: launchedSpy; target: Session; signalName: "launchFinished" }
    // Every place the region has on its way in: a poll may miss them all on a busy machine.
    Connections {
        id: slid
        property var places: []
        target: null
        function onXChanged() { places.push((target as Translate).x) }
    }

    TestCase {
        id: tc
        name: "HubFrame"
        when: windowShown

        property Shell shell: null

        function find(name) { return findChild(tc.shell, name) }
        function hub() { return find("systemPanel") }
        function bar() { return find("hubTabBar") }
        function rowFocused(key) { return find("quickMenuItem_" + key)?.focused === true }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            Library.resetMockForTests("")
            Session.mockReset()
            Network.mockReset()
            Audio.mockReset()
            Power.mockReset()
            Input.mockResetDevices()
            NotificationCentre.mockReset()
            Profiles.resetMockForTests("seeded")
            launchedSpy.clear()
            clearToasts()
        }
        function cleanup() {
            Theme.motionFactor = 1.0
            DeviceSettings.reducedMotion = false
            DeviceSettings.language = "en"
            DeviceSettings.theme = "dreamglass"
            DeviceSettings.overscan = 0.05
            Display.setUiScale(0)
            Session.mockDelayPidAnswers(0)
            Power.mockReset()
            Audio.mockReset()
            NotificationCentre.mockReset()
            clearToasts()
        }
        function clearToasts() {
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }

        function start(width, height) {
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(shellComponent, host, { width: width ?? 1920, height: height ?? 1080 })
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            tryVerify(() => find("profileList").activeFocus, 2000, "picker has focus on start")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(Profiles, "activeProfile", "p2")
            tryVerify(() => Library.available && find("homePlay") !== null && find("homePlay").activeFocus, 3000, "Play takes focus after sign-in")
            tryVerify(() => Input.players.length === 1, 2000, "player 1 is seated")
        }
        function play(appId) {
            const n = launchedSpy.count
            Session.launch(appId, "p2")
            tryCompare(launchedSpy, "count", n + 1)
            tryVerify(() => Session.running.some(r => r.appId === appId && r.state === "running"))
            const app = createTemporaryObject(appComponent, host, { appId: appId })
            tc.shell.addApp(app, "p2")
            tryVerify(() => app.activeFocus, 2000, appId + " is in front")
            return app
        }
        function openHub() {
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemActions").activeFocus, 2000, "the Hub opens")
            tryCompare(hub(), "settled", true)
        }
        function setSize(percent, overscan) {
            DeviceSettings.overscan = overscan
            Display.setUiScale(percent)
            tryCompare(Theme, "uiScale", percent / 100)
        }
        function hints() { return find("hintBar").hints.map(h => (h.action ?? h.actions.join("_")) + " " + h.text) }
        function place(item) {
            const at = item.mapToItem(tc.shell, 0, 0)
            return [at.x, at.y, item.width, item.height].map(v => Math.round(v * 100) / 100)
        }

        // ---- the frame -------------------------------------------------------------------------------------------------

        function sizes() {
            const rows = []
            for (const percent of [100, 125, 150, 200]) {
                for (const overscan of [0, 0.05, 0.1])
                    rows.push({ tag: percent + " %, edge " + overscan * 100 + " %", percent: percent, overscan: overscan })
            }
            return rows
        }
        function test_the_frame_is_the_same_on_every_tab_data() { return sizes() }
        function test_the_frame_is_the_same_on_every_tab(data) {
            setSize(data.percent, data.overscan)
            start()
            play("org.example.Racer")
            openHub()
            const u = tc.shell.u, panel = find("guidePanel"), region = find("hubRegion"), name = find("hubPanelTitle")
            const at = place(panel), barAt = place(bar())
            fuzzyCompare(at[0], tc.shell.marginX, 0.1)
            fuzzyCompare(at[1], tc.shell.marginY, 0.1)
            fuzzyCompare(at[2], 760 * u, 0.1)
            fuzzyCompare(at[3], tc.shell.height - 2 * tc.shell.marginY - find("hintBar").height - Theme.spaceM * u, 0.1)
            verify(at[1] + at[3] < find("hintBar").y, "above the hints")
            fuzzyCompare(barAt[0] + barAt[2] / 2, at[0] + at[2] / 2, 1, "the bar is in the middle")
            verify(!bar().overflows, "every tab shows")
            const inFrame = at[3] / u - 226 - 36 >= 320            // room for a name that stays
            for (const key of host.six) {
                HubKeys.openTab(tc, key)
                compare(place(panel), at, key + ": the panel stands still")
                compare(place(bar()), barAt, key + ": and the bar")
                compare(name.visible, inFrame, key + ": the name's place")
                const y = (place(region)[1] - at[1]) / u, height = region.height / u
                fuzzyCompare(y, inFrame ? 226 : 152, 0.1, key)
                fuzzyCompare(y + height, at[3] / u - 36, 0.1, key + ": the region ends at the padding")
                if (key !== "apps") {                          // its list ends over Home where that is fixed
                    const rowsEnd = (place(find("hubRows"))[1] - at[1]) / u + find("hubRows").height / u
                    fuzzyCompare(rowsEnd, at[3] / u - (inFrame ? 36 : 4), 0.1, key + ": with the name in the region its rows go on to 4 above the panel's bottom")
                }
                if (!inFrame)
                    compare(find("hubPanelTitleInRegion").text, bar().labels[bar().currentIndex], key + ": the name is the region's first line")
                compare(find("hubRows").headerItem.height > 0, !inFrame)
            }
            if (data.percent === 100 && data.overscan === 0.05) {
                fuzzyCompare(at[3], 908, 0.1)
                fuzzyCompare(region.height, 646, 0.1)
                compare(barAt[2], 492)
            }
        }

        // The current row lies inside the region, where the view has placed it (before that it is current at a place of its own).
        function rowWhole() {
            const rows = find("hubRows"), row = rows.currentItem
            if (row === null || rows.itemAtIndex(rows.currentIndex) !== row)
                return false
            const y = row.mapToItem(rows, 0, 0).y
            return y >= -0.5 && y + row.height <= rows.height + 0.5
        }

        // The first row stands under the name where the name scrolls, the current row is whole on every tab.
        function test_the_first_row_is_whole_and_shows_the_name_data() { return [{ tag: "150 %, edge 10 %", percent: 150, overscan: 0.1 },
                                                                               { tag: "200 %, edge 5 %", percent: 200, overscan: 0.05 },
                                                                               { tag: "200 %, edge 10 %", percent: 200, overscan: 0.1 }] }
        function test_the_first_row_is_whole_and_shows_the_name(data) {
            setSize(data.percent, data.overscan)
            start()
            play("org.example.Racer")
            openHub()
            tryVerify(() => rowWhole(), 2000, "Resume is whole")
            for (const key of host.six.slice(1)) {
                HubKeys.openTab(tc, key)
                const rows = find("hubRows")
                tryVerify(() => rows.contentY === rows.originY, 2000, key + ": the name is in view")
                tryVerify(() => rowWhole(), 2000, key)
                for (let i = 1; i < rows.count; ++i) {
                    keyClick(Qt.Key_Down)
                    tryVerify(() => rowWhole(), 2000, key + ": " + hub().currentKey)
                }
                verify(rows.contentY <= Math.max(rows.originY, rows.originY + rows.contentHeight - rows.height) + 0.5, key + ": nothing empty under the last row")
            }
        }

        // A row that becomes the current one before the view has laid out the new tab's rows is whole all the same: each row of
        // each tab in the turn of the step itself, so that no layout can come between.
        function test_a_row_chosen_before_the_layout_is_whole_data() { return sizes().filter(s => s.percent >= 150) }
        function test_a_row_chosen_before_the_layout_is_whole(data) {
            setSize(data.percent, data.overscan)
            start()
            play("org.example.Racer")
            openHub()
            for (const tab of host.six.slice(1)) {
                HubKeys.openTab(tc, tab)
                for (const row of hub().itemKeys) {
                    HubKeys.openTab(tc, "apps")
                    while (hub().currentTab !== tab)
                        hub().step(1)
                    hub().tab.list.toRow(row)
                    compare(hub().currentRow, row)
                    tryVerify(() => rowFocused(row) && ringClear(), 1000, row)
                }
            }
        }
        // The same with the keys: Down straight after RB.
        function test_down_straight_after_a_step_shows_the_row_whole_data() { return sizes().filter(s => s.percent >= 150) }
        function test_down_straight_after_a_step_shows_the_row_whole(data) {
            setSize(data.percent, data.overscan)
            start()
            play("org.example.Racer")
            openHub()
            for (let round = 0; round < 6; ++round) {
                for (const key of [Qt.Key_PageDown, Qt.Key_PageUp]) {
                    for (let i = 1; i < host.six.length; ++i) {
                        keyClick(key)
                        for (let n = 0; n <= round % 3; ++n)
                            keyClick(Qt.Key_Down)
                        tryVerify(() => rowFocused(hub().currentKey) && rowWhole(), 1000, hub().currentTab + ": " + hub().currentKey)
                    }
                }
            }
        }

        // The name in the region is whole or not drawn, never beside a cut; on the bar the region shows its top, name and all.
        // A fade ends where the focused row begins, so that the ring is whole.
        function topInRegion(item) { return item.mapToItem(find("hubRegion"), 0, 0).y }
        function ringClear() {
            const row = find("hubRows").currentItem, full = Theme.spaceL * tc.shell.u
            const above = topInRegion(row), below = find("hubRows").height - above - row.height
            if (hub().tab.list.atFoot)                      // Home fixed under the list: it is no row of it, its ring is free
                return place(HubKeys.rowOf(tc, "home"))[1] >= place(find("hubRows"))[1] + find("hubRows").height
            return rowWhole() && Math.abs(find("hubMoreAbove").height - Math.min(full, above)) < 0.5
                && Math.abs(find("hubMoreBelow").height - Math.min(full, below)) < 0.5
        }
        function nameWholeOrGone() {
            const name = find("hubPanelTitleInRegion"), top = topInRegion(name)
            if (!name.visible)
                return name.text === "" || top < -0.5
            return top >= -0.5 && top + name.height <= topInRegion(find("hubRows").currentItem)
        }
        function test_nothing_cuts_the_name_or_the_ring_data() { return sizes().filter(s => s.percent >= 150) }
        function test_nothing_cuts_the_name_or_the_ring(data) {
            setSize(data.percent, data.overscan)
            start()
            notes()
            play("org.example.Racer")
            play("org.example.Puzzle")
            openHub()
            const full = Theme.spaceL * tc.shell.u
            for (const key of host.six) {
                HubKeys.openTab(tc, key)
                const rows = find("hubRows"), name = find("hubPanelTitleInRegion")
                for (let i = 0; i < hub().itemKeys.length; ++i) {
                    tryVerify(() => ringClear() && nameWholeOrGone(), 2000, hub().currentKey)
                    keyClick(Qt.Key_Down)
                }
                for (let i = 0; i < hub().itemKeys.length; ++i)
                    keyClick(Qt.Key_Up)
                verify(bar().activeFocus)
                tryVerify(() => rows.contentY === rows.originY, 2000, key + ": the bar shows the top")
                compare(name.visible, name.text !== "", key + ": with the name")
                fuzzyCompare(find("hubMoreBelow").height, full, 0.1, "no row has the ring: the whole fade")
                keyClick(Qt.Key_Down)
                tryVerify(() => ringClear() && nameWholeOrGone(), 2000, key + ": the first row again")
            }
        }

        // At the largest sizes a row stands high enough that the next one's top shows under it, on every tab.
        function test_the_next_row_shows_at_the_large_sizes_data() { return sizes().filter(s => s.percent === 200) }
        function test_the_next_row_shows_at_the_large_sizes(data) {
            setSize(data.percent, data.overscan)
            start()
            notes()
            play("org.example.Racer")
            play("org.example.Puzzle")
            openHub()
            const u = tc.shell.u
            for (const key of host.six) {
                HubKeys.openTab(tc, key)
                HubKeys.goTo(tc, hub().itemKeys[0])
                const rows = find("hubRows")
                for (let i = 0; i + 1 < rows.count; ++i) {
                    tryVerify(() => ringClear(), 2000, hub().currentKey)
                    const row = rows.currentItem, next = rows.itemAtIndex(i + 1)
                    verify(rows.contentY + rows.height - next.y >= 12 * u - 0.5,
                           hub().currentKey + ": " + (rows.contentY + rows.height - next.y) / u + " of the next row shows")
                    if (row.height + 2 * Theme.spaceL * u > rows.height && i > 0 && rows.contentY < rows.originY + rows.contentHeight - rows.height - 0.5)
                        fuzzyCompare(row.y - rows.contentY, Theme.spaceXs * u, 0.5, hub().currentKey + " stands under the top")
                    keyClick(Qt.Key_Down)
                }
            }
        }

        // A region that gets its room back shows what it had scrolled away (a smaller UI size in Settings, or a pad that goes).
        function test_the_region_scrolls_back_when_it_has_the_room() {
            start()
            openHub()
            HubKeys.goTo(tc, "poweroff")
            const rows = find("hubRows"), reserve = hub().bottomReserve
            hub().bottomReserve = reserve + 500
            tryVerify(() => find("hubMoreAbove").needed, 2000, "scrolled")
            hub().bottomReserve = Qt.binding(() => reserve)
            tryVerify(() => rows.contentY === rows.originY && !find("hubMoreAbove").needed, 2000, "all in view: " + rows.contentY)
        }

        // ---- the keys ----------------------------------------------------------------------------------------------------

        function test_lb_and_rb_step_the_tabs_onto_their_first_row() {
            start()
            play("org.example.Racer")
            openHub()
            compare(bar().keys, host.six)
            compare(hub().currentKey, host.firstKeys.apps)
            for (let i = 1; i < host.six.length; ++i) {
                const sounds = SoundPlayer.navigateCount
                keyClick(Qt.Key_PageDown)
                compare(hub().currentTab, host.six[i])
                compare(bar().currentIndex, i, "the bar follows")
                compare(find("hubPanelTitle").text, host.names[i])
                compare(hub().currentKey, host.firstKeys[host.six[i]], "the focus is on its first row")
                verify(find("hubRows").activeFocus && !bar().activeFocus)
                tryVerify(() => rowFocused(host.firstKeys[host.six[i]]), 2000)
                compare(SoundPlayer.navigateCount, sounds + 1, "one sound a step")
                keyClick(Qt.Key_Down)                    // off the first row: the next tab starts on its own first one
            }
            const sounds = SoundPlayer.navigateCount
            keyClick(Qt.Key_PageDown)
            compare(hub().currentTab, "power", "no wrap at the end")
            compare(hub().currentKey, "switch", "and the row stays")
            compare(SoundPlayer.navigateCount, sounds)
            for (let i = host.six.length - 2; i >= 0; --i) {
                keyClick(Qt.Key_PageUp)
                compare(hub().currentTab, host.six[i])
            }
            keyClick(Qt.Key_PageUp)
            compare(hub().currentTab, "apps", "no wrap at the start")
            compare(hub().currentKey, host.firstKeys.apps)
        }

        function test_up_from_the_first_row_is_the_bar_and_down_or_a_goes_back_data() {
            return host.six.map(k => ({ tag: k }))
        }
        function test_up_from_the_first_row_is_the_bar_and_down_or_a_goes_back(data) {
            start()
            const app = play("org.example.Racer")
            openHub()
            HubKeys.openTab(tc, data.tag)
            const first = host.firstKeys[data.tag]
            for (const back of [Qt.Key_Down, Qt.Key_Return]) {
                keyClick(Qt.Key_Up)
                verify(bar().activeFocus, "Up from the first row")
                compare(hub().currentKey, "")
                keyClick(Qt.Key_Up)
                verify(bar().activeFocus, "Up on the bar does nothing")
                keyClick(back)
                compare(hub().currentKey, first)
                tryVerify(() => rowFocused(first), 2000)
                compare(hub().currentTab, data.tag)
                verify(hub().open && app.keysSeen === 0)
            }
        }

        // Rows that come over the one the list stands on while the bar has the focus: the way down is to the first row.
        function test_from_the_bar_it_is_the_first_row_whatever_came_data() {
            return [{ tag: "nothing ran, Down", behind: false, key: Qt.Key_Down }, { tag: "nothing ran, A", behind: false, key: Qt.Key_Return },
                    { tag: "a game behind Home, Down", behind: true, key: Qt.Key_Down },
                    { tag: "a game behind Home, A", behind: true, key: Qt.Key_Return }]
        }
        function test_from_the_bar_it_is_the_first_row_whatever_came(data) {
            start()
            if (data.behind) {
                play("org.example.Puzzle")
                openHub()
                HubKeys.goTo(tc, "home")
                keyClick(Qt.Key_Return)
                tryVerify(() => !tc.shell.appOpen && !hub().visible, 2000)
            }
            openHub()
            if (data.behind) {
                compare(hub().currentKey, "app:org.example.Puzzle")
                keyClick(Qt.Key_Up)
            }
            verify(bar().activeFocus)
            Session.launch("org.example.Racer", "p2")
            tryVerify(() => hub().itemKeys.includes("app:org.example.Racer"), 2000, "it is starting")
            const app = createTemporaryObject(appComponent, host, { appId: "org.example.Racer" })
            tc.shell.addApp(app, "p2")
            tryVerify(() => tc.shell.quickMenuApp?.appId === "org.example.Racer", 2000, "it is in front")
            verify(bar().activeFocus, "the focus is still on the bar")
            keyClick(data.key)
            const first = data.behind ? "app:org.example.Puzzle" : host.firstKeys.apps      // the order stays while the Hub is open
            compare(hub().currentKey, first)
            verify(hub().open)
            tryVerify(() => rowFocused(first), 2000)
        }

        function test_left_and_right_on_the_bar_change_the_tab_and_stop_at_the_ends() {
            start()
            play("org.example.Racer")
            openHub()
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Left)
            compare(hub().currentTab, "apps", "it stops at the start")
            for (let i = 1; i < host.six.length; ++i) {
                keyClick(Qt.Key_Right)
                compare(hub().currentTab, host.six[i])
                compare(hub().tab.list.itemKeys[0], host.firstKeys[host.six[i]], "the region follows at once")
                verify(bar().activeFocus, "the focus stays on the bar")
            }
            keyClick(Qt.Key_Right)
            compare(hub().currentTab, "power", "and at the end")
            // LB/RB on the bar: the same, the focus stays there.
            keyClick(Qt.Key_PageUp)
            compare(hub().currentTab, "controllers")
            compare(bar().currentKey, "controllers")
            verify(bar().activeFocus)
            keyClick(Qt.Key_PageDown)
            compare(hub().currentTab, "power")
            verify(bar().activeFocus)
            keyClick(Qt.Key_Down)
            compare(hub().currentKey, "settings")
        }

        function test_left_and_right_in_a_row_never_change_the_tab() {
            start()
            play("org.example.Racer")
            openHub()
            for (const tab of host.six) {
                HubKeys.openTab(tc, tab)
                for (let row = 0; row < hub().itemKeys.length; ++row) {
                    for (const key of [Qt.Key_Left, Qt.Key_Right, Qt.Key_Right, Qt.Key_Left])
                        keyClick(key)
                    compare(hub().currentTab, tab, hub().currentKey)
                    verify(find("hubListBox").activeFocus)
                    keyClick(Qt.Key_Down)
                }
            }
        }

        // A on the bar goes to the first row; held on from there it presses nothing (over a game that would be Resume).
        function test_a_held_a_on_the_bar_does_not_press_the_first_row() {
            start()
            play("org.example.Racer")
            openHub()
            tryVerify(() => Session.running[0].frozen === true, 2000)
            const calls = Session.mockCalls()
            keyClick(Qt.Key_Up)
            keySender.hold(host.Window.window, Qt.Key_Return, 5)
            compare(hub().currentKey, host.firstKeys.apps)
            verify(hub().open)
            wait(50)
            compare(Session.mockCalls(), calls, "no Thaw")
        }

        function test_the_empty_tab_leaves_the_focus_on_the_bar() {
            start()
            openHub()
            verify(bar().activeFocus && !hub().tab.hasRows)
            verify(find("hubAppsEmpty").visible)
            compare(hints(), ["back Close", "tabPrev_tabNext Tabs"])
            const selects = SoundPlayer.selectCount, moves = SoundPlayer.navigateCount
            for (const key of [Qt.Key_Down, Qt.Key_Return, Qt.Key_Up, Qt.Key_Left]) {
                keyClick(key)
                verify(bar().activeFocus)
            }
            compare([SoundPlayer.selectCount, SoundPlayer.navigateCount], [selects, moves], "silent")
            keyClick(Qt.Key_PageDown)
            compare(hub().currentKey, "notifications:quiet", "he did not go up to the bar: a step is onto the first row")
            compare(SoundPlayer.navigateCount, moves + 1, "one sound")
            keyClick(Qt.Key_PageUp)
            compare(hub().currentTab, "apps")
            verify(bar().activeFocus, "from a row onto a tab without one: the bar")
            keyClick(Qt.Key_PageDown)
            compare(hub().currentKey, "notifications:quiet", "and on again")
            keyClick(Qt.Key_Up)
            compare(hints(), ["accept Select", "back Close", "tabPrev_tabNext Tabs"])
            for (const key of [Qt.Key_PageUp, Qt.Key_PageDown]) {
                keyClick(key)
                verify(bar().activeFocus, "he went up to the bar: a step stays on it")
            }
            keyClick(Qt.Key_Escape)
            tryCompare(hub(), "visible", false)
            openHub()
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_PageDown)
            compare(hub().currentTab, "performance")
            verify(bar().activeFocus, "so does he who uses it")
        }

        // Its words lie in the region at every size; the glyph goes where they need the room.
        function test_the_empty_tab_fits_data() { return sizes() }
        function test_the_empty_tab_fits(data) {
            DeviceSettings.language = "tr"
            setSize(data.percent, data.overscan)
            start()
            openHub()
            const words = find("hubAppsEmpty"), region = find("hubRegion")
            verify(words.visible)
            const top = words.mapToItem(region, 0, 0).y
            verify(top >= find("hubRows").headerItem.height - 0.5, "under the name: " + top)
            verify(top + words.height <= region.height + 0.5, "inside the region: " + (top + words.height) + " of " + region.height)
            if (data.percent === 100)
                verify(find("hubEmptyIcon").visible)
        }

        // What lies over the Hub has the keys: LB/RB do not turn the tabs under it, B comes back to the row.
        function test_the_tabs_stay_under_an_options_menu() {
            start()
            notes()
            openHub()
            keyClick(Qt.Key_PageDown)
            const row = hub().currentKey
            verify(row.startsWith("notifications:n:"))
            keyClick(Qt.Key_Menu)
            tryVerify(() => find("optionsMenu").shown && !find("systemActions").activeFocus, 2000)
            keyClick(Qt.Key_PageDown)
            keyClick(Qt.Key_PageUp)
            keyClick(Qt.Key_PageUp)
            compare(hub().currentTab, "notifications")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("optionsMenu").shown && rowFocused(row), 2000)
            verify(hub().open)
        }

        // ---- leaving -----------------------------------------------------------------------------------------------------

        function test_back_and_guide_close_the_hub_from_everywhere_with_one_thaw_data() {
            const rows = []
            for (const tab of host.six) {
                rows.push({ tag: tab + ", a row, B", tab: tab, onBar: false, key: Qt.Key_Escape })
                rows.push({ tag: tab + ", the bar, B", tab: tab, onBar: true, key: Qt.Key_Escape })
            }
            rows.push({ tag: "audio, a row, Guide", tab: "audio", onBar: false, key: Qt.Key_HomePage })
            rows.push({ tag: "audio, the bar, Guide", tab: "audio", onBar: true, key: Qt.Key_HomePage })
            return rows
        }
        function test_back_and_guide_close_the_hub_from_everywhere_with_one_thaw(data) {
            start()
            const app = play("org.example.Racer")
            openHub()
            tryVerify(() => Session.running[0].frozen === true, 2000)
            HubKeys.openTab(tc, data.tab)
            if (data.onBar)
                keyClick(Qt.Key_Up)
            compare(bar().activeFocus, data.onBar)
            const before = Session.mockCalls().length
            keyClick(data.key)
            tryVerify(() => app.activeFocus && !hub().visible, 2000, "the game has the focus")
            tryVerify(() => Session.running[0].frozen === false, 2000)
            compare(Session.mockCalls().slice(before), ["thaw " + Session.running[0].instance])
            openHub()
            compare(hub().currentTab, "apps", "every open starts on the first tab")
            compare(hub().currentKey, host.firstKeys.apps)
        }

        function test_a_held_back_closes_it_once() {
            start()
            const app = play("org.example.Racer")
            openHub()
            tryVerify(() => Session.running[0].frozen === true, 2000)
            HubKeys.openTab(tc, "power")
            const before = Session.mockCalls().length
            keySender.hold(host.Window.window, Qt.Key_Escape, 5)
            tryVerify(() => app.activeFocus && !hub().visible, 2000)
            compare(Session.mockCalls().slice(before), ["thaw " + Session.running[0].instance])
        }

        // The panel leaves as the player saw it; the first tab is back once it is out of sight. A Guide on the way out opens on it.
        function test_the_tab_stays_while_the_panel_leaves() {
            start()
            play("org.example.Racer")
            openHub()
            HubKeys.openTab(tc, "audio")
            Theme.motionFactor = 1.0                     // the way out is the subject
            keyClick(Qt.Key_Escape)
            tryVerify(() => hub().opacity < 0.9 && hub().visible)
            compare(hub().currentTab, "audio")
            keyClick(Qt.Key_HomePage)
            compare(hub().currentTab, "apps")
            verify(hub().open && hub().swap === 1)
            verify(rowFocused(host.firstKeys.apps) || hub().currentKey === host.firstKeys.apps)
            tryVerify(() => rowFocused(host.firstKeys.apps), 2000)
            HubKeys.openTab(tc, "audio")
            keyClick(Qt.Key_Escape)
            tryCompare(hub(), "visible", false)
            compare(hub().currentTab, "apps")
        }

        // ---- the change of tab -------------------------------------------------------------------------------------------

        function test_a_tab_slides_in_from_the_side_of_the_step() {
            start()
            openHub()
            Theme.motionFactor = 1.0                     // the slide is the subject
            const region = find("hubRegion"), at = place(find("guidePanel"))
            slid.target = region.transform[0]
            slid.places = []
            keyClick(Qt.Key_PageDown)
            compare(place(find("guidePanel")), at, "the frame stands still")
            tryVerify(() => hub().swap === 1, 2000)     // the exact end: a compare of numbers is satisfied just before it
            verify(slid.places.length > 0 && slid.places.every(x => x >= 0) && Math.max(...slid.places) > 0, "RB: from the right: " + slid.places)
            compare(region.transform[0].x, 0)
            slid.places = []
            keyClick(Qt.Key_PageUp)
            tryVerify(() => hub().swap === 1, 2000)
            verify(slid.places.length > 0 && slid.places.every(x => x <= 0) && Math.min(...slid.places) < 0, "LB: from the left: " + slid.places)
            compare(region.transform[0].x, 0)
            DeviceSettings.reducedMotion = true
            slid.places = []
            keyClick(Qt.Key_PageDown)
            tryVerify(() => hub().swap === 1, 2000)
            verify(slid.places.every(x => x === 0), "reduced motion: a cut: " + slid.places)
        }

        // The window in front turns out to be an app: the Performance tab goes under the player.
        function test_a_tab_that_goes_hands_over_to_the_one_in_its_place_data() {
            return [{ tag: "from a row", onBar: false }, { tag: "from the bar", onBar: true }]
        }
        function test_a_tab_that_goes_hands_over_to_the_one_in_its_place(data) {
            start()
            openHub()
            HubKeys.goTo(tc, "performance:interval")
            if (data.onBar) {
                keyClick(Qt.Key_Up)
                keyClick(Qt.Key_Up)
            }
            Session.launch("org.example.Player", "p2")
            tryVerify(() => Session.running.some(r => r.appId === "org.example.Player"), 2000)
            const app = createTemporaryObject(appComponent, host, { appId: "org.example.Player" })
            tc.shell.addApp(app, "p2")
            tryVerify(() => !bar().keys.includes("performance"), 2000)
            compare(hub().currentTab, "audio")
            compare(bar().currentKey, "audio", "the bar follows")
            compare(find("hubPanelTitle").text, "Audio")
            compare(hub().swap, 1, "no slide")
            if (data.onBar) {
                verify(bar().activeFocus, "the focus stays on the bar")
            } else {
                compare(hub().currentKey, "audio:output")
                tryVerify(() => rowFocused("audio:output"), 2000)
            }
        }

        // Performance goes while a tab after it is on screen: only the place on the bar changes.
        function test_a_tab_that_goes_before_the_current_one_moves_nothing_else() {
            start()
            openHub()
            HubKeys.goTo(tc, "audio:mute")
            const tab = hub().tab
            Session.launch("org.example.Player", "p2")
            tryVerify(() => Session.running.some(r => r.appId === "org.example.Player"), 2000)
            const app = createTemporaryObject(appComponent, host, { appId: "org.example.Player" })
            tc.shell.addApp(app, "p2")
            tryVerify(() => !bar().keys.includes("performance"), 2000)
            verify(hub().tab === tab, "the same tab, not built again")
            compare(hub().currentKey, "audio:mute")
            compare(bar().currentKey, "audio")
        }

        // A game's window that Session1 has not named yet is no reason to take the Performance tab from under the player.
        function test_a_game_that_arrives_under_the_hub_keeps_the_performance_tab() {
            start()
            openHub()
            HubKeys.goTo(tc, "performance:interval")
            const tabs = []
            hub().currentTabChanged.connect(() => tabs.push(hub().currentTab))
            Session.launch("org.example.Racer", "p2")
            tryVerify(() => Session.running.some(r => r.appId === "org.example.Racer"), 2000)
            Session.mockDelayPidAnswers(-1)
            const app = createTemporaryObject(appComponent, host, { appId: "", pid: Session.mockPidOf(Session.running[0].instance) })
            tc.shell.addApp(app, "p2")
            tryVerify(() => hub().hasApp, 2000)
            verify(tc.shell.frontLookupPending && !tc.shell.frontIsGame, "not named yet")
            Session.mockDelayPidAnswers(0)
            tryVerify(() => tc.shell.frontIsGame, 2000, "it is a game")
            compare(tabs, [], "the tab never went")
            compare(hub().currentKey, "performance:interval")
        }

        // The game has left Session1's list and its window still stands: what it was cannot be said, so no tab goes for it.
        function test_a_window_that_outlasts_its_game_takes_no_tab() {
            start()
            Session.launch("org.example.Racer", "p2")
            tryVerify(() => Session.running.length === 1, 2000)
            const instance = Session.running[0].instance
            const app = createTemporaryObject(appComponent, host, { appId: "", pid: Session.mockPidOf(instance) })
            tc.shell.addApp(app, "p2")
            tryCompare(tc.shell, "frontKind", "game", 2000)
            openHub()
            HubKeys.goTo(tc, "performance:interval")
            Session.mockEndFromOutside(instance)
            tryVerify(() => Session.running.length === 0, 2000)
            compare(tc.shell.frontKind, "")
            verify(tc.shell.focusedApp !== null, "the window stands")
            verify(bar().keys.includes("performance"))
            compare(hub().currentKey, "performance:interval")
        }

        // How long the game runs is read while the Hub shows it, never behind a closed one.
        function test_the_apps_tabs_clock_rests_with_the_hub_closed() {
            start()
            play("org.example.Racer")
            openHub()
            verify(find("hubAppsClock").running)
            keyClick(Qt.Key_Escape)
            tryCompare(hub(), "visible", false)
            verify(hub().hasApp && hub().currentTab === "apps", "the tab is there")
            verify(!find("hubAppsClock").running)
        }

        // The game ends with the Hub open and nothing else runs: no row is left, the bar has the focus.
        function test_the_last_row_goes() {
            start()
            const app = play("org.example.Racer")
            openHub()
            Session.mockEndFromOutside(Session.running[0].instance)
            app.destroy()
            tryVerify(() => hub().itemKeys.length === 0, 2000)
            tryVerify(() => bar().activeFocus, 2000)
            verify(find("hubAppsEmpty").visible)
        }

        // ---- the hints ---------------------------------------------------------------------------------------------------

        function test_the_hints_of_each_tab() {
            start()
            play("org.example.Racer")
            openHub()
            const tail = ["back Resume", "tabPrev_tabNext Tabs"]
            const verbs = { apps: ["accept Resume", "options Options", "tabPrev_tabNext Tabs"], notifications: ["accept Toggle", ...tail],
                            performance: ["accept Toggle", ...tail], audio: ["accept Change", ...tail],
                            controllers: tail, power: ["accept Open", ...tail] }
            for (const tab of host.six) {
                HubKeys.openTab(tc, tab)
                compare(hints(), verbs[tab], tab)
                keyClick(Qt.Key_Up)
                compare(hints(), ["accept Select", ...tail], tab + ", the bar")
                keyClick(Qt.Key_Down)
            }
        }

        // At every size and in both languages the hints fit the safe area; the tabs' one is the one that goes.
        function test_the_hints_fit_data() {
            const rows = []
            for (const lang of ["en", "tr"]) {
                for (const size of sizes().filter(s => s.percent >= 150))
                    rows.push(Object.assign({}, size, { tag: lang + ", " + size.tag, lang: lang }))
            }
            return rows
        }
        function test_the_hints_fit(data) {
            DeviceSettings.language = data.lang
            setSize(data.percent, data.overscan)
            start()
            play("org.example.Racer")
            NotificationCentre.mockAppNotify({ appId: "org.example.Game", title: "Match found", body: "", kind: "success",
                                               actions: [{ id: "accept", label: "Join the match that was found" }] })
            tryCompare(NotificationCentre, "count", 1)
            openHub()
            const room = tc.shell.width - 2 * tc.shell.marginX
            for (const tab of host.six) {
                HubKeys.openTab(tc, tab)
                for (let i = 0; i < hub().itemKeys.length; ++i) {
                    const list = hub().hints
                    verify(list.length <= (hub().tab.list.current?.options ? 5 : 4))
                    verify(find("hintBar").implicitWidth <= room + 0.5 || !list.some(h => h.actions?.[0] === "tabPrev"),
                           hub().currentKey + ": " + find("hintBar").implicitWidth + " of " + room)
                    verify(list.some(h => h.action === "back") || hub().currentKey === host.firstKeys.apps, "B stays")
                    keyClick(Qt.Key_Down)
                }
            }
        }

        // ---- the slide out of the power hold --------------------------------------------------------------------------------

        function test_the_whole_panel_steps_aside_for_the_power_hold() {
            start()
            openHub()
            hub().stepsAside = true
            tryVerify(() => place(find("guidePanel"))[0] + find("guidePanel").width <= 0.5, 2000)
        }

        // ---- Screenshots (dev.ps1 shots) ---------------------------------------------------------------------------------

        // `path` without its end; each function below names `shotsDir` itself (dev.ps1 finds them by it).
        function shot(path) {
            wait(500)
            grabImage(tc.shell).save(path + ".png")
        }
        function again(lang, percent, overscan, width, height) {
            if (tc.shell)
                tc.shell.destroy()
            wait(50)
            init()
            Library.resetMockForTests("art:" + artFixtures)
            DeviceSettings.language = lang
            setSize(percent, overscan)
            start(width, height)
        }
        function notes() {
            for (const text of ["One", "Two", "Three"])
                Notifications.show(DeviceSettings.language === "tr" ? "Güncelleme hazır" : "Update ready", "info", "", "", text, { source: "updates" })
            tryVerify(() => NotificationCentre.count === 3)
            clearToasts()
        }

        function test_zz_screenshots_tabs() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const to = shotsDir + "/hub-frame-"
            for (const lang of ["en", "tr"]) {
                for (const size of [[1920, 1080], [1280, 720]]) {
                    const tag = "-" + lang + "-" + size[1]
                    again(lang, 100, 0.05, size[0], size[1])
                    openHub()
                    shot(to + "empty" + tag)
                    keyClick(Qt.Key_Escape)
                    tryVerify(() => find("homePlay").activeFocus, 2000)
                    notes()
                    play("org.example.Racer")
                    play("org.example.Puzzle")
                    play("org.example.Platformer")
                    openHub()
                    for (const tab of host.six) {
                        HubKeys.openTab(tc, tab)
                        shot(to + tab + tag)
                    }
                    keyClick(Qt.Key_Up)
                    shot(to + "bar" + tag)
                    HubKeys.goTo(tc, "home")
                    keyClick(Qt.Key_Return)
                    tryVerify(() => !tc.shell.appOpen && !hub().visible, 2000)
                    openHub()
                    shot(to + "behind-home" + tag)
                }
            }
        }
        function test_zz_screenshots_sizes() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const to = shotsDir + "/hub-frame-"
            for (const lang of ["en", "tr"]) {
                for (const size of [[125, 0.05], [150, 0.05], [200, 0.05], [200, 0.1]]) {
                    const tag = "-" + size[0] + (size[1] === 0.1 ? "-edge-10-" : "-") + lang
                    again(lang, size[0], size[1])
                    openHub()
                    shot(to + "empty" + tag)
                    keyClick(Qt.Key_Escape)
                    tryVerify(() => find("homePlay").activeFocus, 2000)
                    notes()
                    play("org.example.Racer")
                    play("org.example.Puzzle")
                    play("org.example.Platformer")
                    openHub()
                    for (const tab of host.six) {
                        HubKeys.openTab(tc, tab)
                        shot(to + tab + tag)
                    }
                    HubKeys.goTo(tc, "restart")
                    shot(to + "power-scrolled" + tag)
                    HubKeys.goTo(tc, "settings")
                    keyClick(Qt.Key_Up)
                    keyClick(Qt.Key_PageUp)
                    shot(to + "bar" + tag)
                }
            }
        }
        function test_zz_screenshots_edges_and_daylight() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const to = shotsDir + "/hub-frame-"
            for (const edge of [0, 0.1]) {
                for (const percent of [100, 200]) {
                    again("en", percent, edge)
                    play("org.example.Racer")
                    openHub()
                    shot(to + "apps-edge-" + edge * 100 + "-" + percent)
                    HubKeys.openTab(tc, "audio")
                    Audio.setVolume(45)
                    shot(to + "audio-osd-edge-" + edge * 100 + "-" + percent)
                }
            }
            again("en", 100, 0.05)
            DeviceSettings.theme = "daylight"
            tryCompare(Theme, "mix", 1, 5000)
            notes()
            play("org.example.Racer")
            openHub()
            for (const tab of host.six) {
                HubKeys.openTab(tc, tab)
                shot(to + "daylight-" + tab)
            }
            keyClick(Qt.Key_Up)
            shot(to + "daylight-bar")
        }
    }
}
