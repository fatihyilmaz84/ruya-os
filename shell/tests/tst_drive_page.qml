import QtQuick
import QtTest
import RuyaShell
import "support"

// RUY-2330, RUY-2318: a game's page and Home's hero while the drive of the game is away. Their pictures without an edge are
// made in tst_drive_library.
Item {
    id: host
    width: 1280
    height: 720

    Component { id: cardStateComponent; LibraryCardState {} }
    Component { id: pageItemComponent; GamePageItem {} }

    DriveAwayCase {
        id: tc
        name: "DrivePage"

        // At the pull the page follows in place: the focus stays on Play, and what it says of the drive goes with the drive.
        function test_the_page_names_the_drive() {
            start()
            shelve()
            openGame(quest)
            compare([line(), find("fact_stored").label, find("fact_stored").value], [noApp, "Stored on", "SANDISK"])
            verify(!find("detailUnavailable")?.visible)
            pull()
            tryVerify(() => line() === "Connect SANDISK to play this game.", 2000)
            verify(find("detailUnavailable").visible && find("detailPrimary").dimmed && find("detailPrimary").activeFocus)
            compare(find("fact_stored").value, "SANDISK")
            tryVerify(() => said.length === 1, 3000)
            place_(false)
            clearToasts()
            keyClick(Qt.Key_Return)
            tryVerify(() => said.length === 1, 1000)
            compare(said, ["Mock Quest could not start|Connect SANDISK to play this game."])
            DeviceSettings.language = "tr"
            tryVerify(() => line() === "Bu oyunu oynamak için SANDISK sürücüsünü takın.", 1000, line())
            compare([find("fact_stored").label, find("fact_stored").value], ["Bulunduğu yer", "SANDISK"])
            DeviceSettings.language = "en"
            comeBack()
            const speed = Theme.motionFactor
            Theme.motionFactor = 5                      // the fade is the subject: long enough to be seen
            place_(true)
            verify(!InstallationText.unavailable(Library.item(quest)))
            const pill = find("detailUnavailable"), reason = find("detailPlayWith")
            tryVerify(() => pill.opacity < 1 && reason.opacity < 1, 1000)
            compare([pill.visible, reason.text], [true, "Connect SANDISK to play this game."])
            Theme.motionFactor = speed
            tryVerify(() => line() === noApp, 2000, line())
            compare(reason.opacity, 1)
            verify(!find("detailUnavailable")?.visible && find("detailPrimary").activeFocus)
        }
        function test_a_game_of_the_console_names_no_drive() {
            start()
            shelve()
            openGame("rom:" + e3)
            compare([find("fact_stored"), line()], [null, noApp])
        }
        // The player keeps playing after a pull: nothing on the card and the page asks for the drive to play it.
        function test_a_game_that_runs_on_after_the_pull() {
            start()
            shelve()
            const facts = createTemporaryObject(cardStateComponent, host, { itemId: quest })
            pull()
            place_(false)
            compare([facts.unavailable, facts.driveLine], [true, "On SANDISK"])
            facts.runState = () => "running"
            compare([facts.running, facts.driveLine], [true, ""])
            const about = createTemporaryObject(pageItemComponent, host, { params: { id: quest }, optionRows: () => [{ id: "play" }] })
            compare(about.romStatusLine, "Connect SANDISK to play this game.")
            about.optionRows = () => [{ id: "resume" }, { id: "close" }]
            verify(about.running && !about.romStatusLine.startsWith("Connect"), about.romStatusLine)
        }

        // RUY-2318: Home's hero with a game whose drive is away. At 200 % its reason takes two lines; Play and Details are
        // never under the hint shade, the reason is whole, and only where the block does not fit it is wider and then the
        // title's line gives room, never under typeTitle's.
        function test_the_heros_buttons_are_clear_of_the_shade_data() {
            const out = []
            for (const lang of ["en", "tr"])
                for (const scale of [100, 150, 200])
                    for (const edge of [0, 0.05, 0.1])
                        out.push({ tag: lang + " " + scale + ", edge " + edge * 100, lang: lang, scale: scale, edge: edge })
            return out
        }
        function test_the_heros_buttons_are_clear_of_the_shade(data) {
            if (!kept("the hero")) {
                start()
                shelve()
                focusGame(quest)
                pull()
                place_(false)
                showOnHome(quest)
            }
            host.width = 1920
            host.height = 1080
            const edge = DeviceSettings.overscan
            DeviceSettings.language = data.lang
            DeviceSettings.overscan = data.edge
            Display.setUiScale(data.scale === 100 ? 0 : data.scale)
            tryCompare(Theme, "uiScale", data.scale / 100)
            keyClick(Qt.Key_Down)                   // the block comes back when it is entered
            for (let i = 0; i < 2 && !find("heroBlock").activeFocus; ++i)
                keyClick(Qt.Key_Up)
            const hero = find("heroBlock")
            const foot = item => item.mapToItem(tc.shell, 0, item.height).y
            const shade = () => find("hintShade").mapToItem(tc.shell, 0, 0).y
            tryVerify(() => hero.activeFocus && hero.opacity === 1)
            for (const button of [hero.playButton, hero.detailsButton])
                tryVerify(() => foot(button) <= shade() + 0.5, 2000,
                          button.objectName + " ends at " + Math.round(foot(button)) + ", the shade starts at " + Math.round(shade()))
            const note = find("heroNote")
            verify(note.text !== "" && !note.truncated, "the reason is whole: " + note.text)
            verify(hero.mapToItem(tc.shell, 0, 0).y >= find("sectionNav").mapToItem(tc.shell, 0, find("sectionNav").height).y, "under the top bar")
            verify(hero.titleHeight >= hero.fullTitleHeight * Theme.typeTitle / Theme.typeHero - 0.5, "the title's line is at least typeTitle's")
            if (data.edge < 0.1)
                compare(hero.titleHeight, hero.fullTitleHeight, "the title keeps its line where there is room")
            if (hero.tight)             // wider before the title gives anything
                compare(hero.width, tc.shell.width * (1 - 2 * data.edge))
            if (data.scale === 200 && data.edge === 0.1)
                verify(hero.tight, "200 % with a 10 % edge is the case that does not fit")
            if (shotsDir && data.edge !== 0) {
                while (Notifications.model.count > 0)       // no toast over the hero, nor one in the other language
                    Notifications.dismiss(Notifications.model.get(0).toastId)
                Notifications.pending = []
                wait(700)
                grabImage(tc.shell).save(shotsDir + "/41-clear-of-shade-hero-" + data.lang + "-" + data.scale
                                         + (data.edge > 0.05 ? "-edge10" : "") + ".png")
            }
            DeviceSettings.overscan = edge
            keep("the hero")
        }
    }
}
