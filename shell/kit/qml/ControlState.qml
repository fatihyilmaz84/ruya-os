pragma Singleton
import QtQuick

// What every control says about itself while it is unavailable for now but still focusable (04 §5 "Buttons"): the one
// place of the words, so PrimaryButton and SecondaryButton (and the next control) do not drift. The look is
// `Theme.disabledOpacity` on the label, the fill and the border, never on the focus ring; the reason is the owner's
// status line (or toast): the control emits `blocked()` in place of `accepted()` (RUY-1581).
QtObject {
    // The one rule of Accept on a button (PrimaryButton, SecondaryButton: `dimmed` and the signals `accepted()` and
    // `blocked()`): dimmed, the button says so with `blocked()` (the owner gives the reason); else the select cue and
    // `accepted()`. `blocked()` itself plays no sound: an owner whose reason is a refusal plays Sfx.error().
    function activate(button) {
        if (button.dimmed) {
            button.blocked()
        } else {
            Sfx.select()
            button.accepted()
        }
    }

    // The one press-once rule of every control that acts on a key press (RUY-1592): the press is taken (it does not
    // bubble to the owner) and `action()` runs once per press; a key held down sends auto-repeats, which are taken
    // and do nothing. A control that is not a button (DialogButton, SettingRow, ChoiceRow) calls this from its
    // Keys handler; a button goes through `press()`. A control with a hold on Accept (AcceptHold) has its own path.
    function once(event, action) {
        event.accepted = true
        if (!event.isAutoRepeat)
            action()
    }

    // A Return or Enter press on a button. An `acceptOnRelease` button leaves the key to its owner (AcceptHold: a tap
    // on release, a long press for the Options menu, auto-repeat swallowed), dimmed or not; the owner's tap calls
    // `activate()`. Any other button activates on the press, once per press: a key held down repeats nothing.
    function press(button, event) {
        if (button.acceptOnRelease)
            event.accepted = false
        else
            once(event, () => activate(button))
    }

    // The accessible name: the label, then "unavailable" while `dimmed`.
    function accessibleName(label, dimmed) {
        return dimmed ? qsTr("%1, unavailable", "A dimmed button's accessible name: its label, then the state").arg(label) : label
    }
}
