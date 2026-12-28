import QtQuick
import QtTest
import RuyaShell
import "support"

// RUY-2330: the cards of the Games page while the drive of their games is away. The game's page and Home's hero are in
// tst_drive_page; the pictures of all three are made here.
Item {
    id: host
    width: 1280
    height: 720

    SignalSpy { id: listedSpy; target: Library; signalName: "itemsChanged" }        // one for each ListItems

    DriveAwayCase {
        id: tc
        name: "DriveLibrary"

        function test_the_card_names_the_drive() {
            start()
            shelve()
            openGames()
            tryVerify(() => gameCard() !== null)
            const card = gameCard(), other = gameCard("rom:" + e3)
            compare([card.stateText, card.detail], ["", ""], "a drive that is there is not on the card")
            pull()
            tryVerify(() => said.length === 1, 3000)
            compare([card.stateText, card.detail], ["Unavailable", "On SANDISK"], "before the library has read it again")
            verify(findChild(card, "artCardDetail").visible)
            compare(card.Accessible.name, "Mock Quest, On SANDISK, Unavailable")
            compare([other.stateText, other.detail], ["", ""], "a game of the console")
            place_(false)
            compare(card.detail, "On SANDISK")
            DeviceSettings.language = "tr"
            compare(card.detail, "Sürücü: SANDISK")
        }
        // The line over the hint bar has what the card cuts or has no room for, and keeps the end of a long name.
        function test_the_focused_game_names_the_drive_at_every_size_data() { return langsAndScales() }
        function test_the_focused_game_names_the_drive_at_every_size(data) {
            start()
            shelve()
            GameData.mockSetDriveFacts("vol-stick", { name: "SANDISK", size: 64e9 })
            GameData.mockSetDriveFacts("vol-card", { name: "SANDISK", size: 128e9 })
            GameData.mockSetDrives({ "vol-stick": "free", "vol-card": "free" })
            GameData.addLocation("vol-card")
            tryVerify(() => GameDrives.locations.length === 2 && GameDrives.record(place).size === 64e9, 3000)
            const northern = "rom:" + "f".repeat(32)
            Library.mockAddRom(northern, "Harbour Lights Chronicles - The Long Winter and the Lighthouse Keeper of the North (Europe) (Rev 1)", "vectrex", "")
            Library.mockSetRomPlace([northern], place, true)
            tryVerify(() => Library.item(northern).installations?.[0].location === place)
            look(["", data.lang, data.scale, 720])
            focusGame(quest)
            const place2 = find("focusedName"), lead = findChild(place2, "focusedNameLead"), words = findChild(place2, "focusedNameLine")
            tryVerify(() => words.text === "Mock Quest" && !lead.visible && words.x === 0, 2000, words.text)
            pull()
            const drive = data.lang === "tr" ? "Sürücü: " : "On "
            const size = GameDriveText.sizeTail(GameDrives.record(place), GameDrives.locations)
            verify(size.startsWith(" (64"), size)
            tryVerify(() => lead.visible && lead.text === drive + "SANDISK" + size && words.text === "Mock Quest", 2000, lead.text)
            focusGame(northern)
            tryVerify(() => lead.text === drive + "SANDISK" + size && words.text.endsWith("(Europe) (Rev 1)"), 2000, words.text)
            // The longest name of a drive: it is cut, not its size, and leaves the game half of the line.
            GameDrives.locations = GameDrives.locations.map(l => Object.assign({}, l, { name: "WWWWWWWW BACKUP WWWWWWWWWWWWWWW" }))
            tryVerify(() => lead.text.startsWith(drive + "WWW") && lead.text.endsWith("…" + size), 2000, lead.text)
            verify(words.text.endsWith("(Europe) (Rev 1)"), words.text)
            verify(words.x <= place2.width / 2 + 0.5, words.x + " of " + place2.width)
            verify(words.x > lead.width && words.x + words.implicitWidth <= place2.width + 0.5, "they stand beside each other")
        }
        // Two drives of one name, one of them away: both have their size, from what the service kept of them.
        function test_two_drives_of_one_name_on_card_and_page() {
            start()
            GameData.mockSetDriveFacts("vol-stick", { name: "SANDISK", size: 64e9 })
            GameData.mockSetDriveFacts("vol-card", { name: "SANDISK", size: 128e9 })
            GameData.mockSetDrives({ "vol-stick": "free", "vol-card": "free" })
            GameData.addLocation("vol-card")
            tryVerify(() => GameDrives.locations.length === 2 && GameDrives.record(place).size === 64e9, 3000)
            shelve()
            openGames()
            pull()
            tryVerify(() => said.length === 1, 3000)
            place_(false)
            compare(gameCard().detail, "On SANDISK (64 GB)")
            // Where the line has no room the drive's name is cut, not the size.
            DeviceSettings.language = "tr"
            const second = findChild(gameCard(), "artCardDetail")
            tryVerify(() => /^Sürücü: SAN.*… \(64.GB\)$/.test(second.text), 1000, second.text)
            verify(second.implicitWidth <= gameCard().width, second.implicitWidth + " of " + gameCard().width)
            DeviceSettings.language = "en"
            openGame(quest)
            compare([line(), find("fact_stored").value], ["Connect SANDISK (64 GB) to play this game.", "SANDISK (64 GB)"])
        }
        function test_the_folder_is_gone_from_a_drive_that_is_there() {
            start()
            shelve()
            openGames()
            Library.mockSetRomPlace([quest], place, false)      // e2 is still there
            tryVerify(() => gameCard().stateText === "Unavailable")
            compare(gameCard().detail, "", "it is not on SANDISK")
            openGame(quest)
            compare([line(), find("fact_stored")], ["This game is no longer on SANDISK.", null])
        }
        // A drive that is not known (the list can't be read): the words of before.
        function test_a_drive_without_a_record_is_not_named() {
            start()
            shelve()
            Library.mockSetRomPlace([quest], "d".repeat(32), false)
            tryVerify(() => InstallationText.unavailable(Library.item(quest)))
            compare(InstallationText.romPlayReason(Library.item(quest)), "Connect this game's drive.")
            compare([InstallationText.driveOf(Library.item(quest)), InstallationText.awayLine(Library.item(quest))], ["", ""])
        }

        // 600 of 2,002 games go and come back at once, more than one EntriesChanged names (its "list again").
        function test_cards_change_in_place_data() {
            const out = []
            for (const what of ["order", "scroll", "focus"])
                for (const way of ["pull", "return"])
                    out.push({ tag: way + ", " + what, back: way === "return", what: what })
            return out
        }
        function driveGames() { return find("gamesGrid").ids.filter(id => id.startsWith("rom:")).slice(0, 600) }
        function openCollection() {
            start()
            Library.resetMockForTests("collection")
            tryVerify(() => Library.games.length > 1900, 5000)
            const grid = openGames()
            const theirs = driveGames()
            Library.mockSetRomPlace(theirs, place, true)
            tryVerify(() => Library.item(theirs[599]).installations[0].location === place, 3000)
            for (let i = 0; i < 6; ++i)
                keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Right)
        }
        function test_cards_change_in_place(data) {
            // A pull leaves the shell as the return after it needs it, and the other way round.
            const goesOn = kept("in place") && Storage.volumes.some(v => v.id === "vol-stick") !== data.back
            if (!goesOn)
                openCollection()
            const grid = find("gamesGrid"), theirs = driveGames()
            const id = grid.ids[grid.currentIndex]
            verify(theirs.includes(id), "the focus is on a game of the drive")
            const card = gameCard(id)
            tryVerify(() => card.focused && grid.contentY > 0 && !grid.moving, 2000)
            wait(Theme.glideMs + Theme.pageMs)
            if (data.back && !goesOn) {
                pull()
                Library.mockSetRomPlace(theirs, place, false)
                tryVerify(() => said.length === 1 && Library.mockPendingReplies() === 0, 3000)
                quiet()
            }
            const order = Array.from(grid.ids), top = grid.contentY
            listedSpy.clear()
            const before = GameData.mockCalls().length
            if (data.back)
                comeBack()
            else
                pull()
            compare(listedSpy.count, 0, "the drive itself reads no library")
            Library.mockSetRomPlace(theirs, place, data.back)
            tryVerify(() => card.stateText === (data.back ? "" : "Unavailable") && card.detail === (data.back ? "" : "On SANDISK"), 3000)
            quiet()
            wait(Theme.glideMs + Theme.pageMs)
            switch (data.what) {
            case "order": compare(grid.ids, order); break
            case "scroll": compare(grid.contentY, top); break
            case "focus":
                verify(card.activeFocus || grid.activeFocus)
                compare([grid.ids[grid.currentIndex], card.focused], [id, true])
                verify(gameCard(id) === card, "the same card: it was not made again")
                break
            }
            compare(listedSpy.count, 1, "the library is listed once, whatever the number of games")
            const calls = GameData.mockCalls().slice(before).map(c => c.op)
            verify(calls.every(op => ["locations", "locationDrives"].includes(op)) && calls.length <= 5, "no call for a game: " + calls.join())
            keep("in place")
        }

        // ---- look -----------------------------------------------------------------------------------------------------------
        // The library and a game's page while the drive is away and when it is back (RUY-2330).
        readonly property string longName: "The Big Black Backup Drive Of The House"
        function test_zz_screenshots_library() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start()
            shelve()
            focusGame(quest)
            const shoot = name => {
                wait(600)                           // the glide, the fades and the art
                grabImage(tc.shell).save(shotsDir + "/30-drive-library-" + name + ".png")
            }
            for (const shot of tc.looks) {
                look(shot)
                clearToasts()
                pull()
                place_(false)
                tryVerify(() => said.length === 1, 3000)
                tryVerify(() => gameCard().stateText !== "")
                shoot("away" + shot[0])
                clearToasts()
                comeBack()
                place_(true)
                tryVerify(() => said.length === 1, 3000)
                shoot("back" + shot[0])
            }
            clearToasts()
            pull()
            place_(false)
            tryVerify(() => said.length === 1, 3000)
            for (const name of ["SANDISK", longName]) {
                GameDrives.locations = GameDrives.locations.map(l => Object.assign({}, l, { name: name }))
                for (const shot of tc.looks) {
                    look(shot)
                    openGame(quest)
                    clearToasts()
                    shoot((name === longName ? "page-long" : "page") + shot[0])
                    keyClick(Qt.Key_Return)
                    tryVerify(() => said.length === 1, 1000)
                    shoot((name === longName ? "refused-long" : "refused") + shot[0])
                    clearToasts()
                    keyClick(Qt.Key_Escape)
                    tryVerify(() => find("page_appDetail") === null, 3000)
                }
                if (name === longName) {
                    Library.mockRemoveItem(quest)          // the mock adds, it does not rename
                    Library.mockAddRom(quest, longTitle + " (Europe)", "vectrex", "")
                    Library.mockSetRomPlace([quest], place, false)
                    tryVerify(() => Library.item(quest).title.startsWith(longTitle))
                    focusGame(quest)                    // the name has moved it: at 200 % its card may be out of view
                    tryVerify(() => gameCard()?.title.startsWith(longTitle) && gameCard().detail !== "")
                    for (const shot of tc.looks) {
                        look(shot)
                        focusGame(quest)
                        shoot("away-long" + shot[0])
                    }
                    Library.mockRemoveItem(quest)
                    Library.mockAddRom(quest, "Mock Quest", "vectrex", "")
                    Library.mockSetRomPlace([quest], place, false)
                }
            }
            // A second drive of that name: the size is on both.
            const one = Object.assign({}, GameDrives.record(place), { name: "SANDISK", size: 64e9 })
            GameDrives.locations = [one, Object.assign({}, one, { id: "e".repeat(32), size: 128e9 })]
            for (const shot of tc.looks) {
                look(shot)
                shoot("away-twin" + shot[0])
            }
            // Home's hero.
            showOnHome(quest)
            for (const shot of tc.looks) {
                look(shot)
                keyClick(Qt.Key_Down)               // the block comes back when it is entered
                for (let i = 0; i < 2 && !find("heroBlock").activeFocus; ++i)
                    keyClick(Qt.Key_Up)
                tryVerify(() => find("heroBlock").activeFocus && find("heroBlock").opacity === 1)
                shoot("hero" + shot[0])
            }
        }
    }
}
