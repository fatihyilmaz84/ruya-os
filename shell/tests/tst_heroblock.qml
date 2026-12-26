import QtQuick
import QtTest
import RuyaShell

// The hero block's Accept on a dimmed Play (RUY-1581, 04 §5 "Buttons", 02 §1.7): with an Options menu the hero acts on the
// release, so a dimmed Play ("Closing…") still gets the key: a tap is `primaryBlocked()` once, a long press opens the
// menu with no `primaryBlocked()`, and a key held down is the hold's, not a stream of blocked taps.
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: heroComponent
        HeroBlock {
            width: 960
            title: "Turbo Racer"
            primaryText: "Closing…"
            primaryDimmed: true
            secondaryText: "Details"
            holdEnabled: true
        }
    }

    SignalSpy { id: acceptedSpy; signalName: "primaryAccepted" }
    SignalSpy { id: blockedSpy; signalName: "primaryBlocked" }
    SignalSpy { id: optionsSpy; signalName: "optionsRequested" }

    TestCase {
        id: tc
        name: "HeroBlock"
        when: windowShown

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
        }

        function makeHero(props) {
            const hero = createTemporaryObject(heroComponent, host, props ?? {})
            verify(hero)
            for (const spy of [acceptedSpy, blockedSpy, optionsSpy]) {
                spy.target = hero
                spy.clear()
            }
            hero.forceActiveFocus()
            tryVerify(() => hero.playButton.activeFocus)
            return hero
        }

        // 04 §5.7: a line for the title, `spaceM`, the buttons; the same height without a title.
        function test_it_is_218_high() {
            const hero = makeHero()
            compare(hero.height, 218)
            compare(hero.playButton.mapToItem(hero, 0, 0).y, 134)
            hero.title = ""
            compare(hero.height, 218)
        }

        // The drive is back: the note fades and its room goes after it. Another item's hero fades nothing of the last one.
        function test_the_note_fades() {
            const speed = Theme.motionFactor
            Theme.motionFactor = 3
            const words = "Connect SANDISK to play this game."
            const hero = makeHero({ itemId: "a", note: words })
            const note = findChild(hero, "heroNote")
            const high = hero.height
            hero.note = ""
            compare([note.text, note.visible, hero.height], [words, true, high])
            tryVerify(() => note.parent.opacity < 1 && note.parent.opacity > 0, 1000)
            tryCompare(hero, "height", 218)
            hero.note = words
            compare([note.visible, note.parent.opacity], [true, 1], "it comes at once")
            hero.note = ""
            hero.itemId = "b"
            compare(hero.height, 218)
            hero.note = words
            hero.itemId = "c"
            hero.note = ""
            compare(hero.height, 218)
            hero.note = words
            hero.itemId = "d"                           // the same words for another item
            wait(0)
            compare([note.visible, note.parent.opacity], [true, 1])
            hero.note = ""
            verify(note.visible, "its own drive is back")
            Theme.motionFactor = speed
        }

        // The line of a dimmed Play pushes the buttons down by its height and `spaceXs`, wraps to two lines and no further.
        function test_the_note() {
            const hero = makeHero({ note: "Connect this game's drive." })
            const note = findChild(hero, "heroNote")
            compare([note.mapToItem(hero, 0, 0).y, note.lineCount], [118, 1])
            compare(hero.height, 218 + 8 + 36)
            compare(hero.playButton.mapToItem(hero, 0, 0).y, 134 + 8 + 36)
            hero.note = "Connect the drive with your copy of ".repeat(6)
            compare(note.lineCount, 2)
            compare(hero.height, 218 + 8 + 72)
            compare(hero.playButton.mapToItem(hero, 0, 0).y, 134 + 8 + 72)
            hero.u = 2 / 3                  // 720p
            fuzzyCompare(hero.height, (218 + 8 + 72) * 2 / 3, 0.01)
            hero.u = 1
            hero.noteLines = 1
            compare(note.lineCount, 1)
            verify(note.truncated)
            hero.note = ""
            tryCompare(hero, "height", 218)
        }

        // The layout counts lines of 36, whatever the font needs: on Linux one line of `typeBody` is 37 px high by itself.
        function test_the_note_takes_its_line_box_not_the_fonts_height() {
            const hero = makeHero({ note: "Connect this game's drive." })
            const note = findChild(hero, "heroNote")
            note.font.pixelSize = 40
            verify(note.height > 36, "a font higher than the line box: " + note.height)
            compare(note.lineCount, 1)
            compare(hero.height, 218 + 8 + 36)
            compare(hero.playButton.mapToItem(hero, 0, 0).y, 134 + 8 + 36)
        }

        function test_a_tap_on_the_dimmed_play_is_blocked_once() {
            const hero = makeHero()
            keyClick(Qt.Key_Return)
            compare(blockedSpy.count, 1, "the owner is told it is blocked, to say why")
            compare(acceptedSpy.count, 0, "Play does not start")
            compare(optionsSpy.count, 0)
            verify(hero.playButton.activeFocus, "the focus stays on the dimmed button")
        }

        function test_a_long_press_on_the_dimmed_play_opens_the_menu_and_is_not_blocked() {
            const hero = makeHero()
            keyPress(Qt.Key_Return)
            tryCompare(optionsSpy, "count", 1, 2000)
            compare(optionsSpy.signalArguments[0][0], hero.playButton, "the menu is anchored to the dimmed Play")
            keyRelease(Qt.Key_Return)
            compare(blockedSpy.count, 0, "the release of a long press is no tap")
            compare(acceptedSpy.count, 0)
        }

        // The key repeat of a key held down is the hold's (AcceptHold swallows it): no blocked() per repeat.
        function test_a_key_held_on_the_dimmed_play_repeats_nothing() {
            const hero = makeHero()
            const hold = findChild(hero, "heroHold")
            keyPress(Qt.Key_Return)
            for (let i = 0; i < 3; ++i)
                verify(hold.press({ key: Qt.Key_Return, isAutoRepeat: true }), "a repeat is taken")
            compare(blockedSpy.count, 0, "nothing while it is held")
            keyRelease(Qt.Key_Return)
            compare(blockedSpy.count, 1, "the one tap, on the release")
        }

        function test_the_play_that_is_not_dimmed_accepts_on_the_tap() {
            const hero = makeHero({ primaryDimmed: false })
            keyClick(Qt.Key_Return)
            compare(acceptedSpy.count, 1)
            compare(blockedSpy.count, 0)
        }

        function test_a_tap_on_details_is_accepted() {
            const hero = makeHero()
            keyClick(Qt.Key_Right)
            tryVerify(() => hero.detailsButton.activeFocus)
            const spy = createTemporaryObject(spyComponent, host, { target: hero })
            keyClick(Qt.Key_Return)
            compare(spy.count, 1, "Details activates through the same tap")
            compare(blockedSpy.count, 0)
        }
    }

    Component {
        id: spyComponent
        SignalSpy { signalName: "secondaryAccepted" }
    }
}
