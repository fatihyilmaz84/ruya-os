import QtQuick
import QtTest
import RuyaKit
import RuyaPlatform
import RomManager

// The ROM Manager's game page (RUY-1410, RM-2a; 04 §5.6 "Game page"), on the mock backends. The cases are the ones the ticket
// and its review name: the facts of a single ROM and of a set (EN and TR), the unidentified entry, the set's member files (never
// a path, six at most, the Text sheet for more), an incomplete set, the focus (Play first, along the buttons, the Files block,
// a held A), the entry changing or going while the page is open, the refusals as captions (never a toast), a profile that is no
// admin, Delete (the shell's request, another request's response, cancel, a second A), the Fix match sheet (RM-2b, RUY-1614: the
// candidates, the text entry, one FixMatch key per choice, the system picker, the empty and needs-system states, the refusals in
// the sheet), and what opening the page costs. The screenshots (EN and TR, 720p and 1080p) are `dev.ps1 shots`' (rommanager-game-*).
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

    Component {
        id: spyComponent
        SignalSpy { }
    }

    // Takes the activation from the app's window, as another app does.
    Component {
        id: otherWindowComponent
        Window { transientParent: null; width: 200; height: 100; visible: true }
    }

    SignalSpy { id: registerSpy; target: Lifecycle; signalName: "registerInstanceFinished" }
    SignalSpy { id: systemsSpy; target: RomsManage; signalName: "listSystemsFinished" }
    SignalSpy { id: entriesSpy; target: RomsManage; signalName: "listEntriesFinished" }
    SignalSpy { id: deleteSpy; target: RomsManage; signalName: "deleteEntriesFinished" }
    SignalSpy { id: playSpy; target: RomsManage; signalName: "playFinished" }
    SignalSpy { id: hasAppSpy; target: RomsManage; signalName: "hasAppFinished" }
    SignalSpy { id: fixSpy; target: RomsManage; signalName: "fixMatchFinished" }
    SignalSpy { id: setSystemSpy; target: RomsManage; signalName: "setSystemFinished" }
    SignalSpy { id: candidatesSpy; target: RomsManage; signalName: "candidatesFinished" }

    Component {
        id: fixComponent
        RomFixSheet {
            width: 1920
            height: 1080
            focus: true
            library: RomLibrary {}
        }
    }

    TestCase {
        id: testCase
        name: "RomManagerGame"
        when: windowShown

        // The mock's entries (MockRomsManageBackend): a NES game, an unidentified dump, a two-disc PlayStation set.
        readonly property string alpha: "a1000000000000000000000000000001"
        readonly property string dump: "d4000000000000000000000000000004"
        readonly property string gamma: "c3000000000000000000000000000003"

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            hooks.setLanguage("en")
            hooks.setUiScale(1)
            Lifecycle.mockReset()
            RomsManage.mockReset()
            for (const spy of [registerSpy, systemsSpy, entriesSpy, deleteSpy, playSpy, hasAppSpy, fixSpy, setSystemSpy, candidatesSpy])
                spy.clear()
        }

        // A list's rows are made after the layout that follows a change of its model: wait for the item.
        function child(parent, name) {
            tryVerify(() => findChild(parent, name) !== null, 1000, name + " exists")
            return findChild(parent, name)
        }

        function press(key) {
            keyClick(key)
        }

        // Waits until everything handed to Qt.callLater so far has run: this one is behind it.
        property bool calledLater: false
        function onCalledLater() {
            calledLater = true
        }
        function passCallLater() {
            calledLater = false
            Qt.callLater(onCalledLater)
            tryVerify(() => calledLater)
        }

        function hintTexts(app) {
            return app.hints.map(h => h.text)
        }

        // The 32-digit id of the n-th generated entry.
        function idOf(n) {
            return String(4096 + n).padStart(32, "0")
        }

        // Member files of the names given, each 1 000 bytes bigger than the one before.
        function filesOf(names) {
            return names.map((name, i) => ({ name: name, size: 1000 * (i + 1), hashes: { sha1: "1".repeat(40) } }))
        }

        // The column stands still where it is going. Before its layout is done nothing in it has its place: `offset` is 0 as `y` is,
        // which looks like rest, and moves on with the layout (the page is laid out before its first frame, not when it is made).
        function settled(viewport) {
            return laidOut(viewport.column) && Math.abs(viewport.column.y + viewport.offset) < 0.5
        }
        function laidOut(item) {
            return !isPolishScheduled(item) && Array.from(item.children).every(laidOut)
        }

        // The app with the game page pushed over the Systems tab (what a card's A does, without the system page), its first
        // answer in and the focus on Play.
        function gameApp(id, title, w, h) {
            const app = createTemporaryObject(appComponent, host, { width: w ?? 1920, height: h ?? 1080 })
            verify(app, "the app was created")
            tryVerify(() => app.page !== null, 2000, "the first page is made")
            tryCompare(registerSpy, "count", 1)
            app.push("game", { entryId: id, title: title })
            tryCompare(app.page.entry, "loaded", true)
            tryVerify(() => child(app, "gamePlay").activeFocus, 2000, "the page opens on Play")
            return app
        }

        // Where a page text lies on the screen is no test's business: the words of an item of the page.
        function textOf(page, name) {
            return child(page, name).text
        }

        function shownIn(page, name) {
            const item = findChild(page, name)
            return item !== null && item.visible
        }

        function spyOn(target, signalName) {
            const spy = createTemporaryObject(spyComponent, host, { target: target, signalName: signalName })
            verify(spy.valid, signalName + " is spied on")
            return spy
        }

        // ---- the facts -------------------------------------------------------------------------------

        // A single ROM: the header (title, system and size, no badge), the three buttons and the details in order.
        function test_a_single_rom_shows_its_facts() {
            RomsManage.mockPut([{ id: alpha, hashes: { sha1: "4f1a09c2" + "0123456789abcdef0123456789ab" + "c2e9" } }])
            const app = gameApp(alpha, "Alpha Quest")
            const page = app.page
            compare(page.title, "Alpha Quest")
            compare(child(page, "gameHeader").titleLabel.text, "Alpha Quest")
            verify(!child(app, "pageTitle").visible && !child(app, "librarySize").visible, "the page has the screen: its own title, no library size")
            verify(!shownIn(page, "gameUnavailable") && !shownIn(page, "gameUnidentified"), "a badge only says what is wrong")
            compare(child(page, "gameHeader").factsLabel.text, "Nintendo Entertainment System · 41 kB")
            compare(child(page, "gamePlay").text, "Play")
            compare(child(page, "gameFix").text, "Fix match…")
            compare(child(page, "gameDelete").text, "Delete…")
            const facts = ["file", "match", "size", "region", "added", "fingerprint"]
            const labels = ["File", "Matched as", "Size", "Region", "Added", "Fingerprint"]
            const values = ["Alpha Quest (Europe).nes", "Alpha Quest", "41 kB", "Europe", "1 Dec 2025", "SHA-1 4F1A 09C2 … C2E9"]
            facts.forEach((key, i) => {
                compare(child(page, "gameFact_" + key).label, labels[i])
                compare(child(page, "gameFact_" + key).value, values[i])
            })
            verify(!shownIn(page, "gameFiles"), "a single file has no Files block")
        }

        // A set: Discs and Files in place of File, the line counts the discs, in English and Turkish.
        function test_a_set_shows_its_discs_and_files() {
            const app = gameApp(gamma, "Gamma Saga")
            const page = app.page
            compare(child(page, "gameHeader").factsLabel.text, "PlayStation · 2 discs · 1.4 GB")
            compare(child(page, "gameFact_discs").value, "2")
            compare(child(page, "gameFact_files").value, "5")
            verify(findChild(page, "gameFact_file") === null, "a set has no File row")
            compare(child(page, "gameFact_region").value, "Japan")
            verify(shownIn(page, "gameFiles"), "a set has its Files block")
            hooks.setLanguage("tr")
            compare(child(page, "gameHeader").factsLabel.text, "PlayStation · 2 disk · 1,4 GB")
            compare(child(page, "gameFact_discs").label, "Diskler")
            compare(child(page, "gameFact_files").label, "Dosyalar")
            compare(child(page, "gameFact_match").label, "Eşleşen")
            compare(child(page, "gameFact_size").label, "Boyut")
            compare(child(page, "gameFact_region").label, "Bölge")
            compare(child(page, "gameFact_fingerprint").label, "Parmak izi")
            compare(child(page, "gameFact_added").label, "Eklendi")
            compare(child(page, "gameFact_added").value, "1 Ara 2025")
            compare(child(page, "gameFact_fingerprint").value, "SHA-1 CCCC CCCC … CCCC")
            compare(child(page, "gameFix").text, "Eşleştir…")
            compare(child(page, "gameDelete").text, "Sil…")
            compare(child(page, "gamePlay").text, "Oyna")
            verify(findChild(page, "gamePlayReason") === null, "no line sends the player to Games (RUY-1416)")
        }

        // A game with no match: the warning badge, "No match" in warningText, no region ("—").
        function test_an_unidentified_game_says_no_match() {
            const app = gameApp(dump, "unknown-dump")
            const page = app.page
            verify(shownIn(page, "gameUnidentified"))
            compare(textOf(page, "gameUnidentified"), "Not identified")
            compare(child(page, "gameUnidentified").kind, "warning")
            compare(child(page, "gameFact_match").value, "No match")
            compare(child(page, "gameFact_match").valueColor, Theme.warningText)
            compare(child(page, "gameFact_region").value, "—")
            compare(child(page, "gameFact_size").valueColor, Theme.text)
            hooks.setLanguage("tr")
            compare(textOf(page, "gameUnidentified"), "Tanınmadı")
            compare(child(page, "gameFact_match").value, "Eşleşme yok")
            compare(child(page, "gameFact_region").value, "—")
        }

        // ---- the set's files -------------------------------------------------------------------------

        // Six or fewer: the rows are flat (no stop), each its name and size, a missing one says Missing in warningText, and a name
        // that carries a path shows what follows the last separator.
        function test_few_members_are_flat_rows_and_never_a_path() {
            RomsManage.mockPut([{ id: gamma, members: filesOf(["disc/Gamma Saga.m3u", "C:\\roms\\Gamma Saga (Disc 1).cue", "Gamma Saga (Disc 1).bin"]),
                                  available: false, missing: ["Gamma Saga (Disc 1).bin"] }])
            const app = gameApp(gamma, "Gamma Saga")
            const page = app.page
            tryCompare(child(page, "gameFact_files"), "value", "3")
            compare(textOf(page, "gameMemberName_0"), "Gamma Saga.m3u")
            compare(textOf(page, "gameMemberName_1"), "Gamma Saga (Disc 1).cue")
            compare(textOf(page, "gameMemberSize_0"), "1 kB")
            compare(textOf(page, "gameMemberSize_2"), "Missing")
            compare(child(page, "gameMemberSize_2").color, Theme.warningText)
            compare(child(page, "gameMemberSize_1").color, Theme.text)
            verify(!shownIn(page, "gameFilesMore"), "all three are listed")
            verify(!child(page, "gameFilesBlock").enabled, "three files: the block is no stop")
            hooks.setLanguage("tr")
            compare(textOf(page, "gameMemberSize_2"), "Eksik")
            const names = [0, 1, 2].map(i => textOf(page, "gameMemberName_" + i))
            verify(names.every(n => n.indexOf("/") < 0 && n.indexOf("\\") < 0), "no path: " + names)
        }

        // More than six: the first six, "And 2 more", one focus stop; A reads every name in the Text sheet, one per line,
        // Back closes it and the focus is back on the block.
        function test_many_members_are_one_stop_that_opens_the_text_sheet() {
            const names = ["Disc " + 1 + ".cue", "Disc 1.bin", "Disc 2.cue", "Disc 2.bin", "Disc 3.cue", "Disc 3.bin", "Disc 4.cue", "x/Disc 4.bin"]
            RomsManage.mockPut([{ id: gamma, members: filesOf(names), discs: 4 }])
            const app = gameApp(gamma, "Gamma Saga")
            const page = app.page
            tryCompare(child(page, "gameFact_files"), "value", "8")
            verify(shownIn(page, "gameMember_5") && findChild(page, "gameMember_6") === null, "six rows")
            compare(textOf(page, "gameFilesMore"), "And 2 more: A shows all")
            hooks.setLanguage("tr")
            compare(textOf(page, "gameFilesMore"), "ve 2 tane daha: A hepsini gösterir")
            hooks.setLanguage("en")
            const block = child(page, "gameFilesBlock")
            verify(block.enabled, "more than six: a stop")
            press(Qt.Key_Right)
            press(Qt.Key_Right)
            verify(child(page, "gameDelete").activeFocus)
            for (let i = 0; i < 6; ++i)             // the five rows of facts, then the Files block
                press(Qt.Key_Down)
            verify(block.activeFocus, "Down from the facts reaches the Files block")
            compare(hintTexts(app).join("|"), "Read|Back|Tabs")
            const viewport = child(page, "gameViewport")
            tryVerify(() => viewport.offset > 0, 2000, "the column moves to put the heading at the top")
            const offsetOnBlock = viewport.offset
            const moved = spyOn(viewport, "offsetChanged")
            press(Qt.Key_Return)
            const sheet = child(app, "gameFilesSheet")
            tryVerify(() => sheet.shown && sheet.activeFocus, 2000, "the Text sheet opens with the focus")
            compare(sheet.description, names.map(n => n.split("/").pop()).join("\n"))
            compare(sheet.title, "Gamma Saga")
            compare(hintTexts(app).join("|"), "Close")
            compare(viewport.offset, offsetOnBlock, "the sheet taking the focus did not move the column")
            press(Qt.Key_Escape)
            tryVerify(() => !sheet.shown, 2000, "Back closes the sheet")
            tryVerify(() => block.activeFocus, 2000, "the focus is back on the block")
            compare(viewport.offset, offsetOnBlock, "nor did the focus coming back")
            compare(moved.count, 0, "the offset never left the block's heading, not even for a moment")
            compare(app.stack.length, 2, "Back closed the sheet, not the page")
            for (let i = 0; i < 6; ++i)
                press(Qt.Key_Up)
            verify(child(page, "gameDelete").activeFocus, "Up returns to the button it left")
            tryCompare(child(page, "gameViewport"), "offset", 0, 2000, "the column is back at the top")
        }

        // A held A on the Files block opens the sheet once (it takes the repeats).
        function test_a_held_a_on_the_files_block_opens_the_sheet_once() {
            RomsManage.mockPut([{ id: gamma, members: filesOf(["a", "b", "c", "d", "e", "f", "g"]) }])
            const app = gameApp(gamma, "Gamma Saga")
            tryCompare(child(app.page, "gameFact_files"), "value", "7")
            child(app.page, "gameFilesBlock").forceActiveFocus()
            keySender.hold(host.Window.window, Qt.Key_Return, 6)
            const sheet = child(app, "gameFilesSheet")
            tryVerify(() => sheet.shown, 2000)
            wait(50)
            verify(sheet.shown, "the repeats did not close it again")
            compare(app.stack.length, 2)
        }

        // ---- an incomplete set -----------------------------------------------------------------------

        // A game of a drive that is not connected can't be deleted, and one line says so for Play and Delete (RUY-2298); with the
        // drive back both work again. A folder that is gone from a drive that is there is another matter: the game can go.
        function test_a_game_on_a_drive() {
            const disk = { id: "a".repeat(32), name: "SANDISK", state: "absent", ids: [alpha] }
            verify(RomsManage.mockFire("drive-location", disk))
            const app = gameApp(alpha, "Alpha Quest")
            const page = app.page
            tryVerify(() => shownIn(page, "gameMissing"))
            tryCompare(child(page, "gameMissing"), "text", "Connect SANDISK to play, move or delete this game.")
            verify(child(page, "gameDelete").dimmed && child(page, "gamePlay").dimmed)
            child(page, "gameDelete").forceActiveFocus()
            press(Qt.Key_Return)
            wait(50)
            compare(deleteSpy.count, 0, "nothing is asked")
            hooks.setLanguage("tr")
            tryCompare(child(page, "gameMissing"), "text", "Oynamak, taşımak ya da silmek için SANDISK sürücüsünü takın.")
            hooks.setLanguage("en")

            verify(RomsManage.mockFire("drive-location", Object.assign({}, disk, { state: "present" })))
            tryVerify(() => !child(page, "gameDelete").dimmed && !child(page, "gamePlay").dimmed, 2000, "it is back")
            verify(!shownIn(page, "gameMissing"))

            RomsManage.mockPut([{ id: alpha, available: false, missing: page.record.members.map(m => m.name) }])
            tryCompare(child(page, "gameMissing"), "text", "This game is no longer on SANDISK.")
            verify(child(page, "gamePlay").dimmed)
            verify(!child(page, "gameDelete").dimmed, "it can go from the library")
            child(page, "gameDelete").forceActiveFocus()
            press(Qt.Key_Return)
            tryCompare(deleteSpy, "count", 1)
            compare(deleteSpy.signalArguments[0][1], "ok")
        }

        // A disc on a drive that is away: the Unavailable badge, Play dimmed with the warning as its reason (A plays the error
        // cue and asks the door for nothing), the first missing name cut at 30 with the ellipsis as the 30th, the others counted.
        function test_an_incomplete_set_says_what_is_missing() {
            const lengthy = "Lanternfall (Disc 2) with a very long name.cue"
            RomsManage.mockPut([{ id: gamma, available: false, missing: ["Lanternfall (Disc 2).cue"] }])
            const app = gameApp(gamma, "Gamma Saga")
            const page = app.page
            verify(shownIn(page, "gameUnavailable"), "the Unavailable badge")
            compare(textOf(page, "gameUnavailable"), "Unavailable")
            verify(child(page, "gamePlay").dimmed)
            compare(textOf(page, "gameMissing"), "Can't play: Lanternfall (Disc 2).cue is missing.")
            compare(child(page, "gameMissing").color, Theme.warningText)
            const blocked = spyOn(child(page, "gameHeader"), "actionBlocked")
            verify(child(page, "gamePlay").activeFocus, "the dimmed Play keeps the focus")
            press(Qt.Key_Return)
            compare(blocked.count, 1, "A on the dimmed Play says it is blocked")
            wait(30)
            compare(playSpy.count, 0, "and asks the door for nothing")
            compare(RomsManage.mockOpenRequest(), "")
            RomsManage.mockPut([{ id: gamma, missing: [lengthy] }])
            tryCompare(child(page, "gameMissing"), "text", "Can't play: Lanternfall (Disc 2) with a v… is missing.")
            RomsManage.mockPut([{ id: gamma, missing: [lengthy, "b.bin", "c.bin"] }])
            tryCompare(child(page, "gameMissing"), "text", "Can't play: Lanternfall (Disc 2) with a v… is missing and 2 more.")
            hooks.setLanguage("tr")
            compare(textOf(page, "gameMissing"), "Oynatılamıyor: Lanternfall (Disc 2) with a v… eksik ve 2 tane daha.")
            compare(textOf(page, "gameUnavailable"), "Erişilemiyor")
            RomsManage.mockPut([{ id: gamma, missing: ["Lanternfall (Disc 2).cue"] }])
            tryCompare(child(page, "gameMissing"), "text", "Oynatılamıyor: Lanternfall (Disc 2).cue eksik.")
        }

        // ---- the art ---------------------------------------------------------------------------------

        // The entry's box art fills the cover, and is behind the page too; without one the letter, and the plain ground.
        // The page reads its game again in place: a cover that could not be had then comes, a deleted one goes; the focus stays.
        function test_the_art_is_the_games_box_art() {
            RomsManage.mockPut([{ id: gamma, art: "game1" }])
            RomsManage.mockArt(gamma, "left-out")
            const app = gameApp(gamma, "Gamma Saga")
            const page = app.page
            const art = child(page, "gameHeaderCover")
            tryCompare(art, "imageStatus", Image.Error, 5000)
            verify(shownIn(page, "artMonogram"), "the letter while there is no cover")
            RomsManage.mockArt(gamma, "")
            RomsManage.mockPut([{ id: gamma, region: "Europe" }])
            tryVerify(() => art.pictureShown, 5000, "the cover, on the same page")
            verify(!art.fitted, "it fills the cover")
            verify(!shownIn(page, "artMonogram"))
            const behind = child(app, "gameArtwork")
            tryVerify(() => behind.has, 5000, "and is behind the page")
            compare(behind.cover, art.picture)
            verify(child(page, "gamePlay").activeFocus)
            compare(RomsManage.mockArtState().calls.length, 2)
            RomsManage.deleteArtwork()
            tryCompare(art, "picture", "")
            verify(shownIn(page, "artMonogram"), "the letter again")
            verify(!behind.has, "and the plain ground")
            verify(child(page, "gamePlay").activeFocus)
        }

        // From a card with its cover to the game and Back: the page's cover is in memory (no call), and the grid has it still.
        function test_the_cover_goes_along_from_the_card_and_back() {
            RomsManage.mockPut([{ id: gamma, art: "game2" }])
            const app = createTemporaryObject(appComponent, host, { width: 1920, height: 1080 })
            tryVerify(() => app.page !== null)
            const systems = child(app, "systemsGrid")
            tryVerify(() => systems.activeFocus)
            systems.currentIndex = systems.indexOfKey("systemId", "psx")
            press(Qt.Key_Return)
            tryVerify(() => findChild(app, "entryCard_" + gamma) !== null)
            const card = child(app, "entryCard_" + gamma)
            tryCompare(findChild(card, "artImage"), "status", Image.Ready)
            press(Qt.Key_Return)
            tryVerify(() => app.stack.length === 3)
            tryVerify(() => child(app.page, "gameHeaderCover").pictureShown, 5000)
            compare(RomsManage.mockArtState().calls.length, 1, "the cover was read once")
            press(Qt.Key_Escape)
            tryVerify(() => app.stack.length === 2)
            tryVerify(() => card.focused, 2000, "Back lands on the card")
            compare(findChild(card, "artImage").status, Image.Ready)
        }

        // A cover the grid could not have and the game page then got is on the card after Back, without another call.
        function test_a_cover_that_came_on_the_page_is_on_the_card_after_back() {
            RomsManage.mockPut([{ id: gamma, art: "game3" }])
            RomsManage.mockArt(gamma, "left-out")
            const app = createTemporaryObject(appComponent, host, { width: 1920, height: 1080 })
            tryVerify(() => app.page !== null)
            const systems = child(app, "systemsGrid")
            tryVerify(() => systems.activeFocus)
            systems.currentIndex = systems.indexOfKey("systemId", "psx")
            press(Qt.Key_Return)
            const card = child(app, "entryCard_" + gamma)
            tryCompare(findChild(card, "artImage"), "status", Image.Error)
            RomsManage.mockArt(gamma, "")
            press(Qt.Key_Return)
            tryVerify(() => app.stack.length === 3)
            tryVerify(() => child(app.page, "gameHeaderCover").pictureShown, 5000)
            press(Qt.Key_Escape)
            tryVerify(() => card.focused, 2000, "Back lands on the card")
            tryCompare(findChild(card, "artImage"), "status", Image.Ready, 5000, "with the cover")
            compare(RomsManage.mockArtState().calls.length, 2, "left out once, then read once")
        }

        // ---- focus -----------------------------------------------------------------------------------

        // Opens on Play (alive for a game that is there, RUY-1416); Right along the buttons, nothing past Delete, Up from the
        // buttons is the tab pill's and Down returns to the button.
        function test_the_focus_runs_along_the_buttons() {
            const app = gameApp(gamma, "Gamma Saga")
            const page = app.page
            verify(!child(page, "gamePlay").dimmed, "Play is alive")
            compare(hintTexts(app).join("|"), "Select|Back|Tabs", "Play names A")
            compare(app.stack.length, 2)
            press(Qt.Key_Left)
            verify(child(page, "gamePlay").activeFocus, "nothing left of Play")
            press(Qt.Key_Right)
            verify(child(page, "gameFix").activeFocus)
            press(Qt.Key_Right)
            verify(child(page, "gameDelete").activeFocus)
            press(Qt.Key_Right)
            verify(child(page, "gameDelete").activeFocus, "nothing right of Delete")
            press(Qt.Key_Left)
            verify(child(page, "gameFix").activeFocus)
            press(Qt.Key_Up)
            verify(child(app, "tabBar").activeFocus, "Up from the buttons goes to the tab pill")
            press(Qt.Key_Down)
            tryVerify(() => child(page, "gameFix").activeFocus, 2000, "and Down brings the focus back to the button")
        }

        // A dimmed header button names no A (ControlState.resolveHints, ADR-054): Play of a set with a file away, Fix match and
        // Delete for a profile that is no admin; a button that is alive keeps Select. Back and Tabs stay.
        function test_a_dimmed_button_shows_no_a_in_the_hint_bar() {
            RomsManage.mockPut([{ id: alpha, available: false, missing: ["Alpha Quest.nes"] }])
            const app = gameApp(alpha, "Alpha Quest")
            const names = () => app.hints.filter(h => h.action === "accept").map(h => h.text)
            verify(child(app, "gamePlay").dimmed)
            compare(names().length, 0, "Play is dimmed: no A")
            compare(hintTexts(app).join("|"), "Back|Tabs")
            press(Qt.Key_Right)
            verify(child(app, "gameFix").activeFocus)
            verify(!child(app, "gameFix").dimmed, "an admin's Fix match is alive")
            compare(names().join(), "Select", "Fix match keeps A")
            press(Qt.Key_Right)
            verify(child(app, "gameDelete").activeFocus)
            compare(names().join(), "Select", "Delete keeps A")
            app.page.settings.notAdmin = true
            verify(child(app, "gameDelete").dimmed)
            compare(names().length, 0, "a non-admin's Delete is dimmed: no A, the focus stays")
            press(Qt.Key_Left)
            verify(child(app, "gameFix").activeFocus)
            compare(names().length, 0, "a non-admin's Fix match: no A")
            compare(hintTexts(app).join("|"), "Back|Tabs")
        }

        // The facts are stops, two by two under the buttons (a row the focus cannot reach is a row the player cannot see): Down from
        // a button, Left and Right along a row, the column scrolls to put Details at the top (the last row of facts on to the
        // column's end, so a set's flat Files rows are seen), A does nothing, Up returns to the button the focus left, Down at
        // the last row does nothing.
        function test_the_facts_are_stops_and_the_column_scrolls_to_them() {
            const app = gameApp(gamma, "Gamma Saga")
            const page = app.page
            const viewport = child(page, "gameViewport")
            tryVerify(() => settled(viewport))
            compare(viewport.offset, 0)
            child(page, "gameFix").forceActiveFocus()
            press(Qt.Key_Down)
            verify(child(page, "gameFact_stored").activeFocus, "Down from Fix match… reaches the first row, which has one fact")
            press(Qt.Key_Down)
            press(Qt.Key_Right)
            verify(child(page, "gameFact_files").activeFocus)
            press(Qt.Key_Left)
            verify(child(page, "gameFact_discs").activeFocus)
            compare(hintTexts(app).join("|"), "Back|Tabs", "A does nothing on a fact")
            const depth = viewport.offset
            verify(depth > 0, "the column moves up")
            compare(viewport.restAt, 118, "a heading rests 64 u under the safe area's top")
            compare(depth, Math.min(child(page, "gameDetails").y - 118, viewport.column.height - viewport.viewHeight), "Details is there, or the column at its end")
            press(Qt.Key_Return)
            press(Qt.Key_Down)
            verify(child(page, "gameFact_match").activeFocus)
            press(Qt.Key_Down)
            verify(child(page, "gameFact_region").activeFocus)
            press(Qt.Key_Down)
            verify(child(page, "gameFact_fingerprint").activeFocus, "the last row has one fact")
            press(Qt.Key_Down)
            verify(child(page, "gameFact_fingerprint").activeFocus, "Down at the last stop does nothing")
            press(Qt.Key_Right)
            verify(child(page, "gameFact_fingerprint").activeFocus)
            // The last row of facts scrolls on to the end of the column: the set's flat Files rows below it are seen, the fact too.
            compare(viewport.offset, viewport.column.height - viewport.viewHeight, "the column went on to its end")
            tryVerify(() => settled(viewport), 2000, "the glide has landed")
            const files = child(page, "gameFilesBlock")
            verify(files.mapToItem(viewport, 0, files.height).y <= viewport.viewHeight + 0.5, "the Files rows are in view")
            const last = child(page, "gameFact_fingerprint")
            verify(last.mapToItem(viewport, 0, 0).y >= 0, "and so is the fact the focus is on")
            compare(app.stack.length, 2)
            for (let i = 0; i < 5; ++i)
                press(Qt.Key_Up)
            verify(child(page, "gameFix").activeFocus, "Up returns to the button the focus left")
            tryCompare(viewport, "offset", 0, 2000, "and the column is back at the top")
        }

        // A held A on Delete asks once: one call, one request.
        function test_a_held_a_on_delete_asks_once() {
            const app = gameApp(gamma, "Gamma Saga")
            child(app.page, "gameDelete").forceActiveFocus()
            keySender.hold(host.Window.window, Qt.Key_Return, 6)
            tryCompare(deleteSpy, "count", 1)
            wait(50)
            compare(deleteSpy.count, 1, "the repeats asked for nothing")
            verify(RomsManage.mockOpenRequest() !== "")
            verify(app.page.deleting.open)
            RomsManage.mockAnswer("cancelled")
            tryVerify(() => !app.page.deleting.open, 2000, "the shell's answer ends the request")
        }

        // Back from the game lands on the card it was opened from.
        function test_back_returns_to_the_card() {
            const app = createTemporaryObject(appComponent, host, { width: 1920, height: 1080 })
            tryVerify(() => app.page !== null)
            tryCompare(registerSpy, "count", 1)
            const grid = child(app, "systemsGrid")
            tryVerify(() => grid.activeFocus)
            grid.currentIndex = grid.indexOfKey("systemId", "psx")
            press(Qt.Key_Return)
            const cards = child(app, "entriesGrid")
            tryVerify(() => cards.activeFocus && cards.count > 0)
            press(Qt.Key_Return)
            tryVerify(() => app.stack.length === 3 && child(app, "gamePlay").activeFocus, 2000, "the game page opens on Play")
            compare(app.page.entryId, gamma)
            press(Qt.Key_Escape)
            tryVerify(() => app.stack.length === 2, 2000)
            tryVerify(() => cards.activeFocus, 2000)
            compare(cards.currentKey("entryId"), gamma, "the card the game was opened from")
        }

        // ---- the whole screen (04 §5.16, RUY-2152) ------------------------------------------------------

        // The header stands where the design has it on the screen, at every UI size: the cover's left edge on the safe area's, its
        // bottom by the hint shade, the first block 64 u under it. The tab bar shows while nothing of the page stands at its height.
        function test_the_header_stands_on_the_screen_data() {
            const rows = []
            for (const size of [[1280, 720], [1920, 1080], [3840, 2160]])
                for (const ui of [1, 1.25, 1.5, 2])
                    rows.push({ tag: size[1] + "p " + ui * 100 + " %", w: size[0], h: size[1], ui: ui })
            return rows
        }
        function test_the_header_stands_on_the_screen(data) {
            hooks.setUiScale(data.ui)
            RomsManage.mockPut([{ id: gamma, available: false, missing: ["Gamma Saga (Disc 2).bin"] }])
            const app = gameApp(gamma, "Gamma Saga", data.w, data.h)
            const header = child(app.page, "gameHeader")
            const u = app.u
            const vh = 1080 / data.ui
            const shade = vh * 0.95 - 128
            const bottom = data.ui < 2 ? Math.max(shade - 196, Math.min(vh * 0.05 + 24 + 300, shade - 28)) : shade - 28
            const at = item => item.mapToItem(app, 0, 0)
            fuzzyCompare(child(app, "hintShade").y / u, shade, 0.01)
            fuzzyCompare(at(header).x, app.marginX, 0.01)
            fuzzyCompare(at(header).y, 0, 0.01, "its coordinates are the screen's")
            fuzzyCompare(header.coverBottom / u, bottom, 1)
            compare(child(app, "gameHeaderCover").visible, data.ui < 2)
            tryVerify(() => Math.abs(at(child(app, "gameDetails")).y - header.coverBottom - Theme.spaceXxl * u) < 0.5, 2000, "the first block")
            verify(header.textTop >= app.marginY + Theme.spaceM * u - 0.5)
            const art = child(app, "gameArtwork")
            compare(Qt.rect(at(art).x, at(art).y, art.width, art.height), Qt.rect(0, 0, data.w, data.h))
            fuzzyCompare(art.textRight, app.marginX + header.textRight, 0.01)
            // Missing file, Unavailable: said at every size, by the status line at least.
            verify(shownIn(app.page, "gameMissing"))
            const bar = child(app, "tabBar")
            tryCompare(bar, "opacity", data.ui === 1 ? 1 : 0)
            press(Qt.Key_Up)
            verify(bar.activeFocus)
            tryCompare(bar, "opacity", 1, 2000, "Up brings it back")
            press(Qt.Key_Down)
            verify(child(app, "gamePlay").activeFocus)
            tryCompare(bar, "opacity", data.ui === 1 ? 1 : 0)
        }

        // Down to the facts: the column takes the bar's place, the artwork goes soft, and Back's page has bar and title again.
        function test_the_bar_gives_way_to_a_scrolled_column() {
            const app = gameApp(gamma, "Gamma Saga")
            const bar = child(app, "tabBar")
            compare(bar.opacity, 1)
            verify(!child(app, "gameArtwork").blockFocused)
            press(Qt.Key_Down)
            tryCompare(bar, "opacity", 0)
            verify(child(app, "gameArtwork").blockFocused)
            const header = child(app, "gameHeader")
            tryCompare(header, "opacity", 0, 2000, "nothing of the header is left under the resting line")
            press(Qt.Key_Up)
            tryCompare(bar, "opacity", 1)
            press(Qt.Key_Down)
            press(Qt.Key_Escape)
            tryCompare(app.stack, "length", 1)
            tryCompare(bar, "opacity", 1)
            verify(child(app, "pageTitle").visible && child(app, "librarySize").visible)
            tryVerify(() => findChild(app, "gameArtwork") === null, 2000, "the artwork goes with its page")
        }

        // A short page moves up only to its own end: the header is still in view and stays readable.
        function test_a_header_still_in_view_stays() {
            const app = gameApp(alpha, "Alpha Quest")
            tryVerify(() => settled(child(app, "gameViewport")))
            press(Qt.Key_Down)
            verify(child(app, "gameViewport").offset > 0)
            verify(!child(app, "gameViewport").passed(child(app, "gameHeader")))
            compare(child(app, "gameHeader").opacity, 1)
        }

        // At every UI size, each stop of the page is whole in the view when it has the focus: under the safe area's top and over
        // the hint shade; and the way down shows every file of the set (at 175 and 200 % they do not fit under the last fact).
        function test_the_focused_stop_is_always_in_view_data() {
            const rows = []
            for (const ui of [1, 1.1, 1.25, 1.5, 1.75, 2])
                for (const files of [2, 5, 6, 9])
                    rows.push({ tag: ui * 100 + " %, " + files + " files", ui: ui, files: files })
            return rows
        }
        function test_the_focused_stop_is_always_in_view(data) {
            hooks.setUiScale(data.ui)
            const names = ["a.m3u", "b.cue", "c.bin", "d.cue", "e.bin", "f.cue", "g.bin", "h.cue", "i.bin"].slice(0, data.files)
            RomsManage.mockPut([{ id: gamma, title: "Gamma Saga", members: filesOf(names) }])
            const app = gameApp(gamma, "Gamma Saga")
            const viewport = child(app, "gameViewport")
            const shade = child(app, "hintShade").y + 0.5
            const inView = item => item.mapToItem(app, 0, 0).y >= app.marginY && item.mapToItem(app, 0, item.height).y <= shade
            const seen = []
            const filesSeen = {}
            for (let step = 0; step < 9; ++step) {
                press(Qt.Key_Down)
                if (seen.includes(app.Window.activeFocusItem.objectName))
                    break
                seen.push(app.Window.activeFocusItem.objectName)
                tryVerify(() => settled(viewport))
                verify(inView(app.Window.activeFocusItem), seen[step])
                for (let i = 0; i < Math.min(6, data.files); ++i)
                    filesSeen[i] = filesSeen[i] || inView(child(app, "gameMember_" + i))
            }
            verify(seen.includes("gameFact_fingerprint"), seen.join(", "))
            for (let i = 0; i < Math.min(6, data.files); ++i)
                verify(filesSeen[i], "file " + i + " of " + data.files + ": " + seen.join(", "))
        }

        // A set that fits is only listed; at 200 % the block takes the focus and A shows the names, whole.
        function test_the_files_are_a_stop_where_they_do_not_fit() {
            RomsManage.mockPut([{ id: gamma, title: "Gamma Saga", members: filesOf(["a.m3u", "b.cue", "c.bin", "d.cue", "e.bin", "f.cue"]) }])
            const app = gameApp(gamma, "Gamma Saga")
            const files = child(app, "gameFilesBlock")
            verify(!files.enabled)
            hooks.setUiScale(2)
            tryVerify(() => files.enabled)
            verify(!child(app, "gameFilesMore").visible, "nothing is left out")
            files.forceActiveFocus()
            press(Qt.Key_Return)
            tryVerify(() => child(app, "gameFilesSheet").shown)
            press(Qt.Key_Escape)
            tryVerify(() => files.activeFocus)
            hooks.setUiScale(1)
            tryVerify(() => child(app, "gameFact_fingerprint").activeFocus, 2000, "no stop any more: the focus goes to the last fact")
        }

        // The set shrinks to two files while its sheet is open, so the block under it is no stop any more: the sheet keeps the
        // focus and its Back closes it alone; the block cannot take the focus back, so the page's first button has it.
        function test_the_page_changing_under_the_sheet_leaves_it_the_focus() {
            RomsManage.mockPut([{ id: gamma, members: filesOf(["a", "b", "c", "d", "e", "f", "g"]) }])
            const app = gameApp(gamma, "Gamma Saga")
            const files = child(app, "gameFilesBlock")
            tryVerify(() => files.enabled)
            files.forceActiveFocus()
            press(Qt.Key_Return)
            const sheet = child(app, "gameFilesSheet")
            tryVerify(() => sheet.activeFocus)
            RomsManage.mockPut([{ id: gamma, members: filesOf(["a", "b"]) }])
            tryVerify(() => !files.enabled)
            passCallLater()
            verify(sheet.activeFocus, "the open sheet keeps the focus")
            press(Qt.Key_Escape)
            verify(!sheet.shown)
            compare(app.stack.length, 2, "Back closed the sheet, not the page")
            tryVerify(() => child(app, "gamePlay").activeFocus, 2000, "the block is gone: the focus goes to the page's first button")
        }

        // At 200 % quick presses end on the files, and the focus stays there, also when the language changes.
        function test_the_files_keep_the_focus() {
            hooks.setUiScale(2)
            RomsManage.mockPut([{ id: gamma, title: "Gamma Saga", members: filesOf(["a.m3u", "b.cue", "c.bin", "d.cue", "e.bin", "f.cue"]) }])
            const app = gameApp(gamma, "Gamma Saga")
            for (let i = 0; i < 8; ++i)
                press(Qt.Key_Down)
            const files = child(app, "gameFilesBlock")
            verify(files.activeFocus)
            const viewport = child(app, "gameViewport")
            tryVerify(() => settled(viewport))
            verify(files.activeFocus, "and once the page is laid out")
            // Nothing is half cut at the top (04 §5.16): a fact that starts above the safe area has faded out.
            let gone = 0
            for (const key of app.page.factModel) {
                const fact = child(app, "gameFact_" + key)
                const cut = fact.mapToItem(app, 0, 0).y < app.marginY - 0.5
                gone += cut ? 1 : 0
                tryCompare(fact, "opacity", cut ? 0 : 1, 2000, key)
            }
            verify(gone > 0, "some facts are above the safe area")
            hooks.setLanguage("tr")
            tryVerify(() => !isPolishScheduled(viewport.column))
            verify(files.activeFocus, "and in the other language")
        }

        // The fingerprint is whole at every UI size: beside another fact, or in a row of its own.
        function test_the_fingerprint_is_never_cut_data() {
            return [{ tag: "100 %", ui: 1, wide: false }, { tag: "200 %", ui: 2, wide: true }]
        }
        function test_the_fingerprint_is_never_cut(data) {
            hooks.setUiScale(data.ui)
            const app = gameApp(alpha, "Alpha Quest")
            const fact = child(app, "gameFact_fingerprint")
            const region = child(app, "gameFact_region")
            const added = child(app, "gameFact_added")
            verify(!findChild(fact, "value").truncated)
            fuzzyCompare(fact.width, data.wide ? child(app, "gameDetails").width : region.width, 0.5)
            const places = ["file", "match", "size", "region", "added", "fingerprint"].map(k => child(app, "gameFact_" + k))
            for (const a of places)
                for (const b of places)
                    verify(a === b || a.y !== b.y || a.x + a.width <= b.x || b.x + b.width <= a.x, a.objectName + " over " + b.objectName)
            region.forceActiveFocus()
            press(Qt.Key_Down)
            verify(data.wide ? added.activeFocus : fact.activeFocus)
            press(Qt.Key_Down)
            verify(fact.activeFocus, "Down ends on the last row")
            press(Qt.Key_Up)
            verify(data.wide ? added.activeFocus : region.activeFocus)
        }

        // The focused tab bar over the title or a badge: those fade out, by where they really stand; Down brings them back.
        function test_the_focused_bar_never_lies_on_words_data() {
            const rows = []
            for (const ui of [1, 1.1, 1.25, 1.5, 1.75, 2])
                for (const badge of [false, true])
                    rows.push({ tag: ui * 100 + " %" + (badge ? ", a badge" : ""), ui: ui, badge: badge })
            return rows
        }
        function test_the_focused_bar_never_lies_on_words(data) {
            hooks.setUiScale(data.ui)
            RomsManage.mockPut([{ id: gamma, title: "Gamma Saga", available: !data.badge, missing: data.badge ? ["Gamma Saga (Disc 2).bin"] : [] }])
            const app = gameApp(gamma, "Gamma Saga")
            const header = child(app, "gameHeader")
            const title = child(app, "gameHeaderTitleBox")
            const bar = child(app, "tabBar")
            for (const part of ["gameHeaderLines", "gameHeaderStatus", "gameHeaderBadges", "gameHeaderButtonRow"])
                tryVerify(() => !isPolishScheduled(child(app, part)), 2000, part + " has placed its items")
            const at = [header.textTop, header.coverTop, header.coverBottom]
            compare(title.opacity, 1)
            const badges = child(app, "gameHeaderBadges")
            const barBottom = bar.mapToItem(app, 0, bar.height).y
            const barRight = bar.mapToItem(app, bar.width, 0).x
            const under = item => item.visible && item.mapToItem(app, 0, 0).y < barBottom && item.mapToItem(app, 0, 0).x < barRight
            const covered = under(title) || under(badges)
            press(Qt.Key_Up)
            verify(bar.activeFocus)
            tryCompare(title, "opacity", covered ? 0 : 1)
            compare(header.titleCovered, covered)
            if (data.ui === 1 || data.ui === 2)
                compare(covered, data.ui === 2)
            compare([header.textTop, header.coverTop, header.coverBottom], at)
            verify(!under(header.actionItems()[0]))
            press(Qt.Key_Down)
            verify(child(app, "gamePlay").activeFocus)
            tryCompare(title, "opacity", 1)
        }

        // The size in the header is the one of its row, in the language of the moment (a single file has no other word there).
        function test_the_header_follows_the_language() {
            const app = gameApp(dump, "Pale Ghost")
            const line = child(app, "gameHeader").factsLabel
            verify(line.text.endsWith("24.6 kB"), line.text)
            hooks.setLanguage("tr")
            verify(line.text.endsWith("24,6 kB"), line.text)
        }

        // The cover and the artwork behind the page are one picture: the door is asked for it at most once.
        function test_the_cover_is_fetched_once_for_header_and_artwork() {
            RomsManage.mockPut([{ id: gamma, title: "Gamma Saga", art: "onefetch" }])
            RomsManage.mockArt(gamma, "600x900")
            const before = RomsManage.mockArtState().calls.length
            const app = gameApp(gamma, "Gamma Saga")
            tryVerify(() => child(app.page, "gameHeaderCover").pictureShown && child(app, "gameArtwork").presence === 1, 5000)
            compare(RomsManage.mockArtState().calls.length - before, 1)
        }

        // The latest two lines show: a profile that is no admin still reads why Play is dimmed and what was refused last.
        function test_the_reasons_come_before_what_is_always_so() {
            RomsManage.mockPut([{ id: gamma, available: false, missing: ["Gamma Saga (Disc 2).bin"] }])
            const app = gameApp(gamma, "Gamma Saga")
            app.page.settings.notAdmin = true
            verify(shownIn(app.page, "gameAdminOnly") && shownIn(app.page, "gameMissing"))
            app.page.deleting.problem = "busy"
            verify(shownIn(app.page, "gameMissing") && shownIn(app.page, "gameRefusal"))
            verify(!shownIn(app.page, "gameAdminOnly"))
        }

        // ---- the entry changes ----------------------------------------------------------------------

        // EntriesChanged that names this entry: the page reads it again (one call) and shows the new facts; the focus stays on
        // the button it was on. The set turning unavailable and a member going both show without a rebuild of the buttons.
        function test_a_changed_entry_updates_the_page_and_keeps_the_focus() {
            const app = gameApp(gamma, "Gamma Saga")
            const page = app.page
            child(page, "gameFix").forceActiveFocus()
            const before = entriesSpy.count
            RomsManage.mockPut([{ id: gamma, available: false, missing: ["Gamma Saga (Disc 2).bin"] }])
            tryVerify(() => shownIn(page, "gameUnavailable"), 2000, "the badge came")
            compare(textOf(page, "gameMissing"), "Can't play: Gamma Saga (Disc 2).bin is missing.")
            verify(child(page, "gameFix").activeFocus, "the focus stayed on Fix match")
            RomsManage.mockPut([{ id: gamma, available: true, missing: [], members: filesOf(["a.m3u", "b.cue", "c.bin", "d.bin"]) }])
            tryVerify(() => !shownIn(page, "gameUnavailable"), 2000, "the badge went")
            tryCompare(child(page, "gameFact_files"), "value", "4")
            verify(!child(page, "gamePlay").dimmed, "Play is alive again")
            verify(child(page, "gameFix").activeFocus)
            compare(entriesSpy.count - before, 2, "one read for each change, none for a member")
        }

        // An entry that is not named is left alone; a change that is "list again" (all three lists empty) reads again.
        function test_other_entries_do_not_cost_a_read() {
            const app = gameApp(gamma, "Gamma Saga")
            const before = entriesSpy.count
            RomsManage.mockPut([{ id: alpha, title: "Alpha Quest 2" }])
            wait(80)
            compare(entriesSpy.count, before, "another entry's change costs nothing")
            verify(RomsManage.mockFire("entries-changed", { added: [], removed: [], changed: [] }))
            tryCompare(entriesSpy, "count", before + 1)
        }

        // A title that changes is the page's title.
        function test_the_title_follows_the_record() {
            const app = gameApp(alpha, "Alpha Quest")
            RomsManage.mockPut([{ id: alpha, title: "Alpha Quest Deluxe" }])
            tryCompare(app.page, "title", "Alpha Quest Deluxe")
            compare(child(app.page, "gameHeader").titleLabel.text, "Alpha Quest Deluxe")
        }

        // The entry goes while the page is open: the frame takes the page away.
        function test_the_entry_going_takes_the_page_away() {
            const app = gameApp(gamma, "Gamma Saga")
            RomsManage.mockRemove([gamma])
            tryVerify(() => app.stack.length === 1, 2000)
            tryVerify(() => child(app, "systemsGrid").activeFocus, 2000, "the focus is on the Systems tab")
        }

        // The door answers with no record for the id: the entry is gone as well.
        function test_an_answer_with_no_record_takes_the_page_away() {
            const app = createTemporaryObject(appComponent, host, { width: 1920, height: 1080 })
            tryVerify(() => app.page !== null)
            tryCompare(registerSpy, "count", 1)
            app.push("game", { entryId: idOf(999), title: "Nothing" })
            tryVerify(() => app.stack.length === 1, 2000)
        }

        // ---- the page cannot read -------------------------------------------------------------------

        // The first answer failing is the page's failed state (the status word, Try again focused); Try again reads the game
        // again (one ListEntries) and the page comes up on Play.
        function test_a_failed_first_read_is_the_failed_state_and_try_again_reads_again() {
            const app = createTemporaryObject(appComponent, host, { width: 1920, height: 1080 })
            tryVerify(() => app.page !== null)
            tryCompare(registerSpy, "count", 1)
            RomsManage.mockFail("ListEntries", "failed")
            app.push("game", { entryId: gamma, title: "Gamma Saga" })
            tryCompare(app.page, "condition", "failed")
            compare(child(app.page, "stateSentence").text, "ROM Manager can't load this game.")
            compare(child(app.page, "stateDetail").text, "Details: failed")
            const button = child(app.page, "stateButton")
            tryVerify(() => button.activeFocus, 2000, "Try again has the focus")
            RomsManage.mockFail("ListEntries", "")
            const before = entriesSpy.count
            press(Qt.Key_Return)
            tryCompare(app.page.entry, "loaded", true)
            compare(entriesSpy.count - before, 1, "Try again read the game once")
            tryCompare(app.page, "condition", "ready")
            tryVerify(() => child(app, "gamePlay").activeFocus, 2000, "the page is on Play")
            verify(child(app.page, "gameHeader").factsLabel.text.startsWith("PlayStation"))
        }

        // Try again stays busy until the game's own answer is in, not only the library's (RUY-1645): the button is dimmed and the
        // press asks nothing while ListEntries is open.
        function test_try_again_stays_busy_until_the_game_answers() {
            const app = createTemporaryObject(appComponent, host, { width: 1920, height: 1080 })
            tryVerify(() => app.page !== null)
            tryCompare(registerSpy, "count", 1)
            RomsManage.mockFail("ListEntries", "failed")
            app.push("game", { entryId: gamma, title: "Gamma Saga" })
            tryCompare(app.page, "condition", "failed")
            const page = app.page
            const button = child(page, "stateButton")
            tryVerify(() => button.activeFocus && !button.dimmed && !page.inFlight)
            RomsManage.mockHold("ListEntries", true)
            RomsManage.mockFail("ListEntries", "")
            press(Qt.Key_Return)
            tryVerify(() => page.entry.call !== 0)
            tryVerify(() => !page.library.reloading, 2000, "the library has answered")
            verify(page.retrying, "still busy: the game has not answered")
            verify(button.dimmed)
            const open = page.entry.call
            press(Qt.Key_Return)
            compare(page.entry.call, open, "a press while busy asks nothing")
            RomsManage.mockHold("ListEntries", false)
            tryCompare(page.entry, "loaded", true)
            tryCompare(page, "condition", "ready")
            tryVerify(() => !page.retrying, 2000, "the busy state settles with the last answer")
        }

        // A read refused after the game was shown keeps what is shown (04: only the first answer is the failed state) and
        // says so as a caption; the next good answer takes the caption away.
        function test_a_refused_re_read_keeps_the_game_and_says_so() {
            const app = gameApp(gamma, "Gamma Saga")
            const page = app.page
            RomsManage.mockFail("ListEntries", "busy")
            RomsManage.mockPut([{ id: gamma, title: "Gamma Saga 2" }])
            tryCompare(page.entry, "status", "busy")
            compare(page.condition, "ready", "the page does not turn into the failed state")
            compare(page.title, "Gamma Saga", "the record that was read stays")
            verify(child(page, "gamePlay").activeFocus, "the focus stays")
            compare(textOf(page, "gameRefusal"), "This page may be out of date. Open the game again to update it.")
            compare(child(page, "gameRefusal").color, Theme.errorText)
            hooks.setLanguage("tr")
            tryCompare(child(page, "gameRefusal"), "text", "Bu sayfa güncel olmayabilir. Güncellemek için oyunu yeniden açın.")
            RomsManage.mockFail("ListEntries", "")
            RomsManage.mockPut([{ id: gamma, title: "Gamma Saga 3" }])
            tryCompare(page, "title", "Gamma Saga 3")
            verify(!shownIn(page, "gameRefusal"), "the caption went with the good answer")
        }

        // A refused read of a game already shown is read again by itself, without an EntriesChanged (RUY-1627).
        function test_a_refused_re_read_recovers_by_itself() {
            const app = gameApp(gamma, "Gamma Saga")
            const entry = app.page.entry
            entry.retryAfterMs = 100
            RomsManage.mockFail("ListEntries", "busy")
            entry.reload()
            tryCompare(entry, "status", "busy")
            RomsManage.mockFail("ListEntries", "")
            tryCompare(entry, "status", "ok")
            verify(!shownIn(app.page, "gameRefusal"), "the caption went")
            verify(child(app.page, "gamePlay").activeFocus)
        }

        // A stale page is read again when the player comes back to the app: its window is active again (RUY-1627).
        function test_a_stale_page_is_read_again_when_the_app_is_back() {
            const app = gameApp(gamma, "Gamma Saga")
            const page = app.page
            const entry = page.entry
            entry.retryAfterMs = 100000                // the automatic read is not what this test is about
            const other = createTemporaryObject(otherWindowComponent, host)
            other.requestActivate()
            tryVerify(() => !page.Window.active, 2000, "another window is the active one")
            RomsManage.mockFail("ListEntries", "busy")
            entry.reload()
            tryCompare(entry, "status", "busy")
            RomsManage.mockFail("ListEntries", "")
            other.close()
            host.Window.window.requestActivate()
            tryCompare(entry, "status", "ok", 2000, "read again on the way back")
        }

        // One automatic read for a refusal, no loop; showing the page again reads once more. "not-allowed" is not read
        // again by itself: no wait mends it.
        function test_a_refused_re_read_is_tried_once() {
            const app = gameApp(gamma, "Gamma Saga")
            const page = app.page
            const entry = page.entry
            const answers = spyOn(RomsManage, "listEntriesFinished")
            entry.retryAfterMs = 20
            RomsManage.mockFail("ListEntries", "busy")
            entry.reload()
            tryCompare(answers, "count", 2)
            wait(200)                                  // ten times the wait: nothing more comes
            compare(answers.count, 2, "one automatic read")
            verify(shownIn(page, "gameRefusal"))
            RomsManage.mockFail("ListEntries", "")
            page.visible = false
            page.visible = true
            tryCompare(entry, "status", "ok")
            compare(answers.count, 3)

            answers.clear()
            RomsManage.mockFail("ListEntries", "not-allowed")
            entry.reload()
            tryCompare(answers, "count", 1)
            wait(200)
            compare(answers.count, 1)
        }

        // Only the newest call counts (RomEntry): an answer for a call that is not the page's (the Systems grid's, a system
        // page's) and a late answer of an older call of the page's own never replace its record or its status.
        function test_only_the_newest_read_counts() {
            const app = gameApp(gamma, "Gamma Saga")
            const entry = app.page.entry
            const stale = Object.assign({}, entry.record, { title: "Stale" })
            RomsManage.listEntriesFinished(entry.call + 500, "ok", [stale])
            compare(entry.record.title, "Gamma Saga", "another call's answer is not the page's")
            RomsManage.listEntriesFinished(entry.call + 500, "failed", [])
            compare(entry.status, "ok", "nor is its status")
            verify(entry.loaded && !entry.gone)
            entry.reload()
            const older = entry.call
            entry.reload()
            verify(entry.call !== older)
            RomsManage.listEntriesFinished(older, "ok", [stale])
            compare(entry.record.title, "Gamma Saga", "a late answer of an older call is dropped")
            RomsManage.listEntriesFinished(older, "ok", [])
            verify(!entry.gone, "and so is its empty answer")
            tryCompare(entry, "call", 0)
            compare(entry.record.title, "Gamma Saga")
        }

        // The set drops to one file while a fact of it has the focus: the rows are other ones, the focus goes to the one that
        // stands in its place (the same index), and the keys still move it.
        function test_a_fact_that_goes_hands_its_focus_to_a_row_that_stays() {
            const app = gameApp(gamma, "Gamma Saga")
            const page = app.page
            tryCompare(child(page, "gameFact_files"), "value", "5")
            child(page, "gameFact_files").forceActiveFocus()
            compare(page.factFocus, 2)
            RomsManage.mockPut([{ id: gamma, discs: 1, members: filesOf(["Gamma Saga.bin"]) }])
            tryVerify(() => findChild(page, "gameFact_files") === null && findChild(page, "gameFact_file") !== null, 2000, "the rows are other ones")
            tryVerify(() => child(page, "gameFact_match").activeFocus, 2000, "the focus is on the row at its index")
            compare(page.factFocus, 2)
            press(Qt.Key_Down)
            verify(child(page, "gameFact_region").activeFocus, "the keys move it on")
            press(Qt.Key_Up)
            press(Qt.Key_Up)
            press(Qt.Key_Up)
            verify(child(page, "gameDelete").activeFocus || child(page, "gameFix").activeFocus || child(page, "gamePlay").activeFocus, "and back to the buttons")
        }

        // ---- a profile that is no admin -------------------------------------------------------------

        // Fix match… and Delete… are dimmed and still stops, say why in a line, and A on them is blocked: no call, no request.
        function test_a_non_admin_cannot_fix_or_delete() {
            const app = gameApp(gamma, "Gamma Saga")
            const page = app.page
            verify(!child(page, "gameFix").dimmed, "an admin's buttons are alive")
            verify(!shownIn(page, "gameAdminOnly"))
            page.settings.notAdmin = true
            verify(child(page, "gameFix").dimmed && child(page, "gameDelete").dimmed, "dimmed")
            compare(textOf(page, "gameAdminOnly"), "Only an admin can fix a match or delete a game.")
            const blocked = spyOn(child(page, "gameHeader"), "actionBlocked")
            candidatesSpy.clear()
            child(page, "gameFix").forceActiveFocus()
            verify(child(page, "gameFix").activeFocus, "a dimmed Fix match… keeps the focus")
            press(Qt.Key_Return)
            press(Qt.Key_Right)
            verify(child(page, "gameDelete").activeFocus, "so does the next one")
            press(Qt.Key_Return)
            compare(blocked.count, 2)
            compare(blocked.signalArguments.map(a => a[0]).join(), "fix,delete")
            wait(50)
            verify(page.fixSheet === null || !page.fixSheet.shown, "a non-admin never reaches the sheet")
            compare(candidatesSpy.count, 0, "and nothing asked the door for candidates")
            compare(deleteSpy.count, 0, "Delete asked the door for nothing")
            compare(RomsManage.mockOpenRequest(), "")
            compare(fixSpy.count, 0)
            hooks.setLanguage("tr")
            compare(textOf(page, "gameAdminOnly"), "Eşleşmeyi düzeltmeyi ya da oyunu silmeyi yalnızca bir yönetici yapabilir.")
        }

        // The door is the gate: a Delete the door refuses with not-allowed teaches the app the profile is no admin; the
        // refusal is the caption, and the line that says the same stays away.
        function test_the_door_refusing_delete_dims_the_buttons() {
            RomsManage.mockRole("standard")
            const app = gameApp(gamma, "Gamma Saga")
            const page = app.page
            verify(!child(page, "gameDelete").dimmed, "the app does not know yet")
            child(page, "gameDelete").forceActiveFocus()
            press(Qt.Key_Return)
            tryCompare(page, "refusal", "not-allowed")
            verify(page.settings.notAdmin)
            verify(child(page, "gameFix").dimmed && child(page, "gameDelete").dimmed)
            compare(textOf(page, "gameRefusal"), "Only an admin can fix a match or delete a game.")
            compare(child(page, "gameRefusal").color, Theme.errorText)
            verify(!shownIn(page, "gameAdminOnly"), "the same sentence is not said twice")
            verify(child(page, "gameDelete").activeFocus, "the focus stays")
        }

        // ---- Fix match (RM-2b, RUY-1614) -------------------------------------------------------------

        // The app with the Fix match sheet open on `id`: the first answer in, the focus where the sheet puts it.
        // The app of the last fixApp.
        property var fixHost: null

        function fixApp(id, w, h) {
            const app = gameApp(id, "Game", w, h)
            fixHost = app
            candidatesSpy.clear()
            child(app.page, "gameFix").forceActiveFocus()
            press(Qt.Key_Return)
            const sheet = child(app, "gameFixSheet")
            tryVerify(() => sheet.shown, 2000, "the sheet opens")
            tryCompare(sheet, "opacity", 1, 2000, "and has faded in (a text under a sheet at 0 is not visible)")
            if (sheet.mode === "match")
                tryCompare(sheet, "candidatesCall", 0, 2000, "the candidates came (or were refused)")
            return sheet
        }

        function rowOf(sheet, kind, text) {
            const at = sheet.rows.findIndex(r => r.kind === kind && (text === undefined || (r.c && r.c.title === text) || r.name === text))
            verify(at >= 0, kind + " " + (text ?? "") + " is a row")
            return child(sheet, "fixRow_" + at)
        }

        // The row of the system `name` in the sheet's picker, with the focus: the first one (under "On this console" when it
        // holds games).
        function systemRow(sheet, name) {
            const at = sheet.systemList.rows.findIndex(r => r.name === name)
            verify(at >= 0, name + " is a row")
            sheet.systemList.focusRow(at)
            const row = child(sheet, "systemRow_" + at)
            verify(row.activeFocus)
            return row
        }

        function systemNames(sheet) {
            return sheet.systemList.rows.map(r => (r.head !== "" ? "[" + r.head + "] " : "") + r.name)
        }

        // The text of a typed word on the on-screen keyboard's physical keys, then Done.
        function typeWord(word, done) {
            for (const ch of word)
                keyClick(ch)
            if (done !== false)
                press(Qt.Key_Return)
        }

        // Fix match… opens the sheet over the page: Search by title, the candidates with the current match marked and the focus
        // on the first, Choose another system…, Use my own title…; one Candidates call; Back closes it onto the button.
        function test_fix_match_lists_the_candidates() {
            const app = gameApp(alpha, "Alpha Quest")
            const page = app.page
            candidatesSpy.clear()
            child(page, "gameFix").forceActiveFocus()
            press(Qt.Key_Return)
            const sheet = child(app, "gameFixSheet")
            tryVerify(() => sheet.shown, 2000)
            tryCompare(candidatesSpy, "count", 1)
            compare(candidatesSpy.signalArguments[0][1], "ok")
            compare(sheet.query, "")
            compare(sheet.rows.map(r => r.kind).join(), "search,candidate,candidate,system,title")
            compare(child(sheet, "fixTitle").text, "Fix match")
            compare(child(sheet, "fixFile").text, "Alpha Quest (Europe).nes")
            compare(child(sheet, "fixRow_0").label, "Search by title")
            compare(child(sheet, "fixRow_0").detail, "Type part of the game's name")
            compare(child(sheet, "fixRow_1").label, "Alpha Quest")
            compare(child(sheet, "fixRow_1").detail, "Europe · Nintendo Entertainment System")
            verify(child(sheet, "fixRow_1").current, "the entry's own match is marked")
            verify(!child(sheet, "fixRow_2").current, "another is not")
            compare(child(sheet, "fixRow_3").label, "Choose another system…")
            compare(child(sheet, "fixRow_4").label, "Use my own title…")
            tryVerify(() => child(sheet, "fixRow_1").activeFocus, 2000, "the focus opens on the first candidate")
            compare(hintTexts(app).join(), "Select,Close")
            press(Qt.Key_Down)
            verify(child(sheet, "fixRow_2").activeFocus)
            press(Qt.Key_Up)
            press(Qt.Key_Up)
            verify(child(sheet, "fixRow_0").activeFocus)
            press(Qt.Key_Up)
            verify(child(sheet, "fixRow_0").activeFocus, "Up at the top does nothing")
            for (let i = 0; i < 6; ++i)
                press(Qt.Key_Down)
            verify(child(sheet, "fixRow_4").activeFocus, "Down at the last row does nothing")
            press(Qt.Key_Escape)
            tryVerify(() => !sheet.shown, 2000)
            verify(child(page, "gameFix").activeFocus, "Back leaves the focus on Fix match…")
            compare(app.stack.length, 2, "and the page stays")
            compare(fixSpy.count, 0)
        }

        // Turkish copy of the sheet.
        function test_the_sheet_speaks_turkish() {
            hooks.setLanguage("tr")
            const sheet = fixApp(alpha)
            compare(child(sheet, "fixTitle").text, "Eşleştir")
            compare(child(sheet, "fixRow_0").label, "Başlığa göre ara")
            compare(child(sheet, "fixRow_0").detail, "Oyunun adının bir kısmını yazın")
            compare(child(sheet, "fixRow_3").label, "Başka bir sistem seç…")
            compare(child(sheet, "fixRow_4").label, "Kendi başlığımı kullan…")
        }

        // Search by title: Accept opens the platform's text entry, Done asks Candidates for what was typed and the list shows it,
        // the value of the row is the query. A held A opens the entry once and types nothing.
        function test_search_by_title_asks_for_the_typed_query() {
            const sheet = fixApp(alpha)
            tryCompare(candidatesSpy, "count", 1)
            child(sheet, "fixRow_0").forceActiveFocus()
            keySender.hold(host.Window.window, Qt.Key_Return, 6)
            tryVerify(() => sheet.entry.shown, 2000, "Accept opens the text entry")
            wait(50)
            compare(sheet.entry.text, "", "the repeats of a held A typed nothing")
            compare(sheet.entry.title, "Search by title")
            compare(hintTexts(fixHost).join(), "Type,Cancel,Done", "the hint bar says what the keyboard does")
            typeWord("delta")
            tryCompare(candidatesSpy, "count", 2)
            compare(sheet.query, "delta")
            tryVerify(() => sheet.rows.map(r => r.kind).join() === "search,candidate,system,title")
            compare(child(sheet, "fixRow_1").label, "Delta Dungeon")
            compare(child(sheet, "fixRow_0").value, "delta")
            tryVerify(() => child(sheet, "fixRow_1").activeFocus, 2000, "the focus is on the first candidate again")
            verify(!child(sheet, "fixRow_1").current, "it is not the entry's own match")
            compare(fixSpy.count, 0, "searching changes nothing")
        }

        // Back in an empty text entry cancels it and returns to the Search row.
        function test_cancelling_the_text_entry_returns_to_its_row() {
            const sheet = fixApp(alpha)
            tryCompare(candidatesSpy, "count", 1)
            child(sheet, "fixRow_0").forceActiveFocus()
            press(Qt.Key_Return)
            tryVerify(() => sheet.entry.shown)
            press(Qt.Key_Escape)
            tryVerify(() => !sheet.entry.shown)
            verify(child(sheet, "fixRow_0").activeFocus)
            verify(sheet.shown, "the sheet stays")
            wait(30)
            compare(candidatesSpy.count, 1, "nothing was asked")
        }

        // A candidate sends FixMatch with the match and nothing else; ok closes the sheet and the page shows the new match.
        function test_a_candidate_sends_only_its_match() {
            const sheet = fixApp(alpha)
            tryCompare(candidatesSpy, "count", 1)
            const second = rowOf(sheet, "candidate", "Alpha Quest II")
            second.forceActiveFocus()
            press(Qt.Key_Return)
            tryCompare(fixSpy, "count", 1)
            compare(fixSpy.signalArguments[0][1], "ok")
            compare(JSON.stringify(sheet.lastFix), JSON.stringify({ match: "f".repeat(40) }), "exactly one key: match")
            tryVerify(() => !sheet.shown, 2000, "ok closes the sheet")
            tryCompare(child(fixHost, "gameFact_match"), "value", "Alpha Quest II", 2000, "the page read the entry again")
            compare(fixHost.page.title, "Alpha Quest II")
        }

        // Use my own title…: the entry opens on the entry's title, Done sends {title} alone.
        function test_my_own_title_sends_only_a_title() {
            const sheet = fixApp(alpha)
            tryCompare(candidatesSpy, "count", 1)
            rowOf(sheet, "title").forceActiveFocus()
            press(Qt.Key_Return)
            tryVerify(() => sheet.entry.shown)
            compare(sheet.entry.title, "Your own title")
            compare(sheet.entry.text, "Alpha Quest", "it starts from the entry's title")
            for (let i = 0; i < 11; ++i)
                press(Qt.Key_Backspace)
            compare(sheet.entry.text, "")
            typeWord("Mine")
            tryCompare(fixSpy, "count", 1)
            compare(fixSpy.signalArguments[0][1], "ok")
            compare(JSON.stringify(sheet.lastFix), JSON.stringify({ title: "Mine" }), "exactly one key: title")
            tryVerify(() => !sheet.shown, 2000)
            tryCompare(child(fixHost, "gameFact_match"), "value", "Mine", 2000)
        }

        // Choose another system…: the two groups (RUY-1872), the entry's own system marked in both; the focus opens on the first
        // row, since none was chosen yet on this visit; a pick sends {system} alone.
        function test_the_system_picker_sends_only_a_system() {
            const sheet = fixApp(alpha)
            tryCompare(candidatesSpy, "count", 1)
            rowOf(sheet, "system").forceActiveFocus()
            press(Qt.Key_Return)
            tryCompare(sheet, "mode", "system")
            compare(systemNames(sheet), ["[On this console] Nintendo Entertainment System", "Mega Drive", "PlayStation",
                                         "[All systems] Mega Drive", "Nintendo Entertainment System", "PlayStation"])
            compare(child(sheet, "fixTitle").text, "Which system is it?")
            verify(!child(sheet, "fixSub").visible, "an entry that has a system is not told it has none")
            compare(child(sheet, "systemRow_0").label, "Nintendo Entertainment System")
            verify(child(sheet, "systemRow_0").current, "the entry's own system is marked")
            verify(!child(sheet, "systemRow_1").current)
            tryVerify(() => child(sheet, "systemRow_0").activeFocus, 2000, "the focus opens on the first row")
            systemRow(sheet, "Mega Drive")
            press(Qt.Key_Return)
            tryCompare(setSystemSpy, "count", 1)
            compare(setSystemSpy.signalArguments[0][1], "ok")
            compare(setSystemSpy.signalArguments[0][2].length, 0, "nothing kept")
            compare(fixSpy.count, 0, "one call: SetSystem")
            compare(JSON.stringify(sheet.lastFix), JSON.stringify({ system: "megadrive" }))
            tryVerify(() => !sheet.shown, 2000)
        }

        // An entry with no system: the sheet is the picker with its reason, and nothing was asked for candidates.
        function test_an_entry_with_no_system_asks_which_one() {
            const mystery = "e5000000000000000000000000000005"
            const sheet = fixApp(mystery)
            compare(sheet.mode, "system")
            compare(child(sheet, "fixTitle").text, "Which system is it?")
            verify(child(sheet, "fixSub").visible)
            compare(child(sheet, "fixSub").text, "This file has no system yet. Pick the one it belongs to.")
            compare(sheet.systemList.count, 6)
            tryVerify(() => child(sheet, "systemRow_0").activeFocus, 2000, "the focus opens on the first system")
            wait(30)
            compare(candidatesSpy.count, 0, "no candidates without a system")
            hooks.setLanguage("tr")
            compare(child(sheet, "fixTitle").text, "Hangi sistem?")
            compare(child(sheet, "fixSub").text, "Bu dosyanın henüz sistemi yok. Ait olduğunu seçin.")
            systemRow(sheet, "PlayStation")
            press(Qt.Key_Return)
            tryCompare(setSystemSpy, "count", 1)
            compare(setSystemSpy.signalArguments[0][1], "ok")
            compare(setSystemSpy.signalArguments[0][2].length, 0, "nothing kept")
            compare(fixSpy.count, 0, "one call: SetSystem")
            compare(JSON.stringify(sheet.lastFix), JSON.stringify({ system: "psx" }))
            tryVerify(() => !sheet.shown, 2000)
        }

        // ADR-048 A36: SetSystem answers ok and names an entry it did not file: the sheet stays open with that reason. A copy of a
        // game the system has names that game, its title cut at 30 characters (RUY-2086).
        function test_a_system_that_kept_the_entry_is_a_refusal() {
            const copy = "b".repeat(32)
            const alphas = [{ name: "copy.nes", size: 40976, hashes: { sha1: "a".repeat(40) } }]
            RomsManage.mockPut([{ id: copy, title: "Copy", system: "", members: alphas }])
            RomsManage.mockPut([{ id: alpha, title: "Ironbark Knights: The Long Winter" }])
            const sheet = fixApp(copy)
            systemRow(sheet, "Nintendo Entertainment System")
            press(Qt.Key_Return)
            tryCompare(setSystemSpy, "count", 1)
            compare(setSystemSpy.signalArguments[0][2][0].reason, "duplicate")
            compare(sheet.problem, "duplicate")
            verify(sheet.shown)
            const caption = child(sheet, "fixCaption")
            verify(caption.visible)
            compare(caption.color, Theme.errorText)
            compare(caption.text, "You already have this game: “Ironbark Knights: The Long Wi…”.")
            hooks.setLanguage("tr")
            compare(caption.text, "Bu oyun sizde zaten var: “Ironbark Knights: The Long Wi…”.")
            hooks.setLanguage("en")
            RomsManage.mockKeep([copy])
            systemRow(sheet, "Mega Drive")
            press(Qt.Key_Return)
            tryCompare(sheet, "problem", "failed")
            compare(caption.text, "Something went wrong. Try again.")
            RomsManage.mockKeep([])
            RomsManage.mockFail("SetSystem", "busy")
            press(Qt.Key_Return)
            tryCompare(sheet, "problem", "busy")
            RomsManage.mockFail("SetSystem", "")
            systemRow(sheet, "PlayStation")
            press(Qt.Key_Return)
            tryVerify(() => !sheet.shown, 2000, "another system files it")
            // The picker opens on the system chosen last on this visit to the app.
            tryVerify(() => fixHost.page.record.system === "psx")
            child(fixHost.page, "gameFix").forceActiveFocus()
            press(Qt.Key_Return)
            tryCompare(sheet, "candidatesCall", 0)
            rowOf(sheet, "system").forceActiveFocus()
            press(Qt.Key_Return)
            tryVerify(() => sheet.systemList.rows[sheet.systemList.currentIndex].name === "PlayStation")
        }

        // The image's table in the systems file's order (a part of it, the first of each group): [id, name], the ids of the mock's three first.
        readonly property var systemTable: [
            ["nes", "Nintendo Entertainment System"], ["snes", "Super Nintendo Entertainment System"], ["n64", "Nintendo 64"],
            ["gb", "Game Boy"], ["gbc", "Game Boy Color"], ["gba", "Game Boy Advance"], ["nds", "Nintendo DS"],
            ["mastersystem", "Sega Master System"], ["megadrive", "Sega Mega Drive / Genesis"], ["gamegear", "Sega Game Gear"],
            ["saturn", "Sega Saturn"], ["dreamcast", "Sega Dreamcast"], ["psx", "PlayStation"], ["ps2", "PlayStation 2"],
            ["psp", "PlayStation Portable"], ["pcengine", "PC Engine / TurboGrafx-16"], ["atari2600", "Atari 2600"],
            ["chip8", "CHIP-8"], ["fds", "Famicom Disk System"], ["satellaview", "Satellaview (BS-X)"], ["sufami", "Sufami Turbo"],
            ["n64dd", "Nintendo 64DD"], ["virtualboy", "Virtual Boy"], ["pokemini", "Pokemon Mini"], ["dsi", "Nintendo DSi"],
            ["ereader", "e-Reader"], ["gamecube", "Nintendo GameCube"], ["wii", "Nintendo Wii"], ["wiiu", "Nintendo Wii U"],
            ["n3ds", "Nintendo 3DS"], ["switch", "Nintendo Switch"], ["sg1000", "Sega SG-1000"], ["sega32x", "Sega 32X"],
            ["segacd", "Sega CD / Mega-CD"], ["segapico", "Sega Pico"], ["beena", "Sega Beena"], ["naomi", "Sega NAOMI (discs)"],
            ["ps3", "PlayStation 3"], ["ps4", "PlayStation 4"], ["psvita", "PlayStation Vita"], ["xbox", "Xbox"],
            ["xbox360", "Xbox 360"], ["pcenginecd", "PC Engine CD / TurboGrafx-CD"], ["supergrafx", "PC Engine SuperGrafx"],
            ["pcfx", "NEC PC-FX"], ["pc98", "NEC PC-98"], ["neogeo", "Neo Geo AES / MVS (cartridge dumps)"],
            ["neogeocd", "Neo Geo CD"], ["ngp", "Neo Geo Pocket"], ["ngpc", "Neo Geo Pocket Color"], ["atari5200", "Atari 5200"],
            ["atari7800", "Atari 7800"], ["lynx", "Atari Lynx"], ["jaguar", "Atari Jaguar"], ["jaguarcd", "Atari Jaguar CD"],
            ["atarist", "Atari ST"], ["wonderswan", "WonderSwan"], ["wonderswancolor", "WonderSwan Color"],
            ["amiga", "Commodore Amiga"], ["c64", "Commodore 64"], ["vic20", "Commodore VIC-20"], ["cpc", "Amstrad CPC"],
            ["zxspectrum", "Sinclair ZX Spectrum"], ["msx", "MSX"], ["msx2", "MSX2"], ["x68000", "Sharp X68000"],
            ["apple2", "Apple II"], ["colecovision", "ColecoVision"], ["intellivision", "Intellivision"], ["vectrex", "Vectrex"],
            ["threedo", "3DO"], ["cdi", "Philips CD-i"], ["handheld", "Game & Watch and LCD handhelds"]
        ]

        // RUY-1876: the image's table has more than a hundred systems. The picker offers every one of them (a file may belong to a
        // system that holds no game yet), sorted by name whatever the file's order is, scrolls by whole rows with the focus always
        // inside the sheet, and a pick far down still sends exactly one key.
        function test_the_picker_offers_every_system_by_name_and_keeps_its_focus_in_view() {
            const table = systemTable
            verify(table.length >= 60)
            RomsManage.mockSetSystems(table.map(t => ({ id: t[0], name: t[1] })))
            const sheet = fixApp("e5000000000000000000000000000005")      // the entry with no system: the picker opens at once
            compare(sheet.mode, "system")
            const sorted = table.map(t => t[1]).sort((a, b) => a.localeCompare(b))
            const picker = sheet.systemList
            compare(picker.rows.slice(0, 3).map(r => r.name), ["Nintendo Entertainment System", "PlayStation", "Sega Mega Drive / Genesis"], "the systems with games come first")
            compare(picker.count, 3 + table.length, "every system is a row, held or not")
            compare(picker.rows.slice(3).map(r => r.name).join("|"), sorted.join("|"), "by name, not in the file's order")
            tryVerify(() => child(sheet, "systemRow_0").activeFocus, 2000, "the focus opens on the first row")
            const list = child(sheet, "systemList")
            // Down through every row: the focused row is always inside the list's window, the list never jumps back.
            for (let i = 1; i < picker.count; ++i) {
                press(Qt.Key_Down)
                tryCompare(list, "currentIndex", i)
                const item = list.currentItem
                verify(item && item.activeFocus, "row " + i + " has the focus")
                verify(item.y >= list.contentY - 1 && item.y + item.height <= list.contentY + list.height + 1,
                       "row " + i + " is inside the window: y " + item.y + " h " + item.height + " contentY " + list.contentY + " h " + list.height)
            }
            verify(picker.firstRow > 0, "the list scrolled")
            press(Qt.Key_Down)
            compare(list.currentIndex, picker.count - 1, "Down at the last row does nothing")
            for (let i = picker.count - 2; i >= 0; --i) {
                press(Qt.Key_Up)
                tryCompare(list, "currentIndex", i)
                verify(list.currentItem.y >= list.contentY - 1 && list.currentItem.y + list.currentItem.height <= list.contentY + list.height + 1)
            }
            compare(picker.firstRow, 0, "back at the top")
            // A row far down is made when the list scrolls to it (a ListView): walk the focus there with Down.
            const at = picker.rows.findIndex(r => r.id === "sega32x")
            for (let i = 0; i < at; ++i)
                press(Qt.Key_Down)
            tryCompare(list, "currentIndex", at)
            compare(list.currentItem.row.name, "Sega 32X")
            press(Qt.Key_Return)
            tryCompare(setSystemSpy, "count", 1)
            compare(setSystemSpy.signalArguments[0][1], "ok")
            compare(setSystemSpy.signalArguments[0][2].length, 0, "nothing kept")
            compare(fixSpy.count, 0, "one call: SetSystem")
            compare(JSON.stringify(sheet.lastFix), JSON.stringify({ system: "sega32x" }))
            tryVerify(() => !sheet.shown, 2000)
        }

        // No candidate: the message in their place and the focus on Search.
        function test_no_candidates_says_so() {
            const sheet = fixApp(dump)
            tryCompare(sheet, "answered", true)
            compare(sheet.rows.map(r => r.kind).join(), "search,none,system,title")
            compare(child(sheet, "fixRow_1").label, "No game matches that. Try fewer words.")
            verify(!child(sheet, "fixRow_1").enabled, "a message, not a stop")
            tryVerify(() => child(sheet, "fixRow_0").activeFocus, 2000, "the focus is on Search")
            press(Qt.Key_Down)
            verify(child(sheet, "fixRow_2").activeFocus, "Down skips the message")
            press(Qt.Key_Up)
            verify(child(sheet, "fixRow_0").activeFocus, "and so does Up")
            hooks.setLanguage("tr")
            compare(child(sheet, "fixRow_1").label, "Eşleşen oyun yok. Daha az sözcük deneyin.")
        }

        // A search that finds nothing ends in the same state.
        function test_a_search_with_no_match_says_so() {
            const sheet = fixApp(alpha)
            tryCompare(candidatesSpy, "count", 1)
            child(sheet, "fixRow_0").forceActiveFocus()
            press(Qt.Key_Return)
            tryVerify(() => sheet.entry.shown)
            typeWord("zzz")
            tryCompare(candidatesSpy, "count", 2)
            tryVerify(() => sheet.rows.map(r => r.kind).join() === "search,none,system,title")
            tryVerify(() => child(sheet, "fixRow_0").activeFocus)
        }

        // Every refusal of FixMatch is a caption in the sheet, which stays open (never a toast); the next try clears it.
        function test_a_refused_fix_is_a_caption_in_the_sheet() {
            const words = { "busy": "The game library is busy. Try again in a moment.",
                            "failed": "Something went wrong. Try again.",
                            "rate-limited": "Wait a moment, then try again.",
                            "not-allowed": "Only an admin can fix a match or delete a game." }
            for (const status of Object.keys(words)) {
                init()
                RomsManage.mockFail("FixMatch", status)
                const sheet = fixApp(alpha)
                tryCompare(candidatesSpy, "count", 1)
                const second = rowOf(sheet, "candidate", "Alpha Quest II")
                second.forceActiveFocus()
                press(Qt.Key_Return)
                tryCompare(sheet, "problem", status)
                verify(sheet.shown, status + ": the sheet stays open")
                compare(child(sheet, "fixCaption").text, words[status], status)
                verify(child(sheet, "fixCaption").visible)
                compare(child(sheet, "fixCaption").color, Theme.errorText)
                verify(second.activeFocus, "the focus stays on the row")
                compare(fixHost.stack.length, 2, status + ": the page stays")
                // The next try clears it.
                RomsManage.mockFail("FixMatch", "")
                press(Qt.Key_Return)
                tryVerify(() => !sheet.shown, 2000, status + ": the next try goes through")
                compare(sheet.problem, "")
                fixHost.destroy()
                wait(30)
            }
        }

        // not-allowed teaches the app the profile is no admin (Fix match… and Delete… dim behind the sheet).
        function test_a_not_allowed_fix_dims_the_buttons() {
            RomsManage.mockFail("FixMatch", "not-allowed")
            const sheet = fixApp(alpha)
            tryCompare(candidatesSpy, "count", 1)
            rowOf(sheet, "candidate", "Alpha Quest II").forceActiveFocus()
            press(Qt.Key_Return)
            tryCompare(sheet, "problem", "not-allowed")
            tryVerify(() => child(fixHost, "gameFix").dimmed && child(fixHost, "gameDelete").dimmed)
            verify(sheet.shown)
        }

        // not-found: the game is gone: the page leaves to the grid.
        function test_a_not_found_fix_takes_the_page_away() {
            RomsManage.mockFail("FixMatch", "not-found")
            const sheet = fixApp(alpha)
            tryCompare(candidatesSpy, "count", 1)
            rowOf(sheet, "candidate", "Alpha Quest II").forceActiveFocus()
            press(Qt.Key_Return)
            tryVerify(() => fixHost.stack.length === 1, 2000, "back on the grid")
        }

        // Candidates refused: the caption, the rows are the ones that stay (Search, the system and the title rows).
        function test_a_refused_candidates_call_is_a_caption() {
            RomsManage.mockFail("Candidates", "busy")
            const sheet = fixApp(alpha)
            tryCompare(sheet, "problem", "busy")
            compare(child(sheet, "fixCaption").text, "The game library is busy. Try again in a moment.")
            compare(sheet.rows.map(r => r.kind).join(), "search,system,title")
            verify(child(sheet, "fixRow_0").activeFocus)
            verify(sheet.shown)
            RomsManage.mockFail("Candidates", "")
            press(Qt.Key_Return)
            tryVerify(() => sheet.entry.shown)
            typeWord("quest")
            tryCompare(sheet, "problem", "")
            tryVerify(() => sheet.rows.map(r => r.kind).join() === "search,candidate,candidate,system,title")
        }

        // ---- RUY-1634: Back one level, Working..., the empty picker, an empty search --------------------

        // Back on the system list that Choose another system… opened returns to the candidates (the focus on that row, the hint
        // says Back); Back there closes the sheet onto Fix match….
        function test_back_on_the_system_list_returns_to_the_candidates() {
            const sheet = fixApp(alpha)
            tryCompare(candidatesSpy, "count", 1)
            compare(hintTexts(fixHost).join(), "Select,Close")
            rowOf(sheet, "system").forceActiveFocus()
            press(Qt.Key_Return)
            tryCompare(sheet, "mode", "system")
            tryVerify(() => child(sheet, "systemRow_0").activeFocus, 2000, "the focus opens on the first system")
            compare(hintTexts(fixHost).join(), "Select,Jump,Back", "Back goes up, it does not close")
            press(Qt.Key_Escape)
            tryCompare(sheet, "mode", "match")
            verify(sheet.shown, "the sheet stays")
            compare(child(sheet, "fixTitle").text, "Fix match")
            compare(sheet.rows.map(r => r.kind).join(), "search,candidate,candidate,system,title", "the candidates are the ones asked for")
            tryVerify(() => rowOf(sheet, "system").activeFocus, 2000, "the focus is on the row that opened the list")
            compare(candidatesSpy.count, 1, "nothing is asked again")
            compare(hintTexts(fixHost).join(), "Select,Close")
            hooks.setLanguage("tr")
            compare(hintTexts(fixHost).join(), "Seç,Kapat")
            hooks.setLanguage("en")
            press(Qt.Key_Escape)
            tryVerify(() => !sheet.shown, 2000, "Back on the candidates closes")
            verify(child(fixHost.page, "gameFix").activeFocus)
        }

        // An entry with no system has no candidates to return to: Back closes (the hint says Close).
        function test_back_on_the_picker_of_an_entry_with_no_system_closes() {
            const sheet = fixApp("e5000000000000000000000000000005")
            compare(sheet.mode, "system")
            tryVerify(() => child(sheet, "systemRow_0").activeFocus)
            compare(hintTexts(fixHost).join(), "Select,Jump,Close")
            press(Qt.Key_Escape)
            tryVerify(() => !sheet.shown, 2000)
        }

        // A refusal of the system pick is gone when Back returns to the candidates (it was said about the other list).
        function test_back_leaves_a_refusal_of_the_system_list_behind() {
            RomsManage.mockFail("SetSystem", "busy")
            const sheet = fixApp(alpha)
            tryCompare(candidatesSpy, "count", 1)
            rowOf(sheet, "system").forceActiveFocus()
            press(Qt.Key_Return)
            tryCompare(sheet, "mode", "system")
            systemRow(sheet, "Mega Drive")
            press(Qt.Key_Return)
            tryCompare(sheet, "problem", "busy")
            press(Qt.Key_Escape)
            tryCompare(sheet, "mode", "match")
            compare(sheet.problem, "")
            verify(!child(sheet, "fixCaption").visible)
        }

        // The first candidates arrive while the keyboard is up: the row that opened it is made anew, and has the focus again.
        function test_candidates_that_arrive_under_the_keyboard_leave_the_focus_in_the_list() {
            fixApp(alpha)
            press(Qt.Key_Escape)
            RomsManage.mockHold("Candidates", true)
            const sheet = openFixSheet(fixHost)
            tryVerify(() => sheet.list.count === 3 && child(sheet, "fixRow_0").activeFocus, 2000, "Search, before an answer")
            press(Qt.Key_Return)
            tryVerify(() => sheet.entry.shown && sheet.entry.activeFocus)
            RomsManage.mockHold("Candidates", false)
            tryVerify(() => sheet.list.count > 3, 2000, "the answer")
            wait(0)                                    // the sheet settles after the turn, and leaves the keyboard its focus
            verify(sheet.entry.activeFocus)
            press(Qt.Key_Escape)
            verify(!sheet.entry.shown)
            tryVerify(() => child(sheet, "fixRow_0").activeFocus, 2000)
            press(Qt.Key_Down)
            verify(child(sheet, "fixRow_1").activeFocus, "the keys work")
        }

        // While Candidates or FixMatch is open the line under the rows says Working…; it is gone with the answer, and the sheet
        // keeps its height (the line is reserved), so nothing jumps.
        function test_a_call_in_flight_says_working() {
            const sheet = fixApp(alpha)
            tryCompare(candidatesSpy, "count", 1)
            const working = child(sheet, "fixWorking")
            const panel = child(sheet, "fixSheetPanel")
            verify(!working.visible, "idle: nothing is said")
            verify(child(sheet, "fixStatus").height >= working.height, "but its line is reserved: the sheet does not grow for it")
            const height = panel.height
            RomsManage.mockHold("Candidates", true)
            child(sheet, "fixRow_0").forceActiveFocus()
            press(Qt.Key_Return)
            tryVerify(() => sheet.entry.shown)
            typeWord("delta")
            tryVerify(() => sheet.candidatesCall !== 0)
            verify(working.visible, "a search is open")
            compare(working.text, "Working…")
            compare(working.color, Theme.text)
            compare(panel.height, height, "the sheet did not grow")
            hooks.setLanguage("tr")
            compare(working.text, "Çalışıyor…")
            hooks.setLanguage("en")
            RomsManage.mockHold("Candidates", false)
            tryVerify(() => !working.visible, 2000, "the answer takes it away")
            RomsManage.mockHold("FixMatch", true)
            tryVerify(() => sheet.list.count === 4, 2000, "the answer has fewer rows than the first")
            tryCompare(panel, "height", height - sheet.list.rowStep, 2000, "and the sheet is one row shorter")
            const settled = panel.height
            rowOf(sheet, "candidate", "Delta Dungeon").forceActiveFocus()
            press(Qt.Key_Return)
            tryVerify(() => sheet.fixCall !== 0)
            verify(working.visible, "a FixMatch is open")
            compare(panel.height, settled, "the sheet did not grow")
            RomsManage.mockHold("FixMatch", false)
            tryVerify(() => !sheet.shown, 2000)
        }

        // A refusal replaces Working…: one line says one thing.
        function test_a_refusal_replaces_working() {
            RomsManage.mockFail("FixMatch", "rate-limited")
            const sheet = fixApp(alpha)
            tryCompare(candidatesSpy, "count", 1)
            RomsManage.mockHold("FixMatch", true)
            rowOf(sheet, "candidate", "Alpha Quest II").forceActiveFocus()
            press(Qt.Key_Return)
            tryVerify(() => sheet.fixCall !== 0)
            verify(child(sheet, "fixWorking").visible)
            verify(!child(sheet, "fixCaption").visible)
            RomsManage.mockHold("FixMatch", false)
            tryCompare(sheet, "problem", "rate-limited")
            verify(!child(sheet, "fixWorking").visible)
            compare(child(sheet, "fixCaption").text, "Wait a moment, then try again.")
            hooks.setLanguage("tr")
            compare(child(sheet, "fixCaption").text, "Biraz bekleyin, sonra yeniden deneyin.")
        }

        // The picker with no system to offer says so (a message, no stop) and Back still closes.
        function test_an_empty_system_list_says_so() {
            RomsManage.mockSetSystems([])
            const sheet = createTemporaryObject(fixComponent, host, { record: { system: "", match: "" }, entryId: alpha })
            verify(sheet, "the sheet was made")
            sheet.open()
            compare(sheet.mode, "system")
            const none = child(sheet, "systemNone")
            tryCompare(none, "visible", true)
            compare(none.label, "No systems yet.")
            verify(!none.enabled, "a message, not a stop")
            hooks.setLanguage("tr")
            compare(none.label, "Henüz sistem yok.")
            hooks.setLanguage("en")
            press(Qt.Key_Escape)
            tryVerify(() => !sheet.shown, 2000, "Back closes it")
        }

        // An empty search can be finished: it asks for the best guesses again (the only way back to them but closing).
        function test_an_empty_search_asks_for_the_best_guesses() {
            const sheet = fixApp(alpha)
            tryCompare(candidatesSpy, "count", 1)
            child(sheet, "fixRow_0").forceActiveFocus()
            press(Qt.Key_Return)
            tryVerify(() => sheet.entry.shown)
            typeWord("delta")
            tryCompare(candidatesSpy, "count", 2)
            tryVerify(() => sheet.rows.map(r => r.kind).join() === "search,candidate,system,title")
            child(sheet, "fixRow_0").forceActiveFocus()
            press(Qt.Key_Return)
            tryVerify(() => sheet.entry.shown)
            compare(sheet.entry.text, "delta", "the entry starts on the last query")
            verify(sheet.entry.allowEmpty)
            for (let i = 0; i < 5; ++i)
                press(Qt.Key_Backspace)
            compare(sheet.entry.text, "")
            verify(sheet.entry.canFinish, "an empty search can be finished")
            press(Qt.Key_Return)
            tryCompare(candidatesSpy, "count", 3)
            compare(candidatesSpy.signalArguments[2][1], "ok")
            compare(sheet.query, "")
            tryVerify(() => sheet.rows.map(r => r.kind).join() === "search,candidate,candidate,system,title", 2000, "the best guesses are back")
            verify(!child(sheet, "fixRow_0").value, "the Search row shows no query")
        }

        // Your own title is never empty: only the search is allowed to be.
        function test_an_own_title_cannot_be_empty() {
            const sheet = fixApp(alpha)
            tryCompare(candidatesSpy, "count", 1)
            rowOf(sheet, "title").forceActiveFocus()
            press(Qt.Key_Return)
            tryVerify(() => sheet.entry.shown)
            verify(!sheet.entry.allowEmpty)
            for (let i = 0; i < 11; ++i)
                press(Qt.Key_Backspace)
            verify(!sheet.entry.canFinish)
            press(Qt.Key_Return)
            verify(sheet.entry.shown, "Done does nothing")
            compare(fixSpy.count, 0)
        }

        // A second A while a FixMatch call is open sends nothing more.
        function test_a_second_a_while_fixing_sends_nothing() {
            const sheet = fixApp(alpha)
            tryCompare(candidatesSpy, "count", 1)
            RomsManage.mockHold("FixMatch", true)
            rowOf(sheet, "candidate", "Alpha Quest II").forceActiveFocus()
            press(Qt.Key_Return)
            tryVerify(() => sheet.fixCall !== 0)
            const call = sheet.fixCall
            press(Qt.Key_Return)
            press(Qt.Key_Return)
            compare(sheet.fixCall, call, "no second call")
            RomsManage.mockHold("FixMatch", false)
            tryCompare(fixSpy, "count", 1)
            tryVerify(() => !sheet.shown, 2000)
        }

        // Back while a FixMatch call is open does nothing: the sheet is still there when its refusal comes.
        function test_back_waits_for_an_open_fix_call() {
            RomsManage.mockFail("FixMatch", "busy")
            const sheet = fixApp(alpha)
            RomsManage.mockHold("FixMatch", true)
            rowOf(sheet, "candidate", "Alpha Quest II").forceActiveFocus()
            press(Qt.Key_Return)
            tryVerify(() => sheet.fixCall !== 0)
            press(Qt.Key_Escape)
            wait(50)
            verify(sheet.shown, "Back did not close the sheet")
            RomsManage.mockHold("FixMatch", false)
            tryCompare(sheet, "problem", "busy")
            verify(sheet.shown)
            compare(child(sheet, "fixCaption").text, "The game library is busy. Try again in a moment.")
            press(Qt.Key_Escape)
            tryVerify(() => !sheet.shown, 2000, "Back closes it once the call is answered")
        }

        // A late answer of an older Candidates call does not replace a newer one.
        function test_only_the_newest_candidates_answer_counts() {
            const sheet = fixApp(alpha)
            tryCompare(sheet, "answered", true)
            RomsManage.candidatesFinished(9001, "ok", [])
            wait(20)
            compare(sheet.candidates.length, 2, "an answer that is no call of the sheet's changes nothing")
            RomsManage.candidatesFinished(9002, "failed", [])
            compare(sheet.problem, "")
            RomsManage.mockHold("Candidates", true)
            child(sheet, "fixRow_0").forceActiveFocus()
            press(Qt.Key_Return)
            tryVerify(() => sheet.entry.shown)
            typeWord("delta")
            tryVerify(() => sheet.candidatesCall !== 0)
            const older = sheet.candidatesCall
            RomsManage.candidatesFinished(older - 1, "ok", [])
            wait(20)
            compare(sheet.candidates.length, 2, "an older call's late answer is dropped")
            RomsManage.mockHold("Candidates", false)
            tryVerify(() => sheet.candidates.length === 1, 2000, "the newest call's answer counts")
        }

        // More rows than fit: six in view, the rest scroll by whole rows, the edge row with more beyond it at peekOpacity.
        function test_many_rows_scroll_and_the_edge_peeks() {
            const sheet = createTemporaryObject(fixComponent, host, { record: { system: "nes", match: "" }, entryId: alpha })
            verify(sheet, "the sheet was made")
            sheet.open()
            tryCompare(sheet, "candidatesCall", 0)
            sheet.candidates = Array.from({ length: 12 }, (_, i) => ({ match: String(i), title: "Game " + i, system: "nes" }))
            tryVerify(() => child(sheet, "fixRow_1").activeFocus, 2000)
            verify(!sheet.little, "six rows have their room at 1080p")
            compare(sheet.list.height, 6 * sheet.list.rowStep - Theme.spaceS * sheet.u)
            tryVerify(() => child(sheet, "fixRow_5").opacity === Theme.peekOpacity, 2000, "the sixth row peeks while more lie below")
            compare(child(sheet, "fixRow_0").opacity, 1)
            for (let i = 0; i < 8; ++i)
                press(Qt.Key_Down)
            tryVerify(() => child(sheet, "fixRow_9").activeFocus)
            verify(sheet.list.contentY > 0, "the list scrolled")
            compare(sheet.list.contentY % sheet.list.rowStep, 0, "by whole rows")
            tryVerify(() => child(sheet, "fixRow_4").opacity === Theme.peekOpacity, 2000, "the first row in view peeks while rows lie above")
            for (let i = 0; i < 6; ++i)
                press(Qt.Key_Down)
            verify(child(sheet, "fixRow_14").activeFocus, "the last row is reached")
            compare(child(sheet, "fixRow_14").opacity, 1)
        }

        // ---- Play (RUY-1416) ----------------------------------------------------------------------------

        // A on Play asks the door to play this entry alone: the shell is shown "play" with its id. "ok" says nothing (the
        // shell has taken over) and the page stays; a second A while the request is open asks nothing.
        function test_play_asks_the_shell_to_start_the_game() {
            const app = gameApp(alpha, "Alpha Quest")
            const page = app.page
            verify(child(page, "gamePlay").activeFocus, "the page opens on Play")
            verify(!child(page, "gamePlay").dimmed, "and Play is alive for a game that is there")
            press(Qt.Key_Return)
            tryCompare(playSpy, "count", 1)
            compare(playSpy.signalArguments[0][1], "ok")
            tryVerify(() => RomsManage.mockOpenRequest() !== "", 2000, "the shell was asked")
            compare(RomsManage.mockOpenAction(), { action: "play", ids: [alpha] })
            compare(playSpy.signalArguments[0][2], RomsManage.mockOpenRequest())
            verify(page.playing.open)
            const refused = spyOn(page, "refused")
            press(Qt.Key_Return)
            wait(30)
            compare(playSpy.count, 1, "a second A during the open request does nothing")
            compare(refused.count, 1, "and says so (the error cue)")
            verify(RomsManage.mockAnswer("ok"))
            tryVerify(() => !page.playing.open, 2000)
            verify(!shownIn(page, "gameRefusal"), "ok says nothing")
            compare(app.stack.length, 2, "the page stays")
            verify(child(page, "gamePlay").activeFocus)
        }

        // The shell's refusal (or the door's) is a caption under the buttons in Play's own words; the page and its focus stay,
        // and the next try clears it. A play's "not-found" (Games does not list the game yet) never takes the page away.
        function test_a_refused_play_is_a_caption() {
            const words = {
                "not-found": ["Games doesn't list this game yet. Try again in a moment.", "Oyunlar bu oyunu henüz listelemiyor. Biraz sonra yeniden deneyin."],
                "failed": ["The console can't start this game now. Try again.", "Konsol bu oyunu şu an başlatamıyor. Yeniden deneyin."],
                "not-allowed": ["This profile can't start games from here.", "Bu profil buradan oyun başlatamaz."],
                "no-app": ["No app on this console plays Nintendo Entertainment System games yet.",
                           "Bu konsolda henüz Nintendo Entertainment System oyunlarını oynatan bir uygulama yok."],
                "unavailable": ["Connect this game's drive.", "Oyunun sürücüsünü takın."],
                "busy": ["The game library is busy. Try again in a moment.", "Oyun kitaplığı meşgul. Biraz sonra yeniden deneyin."]
            }
            for (const status of Object.keys(words)) {
                init()
                const app = gameApp(alpha, "Alpha Quest")
                const page = app.page
                press(Qt.Key_Return)
                tryVerify(() => RomsManage.mockOpenRequest() !== "", 2000)
                verify(RomsManage.mockAnswer(status))
                tryVerify(() => !page.playing.open, 2000)
                const caption = child(page, "gameRefusal")
                verify(caption.visible, status + ": the caption shows")
                compare(caption.text, words[status][0], status)
                compare(caption.color, Theme.errorText)
                verify(app.stack.length === 2 && child(page, "gamePlay").activeFocus, status + ": the page and its focus stay")
                compare(page.settings.notAdmin, false, "a play's refusal says nothing of the role")
                hooks.setLanguage("tr")
                compare(caption.text, words[status][1], status + " in Turkish")
                hooks.setLanguage("en")
                press(Qt.Key_Return)
                tryVerify(() => !caption.visible, 2000, "the next try clears it")
                RomsManage.mockAnswer("cancelled")
                app.destroy()
            }
        }

        // ---- Play and the app that plays it (RUY-1929, ADR-048 A31) ------------------------------------

        // The page with HasApp's first answer in. `system` and `own`: the apps of the Nintendo system and the ports made for
        // Alpha Quest.
        function playableApp(system, own) {
            verify(RomsManage.mockSetApps("system:nes", system))
            verify(RomsManage.mockSetApps("rom:" + alpha, own ?? []))
            const app = gameApp(alpha, "Alpha Quest")
            tryVerify(() => app.page.playable.answer.status !== "")
            return app
        }

        // What Play looks like, and the line that says why it is dimmed.
        function playIs(app, dimmed, label) {
            tryCompare(child(app.page, "gamePlay"), "dimmed", dimmed, 2000, label)
            compare(shownIn(app.page, "gameNoApp"), dimmed, label)
        }

        function test_play_is_dimmed_only_when_no_app_plays_the_game_data() {
            return [{ tag: "the system's app", system: ["Mesen"], own: [], dimmed: false },
                    { tag: "a port only", system: [], own: ["A Port"], dimmed: false },
                    { tag: "no app", system: [], own: [], dimmed: true }]
        }
        function test_play_is_dimmed_only_when_no_app_plays_the_game(data) {
            const app = playableApp(data.system, data.own)
            playIs(app, data.dimmed, data.tag)
            verify(child(app.page, "gamePlay").activeFocus)
            compare(app.hints.some(h => h.text === "Select"), !data.dimmed, "a dimmed Play names no A")
            if (!data.dimmed)
                return
            compare(textOf(app.page, "gameNoApp"), "No app on this console plays Nintendo Entertainment System games yet.")
            hooks.setLanguage("tr")
            compare(textOf(app.page, "gameNoApp"), "Bu konsolda henüz Nintendo Entertainment System oyunlarını oynatan bir uygulama yok.")
            const refused = spyOn(app.page, "refused")
            press(Qt.Key_Return)
            wait(30)
            compare(refused.count, 1, "the error cue")
            compare(playSpy.count, 0, "and no Play call")
        }

        // Loading and every other status leave Play alive: the shell decides.
        function test_play_stays_alive_while_has_app_gives_no_no_data() {
            return [{ tag: "loading", status: "" }, { tag: "failed", status: "failed" }, { tag: "not-found", status: "not-found" },
                    { tag: "rate-limited", status: "rate-limited" }]
        }
        function test_play_stays_alive_while_has_app_gives_no_no(data) {
            verify(RomsManage.mockSetApps("system:nes", []))
            if (data.status === "")
                RomsManage.mockHold("HasApp", true)
            else
                RomsManage.mockFail("HasApp", data.status)
            const app = gameApp(alpha, "Alpha Quest")
            if (data.status !== "")
                tryVerify(() => app.page.playable.answer.status === data.status)
            wait(30)
            playIs(app, false, data.tag)
            press(Qt.Key_Return)
            tryCompare(playSpy, "count", 1)
            RomsManage.mockAnswer("cancelled")
        }

        // One read when the page opens and one each time it is shown again, none for a change of other games: an app installed
        // or removed meanwhile shows then. A match fixed to another system is read again at once.
        function test_has_app_is_read_again_when_the_page_is_shown() {
            const app = playableApp([], ["A Port"])
            compare(hasAppSpy.count, 1)
            playIs(app, false, "the port")
            verify(RomsManage.mockSetApps("rom:" + alpha, []))
            RomsManage.mockPut([{ id: gamma, title: "Changed" }])
            wait(50)
            compare(hasAppSpy.count, 1, "no polling, nothing for other games")
            app.visible = false
            app.visible = true
            playIs(app, true, "the port went")
            compare(hasAppSpy.count, 2)
            verify(RomsManage.mockSetApps("system:nes", ["Mesen"]))
            app.visible = false
            app.visible = true
            playIs(app, false, "an app came")
            compare(hasAppSpy.count, 3)
            verify(RomsManage.mockSetApps("system:megadrive", []))
            RomsManage.mockPut([{ id: alpha, system: "megadrive" }])
            playIs(app, true, "no app for the new system")
            compare(hasAppSpy.count, 4)
        }

        // The reader opens no second read while one is on its way, and an older call's reply is dropped.
        function test_has_app_counts_only_one_newest_read() {
            RomsManage.mockHold("HasApp", true)
            const app = gameApp(alpha, "Alpha Quest")
            const reader = app.page.playable
            const first = reader.call
            verify(first > 0)
            app.visible = false
            app.visible = true
            compare(reader.call, first, "shown again while the read is open: no second one")
            reader.reload()
            verify(reader.call > first)
            RomsManage.hasAppFinished(first, "ok", false)
            compare(reader.answer.status, "", "the older reply is dropped")
            playIs(app, false, "and dims nothing")
            RomsManage.mockHold("HasApp", false)
            tryVerify(() => reader.answer.status === "ok")
        }

        // A Play answered "no-app" reads HasApp again: the page dims Play and says it once, in the status line. An app that
        // comes takes that refusal away.
        function test_a_no_app_answer_reads_has_app_again() {
            const app = playableApp([], ["A Port"])
            press(Qt.Key_Return)
            tryVerify(() => RomsManage.mockOpenRequest() !== "", 2000)
            verify(RomsManage.mockSetApps("rom:" + alpha, []))
            verify(RomsManage.mockAnswer("no-app"))
            playIs(app, true, "the port was removed meanwhile")
            compare(hasAppSpy.count, 2)
            verify(!shownIn(app.page, "gameRefusal"), "one sentence, not two")
            verify(child(app.page, "gamePlay").activeFocus)
            verify(RomsManage.mockSetApps("system:nes", ["Mesen"]))
            app.visible = false
            app.visible = true
            playIs(app, false, "installed meanwhile")
            verify(!shownIn(app.page, "gameRefusal"), "the old refusal is gone")
        }

        // A re-read that fails after a "no-app" takes no sentence away: the player still sees why Play started nothing.
        function test_a_failed_re_read_keeps_the_no_app_refusal_data() {
            return [{ tag: "failed", status: "failed" }, { tag: "rate-limited", status: "rate-limited" }]
        }
        function test_a_failed_re_read_keeps_the_no_app_refusal(data) {
            verify(RomsManage.mockSetApps("system:nes", []))
            verify(RomsManage.mockSetApps("rom:" + alpha, ["A Port"]))
            const app = gameApp(alpha, "Alpha Quest")
            tryCompare(hasAppSpy, "count", 1)
            press(Qt.Key_Return)
            tryVerify(() => RomsManage.mockOpenRequest() !== "", 2000)
            RomsManage.mockFail("HasApp", data.status)
            verify(RomsManage.mockAnswer("no-app"))
            tryCompare(hasAppSpy, "count", 2)
            compare(app.page.playing.problem, "no-app")
            verify(shownIn(app.page, "gameRefusal"), "the sentence stays")
            compare(textOf(app.page, "gameRefusal"), "No app on this console plays Nintendo Entertainment System games yet.")
            playIs(app, false, data.tag)
        }

        // The shell said "no-app" while HasApp still says there is one: the re-read is no news, the sentence stays.
        function test_a_no_app_answer_stays_while_has_app_says_the_same_as_before() {
            const app = playableApp(["Mesen"], [])
            press(Qt.Key_Return)
            tryVerify(() => RomsManage.mockOpenRequest() !== "", 2000)
            verify(RomsManage.mockAnswer("no-app"))
            tryCompare(hasAppSpy, "count", 2)
            verify(shownIn(app.page, "gameRefusal"), "the sentence stays")
            playIs(app, false, "Play is alive")
        }

        // An app that comes after a failed read still takes the old refusal away.
        function test_an_app_that_came_after_a_failed_read_clears_the_refusal() {
            const app = playableApp([], ["A Port"])
            press(Qt.Key_Return)
            tryVerify(() => RomsManage.mockOpenRequest() !== "", 2000)
            verify(RomsManage.mockSetApps("rom:" + alpha, []))
            verify(RomsManage.mockAnswer("no-app"))
            playIs(app, true, "the port went")
            RomsManage.mockFail("HasApp", "failed")
            app.visible = false
            app.visible = true
            playIs(app, false, "a failed read dims nothing")
            verify(shownIn(app.page, "gameRefusal"), "and takes no sentence away")
            RomsManage.mockFail("HasApp", "")
            verify(RomsManage.mockSetApps("system:nes", ["Mesen"]))
            app.visible = false
            app.visible = true
            tryVerify(() => !shownIn(app.page, "gameRefusal"), 2000, "an app came: the refusal is gone")
        }

        // Play was alive, the shell said "no-app", and the read right after it failed; then an app is installed. The next showing's
        // "ok" clears the sentence, though no "ok" ever said there was none.
        function test_an_app_that_came_after_the_refusals_own_read_failed_clears_it() {
            const app = playableApp([], ["A Port"])
            press(Qt.Key_Return)
            tryVerify(() => RomsManage.mockOpenRequest() !== "", 2000)
            RomsManage.mockFail("HasApp", "failed")
            verify(RomsManage.mockAnswer("no-app"))
            tryCompare(hasAppSpy, "count", 2)
            playIs(app, false, "a failed read dims nothing")
            verify(shownIn(app.page, "gameRefusal"))
            RomsManage.mockFail("HasApp", "")
            app.visible = false
            app.visible = true
            tryCompare(hasAppSpy, "count", 3)
            tryVerify(() => !shownIn(app.page, "gameRefusal"), 2000, "Play is alive and nothing says otherwise")
        }

        // Each profile is told by the console what it may play: the page asks as whoever runs it, and keeps nothing of the
        // profile before.
        function test_two_profiles_each_read_their_own_answer() {
            const first = playableApp([], [])
            playIs(first, true, "the admin's console has no app")
            first.destroy()
            wait(30)
            verify(RomsManage.mockRole("standard"))
            registerSpy.clear()
            const second = playableApp(["Mesen"], [])
            playIs(second, false, "the second profile's answer")
            compare(hasAppSpy.count, 2)
        }

        // ---- Delete -----------------------------------------------------------------------------------

        // Delete asks the door for the entry's id alone: the shell opens its card; Cancel leaves the page as it was, with no
        // caption; the page can ask again.
        function test_delete_cancelled_leaves_the_page() {
            const app = gameApp(gamma, "Gamma Saga")
            const page = app.page
            child(page, "gameDelete").forceActiveFocus()
            press(Qt.Key_Return)
            tryCompare(deleteSpy, "count", 1)
            compare(deleteSpy.signalArguments[0][1], "ok")
            tryVerify(() => RomsManage.mockOpenRequest() !== "", 2000, "the shell opened its card")
            compare(deleteSpy.signalArguments[0][2], RomsManage.mockOpenRequest())
            verify(page.deleting.open)
            verify(RomsManage.mockAnswer("cancelled"))
            tryVerify(() => !page.deleting.open, 2000)
            compare(page.refusal, "", "cancelled is no error")
            verify(!shownIn(page, "gameRefusal"), "and says nothing")
            compare(app.stack.length, 2, "the page stays")
            verify(child(page, "gameDelete").activeFocus)
            press(Qt.Key_Return)
            tryCompare(deleteSpy, "count", 2)
            RomsManage.mockAnswer("cancelled")
        }

        // A response for another request is not this page's; a second A while the request is open asks nothing.
        function test_delete_ignores_other_requests_and_a_second_a() {
            const app = gameApp(gamma, "Gamma Saga")
            const page = app.page
            child(page, "gameDelete").forceActiveFocus()
            press(Qt.Key_Return)
            tryCompare(deleteSpy, "count", 1)
            tryVerify(() => page.deleting.request !== "")
            const refused = spyOn(page, "refused")
            press(Qt.Key_Return)
            press(Qt.Key_Return)
            wait(50)
            compare(deleteSpy.count, 1, "a second A during the open request does nothing")
            compare(refused.count, 2, "and says so (the error cue), each time")
            RomsManage.manageResponse(idOf(77), "failed", "")
            wait(30)
            compare(page.refusal, "", "another request's response is dropped")
            verify(page.deleting.open, "and does not end this one")
            verify(RomsManage.mockAnswer("busy"))
            tryCompare(page, "refusal", "busy", 2000)
            verify(!page.deleting.open)
            compare(textOf(page, "gameRefusal"), "The game library is busy with another job. Try again when it is done.")      // the door took the call
        }

        // ok: the entry is deleted and the page is away, the grid under it with a neighbour focused (RomEntries' rule).
        function test_delete_confirmed_takes_the_page_away() {
            const app = createTemporaryObject(appComponent, host, { width: 1920, height: 1080 })
            tryVerify(() => app.page !== null)
            tryCompare(registerSpy, "count", 1)
            RomsManage.mockPut([{ id: idOf(1), title: "Aaa", system: "psx" }, { id: idOf(2), title: "Zzz", system: "psx" }])
            const grid = child(app, "systemsGrid")
            tryVerify(() => grid.activeFocus)
            grid.currentIndex = grid.indexOfKey("systemId", "psx")
            press(Qt.Key_Return)
            const cards = child(app, "entriesGrid")
            tryVerify(() => cards.activeFocus && cards.count === 3)
            cards.currentIndex = cards.indexOfKey("entryId", gamma)
            press(Qt.Key_Return)
            tryVerify(() => app.stack.length === 3 && child(app, "gamePlay").activeFocus, 2000)
            press(Qt.Key_Right)
            press(Qt.Key_Right)
            press(Qt.Key_Return)
            tryVerify(() => RomsManage.mockOpenRequest() !== "", 2000)
            verify(RomsManage.mockAnswer("ok"))
            tryVerify(() => app.stack.length === 2, 2000)
            tryVerify(() => cards.activeFocus && cards.count === 2, 2000, "the grid is back, without the game")
            compare(cards.currentKey("entryId"), idOf(2), "the next card has the focus")
        }

        // ---- refusals ---------------------------------------------------------------------------------

        // A refused Delete is a caption under the buttons in errorText, in English and Turkish; never a toast. It goes with the
        // next try and with EntriesChanged. A not-found refusal also takes the page away.
        function test_a_refused_delete_is_a_caption() {
            const words = {
                "busy": ["The game library is busy. Try again in a moment.", "Oyun kitaplığı meşgul. Biraz sonra yeniden deneyin."],
                "failed": ["Something went wrong. Try again.", "Bir şeyler ters gitti. Yeniden deneyin."],
                "unavailable": ["Connect this game's drive.", "Oyunun sürücüsünü takın."],
                "rate-limited": ["Wait a moment, then try again.", "Biraz bekleyin, sonra yeniden deneyin."]
            }
            for (const status of Object.keys(words)) {
                init()
                RomsManage.mockFail("Delete", status)
                const app = gameApp(gamma, "Gamma Saga")
                const page = app.page
                child(page, "gameDelete").forceActiveFocus()
                press(Qt.Key_Return)
                tryCompare(page, "refusal", status)
                const caption = child(page, "gameRefusal")
                verify(caption.visible, status + ": the caption shows")
                compare(caption.text, words[status][0], status)
                compare(caption.color, Theme.errorText)
                verify(!page.deleting.open, status + ": nothing is open")
                verify(app.stack.length === 2 && child(page, "gameDelete").activeFocus, "the page and its focus stay")
                hooks.setLanguage("tr")
                compare(caption.text, words[status][1], status + " in Turkish")
                hooks.setLanguage("en")
                // The next try clears it.
                RomsManage.mockFail("Delete", "")
                press(Qt.Key_Return)
                tryCompare(page, "refusal", "")
                verify(!caption.visible)
                RomsManage.mockAnswer("cancelled")
                app.destroy()
            }
        }

        // A refusal clears when the collection changes.
        function test_a_refusal_clears_on_entries_changed() {
            RomsManage.mockFail("Delete", "busy")
            const app = gameApp(gamma, "Gamma Saga")
            const page = app.page
            child(page, "gameDelete").forceActiveFocus()
            press(Qt.Key_Return)
            tryCompare(page, "refusal", "busy")
            RomsManage.mockPut([{ id: alpha, title: "Alpha" }])
            tryCompare(page, "refusal", "")
            verify(!shownIn(page, "gameRefusal"))
        }

        // not-found: the game is gone: the caption words, and the page goes (the grid under it).
        function test_a_not_found_refusal_takes_the_page_away() {
            RomsManage.mockFail("Delete", "not-found")
            const app = gameApp(gamma, "Gamma Saga")
            const page = app.page
            const seen = []
            page.refusalTextChanged.connect(() => seen.push(page.refusalText))
            child(page, "gameDelete").forceActiveFocus()
            press(Qt.Key_Return)
            tryVerify(() => app.stack.length === 1, 2000)
            compare(seen[seen.length - 1], "This game is gone from the library.")
        }

        // ---- cost -------------------------------------------------------------------------------------

        // Opening the page costs one ListEntries (a record carries its members), no ListSystems and nothing per member; a
        // set of 60 members is the same.
        function test_opening_costs_one_read() {
            const names = Array.from({ length: 60 }, (_, i) => "Disc " + i + ".bin")
            RomsManage.mockPut([{ id: gamma, members: filesOf(names), discs: 30 }])
            const app = createTemporaryObject(appComponent, host, { width: 1920, height: 1080 })
            tryVerify(() => app.page !== null)
            tryCompare(registerSpy, "count", 1)
            wait(50)
            const reads = entriesSpy.count
            const systems = systemsSpy.count
            app.push("game", { entryId: gamma, title: "Gamma Saga" })
            tryCompare(app.page.entry, "loaded", true)
            wait(80)
            compare(entriesSpy.count - reads, 1, "one ListEntries")
            compare(systemsSpy.count, systems, "no ListSystems")
            compare(entriesSpy.signalArguments[reads][2].length, 1, "for one record")
            compare(child(app.page, "gameFact_files").value, "60")
        }

        // ---- the shots -------------------------------------------------------------------------------

        // The setups of the shots: Rm-game (a game), -set (a set with its Files block, -set-end scrolled to it), -gone (an incomplete set), -unid (no
        // match), -std (a profile that is no admin), -busy (a refused Delete), -files (more than six files, the block focused)
        // -filesall (the Text sheet) and -fix, -fixempty, -fixsys, -fixrefused (a refused FixMatch: the caption), -fixentry (the text entry the
        // Search row opens, taken after its fade, in a language set before it opened), -fixmany (more candidates than fit: six in
        // view, the sixth peeking), -fixworking (a Candidates call still open: the "Working…" line), -fixsysmany (the picker with 73 systems, the focus 22 rows down) and -fixnosystems (an entry with no
        // system and no system to offer: "No systems yet.") (the Fix match sheet; RUY-1634, RUY-1649). The shell's delete card
        // (Rm-delone, Rm-del) is the shell's: this app draws none.
        // Fix match… pressed: the sheet is open and has faded in.
        function openFixSheet(app) {
            child(app, "gameFix").forceActiveFocus()
            press(Qt.Key_Return)
            const sheet = child(app, "gameFixSheet")
            tryVerify(() => sheet.shown)
            tryCompare(sheet, "opacity", 1)
            return sheet
        }

        function focusOnFixRow(sheet) {
            const list = sheet.mode === "system" ? child(sheet, "systemList") : sheet.list
            tryVerify(() => list.currentItem !== null && list.currentItem.activeFocus)
        }

        // Fix match… pressed and the answer in: the sheet as the player sees it.
        function openFixForShot(app) {
            const sheet = openFixSheet(app)
            tryCompare(sheet, "candidatesCall", 0)
            focusOnFixRow(sheet)
        }

        // The first Candidates call is held open (the setup's `mockHold`): the line under the rows says "Working…".
        function finishFixWorking(app) {
            const sheet = openFixSheet(app)
            tryVerify(() => sheet.candidatesCall !== 0)
            tryVerify(() => child(sheet, "fixWorking").visible)
            focusOnFixRow(sheet)
        }

        // Down to the page's end, once it is laid out and shown; the glide has landed.
        function finishDownToTheEnd(app) {
            tryCompare(child(app, "gameDetails"), "opacity", 1)
            for (let i = 0; i < 8; ++i)
                press(Qt.Key_Down)
            tryVerify(() => settled(child(app, "gameViewport")))
        }

        // An entry with no system and no system to offer: the one message row (not a stop), no focus on a row.
        function finishFixNoSystems(app) {
            const sheet = openFixSheet(app)
            sheet.library.systems = []
            sheet.library.allSystems = []
            tryCompare(sheet, "mode", "system")
            tryCompare(child(sheet, "systemNone"), "visible", true)
            tryVerify(() => sheet.activeFocus, 2000, "the sheet keeps the focus: Back closes it")
        }

        // A candidate refused (the door says rate-limited): the caption under the rows.
        function finishFixRefused(app) {
            openFixForShot(app)
            const sheet = child(app, "gameFixSheet")
            press(Qt.Key_Return)
            tryCompare(sheet, "problem", "rate-limited")
            tryVerify(() => child(sheet, "fixCaption").visible)
        }

        // The text entry the Search row opens, with a word typed.
        function finishFixEntry(app) {
            openFixForShot(app)
            const sheet = child(app, "gameFixSheet")
            press(Qt.Key_Up)
            tryVerify(() => child(sheet, "fixRow_0").activeFocus)
            press(Qt.Key_Return)
            tryVerify(() => sheet.entry.shown)
            tryCompare(sheet.entry, "opacity", 1)                    // the entry has faded in: no half-drawn keyboard on record
            typeWord("alph", false)
            compare(sheet.entry.text, "alph")
        }

        // More candidates than six rows hold: the first is focused, the sixth row in view peeks.
        function finishFixMany(app) {
            openFixForShot(app)
            const sheet = child(app, "gameFixSheet")
            const titles = ["Alpha Quest", "Alpha Quest II", "Alpha Quest III", "Alpha Quest: Origins", "Alpha Quest Deluxe",
                            "Alpha Quest Gold", "Alpha Quest Jr.", "Alpha Quest Advance"]
            sheet.candidates = titles.map((t, i) => ({ match: String(i + 1).repeat(40), title: t, system: "nes", region: i % 2 === 0 ? "Europe" : "USA" }))
            tryVerify(() => sheet.list.count === 11)
            tryVerify(() => sheet.list.currentItem !== null && sheet.list.currentItem.activeFocus)
        }

        // The whole table in the picker (RUY-1876): an entry with no system, the focus 22 rows down (the list has scrolled, the
        // rows above and below peek).
        function finishFixSysMany(app) {
            const sheet = openFixSheet(app)
            focusOnFixRow(sheet)
            for (let i = 0; i < 22; ++i)
                press(Qt.Key_Down)
            tryCompare(sheet.systemList, "currentIndex", 22)
            focusOnFixRow(sheet)
        }

        function shotSetups() {
            const many = ["Lanternfall.m3u", "Lanternfall (Disc 1).cue", "Lanternfall (Disc 1).bin", "Lanternfall (Disc 2).cue",
                          "Lanternfall (Disc 2).bin", "Lanternfall (Disc 3).cue", "Lanternfall (Disc 3).bin", "Lanternfall (Disc 4).cue",
                          "Lanternfall (Disc 4).bin"]
            return [
                { name: "game", id: alpha, title: "Alpha Quest", prepare: () => {}, finish: app => {} },
                { name: "cover", id: gamma, title: "Lanternfall",
                  prepare: () => { RomsManage.mockPut([{ id: gamma, title: "Lanternfall", art: "gameshot" }]); RomsManage.mockArt(gamma, "600x900") },
                  finish: app => { tryVerify(() => child(app, "gameArtwork").presence === 1, 5000) } },
                { name: "long", id: gamma, title: "x",
                  prepare: () => RomsManage.mockPut([{ id: gamma, title: "The Long Road Home: Tales of the Ninth Lantern" }]), finish: app => {} },
                // The tab bar has the focus: over the cover from 125 %.
                { name: "tabs", id: gamma, title: "Lanternfall",
                  prepare: () => { RomsManage.mockPut([{ id: gamma, title: "Lanternfall", art: "gameshot" }]); RomsManage.mockArt(gamma, "600x900") },
                  finish: app => { tryVerify(() => child(app.page, "gameHeader").cover.picture !== "")
                                   press(Qt.Key_Up); tryCompare(child(app, "tabBar"), "opacity", 1)
                                   tryCompare(child(app, "gameHeaderTitleBox"), "opacity", child(app, "gameHeader").titleCovered ? 0 : 1) } },
                { name: "playrefused", id: alpha, title: "Alpha Quest", prepare: () => RomsManage.mockFail("Play", "failed"),
                  finish: app => { keyClick(Qt.Key_Return); tryVerify(() => app.page.playing.problem === "failed", 2000) } },
                { name: "playnoapp", id: alpha, title: "Alpha Quest", prepare: () => {},
                  finish: app => { keyClick(Qt.Key_Return); tryVerify(() => RomsManage.mockOpenRequest() !== "", 2000)
                                   RomsManage.mockAnswer("no-app"); tryVerify(() => app.page.playing.problem === "no-app", 2000) } },
                { name: "noapp", id: alpha, title: "Alpha Quest", prepare: () => RomsManage.mockSetApps("system:nes", []),
                  finish: app => tryVerify(() => app.page.noApp, 2000) },
                { name: "set", id: gamma, title: "Lanternfall",
                  prepare: () => RomsManage.mockPut([{ id: gamma, title: "Lanternfall", members: filesOf(many.slice(0, 5)) }]), finish: app => {} },
                { name: "set-end", id: gamma, title: "Lanternfall",
                  prepare: () => RomsManage.mockPut([{ id: gamma, title: "Lanternfall", members: filesOf(many.slice(0, 5)) }]),
                  finish: app => { child(app, "gameFact_fingerprint").forceActiveFocus(); tryVerify(() => child(app, "gameViewport").offset > 0) } },
                // The way down to its end: at 200 % the last file is only seen there.
                { name: "set-files", id: gamma, title: "Lanternfall",
                  prepare: () => RomsManage.mockPut([{ id: gamma, title: "Lanternfall", members: filesOf(many.slice(0, 6)) }]),
                  finish: app => finishDownToTheEnd(app) },
                { name: "gone", id: gamma, title: "Lanternfall",
                  prepare: () => RomsManage.mockPut([{ id: gamma, title: "Lanternfall", available: false, missing: ["Lanternfall (Disc 2).cue"] }]),
                  finish: app => {} },
                { name: "unid", id: dump, title: "Pale Ghost", prepare: () => RomsManage.mockPut([{ id: dump, title: "Pale Ghost" }]), finish: app => {} },
                { name: "std", id: gamma, title: "Lanternfall", prepare: () => RomsManage.mockPut([{ id: gamma, title: "Lanternfall" }]),
                  finish: app => { app.page.settings.notAdmin = true; child(app, "gameFix").forceActiveFocus() } },
                { name: "busy", id: gamma, title: "Lanternfall",
                  prepare: () => { RomsManage.mockPut([{ id: gamma, title: "Lanternfall" }]); RomsManage.mockFail("Delete", "busy") },
                  finish: app => { child(app, "gameDelete").forceActiveFocus(); press(Qt.Key_Return); tryCompare(app.page, "refusal", "busy") } },
                { name: "stale", id: gamma, title: "Lanternfall", prepare: () => RomsManage.mockPut([{ id: gamma, title: "Lanternfall" }]),
                  finish: app => { app.page.entry.retryAfterMs = 600000; RomsManage.mockFail("ListEntries", "busy"); app.page.entry.reload()
                                   tryCompare(app.page.entry, "status", "busy") } },
                { name: "files", id: gamma, title: "Lanternfall",
                  prepare: () => RomsManage.mockPut([{ id: gamma, title: "Lanternfall", discs: 4, members: filesOf(many) }]),
                  finish: app => { child(app, "gameFilesBlock").forceActiveFocus(); tryVerify(() => child(app, "gameViewport").offset > 0) } },
                // Fix match (RM-2b): the candidates, none found, an entry with no system.
                { name: "fix", id: alpha, title: "Alpha Quest", prepare: () => {}, finish: app => openFixForShot(app) },
                { name: "fixempty", id: dump, title: "Pale Ghost", prepare: () => {}, finish: app => openFixForShot(app) },
                { name: "fixsys", id: "e5000000000000000000000000000005", title: "mystery", prepare: () => {}, finish: app => openFixForShot(app) },
                { name: "fixrefused", id: alpha, title: "Alpha Quest", prepare: () => RomsManage.mockFail("FixMatch", "rate-limited"),
                  finish: app => finishFixRefused(app) },
                // A copy of a game the chosen system has (RUY-2086): the picker names it and stays open.
                { name: "fixtwin", id: "e5000000000000000000000000000005", title: "mystery",
                  prepare: () => RomsManage.mockPut([{ id: "e5000000000000000000000000000005", members: [{ name: "mystery.bin", size: 2048, hashes: { sha1: "a".repeat(40) } }] },
                                                     { id: alpha, title: "Brass Harbor", members: [{ name: "x.nes", size: 2048, hashes: { sha1: "a".repeat(40) } }] }]),
                  finish: app => { openFixForShot(app); press(Qt.Key_Return); tryCompare(child(app, "gameFixSheet"), "problem", "duplicate") } },
                // `inLanguage`: the setup runs once per language, the language set BEFORE the page opens (the entry's own words and
                // contrast are then the Turkish ones, not an English entry switched after the fact).
                { name: "fixentry", id: alpha, title: "Alpha Quest", prepare: () => {}, finish: app => finishFixEntry(app), inLanguage: true },
                { name: "fixmany", id: alpha, title: "Alpha Quest", prepare: () => {}, finish: app => finishFixMany(app) },
                { name: "fixworking", id: alpha, title: "Alpha Quest", prepare: () => RomsManage.mockHold("Candidates", true),
                  finish: app => finishFixWorking(app) },
                { name: "fixsysmany", id: "e5000000000000000000000000000005", title: "mystery",
                  prepare: () => RomsManage.mockSetSystems(systemTable.map(t => ({ id: t[0], name: t[1] }))), finish: app => finishFixSysMany(app) },
                { name: "fixnosystems", id: "e5000000000000000000000000000005", title: "mystery", prepare: () => {},
                  finish: app => finishFixNoSystems(app) },
                { name: "filesall", id: gamma, title: "Lanternfall",
                  prepare: () => RomsManage.mockPut([{ id: gamma, title: "Lanternfall", discs: 4, members: filesOf(many) }]),
                  finish: app => {
                      child(app, "gameFilesBlock").forceActiveFocus()
                      tryVerify(() => child(app, "gameViewport").offset > 0)
                      tryVerify(() => settled(child(app, "gameViewport")))      // the glide has landed
                      press(Qt.Key_Return)
                      tryVerify(() => child(app, "gameFilesSheet").shown)
                  } }
            ]
        }

        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            // Every setup at 100 %, the header's own states at the larger UI sizes too.
            const header = ["game", "cover", "gone", "std", "unid", "set-end", "set-files", "tabs"]
            for (const size of [{ w: 1920, h: 1080, tag: "1080" }, { w: 1280, h: 720, tag: "720" },
                                { w: 1920, h: 1080, tag: "1080-125", ui: 1.25 }, { w: 1920, h: 1080, tag: "1080-150", ui: 1.5 },
                                { w: 1920, h: 1080, tag: "1080-200", ui: 2 }]) {
                for (const setup of shotSetups().filter(s => size.ui === undefined || header.includes(s.name))) {
                    // A setup that is `inLanguage` is built once per language, the language set first; the others once,
                    // photographed in both.
                    for (const langs of setup.inLanguage ? [["en"], ["tr"]] : [["en", "tr"]]) {
                        init()
                        hooks.setLanguage(langs[0])
                        hooks.setUiScale(size.ui ?? 1)
                        setup.prepare()
                        const app = gameApp(setup.id, setup.title, size.w, size.h)
                        setup.finish(app)
                        for (const lang of langs) {
                            hooks.setLanguage(lang)
                            wait(400)                                    // the glide and the focus ring settle
                            grabImage(app).save(shotsDir + "/rommanager-game-" + setup.name + "-" + lang + "-" + size.tag + ".png")
                        }
                        app.destroy()
                        wait(50)
                    }
                }
            }
        }
    }
}
