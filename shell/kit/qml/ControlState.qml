pragma Singleton
import QtQuick

// What every control says about itself while it is unavailable for now but still focusable (04 §5 "Buttons"): the one
// place of the words, so PrimaryButton and SecondaryButton (and the next control) do not drift. The look is
// `Theme.disabledOpacity` on the label, the fill and the border, never on the focus ring; the reason is the owner's
// status line (or toast): the control emits `blocked()` in place of `accepted()` (RUY-1581).
QtObject {
    // Accept (a Return or Enter press) on a button with `dimmed`, `acceptOnRelease` and the signals `accepted()` and
    // `blocked()`: the one rule of both button kinds. Dimmed: `blocked()` on the press, also when the owner acts on the
    // release, so the key never reaches the owner's hold; else an `acceptOnRelease` button leaves the key to its owner;
    // else the select cue and `accepted()`.
    function accept(button, event) {
        if (button.dimmed) {
            button.blocked()
        } else if (button.acceptOnRelease) {
            event.accepted = false
        } else {
            Sfx.select()
            button.accepted()
        }
    }

    // The accessible name: the label, then "unavailable" while `dimmed`.
    function accessibleName(label, dimmed) {
        return dimmed ? qsTr("%1, unavailable", "A dimmed button's accessible name: its label, then the state").arg(label) : label
    }
}
