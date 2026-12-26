import QtQuick
import QtTest
import RuyaKit
import RuyaShell
import "HubKeys.js" as HubKeys

// What lies beside the open Ruya Hub (RUY-2033, 04 §5.11): the shell's own status tray above the Hub's scrim, at its page place,
// over an app too; a toast under it; and the volume OSD beside the panel where there is room. Signs in as Ada (p2).
Item {
    id: host
    width: 1920
    height: 1080

    readonly property string xbox: "usb-045e-0b12-8e01c2d4a9f3"

    Component {
        id: shellComponent
        Shell { version: "test"; focus: true }
    }
    // A bright "game" that takes every key.
    Component {
        id: appComponent
        Rectangle {
            objectName: "standInApp"
            property string appId: "org.example.Racer"
            color: "white"
            Keys.onPressed: event => event.accepted = true
            Rectangle { width: parent.width; height: parent.height / 2; y: height; color: "gold" }
        }
    }
    Component {
        id: toastsComponent
        ToastLayer { width: 1920; height: 460; u: 1; marginX: 96; marginY: 54 }
    }

    SignalSpy { id: adjustedSpy; target: Audio; signalName: "adjusted" }
    SignalSpy { id: joinSpy; target: Input; signalName: "joinFinished" }

    TestCase {
        id: tc
        name: "HubTray"
        when: windowShown

        property Shell shell: null
        // The tray is as wide as its clock: the minute is set, never the wall clock's.
        readonly property real narrowMinute: Date.UTC(2026, 0, 1, 11, 11)
        readonly property real wideMinute: Date.UTC(2026, 0, 1, 20, 8)

        function find(name) { return findChild(tc.shell, name) }
        function hub() { return find("systemPanel") }
        function tray() { return find("statusTray") }
        function osd() { return find("volumeOsd") }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            TimeZone.mockSetNow(tc.narrowMinute)
            DeviceSettings.language = "en"
            DeviceSettings.theme = "dreamglass"
            DeviceSettings.overscan = 0.05
            Display.setUiScale(100)
            tryCompare(Theme, "uiScale", 1)
            Batteries.mockClear()
            Audio.mockReset()
            Network.mockReset()
            Input.mockResetDevices()
            Profiles.resetMockForTests("seeded")
            joinSpy.clear()
            clearToasts()
        }
        function cleanup() {
            Theme.motionFactor = 1.0
            TimeZone.mockSetNow(-1)
            DeviceSettings.language = "en"
            DeviceSettings.theme = "dreamglass"
            DeviceSettings.overscan = 0.05
            Display.setUiScale(0)
            Batteries.mockReset()
            Audio.mockReset()
            Network.mockReset()
            Input.mockResetDevices()
            Notifications.durationMs = Theme.toastMs
            clearToasts()
        }
        function clearToasts() {
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }

        function openShell(width, height) {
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
            tryVerify(() => find("homePlay") !== null && find("homePlay").activeFocus, 2000, "Play takes focus after sign-in")
            tryVerify(() => Input.players.length === 1, 2000, "player 1 is seated by the sign-in")
        }
        function playApp() {
            const app = createTemporaryObject(appComponent, host)
            tc.shell.addApp(app, "p2")
            tryVerify(() => app.activeFocus, 2000, "the app takes the focus")
            tryVerify(() => !tray().visible, 2000, "no tray over an app")
            return app
        }
        function openHub() {
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemActions").activeFocus, 2000, "the Hub opens")
            tryCompare(hub(), "settled", true)
        }
        function closeHub() {
            keyClick(Qt.Key_HomePage)
            tryVerify(() => !hub().visible, 2000, "the Hub has gone")
        }
        function secondPlayer() {
            Input.joinPlayer(host.xbox, "p1")
            tryCompare(joinSpy, "count", 1)
            tryVerify(() => find("playerChip_2") !== null, 2000, "the second player's chip")
        }
        function setSize(percent, overscan) {
            DeviceSettings.overscan = overscan
            Display.setUiScale(percent)
            tryCompare(Theme, "uiScale", percent / 100)
        }
        function leftOf(item) { return item.mapToItem(tc.shell, 0, 0).x }

        // ---- the tray ------------------------------------------------------------------------------------------------

        function test_over_an_app_the_tray_comes_and_goes_with_the_hub() {
            openShell()
            waitForRendering(tc.shell)
            const place = [tray().x, tray().y, tray().width]
            const app = playApp()
            Theme.motionFactor = 1.0                     // the fade is the subject
            keyClick(Qt.Key_HomePage)
            tryVerify(() => hub().opacity > 0.05 && hub().opacity < 0.95, 2000)
            compare(tray().opacity, hub().opacity, "it fades in with the Hub")
            tryCompare(hub(), "settled", true)
            compare(tray().opacity, 1)
            verify(tray().visible)
            compare([tray().x, tray().y, tray().width], place, "where it is on a page")
            compare(find("statusClock").text, TimeZone.clockText)
            verify(tray().z > hub().z && tray().z < 20.5, "above the Hub")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !hub().open && hub().opacity < 0.95, 2000)
            verify(hub().visible)
            compare(tray().opacity, hub().opacity, "and out with it")
            verify(tray().z > hub().z, "above it to the end")
            tryVerify(() => !hub().visible, 2000)
            verify(!tray().visible, "no tray over the app")
            verify(app.activeFocus)
        }

        function test_the_network_and_the_muted_microphone_lead_it_and_the_bell_stays() {
            openShell()
            waitForRendering(tc.shell)
            const nav = find("sectionNav")
            const bell = nav.bellX, x = tray().x, width = tray().width
            verify(!find("hubTrayGlyphs").visible, "not on a page")
            openHub()
            const glyphs = find("hubTrayGlyphs"), network = find("hubTrayNetwork"), mic = find("hubTrayMicMuted")
            tryVerify(() => glyphs.visible, 2000)
            compare(network.name, "lan", "the mock is on a cable")
            compare(network.Accessible.name, "Wired")
            verify(!mic.visible)
            verify(Math.abs(leftOf(glyphs) + glyphs.width + Theme.spaceL * tc.shell.u - tray().x) < 0.5, "`spaceL` before the tray's first item")
            Audio.toggleInputMute()
            tryVerify(() => mic.visible, 2000, "the muted microphone shows")
            compare(mic.name, "mic_off")
            tryVerify(() => leftOf(mic) > leftOf(network), 2000, "after the network")
            Audio.mockUnplugInput("mic-0")
            tryVerify(() => !mic.visible, 2000, "no microphone, no glyph")
            Network.mockSetCable(false)
            tryCompare(network, "name", "wifi_off")
            compare(network.Accessible.name, "Not connected")
            compare([nav.bellX, tray().x, tray().width], [bell, x, width], "the bell and the tray stand still")
            compare(find("bellBadge").opacity, 0, "the glyphs lie on the bell's place: it has faded")
            compare(nav.bellOpacity, 0)
            closeHub()
            compare(find("bellBadge").opacity, 1, "and is back with the page")
            verify(!glyphs.visible)
        }

        function test_two_players_show_in_it_and_nothing_takes_the_focus() {
            openShell()
            secondPlayer()
            Batteries.mockPopulate()
            playApp()
            openHub()
            verify(find("playerChip_1").visible && find("playerChip_2").visible, "both players")
            for (const gone of ["hubStatus", "hubPlayers", "hubClock", "hubBatteries"])
                compare(find(gone), null, "no " + gone + " in the panel")
            for (const key of [Qt.Key_Up, Qt.Key_Right, Qt.Key_Right, Qt.Key_Down, Qt.Key_Down, Qt.Key_Right, Qt.Key_Right, Qt.Key_Right,
                               Qt.Key_Right, Qt.Key_Right, Qt.Key_Up]) {
                keyClick(key)
                verify(find("systemActions").activeFocus, "the focus stays in the panel")
            }
            verify(!find("batteryMore").enabled)
        }

        function test_it_keeps_clear_of_the_panel_data() {
            const rows = []
            for (const percent of [100, 125, 150, 200]) {
                for (const overscan of [0, 0.05, 0.1])
                    rows.push({ tag: percent + " %, edge " + overscan * 100 + " %", percent: percent, overscan: overscan })
            }
            return rows
        }
        function test_it_keeps_clear_of_the_panel(data) {
            setSize(data.percent, data.overscan)
            openShell()
            secondPlayer()
            Batteries.mockPopulate()
            Audio.toggleInputMute()
            tryVerify(() => Audio.inputMuted && Batteries.chips.length > 0, 2000)
            waitForRendering(tc.shell)
            const nav = find("sectionNav")
            const bell = nav.bellX, right = tray().x + tray().width
            openHub()
            waitForRendering(tc.shell)
            const panel = find("guidePanel")
            const edge = leftOf(panel) + panel.width + Theme.spaceM * tc.shell.u - 0.5
            compare(nav.bellX, bell, "the bell stands still")
            for (const minute of [tc.narrowMinute, tc.wideMinute]) {
                TimeZone.mockSetNow(minute)
                waitForRendering(tc.shell)
                const at = " at " + TimeZone.clockText
                if (!tray().visible) {
                    // The room is for the widest clock, whatever the minute (04 §5.5).
                    verify(tc.shell.width - tc.shell.marginX - edge < tray().trayWidth({ clock: true }) + 1,
                           "only where the clock itself has no room" + at)
                    continue
                }
                verify(Math.abs(tray().x + tray().width - right) < 0.5, "the clock keeps its place" + at)
                verify(tray().x >= edge, "the tray is clear of the panel: " + tray().x + " after " + edge + at)
                const glyphs = find("hubTrayGlyphs")
                verify(!glyphs.visible || leftOf(glyphs) >= edge, "and so are the glyphs that lead it" + at)
            }
        }

        // Room for this minute's clock but not for the widest: no tray, so that none comes or goes with the minute.
        function test_the_widest_clock_decides_not_the_minutes() {
            setSize(200, 0.05)
            openShell()
            openHub()
            const clock = find("statusClock").width, reserved = tray().trayWidth({ clock: true })
            verify(clock < reserved, "a narrow minute")
            // The panel keeps its width: the window's, less the two margins, is what the room grows by.
            tc.shell.width += ((clock + reserved) / 2 - tray().hubRoom) / (1 - 2 * DeviceSettings.overscan)
            tryVerify(() => tray().hubRoom > clock && tray().hubRoom < reserved, 2000, "between the two: " + tray().hubRoom)
            verify(!tray().visible)
        }

        // Two players and a muted microphone: who plays is in the Controllers tab, so the glyph stays longer than their chips.
        function test_the_muted_microphone_outlasts_the_other_players_data() {
            return [{ tag: "150 %", percent: 150, shown: true }, { tag: "200 %", percent: 200, shown: false }]
        }
        function test_the_muted_microphone_outlasts_the_other_players(data) {
            setSize(data.percent, 0.05)
            openShell()
            secondPlayer()
            Audio.toggleInputMute()
            tryVerify(() => Audio.inputMuted, 2000)
            openHub()
            compare(find("hubTrayMicMuted").visible, data.shown)
            const form = tray().fit
            verify(data.shown || (!form.players && !form.network), "without room for it nothing else but the clock and the avatar is there")
        }

        // The room shrinks a step at a time: each item goes only when those before it have gone, and none comes back.
        function test_it_gives_way_in_order() {
            openShell(2560, 1080)                        // a page with room for everything
            secondPlayer()
            Batteries.mockPopulate()
            tryVerify(() => Batteries.chips.length > 0 && tray().fit.name && tray().fit.players && tray().chipCount > 0, 2000)
            const page = tray().fitTray()
            compare(tray().fitOverHub(page, 5000), page, "with room it is the page's")
            const order = ["battery", "name", "players", "network", "mic", "avatar", "clock"]
            const gone = []
            let chips = page.chips
            for (let room = 2000; room >= 0; room -= 2) {
                const form = tray().fitOverHub(page, room)
                verify(!form.clock || tray().trayWidth(form) <= room + 0.5, "it fits in " + room)
                verify(form.chips <= chips, "the chips go one by one")
                chips = form.chips
                for (const item of order) {
                    if (!form[item] && !gone.includes(item))
                        gone.push(item)
                    verify(form[item] === !gone.includes(item), item + " does not come back")
                }
            }
            compare(gone, order)
        }

        // ---- toasts ----------------------------------------------------------------------------------------------------

        function test_a_toast_over_an_app_lies_under_the_tray() {
            openShell()
            playApp()
            Notifications.durationMs = 60000
            const list = find("toastList")
            Notifications.show("One", "warning", "", "", "", { urgency: "critical" })
            tryCompare(list, "count", 1)
            compare(list.y, tc.shell.marginY, "alone over the app: at the safe area")
            openHub()
            compare(list.y, tc.shell.marginY + Theme.spaceXxxl * tc.shell.u, "the one that shows moves to its page place")
            verify(list.y >= tray().y + tray().height, "under the tray")
            Notifications.show("Two", "warning", "", "", "", { urgency: "critical" })
            tryCompare(list, "count", 2)
            tryVerify(() => list.itemAtIndex(1) !== null && list.itemAtIndex(1).y >= 0, 2000)
            verify(list.contentItem.y + list.y >= tray().y + tray().height)
            closeHub()
            compare(list.y, tc.shell.marginY, "and back with the Hub")
        }

        // The cards that fit are counted again when the stack moves down.
        function test_the_toasts_are_fitted_again_under_the_tray() {
            Notifications.durationMs = 60000
            const layer = createTemporaryObject(toastsComponent, host, { underTray: false, height: 1080 })
            for (const text of ["One", "Two", "Three"])
                Notifications.show(text, "info")
            tryVerify(() => layer.visibleCount === 3 && layer.shownHeight > 0, 2000)
            layer.height = 2 * layer.marginY + layer.shownHeight + Theme.spaceXxxl - 1      // room for three, 1 short of the tray's more
            tryCompare(layer, "visibleCount", 3)
            layer.underTray = true
            tryCompare(layer, "visibleCount", 2)
            layer.underTray = false
            tryCompare(layer, "visibleCount", 3)
        }

        // ---- the volume OSD ----------------------------------------------------------------------------------------------

        function showOsd() {
            adjustedSpy.clear()
            Audio.setVolume(Audio.volume === 40 ? 45 : 40)
            tryCompare(adjustedSpy, "count", 1)          // it may show already: the press has arrived
            tryCompare(osd(), "opacity", 1, 2000, "the OSD shows")
        }
        function osdGone() { tryVerify(() => !osd().visible, 5000, "the OSD has gone") }
        function usualX() { return (tc.shell.width - osd().width) / 2 }

        function test_the_osd_stands_beside_the_panel_where_it_fits_data() { return test_it_keeps_clear_of_the_panel_data() }
        function test_the_osd_stands_beside_the_panel_where_it_fits(data) {
            setSize(data.percent, data.overscan)
            openShell()
            showOsd()
            compare(osd().x, usualX(), "without the Hub: the middle")
            const y = osd().y
            osdGone()
            openHub()
            showOsd()
            const panel = find("guidePanel"), gap = Theme.spaceM * tc.shell.u
            const from = leftOf(panel) + panel.width, to = tc.shell.width - tc.shell.marginX
            const fits = to - from >= osd().width + 2 * gap
            if (data.percent === 100)
                verify(fits, "at 100 % it always fits")
            if (data.percent === 200)
                verify(!fits, "at 200 % it never does")
            if (fits) {
                verify(Math.abs((osd().x - from) - (to - osd().x - osd().width)) < 0.5, "in the middle of what is free")
                verify(osd().x - from >= gap - 0.5)
            } else {
                compare(osd().x, usualX(), "no room beside the panel: its usual place")
            }
            compare(osd().y, y, "the same height")
        }

        function test_the_osd_stays_put_while_it_shows() {
            openShell()
            showOsd()
            openHub()
            verify(osd().visible)
            compare(osd().x, usualX(), "the Hub opened under it: it stays")
            showOsd()
            compare(osd().x, usualX(), "a next press too")
            osdGone()
            showOsd()
            const beside = osd().x
            verify(beside > usualX())
            closeHub()
            verify(osd().visible)
            compare(osd().x, beside, "the Hub closed: it stays")
            osdGone()
            showOsd()
            compare(osd().x, usualX())
        }

        // ---- screenshots -------------------------------------------------------------------------------------------------

        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const shot = name => {
                wait(500)
                grabImage(tc.shell).save(shotsDir + "/hub-tray-" + name + ".png")
            }
            Notifications.durationMs = 60000
            for (const lang of ["en", "tr"]) {
                for (const size of [[1920, 1080], [1280, 720]]) {
                    const tag = "-" + lang + "-" + size[1]
                    init()
                    DeviceSettings.language = lang
                    openShell(size[0], size[1])
                    secondPlayer()
                    Batteries.mockSet("pad-a", 62, "discharging", "controller", "Pad A")
                    playApp()
                    Audio.toggleInputMute()
                    openHub()
                    Audio.setVolume(45)
                    Notifications.show(lang === "en" ? "Controller battery low" : "Kontrolcü pili zayıf", "warning", "", "", "", { urgency: "critical" })
                    shot("app-toast-osd" + tag)
                    HubKeys.goTo(tc, "home")
                    keyClick(Qt.Key_Return)
                    tryVerify(() => !tc.shell.appOpen && !hub().visible, 2000, "Home is in front")
                    clearToasts()
                    osdGone()
                    openHub()
                    shot("home" + tag)
                    tc.shell.destroy()
                    wait(50)
                }
                for (const percent of [100, 125, 150, 200]) {
                    init()
                    DeviceSettings.language = lang
                    setSize(percent, 0.05)
                    openShell()
                    secondPlayer()
                    playApp()
                    openHub()
                    Audio.setVolume(45)
                    shot("app-" + percent + "-" + lang)
                    osdGone()
                    Audio.toggleInputMute()
                    tryCompare(Audio, "inputMuted", true)       // (at 200 % its glyph has given way)
                    shot("app-muted-" + percent + "-" + lang)
                    Notifications.show(lang === "en" ? "Controller battery low" : "Kontrolcü pili zayıf", "warning", "", "", "", { urgency: "critical" })
                    shot("app-toast-" + percent + "-" + lang)
                    tc.shell.destroy()
                    wait(50)
                }
            }
            for (const edge of [0, 0.1]) {
                for (const percent of [100, 200]) {
                    init()
                    setSize(percent, edge)
                    openShell()
                    playApp()
                    openHub()
                    Audio.setVolume(45)
                    shot("edge-" + edge * 100 + "-" + percent)
                    tc.shell.destroy()
                    wait(50)
                }
            }
            init()
            DeviceSettings.theme = "daylight"
            tryCompare(Theme, "lightness", 1, 3000)
            openShell()
            Batteries.mockSet("pad-a", 8, "discharging", "controller", "Pad A")
            playApp()
            openHub()
            shot("daylight")
        }
    }
}
