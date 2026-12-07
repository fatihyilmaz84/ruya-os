pragma Singleton
import QtQuick

// What every control says about itself while it is unavailable for now but still focusable (04 §5 "Buttons"): the one
// place of the words, so PrimaryButton and SecondaryButton (and the next control) do not drift. The look is
// `Theme.disabledOpacity` on the label, the fill and the border, never on the focus ring; the reason is the owner's
// status line.
QtObject {
    // The accessible name: the label, then "unavailable" while `dimmed`.
    function accessibleName(label, dimmed) {
        return dimmed ? qsTr("%1, unavailable", "A dimmed button's accessible name: its label, then the state").arg(label) : label
    }
}
