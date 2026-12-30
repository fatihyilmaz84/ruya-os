import QtQuick
import QtTest
import RuyaShell

// The letter on a person's colour (04 section 5.19, RUY-74): the light ink reads on each of the ten colours on
// every theme, on the profile card and on the player chip; the Guest card is the light person on the guests' grey.
Item {
    id: host
    width: 1280
    height: 720

    readonly property var everybody: Profiles.profiles.map(p => Object.assign({ kind: "profile" }, p))

    Component {
        id: cardsComponent
        ListView {
            anchors.fill: parent
            orientation: ListView.Horizontal
            cacheBuffer: 20000
            model: host.everybody.concat([{ kind: "guest", id: "", name: "", tint: "", hasPin: false }])
            delegate: ProfileCard { required property var modelData; person: modelData }
        }
    }
    Component {
        id: chipsComponent
        Row { Repeater { id: chips; objectName: "chips"; model: Profiles.profiles; PlayerChip { required property var modelData; profileId: modelData.id } } }
    }
    Component { id: heldComponent; PersonDisc { width: 48; name: "Ada"; dimmed: true } }
    Component { id: heldChipComponent; PlayerChip { held: true } }
    SignalSpy { id: created; target: Profiles; signalName: "createFinished" }

    TestCase {
        name: "AvatarInk"
        when: windowShown

        function initTestCase() {
            Profiles.resetMockForTests("seeded")
            tryVerify(() => Profiles.profiles.length === 3)
            // The mock gives each new profile a colour nobody has: ten people, ten colours.
            for (let i = 0; i < 7; ++i) {
                created.clear()
                Profiles.createProfile("p1", "1234", { name: "New " + i, role: "standard", avatar: "" }, "")
                tryCompare(created, "count", 1)
            }
            tryVerify(() => Profiles.profiles.length === 10)
            compare(new Set(Profiles.profiles.map(p => p.tint)).size, 10)
        }
        function cleanup() { DeviceSettings.theme = "dreamglass"; tryCompare(Theme, "mix", 1, 3000) }
        function cleanupTestCase() { Profiles.resetMockForTests("seeded") }

        // A held seat (04 §5.19): the colour at half strength over the ground, the letter or glyph full in `text`.
        function test_a_held_disc_reads_on_every_colour_data() { return test_the_letter_reads_on_every_colour_data() }
        function test_a_held_disc_reads_on_every_colour(data) {
            DeviceSettings.theme = data.tag
            tryCompare(Theme, "mix", 1, 3000)
            const fills = Profiles.colors.map(c => ({ fill: c.value, guest: false }))
            for (const state of fills.concat([{ fill: "transparent", guest: true }])) {
                const disc = createTemporaryObject(heldComponent, host, { fill: state.fill, guest: state.guest })
                const over = disc.color
                const under = Theme.background
                const mix = (a, b) => a * over.a + b * (1 - over.a)
                const seen = Qt.rgba(mix(over.r, under.r), mix(over.g, under.g), mix(over.b, under.b), 1)
                compare(over.a.toFixed(2), "0.50", "half strength")
                const ink = findChild(disc, state.guest ? "personGlyph" : "personInitial")
                verify(ink.visible && ink.opacity === 1, "at full opacity")
                verify(Qt.colorEqual(ink.color, Theme.text), "in text")
                const ratio = ThemeMath.contrast(ink.color, seen)
                verify(ratio >= 4.5, (state.guest ? "guest" : state.fill) + " held: " + ratio.toFixed(2))
            }
        }

        // A held chip lies on the top bar, over art: the tray gives it its ink (light over dark art, dark over light
        // art, RUY-2508), and the letter and the guest glyph take that ink, at 4.5:1 over each colour at half strength.
        function test_a_held_chip_reads_in_the_trays_ink_over_art_data() { return test_the_letter_reads_on_every_colour_data() }
        function test_a_held_chip_reads_in_the_trays_ink_over_art(data) {
            DeviceSettings.theme = data.tag
            tryCompare(Theme, "mix", 1, 3000)
            const arts = [{ ground: "#000000", ink: Theme.inkLight }, { ground: "#14161c", ink: Theme.inkLight },
                          { ground: "#ffffff", ink: Theme.inkDark }, { ground: "#e6e6e6", ink: Theme.inkDark }]
            const people = Profiles.profiles.map(p => ({ id: p.id, what: p.tint })).concat([{ id: "nobody", what: "guest" }])
            for (const person of people) {
                for (const art of arts) {
                    const chip = createTemporaryObject(heldChipComponent, host, { profileId: person.id, ring: art.ink })
                    const disc = findChild(chip, "playerAvatar")
                    const letter = findChild(disc, person.what === "guest" ? "personGlyph" : "personInitial")
                    verify(letter.visible && letter.opacity === 1, "at full strength")
                    verify(Qt.colorEqual(letter.color, art.ink), person.what + " held over " + art.ground + " in the tray's ink")
                    const over = disc.color
                    const under = Qt.color(art.ground)
                    const mix = (a, b) => a * over.a + b * (1 - over.a)
                    const seen = Qt.rgba(mix(over.r, under.r), mix(over.g, under.g), mix(over.b, under.b), 1)
                    const ratio = ThemeMath.contrast(letter.color, seen)
                    verify(ratio >= 4.5, person.what + " over " + art.ground + ": " + ratio.toFixed(2))
                }
            }
        }

        function test_the_letter_reads_on_every_colour_data() {
            return ["dreamglass", "midnight", "aurora", "ember", "daylight"].map(t => ({ tag: t }))
        }
        function test_the_letter_reads_on_every_colour(data) {
            DeviceSettings.theme = data.tag
            tryCompare(Theme, "mix", 1, 3000)
            const cards = createTemporaryObject(cardsComponent, host)
            const chips = findChild(createTemporaryObject(chipsComponent, host), "chips")
            tryCompare(cards, "count", 11)
            tryCompare(chips, "count", 10)
            for (let i = 0; i < 10; ++i) {
                const tint = Profiles.profiles[i].tint
                tryVerify(() => cards.itemAtIndex(i) !== null)
                for (const [where, letter] of [["card", findChild(findChild(cards.itemAtIndex(i), "profileCardDisc"), "personInitial")],
                                               ["chip", findChild(findChild(chips.itemAt(i), "playerAvatar"), "personInitial")]]) {
                    verify(letter.text.length === 1, where)
                    verify(Qt.colorEqual(letter.parent.color, tint), where + " is drawn in " + tint)
                    const ratio = ThemeMath.contrast(letter.color, letter.parent.color)
                    verify(ratio >= 4.5, where + " on " + tint + ": " + ratio.toFixed(2))
                }
            }
            tryVerify(() => cards.itemAtIndex(10) !== null)
            const guest = findChild(cards.itemAtIndex(10), "profileCardDisc")
            verify(Qt.colorEqual(guest.color, "#5a6478"), "the guests' grey on every theme")
            const glyph = findChild(guest, "personGlyph")
            verify(glyph.visible && !findChild(guest, "personInitial").visible, "the person, no letter")
            const ratio = ThemeMath.contrast(glyph.color, guest.color)
            verify(ratio >= 4.5, "the glyph on the grey: " + ratio.toFixed(2))
        }
    }
}
