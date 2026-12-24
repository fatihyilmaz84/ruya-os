import QtQuick
import RuyaShell

// The Guide button's press, release and hold (RUY-2116, 02 §1.4b). One press has two meanings and the release decides:
//
//   tapped()  the button was let go before `Theme.guideHoldMs`: Ruya Hub opens, or closes when it is open.
//   held()    it was held that long: the power card. Its release does nothing.
//
// `active` lasts from the press to the end of either. Meanwhile the game in front is paused (Shell.overlayUp) and
// KeyRouter keeps every key from the app and the page. It is still true while the two signals are handled, and that
// order matters: the Hub or the card is open before the hold ends, so the game sees one Freeze and no Thaw between.
//
// `key` is the one that started it: with a pad's Guide (HomePage) down, a keyboard's Super is not its release. A new
// press of `key` (not a repeat) is a new hold: the release of the one before was lost. A hold whose release never
// comes ends at `Theme.guideHoldMs`.
QtObject {
    id: hold

    property bool active: false
    property int key: 0
    readonly property bool ringShown: clock.ringShown
    readonly property real ringProgress: clock.ringProgress

    signal tapped()
    signal held()

    function press(pressed, autoRepeat) {
        if (autoRepeat || (active && pressed !== key))
            return
        key = pressed
        clock.start()
        active = true
    }

    function release(released, autoRepeat) {
        if (!autoRepeat && active && released === key)
            letGo()
    }

    // The button counts as let go now: its release, or its pad that went away.
    function letGo() {
        if (!active)
            return
        clock.stop()
        tapped()
        active = false
    }

    // Ends the hold with neither signal.
    function cancel() {
        clock.stop()
        active = false
    }

    property HoldClock clock: HoldClock {
        holdMs: Theme.guideHoldMs
        onElapsed: {
            hold.held()
            hold.active = false
        }
    }
}
