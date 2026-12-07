import QtQuick

// The Systems tab (04 §5.6 "Systems", RUY-1569): a stub until RM-1 (RUY-1409) draws the grid of system tiles. What it
// has is its title and the first run: the library answered and holds no game.
RomPage {
    title: qsTr("Systems")
    condition: library.problem !== "" ? library.problem : (library.empty ? "empty" : "ready")
}
