import QtQuick
import QtTest
import RuyaKit

// RuyaKit as a dynamic QML module (ADR-015 A2, Kit-1a): this executable links neither the kit nor its
// plugin, so every type below comes from the shared build on the import path (tst_ruyakit.cpp). Nothing
// here registers a host provider: the kit's adapters (ThemeSource, Sfx, InputSource) run on their
// defaults, as in an app without a host. The hooks themselves are tested in tst_ruyakit_hooks.
Item {
    id: root
    // The singleton a probe object resolved last (resolves()).
    property var seenSingleton: null
    width: 640
    height: 360

    // AC4's button, declared so its type is known (test_a_press_without_a_sound_sink_is_silent).
    PrimaryButton {
        id: playButton
        text: "Play"
    }
    SignalSpy {
        id: acceptSpy
        target: playButton
        signalName: "accepted"
    }
    // RUY-1415: the icon-only SecondaryButton (04 §5.6 "Gear button").
    SecondaryButton {
        id: gearButton
        y: 100
        text: "App options"
        iconName: "settings"
    }

    // RUY-2088: a grid as the pages place it, in a place of any size, mirrored or not.
    Item {
        id: gridPlace
        height: 400
        // A Down the grid leaves unused (RUY-2167).
        property int downsPassedOn: 0
        Keys.onDownPressed: downsPassedOn++
        RowGrid {
            id: rowGrid
            height: parent.height
            placeWidth: gridPlace.width
            model: 24
            delegate: Item {
                width: rowGrid.itemWidth * rowGrid.u
                height: rowGrid.itemHeight * rowGrid.u
            }
        }
    }

    Component {
        id: otherWindow
        Window { width: 80; height: 60; visible: true }
    }

    // RUY-2082: a cover grid in a page's place at any UI size and overscan, as 04 §5.13 "Room" counts it: a top bar 92 u high
    // stays, the place starts 204 u under the safe area's top and ends 64 u above its foot.
    FocusScope {
        id: coverPage
        property real uiScale: 1
        property real area: 0.05
        readonly property real u: height / 1080 * uiScale
        width: 1920
        height: 1080
        Item {
            id: coverPlace
            x: coverPage.width * coverPage.area
            y: coverPage.height * coverPage.area + 204 * coverPage.u
            width: coverPage.width - 2 * x
            height: coverPage.height * (1 - coverPage.area) - 64 * coverPage.u - y
            CoverGrid {
                id: coverGrid
                u: coverPage.u
                topPad: Theme.spaceS
                headRoom: 112 * coverPage.u
                focus: true
                model: 24
                delegate: CoverCard {
                    required property int index
                    u: coverGrid.u
                    width: coverGrid.itemWidth * coverGrid.u
                    captionLines: coverGrid.captionLines
                    itemId: "item" + index
                    title: "Item " + index
                    focused: GridView.isCurrentItem && coverGrid.activeFocus
                }
            }
        }
    }

    // RUY-2166: the full name of a focused card, beside its hint bar.
    Item {
        id: nameHost
        width: 1000
        height: 200
        HintBar {
            id: nameHints
            y: 160
            hints: [{ action: "accept", text: "Open" }]
        }
        FocusedName {
            id: nameLine
            marginX: 20
            hintBar: nameHints
        }
    }

    Text { id: boxedLine }

    SignalSpy { id: lineSpy; signalName: "textChanged" }

    TestCase {
        name: "RuyaKit"
        when: windowShown

        // The QML types the build listed in the module's qmldir: [{ name, singleton }].
        function listedTypes() {
            const out = []
            const lines = kitProbe.qmldir().split("\n")
            for (let i = 0; i < lines.length; ++i) {
                const m = /^(singleton\s+)?([A-Z]\w*)\s+\d+\.\d+\s+\S+\.qml\s*$/.exec(lines[i].trim())
                if (m)
                    out.push({ name: m[2], singleton: m[1] !== undefined })
            }
            return out
        }

        // Values for the required properties of a type that has some (a theme set takes a theme's, a
        // setting row its kind, a line box its text, a focus return its modal).
        function requiredOf(name) {
            if (name === "SettingRow")
                return { kind: "page" }
            if (name === "GameHeader")
                return { topEdge: 78, shadeTop: 898 }
            if (name === "FillImage")
                return { areaWidth: 1920, areaHeight: 1080, dpr: 1 }
            if (name === "LineBox")
                return { line: boxedLine }
            if (name === "FocusReturn")
                return { owner: root }
            if (name === "DialogButtonRow")
                return { fullWidth: 1180 }
            if (name !== "ThemeSet")
                return {}
            const set = Themes.byKey(Themes.defaultKey)
            const o = { key: "probe", label: "Probe" }
            for (let i = 0; i < Themes.tokenNames.length; ++i)
                o[Themes.tokenNames[i]] = set[Themes.tokenNames[i]]
            return o
        }

        // Whether a singleton of the module resolves in a fresh object (not through this file's imports);
        // the instance is then in root.seenSingleton.
        function resolves(name) {
            root.seenSingleton = null
            const probe = Qt.createQmlObject("import QtQuick\nimport RuyaKit\nQtObject { Component.onCompleted: root.seenSingleton = " + name + " }", root, name)
            probe.destroy()
            return root.seenSingleton !== null && root.seenSingleton !== undefined
        }

        function test_loaded_from_the_shared_build() {
            verify(kitProbe.qmldir().indexOf("module RuyaKit") === 0, "the shared build wrote " + kitProbe.importDir + "/RuyaKit/qmldir")
            const from = kitProbe.codeFileOf(ThemeSource)
            verify(from.length > 0, "ThemeSource's code has a file")
            verify(from !== kitProbe.testExecutable(), "ThemeSource is not linked into the test: " + from)
            verify(from.toLowerCase().indexOf("ruyakit") >= 0, "ThemeSource comes from the RuyaKit library: " + from)
        }

        function test_every_listed_type_instantiates() {
            const types = listedTypes()
            verify(types.length >= 20, "the qmldir lists the kit's types (" + types.length + ")")
            for (let i = 0; i < types.length; ++i) {
                const t = types[i]
                if (t.singleton) {
                    verify(resolves(t.name), "singleton " + t.name)
                    continue
                }
                const c = Qt.createComponent("RuyaKit", t.name)
                compare(c.status, Component.Ready, t.name + ": " + c.errorString())
                const o = c.createObject(root, requiredOf(t.name))
                verify(o !== null, "type " + t.name)
                o.destroy()
            }
        }

        // The C++ singletons, which the qmldir does not list (its .qml lines are the QML types): the host
        // adapters and ArtPalette (RUY-1480), each from the shared build, the adapters on their defaults
        // without a host.
        function test_host_adapters_resolve_on_their_defaults() {
            for (const name of ["ThemeSource", "Sfx", "InputSource", "ArtPalette"]) {
                verify(resolves(name), "singleton " + name)
                const from = kitProbe.codeFileOf(root.seenSingleton)
                verify(from.toLowerCase().indexOf("ruyakit") >= 0, name + " comes from the RuyaKit library: " + from)
            }
            compare(ThemeSource.theme, Themes.defaultKey)
            compare(Theme.themeKey, Themes.defaultKey)
            compare(InputSource.activeFamily, "", "no press yet")
            compare(InputSource.confirmButton, "family")
        }

        // AC4 (RUY-1469): with no host sink, a kit button's press plays nothing and says nothing (no
        // warning, no error); the button still does its job. A cue reaching a sink: tst_ruyakit_hooks.
        function test_a_press_without_a_sound_sink_is_silent() {
            failOnWarning(/.*/)
            playButton.forceActiveFocus()
            verify(playButton.activeFocus, "the button has the focus")
            keyClick(Qt.Key_Return)
            compare(acceptSpy.count, 1, "Accept still fires")
        }

        // RUY-1415 (04 §5.6 "Gear button"): an icon-only secondary button is a circle `rowHeight` (84 u) across with
        // its glyph at `iconM` and no label; `text` is its accessible name; the glyph is filled while it has the focus.
        function test_an_icon_only_secondary_button_is_a_circle_with_its_glyph_data() {
            return [{ tag: "1080p", u: 1 }, { tag: "720p", u: 2 / 3 }]
        }
        function test_an_icon_only_secondary_button_is_a_circle_with_its_glyph(data) {
            gearButton.u = data.u
            compare(Theme.rowHeight, 84)
            fuzzyCompare(gearButton.width, 84 * data.u, 0.01, "84 u across")
            fuzzyCompare(gearButton.height, 84 * data.u, 0.01, "and as high: a circle")
            const face = findChild(gearButton, "buttonFace")
            fuzzyCompare(face.radius, face.width / 2, 0.01, "round")
            verify(!findChild(gearButton, "buttonLabel").visible, "no label is drawn")
            const icon = findChild(gearButton, "buttonIcon")
            verify(icon.visible, "the glyph is")
            compare(icon.name, "settings")
            compare(icon.size, Theme.iconM)
            compare(gearButton.Accessible.name, "App options", "the text is the accessible name")
            playButton.forceActiveFocus()
            verify(!icon.filled, "outlined at rest")
            gearButton.forceActiveFocus()
            verify(gearButton.activeFocus)
            verify(icon.filled, "filled while focused")
            compare(face.color, Theme.focusFill)
            playButton.forceActiveFocus()
            verify(!icon.filled, "outlined again when the focus leaves")
            gearButton.u = 1
        }

        // RUY-2088 (04 §5.2 "Left edge"): the first card stands on the edge of the grid's place and a row holds `columns`
        // cards, at every size: where the numbers don't come out even, a rounding error may not push the last card down.
        function test_a_grid_starts_at_the_edge_with_all_its_columns_data() {
            return [{ tag: "left to right", mirrored: false }, { tag: "mirrored", mirrored: true }]
        }
        function test_a_grid_starts_at_the_edge_with_all_its_columns(data) {
            gridPlace.LayoutMirroring.enabled = data.mirrored
            gridPlace.LayoutMirroring.childrenInherit = true
            for (const h of [720, 768, 900, 1080, 1200, 1440, 2160]) {
                for (const uiScale of [1, 1.25, 1.5, 2]) {
                    for (const overscan of [0, 0.02, 0.03, 0.05, 0.07, 0.1]) {
                        for (const cardWidth of [Theme.cardWidthHero, 264, 200]) {
                            gridPlace.width = h * 16 / 9 * (1 - 2 * overscan)
                            rowGrid.u = h / 1080 * uiScale
                            rowGrid.itemWidth = cardWidth
                            rowGrid.forceLayout()
                            const at = h + "p, " + uiScale + ", overscan " + overscan + ", cards " + cardWidth
                            const first = rowGrid.itemAtIndex(0)
                            const x = first.mapToItem(gridPlace, 0, 0).x
                            fuzzyCompare(data.mirrored ? gridPlace.width - x - first.width : x, 0, 0.5, at)
                            compare(rowGrid.itemAtIndex(rowGrid.columns - 1).y, first.y, at + ": the last column")
                            verify(rowGrid.itemAtIndex(rowGrid.columns).y > first.y, at + ": the next row")
                        }
                    }
                }
            }
        }

        // RUY-2167 (04 §5.2): Down from a column the short last row does not reach goes to its last card; every other Down
        // is the view's own. 600 items in 7 columns end on a row of 5 (595 to 599), 595 items on a full row.
        function test_down_reaches_the_last_card_of_a_short_last_row() {
            gridPlace.LayoutMirroring.enabled = false
            rowGrid.u = 1
            rowGrid.itemWidth = 100
            rowGrid.itemHeight = 100
            gridPlace.width = 7 * rowGrid.cellWidth - rowGrid.cellGap
            rowGrid.model = 600
            rowGrid.forceLayout()
            rowGrid.forceActiveFocus()
            compare(rowGrid.columns, 7)
            gridPlace.downsPassedOn = 0

            function down(from, to) {
                rowGrid.currentIndex = from
                keyClick(Qt.Key_Down)
                compare(rowGrid.currentIndex, to, "Down from " + from)
            }
            down(580, 587)          // a row further up: by column
            down(588, 595)          // the row above the last, a column the last row has: by column
            down(592, 599)          // its last such column
            down(593, 599)          // no card below: the last one
            down(594, 599)
            compare(gridPlace.downsPassedOn, 0, "the grid used every one")
            compare(rowGrid.rowsAbove() + rowGrid.wholeRows, 86, "the last row is scrolled into the clear zone")
            const card = rowGrid.currentItem
            verify(card.y + card.height - rowGrid.contentY <= rowGrid.clearBottom + 0.5, "the card is whole above the shade")
            // Held or pressed on: it stays on the last card, and Down goes on below the grid as before.
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            compare(rowGrid.currentIndex, 599)
            compare(gridPlace.downsPassedOn, 2)
            keyClick(Qt.Key_Up)
            compare(rowGrid.currentIndex, 592, "Up goes by column")
            down(596, 596)          // on the last row, not its end: no jump
            compare(gridPlace.downsPassedOn, 3)

            rowGrid.model = 595
            rowGrid.forceLayout()
            down(587, 594)          // a full last row: by column
            down(589, 589)          // on a full last row Down does not move
            rowGrid.model = 24
        }

        // RUY-2082 (04 §5.13 "Picture"): the cover; for a game the wide pictures after it, never for an app.
        function test_the_picture_of_a_card_data() {
            const wide = { tile: "t", card: "c", hero: "h", icon: "i" }
            return [{ tag: "a cover, a game", art: Object.assign({ cover: "v" }, wide), game: true, picture: "v" },
                    { tag: "a cover, an app", art: Object.assign({ cover: "v" }, wide), game: false, picture: "v" },
                    { tag: "a game's tile", art: wide, game: true, picture: "t" },
                    { tag: "a game's card", art: { cover: "", tile: "", card: "c", hero: "h" }, game: true, picture: "c" },
                    { tag: "a game's hero", art: { hero: "h" }, game: true, picture: "h" },
                    { tag: "an app's wide pictures", art: wide, game: false, picture: "" },
                    { tag: "an icon only", art: { icon: "i" }, game: true, picture: "" },
                    { tag: "nothing", art: {}, game: true, picture: "" },
                    { tag: "no map", art: null, game: true, picture: "" },
                    { tag: "undefined", art: undefined, game: false, picture: "" }]
        }
        function test_the_picture_of_a_card(data) {
            compare(CoverArt.pictureOf(data.art, data.game), data.picture)
        }

        // Where the first card's art stands in the page, the focus scale left out.
        function firstCardTop() {
            return coverGrid.mapToItem(coverPage, 0, 0).y + coverGrid.itemAtIndex(0).y - coverGrid.contentY
        }

        // RUY-2082 (04 §5.13 "Room"): the sizes at 5 % overscan, and that a focused card always lies whole between the top bar
        // and the shade, whatever the room.
        function test_the_room_of_a_cover_grid_data() {
            return [{ tag: "100 %", scale: 1, size: "medium", width: 264, columns: 6, lines: 2, rises: false },
                    { tag: "100 %, small", scale: 1, size: "small", width: 224, columns: 7, lines: 2, rises: false },
                    { tag: "125 %", scale: 1.25, size: "medium", width: 264, columns: 4, lines: 2, rises: true },
                    { tag: "125 %, small", scale: 1.25, size: "small", width: 224, columns: 5, lines: 2, rises: false },
                    { tag: "150 %", scale: 1.5, size: "medium", width: 223, columns: 4, lines: 1, rises: true },
                    { tag: "200 %", scale: 2, size: "medium", width: 119, columns: 6, lines: 1, rises: true },
                    { tag: "200 %, small", scale: 2, size: "small", width: 119, columns: 6, lines: 1, rises: true }]
        }
        function test_the_room_of_a_cover_grid(data) {
            for (const h of [1080, 720, 2160]) {
                coverPage.height = h
                coverPage.width = h * 16 / 9
                coverPage.uiScale = data.scale
                coverGrid.cardSize = data.size
                coverGrid.keepRaised = false
                playButton.forceActiveFocus()
                tryCompare(coverGrid, "raised", false)
                tryCompare(coverGrid, "headOpacity", 1, 2000, h + "p: at rest")
                compare(coverGrid.itemWidth, data.width)
                compare(coverGrid.columns, data.columns)
                compare(coverGrid.captionLines, data.lines)
                compare(coverGrid.rises, data.rises)
                tryVerify(() => Math.abs(firstCardTop() - (0.05 * h + 220 * coverPage.u)) < 0.5, 2000, h + "p: the first row at rest")
                coverGrid.forceActiveFocus()
                tryCompare(coverGrid, "raised", true)
                tryCompare(coverGrid, "headOpacity", data.rises ? 0 : 1)
                compare(coverGrid.itemWidth, data.width, "the focus does not change a card's size")
                const top = 0.05 * h + (data.rises ? 92 + 40 : 220) * coverPage.u
                tryVerify(() => Math.abs(firstCardTop() - top) < 0.5, 2000, h + "p: the first row with the focus")
            }
            coverGrid.cardSize = "medium"
        }

        function test_a_focused_card_is_whole_at_every_size() {
            coverPage.height = 1080
            coverPage.width = 1920
            coverGrid.forceActiveFocus()
            for (const scale of [1, 1.25, 1.5, 2]) {
                for (const area of [0, 0.03, 0.05, 0.1]) {
                    for (const size of ["medium", "small"]) {
                        coverPage.uiScale = scale
                        coverPage.area = area
                        coverGrid.cardSize = size
                        const at = scale + ", overscan " + area + ", " + size
                        tryVerify(() => coverGrid.headOpacity === (coverGrid.rises ? 0 : 1), 2000, at)
                        const u = coverPage.u, high = coverGrid.itemHeight * u, more = high * (Theme.focusScale - 1) / 2
                        tryVerify(() => Math.abs(firstCardTop() - 1080 * area - (coverGrid.rises ? 132 : 220) * u) < 0.5, 2000, at)
                        const top = firstCardTop()
                        verify(top - more >= 1080 * area + 92 * u, at + ": under the top bar")
                        verify(top + high + more <= 1080 * (1 - area) - (64 + Theme.spaceXxl) * u + 0.01, at + ": above the shade")
                        verify(coverGrid.itemWidth <= (size === "small" ? Theme.cardWidthCoverSmall : Theme.cardWidthCover), at + ": never larger than asked")
                    }
                }
            }
            coverPage.area = 0.05
            coverGrid.cardSize = "medium"
        }

        // The row above the first whole one: the end of its caption lies in the grid's top room, and is not drawn.
        function test_the_row_above_leaves_nothing_in_view() {
            coverPage.height = 1080
            coverPage.width = 1920
            coverPage.uiScale = 1
            coverPage.area = 0.05
            coverGrid.cardSize = "medium"
            coverGrid.currentIndex = 0
            coverGrid.forceActiveFocus()
            const opacityAt = i => coverGrid.opacityOf(coverGrid.itemAtIndex(i).y, coverGrid.itemHeight * coverGrid.u, i === coverGrid.currentIndex)
            tryVerify(() => opacityAt(0) === 1 && opacityAt(6) === Theme.peekOpacity, 2000)
            const top = coverGrid.contentY
            coverGrid.currentIndex = 6
            tryVerify(() => Math.abs(coverGrid.contentY - top - (coverGrid.itemHeight + coverGrid.gap) * coverGrid.u) < 0.5, 2000, "one row further")
            verify(coverGrid.itemAtIndex(0).y + coverGrid.itemHeight * coverGrid.u > coverGrid.contentY, "it reaches into the grid")
            compare(opacityAt(0), 0)
            compare(opacityAt(6), 1)
            coverGrid.currentIndex = 0
        }

        // The grid stays risen under a menu and under another page, and comes down when the focus goes elsewhere on its page.
        function test_a_risen_grid_stays_until_the_focus_leaves_it() {
            coverPage.height = 1080
            coverPage.width = 1920
            coverPage.uiScale = 1.25
            coverGrid.forceActiveFocus()
            tryCompare(coverGrid, "raised", true)
            tryCompare(coverGrid, "headOpacity", 0)
            coverGrid.keepRaised = true
            playButton.forceActiveFocus()
            wait(0)
            compare(coverGrid.raised, true, "a menu has the focus")
            coverGrid.keepRaised = false
            tryCompare(coverGrid, "headOpacity", 1, 2000, "the menu is gone and the focus is elsewhere")
            coverGrid.forceActiveFocus()
            tryCompare(coverGrid, "headOpacity", 0)
            coverPage.visible = false
            playButton.forceActiveFocus()
            wait(0)
            compare(coverGrid.raised, true, "another page lies over it")
            coverPage.visible = true
            coverGrid.forceActiveFocus()
            wait(0)
            compare(coverGrid.headOpacity, 0, "and it comes back as it was")
            playButton.forceActiveFocus()
            tryCompare(coverGrid, "headOpacity", 1)
            verify(coverGrid.peeks(coverGrid.itemAtIndex(0).y, coverGrid.itemHeight * coverGrid.u, true), "at rest the current card is cut as its neighbours are")
            coverGrid.model = 0
            coverGrid.forceActiveFocus()
            wait(0)
            compare(coverGrid.raised, false, "an empty grid leaves the title")
            coverGrid.model = 24
            tryCompare(coverGrid, "headOpacity", 0, 2000, "until its cards are there")
            coverPage.uiScale = 1
        }

        // Another window takes the activation: no item has the focus then, and the page must not move under that window.
        function test_a_risen_grid_stays_while_the_window_is_inactive() {
            coverPage.height = 1080
            coverPage.width = 1920
            coverPage.uiScale = 1.25
            coverGrid.forceActiveFocus()
            tryCompare(coverGrid, "headOpacity", 0)
            const other = createTemporaryObject(otherWindow, root)
            other.requestActivate()
            tryVerify(() => other.active && !coverGrid.activeFocus, 2000, "the other window is active")
            wait(0)
            compare(coverGrid.raised, true, "it stays risen")
            compare(coverGrid.headOpacity, 0)
            other.destroy()
            root.Window.window.requestActivate()
            tryVerify(() => coverGrid.activeFocus, 2000, "the page is back")
            wait(0)
            compare(coverGrid.raised, true)
            playButton.forceActiveFocus()
            tryCompare(coverGrid, "headOpacity", 1, 2000, "and it still comes down when the focus leaves it")
            coverPage.uiScale = 1
        }

        function test_the_focused_name_keeps_its_brackets_data() {
            // Too long for 960 px in every font: Linux's letters are narrower than those of the offscreen run on Windows.
            const longName = "A name that is far too long for the line".repeat(4)
            const longTail = " (Europe, Australia) (En,Fr,De,Es,It,Nl,Pt,Sv,No,Da,Fi) (Rev 1)".repeat(4)
            return [
                { tag: "short", full: "Alpha (USA)", name: "Alpha", tail: " (USA)" },
                { tag: "long", full: longName + " (Europe) (Rev 1)", name: longName, tail: " (Europe) (Rev 1)" },
                { tag: "long brackets", full: "Alpha" + longTail, name: "Alpha", tail: longTail },
                { tag: "nested", full: "Alpha (USA) (Rev (1))", name: "Alpha", tail: " (USA) (Rev (1))" },
                { tag: "unclosed", full: "Alpha (USA) (Rev 1", name: "Alpha", tail: " (USA) (Rev 1" },
                { tag: "square", full: "Alpha (USA) [b1]", name: "Alpha", tail: " (USA) [b1]" },
                { tag: "in the middle", full: "Alpha (Beta) Gamma (USA)", name: "Alpha (Beta) Gamma", tail: " (USA)" },
                { tag: "none", full: "Alpha", name: "Alpha", tail: "" },
                { tag: "brackets only", full: "(USA)", name: "(USA)", tail: "" }
            ]
        }
        function test_the_focused_name_keeps_its_brackets(data) {
            const line = findChild(nameLine, "focusedNameLine")
            nameLine.fullName = data.full
            compare([line.name, line.tail], [data.name, data.tail])
            verify(nameLine.visible)
            verify(line.text.endsWith(data.tail), line.text)
            verify(line.contentWidth <= 961, "between the margins")
            compare(line.text === data.full && !line.truncated, !data.tag.startsWith("long"))
            compare(line.truncated, data.tag === "long brackets", "cut in its middle only when the brackets alone are too wide")
            compare(nameLine.y + nameLine.height, 160 - Theme.spaceS)
            nameLine.fullName = ""
            verify(!nameLine.visible)
        }

        // A step to another name is one measurement: the name never stands with the old one's tail.
        function test_a_step_sets_the_line_once() {
            const line = findChild(nameLine, "focusedNameLine")
            nameLine.fullName = "Alpha (USA)"
            lineSpy.target = line
            lineSpy.clear()
            nameLine.fullName = "Beta (Europe) (Rev 1)"
            compare(line.text, "Beta (Europe) (Rev 1)")
            compare(lineSpy.count, 1)
            lineSpy.target = null
            nameLine.fullName = ""
        }

        // The line stands at the left edge for a right-to-left name too, and has no place without a hint bar.
        function test_the_focused_names_place() {
            nameLine.fullName = "שלום (USA)"
            compare(findChild(nameLine, "focusedNameLine").effectiveHorizontalAlignment, Text.AlignLeft)
            verify(nameLine.visible)
            nameLine.hintBar = null
            verify(!nameLine.visible)
            nameLine.hintBar = nameHints
            nameLine.fullName = ""
        }

        // A phase of a later service is a job that runs, not a copy (RUY-1877).
        function test_an_unknown_import_phase_has_neutral_words() {
            compare(ImportWords.line("verify", 1000000, 2000000, 0, 0), "Working…")
            verify(ImportWords.line("copy", 1000000, 2000000, 0, 0).startsWith("Copying"))
            // RUY-2298: a move and a check have words of their own, whatever their phase.
            verify(ImportWords.line("copy", 1200000000, 7800000000, 0, 300, "rom-move").startsWith("Moving games · " + Format.bytes(1200000000)))
            compare(ImportWords.line("scan", 0, 0, 0, 0, "rom-check"), "Looking for games")
            compare(["internal", "a", "b"].map((l, i) => ImportWords.goesTo(l, ["", "", "SANDISK"][i])), ["To this console", "To the USB drive", "To SANDISK"])
        }

        // The guide's page (docs/developers/cover-cards.md) is this file.
        function test_the_sample_page() {
            failOnWarning(/TypeError/)
            const component = Qt.createComponent("../../../samples/kit-covers/CoverWall.qml")
            compare(component.status, Component.Ready, component.errorString())
            const icon = Qt.resolvedUrl("fixtures/icon-orange.png").toString()
            const page = createTemporaryObject(component, root, { width: 1920, height: 1080, focus: true, items: [
                { id: "a", title: "Alpha", game: true, art: { cover: icon, hero: "x" } },
                { id: "b", title: "Beta", game: false, art: { hero: "x", icon: icon } },
                { id: "c", title: "Gamma", game: false, art: null }] })
            verify(page)
            page.forceActiveFocus()
            const grid = page.Window.activeFocusItem.GridView.view    // a grid hands the focus to its current card
            compare(grid.count, 3, "the grid has the focus")
            compare(grid.columns, 6)
            const cards = [0, 1, 2].map(i => grid.itemAtIndex(i))
            fuzzyCompare(cards[0].mapToItem(page, 0, 0).x + cards[0].width * 0.04, 96, 11, "in line with the title")
            compare(cards.map(c => c.picture), [icon, "", ""])
            tryVerify(() => findChild(cards[1], "artIcon").visible, 5000, "an app with an icon is an icon card")
            tryVerify(() => findChild(cards[2], "artMonogram").visible)
            const seen = []
            page.opened.connect(id => seen.push(id))
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            compare(seen, ["b"])
            keyClick(Qt.Key_Enter)
            compare(seen, ["b", "b"])
            tryCompare(cards[1], "scale", Theme.focusScale)
            page.items = []
            keyClick(Qt.Key_Return)
            compare(seen, ["b", "b"], "an empty grid opens nothing")
        }
    }
}
