import QtQuick

// The column of a SettingsPane's rows, and what the pane says to all of them at once. Internal (RUY-2499).
Column {
    // A row whose name does not fit beside what it draws at its right changes its form (04 §5.20).
    property bool twoLine: false
    // A step, a toggle: nothing happens (their setting is still being read).
    property bool held: false
    // The longest name or detail of the pane's sliders: they change their form together.
    property real sliderText: 0
    // The pane's height: a row grows for a second line only while it stays whole in it.
    property real room: 0
}
