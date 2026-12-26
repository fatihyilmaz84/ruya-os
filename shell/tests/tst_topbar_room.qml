import QtQuick
import QtTest
import RuyaKit
import RuyaShell

// Room in the top bar (RUY-2177, 04 §5.5): the section nav, the bell and the status tray never overlap, at every UI size,
// overscan and language, with a short and a 32-letter profile name, with no and with five batteries, alone and with four
// players; what gives way does so in 04's order, and every section can be brought whole into view. Signs in as Ada (p2).
Item {
    id: host
    width: 1920
    height: 1080

    readonly property string longName: "Mehmet Ali Yilmaz-Kucukoglu Doga"

    Component {
        id: shellComponent
        Shell { version: "test"; focus: true }
    }

    SignalSpy { id: joinSpy; target: Input; signalName: "joinFinished" }
    SignalSpy { id: guestSpy; target: Profiles; signalName: "guestCreated" }
    SignalSpy { id: renameSpy; target: Profiles; signalName: "renameFinished" }
    TextMetrics {
        id: homeWord
        text: "Ana ekran"
        font.pixelSize: Theme.typeBody
        font.weight: Theme.weightDemiBold
    }

    // A digit's real width in the tray's body text.
    Text {
        id: digits
        visible: false
    }

    TestCase {
        id: tc
        name: "TopBarRoom"
        when: windowShown

        property Shell shell: null
        readonly property SectionNav nav: shell ? find("sectionNav") as SectionNav : null
        readonly property var tray: shell ? find("statusTray") : null

        function find(name) { return findChild(tc.shell, name) }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            // A settings pane squeezed by the UI size cuts its labels and values: no row's width may feed itself.
            failOnWarning(/Binding loop detected for property "labelWanted"/)
            DeviceSettings.language = "en"
            Display.setUiScale(100)
            tryCompare(Theme, "uiScale", 1)
            Theme.motionFactor = 0.03
            Batteries.mockClear()
            Input.mockFail(false)
            Input.mockFailJoin("")
            Input.mockNameOwned(true)
            Input.mockResetDevices()
            Input.mockAddDevice({ id: "usb-1234-5678-000000000001", family: "generic" })
            Profiles.resetMockForTests("seeded")
        }

        function cleanup() {
            Theme.motionFactor = 1.0
            DeviceSettings.language = "en"
            DeviceSettings.overscan = 0.05
            Display.setUiScale(0)
            Batteries.mockReset()
            Input.mockResetDevices()
            Profiles.resetMockForTests("seeded")
        }

        function openShell(width, height) {
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(shellComponent, host, { width: width, height: height })
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            tryVerify(() => find("profileList").activeFocus, 2000, "picker has focus on start")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(Profiles, "activeProfile", "p2")
            tryVerify(() => find("homePlay") !== null && find("homePlay").activeFocus, 2000, "Play takes focus after sign-in")
            tryVerify(() => Input.players.length === 1, 2000, "player 1 is seated by the sign-in")
        }

        function rename(name) {
            const before = renameSpy.count
            Profiles.renameProfile("p1", "1234", "p2", name)
            tryCompare(renameSpy, "count", before + 1)
            tryVerify(() => Profiles.active.name === name)
        }

        function join(deviceId, profile) {
            const before = joinSpy.count
            Input.joinPlayer(deviceId, profile)
            tryCompare(joinSpy, "count", before + 1)
            compare(joinSpy.signalArguments[before][2], "ok")
        }

        function seatFour() {
            join("usb-045e-0b12-8e01c2d4a9f3", "p1")
            join("bluetooth-057e-2009-b7c0e1f2a3d4", "p3")
            const before = guestSpy.count
            Profiles.createGuest()
            tryCompare(guestSpy, "count", before + 1)
            join("usb-1234-5678-000000000001", guestSpy.signalArguments[before][1])
            tryVerify(() => Input.players.length === 4, 2000, "four players")
        }

        function setSize(language, percent, overscan) {
            DeviceSettings.language = language
            DeviceSettings.overscan = overscan
            Display.setUiScale(percent)
            tryCompare(Theme, "uiScale", percent / 100)
        }

        // "" when the nav, the bell and the tray stand apart inside the safe area, else what is wrong.
        function overlap() {
            const gap = Theme.spaceM * tc.shell.u - 0.5
            const navRight = nav.x + nav.width
            const bellLeft = nav.x + nav.bellX
            const bellRight = bellLeft + nav.bellWidth
            const row = find("statusRow")
            const what = " (nav to " + navRight + ", bell " + bellLeft + " to " + bellRight + ", tray " + tray.x + " + " + row.width + ")"
            if (bellLeft - navRight < gap)
                return "the nav reaches the bell" + what
            if (tray.x - bellRight < gap)
                return "the bell reaches the tray" + what
            if (tray.x + row.width > tc.shell.width - tc.shell.marginX + 0.5)
                return "the tray leaves the safe area" + what
            return ""
        }

        // The pill of `key` lies whole inside the nav's glass, clear of its soft edges.
        function whole(key) {
            const pill = findChild(nav, "navPill_" + key)
            const mask = findChild(nav, "navFadeMask") as FadeMask
            const left = pill.mapToItem(nav, 0, 0).x
            return left >= nav.width * mask.before - 0.5 && left + pill.width <= nav.width * (1 - mask.after) + 0.5
        }

        function test_nothing_overlaps_data() {
            const rows = []
            for (const height of [1080, 720]) {
                for (const four of [false, true])
                    rows.push({ tag: height + "p, " + (four ? "four players" : "one player"), height: height, four: four })
            }
            return rows
        }
        function test_nothing_overlaps(data) {
            openShell(data.height * 16 / 9, data.height)
            if (data.four)
                seatFour()
            for (const name of ["Ada", host.longName]) {
                rename(name)
                for (const batteries of [false, true]) {
                    if (batteries)
                        Batteries.mockPopulate()
                    else
                        Batteries.mockClear()
                    tryVerify(() => (tray.batteryDevices.length === 5) === batteries)
                    for (const language of ["en", "tr"]) {
                        for (const overscan of [0, 0.05, 0.1]) {
                            for (const percent of [100, 125, 150, 200]) {
                                setSize(language, percent, overscan)
                                find("statusClock").text = "88:88"
                                const at = [name, batteries ? "five batteries" : "no battery", language, overscan, percent + " %"].join(", ")
                                tryVerify(() => overlap() === "", 1000, at + ": " + overlap())
                                if (batteries)
                                    verify(tray.chipCount > 0 || find("batteryMore").visible, at + ": the devices still have a chip")
                            }
                        }
                    }
                }
            }
        }

        // 04's table: what each size and language shows at 5 % overscan, and that the nav stays as it is when a pad connects,
        // the minute changes or another section opens.
        function test_what_gives_way_data() {
            return [{ tag: "en 100", language: "en", percent: 100, padding: Theme.spaceL, scrolls: false, name: true },
                    { tag: "en 125", language: "en", percent: 125, padding: Theme.spaceM, scrolls: false, name: true },
                    { tag: "en 150", language: "en", percent: 150, padding: Theme.spaceS, scrolls: false, name: false },
                    { tag: "en 200", language: "en", percent: 200, padding: Theme.spaceS, scrolls: true, name: false },
                    { tag: "tr 100", language: "tr", percent: 100, padding: Theme.spaceL, scrolls: false, name: true },
                    { tag: "tr 125", language: "tr", percent: 125, padding: Theme.spaceS, scrolls: false, name: false },
                    { tag: "tr 150", language: "tr", percent: 150, padding: Theme.spaceS, scrolls: true, name: false },
                    { tag: "tr 200", language: "tr", percent: 200, padding: Theme.spaceS, scrolls: true, name: false }]
        }
        function test_what_gives_way(data) {
            openShell(1920, 1080)
            find("statusClock").text = "88:88"
            rename(host.longName)
            setSize(data.language, data.percent, 0.05)
            const words = findChild(nav, "navPills").parent.parent.parent as TabBar
            verify(words)
            const width = nav.width
            Batteries.mockPopulate()
            tryVerify(() => find("batteryMore").visible)
            compare(nav.width, width, "a pad that connects does not move the nav")
            compare(words.pillPadding, data.padding)
            compare(words.overflows, data.scrolls)
            compare(find("activeProfileName").visible, data.name)
            find("statusClock").text = "11:11"
            compare(nav.width, width, "nor does the minute")
            for (const key of nav.wordKeys) {
                tc.shell.openSection(key)
                tryCompare(nav, "section", key)
                compare(words.pillPadding, data.padding, key)
                compare(words.overflows, data.scrolls, key)
                tryVerify(() => whole(key), 2000, key + " on screen is whole")
            }
            // "Home" is to become "Ana ekran" (RUY-1882), a little wider: it has its place too where nothing scrolls.
            if (data.language === "tr" && !data.scrolls) {
                const most = tc.shell.width - 2 * tc.shell.marginX - nav.bellWidth - 2 * Theme.spaceM * tc.shell.u - tray.leastWidth
                const wider = Math.max(0, homeWord.advanceWidth * tc.shell.u - findChild(nav, "navPill_home").widestWord)
                verify(words.widthAt(data.padding) + wider <= most, "\"Ana ekran\" fits")
            }
        }

        // The room kept for a number holds every one it becomes: the clock of any minute (20:08 is wider than 88:88), and
        // a battery's percentage.
        function test_the_reserve_holds_every_number_data() {
            return [{ tag: "100 %", percent: 100 }, { tag: "200 %", percent: 200 }]
        }
        function test_the_reserve_holds_every_number(data) {
            openShell(1920, 1080)
            setSize("en", data.percent, 0.05)
            const clock = find("statusClock")
            const times = Array.from({ length: 10 }, (_, d) => "" + d + d + ":" + d + d).concat(["20:08", "04:40"])
            for (const time of times) {
                clock.text = time
                const kept = tray.trayWidth({ clock: true })
                verify(kept >= clock.implicitWidth, time + ": " + clock.implicitWidth + " in " + kept)
            }
            // A chip of three digits is kept three of the widest: what it grows by from one digit is two of them.
            digits.font.pixelSize = Theme.typeBody * tc.shell.u
            for (let d = 0; d < 10; ++d) {
                digits.text = "" + d + d + d + "%"
                const wide = digits.implicitWidth
                digits.text = "4%"
                verify(tray.chipBudget({ percent: 100 }) - tray.chipBudget({ percent: 4 }) >= wide - digits.implicitWidth - 0.2, "digit " + d)
            }
        }

        // What the tray shows is the same at every minute and on every section, where a short name is at the edge.
        function test_the_tray_holds_still_data() {
            const rows = [{ tag: "en 150, four players, no overscan", language: "en", percent: 150, overscan: 0, four: true }]
            for (const language of ["en", "tr"]) {
                for (const percent of [100, 125, 150, 200]) {
                    for (const four of [false, true])
                        rows.push({ tag: language + " " + percent + (four ? ", four players" : ""), language: language,
                                    percent: percent, overscan: 0.05, four: four })
                }
            }
            return rows
        }
        function test_the_tray_holds_still(data) {
            Batteries.mockReset()
            tryVerify(() => Batteries.devices.length === 1)
            openShell(1920, 1080)
            if (data.four)
                seatFour()
            const clock = find("statusClock")
            for (const name of ["Ada", "Fatih", host.longName]) {
                rename(name)
                setSize(data.language, data.percent, data.overscan)
                clock.text = "88:88"
                const fit = () => JSON.stringify([tray.fit, tray.nameWidth])
                const widest = fit()
                for (const time of ["11:11", "12:34", "20:08"]) {
                    clock.text = time
                    compare(fit(), widest, name + " at " + time)
                }
                for (const key of nav.wordKeys) {
                    tc.shell.openSection(key)
                    tryCompare(nav, "section", key)
                    compare(fit(), widest, name + " on " + key)
                }
                tc.shell.openSection("home")
                tryCompare(nav, "section", "home")
            }
        }

        // The "N more" chip goes while nothing has the focus: it gives nobody the focus, so what takes it next keeps it.
        function test_a_hiding_chip_takes_the_focus_from_nobody() {
            openShell(1920, 1080)
            Batteries.mockPopulate()
            tryVerify(() => find("batteryMore").visible)
            const window = tc.shell.Window.window
            for (let item = window.activeFocusItem; item !== tc.shell; item = window.activeFocusItem)
                item.focus = false
            compare(window.activeFocusItem, tc.shell, "nothing in the shell has the focus")
            Batteries.mockClear()
            tryVerify(() => !find("batteryMore").visible)
            wait(0)
            verify(!nav.activeFocus, "the nav did not take it")
        }

        // Signing in at a large size: the chips settle with the line, and that takes the focus from nobody.
        function test_signing_in_lands_on_play_data() {
            return [{ tag: "125 %", percent: 125 }, { tag: "150 %", percent: 150 }, { tag: "200 %", percent: 200 }]
        }
        function test_signing_in_lands_on_play(data) {
            Batteries.mockReset()
            tryVerify(() => Batteries.devices.length === 1 && Batteries.devices[0].percent === 60)
            setSize("en", data.percent, 0.05)
            openShell(1920, 1080)
            wait(100)
            verify(find("homePlay").activeFocus, "and it stays there")
        }

        // The other players go together, after the name, and come back with the room.
        function test_the_other_players_give_way_together() {
            openShell(1920, 1080)
            seatFour()
            verify(find("playerChip_4") !== null)
            setSize("tr", 125, 0.05)
            tryVerify(() => find("playerChip_2") === null && find("playerChip_4") === null, 2000, "none of them")
            verify(!find("activeProfileName").visible, "the name went before them")
            verify(find("playerChip_1") !== null, "the avatar stays")
            tryVerify(() => whole("home") && whole("settings"), 2000, "every section shows")
            setSize("en", 100, 0.05)
            tryVerify(() => find("playerChip_2") !== null && find("playerChip_4") !== null, 2000, "back again")
            verify(find("activeProfileName").visible)
        }

        // Left and Right through a nav that scrolls: the focused word is always whole.
        function test_the_focused_section_is_whole() {
            openShell(1280, 720)
            Batteries.mockPopulate()
            setSize("tr", 200, 0.1)
            tc.shell.focusNav()
            tryVerify(() => nav.activeFocus)
            for (let i = 0; i < nav.wordKeys.length; ++i) {
                const key = nav.wordKeys[i]
                compare(nav.currentKey, key)
                tryVerify(() => whole(key), 2000, key + " has the focus")
                keyClick(Qt.Key_Right)
            }
            verify(nav.onBell, "then the bell")
            tryVerify(() => whole("home"), 2000, "the section on screen shows again")
            keyClick(Qt.Key_Left)
            tryVerify(() => nav.currentKey === "settings" && whole("settings"), 2000)
        }

        function test_zz_screenshots_data() {
            return [{ tag: "tr-125-720", language: "tr", percent: 125, height: 720 }, { tag: "tr-125-1080", language: "tr", percent: 125, height: 1080 },
                    { tag: "en-125-720", language: "en", percent: 125, height: 720 }, { tag: "tr-100-720", language: "tr", percent: 100, height: 720 },
                    { tag: "en-150-1080", language: "en", percent: 150, height: 1080 }, { tag: "tr-150-720", language: "tr", percent: 150, height: 720 },
                    { tag: "en-200-1080", language: "en", percent: 200, height: 1080 }, { tag: "tr-200-720", language: "tr", percent: 200, height: 720 }]
        }
        function test_zz_screenshots(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            openShell(data.height * 16 / 9, data.height)
            Batteries.mockPopulate()
            if (data.height === 1080)
                seatFour()
            setSize(data.language, data.percent, 0.05)
            tc.shell.openSection("games")
            tryCompare(nav, "section", "games")
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/topbar-room-" + data.tag + ".png")
            tc.shell.focusNav()
            for (let i = 0; i < 4; ++i)
                keyClick(Qt.Key_Right)
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/topbar-room-" + data.tag + "-settings.png")
        }
    }
}
