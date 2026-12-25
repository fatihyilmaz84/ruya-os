import QtQuick
import QtTest
import RuyaShell

// The Hub's tab model (RUY-2030, 02 §1.6 "Target"): which tabs there are, their order, stepping and the dots.
Item {
    id: host
    width: 400
    height: 200

    Component { id: tabsComponent; HubTabs {} }
    SignalSpy { id: keysSpy; signalName: "keysChanged" }

    TestCase {
        name: "HubTabs"
        when: windowShown

        readonly property var seven: ["apps", "notifications", "downloads", "performance", "audio", "controllers", "power"]
        readonly property var six: seven.filter(k => k !== "downloads")

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
        }
        function cleanup() {
            DeviceSettings.language = "en"
        }
        function make(props) {
            const tabs = createTemporaryObject(tabsComponent, host, props ?? {})
            verify(tabs)
            return tabs
        }

        function test_the_tabs_there_are_data() {
            return [
                { tag: "a game, downloads built", props: { hasApp: true, frontIsGame: true, downloadsBuilt: true }, keys: seven },
                { tag: "a game", props: { hasApp: true, frontIsGame: true }, keys: six },
                { tag: "nothing in front", props: { hasApp: false, frontIsGame: false }, keys: six },
                { tag: "an app", props: { hasApp: true, frontIsGame: false }, keys: six.filter(k => k !== "performance") },
                { tag: "an app, downloads built", props: { hasApp: true, frontIsGame: false, downloadsBuilt: true },
                  keys: seven.filter(k => k !== "performance") }
            ]
        }
        function test_the_tabs_there_are(data) {
            const tabs = make(data.props)
            compare(tabs.keys, data.keys)
            compare(tabs.current, "apps", "a new model is on the first tab")
        }

        function test_names_and_glyphs() {
            const tabs = make({ downloadsBuilt: true })
            compare(tabs.labels, ["Apps", "Notifications", "Downloads", "Performance", "Audio", "Controllers", "Settings & power"])
            compare(tabs.icons, ["apps", "notifications", "download", "monitoring", "volume_up", "sports_esports", "power_settings_new"])
            tabs.quietMode = true
            compare(tabs.icons[1], "notifications_paused")
            for (const glyph of tabs.icons.concat(["notifications", "home"]))
                verify(createTemporaryQmlObject("import RuyaShell; Icon { name: '" + glyph + "' }", host).known, glyph + " is in the icon table")
            DeviceSettings.language = "tr"
            compare(tabs.labels, ["Uygulamalar", "Bildirimler", "İndirmeler", "Performans", "Ses", "Kontrolcüler", "Ayarlar ve güç"])
            compare(tabs.badgeLabels, ["", "Bildirimler, yeni", "İndirmeler, indiriliyor", "", "", "", ""])
        }

        function test_a_step_stops_at_both_ends() {
            const tabs = make({ downloadsBuilt: true })
            compare(tabs.step(-1), false, "no wrap at the start")
            compare(tabs.current, "apps")
            for (let i = 1; i < seven.length; ++i) {
                compare(tabs.step(1), true)
                compare(tabs.current, seven[i])
                compare(tabs.currentIndex, i)
                compare(tabs.direction, 1)
            }
            compare(tabs.step(1), false, "no wrap at the end")
            compare(tabs.current, "power")
            compare(tabs.step(-1), true)
            compare(tabs.current, "controllers")
            compare(tabs.direction, -1)
        }

        function test_select_and_reset() {
            const tabs = make()
            compare(tabs.select("audio"), true)
            compare(tabs.current, "audio")
            compare(tabs.direction, 1)
            compare(tabs.select("audio"), false, "already there")
            compare(tabs.select("downloads"), false, "a tab that is not there")
            compare(tabs.current, "audio")
            compare(tabs.select("notifications"), true)
            compare(tabs.direction, -1)
            tabs.reset()
            compare(tabs.current, "apps")
            compare(tabs.currentIndex, 0)
            compare(tabs.direction, 0, "an open has no side")
        }

        function test_the_dots() {
            const tabs = make({ downloadsBuilt: true })
            compare(tabs.badgeKeys, [])
            tabs.unread = 3
            compare(tabs.badgeKeys, ["notifications"])
            tabs.downloading = true
            compare(tabs.badgeKeys, ["notifications", "downloads"])
            compare(tabs.badgeLabels[1], "Notifications, new")
            compare(tabs.badgeLabels[2], "Downloads, downloading")
            tabs.select("notifications")
            compare(tabs.badgeKeys, ["downloads"], "none on the current tab")
            tabs.select("downloads")
            compare(tabs.badgeKeys, ["notifications"])
            tabs.unread = 0
            compare(tabs.badgeKeys, [])
            tabs.reset()
            tabs.downloadsBuilt = false
            compare(tabs.badgeKeys, [], "no tab, no dot")
        }

        function test_the_current_tab_goes() {
            const tabs = make({ hasApp: true, frontIsGame: true })
            tabs.select("performance")
            tabs.frontIsGame = false                             // an app that is not a game comes in front
            verify(tabs.keys.indexOf("performance") < 0)
            compare(tabs.current, "audio", "the tab that took its place")
            compare(tabs.currentIndex, tabs.keys.indexOf("audio"))
            compare(tabs.direction, 0)
            tabs.frontIsGame = true
            compare(tabs.current, "audio", "it stays when Performance is back")
            compare(tabs.currentIndex, tabs.keys.indexOf("audio"), "at its new place")
            compare(tabs.step(-1), true)
            compare(tabs.current, "performance")
        }

        // The bar builds its pills from `keys`: a value that changes no tab must not give it a new list.
        function test_the_list_changes_only_with_its_tabs() {
            const tabs = make({ hasApp: true, frontIsGame: true })
            keysSpy.target = tabs
            keysSpy.clear()
            tabs.unread = 1
            tabs.downloading = true
            tabs.quietMode = true
            tabs.hasApp = false
            tabs.select("audio")
            compare(keysSpy.count, 0)
            tabs.downloadsBuilt = true
            compare(keysSpy.count, 1)
        }
    }
}
