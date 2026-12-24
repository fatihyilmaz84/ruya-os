import QtQuick
import QtTest
import RuyaShell

// The kit's GameHeader (04 §5.16, RUY-2152): where the cover, the lines and the buttons stand at every UI size and screen, what
// gives way when there is no room, the title's two steps, and what it tells the artwork behind it. Its buttons as controls
// (focus, dimmed, keyed) are in tst_kitgallery.
Item {
    id: host
    width: 1920
    height: 1080

    // The header where a page puts it: the first block of a column whose view is the whole screen.
    Component {
        id: screenComponent
        Rectangle {
            id: screen
            property real ui: 1
            property real area: 0.05
            property string picture: ""
            readonly property real u: height / 1080 * ui
            readonly property real marginX: width * area
            readonly property real marginY: height * area
            readonly property alias header: head
            readonly property real shadeTop: hintShade.y
            width: 1920
            height: 1080
            color: Theme.background

            PageArtwork {
                anchors.fill: parent
                u: screen.u
                picture: screen.picture
                cover: head.cover.picture
                textRight: head.x + head.textRight
                textTop: head.textTop
                coverBottom: head.coverBottom
            }
            GameHeader {
                id: head
                x: screen.marginX
                width: screen.width - 2 * screen.marginX
                u: screen.u
                topEdge: screen.marginY + 24 * screen.u
                shadeTop: screen.shadeTop
                itemId: "org.example.Lantern"
            }
            // The first block, to see how much of it is on the first screen.
            Text {
                x: head.x
                y: head.height + Theme.spaceXxl * screen.u
                text: DeviceSettings.language === "tr" ? "Bilgiler" : "Information"
                color: Theme.text
                font.pixelSize: Theme.typeHeadline * screen.u
                font.weight: Theme.weightDemiBold
            }
            HintShade {
                id: hintShade
                u: screen.u
                marginY: screen.marginY
                hintBar: hintBar
            }
            HintBar {
                id: hintBar
                x: screen.marginX
                y: screen.height - screen.marginY - height
                u: screen.u
                hints: [{ action: "accept", text: DeviceSettings.language === "tr" ? "Seç" : "Select" },
                        { action: "back", text: DeviceSettings.language === "tr" ? "Geri" : "Back" }]
            }
        }
    }

    TestCase {
        id: tc
        name: "GameHeader"
        when: windowShown

        readonly property string portrait: artFixtures + "/romcover.png"
        readonly property string wide: artFixtures + "/widehd.png"
        readonly property string longName: "The Long Road Home: Tales of the Ninth Lantern and the Keepers of the Drift"

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            failOnWarning(/Binding loop/)
        }
        function cleanup() {
            DeviceSettings.language = "en"
            DeviceSettings.reducedMotion = false
            DeviceSettings.theme = "dreamglass"
        }

        function make(props, headerProps) {
            const screen = createTemporaryObject(screenComponent, host, props ?? {})
            verify(screen)
            set(screen, Object.assign({ title: "Tin Harbor", facts: ["Super Nintendo", "2.0 MB"], actions: buttons(["Play"]) }, headerProps ?? {}))
            return screen
        }
        function set(screen, headerProps) {
            for (const key of Object.keys(headerProps))
                screen.header[key] = headerProps[key]
            settle(screen)
        }
        // The positioners have placed their items.
        function settle(screen) {
            tryVerify(() => !isPolishScheduled(part(screen, "gameHeaderLines")) && !isPolishScheduled(part(screen, "gameHeaderButtonRow"))
                            && !isPolishScheduled(part(screen, "gameHeaderStatus")) && !isPolishScheduled(part(screen, "gameHeaderBadges")), 2000)
        }
        function part(screen, name) { return findChild(screen.header, name) }

        function buttons(words) {
            return words.map((w, i) => w === "gear" ? { key: "options", text: "Game options", icon: "settings", name: "b" + i }
                                                    : { key: "k" + i, text: w, primary: i === 0, name: "b" + i })
        }
        // Real sentences: one line each at 1080p, in the wider language.
        readonly property var sentences: ["Snes9x ile oynanır; Super Nintendo oyunları için varsayılan.",
                                          "Oynatılamıyor: Lanternfall (Disc 2).cue eksik.", "Oyunun sürücüsünü takın."]
        function lines(n) {
            return tc.sentences.slice(0, n).map((t, i) => ({ text: t, name: "line" + i }))
        }

        // The longest button rows there are, in Turkish, from the shell's own translations: a running game that can resume while
        // the Store is down, with its game options (RUY-1616), and the ROM Manager's three.
        function longestRows() {
            DeviceSettings.language = "tr"
            const shell = ["Resume", "Close game", "Try again"].map(source => qsTranslate("GamePageHeader", source))
            verify(shell[0] !== "Resume", "the Turkish catalogue is in")
            return [buttons(shell.concat(["gear"])), buttons(["Oyna", "Eşleştir…", "Sil…"])]
        }

        // ---- where things stand -----------------------------------------------------------------------

        function test_geometry_data() {
            const rows = []
            for (const size of [[1280, 720], [1920, 1080], [2560, 1440], [3840, 2160]])
                for (const ui of [1, 1.1, 1.25, 1.5, 1.75, 2])
                    // Not 200 % with a wide safe area: its column is 768, and four buttons need up to 822 (RUY-2153, handed to the lead).
                    for (const area of ui < 2 ? [0.05, 0.1] : [0.05])
                        rows.push({ tag: size[1] + "p " + ui * 100 + " %" + (area > 0.05 ? ", safe area 10 %" : ""), w: size[0], h: size[1], ui: ui, area: area })
            return rows
        }
        function test_geometry(data) {
            const rows = longestRows()
            const screen = make({ width: data.w, height: data.h, ui: data.ui, area: data.area })
            const head = screen.header
            const u = screen.u
            // 04 §5.16 "Cover", in design px of this UI size.
            const vh = 1080 / data.ui, top = vh * data.area + 24, shade = vh * (1 - data.area) - 128
            const bottom = Math.max(shade - 196, Math.min(top + 300, shade - 28))
            const shown = data.ui < (data.area > 0.05 ? 1.5 : 1.75)
            const headingFits = bottom + 88 <= shade
            const height = Math.min(396, bottom - top)
            fuzzyCompare(head.coverBottom / u, shown || headingFits ? bottom : shade - 28, 1)
            compare(headingFits, data.ui < (data.area > 0.05 ? 1.75 : 2), "a heading fits under it")
            compare(head.height, head.coverBottom)
            compare(head.cover.visible, shown, "the cover gives way at 175 and 200 %, and at 150 % with a wide safe area")
            if (head.cover.visible) {
                fuzzyCompare(head.cover.width, height * 2 / 3 * u, 1)
                fuzzyCompare(head.cover.height, height * u, 1)
                fuzzyCompare(head.cover.y + head.cover.height, head.coverBottom, 0.01)
                fuzzyCompare(head.textX, head.cover.x + head.cover.width + Theme.spaceXl * u, 0.01)
                fuzzyCompare(head.textWidth, 840 * u, 0.01, "the whole text column")
            } else {
                compare(head.textX, 0)
            }
            fuzzyCompare(head.textWidth, Math.min(840 * u, head.width - head.textX), 0.01)

            for (const actions of rows) {
                for (const title of ["Moss Run", tc.longName]) {
                    for (let n = 0; n <= 3; ++n) {
                        const badges = n % 2 === 0 ? [] : [{ text: "Unavailable", name: "gone" }]
                        set(screen, { title: title, actions: actions, status: lines(n), badges: badges, summary: n === 0 ? tc.longName : "" })
                        checkPlaces(screen, `"${title.slice(0, 8)}", ${actions.length} buttons, ${n} lines, ${badges.length} badges: `)
                    }
                }
            }
        }
        // What holds whatever the header shows.
        function checkPlaces(screen, at) {
            const head = screen.header
            const u = screen.u
            const row = head.actionItems()
            for (const b of row) {
                const box = b.mapToItem(head, 0, 0, b.width, b.height)
                fuzzyCompare(box.y + box.height, head.coverBottom, 0.01, at + "the buttons stand on the cover's bottom edge")
                verify(box.x >= head.textX - 0.01 && box.x + box.width <= head.width + 0.01, at + "a button ends at " + (box.x + box.width) / u + " of " + head.width / u)
                verify(b.iconOnly === true || b.width >= b.implicitWidth - 2 * (Theme.spaceXl - Theme.spaceS) * u, at + "a button has room for its word")
            }
            const block = part(screen, "gameHeaderLines")
            tryVerify(() => Math.abs(block.y + block.height + Theme.spaceM * u - (head.coverBottom - Theme.rowHeight * u)) < 0.01, 2000,
                      at + "the lines end over the buttons")
            verify(head.textTop >= head.topEdge - 0.5, at + "the text rises to " + head.textTop / u + ", above " + head.topEdge / u)
            verify(head.textRight <= head.width + 0.01, at + "the text ends on the page")
            for (const label of [head.titleLabel, head.factsLabel, head.summaryLabel, ...[0, 1, 2].map(i => part(screen, "line" + i))]) {
                if (label && label.visible)
                    verify(head.textX + label.contentWidth <= head.textRight + 0.01, at + "textRight is the widest line's")
            }
            verify(head.titleLabel.visible, at + "the title always shows")
        }

        // The numbers of the design at 1080p, from the screen's own corner.
        function test_the_first_screen_at_1080p() {
            const screen = make({}, { actions: buttons(["Play", "gear"]) })
            const head = screen.header
            compare(screen.shadeTop, 898)
            compare(head.cover.mapToItem(screen, 0, 0, head.cover.width, head.cover.height), Qt.rect(96, 306, 264, 396))
            compare(head.cover.radius, Theme.radiusM)
            const play = head.actionItems()[0]
            compare(play.mapToItem(screen, 0, 0).x, 408)
            compare(play.mapToItem(screen, 0, 0).y, 618)
            compare(head.textWidth, 840)
            const facts = head.factsLabel.parent.mapToItem(screen, 0, head.factsLabel.parent.height).y
            compare(facts, 618 - Theme.spaceM)
        }

        // The lines stand in the design's line boxes, whatever the font needs: a platform whose font is a pixel higher moves nothing.
        function test_the_lines_take_their_line_boxes_not_the_fonts_height() {
            const screen = make({}, { summary: "A harbour town, a lantern and a very long night.", status: lines(2) })
            const block = part(screen, "gameHeaderLines")
            const wanted = 110 + (8 + 36) + (16 + 40) + (16 + 30 + 8 + 30)
            compare(block.height, wanted)
            for (const [label, box] of [[screen.header.factsLabel, 8 + 36], [screen.header.summaryLabel, 16 + 40], [part(screen, "line0"), 30], [part(screen, "line1"), 30]]) {
                verify(label.visible)
                label.font.pixelSize = 38
                label.text = "Tin"
                verify(label.height > box, "a font higher than the line box: " + label.height)
            }
            settle(screen)
            compare(block.height, wanted)
            compare(screen.header.roomStep, 0)
        }

        // A 10 % safe area: the cover moves up with the hint shade and keeps its size.
        function test_a_wide_safe_area_keeps_the_cover_whole() {
            const screen = make({ area: 0.1 })
            compare(screen.header.coverBottom, 844 - 196)
            compare(screen.header.cover.height, 396)
        }

        function test_without_buttons_the_lowest_line_stands_on_the_edge() {
            const screen = make({}, { actions: [], status: lines(1) })
            const block = part(screen, "gameHeaderLines")
            verify(!part(screen, "gameHeaderButtons").visible)
            tryCompare(block, "y", screen.header.coverBottom - block.height)
        }

        // ---- the buttons' widths ------------------------------------------------------------------------

        // 280 at least; where the row is too narrow for that, all as wide as they can be; the gear stays a circle.
        function test_the_buttons_share_a_narrow_row() {
            const screen = make({}, { actions: buttons(["Oyna", "Eşleştir…", "Sil…", "gear"]) })
            const row = () => screen.header.actionItems()
            verify(row().slice(0, 3).every(b => b.width === 280))
            compare(row()[3].width, Theme.rowHeight)
            screen.ui = 1.5
            const u = screen.u
            verify(row().slice(0, 3).every(b => b.width < 280 * u && b.width >= b.implicitWidth))
            fuzzyCompare(row()[0].width, row()[2].width, 0.01, "still alike")
            compare(row()[3].width, Theme.rowHeight * u)
            const last = row()[3]
            tryVerify(() => last.mapToItem(screen.header, last.width, 0).x > screen.header.width - 4 * u, 2000, "the row is used to its end")
        }

        // ---- the title ----------------------------------------------------------------------------------

        // One line of `typeHero`, else `typeDisplay` on up to two lines, then an ellipsis: nothing between them.
        function test_the_title_has_two_steps() {
            const screen = make()
            const title = screen.header.titleLabel
            compare(title.font.pixelSize, Theme.typeHero)
            compare(title.parent.height, 110)
            let word = "Tin Harbor"
            for (let i = 0; i < 40; ++i) {
                word += "n"
                screen.header.title = word
                verify(title.font.pixelSize === Theme.typeHero || title.font.pixelSize === Theme.typeDisplay)
                verify(title.contentWidth <= screen.header.textWidth, word)
                if (title.font.pixelSize === Theme.typeHero)
                    verify(!title.truncated && title.lineCount === 1)
            }
            screen.header.title = "The Long Road Home: Tales of the Ninth Lantern"
            compare(title.font.pixelSize, Theme.typeDisplay)
            compare(title.lineCount, 2)
            compare(title.parent.height, 154)
            verify(!title.truncated)
            screen.header.title = tc.longName + " " + tc.longName
            compare(title.lineCount, 2)
            verify(title.truncated)
            screen.header.title = "<b>Moss</b>"
            compare(title.textFormat, Text.PlainText)
        }

        // ---- facts, status lines, badges ------------------------------------------------------------------

        function test_a_fact_without_a_value_goes_with_its_dot() {
            const screen = make({}, { facts: ["PlayStation", "", undefined, "2 discs"] })
            compare(screen.header.factsLabel.text, "PlayStation · 2 discs")
            const top = screen.header.textTop
            set(screen, { facts: ["", null] })
            verify(!screen.header.factsLabel.visible)
            tryVerify(() => screen.header.textTop > top, 2000, "and an empty line takes no room")
        }

        function test_only_the_latest_two_status_lines_show() {
            const screen = make({}, { status: lines(3) })
            const shown = () => [0, 1, 2].filter(i => part(screen, "line" + i).visible)
            compare(shown(), [1, 2])
            const first = part(screen, "line0")
            verify(part(screen, "line1").mapToItem(host, 0, 0).y < part(screen, "line2").mapToItem(host, 0, 0).y, "the latest is the lowest")
            screen.header.status = lines(3).map((s, i) => Object.assign(s, { shown: i !== 1 }))
            compare(shown(), [0, 2], "a line that does not show takes no place")
            compare(part(screen, "line0"), first, "and the lines keep their items")
        }

        function test_a_red_badge_comes_first() {
            const screen = make({}, { badges: [{ text: "Running", kind: "success", name: "running" }, { text: "Update", name: "update" },
                                               { text: "Unverified", kind: "error", name: "red" }] })
            const x = name => part(screen, name).x
            tryVerify(() => x("red") === 0 && x("red") < x("running") && x("running") < x("update"), 2000)
            verify(part(screen, "red").solid, "every badge has a ground of its own on artwork")
            compare(part(screen, "running").height, part(screen, "red").height)
        }

        // The owner's own items: between the summary and the status lines, as wide as the text.
        function test_the_slot_stands_over_the_status_lines() {
            const screen = createTemporaryObject(slotComponent, host)
            const at = name => findChild(screen, name).mapToItem(screen, 0, 0).y
            tryVerify(() => at("gameHeaderSummary") < at("slotBar") && at("slotBar") < at("slotLine") && at("slotLine") < at("gameHeaderButtons"), 2000)
            compare(findChild(screen, "slotBar").width, screen.textWidth)
            fuzzyCompare(screen.textRight, screen.textX + screen.textWidth, 0.01, "the bar is a line of the header")
            const top = screen.textTop
            findChild(screen, "slotBar").visible = false
            tryVerify(() => Math.abs(screen.textTop - top - Theme.spaceM - Theme.spaceS) < 0.01, 2000, "hidden, it takes no room")
        }
        Component {
            id: slotComponent
            GameHeader {
                width: 1728
                topEdge: 78
                shadeTop: 898
                title: "Harbor Lights"
                summary: "Sail, trade and light the lamps."
                actions: [{ key: "a", text: "Downloading…", primary: true }]
                status: [{ text: "42 %", name: "slotLine" }]
                ProgressBar {
                    objectName: "slotBar"
                    width: parent.width
                    value: 0.42
                }
            }
        }

        // ---- the cover ------------------------------------------------------------------------------------

        // The card's rule (CoverArt.pictureOf): the cover, a game's wide picture, the icon, the letter.
        function test_the_cover_is_the_cards() {
            const screen = make({}, { art: { cover: tc.portrait, hero: tc.wide } })
            const cover = screen.header.cover
            verify(!screen.header.game, "an app until the page says it is a game, as the card")
            screen.header.game = true
            compare(cover.picture, tc.portrait)
            compare(screen.header.coverPicture, tc.portrait)
            compare(screen.header.coverTop, cover.y)
            tryVerify(() => cover.pictureShown, 20000)
            verify(!cover.fitted)
            screen.header.art = { hero: tc.wide }
            compare(cover.picture, tc.wide)
            tryVerify(() => cover.pictureShown, 20000)
            verify(!cover.fitted, "fills the cover")
            screen.header.game = false
            compare(cover.picture, "", "an app's wide picture is never cropped into a cover")
            screen.header.art = { icon: tc.portrait }
            tryVerify(() => cover.iconShown, 20000)
            screen.header.art = null
            verify(findChild(cover, "artMonogram").visible)
            compare(findChild(cover, "artMonogram").text, "T")
        }

        // The card has decoded this picture already: the page asks for the same pixels.
        function test_the_cover_is_decoded_at_the_cards_size() {
            const card = createTemporaryQmlObject("import RuyaShell; CoverCard { }", host)
            const size = make().header.cover.decodeSize
            compare(size, card.decodeSize)
            const px = Theme.focusScale * tc.Screen.devicePixelRatio
            compare(size, Qt.size(Math.ceil(264 * px), Math.ceil(396 * px)), "as large as the focused card draws it")
            compare(make().header.cover.iconShare, card.iconShare)
        }

        // ---- room -----------------------------------------------------------------------------------------

        // 200 %, step by step (04 §5.16 "Room"): the summary, the title's second line, the facts, the older line, the badges but
        // not a red one.
        function test_what_gives_way_and_in_which_order() {
            const screen = make({ ui: 2 }, { title: "Moss Run", summary: "A short one." })
            const head = screen.header
            compare(head.roomStep, 1)
            verify(!head.summaryLabel.visible && head.factsLabel.visible)
            compare(head.titleLabel.font.pixelSize, Theme.typeHero * 2)
            set(screen, { title: tc.longName, status: lines(1), summary: "" })
            compare(head.roomStep, 2)
            compare(head.titleLabel.lineCount, 1)
            verify(head.titleLabel.truncated && head.factsLabel.visible)
            const badges = [{ text: "Unavailable", name: "gone" }, { text: "Unverified", kind: "error", name: "red", shown: false }]
            set(screen, { badges: badges })
            compare(head.roomStep, 3)
            verify(!head.factsLabel.visible && part(screen, "gone").visible && part(screen, "line0").visible)
            set(screen, { status: lines(2) })
            compare(head.roomStep, 4)
            verify(!part(screen, "line0").visible && part(screen, "line1").visible, "the latest stays")
            const wrapped = [{ text: tc.sentences[0] + " " + tc.sentences[1], name: "line0" }]
            set(screen, { status: wrapped })
            compare(head.roomStep, 5)
            verify(!part(screen, "gameHeaderBadges").visible)
            verify(head.textTop >= head.topEdge)
            set(screen, { badges: badges.map(b => Object.assign({}, b, { shown: true })) })
            verify(part(screen, "red").visible && !part(screen, "gone").visible, "a red badge never goes")
            screen.ui = 1
            compare(head.roomStep, 0, "with room again it is all there")
            verify(head.factsLabel.visible && part(screen, "gone").visible)
        }

        // A page with a top bar gives the gap under it (`spareTop`), then the status line, which it says another way. Without that
        // room the header stops at the badges, as before.
        function test_what_a_page_with_a_bar_gives() {
            const screen = make({ ui: 2 }, { title: tc.longName, status: lines(1) })
            const head = screen.header
            const free = (head.coverBottom - 84 * screen.u - Theme.spaceM * screen.u) - head.topEdge
            // Room for all but 10 u of what never goes: the title's line and the status line's box.
            const least = (77 + 30 + Theme.spaceS) * screen.u
            head.topEdge += free - least + 10 * screen.u
            settle(screen)
            compare(head.roomStep, 5, "no spare room: it stops")
            verify(part(screen, "line0").visible && head.lostStatus === null)
            head.spareTop = Theme.spaceM * screen.u
            settle(screen)
            compare(head.roomStep, 6)
            verify(part(screen, "line0").visible && head.lostStatus === null)
            verify(head.textTop < head.topEdge && head.textTop >= head.topEdge - head.spareTop, "in the gap")
            head.topEdge += head.spareTop
            settle(screen)
            compare(head.roomStep, 7)
            verify(!part(screen, "line0").visible)
            compare(head.lostStatus?.name, "line0", "the page is told which one")
            verify(head.textTop >= head.topEdge - head.spareTop)
            // A line that says what no button can stays: the buttons go lower by what it lacks, no more.
            const foot = head.coverBottom
            set(screen, { status: [Object.assign({}, lines(1)[0], { keep: true })] })
            verify(part(screen, "line0").visible && head.lostStatus === null)
            fuzzyCompare(head.coverBottom - foot, 10 * screen.u, 1)
            verify(head.textTop >= head.topEdge - head.spareTop - 1)
            set(screen, { status: lines(1) })
            compare(head.coverBottom, foot)
            compare(head.roomStep, 7)
            head.spareTop = 0
            settle(screen)
            compare(head.roomStep, 5)
            verify(part(screen, "line0").visible, "the ROM Manager's never goes")
        }

        // Why the primary button is dimmed: while its line shows, the hint bar names no A; when it has gone, whatever took its place, the page
        // is told the reason and the A stays.
        function test_the_reason_that_went_for_want_of_room() {
            const status = [{ text: "The reason", name: "reason", reason: true }, { text: "Something else", name: "other" }]
            const screen = make({ ui: 2 }, { title: "Short", status: status,
                actions: [{ key: "play", text: "Play", primary: true, dimmed: true, name: "dim" }, { key: "more", text: "More", dimmed: true, name: "more" }] })
            const head = screen.header
            const hints = [{ action: "accept", text: "Select" }, { action: "back", text: "Back" }]
            const verbs = name => ControlState.resolveHints(part(screen, name), hints).map(h => h.action).join("|")
            verify(part(screen, "reason").visible)
            compare(head.unseenReason, null)
            compare(verbs("dim"), "back")
            head.topEdge = part(screen, "gameHeaderButtons").y - 160 * screen.u
            settle(screen)
            verify(head.roomStep >= 4 && !part(screen, "reason").visible && part(screen, "other").visible, "step " + head.roomStep)
            compare(head.unseenReason?.name, "reason")
            compare(verbs("dim"), "accept|back")
            compare(verbs("more"), "back", "the reason is the primary button's")
            head.status = [Object.assign({}, status[0], { shown: false }), status[1]]
            compare(head.unseenReason, null, "a line that is not said is no reason")
            compare(verbs("dim"), "back")
        }

        // A page may let "Room" start further on: there is room for all of it, and it goes anyway.
        function test_a_page_starts_room_further_on() {
            const screen = make({ ui: 1 }, { title: "Short", facts: ["A maker"], summary: "A summary", status: lines(2) })
            const head = screen.header
            compare(head.roomStep, 0)
            const top = head.textTop
            head.leastStep = 3
            settle(screen)
            compare(head.roomStep, 3)
            verify(!head.factsLabel.visible && !head.summaryLabel.visible && head.titleLabel.visible)
            verify(part(screen, "line0").visible && part(screen, "line1").visible)
            verify(head.textTop > top)
        }

        // Nothing goes while it fits to the pixel, badge or not; what is 2 u too high goes.
        function test_an_exact_fit_keeps_everything_data() {
            return [{ tag: "no badge", badges: [] }, { tag: "a badge", badges: [{ text: "Running", name: "running" }] }]
        }
        function test_an_exact_fit_keeps_everything(data) {
            const screen = make({}, { summary: "A short one.", status: lines(2), badges: data.badges })
            const head = screen.header
            compare(head.roomStep, 0)
            const top = head.textTop
            const bottom = head.coverBottom
            head.topEdge = top
            compare(head.coverBottom, bottom, "the room is the only thing that changed")
            compare(head.roomStep, 0)
            head.topEdge = top + 2
            compare(head.roomStep, 1)
        }

        // The shade behind the text ends with the title when that is the widest line.
        function test_the_text_right_is_the_titles() {
            const screen = make({}, { title: tc.longName, facts: [] })
            const head = screen.header
            const play = head.actionItems()[0]
            verify(head.titleLabel.contentWidth > play.width + 100)
            fuzzyCompare(head.textRight, head.textX + head.titleLabel.contentWidth, 0.01)
        }

        // A tab bar over the title or a badge: those two fade, nothing moves and nothing else goes.
        function test_the_title_gives_way_to_what_lies_over_it() {
            const screen = make({ ui: 1.5 }, { badges: [{ text: "Running", name: "running" }] })
            const head = screen.header
            const badges = part(screen, "gameHeaderBadges")
            const title = part(screen, "gameHeaderTitleBox")
            const play = head.actionItems()[0]
            const at = [head.textTop, head.coverTop, play.mapToItem(head, 0, 0).y]
            compare(title.opacity, 1)
            const titleAt = title.mapToItem(head, 0, 0)
            head.overlay = Qt.rect(0, head.textTop - 60, head.width, 60)
            verify(!head.titleCovered, "ends where the badges begin")
            head.overlay = Qt.rect(0, 0, head.textX, head.height)
            verify(!head.titleCovered, "over the cover alone")
            head.overlay = Qt.rect(head.textX + head.titleLabel.contentWidth, 0, 300, head.height)
            verify(!head.titleCovered, "right of the words")
            head.overlay = Qt.rect(0, titleAt.y + title.height, head.width, 40)
            verify(!head.titleCovered, "over the facts alone")
            head.overlay = Qt.rect(0, 0, head.textX + 10, head.textTop + 4)
            verify(head.titleCovered, "over a badge's corner")
            verify(title.opacity > 0, "it fades")
            tryVerify(() => title.opacity === 0 && badges.opacity === 0, 2000)
            compare([head.textTop, head.coverTop, play.mapToItem(head, 0, 0).y], at, "nothing moves")
            verify(head.cover.opacity === 1 && head.factsLabel.opacity === 1 && play.opacity === 1)
            head.overlay = Qt.rect(0, 0, 0, 0)
            tryVerify(() => title.opacity === 1 && badges.opacity === 1, 2000)
            DeviceSettings.reducedMotion = true
            head.overlay = Qt.rect(0, 0, head.width, head.height)
            tryVerify(() => title.opacity === 0, 40, "reduced motion: a cut")
        }

        // Any key: one with the character a list was once split at, and each is one button.
        function test_a_key_is_never_split() {
            const screen = make({}, { actions: [{ key: "play", text: "Play", primary: true }, { key: "a|b", text: "One", name: "one" }] })
            compare(screen.header.actionItems().length, 2)
            const spy = createTemporaryQmlObject("import QtTest; SignalSpy { signalName: \"actionAccepted\" }", host)
            spy.target = screen.header
            part(screen, "one").forceActiveFocus()
            keyClick(Qt.Key_Return)
            compare(spy.count, 1)
            compare(spy.signalArguments[0][0], "a|b")
        }

        // What the artwork behind follows: the highest line's top, badges included.
        function test_the_text_top_is_the_highest_lines() {
            const screen = make()
            const head = screen.header
            fuzzyCompare(head.textTop, head.titleLabel.parent.mapToItem(head, 0, 0).y, 0.01)
            set(screen, { badges: [{ text: "Running", name: "running" }] })
            tryVerify(() => Math.abs(head.textTop - part(screen, "running").mapToItem(head, 0, 0).y) < 0.01, 2000)
            verify(head.textTop < head.titleLabel.parent.mapToItem(head, 0, 0).y)
            set(screen, { title: "A", facts: [], badges: [], actions: buttons(["Play", "Fix match…", "Delete…"]) })
            const last = head.actionItems()[2]
            tryVerify(() => Math.abs(head.textRight - last.mapToItem(head, last.width, 0).x) < 0.01, 2000, "a button is a line too")
        }

        // ---- screenshots ----------------------------------------------------------------------------------

        // Its functions stand here, not in the test: a nested one blinds the member lint.
        function inLanguage(en, tr) { return DeviceSettings.language === "tr" ? tr : en }
        function shotStates() {
            return {
                play: { title: "Starfall Drift", art: { cover: tc.portrait }, facts: ["Northlight", tc.inLanguage("Last played yesterday", "Son oynama: dün"), tc.inLanguage("12 h 40 min", "12 sa 40 dk")],
                               actions: buttons([tc.inLanguage("Play", "Oyna"), "gear"]) },
                rom: { title: "Tin Harbor", art: { cover: tc.portrait }, facts: ["Super Nintendo", tc.inLanguage("Last played 3 days ago", "Son oynama: 3 gün önce")],
                              actions: buttons([tc.inLanguage("Play", "Oyna"), "gear"]),
                              status: [{ text: tc.inLanguage("Plays with Snes9x, the default for Super Nintendo games.", tc.sentences[0]) }] },
                long: { title: "The Long Road Home: Tales of the Ninth Lantern", art: null, facts: ["PlayStation", tc.inLanguage("2 discs", "2 disk")],
                               actions: buttons([tc.inLanguage("Play", "Oyna"), "gear"]),
                               status: [{ text: tc.inLanguage("Plays with DuckStation, chosen for this game.", "DuckStation ile oynanır; bu oyun için seçildi.") }] },
                store: { title: "Harbor Lights", art: { cover: tc.portrait }, facts: ["Quay Studio"], actions: buttons([tc.inLanguage("Install", "Kur")]),
                                summary: tc.inLanguage("Sail, trade and light the lamps of a small coast town, one evening at a time.",
                                           "Küçük bir kıyı kasabasında yelken açın, ticaret yapın ve her akşam lambaları yakın."),
                                status: [{ text: tc.inLanguage("Download 1.2 GB · 3.4 GB on disk", "İndirme 1,2 GB · Diskte 3,4 GB") }] },
                running: { title: "Starfall Drift", art: { cover: tc.portrait }, facts: ["Northlight", tc.inLanguage("Last played today", "Son oynama: bugün")],
                                  badges: [{ text: tc.inLanguage("Running", "Çalışıyor"), kind: "success" }, { text: tc.inLanguage("Unverified", "Doğrulanmamış"), kind: "error" }],
                                  actions: buttons([tc.inLanguage("Resume", "Devam et"), tc.inLanguage("Close game", "Oyunu kapat"), tc.inLanguage("Try again", "Yeniden dene"), "gear"]),
                                  status: [{ text: tc.inLanguage("Store details are unavailable right now.", "Mağaza ayrıntıları şu an kullanılamıyor.") }] }
            }
        }
        function shoot(files, name, width, ui, picture) {
            const screen = make({ width: width, height: width * 9 / 16, ui: ui, picture: picture },
                                Object.assign({ art: null, badges: [], status: [], summary: "" }, shotStates()[name]))
            const cover = screen.header.cover
            if (cover.visible && cover.picture !== "")
                tryVerify(() => cover.pictureShown, 20000)
            const art = findChild(screen, "pageArtShade").parent
            if (picture !== "" || cover.picture !== "")
                tryVerify(() => art.presence === 1, 20000, "the artwork is in")
            screen.header.actionItems()[0].forceActiveFocus()
            wait(Theme.tintMs + 50)
            grabImage(screen).save(files + `${name}${picture === "" ? "-only-cover" : ""}-${DeviceSettings.language}-${width * 9 / 16}-${ui * 100}.png`)
            screen.destroy()
        }
        // The states of the boards Play, Rom-*, Running and Size-*: at 1080p in English and Turkish, at 720p and at 125 to 200 %.
        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const shots = []
            for (const name of Object.keys(shotStates()))
                shots.push([name, 1920, 1, tc.wide])
            shots.push(["rom", 1920, 1, ""], ["rom", 1280, 1, ""], ["running", 1280, 1, tc.wide])
            for (const ui of [1.25, 1.5, 2])
                shots.push(["running", 1920, ui, tc.wide], ["long", 1920, ui, ""])
            shots.push(["store", 1920, 2, tc.wide])
            for (const lang of ["en", "tr"]) {
                DeviceSettings.language = lang
                for (const shot of shots)
                    shoot(shotsDir + "/game-header-", ...shot)
            }
        }
    }
}
