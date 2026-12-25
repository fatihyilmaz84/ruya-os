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

// To the row `key` ("home", "app:<id>", "audio:output", "switch", ...): its tab, then Up/Down. Fails the test, naming the key,
// when it is not reached.
function goTo(tc, key) {
    openTab(tc, tabOf(key))
    const menu = hub(tc)
    if (menu.onBar)
        tc.keyClick(Qt.Key_Down)
    for (let i = 0; i < 30 && menu.currentKey !== key; ++i)
        tc.keyClick(menu.itemKeys.indexOf(key) > menu.itemKeys.indexOf(menu.currentRow) ? Qt.Key_Down : Qt.Key_Up)
    tc.compare(menu.currentKey, key)
    tc.tryVerify(() => rowOf(tc, key)?.focused === true, 2000, key + " has the focus ring")
}
function rowOf(tc, key) { return tc.findChild(tc.shell, "quickMenuItem_" + key) }

// ---- the Apps tab (RUY-2034) ----
// The row of the app in front (null: no app is in front, or its row is not on the screen).
function frontRow(tc) {
    const front = hub(tc).listedApps.find(a => a.front)
    return front ? rowOf(tc, front.key) : null
}
// It has the focus: where the Hub opens over an app, and A resumes.
function onFront(tc) { return frontRow(tc)?.focused === true }
// Its name.
function frontName(tc) { return tc.findChild(frontRow(tc), "hubAppName").text }
// Its state line, "" without one.
function frontState(tc) {
    const row = frontRow(tc)
    return row ? tc.findChild(row, "hubAppState").text : ""
}
// The Options menu of the app `key` ("app:<id>"; none: the one in front), with the focus on the row `id`.
function openOptions(tc, key, id) {
    goTo(tc, key ?? hub(tc).listedApps.find(a => a.front).key)
    tc.keyClick(Qt.Key_Menu)
    const menu = tc.findChild(tc.shell, "optionsMenu")
    tc.tryVerify(() => menu.shown && menu.activeFocus, 2000, "its Options menu is open")
    while (id !== undefined && menu.currentId !== id && menu.current < menu.rows.length - 1)
        tc.keyClick(Qt.Key_Down)
    if (id !== undefined)
        tc.compare(menu.currentId, id)
}
// On Close app of the app in front: the next Return closes it.
function toClose(tc) { openOptions(tc, null, "close") }

// To the first of the power choices (Sleep where the console can).
function openPower(tc) {
    openTab(tc, "power")
    goTo(tc, hub(tc).itemKeys.find(k => ["suspend", "restart", "poweroff"].includes(k)))
}

// A record of `Shell.hubApps`, for a Hub alone (a QuickMenu without its shell): `more` sets what matters to the test.
function appRecord(appId, title, more) {
    return Object.assign({ key: "app:" + appId, appId: appId, instance: "x-" + appId, itemId: "", title: title, art: null, game: true,
                           front: false, frozen: false, started: Date.now() / 1000 - 12 * 60, ledgerId: "" }, more)
}
