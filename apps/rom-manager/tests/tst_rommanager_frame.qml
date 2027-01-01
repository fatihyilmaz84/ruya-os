import QtQuick
import QtTest
import RuyaKit
import RuyaPlatform
import RomManager

// The ROM Manager's frame (RUY-1569, RM-0b): the tab shell, the page title, the library size, the hint bar, the
// page stack and its focus rules, and the one state panel (first run, failed, not allowed), on the mock backends.
// The screenshots of the three states (EN and TR, 720p and 1080p) are `dev.ps1 shots`' (rommanager-<state>-*.png).
Item {
    id: host
    width: 1920
    height: 1080

    Component {
        id: appComponent
        RomManagerApp {
            focus: true
        }
    }

    // A page with two focus stops: the frame has to remember which one the focus left (the real pages of the app have
    // one item that takes the focus, a grid with its cursor, so only a page like this tells the item from the first stop).
    Component {
        id: twoStopsComponent
        RomPage {
            property alias first: firstItem
            property alias second: secondItem
            firstStop: firstItem
            Item { id: firstItem }
            Item { id: secondItem }
        }
    }

    SignalSpy {
        id: registerSpy
        target: Lifecycle
        signalName: "registerInstanceFinished"
    }
    SignalSpy {
        id: listSpy
        target: RomsManage
        signalName: "listSystemsFinished"
    }

    TestCase {
        id: testCase
        name: "RomManagerFrame"
        when: windowShown

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            hooks.setLanguage("en")
            hooks.setUiScale(1)
            Lifecycle.mockReset()
            RomsManage.mockReset()
            registerSpy.clear()
            listSpy.clear()
        }

        // The app at a size, with its first page up: the library answered, the page made, the focus placed.
        function makeApp(w, h) {
            const app = createTemporaryObject(appComponent, host, { width: w ?? 1920, height: h ?? 1080 })
            verify(app, "the app was created")
            tryVerify(() => app.page !== null, 2000, "the first page is made")
            tryCompare(registerSpy, "count", 1)   // the mock sends its signals to a registered app only
            return app
        }

        function child(app, name) {
            const item = findChild(app, name)
            verify(item, name + " exists")
            return item
        }

        // The words of a hint list, in order.
        function hintTexts(app) {
            return app.hints.map(h => h.text)
        }

        function press(key) {
            keyClick(key)
        }

        // ---- the sheets and the hint bar (RUY-2343) ------------------------------------------------

        readonly property string alpha: "a1000000000000000000000000000001"

        // A running job of this profile: what Cancel import and Stop ask about.
        function runningJob(kind) {
            verify(RomsManage.mockFire("job-changed", { id: "j1", kind: kind, title: "SANDISK", location: "a".repeat(32), state: "running",
                status: "", reason: "", phase: "copy", percent: 38, bytes_done: 1, bytes_total: 2, rate_bps: 0, eta_s: 300,
                started: 1000, finished: 0, mine: true }))
        }

        function pushGame(app) {
            app.page.pushRequested("game", { entryId: alpha, title: "Alpha Quest" })
            tryVerify(() => app.stack.length === 2 && app.page.ready)
            tryCompare(app.page.settings, "locationsLoaded", true)
            return app.page
        }

        function pressOn(app, name) {
            tryVerify(() => findChild(app, name) !== null && findChild(app, name).visible, 2000, name)
            child(app, name).forceActiveFocus()
            press(Qt.Key_Return)
        }

        function jobDialog(app, tab, kind, name) {
            child(app, "tabBar").currentIndex = tab
            runningJob(kind)
            tryVerify(() => findChild(app.page, "jobRow") !== null && findChild(app.page, "jobRow").visible, 2000, "the job has its row")
            findChild(app.page, "jobRow").forceActiveFocus()
            press(Qt.Key_Return)
            return child(app, name)
        }

        // The first file chosen, then the picker of its system.
        function openNeedsPicker(app) {
            pressOn(app, "needsRow")
            tryVerify(() => app.pushed && app.page.rows !== undefined && app.page.rows.length > 0, 5000, "the files are read")
            tryVerify(() => String(app.Window.activeFocusItem?.objectName).startsWith("needsRow_"))
            press(Qt.Key_Return)
            press(Qt.Key_Right)
            press(Qt.Key_Return)
            return child(app, "needsSheet")
        }
        function openNeedsQuestion(app) {
            openNeedsPicker(app)
            const question = child(app, "needsQuestion")
            app.page.target = { id: "nes", name: "Nintendo Entertainment System" }     // asked for one file, so the card has its words
            question.open(null)
            return question
        }

        function openFiles(app) {
            pushGame(app).openFiles()
            return child(app, "gameFilesSheet")
        }
        function openFix(app) {
            pushGame(app).openFix()
            return child(app, "gameFixSheet")
        }
        function openKeyboard(app) {
            const sheet = openFix(app)
            sheet.openEntry("search")
            return sheet
        }
        function openMoveOne(app) {
            const page = pushGame(app)
            page.openMove(child(app, "gameFact_stored"))
            return child(app, "moveSheet")
        }
        // A place's "Move games…".
        function openMovePage(app) {
            child(app, "tabBar").currentIndex = 1
            tryCompare(app.page.settings, "locationsLoaded", true)
            pressOn(app, "place_internal")
            tryVerify(() => app.stack.length === 2 && app.page.games !== undefined && app.page.games.loaded)
            pressOn(app, "moveGames")
            tryVerify(() => app.stack.length === 3 && app.page.choice !== undefined && app.page.games.loaded)
            tryVerify(() => app.page.choice.list.activeFocus)
            return app.page
        }
        // "Choose where" with five games chosen by hand.
        function openMoveMany(app) {
            const page = openMovePage(app)
            for (let i = 1; i <= 5; ++i) {
                page.choice.focusRow(i)
                press(Qt.Key_Return)
            }
            compare(page.choice.chosenCount, 5)
            press(Qt.Key_Right)
            press(Qt.Key_Return)
            return page.target
        }
        // Back with a game chosen by hand.
        function openLeave(app) {
            const page = openMovePage(app)
            page.choice.focusRow(1)
            press(Qt.Key_Return)
            press(Qt.Key_Escape)
            return child(app, "moveLeave")
        }
        function openCancelImport(app) {
            return jobDialog(app, 2, "rom-import", "cancelDialog")
        }
        function openStopMove(app) {
            return jobDialog(app, 1, "rom-move", "stopDialog")
        }
        function openArtworkCard(app) {
            child(app, "tabBar").currentIndex = 3
            pressOn(app, "deleteArtworkRow")
            return child(app, "artworkDialog")
        }

        // Every sheet of the app: how it is opened, giving the item that says `modalHints`, and the glass it draws (none
        // named: the card's own `panel`).
        readonly property var sheets: [
            { name: "files", panel: "textSheetPanel", open: openFiles },
            { name: "fix", panel: "fixSheetPanel", open: openFix },
            { name: "fix-keyboard", panel: "entryKeys", open: openKeyboard },
            { name: "move-one", panel: "moveSheetPanel", open: openMoveOne },
            { name: "move-many", panel: "moveSheetPanel", open: openMoveMany },
            { name: "leave-list", panel: "", open: openLeave },
            { name: "needs-picker", panel: "needsSheetPanel", open: openNeedsPicker, says: ["Select", "Jump", "Close"] },   // the page says them
            { name: "needs-question", panel: "", open: openNeedsQuestion },
            { name: "cancel-import", panel: "", open: openCancelImport },
            { name: "stop-move", panel: "", open: openStopMove },
            { name: "delete-artwork", panel: "", open: openArtworkCard }
        ]

        function test_every_sheet_is_under_the_hint_bar_data() {
            const out = []
            for (const sheet of sheets) {
                out.push({ tag: sheet.name + "-1080", sheet: sheet, w: 1920, h: 1080, scale: 1 })
                out.push({ tag: sheet.name + "-200", sheet: sheet, w: 1280, h: 720, scale: 2 })
            }
            return out
        }

        function test_every_sheet_is_under_the_hint_bar(data) {
            hooks.setUiScale(data.scale)
            const app = makeApp(data.w, data.h)
            const sheet = data.sheet.open(app)
            const said = () => data.sheet.says ?? (sheet.entryHints ?? sheet.modalHints).map(h => h.text)
            // From the first moment, before it has faded in: the hints are the sheet's, none of the page's.
            tryVerify(() => app.page.modal)
            compare(hintTexts(app), said())
            verify(hintTexts(app).indexOf("Tabs") < 0, "no hint of the frame")
            const layer = child(app, "dialogLayer"), shade = child(app, "hintShade"), bar = child(app, "hintBar")
            let top = sheet
            while (top.parent && top.parent !== app)
                top = top.parent
            compare(top, layer, "the sheet is in the dialog layer")
            verify(layer.z > child(app, "tabBar").z, "its scrim covers the tabs")
            verify(layer.z < shade.z && shade.z < bar.z, "and not the hint bar")
            tryCompare(sheet, "opacity", 1)
            tryCompare(shade, "opacity", 1)
            tryCompare(shade, "rise", (Theme.spaceXs - Theme.spaceM) * app.u)
            compare(hintTexts(app), said())
            const panel = data.sheet.panel === "" ? sheet.panel : child(sheet, data.sheet.panel)
            const left = panel.mapToItem(app, 0, 0).x, right = panel.mapToItem(app, panel.width, 0).x
            verify(left >= 0 && right <= app.width, "the sheet is on the screen: " + left + " to " + right)
            tryVerify(() => panel.mapToItem(app, 0, panel.height).y <= shade.y + 0.5, 2000,
                      "the sheet ends above the hint band: " + panel.mapToItem(app, 0, panel.height).y + " over " + shade.y)
        }

        // A card too tall for the band over the hint bar is scaled into it, its buttons clear of the hints.
        function test_a_tall_card_keeps_above_the_bar() {
            hooks.setUiScale(2)
            const app = makeApp(1280, 720)
            const card = openArtworkCard(app)
            card.detail = "A long question. ".repeat(30)
            const bar = child(app, "hintBar")
            tryCompare(card, "opacity", 1)
            tryVerify(() => card.confirmButton.mapToItem(app, 0, card.confirmButton.height).y < bar.y, 2000, "the buttons are over the bar")
            tryVerify(() => card.panel.mapToItem(app, 0, card.panel.height).y <= bar.y, 2000, "and the card")
        }

        // RUY-2534: every question of the app, with its own words, at 720p, 200 %: no button is cut, side by side in one
        // line each or under each other at the card's full width, and the arrows follow.
        function test_the_confirm_cards_buttons_read_whole_data() {
            const cards = [{ tag: "cancel import", context: "RomCancelDialog", safe: "Keep importing", confirm: "Cancel import" },
                           { tag: "stop moving", context: "RomCancelDialog", safe: "Keep moving", confirm: "Stop moving" },
                           { tag: "stop looking", context: "RomCancelDialog", safe: "Keep looking", confirm: "Stop looking" },
                           { tag: "leave", context: "RomLeaveCard", safe: "Keep choosing", confirm: "Leave",
                             comment: "Leaves the list; what was chosen there is let go" },
                           { tag: "delete artwork", context: "RomSettingsPage", safe: "Cancel", confirm: "Delete" },
                           { tag: "add", context: "RomNeedsPage", safe: "Cancel", confirm: "Add", primary: true }]
            const out = []
            for (const card of cards) {
                for (const lang of ["en", "tr"])
                    out.push({ tag: card.tag + " " + lang, card: card, lang: lang })
            }
            return out
        }
        function test_the_confirm_cards_buttons_read_whole(data) {
            hooks.setLanguage(data.lang)
            hooks.setUiScale(2)
            const app = makeApp(1280, 720)
            const card = openArtworkCard(app)
            card.safeText = qsTranslate(data.card.context, data.card.safe)
            card.primary = data.card.primary === true
            card.confirmText = qsTranslate(data.card.context, data.card.confirm, data.card.comment ?? "")
            if (data.lang === "tr")
                verify(card.safeText !== data.card.safe && card.confirmText !== data.card.confirm, "translated")
            const row = card.safeButton.parent
            row.forceLayout()
            compare(row.shown.length, 2)
            for (const pill of row.shown) {
                const label = findChild(pill, pill.objectName + "Label") ?? findChild(pill, "buttonLabel")
                verify(!label.truncated && label.width <= pill.width && label.contentWidth <= label.width + 0.5
                       && label.height <= pill.height, "whole: " + label.text)
            }
            const safe = card.safeButton, confirm = card.confirmButton
            if (row.stacked) {
                verify(confirm.y >= safe.y + safe.height, "under the safe one")
                fuzzyCompare(safe.width, row.fullWidth, 0.5)
                fuzzyCompare(confirm.width, row.fullWidth, 0.5)
            } else {
                verify(confirm.x >= safe.x + safe.width && confirm.y === safe.y, "beside the safe one")
                verify(row.width <= row.fullWidth + 0.5)
            }
            verify(safe.activeFocus)
            keyClick(row.stacked ? Qt.Key_Down : Qt.Key_Right)
            verify(confirm.activeFocus)
            keyClick(row.stacked ? Qt.Key_Up : Qt.Key_Left)
            verify(safe.activeFocus)
        }

        // A page that changes its state under an open dialog keeps the dialog's hints.
        function test_a_dialog_keeps_its_hints_over_a_failed_page() {
            const app = makeApp()
            child(app, "tabBar").currentIndex = 3
            pressOn(app, "deleteArtworkRow")
            const said = hintTexts(app)
            app.page.condition = "failed"
            compare(hintTexts(app), said)
        }

        // A held Back pops one page (the repeats of the press do nothing).
        function test_a_held_back_pops_one_page() {
            const app = makeApp()
            app.push("system", { systemId: "nes", title: "NES" })
            app.push("game", { entryId: alpha, title: "Alpha Quest" })
            tryVerify(() => app.stack.length === 3 && app.page.ready)
            keySender.hold(host.Window.window, Qt.Key_Escape, 6)
            compare(app.stack.length, 2, "one level for one press")
            tryVerify(() => app.page.activeFocus, 2000, "the focus is on the page below")
        }

        // ---- the first run ------------------------------------------------------------------------

        // An empty library: the first-run panel, the primary button focused, dimmed while no drive is plugged in
        // (the line says why) and live again with one; the focus stays on the button throughout.
        function test_first_run_shows_the_empty_state_with_the_import_button_focused() {
            RomsManage.mockClear()
            const app = makeApp()
            const button = child(app, "stateButton")
            tryVerify(() => app.page.condition === "empty")
            tryVerify(() => button.activeFocus, 2000, "the import button has the focus")
            compare(button.text, "Import from USB")
            compare(child(app, "stateSentence").text, "No games yet. Plug in a USB drive with your game files to add them.")
            compare(child(app, "stateIcon").name, "usb")
            verify(child(app, "stateNote").visible, "the artwork notice stands under the button")
            compare(app.page.title, "Systems")
            verify(!child(app, "librarySize").visible, "the library size is hidden while there is no game")

            // No drive by default: dimmed, the reason above the button.
            verify(button.dimmed)
            verify(child(app, "stateReason").visible)
            compare(child(app, "stateReason").text, "Plug in a USB drive first.")

            verify(RomsManage.mockFire("import-available", true))
            tryVerify(() => !button.dimmed)
            verify(!child(app, "stateReason").visible)
            verify(button.activeFocus, "the focus stays on the button")

            verify(RomsManage.mockFire("import-available", false))
            tryVerify(() => button.dimmed)
            verify(child(app, "stateReason").visible, "the line is back")
            verify(button.activeFocus, "the focus stays on the dimmed button")
            compare(button.Accessible.name, "Import from USB, unavailable")
        }

        // Accept on the dimmed button asks nothing of the door; with a drive it opens the request (the shell's
        // sheet, over the app); a refusal is a caption under the button, never a toast.
        function test_import_button_asks_the_door_only_with_a_drive() {
            RomsManage.mockClear()
            const app = makeApp()
            const button = child(app, "stateButton")
            tryVerify(() => button.activeFocus)
            press(Qt.Key_Return)
            compare(RomsManage.mockOpenRequest(), "", "dimmed: nothing was asked")
            verify(!child(app, "stateCaption").visible)

            verify(RomsManage.mockFire("import-available", true))
            tryVerify(() => !button.dimmed)
            press(Qt.Key_Return)
            tryVerify(() => RomsManage.mockOpenRequest() !== "", 2000, "StartImport opened its request")
            verify(!child(app, "stateCaption").visible)

            // A second ask while the request is open: the door says busy.
            press(Qt.Key_Return)
            tryVerify(() => child(app, "stateCaption").visible)
            compare(child(app, "stateCaption").text, "The game library is busy. Try again in a moment.")

            // Any other refusal reads as one sentence, and a new ask clears the caption first.
            verify(RomsManage.mockAnswer("cancelled"))
            RomsManage.mockFail("StartImport", "failed")
            press(Qt.Key_Return)
            tryCompare(child(app, "stateCaption"), "text", "Something went wrong. Try again.")
        }

        // ---- the keys -----------------------------------------------------------------------------

        // Up from the page's only row goes to the tab pill, Down returns to the item it left.
        function test_up_goes_to_the_tab_pill_and_down_returns() {
            RomsManage.mockClear()
            const app = makeApp()
            const button = child(app, "stateButton")
            const tabs = child(app, "tabBar")
            tryVerify(() => button.activeFocus)
            press(Qt.Key_Up)
            verify(tabs.activeFocus, "the tab pill has the focus")
            verify(!button.activeFocus)
            press(Qt.Key_Up)
            verify(tabs.activeFocus, "Up on the pill stays on it")
            press(Qt.Key_Down)
            verify(button.activeFocus, "Down returns to the item the focus left")
            compare(tabs.currentIndex, 0)
        }

        // Down from the pill returns to the item the focus left, not to the page's first stop (RUY-1587 item 2: the stubs had
        // one stop at most, so reverting `returnToPage` left every test green).
        function test_down_returns_to_the_item_the_focus_left_and_not_to_the_first_stop() {
            const app = makeApp()
            const tabs = child(app, "tabBar")
            const page = app.createPage(twoStopsComponent, { library: app.page.library })
            verify(page, "the page was made")
            app.setStack(app.stack.concat([page]))
            app.focusPage()
            verify(page.first.activeFocus, "the page takes the focus on its first stop")
            page.second.forceActiveFocus()
            press(Qt.Key_Up)                             // the second stop takes no Up: the frame goes to the pill
            verify(tabs.activeFocus)
            press(Qt.Key_Down)
            verify(page.second.activeFocus, "Down returns to the item the focus left")
            verify(!page.first.activeFocus)
        }

        // A page with no focus stop rests the focus on the current tab pill, and Down finds nothing to go to: the Import
        // tab with no drive and no job.
        function test_a_page_with_no_stop_rests_on_the_tab_pill() {
            const app = makeApp()                       // the mock's five games: the Systems tab has its tiles
            const tabs = child(app, "tabBar")
            tryVerify(() => child(app, "systemsGrid").activeFocus, 2000, "the tiles have the focus")
            press(Qt.Key_PageDown)
            press(Qt.Key_PageDown)
            compare(app.page.title, "Import")
            tryCompare(app.page, "condition", "empty")
            verify(tabs.activeFocus, "no focus stop: the pill has the focus")
            press(Qt.Key_Down)
            verify(tabs.activeFocus, "Down finds no item")
            press(Qt.Key_Right)
            compare(tabs.currentIndex, 3)
            compare(app.page.title, "Settings")
        }

        // LB/RB switch the tab, from the pill and from a page, and stop at both ends.
        function test_lb_rb_switch_tabs_and_stop_at_the_ends() {
            RomsManage.mockClear()
            const app = makeApp()
            const tabs = child(app, "tabBar")
            const button = child(app, "stateButton")
            tryVerify(() => button.activeFocus)
            compare(app.page.title, "Systems")

            press(Qt.Key_PageUp)
            compare(tabs.currentIndex, 0, "LB at the first tab: nothing")
            compare(app.page.title, "Systems")

            press(Qt.Key_PageDown)                       // from the page's button
            compare(tabs.currentIndex, 1)
            compare(app.page.title, "Storage")
            press(Qt.Key_PageDown)
            compare(tabs.currentIndex, 2)
            compare(app.page.title, "Import")
            press(Qt.Key_PageDown)
            compare(tabs.currentIndex, 3)
            compare(app.page.title, "Settings")
            press(Qt.Key_PageDown)
            compare(tabs.currentIndex, 3, "RB at the last tab: nothing, no wrap")
            compare(app.page.title, "Settings")

            tabs.forceActiveFocus()
            press(Qt.Key_PageUp)                         // from the pill
            compare(tabs.currentIndex, 2)
            press(Qt.Key_PageUp)
            press(Qt.Key_PageUp)
            compare(tabs.currentIndex, 0)
            compare(app.page.title, "Systems")
            verify(tabs.activeFocus, "from the pill the focus stays on it")
            press(Qt.Key_PageUp)
            compare(tabs.currentIndex, 0)
        }

        // Back at a tab root is accepted and does nothing, and no hint offers it; the Home key is not the app's.
        function test_back_at_a_root_does_nothing_and_home_is_ignored() {
            RomsManage.mockClear()
            const app = makeApp()
            const button = child(app, "stateButton")
            tryVerify(() => button.activeFocus)
            verify(hintTexts(app).indexOf("Back") < 0, "no Back hint at a root")
            compare(hintTexts(app).join("|"), "Tabs", "the first run's Import is dimmed with no USB drive: no A (RUY-1734)")

            const page = app.page
            for (const key of [Qt.Key_Escape, Qt.Key_Backspace, Qt.Key_Back, Qt.Key_HomePage]) {
                press(key)
                compare(app.page, page, "the page is the same after key " + key)
                verify(button.activeFocus, "the focus stays after key " + key)
            }
            child(app, "tabBar").forceActiveFocus()
            press(Qt.Key_Escape)
            compare(app.page, page, "Back on the pill at a root does nothing too")
            verify(child(app, "tabBar").activeFocus)
        }

        // ---- the pages ----------------------------------------------------------------------------

        // A page pushed over Systems: its title, the Back hint, Back pops it, and a tab switch drops it.
        function test_a_pushed_page_has_back_and_a_tab_switch_drops_it() {
            const app = makeApp()
            const tabs = child(app, "tabBar")
            tryVerify(() => child(app, "systemsGrid").activeFocus)

            app.push("system", { title: "PlayStation", systemId: "psx" })
            compare(app.stack.length, 2)
            compare(app.page.title, "PlayStation")
            compare(child(app, "pageTitle").text, "PlayStation")
            tryCompare(app.page.games, "loaded", true)               // A has a card to open only after the first answer
            compare(hintTexts(app).join("|"), "Details|Back|Tabs")

            app.push("game", { title: "Gamma Saga", entryId: "c3000000000000000000000000000003" })
            compare(app.stack.length, 3)
            compare(app.page.title, "Gamma Saga")
            tryVerify(() => child(app, "gamePlay").activeFocus, 2000, "the game page opens on Play")
            compare(hintTexts(app).join("|"), "Back|Tabs", "Play is dimmed: no A (RUY-1734)")

            press(Qt.Key_Escape)
            compare(app.page.title, "PlayStation", "Back returns to the page below")
            press(Qt.Key_Backspace)
            compare(app.page.title, "Systems")
            compare(app.stack.length, 1)
            tryVerify(() => child(app, "systemsGrid").activeFocus, 2000, "the focus is back on the Systems page's stop")
            verify(hintTexts(app).indexOf("Back") < 0)

            app.push("system", { title: "PlayStation", systemId: "psx" })
            press(Qt.Key_PageDown)                       // from the page: LB/RB switch the tab
            compare(app.stack.length, 1, "a tab switch drops the pushed pages")
            compare(app.page.title, "Storage")
            tryVerify(() => child(app, "place_internal").activeFocus)
        }

        // Back from the tab pill pops a pushed page too.
        function test_back_on_the_pill_pops_a_pushed_page() {
            const app = makeApp()
            app.push("system", { title: "PlayStation", systemId: "psx" })
            child(app, "tabBar").forceActiveFocus()
            press(Qt.Key_Escape)
            compare(app.stack.length, 1)
            compare(app.page.title, "Systems")
        }

        // ---- the failed state ---------------------------------------------------------------------

        // The door not answering: the failed panel with the details word, Try again focused; Accept asks again and
        // a good answer replaces the panel; the focus, which lived on the button, is given to the page's place.
        function test_failed_shows_try_again_which_asks_again() {
            RomsManage.mockFail("ListSystems", "failed")
            const app = makeApp()
            const button = child(app, "stateButton")
            tryVerify(() => button.activeFocus)
            compare(app.page.condition, "failed")
            compare(child(app, "stateSentence").text, "ROM Manager can't reach your game library.")
            compare(child(app, "stateDetail").text, "Details: failed")
            compare(child(app, "stateIcon").name, "warning")
            compare(button.text, "Try again")
            verify(!button.dimmed)
            compare(hintTexts(app).join("|"), "Try again|Tabs")
            const first = listSpy.count

            press(Qt.Key_Return)                         // still failing: the panel stays
            tryCompare(listSpy, "count", first + 1)
            compare(app.page.condition, "failed")
            verify(button.activeFocus)

            RomsManage.mockFail("ListSystems", "")
            press(Qt.Key_Return)
            tryCompare(listSpy, "count", first + 2)
            tryVerify(() => app.page.ready, 2000, "a good answer takes the panel away")
            tryVerify(() => child(app, "systemsGrid").activeFocus, 2000, "the focus is given to the page's place: the first tile")
            verify(child(app, "librarySize").visible)
        }

        // The failed panel is on the Systems, Storage and Import tabs; the Settings tab has its own doors and stays usable
        // (RUY-1588): its rows show, and the focus lands on the switch.
        function test_the_failed_state_covers_systems_and_import_but_not_settings() {
            RomsManage.mockFail("ListSystems", "failed")
            const app = makeApp()
            press(Qt.Key_PageDown)
            compare(app.page.title, "Storage")
            compare(app.page.condition, "failed")
            press(Qt.Key_PageDown)
            compare(app.page.title, "Import")
            compare(app.page.condition, "failed")
            compare(child(app, "stateSentence").text, "ROM Manager can't reach your game library.")
            press(Qt.Key_PageDown)
            compare(app.page.title, "Settings")
            compare(app.page.condition, "ready", "ListSystems failing leaves Settings usable")
            verify(app.page.ready)
            verify(child(app, "artworkRow").visible && child(app, "deleteArtworkRow").visible, "its rows show")
            tryVerify(() => child(app, "artworkRow").activeFocus, 2000, "the focus lands on the switch")
            compare(hintTexts(app).join("|"), "Change|Tabs")
        }

        // A library with no game (the first run) leaves Settings usable too: the artwork switch is what the first run's
        // note points to.
        function test_settings_stays_usable_with_an_empty_library() {
            RomsManage.mockClear()
            const app = makeApp()
            tryCompare(app.page, "condition", "empty")
            press(Qt.Key_PageDown)
            press(Qt.Key_PageDown)
            press(Qt.Key_PageDown)
            compare(app.page.title, "Settings")
            compare(app.page.condition, "ready")
            verify(child(app, "artworkRow").visible)
        }

        // Before the first ListSystems answer the frame has the ground, the bar and no page (it makes none for a state it
        // may leave); a door that never answers is the binding's timeout, which answers "failed" (DBusDoorBackend: an
        // error reply of the bus, the timeout among them, is the XML's "failed"): then the failed panel stands. The
        // mock holds the reply for the first part and gives the word the binding gives on a timeout for the second.
        function test_a_door_that_never_answers_ends_in_the_failed_panel() {
            RomsManage.mockFail("ListSystems", "failed")
            RomsManage.mockHold("ListSystems", true)
            const app = createTemporaryObject(appComponent, host, { width: 1920, height: 1080, focus: true })
            verify(app)
            tryCompare(registerSpy, "count", 1)
            wait(100)
            compare(app.page, null, "no page before the first answer")
            verify(child(app, "tabBar").visible)
            compare(child(app, "pageTitle").text, "")
            verify(!findChild(app, "stateButton"), "no panel, no stale content: nothing is made yet")

            RomsManage.mockHold("ListSystems", false)          // the binding's answer to a timeout
            tryVerify(() => app.page !== null)
            compare(app.page.condition, "failed")
            compare(child(app, "stateDetail").text, "Details: failed")
            verify(child(app, "stateButton").visible)
        }

        // Try again is busy while its call is open (dimmed, a second press asks nothing, no sound), and a second failure is
        // a new answer: the caption "Still no answer" comes with it and is gone while the next call is open.
        function test_try_again_is_busy_and_a_second_failure_is_a_new_answer() {
            RomsManage.mockFail("ListSystems", "failed")
            const app = makeApp()
            const button = child(app, "stateButton")
            const caption = child(app, "stateCaption")
            tryVerify(() => button.activeFocus)
            verify(!button.dimmed)
            verify(!caption.visible, "the first failure has no caption")

            RomsManage.mockHold("ListSystems", true)
            press(Qt.Key_Return)
            verify(button.dimmed, "busy while the call is open")
            compare(button.Accessible.name, "Try again, unavailable")
            verify(button.activeFocus, "the focus stays on the busy button")
            const open = app.page.library.listCall
            press(Qt.Key_Return)
            compare(app.page.library.listCall, open, "a press while busy asks nothing")

            RomsManage.mockHold("ListSystems", false)          // the same failure answers again
            tryVerify(() => !button.dimmed, 2000, "the busy state clears")
            tryVerify(() => caption.visible, 2000, "the second failure is visibly a new answer")
            compare(caption.text, "Still no answer. Try again in a moment.")
            compare(child(app, "stateDetail").text, "Details: failed")
            verify(button.activeFocus)

            RomsManage.mockHold("ListSystems", true)           // a third try: the caption is gone while it is open
            press(Qt.Key_Return)
            verify(button.dimmed)
            verify(!caption.visible, "the old answer's caption is not shown for the new call")
            RomsManage.mockHold("ListSystems", false)
            tryVerify(() => caption.visible, 2000, "and it is back with the third failure")

            RomsManage.mockFail("ListSystems", "")             // a good answer takes the panel and the caption away
            press(Qt.Key_Return)
            tryVerify(() => app.page.ready, 2000)
            verify(!app.page.stillFailing)
        }

        // The Import tab's Try again reads the library and the jobs: it stays busy until both answered.
        function test_try_again_on_the_import_tab_waits_for_both_doors() {
            RomsManage.mockFail("ListSystems", "failed")
            RomsManage.mockFail("ListJobs", "failed")
            const app = makeApp()
            press(Qt.Key_PageDown)
            press(Qt.Key_PageDown)
            compare(app.page.title, "Import")
            const button = child(app, "stateButton")
            tryVerify(() => app.page.condition === "failed" && !app.page.inFlight)
            RomsManage.mockHold("ListJobs", true)
            app.page.retry()
            tryVerify(() => !app.page.library.reloading, 2000, "the library has answered")
            verify(app.page.retrying, "still busy: the jobs have not answered")
            verify(button.dimmed)
            RomsManage.mockHold("ListJobs", false)
            tryVerify(() => !button.dimmed, 2000)
            verify(app.page.stillFailing)
        }

        // A reply to an older call than the newest never replaces what the newest said.
        function test_a_late_reply_is_dropped() {
            RomsManage.mockFail("ListSystems", "failed")
            const app = makeApp()
            tryCompare(listSpy, "count", 1)
            const oldCall = listSpy.signalArguments[0][0]
            tryCompare(app.page, "condition", "failed")

            RomsManage.mockFail("ListSystems", "")
            press(Qt.Key_Return)                         // Try again: a newer call
            tryCompare(listSpy, "count", 2)
            tryVerify(() => app.page.ready)
            verify(child(app, "librarySize").visible)

            RomsManage.listSystemsFinished(oldCall, "failed", [])      // the old answer arrives late
            verify(app.page.ready, "the late failure did not replace the newer answer")
            verify(child(app, "librarySize").visible)

            // And the other way: an old good answer replaces nothing after a newer refusal, which leaves the page as it was.
            RomsManage.mockFail("ListSystems", "failed")
            app.page.library.reload()
            tryCompare(listSpy, "count", 4)
            tryCompare(app.page.library, "status", "failed")
            RomsManage.listSystemsFinished(listSpy.signalArguments[1][0], "ok", [])
            verify(app.page.ready)
            compare(app.page.library.status, "failed", "the late success was not taken")
            verify(child(app, "librarySize").visible)
        }

        // ---- not allowed --------------------------------------------------------------------------

        // A guest: no button, no accept hint, the focus on the tab pill, Down finds nothing.
        function test_not_allowed_has_no_button_and_rests_on_the_pill() {
            RomsManage.mockRole("guest")
            const app = makeApp()
            const tabs = child(app, "tabBar")
            compare(app.page.condition, "not-allowed")
            compare(child(app, "stateSentence").text, "This profile can't use ROM Manager.")
            compare(child(app, "stateDetail").text, "Switch to another profile, or ask an admin to allow it.")
            compare(child(app, "stateIcon").name, "warning")
            verify(!child(app, "stateButton").visible)
            verify(tabs.activeFocus)
            compare(hintTexts(app).join("|"), "Tabs")
            press(Qt.Key_Down)
            verify(tabs.activeFocus)
            press(Qt.Key_PageDown)
            compare(app.page.title, "Storage")
            compare(app.page.condition, "not-allowed")
            verify(tabs.activeFocus)
            press(Qt.Key_PageDown)
            compare(app.page.title, "Import")
            compare(app.page.condition, "not-allowed")
            verify(tabs.activeFocus)
            press(Qt.Key_PageDown)                       // Settings keeps the panel for a profile the app refuses
            compare(app.page.title, "Settings")
            compare(app.page.condition, "not-allowed")
            verify(tabs.activeFocus)
        }

        // ---- geometry -----------------------------------------------------------------------------

        function test_placement_follows_the_safe_area_data() {
            return [{ tag: "1080p", w: 1920, h: 1080 }, { tag: "720p", w: 1280, h: 720 }]
        }
        // At 1080p the tab bar sits at x 96, y 54, the title at y 164, the library size ends at x 1824 and is as
        // high as the bar; at 720p the same layout at 2/3 (04 §5.6 "Frame").
        function test_placement_follows_the_safe_area(data) {
            const app = makeApp(data.w, data.h)
            const u = data.h / 1080
            const mx = data.w * Theme.safeArea
            const my = data.h * Theme.safeArea
            const tabs = child(app, "tabBar")
            fuzzyCompare(tabs.x, mx, 0.01, "the tab bar's x is the safe area's")
            fuzzyCompare(tabs.y, my, 0.01, "the tab bar's y is the safe area's")
            fuzzyCompare(tabs.height, 92 * u, 0.5, "the bar is 92 high at 1080p")

            const title = child(app, "pageTitle")
            fuzzyCompare(title.x, mx, 0.01)
            fuzzyCompare(title.y, my + 110 * u, 0.01, "the title is 110 u below the safe area's top")
            fuzzyCompare(title.y, 164 * u, 0.01)

            const host = child(app, "pageHost")
            fuzzyCompare(host.x, mx, 0.01)
            fuzzyCompare(host.y, my + 204 * u, 0.01, "the content starts 204 u under the safe area's top")
            fuzzyCompare(host.y, 258 * u, 0.01, "y 258 at 1080p")
            verify(host.y > title.y + title.height, "clear of the title")
            fuzzyCompare(host.x + host.width, data.w - mx, 0.01)
            fuzzyCompare(host.y + host.height, data.h - my - (Theme.glyphSize + Theme.spaceM) * u, 0.01, "and ends above the hint bar")
            fuzzyCompare(host.y + host.height, 962 * u, 0.5, "962 at 1080p")

            const size = child(app, "librarySize")
            verify(size.visible, "the mock has games")
            fuzzyCompare(size.x + size.width, data.w - mx, 0.01, "the library size ends at the safe area's right edge")
            fuzzyCompare(size.y, my, 0.01)
            fuzzyCompare(size.height, tabs.height, 0.01, "as high as the bar")
            compare(size.font.pixelSize, Math.floor(Theme.typeBody * u))
            verify(size.x > tabs.x + tabs.width, "clear of the bar")

            const hint = child(app, "hintBar")
            fuzzyCompare(hint.x, mx, 0.01)
            fuzzyCompare(hint.y + hint.height, data.h - my, 0.01, "the hint bar rests on the bottom margin")
        }

        // The state panel is centred in the content area, its parts spaceL apart.
        function test_the_state_panel_is_centred_in_the_content_area_data() {
            return [{ tag: "1080p", w: 1920, h: 1080 }, { tag: "720p", w: 1280, h: 720 }]
        }
        function test_the_state_panel_is_centred_in_the_content_area(data) {
            RomsManage.mockClear()
            const app = makeApp(data.w, data.h)
            waitForRendering(app)
            const u = data.h / 1080
            const column = child(app, "statePanel")
            const page = child(app, "pageHost")
            const centre = column.mapToItem(page, 0, column.height / 2)
            fuzzyCompare(centre.y, page.height / 2, 1, "centred in the content area")
            const icon = child(app, "stateIcon")
            const sentence = child(app, "stateSentence")
            const at = (item) => item.mapToItem(column, 0, 0)
            fuzzyCompare(at(sentence).y - (at(icon).y + icon.height), Theme.spaceL * u, 0.5, "the parts are spaceL apart")
            const iconCentre = icon.mapToItem(page, icon.width / 2, 0)
            fuzzyCompare(iconCentre.x, page.width / 2, 1, "the glyph is centred")
        }

        // The library size reads games and bytes, in the UI language: the whole count with its group sign, the
        // size in SI units with the language's decimal sign (Format.bytes), a set counting once.
        function test_the_library_size_follows_the_language() {
            const app = makeApp()
            tryCompare(listSpy, "count", 1)
            const call = listSpy.signalArguments[0][0]
            const size = child(app, "librarySize")
            RomsManage.listSystemsFinished(call, "ok", [{ id: "nes", name: "NES", entries: 1000, bytes: 9000000000 },
                                                          { id: "psx", name: "PlayStation", entries: 284, bytes: 9400000000 }])
            compare(size.text, "1,284 games · 18.4 GB")
            hooks.setLanguage("tr")
            tryCompare(size, "text", "1.284 oyun · 18,4 GB")
            hooks.setLanguage("en")
            tryCompare(size, "text", "1,284 games · 18.4 GB")
            RomsManage.listSystemsFinished(call, "ok", [{ id: "psx", name: "PlayStation", entries: 1, bytes: 1500000000 }])
            compare(size.text, "1 game · 1.5 GB")
            RomsManage.listSystemsFinished(call, "ok", [{ id: "psx", name: "PlayStation", entries: 0, bytes: 0 }])
            verify(!size.visible, "no game: hidden")
            compare(app.page.condition, "empty", "and the first run's panel")
        }

        // ---- Turkish ------------------------------------------------------------------------------

        function test_the_frame_speaks_turkish() {
            RomsManage.mockClear()
            const app = makeApp()
            hooks.setLanguage("tr")
            tryCompare(app.page, "title", "Sistemler")
            compare(app.tabLabels.join("|"), "Sistemler|Depolama|İçe aktar|Ayarlar")
            compare(child(app, "stateSentence").text, "Henüz oyun yok. Oyun dosyalarınızın bulunduğu bir USB sürücü takarak ekleyin.")
            compare(child(app, "stateButton").text, "USB’den içe aktar")
            compare(child(app, "stateReason").text, "Önce bir USB sürücü takın.")
            compare(child(app, "stateNote").text, "Görseller ve oyun bilgileri, oyunun adına göre çevrimiçi aranır. Bunu Ayarlar’dan kapatabilirsiniz.")
            compare(hintTexts(app).join("|"), "Sekmeler", "the dimmed Import names no A; the Tabs word is Turkish")
        }

        // ---- the shots ----------------------------------------------------------------------------

        // The three states, EN and TR, at 1080p and 720p. One app per size, the language
        // switched under it (a second app made while the first holds the scope's focus is created unfocused).
        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const setups = [
                { name: "first-run", focus: "stateButton", prepare: () => RomsManage.mockClear() },
                { name: "failed", focus: "stateButton", prepare: () => RomsManage.mockFail("ListSystems", "failed") },
                { name: "not-allowed", focus: "tabBar", prepare: () => RomsManage.mockRole("guest") },
                // Try again answered by the same failure (RUY-1588): the caption under the button.
                { name: "failed-again", focus: "stateButton", prepare: () => RomsManage.mockFail("ListSystems", "failed"),
                  after: app => {
                      tryVerify(() => child(app, "stateButton").activeFocus)
                      press(Qt.Key_Return)
                      tryVerify(() => app.page.stillFailing, 2000)
                      tryVerify(() => !child(app, "stateButton").dimmed, 2000)
                  } },
                // Try again while its answer is open (RUY-1639): the button dimmed, no caption.
                { name: "failed-busy", focus: "stateButton", prepare: () => RomsManage.mockFail("ListSystems", "failed"),
                  after: app => {
                      tryVerify(() => child(app, "stateButton").activeFocus)
                      RomsManage.mockHold("ListSystems", true)
                      press(Qt.Key_Return)
                      verify(child(app, "stateButton").dimmed)
                      verify(!child(app, "stateCaption").visible)
                  } },
                // ListSystems failing leaves the Settings tab usable (RUY-1588).
                { name: "settings-library-failed", focus: "artworkRow", prepare: () => RomsManage.mockFail("ListSystems", "failed"),
                  titles: { en: "Settings", tr: "Ayarlar" },
                  after: app => { tryVerify(() => child(app, "stateButton").activeFocus); press(Qt.Key_PageDown); press(Qt.Key_PageDown); press(Qt.Key_PageDown) } }
            ]
            for (const size of [{ w: 1920, h: 1080, tag: "1080" }, { w: 1280, h: 720, tag: "720" }]) {
                for (const setup of setups) {
                    init()
                    setup.prepare()
                    const app = makeApp(size.w, size.h)
                    if (setup.after)
                        setup.after(app)
                    tryVerify(() => child(app, setup.focus).activeFocus, 2000, setup.name + ": the focus rests on " + setup.focus)
                    for (const lang of ["en", "tr"]) {
                        hooks.setLanguage(lang)
                        const titles = setup.titles ?? { en: "Systems", tr: "Sistemler" }
                        tryCompare(app.page, "title", titles[lang])
                        verify(child(app, setup.focus).activeFocus, "the focus stays on " + setup.focus + " across the language change")
                        if (setup.focus === "stateButton")
                            tryCompare(findChild(child(app, "stateButton"), "focusRing"), "opacity", 1)   // the ring has faded in
                        else
                            wait(100)                                    // the pill's focus glide settles
                        grabImage(app).save(shotsDir + "/rommanager-" + setup.name + "-" + lang + "-" + size.tag + ".png")
                    }
                    app.destroy()
                    wait(50)
                }
            }
        }

        // Every sheet under its own hints (RUY-2343): rommanager-sheet-<name>-<language>-<size>.png.
        function test_zz_screenshots_of_the_sheets() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            for (const size of [{ w: 1920, h: 1080, tag: "1080", ui: 1 }, { w: 1280, h: 720, tag: "720", ui: 1 }, { w: 1920, h: 1080, tag: "1080-200", ui: 2 }]) {
                for (const sheet of sheets) {
                    for (const lang of ["en", "tr"]) {
                        init()
                        hooks.setLanguage(lang)
                        hooks.setUiScale(size.ui)
                        const app = makeApp(size.w, size.h)
                        const item = sheet.open(app)
                        tryCompare(item, "opacity", 1)
                        tryCompare(child(app, "hintShade"), "rise", (Theme.spaceXs - Theme.spaceM) * app.u)
                        wait(400)               // the focus glide, the sheet and the fills settle
                        grabImage(app).save(shotsDir + "/rommanager-sheet-" + sheet.name + "-" + lang + "-" + size.tag + ".png")
                        app.destroy()
                        wait(50)
                    }
                }
            }
        }
    }
}
