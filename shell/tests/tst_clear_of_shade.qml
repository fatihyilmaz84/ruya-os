import QtQuick
import QtTest
import RuyaShell
import "SettingsNav.js" as SettingsNav

// RUY-2318 (04 §3 "Hint shade"): whatever has the focus lies wholly above the hint shade, at every UI size. One table
// over every Settings pane and one over every Dialog card; a new pane or card that is not in its table fails.
// Home's hero is in tst_drive_away (it needs a drive that is away), the drive rows' texts in tst_storage.
Item {
    id: host
    width: 1920
    height: 1080

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    Component { id: cInstall; InstallResultDialog {} }
    Component { id: cPower; PowerConfirm {} }
    Component { id: cRemap; RemapCapture {} }
    Component { id: cThermal; ThermalNotice {} }
    Component { id: cTrial; TrialConfirm { namePrefix: "shadeTrial" } }
    Component { id: cUninstall; UninstallConfirm {} }
    Component { id: cDrive; GameDriveCard {} }
    Component { id: cManage; ManageConfirm {} }
    Component { id: cAccess; AccessCard {} }

    TestCase {
        id: tc
        name: "ClearOfShade"
        when: windowShown

        property Shell shell: null
        property real overscan: 0

        function find(name) { return findChild(tc.shell, name) }
        function foot(item) { return item.mapToItem(tc.shell, 0, item.height).y }
        function shadeTop() { return find("hintShade").mapToItem(tc.shell, 0, 0).y }

        function initTestCase() { overscan = DeviceSettings.overscan }
        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.language = "en"
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            Profiles.switchTo("p1", "1234")
            tryCompare(Profiles, "activeProfile", "p1")
            tryVerify(() => find("homePlay").activeFocus, 2000, "Home has the focus")
        }
        function cleanup() {
            DeviceSettings.language = "en"
            DeviceSettings.overscan = overscan
            Display.setUiScale(0)
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }

        // EN and TR at 100, 150 and 200 %, and the largest size once with a 10 % screen edge.
        function sizes() {
            const out = []
            for (const lang of ["en", "tr"])
                for (const scale of [100, 150, 200])
                    out.push({ tag: lang + " " + scale, lang: lang, scale: scale, edge: 0 })
            out.push({ tag: "en 200, 10 % edge", lang: "en", scale: 200, edge: 0.1 })
            return out
        }
        function size(data) {
            DeviceSettings.language = data.lang
            if (data.edge > 0)
                DeviceSettings.overscan = data.edge
            Display.setUiScale(data.scale === 100 ? 0 : data.scale)
            tryCompare(Theme, "uiScale", data.scale / 100)
        }
        // The focused item (a row, not a part of one) ends above the shade.
        function clear(item, what) {
            tryVerify(() => foot(item) <= shadeTop() + 0.5, 2000,
                      what + ": " + item.objectName + " ends at " + Math.round(foot(item)) + ", the shade starts at " + Math.round(shadeTop()))
        }

        // ---- every Settings pane ------------------------------------------------------------------------
        // Category -> has a pane ("Coming soon" has none).
        readonly property var panes: ({
            myprofile: true, profiles: true, network: true, bluetooth: true, controllers: true, display: true, home: true,
            audio: true, notifications: true, privacy: true, storage: true, accessibility: false, power: true, system: true,
            about: true
        })

        function test_settings_panes_data() { return sizes() }
        function test_settings_panes(data) {
            size(data)
            tc.shell.openPage("settings")
            tryCompare(tc.shell, "currentPage", "settings")
            const page = find("page_settings")
            compare(page.categories.map(c => c.key).sort(), Object.keys(panes).sort(), "every category is in this table")
            const list = find("categoryList")
            for (const key of page.categories.map(c => c.key)) {
                SettingsNav.select(tc, key)
                clear(list.currentItem, "the category list")
                if (!panes[key])
                    continue
                keyClick(Qt.Key_Right)
                tryVerify(() => page.currentPane !== null && page.currentPane.activeFocus, 2000, key + " has the focus")
                const pane = page.currentPane
                let last = null
                for (let i = 0; i < 60; ++i) {
                    const row = pane.focusedRow ?? tc.shell.Window.window.activeFocusItem
                    if (row === last)
                        break
                    last = row
                    clear(row, key + " going down")
                    keyClick(Qt.Key_Down)
                }
                for (let i = 0; i < 60; ++i) {
                    keyClick(Qt.Key_Up)
                    const row = pane.focusedRow ?? tc.shell.Window.window.activeFocusItem
                    if (row === last)
                        break
                    last = row
                    clear(row, key + " going up")
                }
                keyClick(Qt.Key_Escape)
                tryVerify(() => list.activeFocus, 2000)
            }
        }

        // ---- every Dialog card --------------------------------------------------------------------------
        function make(component, props) {
            const card = createTemporaryObject(component, tc.shell, Object.assign({ width: tc.shell.width, height: tc.shell.height, u: tc.shell.u }, props ?? {}))
            verify(card)
            return card
        }
        function opened(card) { return [card, card.panel] }
        function openInstallResult() { const c = make(cInstall); c.open("offline", "2 GB"); return opened(c) }
        function openPower() { const c = make(cPower); c.open("poweroff"); return opened(c) }
        // Shown as it stands: opened, it would start to capture from a pad.
        function openRemap() { const c = make(cRemap, { shown: true, padName: "DualSense" }); c.forceActiveFocus(); return opened(c) }
        function openThermal() { const c = make(cThermal); c.open(); return opened(c) }
        function openTrial() { return opened(make(cTrial, { title: "Keep this resolution?", detail: "3840 x 2160", revertText: "Revert", seconds: 15, shown: true })) }
        function openUninstall() { const c = make(cUninstall); c.open("org.example.Chess", "Mock Chess"); return opened(c) }
        function openDrive() { const c = make(cDrive); c.openRemove("loc", "SANDISK", 3); return opened(c) }
        function present(component, request) {
            const c = make(component, { shown: true, request: request, appName: "Retro Station" })
            c.present()
            return opened(c)
        }
        function openManage() { return present(cManage, { request: "r1", op: "delete", ids: ["1", "2"], count: 2 }) }
        function openAccess() { return present(cAccess, { request: "r2", scope: "all" }) }
        function openWhosPlaying() {
            const c = find("whosPlaying")
            c.open("")
            c.chosen = Profiles.profiles[1]
            c.step = "confirm"
            find("whosPlayingJoin").forceActiveFocus()
            return [c, find("whosPlayingConfirmPanel")]
        }
        // By the file that makes the card. Each opens it and returns [the card, its panel].
        function cards() {
            return {
                InstallResultDialog: openInstallResult, PowerConfirm: openPower, RemapCapture: openRemap, ThermalNotice: openThermal,
                TrialConfirm: openTrial, UninstallConfirm: openUninstall, GameDriveCard: openDrive, ManageConfirm: openManage,
                AccessCard: openAccess, WhosPlaying: openWhosPlaying
            }
        }
        // A file that only hands the card's base on: a card made from it is one of those above.
        readonly property var bases: ["RomDoorDialog"]
        // TrialConfirm's two users, one card to this table.
        readonly property var sameAs: ({ ModeConfirm: "TrialConfirm", OutputConfirm: "TrialConfirm" })

        function source(path) {
            const xhr = new XMLHttpRequest()
            xhr.open("GET", Qt.resolvedUrl(path), false)
            xhr.send()
            verify(xhr.responseText !== "", "read " + path)
            return xhr.responseText
        }
        function test_every_card_is_in_the_table() {
            const files = source("../CMakeLists.txt").match(/qml\/\w+\.qml/g)
            const made = files.filter(f => /(^|\n)[ \t]*(DialogCard|RomDoorDialog|TrialConfirm)\s*\{/.test(source("../" + f)))
                              .map(f => f.slice(4, -4))
            verify(made.length >= 10, "the scan finds the cards: " + made)
            const table = cards()
            compare(made.filter(n => !table[sameAs[n] ?? n] && bases.indexOf(n) < 0), [], "a card that is not in the table")
        }

        function test_cards_data() { return sizes() }
        function test_cards(data) {
            size(data)
            const table = cards()
            for (const name of Object.keys(table)) {
                const made = table[name]()
                const card = made[0]
                const panel = made[1]
                const item = tc.shell.Window.window.activeFocusItem
                tryVerify(() => foot(panel) <= shadeTop() + 0.5, 2000,
                          name + ": the card ends at " + Math.round(foot(panel)) + ", the shade starts at " + Math.round(shadeTop()))
                if (item !== card)          // the input capture has no button: the dialog itself holds the focus
                    clear(item, name)
                verify(panel.mapToItem(tc.shell, 0, 0).y >= -0.5, name + ": the card starts on the screen")
                if (name === "WhosPlaying")
                    card.shown = false
                else
                    card.destroy()
                tc.shell.forceActiveFocus()
                wait(0)
            }
        }

        // ---- the pictures -------------------------------------------------------------------------------
        function shoot(name) {
            wait(700)                                   // the fades and the glide
            grabImage(tc.shell).save(shotsDir + "/41-clear-of-shade-" + name + ".png")
        }
        // The last row of a long pane, a drive's row and a card, EN and TR at 150 and 200 %.
        function test_zz_screenshots_clear_of_the_shade() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            Storage.mockPlugStick()
            for (const lang of ["en", "tr"])
                for (const scale of [150, 200]) {
                    size({ lang: lang, scale: scale, edge: 0 })
                    const tag = lang + "-" + scale
                    for (const key of ["display", "home", "storage"]) {
                        tc.shell.openPage("settings", { category: key })
                        tryCompare(tc.shell, "currentPage", "settings")
                        const page = find("page_settings")
                        tryVerify(() => find("categoryList").activeFocus)
                        keyClick(Qt.Key_Right)
                        tryVerify(() => page.currentPane.activeFocus)
                        for (let i = 0; i < (key === "home" ? 1 : 40); ++i)
                            keyClick(Qt.Key_Down)
                        shoot(key + "-" + tag)
                        keyClick(Qt.Key_Escape)
                        keyClick(Qt.Key_Escape)
                        tryVerify(() => find("page_settings") === null, 3000)
                    }
                    const card = openUninstall()[0]
                    shoot("card-" + tag)
                    card.destroy()
                    tc.shell.forceActiveFocus()
                }
            Storage.mockReset()
        }

        // ---- the toasts ---------------------------------------------------------------------------------
        // The first card always shows; one behind it shows only where it ends above the shade.
        function noneInTheShade(layer, list) {
            for (let i = 1; i < list.count; ++i) {
                const card = list.itemAtIndex(i)
                if (card && card.visible && foot(card) > shadeTop() + 0.5)
                    return false
            }
            return layer.visibleCount + layer.waitingCount === 2
        }
        function test_a_toast_waits_rather_than_run_into_the_shade_data() { return sizes() }
        function test_a_toast_waits_rather_than_run_into_the_shade(data) {
            size(data)
            const layer = find("toastLayer")
            const detail = "Stopped. 1,214 games were moved. The rest stayed where they were, and nothing was lost."
            for (const title of ["The move did not finish", "The search did not finish"])
                Notifications.show(title, "warning", "", "warning", detail, { actions: [{ id: "settings:system", label: "Open Settings" }] })
            const list = findChild(layer, "toastList")
            tryVerify(() => list.count === 2 && layer.shownHeight > 0)
            tryVerify(() => noneInTheShade(layer, list), 2000, "no card behind the first runs into the shade")
            if (data.scale === 200)
                compare(layer.waitingCount, 1, "the second waits for its turn")
            if (data.scale === 100)
                compare(layer.visibleCount, 2)
        }
    }
}
