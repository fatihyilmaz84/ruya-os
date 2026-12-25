.pragma library

// Moves the focus of the open Ruya Hub with the controller's keys, so that a change of its layout changes this file and not
// the tests (RUY-2033). `tc` is the test's TestCase (it has the shell, findChild, keyClick, compare).

function hub(tc) { return tc.findChild(tc.shell, "systemPanel") }

// To the control `key` ("home", "to:<id>", "audio:output", ...): Up/Down to its row, then Left/Right along it. "switch"
// (Switch profile) and the power choices lie one step deeper: `openPower` first, which "switch" does itself.
// Fails the test, naming the key, when it is not reached.
function goTo(tc, key) {
    const menu = hub(tc)
    const list = tc.findChild(tc.shell, "systemActions")
    if (key === "switch" && !menu.powerMode)
        openPower(tc)
    for (let i = 0; i < 30 && menu.currentKey !== key; ++i) {
        const at = menu.itemKeys.indexOf(menu.rowKeyOf(key))
        tc.keyClick(at > list.currentIndex ? Qt.Key_Down : at < list.currentIndex ? Qt.Key_Up
                    : menu.columnOf(key) > menu.currentColumn ? Qt.Key_Right : Qt.Key_Left)
    }
    tc.compare(menu.currentKey, key)
    tc.verify(tc.findChild(tc.shell, "quickMenuItem_" + key).focused, key + " has the focus ring")
}

// To the power choices, with the focus on the first (Sleep where the console can).
function openPower(tc) {
    goTo(tc, "panel:power")
    tc.keyClick(Qt.Key_Return)
    tc.tryCompare(hub(tc), "powerMode", true)
}
