import QtQuick
import QtTest
import RuyaShell
import "Discs.js" as Discs

// Who plays is visible (RUY-629, 04 section 5 "Player chip"): the top bar shows player 1's chip with the name, then
// each other player's chip, over the open Ruya Hub too (RUY-2033). Players are seated through the mock Input service (nothing in the shell
// joins one yet). Signs in as Ada (p2). `shots` saves Home with two players and the Hub with three and
// four, in English and Turkish, at 1080p and 720p.
Item {
    id: host
    width: 1920
    height: 1080

    readonly property string xbox: "usb-045e-0b12-8e01c2d4a9f3"
    readonly property string pro: "bluetooth-057e-2009-b7c0e1f2a3d4"
    readonly property string extra: "usb-1234-5678-000000000001"

    Component {
        id: shellComponent
        Shell { version: "test"; focus: true }
    }

    SignalSpy { id: joinSpy; target: Input; signalName: "joinFinished" }
    SignalSpy { id: leaveSpy; target: Input; signalName: "leaveFinished" }
    SignalSpy { id: guestSpy; target: Profiles; signalName: "guestCreated" }

    TestCase {
        id: tc
        name: "PlayerChips"
        when: windowShown

        property Shell shell: null

        function find(name) { return findChild(tc.shell, name) }
        function u() { return tc.shell.u }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.language = "en"
            Theme.motionFactor = 0.03
            Batteries.mockClear()
            Input.mockFail(false)
            Input.mockFailJoin("")
            Input.mockNameOwned(true)
            Input.mockResetDevices()
            Input.mockAddDevice({ id: host.extra, family: "generic" })
            Profiles.resetMockForTests("seeded")
            joinSpy.clear()
            leaveSpy.clear()
            guestSpy.clear()
        }

        function cleanup() {
            Theme.motionFactor = 1.0
            DeviceSettings.language = "en"
        }

        function openShell(w, h) {
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(shellComponent, host, { width: w ?? 1920, height: h ?? 1080 })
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

        function join(deviceId, profile) {
            const before = joinSpy.count
            Input.joinPlayer(deviceId, profile)
            tryCompare(joinSpy, "count", before + 1)
            compare(joinSpy.signalArguments[before][2], "ok")
        }

        function rename(id, name) {
            Profiles.mockSetName(id, name)
            tryVerify(() => Profiles.profiles.find(p => p.id === id).name === name)
        }

        // A guest of this session: its profile id.
        function newGuest() {
            const before = guestSpy.count
            Profiles.createGuest()
            tryCompare(guestSpy, "count", before + 1)
            compare(guestSpy.signalArguments[before][0], "ok")
            return guestSpy.signalArguments[before][1]
        }

        // Three players with long names and a guest: all four seats.
        function seatFour() {
            rename("p1", "Alexandria Montgomery")
            rename("p3", "Bartholomew Winchester")
            join(host.xbox, "p1")
            join(host.pro, "p3")
            join(host.extra, newGuest())
            tryVerify(() => Input.players.length === 4, 2000, "four players")
        }

        function openHub() {
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemActions").activeFocus, 2000, "the Hub opens")
        }

        // Where the top bar's chip of seat `slot` is, in the cluster.
        function chipX(slot) { return find("playerChip_" + slot).mapToItem(find("statusTray"), 0, 0).x }

        function test_one_player_is_todays_avatar() {
            openShell()
            const chip = find("playerChip_1")
            verify(chip && chip.visible)
            compare(chip.width, 48 * u())
            compare(chip.height, 48 * u())
            verify(!findChild(chip, "playerDot").visible, "no number dot for one player")
            compare(find("playerChip_2"), null)
            compare(find("activeProfileName").text, "Ada")
        }

        // 04 5.19 (RUY-2481): a temporary guest's chip is the grey person, its glyph clear of the number dot, over
        // the Hub too; a profile's chip takes a new picture in place.
        function test_a_guest_chip_is_the_grey_person() {
            openShell()
            join(host.extra, newGuest())
            tryVerify(() => find("playerChip_2") !== null, 2000, "the guest's chip")
            openHub()
            const disc = findChild(find("playerChip_2"), "playerAvatar")
            const glyph = findChild(disc, "personGlyph")
            verify(glyph.visible && !findChild(disc, "personInitial").visible)
            verify(Qt.colorEqual(disc.color, "#5a6478"), disc.color)
            compare(disc.contentShift, 3 * u(), "clear of the dot, half its overhang")
            const own = findChild(find("playerChip_1"), "playerAvatar")
            verify(!own.guest)
            Profiles.mockSetAvatar("p2", "rocket")
            tryVerify(() => String(findChild(own, "personPicture").source).endsWith("/avatars/rocket.png"), 2000)
        }

        function test_two_players_show_two_chips_over_the_hub_too() {
            openShell()
            join(host.xbox, "p1")
            tryVerify(() => find("playerChip_2") !== null, 2000, "the second chip")
            const first = find("playerChip_1"), second = find("playerChip_2")
            compare(findChild(first, "playerDigit").text, "1")
            compare(findChild(second, "playerDigit").text, "2")
            verify(findChild(first, "playerDot").visible && findChild(second, "playerDot").visible)
            // The name sits between them; the next chip is `spaceS` after it.
            const name = find("activeProfileName")
            const nameRight = name.mapToItem(find("statusTray"), name.width, 0).x
            tryVerify(() => Math.abs(chipX(2) - nameRight - Theme.spaceS * u()) < 1.5, 2000,
                      "second chip " + chipX(2) + " after the name's end " + nameRight)
            compare(second.Accessible.name, "Player One, player 2")
            compare(first.Accessible.name, "Ada, player 1")
            openHub()
            tryVerify(() => find("statusTray").z > find("systemPanel").z, 2000, "the tray stands over the Hub")
            verify(first.visible && find("playerChip_2").visible)
        }

        function test_a_player_who_leaves_disappears() {
            openShell()
            join(host.xbox, "p1")
            tryVerify(() => find("playerChip_2") !== null, 2000)
            openHub()
            Input.leavePlayer(2)
            tryCompare(leaveSpy, "count", 1)
            tryVerify(() => find("playerChip_2") === null, 2000, "the top bar's chip is gone")
            verify(!findChild(find("playerChip_1"), "playerDot").visible, "one player again: no dot")
        }

        function test_geometry_chip_dot_and_offset() {
            openShell()
            join(host.xbox, "p1")
            tryVerify(() => find("playerChip_2") !== null, 2000)
            const chip = find("playerChip_2")
            const circle = findChild(chip, "playerAvatar"), dot = findChild(chip, "playerDot")
            compare(circle.width, 48 * u())
            compare(dot.width, 28 * u())
            compare(dot.height, 28 * u())
            compare(dot.x + dot.width, circle.width + 6 * u(), "overhangs by 6 u to the right")
            compare(dot.y + dot.height, circle.height + 6 * u(), "and by 6 u downwards")
        }

        // The battery chips give way before a player chip: each further player takes 64 u from the budget.
        function test_the_budget_counts_each_further_player() {
            openShell(1280, 720)
            Batteries.mockPopulate()
            const glass = find("statusTray")
            tryVerify(() => glass.batteryDevices.length >= 4, 2000)
            const baseWidth = glass.fixedWidth
            const baseChips = glass.chipCount
            join(host.xbox, "p1")
            join(host.pro, "p3")
            tryVerify(() => glass.otherPlayers.length === 2, 2000)
            compare(glass.fixedWidth, baseWidth + 2 * (Theme.statusAvatarSize + Theme.spaceS) * u())
            verify(glass.chipCount <= baseChips, "never more battery chips with more players")
            verify(glass.chipCount < baseChips || glass.moreCompact,
                   "the battery group gave way: " + baseChips + " -> " + glass.chipCount)
            verify(glass.x >= find("sectionNav").x + find("sectionNav").width, "the pill stays clear of the nav")
        }

        function test_the_hub_keeps_its_stops_focus_and_back() {
            openShell()
            openHub()
            const menu = find("systemPanel")
            const keysOne = JSON.stringify(menu.itemKeys)
            const startKey = menu.currentKey
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("systemActions").activeFocus, 2000, "the Hub closes")
            seatFour()
            openHub()
            compare(JSON.stringify(menu.itemKeys), keysOne, "the same stops")
            compare(menu.currentKey, startKey, "the same first focus")
            verify(find("systemActions").activeFocus)
            for (const s of [1, 2, 3, 4])
                verify(!find("playerChip_" + s).activeFocus, "a player's chip never takes focus")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Up)
            compare(menu.currentKey, startKey)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("systemActions").activeFocus, 2000, "Back closes the Hub")
        }

        // RUY-649: a seat held for a removed pad dims the chip, shows the waiting glyph for the number and
        // reads ", held"; the pad back, and it is as before. Over the open Hub, where a pad is lost in a game.
        function test_a_held_seat_is_dimmed_with_a_glyph_and_read_as_held() {
            openShell()
            Input.mockSeatHoldMs(60000)
            join(host.xbox, "p1")
            openHub()
            // The Repeaters rebuild their chips when the seats change: find them afresh each time.
            const bar = () => find("playerChip_2")
            tryVerify(() => bar() !== null, 2000)
            compare(findChild(bar(), "playerAvatar").color.a, 1.0)
            verify(!findChild(bar(), "playerHeldGlyph").visible)
            Input.mockRemoveDevice(host.xbox)
            tryVerify(() => bar() !== null && bar().held, 2000, "the top bar's chip is held")
            const held = findChild(bar(), "playerAvatar")
            compare(held.color.a.toFixed(2), "0.50", "the colour at half strength")
            compare(findChild(held, "personPicture").opacity, 0.5)
            compare(findChild(held, "personInitial").opacity, 1.0, "the letter stays full")
            verify(Qt.colorEqual(findChild(held, "personInitial").color, Theme.text))
            verify(findChild(bar(), "playerHeldGlyph").visible, "the glyph in the dot")
            verify(!findChild(bar(), "playerDigit").visible, "in place of the number")
            compare(bar().Accessible.name, "Player One, player 2, held")
            // Player 1 is not held.
            compare(find("playerChip_1").Accessible.name, "Ada, player 1")
            verify(!find("playerChip_1").held)
            Input.mockAddDevice({ id: host.xbox, family: "xbox" })
            tryVerify(() => bar() !== null && !bar().held, 2000, "the pad is back")
            compare(findChild(bar(), "playerAvatar").color.a, 1.0)
            verify(findChild(bar(), "playerDigit").visible)
            verify(!findChild(bar(), "playerHeldGlyph").visible)
            compare(bar().Accessible.name, "Player One, player 2")
        }

        function test_the_held_name_is_turkish() {
            DeviceSettings.language = "tr"
            openShell()
            Input.mockSeatHoldMs(60000)
            join(host.xbox, "p1")
            tryVerify(() => find("playerChip_2") !== null, 2000)
            Input.mockRemoveDevice(host.xbox)
            tryVerify(() => find("playerChip_2") !== null && find("playerChip_2").held, 2000)
            compare(find("playerChip_2").Accessible.name, "Player One, 2. oyuncu, bekleniyor")
        }

        // Chip 1 stands for seat 1's profile, not for whoever is signed in.
        function test_chip_one_follows_seat_ones_profile() {
            openShell()
            compare(find("playerChip_1").profileId, "p2")
            Input.setRoute("shell", "", "", "", "p1", "")
            tryVerify(() => Input.players.length === 1 && Input.players[0].slot === 1 && Input.players[0].profile === "p1",
                      2000, "p1 sits in seat 1: " + JSON.stringify(Input.players))
            tryCompare(find("playerChip_1"), "profileId", "p1")
            compare(find("playerChip_1").Accessible.name, "Player One, player 1")
            compare(Profiles.activeProfile, "p2", "the signed-in profile is unchanged")
        }

        // Two chips in Daylight, with pictures and with the letter (04 §5.19).
        function daylightChipShots() {
            for (const lang of ["en", "tr"]) {
                for (const size of [[1920, 1080, "1080"], [1280, 720, "720"]]) {
                    init()
                    DeviceSettings.language = lang
                    DeviceSettings.theme = "daylight"
                    tryCompare(Theme, "mix", 1, 3000)
                    Profiles.mockSetAvatar("p2", "rocket")
                    openShell(size[0], size[1])
                    join(host.xbox, "p1")
                    tryVerify(() => find("playerChip_2") !== null, 2000)
                    wait(500)
                    Discs.settle(tc, tc.shell, "players-daylight-home2")
                    grabImage(tc.shell).save(shotsDir + "/players-daylight-" + lang + "-" + size[2] + "-home2.png")
                    Profiles.mockSetAvatar("p1", "fox")
                    openHub()
                    join(host.pro, newGuest())
                    tryVerify(() => find("playerChip_3") !== null, 2000)
                    wait(500)
                    Discs.settle(tc, tc.shell, "players-daylight-hub3")
                    grabImage(tc.shell).save(shotsDir + "/players-daylight-" + lang + "-" + size[2] + "-hub3.png")
                    tc.shell.destroy()
                    wait(50)
                }
            }
            DeviceSettings.theme = "dreamglass"
        }

        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            daylightChipShots()
            for (const lang of ["en", "tr"]) {
                for (const size of [[1920, 1080, "1080"], [1280, 720, "720"]]) {
                    init()
                    DeviceSettings.language = lang
                    openShell(size[0], size[1])
                    join(host.xbox, "p1")
                    tryVerify(() => find("playerChip_2") !== null, 2000)
                    wait(400)
                    const tag = "players-" + lang + "-" + size[2]
                    Discs.settle(tc, tc.shell, tag + "-home2.png")
                    grabImage(tc.shell).save(shotsDir + "/" + tag + "-home2.png")
                    Input.mockSeatHoldMs(60000)
                    Input.mockRemoveDevice(host.xbox)
                    tryVerify(() => find("playerChip_2") !== null && find("playerChip_2").held, 2000)
                    wait(300)
                    Discs.settle(tc, tc.shell, tag + "-held.png")
                    grabImage(tc.shell).save(shotsDir + "/" + tag + "-held.png")
                    Input.mockAddDevice({ id: host.xbox, family: "xbox" })
                    tryVerify(() => !find("playerChip_2").held, 2000)
                    rename("p1", "Alexandria Montgomery")
                    rename("p3", "Bartholomew Winchester")
                    join(host.pro, "p3")
                    tryVerify(() => Input.players.length === 3, 2000)
                    openHub()
                    wait(500)
                    Discs.settle(tc, tc.shell, tag + "-hub3.png")
                    grabImage(tc.shell).save(shotsDir + "/" + tag + "-hub3.png")
                    Input.mockRemoveDevice(host.pro)
                    tryVerify(() => find("playerChip_3") !== null && find("playerChip_3").held, 2000)
                    wait(300)
                    Discs.settle(tc, tc.shell, tag + "-hub3-held.png")
                    grabImage(tc.shell).save(shotsDir + "/" + tag + "-hub3-held.png")
                    Input.mockAddDevice({ id: host.pro, family: "switch" })
                    tryVerify(() => find("playerChip_3") !== null && !find("playerChip_3").held, 2000)
                    join(host.extra, newGuest())
                    tryVerify(() => find("playerChip_4") !== null, 2000)
                    wait(500)
                    Discs.settle(tc, tc.shell, tag + "-hub4.png")
                    grabImage(tc.shell).save(shotsDir + "/" + tag + "-hub4.png")
                    tc.shell.destroy()
                    wait(50)
                }
            }
        }
    }
}
