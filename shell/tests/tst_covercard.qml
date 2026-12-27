import QtQuick
import QtTest
import RuyaShell

// CoverCard (RUY-1954, 04 §5.9): 2:3 art and the caption under it, in its two forms (the Games grid's 72 u caption, the one
// line of Home's rows), and what it shares with ArtCard through CardBase: the pills, the focus and the accessible name.
// The fill rule is in tst_art_fitted, the grid in tst_art_grid.
Item {
    id: host
    width: 600
    height: 600

    readonly property string longTitle: "The Extraordinarily Long Adventures of the Lighthouse Keeper and the Sea"

    Component {
        id: cardComponent
        CoverCard { itemId: "steam:620"; title: "Portal 2" }
    }
    Component {
        id: wideComponent
        ArtCard { itemId: "steam:620"; title: "Portal 2" }
    }

    Component { id: bareComponent; CoverCard { } }
    Component { id: factsComponent; CardFacts { itemId: "rom:1"; title: "Lanternfall" } }

    Component {
        id: boardComponent
        Rectangle {
            width: 1520
            height: 460
            color: Theme.background
            Row {
                anchors.centerIn: parent
                spacing: Theme.cardGap
                Repeater {
                    model: ["running", "closing", "installing", "unavailable", "needsCopy", "unidentified"]
                    CoverCard {
                        id: boardCard
                        required property string modelData
                        width: Theme.cardWidthCoverSmall
                        itemId: modelData
                        title: modelData
                        installPercent: 100
                        Component.onCompleted: boardCard[modelData] = true
                    }
                }
            }
        }
    }

    Component {
        id: ringBoardComponent
        Rectangle {
            width: 1520
            height: 560
            color: Theme.background
            Row {
                anchors.centerIn: parent
                spacing: Theme.spaceXl
                Repeater {
                    model: ["coverwhite", "coverblack", "coverbusy", "romcover"]
                    CoverCard {
                        required property string modelData
                        width: Theme.cardWidthCoverSmall
                        itemId: modelData
                        title: modelData
                        game: true
                        focused: true
                        art: ({ cover: artFixtures + "/" + modelData + ".png" })
                    }
                }
            }
        }
    }

    readonly property string kitFixtures: Qt.resolvedUrl("../kit/tests/fixtures").toString()

    Component {
        id: iconBoardComponent
        Rectangle {
            width: 1520
            height: 560
            color: Theme.background
            Row {
                anchors.centerIn: parent
                spacing: Theme.spaceXl
                Repeater {
                    model: [{ size: 264, icon: "/icon-orange.png", lit: true }, { size: 224, icon: "/icon-orange.png" },
                            { size: 264, icon: "/icon-grey.png" }, { size: 224, icon: "/icon-grey.png" }, { size: 224, icon: "" }]
                    CoverCard {
                        required property var modelData
                        width: modelData.size
                        itemId: "org.example.App" + modelData.size
                        title: "An app"
                        focused: modelData.lit ?? false
                        art: ({ icon: modelData.icon === "" ? "" : host.kitFixtures + modelData.icon })
                    }
                }
            }
        }
    }

    TestCase {
        id: tc
        name: "CoverCard"
        when: windowShown

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
        }

        function cleanup() {
            useTheme("dreamglass")
            DeviceSettings.language = "en"
        }

        // The theme cross-fades: its colours are there when the fade is over.
        function useTheme(key) {
            DeviceSettings.theme = key
            tryVerify(() => Qt.colorEqual(Theme.text, Themes.byKey(key).text) && Qt.colorEqual(Theme.focusRing, Themes.byKey(key).focusRing), 5000, key)
        }

        function make(props) {
            const card = createTemporaryObject(cardComponent, host, props ?? {})
            verify(card)
            return card
        }

        function artOf(card) { return findChild(card, "artMonogram").parent }

        // An item's rectangle in the card's own coordinates (the card's focus scale is not in it).
        function inCard(card, item) {
            const p = item.mapToItem(card, 0, 0)
            return Qt.rect(p.x, p.y, item.width, item.height)
        }

        function test_sizes_data() {
            return [{ tag: "medium", u: 1, width: 264, lines: 2, art: 396, height: 468 },
                    { tag: "small", u: 1, width: 224, lines: 2, art: 336, height: 408 },
                    { tag: "small, one line", u: 1, width: 224, lines: 1, art: 336, height: 374 },
                    { tag: "small, one line, 4K", u: 2, width: 224, lines: 1, art: 336, height: 374 },
                    { tag: "medium, 720p", u: 2 / 3, width: 264, lines: 2, art: 396, height: 468 }]
        }

        function test_sizes(data) {
            const card = make({ u: data.u, width: data.width * data.u, captionLines: data.lines, title: host.longTitle })
            fuzzyCompare(artOf(card).height, data.art * data.u, 0.01, "2:3")
            compare(artOf(card).width, card.width)
            compare(artOf(card).y, 0)
            fuzzyCompare(card.height, data.height * data.u, 0.01)
            const title = inCard(card, findChild(card, "artCardTitle"))
            fuzzyCompare(title.y, (data.art + 8) * data.u, 0.01, "spaceXs under the art")
            verify(title.y + title.height <= card.height + 0.01, "the caption stays in the card: " + (title.y + title.height))
        }

        function test_the_default_width_is_the_medium_card() {
            compare(make().width, 264)
            compare(make().height, 468)
        }

        function test_the_title_takes_two_lines_then_elides() {
            const title = findChild(make({ title: host.longTitle }), "artCardTitle")
            compare(title.lineCount, 2)
            verify(title.truncated)
            compare(title.width, 264)
            const brief = findChild(make(), "artCardTitle")
            compare(brief.lineCount, 1)
            verify(!brief.truncated)
            compare(brief.color, Theme.text)
        }

        function test_a_detail_takes_the_second_line() {
            const card = make({ title: host.longTitle, detail: "3 discs" })
            const title = findChild(card, "artCardTitle"), detail = findChild(card, "artCardDetail")
            compare(title.lineCount, 1)
            verify(title.truncated)
            verify(detail.visible)
            compare(detail.text, "3 discs")
            compare(detail.color, Theme.textDim)
            const t = inCard(card, title), d = inCard(card, detail)
            fuzzyCompare(d.y, t.y + card.lineBox, 0.01, "one fixed line box under the title; the title item's own height follows the host's font")
            compare(title.lineHeight, card.lineBox)
            compare(card.lineBox, 29)
            verify(d.y + d.height <= card.height + 0.01, "inside the card")
            compare(card.height, 468, "the card keeps its height")
            compare(card.Accessible.name, host.longTitle + ", 3 discs")
            card.detail = ""
            compare(title.lineCount, 2, "without a detail the title has both lines")
            verify(!detail.visible)
        }

        // The drive is back (04 §5.18): the pill and the line that named it fade, and the title has its second line after that.
        function test_unavailable_comes_at_once_and_fades() {
            Theme.motionFactor = 1.0                    // the fade is the subject
            const card = make({ title: host.longTitle })
            const pill = findChild(card, "artCardPill"), detail = findChild(card, "artCardDetail"), title = findChild(card, "artCardTitle")
            card.unavailable = true
            card.detail = "On SANDISK"
            compare([pill.visible, pill.opacity, detail.visible, detail.opacity], [true, 1, true, 1])
            card.unavailable = false
            card.detail = ""
            compare([pill.text, pill.visible, detail.text, detail.visible, title.lineCount], ["Unavailable", true, "On SANDISK", true, 1])
            compare(card.Accessible.name, host.longTitle, "a screen reader hears what is true now")
            tryVerify(() => pill.opacity < 1 && pill.opacity > 0 && detail.opacity === pill.opacity, 1000)
            card.unavailable = true                     // a loose plug
            compare([pill.visible, pill.opacity], [true, 1])
            card.unavailable = false
            tryVerify(() => !pill.visible && !detail.visible, 1000)
            compare(title.lineCount, 2)
            card.unavailable = true
            card.unavailable = false
            card.running = true
            compare([pill.text, pill.opacity], ["Running", 1], "another state is never faded")
            card.running = false
            verify(!pill.visible, "and Unavailable does not come back after it")
            card.unavailable = true
            card.detail = "On SANDISK"
            card.running = true                         // it runs on after the pull: the card names no drive
            card.detail = ""
            verify(!detail.visible)
        }

        // The drive is back and the game is not on it: the pill stays, its line goes, and no later fade shows that line again.
        function test_a_line_that_ends_before_unavailable_is_gone() {
            Theme.motionFactor = 1.0
            const card = make({ title: host.longTitle })
            const pill = findChild(card, "artCardPill"), detail = findChild(card, "artCardDetail")
            card.unavailable = true
            card.detail = "On SANDISK"
            card.detail = ""
            compare([pill.visible, pill.opacity, detail.visible], [true, 1, false])
            wait(0)
            card.unavailable = false
            compare([pill.visible, detail.visible], [true, false], "the pill fades alone")
            tryVerify(() => !pill.visible, 1000)
            // The same after a line that did fade.
            card.unavailable = true
            card.detail = "On SANDISK"
            card.detail = ""                            // the two changes of a return, in the other order
            card.unavailable = false
            compare([detail.visible, detail.text], [true, "On SANDISK"])
            tryVerify(() => !pill.visible && !detail.visible, 1000)
            card.unavailable = true
            card.unavailable = false
            compare([pill.visible, detail.visible], [true, false])
        }

        function test_the_one_line_form_draws_the_name_only() {
            const card = make({ width: 224, captionLines: 1, title: host.longTitle, detail: "3 discs" })
            const title = findChild(card, "artCardTitle")
            compare(title.lineCount, 1)
            verify(title.truncated)
            verify(!findChild(card, "artCardDetail").visible)
        }

        // The ring, the shadow, the focus layers, the pill and the Hold ring belong to the art, not to the caption.
        function test_the_focus_is_on_the_art() {
            const card = make({ focused: true, holdShown: true, running: true })
            tryCompare(card, "scale", Theme.focusScale)
            compare(card.transformOrigin, Item.Center, "it grows about the whole card's centre")
            for (const name of ["cardRing", "cardLiftShadow", "cardFocusLayers"]) {
                const layer = findChild(card, name)
                compare(inCard(card, layer), Qt.rect(0, 0, 264, 396), name)
                compare(layer.radius, artOf(card).radius, name + ": the art's corners")
            }
            compare(findChild(card, "cardRing").border.width, Theme.focusRingWidth)
            verify(findChild(card, "cardLiftShadow").active)
            const pill = inCard(card, findChild(card, "artCardPill"))
            fuzzyCompare(pill.y, 8, 0.01)
            fuzzyCompare(pill.x + pill.width, 264 - 8, 0.01)
            const hold = inCard(card, findChild(card, "cardHoldRing"))
            fuzzyCompare(hold.y + hold.height / 2, 198, 0.01, "centred on the art")
            card.anchored = true
            compare(findChild(card, "cardRing").border.width, 0, "the lift without the ring while its menu is open")
            card.focused = false
            verify(findChild(card, "cardLiftShadow").active)
        }

        // Picked up to be moved (04 §5.7, RUY-2077).
        function test_a_lifted_card() {
            const card = make({ focused: true, running: true, optionsOffered: true, width: 224 })
            tryCompare(card, "scale", Theme.focusScale)
            verify(findChild(card, "cardOptionsMark").shown)
            compare(findChild(card, "cardLiftShadow").kind, "lift")
            compare(findChild(findChild(card, "artCardPill"), "badgeGlyph"), null, "not made, not even while the card is being built")
            compare(findChild(card, "cardMovingBadge"), null)
            card.lifted = true
            tryCompare(card, "scale", 1.12)
            compare(card.z, 2, "above a focused card")
            compare(findChild(card, "cardRing").border.width, Theme.focusRingWidth)
            compare(findChild(card, "cardLiftShadow").kind, "move")
            verify(!findChild(card, "cardOptionsMark").shown)
            verify(!findChild(card, "artCardPill").visible, "one badge: a small cover has no room for two")
            const badge = findChild(card, "cardMovingBadge")
            compare([badge.text, badge.kind, badge.solid], ["Moving", "info", true])
            card.moveCount = 12
            card.movePlace = 2
            compare(badge.text, "Moving · 2/12")
            compare(badge.Accessible.name, "Moving · 2/12")
            const at = inCard(card, badge)
            compare([at.x, at.y], [8, 8])
            const words = findChild(badge, "badgeLabel")
            verify(words.visible && !words.truncated)
            compare(findChild(badge, "badgeGlyph"), null, "not made while the words show")
            // As wide at every place, so nothing beside it moves; and on the card.
            const wide = badge.width
            for (card.movePlace = 1; card.movePlace < 12; ++card.movePlace)
                compare(badge.width, wide, "at " + card.movePlace)
            verify(wide <= 224 - 16)
            card.width = 150                            // the words do not fit, the numbers do
            const glyph = findChild(badge, "badgeGlyph")
            const numbers = findChild(badge, "badgeGlyphText")
            verify(glyph.visible && numbers.visible && !words.visible)
            compare(numbers.text, "12/12")
            verify(numbers.mapToItem(badge, numbers.width, 0).x <= badge.width && badge.width <= 150 - 16)
            const narrow = badge.width
            card.movePlace = 1
            compare(badge.width, narrow)
            compare(badge.Accessible.name, "Moving · 1/12")
            card.width = 90                             // Home's cards at 200 % are this narrow: the glyph, never "..."
            verify(glyph.visible && !numbers.visible && !words.visible)
            verify(glyph.mapToItem(badge, glyph.width, 0).x <= badge.width && badge.width <= 90 - 16)
            card.width = 224
            verify(words.visible)
            tryVerify(() => findChild(badge, "badgeGlyph") === null)
            card.lifted = false
            tryCompare(card, "scale", Theme.focusScale)
            verify(findChild(card, "artCardPill").visible)
            tryVerify(() => findChild(card, "cardMovingBadge") === null)
        }

        // Turkish is longer: a 224 u cover has its words up to 9 places, and the glyph with the numbers from 10 on.
        function test_a_lifted_card_in_turkish() {
            DeviceSettings.language = "tr"
            const card = make({ lifted: true, moveCount: 9, movePlace: 2, width: 224 })
            const badge = findChild(card, "cardMovingBadge")
            const words = findChild(badge, "badgeLabel")
            compare(badge.text, "Taşınıyor · 2/9")
            verify(words.visible && !words.truncated)
            card.moveCount = 12
            compare(badge.text, "Taşınıyor · 2/12")
            verify(!words.visible)
            compare(findChild(badge, "badgeGlyphText").text, "2/12")
            verify(findChild(badge, "badgeGlyphText").visible && badge.width <= 224 - 16)
        }

        // One base: both cards say the same words in the same order of precedence, and in every shipped
        // language each word is whole in the small card's 208 u (the words are chosen for it, 04 §5.9).
        readonly property var pillWords: ({
            en: { unidentified: "Not identified", needsCopy: "Copy needed", unavailable: "Unavailable",
                  installing: "Install 100 %", running: "Running", closing: "Closing" },
            tr: { unidentified: "Tanınmadı", needsCopy: "Kopya gerekli", unavailable: "Erişilemiyor",
                  installing: "Kurulum %100", running: "Çalışıyor", closing: "Kapanıyor" }
        })
        function test_the_states_are_the_art_cards_data() { return Object.keys(pillWords).map(l => ({ tag: l })) }
        function test_the_states_are_the_art_cards(data) {
            DeviceSettings.language = data.tag
            const cover = make({ width: 224, installPercent: 100 })
            const wide = createTemporaryObject(wideComponent, host, { installPercent: 100 })
            const pill = findChild(cover, "artCardPill")
            verify(!pill.visible)
            let shown = 0
            // From the weakest state to the strongest: each one set later wins.
            for (const state of ["unidentified", "needsCopy", "unavailable", "installing", "running", "closing"]) {
                cover[state] = true
                wide[state] = true
                verify(pill.visible)
                compare(pill.text, pillWords[data.tag][state], state + ": its word, and it wins over the earlier ones")
                compare(pill.text, wide.stateText, state)
                compare(pill.kind, findChild(wide, "artCardPill").kind, state)
                ++shown
                compare(cover.Accessible.name, "Portal 2, " + pill.text)
                verify(pill.wordsWidth <= 224 - 2 * 8, state + ": the word fits the small card: " + pill.wordsWidth)
                verify(findChild(pill, "badgeLabel").visible && !findChild(pill, "badgeLabel").truncated, state + ": whole")
            }
            compare(shown, 6)
            compare(cover.Accessible.role, Accessible.Button)
        }

        // On a card with less room the pill shows the state's glyph, one for each state, never a cut word (04 §5 Badge).
        function test_a_pill_without_room_shows_the_glyph() {
            const card = make({ width: 90, installPercent: 100 })
            const pill = findChild(card, "artCardPill")
            const seen = new Set()
            for (const state of ["unidentified", "needsCopy", "unavailable", "installing", "running", "closing"]) {
                card[state] = true
                const glyph = findChild(pill, "badgeGlyph")
                verify(glyph.visible && !findChild(pill, "badgeLabel").visible, state)
                verify(glyph.codePoints[glyph.name] !== undefined, state + ": " + glyph.name)
                seen.add(glyph.name)
                const at = inCard(card, pill)
                verify(at.x >= 8, state + ": on the art")
                fuzzyCompare(at.x + at.width, 90 - 8, 0.01)
                compare(card.Accessible.name, "Portal 2, " + pillWords.en[state])
            }
            compare(seen.size, 6)
            card.width = 224
            verify(findChild(pill, "badgeLabel").visible)
            tryVerify(() => findChild(pill, "badgeGlyph") === null, 5000, "not made while the word shows")
        }

        // An owner hands the item over as one object, and still may set a state by itself.
        function test_the_facts_fill_the_card() {
            const facts = createTemporaryObject(factsComponent, host)
            const card = createTemporaryObject(bareComponent, host, { facts: facts })
            compare(card.itemId, "rom:1")
            compare(card.title, "Lanternfall")
            compare(card.stateText, "")
            for (const [state, word] of [["needsCopy", "Copy needed"], ["unavailable", "Unavailable"], ["running", "Running"],
                                         ["closing", "Closing"]]) {
                facts[state] = true
                compare(card.stateText, word)
            }
            const bare = createTemporaryObject(bareComponent, host)
            compare(bare.title, "")
            compare(bare.stateText, "")
        }

        function test_no_art_shows_the_initial_in_the_middle() {
            const card = make()
            const letter = findChild(card, "artMonogram")
            verify(letter.visible)
            compare(letter.text, "P")
            const r = inCard(card, letter)
            fuzzyCompare(r.y + r.height / 2, 198, 1, "centred in the art")
        }

        // The picture is decoded at the size the focused card draws, not at the file's (683 x 1024), and the size does not
        // follow the focus animation.
        // A path is a name on the disk, not a URL: what a URL reads in it is escaped. A URL is left alone.
        function test_a_path_becomes_a_url_of_that_very_file() {
            compare(CoverArt.urlOf("/covers/Game #1 100%.png"), "file:///covers/Game %231 100%25.png")
            compare(CoverArt.urlOf("C:/covers/What? %41.png"), "file:///C:/covers/What%3F %2541.png")
            compare(CoverArt.urlOf("/covers/plain.png"), "file:///covers/plain.png")
            compare(CoverArt.urlOf("https://example.org/a%20b.png?x=1#y"), "https://example.org/a%20b.png?x=1#y")
            compare(CoverArt.urlOf("image://boxart/id/token"), "image://boxart/id/token")
            compare(CoverArt.urlOf(""), "")
        }

        function test_the_picture_is_decoded_at_the_drawn_size() {
            const card = make({ picture: artFixtures + "/romcover.png" })
            const art = artOf(card)
            tryVerify(() => art.pictureReady, 20000)
            const dpr = Screen.devicePixelRatio
            const wanted = Qt.size(Math.ceil(264 * 1.08 * dpr), Math.ceil(396 * 1.08 * dpr))
            compare(art.decodeSize, wanted)
            const image = findChild(card, "artImage")
            verify(image.implicitWidth <= wanted.width + 1 && image.implicitHeight <= wanted.height + 1,
                   "decoded at " + image.implicitWidth + " x " + image.implicitHeight)
            card.focused = true
            tryCompare(card, "scale", Theme.focusScale)
            compare(art.decodeSize, wanted)
            compare(make({ width: 0 }).decodeSize, Qt.size(1, 1), "never 0, which means the file's size")
        }

        // RUY-2082 (04 §5.13 "Icon card"): an item with no picture but an icon shows the icon whole in the middle, 0.6 of the
        // art's width in whole pixels, decoded at the size the focused card draws; no letter.
        function test_the_icon_card_data() {
            return [{ tag: "medium", width: 264, u: 1, icon: 158 }, { tag: "small", width: 224, u: 1, icon: 134 },
                    { tag: "medium, 720p", width: 264, u: 2 / 3, icon: 106 }]
        }
        function test_the_icon_card(data) {
            const card = make({ u: data.u, width: data.width * data.u, art: { hero: "/x.png", icon: host.kitFixtures + "/icon-orange.png" } })
            const icon = findChild(card, "artIcon")
            tryVerify(() => icon.visible, 5000)
            compare(card.picture, "", "an app's wide picture is not used")
            compare(icon.width, data.icon)
            compare(icon.height, data.icon)
            const r = inCard(card, icon)
            fuzzyCompare(r.x + r.width / 2, card.width / 2, 0.01)
            fuzzyCompare(r.y + r.height / 2, card.artHeight / 2, 0.01)
            compare(icon.sourceSize.width, Math.ceil(data.icon * Theme.focusScale * Screen.devicePixelRatio))
            verify(!findChild(card, "artMonogram").visible)
        }

        // Its ground and glow are the icon's hue; an icon without one (grey) leaves both the id's; a picture takes over.
        function test_the_icon_cards_ground() {
            const art = c => artOf(c)
            const orange = make({ art: { icon: host.kitFixtures + "/icon-orange.png" } })
            tryVerify(() => art(orange).iconGround && art(orange).sampled, 5000)
            const hue = Qt.rgba(230 / 255, 120 / 255, 30 / 255, 1).hslHue
            fuzzyCompare(art(orange).groundHue, hue, 0.01)
            fuzzyCompare(art(orange).glowColor.hslHue, hue, 0.01)
            verify(Math.abs(art(orange).hue - hue) > 0.05, "not the id's hue: the test would prove nothing")
            verify(Qt.colorEqual(art(orange).gradient.stops[0].color, Theme.artTop(art(orange).groundHue)))
            const grey = make({ art: { icon: host.kitFixtures + "/icon-grey.png" } })
            tryVerify(() => art(grey).iconGround && art(grey).sampled, 5000)
            compare(art(grey).groundHue, art(grey).hue)
            verify(Qt.colorEqual(art(grey).glowColor, Theme.glowFallback(art(grey).hue)), "no grey glow on a coloured ground")
            compare(art(grey).glowStrength, Theme.glowFallbackStrength)
            orange.art = { cover: artFixtures + "/romcover.png", icon: host.kitFixtures + "/icon-orange.png" }
            tryVerify(() => art(orange).pictureReady, 20000)
            verify(!findChild(orange, "artIcon").visible, "the cover covers the card")
        }

        // While the picture loads there is no icon card that it would replace a moment later; a picture that fails leaves it.
        function test_no_icon_card_before_the_picture() {
            const icon = host.kitFixtures + "/icon-orange.png"
            const card = make({ game: true, art: { icon: icon } })
            tryVerify(() => findChild(card, "artIcon").visible, 5000)
            const art = findChild(card, "artMonogram").parent
            card.art = { tile: artFixtures + "/fourthree.png", icon: icon }
            verify(!art.pictureReady, "it is still loading")
            verify(!findChild(card, "artIcon").visible, "no icon meanwhile")
            tryVerify(() => art.pictureReady, 20000)
            verify(!findChild(card, "artIcon").visible)
            card.art = { tile: artFixtures + "/no-such-picture.png", icon: icon }
            tryVerify(() => findChild(card, "artIcon").visible, 5000, "the picture cannot be loaded: the icon")
        }

        // RUY-2180 (04 §4 "The ring on art"): what is really on the screen from the card's edge inwards. The ring or its edge
        // stands out from the art at 3:1, on both themes' rings and at both sizes; the ring itself is as it was.
        function test_the_ring_on_white_black_and_busy_art_data() {
            const rows = []
            for (const theme of ["dreamglass", "daylight"]) {
                for (const picture of ["coverwhite", "coverblack", "coverbusy"]) {
                    for (const u of [1, 2 / 3])
                        rows.push({ tag: theme + ", " + picture + (u === 1 ? "" : ", 720p"), theme: theme, picture: picture, u: u })
                }
            }
            return rows
        }
        // The pixel of `shot` (a picture of the host) at a point of the card.
        function pixelOf(shot, card, x, y) {
            const p = card.mapToItem(host, x, y)
            return shot.pixel(Math.floor(p.x), Math.floor(p.y))
        }
        function test_the_ring_on_white_black_and_busy_art(data) {
            useTheme(data.theme)
            const card = make({ x: 100, y: 60, game: true, u: data.u, width: 264 * data.u, art: { cover: artFixtures + "/" + data.picture + ".png" }, focused: true })
            const ring = findChild(card, "cardRing")
            const edge = findChild(ring, "artRingEdge")
            tryVerify(() => artOf(card).pictureReady, 5000)
            tryCompare(card, "scale", Theme.focusScale)
            compare(ring.border.width, Theme.focusRingWidth * data.u)
            compare(ring.border.color, Theme.focusRing)
            verify(edge.visible)
            waitForRendering(card)
            const shot = grabImage(host)        // the card draws larger than its own box
            const y = artOf(card).height * 0.6  // under the sheen
            const at = x => pixelOf(shot, card, x * data.u, y)
            verify(ThemeMath.contrast(at(1.5), Theme.focusRing) < 1.2, "the ring at the edge: " + at(1.5))
            const line = at(Theme.focusRingWidth + Theme.focusRingEdgeWidth / 2)
            verify(ThemeMath.contrast(line, Theme.focusRingEdge) < 1.6, "its edge: " + line)
            for (let x = 9; x < 60; x += 3)
                verify(Math.max(ThemeMath.contrast(at(1.5), at(x)), ThemeMath.contrast(line, at(x))) >= 3, "against the art at " + x + ": " + at(x))
        }

        function test_the_edge_goes_with_the_ring() {
            const card = make({ focused: true })
            const edge = findChild(card, "artRingEdge")
            verify(edge.visible)
            card.anchored = true
            verify(!edge.visible, "its menu is open: neither")
            card.anchored = false
            card.focused = false
            verify(!edge.visible)
        }

        // White, black and busy art, focused, on a dark theme and on Daylight (dev.ps1 shots).
        function test_zz_screenshots_ring_data() {
            return [{ tag: "dreamglass" }, { tag: "daylight" }]
        }
        function test_zz_screenshots_ring(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            useTheme(data.tag)
            host.width = 1520
            const board = createTemporaryObject(ringBoardComponent, host)
            wait(900)
            grabImage(board).save(shotsDir + "/covercard-ring-" + data.tag + ".png")
            host.width = 600
        }

        // The icon card at both sizes: a coloured icon, a grey one, and the letter beside them (dev.ps1 shots).
        function test_zz_screenshots_icons() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            host.width = 1520
            const board = createTemporaryObject(iconBoardComponent, host)
            wait(900)
            grabImage(board).save(shotsDir + "/" + "covercard-icons.png")
            host.width = 600
        }

        // Every state on the small card, in Turkish (dev.ps1 shots).
        function test_zz_screenshots_pills() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            DeviceSettings.language = "tr"
            host.width = 1520
            const board = createTemporaryObject(boardComponent, host)
            wait(900)
            grabImage(board).save(shotsDir + "/" + "covercard-pills-small-tr.png")
            host.width = 600
        }

        function test_pulse_shrinks_the_art_alone() {
            Theme.motionFactor = 1.0        // the subject is a short animation: long enough to be seen
            const card = make()
            card.pulse()
            tryVerify(() => artOf(card).scale < 1, 2000)
            compare(card.scale, 1)
            tryCompare(artOf(card), "scale", 1)
        }
    }
}
