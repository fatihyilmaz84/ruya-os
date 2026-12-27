import QtQuick
import QtTest
import RuyaShell
import "SettingsNav.js" as SettingsNav

// RUY-2318 (04 §2 "Hint shade"): whatever has the focus is never under the hint shade, at every UI size: what takes the
// focus down to the hint band declares `shadeOnBand` and the shade ends on the band; where pictures run under it, it keeps
// its ramp. One table over every Settings pane and one over every Dialog card (a new pane or card that is not in its
// table fails), and every shell page says which of the two it is. Home's hero with a drive away is in tst_drive_away, the
// ROM Manager's tabs in tst_rommanager_storage, the drive rows' texts in tst_storage.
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
            dismissToasts()
        }

        // EN and TR at 100, 150 and 200 %, each with a screen edge of 0, 5 and 10 %.
        function sizes() {
            const out = []
            for (const lang of ["en", "tr"])
                for (const scale of [100, 150, 200])
                    for (const edge of [0, 0.05, 0.1])
                        out.push({ tag: lang + " " + scale + ", edge " + edge * 100, lang: lang, scale: scale, edge: edge })
            return out
        }
        function size(data) {
            DeviceSettings.language = data.lang
            DeviceSettings.overscan = data.edge
            Display.setUiScale(data.scale === 100 ? 0 : data.scale)
            tryCompare(Theme, "uiScale", data.scale / 100)
        }
        // The shade's ramp: there (pictures run under it) or gone (it ends on the hint band).
        function ramp(there, what) {
            tryVerify(() => Math.abs(find("hintShade").rise - (there ? Theme.shadeRise(tc.shell.u) : 0)) < 0.5, 2000,
                      what + ": the shade's rise is " + find("hintShade").rise)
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

        // The room is the pages' own, down to the hint band: whole categories, and whole rows in view with the focus on the
        // last one, are at least these (the numbers of the branch's base, at a 1920 x 1080 screen).
        function inView(pane) {
            const top = pane.scrollY, bottom = top + pane.viewport.height
            return pane.laidOutRows().filter(r => !pane.isLabel(r) && r.y >= top - 0.5 && r.y + r.height <= bottom + 0.5).length
        }
        function test_settings_keeps_its_room_data() {
            return [{ tag: "150", scale: 150, categories: 4, rows: 3, fewer: { storage: 2, about: 2 } },
                    { tag: "200", scale: 200, categories: 2, rows: 2, fewer: { home: 1, about: 1 } }]
        }
        function test_settings_keeps_its_room(data) {
            size({ lang: "en", scale: data.scale, edge: overscan })
            tc.shell.openPage("settings")
            tryCompare(tc.shell, "currentPage", "settings")
            const page = find("page_settings")
            const list = find("categoryList")
            for (const key of page.categories.map(c => c.key)) {
                SettingsNav.select(tc, key)
                tryVerify(() => Math.floor((list.height + list.spacing) / list.stride) >= data.categories, 2000,
                          key + ": the category list holds " + data.categories + ", it is " + list.height + " high")
                if (!panes[key])
                    continue
                keyClick(Qt.Key_Right)
                tryVerify(() => page.currentPane !== null && page.currentPane.activeFocus, 2000, key + " has the focus")
                const pane = page.currentPane
                for (let i = 0; i < 60; ++i)
                    keyClick(Qt.Key_Down)
                const least = data.fewer[key] ?? data.rows
                tryVerify(() => inView(pane) >= least, 2000, key + ": " + inView(pane) + " rows in view, at least " + least)
                keyClick(Qt.Key_Escape)
                tryVerify(() => list.activeFocus, 2000)
            }
        }

        // ---- where the ramp is ----------------------------------------------------------------------------
        function test_the_ramp_is_there_only_where_pictures_run_under_it() {
            size({ lang: "en", scale: 100, edge: overscan })
            ramp(true, "Home's hero")
            keyClick(Qt.Key_Down)
            tryVerify(() => find("homeColumn").activeFocus)
            ramp(true, "Home's rows")
            find("heroBlock").focusFirst()
            tryVerify(() => find("heroBlock").activeFocus)
            tc.shell.openPage("store")
            tryCompare(tc.shell, "currentPage", "store")
            ramp(true, "the Store")
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("page_store") === null, 3000)
            for (const key of ["settings", "power", "systemInfo", "notifications"]) {
                tc.shell.openPage(key)
                tryCompare(tc.shell, "currentPage", key)
                ramp(false, key)
                find("sectionNav").forceActiveFocus()
                ramp(false, key + ", the focus on the top bar")
                find("page_" + key).forceActiveFocus()
                keyClick(Qt.Key_Escape)
                tryVerify(() => find("page_" + key) === null, 3000)
            }
        }
        function test_the_ramp_comes_back_when_a_card_goes() {
            size({ lang: "en", scale: 100, edge: overscan })
            ramp(true, "Home")
            const card = openUninstall()[0]
            ramp(false, "a card over Home")
            card.destroy()
            tc.shell.forceActiveFocus()
            ramp(true, "Home again")
        }
        // At 200 % with a 10 % edge the hero's buttons reach the ramp: it steps back, and the rows under the hero stay where they are.
        function test_the_shade_steps_back_under_the_hero_and_moves_no_row() {
            size({ lang: "en", scale: 200, edge: 0.1 })
            tryVerify(() => find("heroBlock").activeFocus)
            ramp(false, "Home's hero at 200 %")
            const column = find("homeColumn")
            compare(column.clearBottom, Theme.shadeTop(tc.shell.height, tc.shell.u))
            keyClick(Qt.Key_Down)
            tryVerify(() => column.activeFocus)
            ramp(true, "Home's rows at 200 %")
            compare(column.clearBottom, Theme.shadeTop(tc.shell.height, tc.shell.u))
        }

        // Every page of the shell says whether it has rows that reach the band (`shadeOnBand`) or pictures under the shade.
        readonly property var pictures: ["AppDetailPage", "ButtonTestPage", "InstallPackagePage", "LibraryPage", "MediaPage",
                                         "StorePage"]
        function test_every_page_says_where_the_shade_ends() {
            const files = source("../CMakeLists.txt").match(/qml\/\w+\.qml/g)
            const pages = files.filter(f => /(^|\n)Page[ \t]*\{/.test(source("../" + f)))
            verify(pages.length >= 19, "the scan finds the pages: " + pages)
            compare(pages.filter(f => (source("../" + f).indexOf("shadeOnBand: true") >= 0) === (pictures.indexOf(f.slice(4, -4)) >= 0))
                         .map(f => f.slice(4, -4)), [], "a page with rows declares shadeOnBand, one with pictures is listed here")
        }

        // An action's label is never cut: it takes a second line.
        function test_an_actions_label_is_whole_data() { return sizes() }
        function test_an_actions_label_is_whole(data) {
            size(data)
            tc.shell.openPage("settings", { category: "display" })
            tryCompare(tc.shell, "currentPage", "settings")
            const row = find("rowResetDisplay")
            verify(row)
            const label = findChild(row, "label")
            tryVerify(() => !label.truncated && label.height <= row.height, 2000, "whole: " + label.text + " row " + row.width + "x" + row.height + " label " + label.width + "x" + label.height + " lines " + label.lineCount)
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
                verify(panel.mapToItem(tc.shell, 0, 0).y >= -1, name + ": the card starts on the screen, at " + panel.mapToItem(tc.shell, 0, 0).y
                       + " h " + panel.height + " scale " + card.cardScale + " shift " + card.cardShift)
                if (name === "WhosPlaying")
                    card.shown = false
                else
                    card.destroy()
                tc.shell.forceActiveFocus()
                wait(0)
            }
        }

        // ---- the pictures -------------------------------------------------------------------------------
        function dismissToasts() {
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }
        function shoot(name) {
            dismissToasts()
            wait(700)                                   // the fades and the glide
            grabImage(tc.shell).save(shotsDir + "/41-clear-of-shade-" + name + ".png")
        }
        // The last row of a long pane, a drive's row and a card, EN and TR at 100, 150 and 200 % and at 200 % with a
        // 10 % edge.
        function test_zz_screenshots_clear_of_the_shade() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            Storage.mockPlugStick()
            for (const lang of ["en", "tr"])
                for (const [scale, edge] of [[100, 0.05], [150, 0.05], [200, 0.05], [200, 0.1]]) {
                    size({ lang: lang, scale: scale, edge: edge })
                    const tag = lang + "-" + scale + (edge > 0.05 ? "-edge10" : "")
                    for (const key of ["display", "home", "storage"]) {
                        tc.shell.openPage("settings", { category: key })
                        tryCompare(tc.shell, "currentPage", "settings")
                        const page = find("page_settings")
                        tryVerify(() => find("categoryList").activeFocus)
                        keyClick(Qt.Key_Right)
                        tryVerify(() => page.currentPane.activeFocus)
                        if (key === "storage")
                            shoot("drives-" + tag)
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
