import QtQuick
import QtTest
import RuyaShell

// The game page's own header until RUY-2153 moves the page to the kit's GameHeader; this file goes with it. What the page's
// tests (tst_app_detail*) do not say: the order of its slots, its numbers and the button row's budget (RUY-1583).
Item {
    id: host
    width: 1920
    height: 1080

    Component {
        id: headerComponent
        AppDetailHeader {
            width: 1728 * u
            badges: [{ text: "PlayStation", name: "hdrSystem", properName: true }, { text: "Europe" }]
            line: "2 discs · 1.3 GB"
            summary: "Two lines at most."
            actions: [{ key: "play", text: "Play", primary: true }, { key: "fix", text: "Try again" }, { key: "delete", text: "Uninstall…" }]
            status: [{ text: "Start this game from Games for now.", name: "hdrReason" }]
            art.appId: "org.example.Lantern"
            art.appName: "Lanternfall"
            belowLine: Rectangle { objectName: "hdrBelowLine"; width: 200; height: 10; color: "transparent" }
            Rectangle { objectName: "hdrExtra"; width: 200; height: 10; color: "transparent" }
        }
    }

    TestCase {
        name: "AppDetailHeader"
        when: windowShown

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
        }
        function cleanup() {
            DeviceSettings.language = "en"
        }

        function makeHeader(props) {
            const header = createTemporaryObject(headerComponent, host, props ?? {})
            verify(header)
            return header
        }

        function test_slots_sit_in_reading_order() {
            const header = makeHeader()
            const at = name => findChild(header, name).mapToItem(header, 0, 0).y
            const lineY = header.lineLabel.mapToItem(header, 0, 0).y
            const summaryY = header.summaryLabel.mapToItem(header, 0, 0).y
            verify(lineY < at("hdrBelowLine") && at("hdrBelowLine") < summaryY, "belowLine: between the line and the summary")
            verify(at("gameHeaderButtons") < at("hdrExtra") && at("hdrExtra") < at("gameHeaderStatus"),
                   "the default slot: between the buttons and the status lines")
        }

        function test_geometry_data() {
            return [{ tag: "1080p", u: 1 }, { tag: "720p", u: 2 / 3 }]
        }
        function test_geometry(data) {
            const header = makeHeader({ u: data.u })
            const u = data.u
            fuzzyCompare(findChild(header, "gameHeaderColumn").width, 960 * u, 0.01)
            fuzzyCompare(header.art.width, 704 * u, 0.01)
            fuzzyCompare(header.art.height, 396 * u, 0.01)
            fuzzyCompare(header.art.x + header.art.width, header.width, 0.01, "the art at the right edge")
            compare(header.art.y, 0)
            fuzzyCompare(header.height, Math.max(396 * u, findChild(header, "gameHeaderColumn").height), 0.01)
            fuzzyCompare(findChild(header, "gameHeaderBadges").height, 36 * u, 0.01)
            fuzzyCompare(findChild(header, "gameHeaderBadges").spacing, Theme.spaceXs * u, 0.01)
            const play = header.actionItems()[0]
            const fix = header.actionItems()[1]
            fuzzyCompare(play.height, Theme.rowHeight * u, 0.01)
            verify(play.width >= 280 * u - 0.01 && fix.width >= 280 * u - 0.01, "at least 280 u wide")
            fuzzyCompare(play.mapToItem(findChild(header, "gameHeaderButtons"), 0, 0).y, 32 * u, 0.01, "32 u above the buttons")
            fuzzyCompare(fix.x - (play.x + play.width), Theme.spaceM * u, 0.01)
            compare(findChild(header, "hdrReason").font.pixelSize, Math.floor(Theme.typeCaption * u))   // an int, cut
            compare(header.lineLabel.font.pixelSize, Math.floor(Theme.typeBody * u))
        }

        // RUY-1583: the longest real sets, a running game or app that can resume with the Store down, end inside the 960 column
        // and `spaceXl` before the art, in both languages (the words come from the shell's own translations).
        function test_the_button_row_stays_in_its_column_data() {
            const rows = []
            for (const kind of ["game", "app"])
                for (const lang of ["en", "tr"])
                    for (const size of [["1080p", 1], ["720p", 2 / 3]])
                        rows.push({ tag: kind + "-" + lang + "-" + size[0], close: "Close " + kind, lang: lang, u: size[1] })
            return rows
        }
        function test_the_button_row_stays_in_its_column(data) {
            const u = data.u
            DeviceSettings.language = data.lang
            const words = ["Resume", data.close, "Try again"].map(source => qsTranslate("GamePageHeader", source))
            const header = makeHeader({ u: u })
            header.actions = words.map((w, i) => ({ key: "k" + i, text: w, primary: i === 0 }))
            const buttons = header.actionItems()
            compare(buttons.length, 3)
            const last = buttons[2]
            // The Row places the buttons on its next layout pass: wait until they follow their widths.
            tryVerify(() => Math.abs(last.x - (buttons[0].width + buttons[1].width + 2 * Theme.spaceM * u)) < 0.01)
            const right = last.mapToItem(header, last.width, 0).x
            const label = buttons.map(b => b.text + " " + Math.round(b.width / u)).join(", ")
            verify(right <= header.columnWidth + 0.01, "the row ends at " + (right / u).toFixed(1) + " u, past the " + header.columnWidth / u
                   + " u column (" + label + ")")
            verify(header.art.x - right >= Theme.spaceXl * u - 0.01, "the row is " + ((header.art.x - right) / u).toFixed(1)
                   + " u from the art, under spaceXl (" + label + ")")
            for (const b of buttons)
                verify(b.width >= 280 * u - 0.01, "a button keeps its 280 u minimum: " + b.text)
        }
    }
}
