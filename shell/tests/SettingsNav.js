.pragma library

// Selects a Settings category by its key ("storage", "about", ...: the keys list in
// SettingsPage.qml) with the controller's Up/Down keys, so that adding a category never changes
// a test (RUY-640). `tc` is the test's TestCase (it has the shell, findChild, keyClick, compare);
// the category list must have focus. Fails the test, naming the key, when it is not listed.
function select(tc, key) {
    const list = tc.findChild(tc.shell, "categoryList")
    tc.tryVerify(() => list !== null && list.activeFocus, 2000, "category list has focus")
    const at = () => tc.findChild(tc.shell, "page_settings").categories.findIndex(c => c.key === key)
    tc.verify(at() >= 0, "the " + key + " category is listed")
    for (let i = 0; i < 30 && list.currentIndex < at(); ++i)
        tc.keyClick(Qt.Key_Down)
    for (let i = 0; i < 30 && list.currentIndex > at(); ++i)
        tc.keyClick(Qt.Key_Up)
    tc.compare(list.currentItem.objectName, "category_" + key, "the " + key + " category is selected")
}

// Opens Settings on the category `key` and enters its pane with Right: the pane, which has the focus.
function openPane(tc, key) {
    tc.shell.openPage("settings", { category: key })
    tc.tryCompare(tc.shell, "currentPage", "settings")
    const page = tc.findChild(tc.shell, "page_settings")
    tc.compare(page.current.key, key, "Settings opens on " + key)
    tc.tryVerify(() => tc.findChild(page, "categoryList").activeFocus, 2000, "the category list has the focus")
    tc.keyClick(Qt.Key_Right)
    tc.tryVerify(() => page.currentPane.activeFocus, 2000, "the pane has the focus")
    return page.currentPane
}
