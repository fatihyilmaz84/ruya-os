.pragma library

// Moves the focus of the open Ruya Hub with the controller's keys, so that a change of its layout changes this file and not
// the tests (RUY-2033). `tc` is the test's TestCase (it has the shell, findChild, keyClick, compare).

function hub(tc) { return tc.findChild(tc.shell, "systemPanel") }

// The tab a control lies in.
function tabOf(key) {
    const prefix = key.split(":")[0]
    if (["notifications", "performance", "audio", "controllers"].includes(prefix))
        return prefix
    return ["settings", "switch", "suspend", "restart", "poweroff"].includes(key) ? "power" : "apps"
}

// To the tab `name` with LB/RB; the focus ends where the Hub puts it. Waits for all of its rows: the list builds the ones
// after the first in the frames that follow.
function openTab(tc, name) {
    const keys = tc.findChild(tc.shell, "hubTabBar").keys
    const menu = hub(tc)
    for (let i = 0; i < keys.length && menu.currentTab !== name; ++i)
        tc.keyClick(keys.indexOf(name) > keys.indexOf(menu.currentTab) ? Qt.Key_PageDown : Qt.Key_PageUp)
    tc.compare(menu.currentTab, name)
    tc.tryCompare(menu, "swap", 1)
    tc.tryVerify(() => menu.itemKeys.every(k => tc.findChild(tc.shell, "quickMenuItem_" + k) !== null), 2000, name + ": every row is there")
}

// To the control `key` ("home", "to:<id>", "audio:output", "switch", ...): its tab, then Up/Down to its row and Left/Right
// along it. Fails the test, naming the key, when it is not reached.
function goTo(tc, key) {
    openTab(tc, tabOf(key))
    const menu = hub(tc)
    if (menu.onBar)
        tc.keyClick(Qt.Key_Down)
    const list = menu.tab.list
    for (let i = 0; i < 30 && menu.currentKey !== key; ++i) {
        const row = list.rowKeyOf(key)
        const at = menu.itemKeys.indexOf(row), now = menu.itemKeys.indexOf(menu.currentRow)
        const column = k => list.controlsOf(row).indexOf(k)
        tc.keyClick(at > now ? Qt.Key_Down : at < now ? Qt.Key_Up : column(key) > column(menu.currentKey) ? Qt.Key_Right : Qt.Key_Left)
    }
    tc.compare(menu.currentKey, key)
    tc.tryVerify(() => tc.findChild(tc.shell, "quickMenuItem_" + key)?.focused === true, 2000, key + " has the focus ring")
}

// To the first of the power choices (Sleep where the console can).
function openPower(tc) {
    openTab(tc, "power")
    goTo(tc, hub(tc).itemKeys.find(k => ["suspend", "restart", "poweroff"].includes(k)))
}
