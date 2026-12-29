pragma Singleton
import QtQuick

// What every control says about itself while it is unavailable for now but still focusable (04 §5 "Buttons"): the one
// place of the words, so PrimaryButton and SecondaryButton (and the next control) do not drift. The look is
// `Theme.disabledOpacity` on the label, the fill and the border, never on the focus ring; the reason is the owner's
// status line (or toast): the control emits `blocked()` in place of `accepted()` (RUY-1581).
QtObject {
    // The one rule of Accept on a button (PrimaryButton, SecondaryButton: `dimmed` and the signals `accepted()` and
    // `blocked()`): dimmed, the button says so with `blocked()` (the owner gives the reason); else the select cue and
    // `accepted()`. `blocked()` itself plays no sound: an owner whose reason is a refusal plays Sfx.error(). Busy
    // (PrimaryButton.busy: its action runs already) it does nothing.
    function activate(button) {
        if (button.busy)
            return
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

    // The hold on Accept that runs now (AcceptHold sets it on its press): there is one Accept, so at most one.
    property var acceptHold: null
    // Ends it with neither a tap nor a long press: the host took the keys (the shell while Guide is held, 02 §1.4b), and the
    // release will not come.
    function cancelHold() {
        if (acceptHold)
            acceptHold.cancel()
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

    // The one resolver of the hint bar (ADR-054, 04 section 5 "dimmed"; Shell.hintList is its only caller): what `hints`
    // (a page, a row, a modal) show for the focus on `item`. The nearest control at or above `item` that has `dimmed`
    // decides: while it is dimmed, Accept only says why (`blocked()` or the owner's toast), so no A verb and no Left/Right
    // adjust is shown; Back, Start Options, Sections and the rest stay. A button whose reason stands nowhere on the screen
    // (`answers`) keeps its A: only pressing it tells why. A component declares `hints` and `dimmed` and
    // never a filtered copy of its own (scripts/lint-hint-resolver.ps1 refuses one).
    function resolveHints(item, hints) {
        for (let p = item; p; p = p.parent) {
            if (p.dimmed === undefined)
                continue
            return p.dimmed ? hints.filter(h => (h.action !== "accept" || p.answers === true) && !(h.actions ?? []).includes("left")) : hints
        }
        return hints
    }

    // The accessible name: the label, then "unavailable" while `dimmed`.
    function accessibleName(label, dimmed) {
        return dimmed ? qsTr("%1, unavailable", "A dimmed button's accessible name: its label, then the state").arg(label) : label
    }
}
