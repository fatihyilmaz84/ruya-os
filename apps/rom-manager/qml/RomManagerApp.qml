pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit
import RuyaPlatform

// The ROM Manager's UI (org.ruyaos.RomManager, 04 §5.6), one FocusScope that RomManagerWindow and the tests host:
// the frame every page of the app plugs into (RUY-1569, RM-0b). Its parts, all placed from the safe area and the
// tokens, none from a literal:
//
//   ground      a plain `background` rectangle: an app draws its own L0 (04 §5.6; the shell's Backdrop is not in
//               RuyaKit and the console hides its own L0 while an app is in front)
//   artwork     over the ground, for a page that is the whole screen (`RomPage.ownScreen`, the game page): what it draws behind
//               itself. Such a page has its own title, so page title and library size are hidden, and it says when the tab bar
//               gives way (`barShown`)
//   tab bar     the kit's TabBar at the safe area's top left: Systems, Storage, Import, Settings
//   library size  at the top right, level with the bar: "1,284 games · 18.4 GB", hidden while there is no game
//   page title  the kit's PageTitle, the current page's name
//   pages       a stack in the content area: the current tab's root and the pages pushed over it (one system, a
//               place, a game). Every page is a RomPage: it has a `title`, its `hints` and `focusFirst()`
//   hint bar    the kit's HintBar and HintShade: the page's hints, Back on a pushed page, Tabs always
//
// Keys. LB/RB (PageUp/PageDown) switch the tab and stop at the ends (no wrap), from the bar and from a page that does
// not take them for itself (the lists that choose games jump with them, RomChoice). Up
// that no item of a page took (its first row) goes to the tab pill, and Down from the pill returns to the item
// the focus left (remembered here); a page with no focus stop rests the focus on the pill. Back pops a pushed page;
// at a tab root it is accepted and does nothing (never a quit: the Guide is the way out, and it is the shell's:
// the Home key is not handled here). A tab switch drops the pages pushed over the tab it leaves.
// A page that has nothing left to show asks to be taken away (`popRequested`): the frame drops it and every page over
// it and lands where Back would.
//
// The library (RomLibrary) is read once at start and again when the collection changes; the first page is made
// when it has answered, so no page opens on a state it will leave a moment later.
FocusScope {
    id: root
    objectName: "romManager"

    // The app's name in the UI language: the window's title.
    readonly property string appName: qsTr("ROM Manager")

    readonly property real u: height / 1080 * Theme.uiScale
    readonly property real marginX: width * Theme.safeArea
    readonly property real marginY: height * Theme.safeArea

    // The tabs: ids in order and their words (the pill's word and its accessible name).
    readonly property var tabKeys: ["systems", "storage", "import", "settings"]
    readonly property var tabLabels: [qsTr("Systems"), qsTr("Storage"), qsTr("Import"), qsTr("Settings")]
    readonly property var tabPages: [systemsTab, storageTab, importTab, settingsTab]
    // The pages a page can push (RomPage.pushRequested), by kind.
    readonly property var pageKinds: ({ system: systemPage, game: gamePage, needs: needsPage, place: placePage, move: movePage })

    // The pages on screen, the tab's root first; only the last one is shown. `page` is that one.
    property var stack: []
    readonly property Item page: stack.length > 0 ? stack[stack.length - 1] : null
    readonly property bool pushed: stack.length > 1
    // The item the focus left when Up went to the tab pill: where Down returns.
    property Item returnItem: null

    // What the buttons declare: the page's, Back when a page is pushed (never at a tab root), the tabs. A page with a
    // dialog open (`modal`) says what the dialog's buttons do and nothing else: the dialog takes every key. A page that
    // names LB and RB itself (a long list that they jump through, RomChoice) has them: the bar says no "Tabs" then.
    readonly property var declaredHints: {
        const own = page ? page.hints : []
        if (page && page.modal)
            return own
        const taken = own.some(h => h.actions?.includes("tabNext"))
        return own.concat(pushed ? [{ action: "back", text: qsTr("Back") }] : [],
                          taken ? [] : [{ actions: ["tabPrev", "tabNext"], text: qsTr("Tabs") }])
    }
    // What the hint bar shows: the declared list through the one resolver (ADR-054), as the shell's bar does. A dimmed
    // control under the focus (a header button, a settings row) drops A; a page never filters for it itself.
    readonly property var hints: ControlState.resolveHints(root.Window.activeFocusItem, declaredHints)

    // Makes a page of `component` in the content area and wires it to the frame. The page is hidden until the
    // stack shows it.
    function createPage(component, properties) {
        const item = component.createObject(pageHost, Object.assign({
            overlay: dialogLayer, ground: artworkLayer, jobs: romJobs,
            bleedSide: Qt.binding(() => root.marginX), bleedTop: Qt.binding(() => pageHost.y),
            bleedBottom: Qt.binding(() => root.marginY + Theme.hintBand(root.u)),
            safeTop: Qt.binding(() => root.marginY), barFocused: Qt.binding(() => tabBar.activeFocus),
            barRect: Qt.binding(() => Qt.rect(tabBar.x, tabBar.y, tabBar.width, tabBar.height)),
            headRoom: Qt.binding(() => pageHost.y - tabBar.y - tabBar.height)
        }, properties))
        if (!item) {
            console.warn("rom-manager: a page could not be made:", component.errorString())
            return null
        }
        item.visible = false
        item.pushRequested.connect(root.push)
        item.leaveRequested.connect(root.leaveToTab)
        item.popRequested.connect(() => root.popTo(item, tabBar.activeFocus && root.parked !== item))
        item.focusStopChanged.connect(() => root.settleFocus(item))
        item.modalChanged.connect(() => root.settleFocus(item))
        return item
    }

    function setStack(items) {
        stack = items
        items.forEach((p, i) => { p.visible = i === items.length - 1 })
    }

    function dropPages(items) {
        items.forEach(p => {
            p.visible = false
            p.destroy()
        })
    }

    // The tab whose pages are shown.
    property int shownTab: 0

    // Shows the root page of a tab, dropping what was shown. `landing`: the focus goes to the page, else it stays
    // on the tab pill when it was there (LB/RB and Left/Right on the bar keep the player on the bar).
    function showTab(index, landing) {
        shownTab = index
        const onPill = tabBar.activeFocus
        const old = stack
        returnItem = null
        const first = createPage(tabPages[index], {})
        setStack(first ? [first] : [])
        dropPages(old)
        if (landing || !onPill)
            focusPage()
        else
            tabBar.forceActiveFocus()
    }

    // A page over the current one: `kind` is one of `pageKinds`, `properties` its title and id.
    function push(kind, properties) {
        const component = pageKinds[kind]
        if (!component) {
            console.warn("rom-manager: no page of kind", kind)
            return
        }
        const item = createPage(component, properties)
        if (!item)
            return
        returnItem = null
        setStack(stack.concat([item]))
        focusPage()
    }

    // Back: pops a pushed page and gives the focus to the page below; at a tab root nothing (accepted, no sound).
    function back() {
        if (!pushed || page.guard?.ask(root.back))
            return
        Sfx.back()
        popTo(stack[stack.length - 1])
    }

    // Takes `item` away with every page over it (a page asked for it: it has nothing left to show) and gives the focus to
    // the page below, as Back does; `keepBar`: it stays on the tab pill (the player is there, and pressed nothing). The root of
    // a tab stays.
    function popTo(item, keepBar) {
        const at = stack.indexOf(item)
        if (at < 1)
            return
        const dropped = stack.slice(at)
        returnItem = null
        setStack(stack.slice(0, at))
        dropPages(dropped)
        if (!keepBar)
            focusPage()
    }

    // The page whose focus rests on the tab pill because it has no stop (it is loading, or empty): it takes it when a stop comes,
    // unless the focus has left the pill since.
    property RomPage parked: null

    // The focus goes where a page takes it, else the tab pill (a page with no focus stop rests it there).
    function focusPage() {
        if (!page || !page.focusFirst()) {
            tabBar.forceActiveFocus()
            parked = page
        }
    }

    // A page's focus stop moved (its state changed): when the focus was in it and lost its item (it rests on the
    // page itself, or on nothing of the app), take it back to where the page takes it. Never from under an open dialog:
    // that is on `dialogLayer`, outside the page, and has every key. Its closing asks again, for the item it would give
    // the focus back to may be gone.
    function settleFocus(item) {
        Qt.callLater(() => {
            // `root` is null when the app went before the call came.
            if (!root || item !== root.page || item.modal)
                return
            const focused = root.Window.activeFocusItem
            if (focused === item || (!tabBar.activeFocus && !item.activeFocus) || root.parked === item)
                root.focusPage()
        })
    }

    // LB/RB: the next or previous tab, stopping at the ends.
    function stepTab(direction) {
        const next = Math.max(0, Math.min(tabKeys.length - 1, tabBar.currentIndex + direction))
        if (next !== tabBar.currentIndex)
            tabBar.currentIndex = next
    }

    // Up from a page's first row: to the tab pill, remembering the item it left.
    function leaveToTab() {
        returnItem = root.Window.activeFocusItem
        tabBar.forceActiveFocus()
    }

    // Down from the tab pill: back to the item the focus left, else where the page takes it.
    function returnToPage() {
        const item = returnItem
        returnItem = null
        if (item && item.visible && item.enabled)
            item.forceActiveFocus()
        else
            focusPage()
    }

    Rectangle {
        id: ground
        anchors.fill: parent
        color: Theme.background
    }

    // Over the ground, under everything else: where a page that is the whole screen puts its artwork (RomPage.ground).
    Item {
        id: artworkLayer
        anchors.fill: parent
    }

    RomJobs { id: romJobs }

    RomLibrary {
        id: romLibrary
        onPhaseChanged: {
            if (phase !== "loading" && root.page === null)
                root.showTab(tabBar.currentIndex, true)
        }
    }

    RomSettings { id: romSettings }

    Component { id: systemsTab; RomSystemsPage { library: romLibrary; settings: romSettings; u: root.u } }
    Component { id: storageTab; RomStoragePage { library: romLibrary; settings: romSettings; u: root.u } }
    Component { id: importTab; RomImportPage { library: romLibrary; settings: romSettings; u: root.u } }
    Component { id: settingsTab; RomSettingsPage { library: romLibrary; settings: romSettings; u: root.u } }
    Component { id: systemPage; RomSystemPage { library: romLibrary; settings: romSettings; u: root.u } }
    Component { id: placePage; RomPlacePage { library: romLibrary; settings: romSettings; u: root.u } }
    Component { id: needsPage; RomNeedsPage { library: romLibrary; settings: romSettings; u: root.u } }
    Component { id: movePage; RomMovePage { library: romLibrary; settings: romSettings; u: root.u } }
    Component { id: gamePage; RomGamePage { library: romLibrary; settings: romSettings; u: root.u } }

    PageTitle {
        id: heading
        objectName: "pageTitle"
        u: root.u
        marginX: root.marginX
        marginY: root.marginY
        text: root.page ? root.page.title : ""
        visible: !root.page || !root.page.ownScreen
        opacity: root.page ? root.page.headShown : 1
    }

    // The content area: 204 u under the safe area's top, y 258 at 1080p (04 §5.6 "Frame": where the first row of every
    // page starts, the Systems tab's tiles, the Import tab's rows), down to the hint bar as Page.qml's content ends
    // (y 962).
    Item {
        id: pageHost
        objectName: "pageHost"
        readonly property real topOffset: 204 * root.u   // token-ok: component-local, 04 §5.6 "Frame" (content from y 258 = 54 + 204)
        anchors {
            left: parent.left; leftMargin: root.marginX
            right: parent.right; rightMargin: root.marginX
            top: parent.top; topMargin: root.marginY + topOffset
            bottom: parent.bottom; bottomMargin: root.marginY + Theme.hintBand(root.u)
        }
    }

    Text {
        id: librarySize
        objectName: "librarySize"
        anchors.right: parent.right
        anchors.rightMargin: root.marginX
        y: root.marginY
        height: tabBar.height
        // Only where it is clear of the tabs: at 200 % they take its room (§5.18).
        visible: romLibrary.games > 0 && (!root.page || !root.page.ownScreen) && x >= tabBar.x + tabBar.width + Theme.spaceL * root.u
        verticalAlignment: Text.AlignVCenter
        textFormat: Text.PlainText
        color: Theme.text
        font.pixelSize: Theme.typeBody * root.u
        text: qsTr("%1 · %2", "The library size: the number of games, then what they take on disk")
            .arg(qsTr("%Ln game(s)", "The library size: how many games the library holds", romLibrary.games))
            .arg(Format.bytes(romLibrary.bytes))
    }

    HintShade {
        id: hintShade
        objectName: "hintShade"
        // Under an open dialog too, whatever its page says: the hints it shows are the dialog's.
        opacity: root.page && !root.page.shadeShown && !root.page.modal ? 0 : 1
        z: 29.5
        u: root.u
        marginY: root.marginY
        // A dialog stands on the hint band, and the shade starts under it, so its foot is as bright as the rest (as the
        // shell's): a sheet may reach to `spaceXs` over the bar (RomSheet), lower than the band's `spaceM`.
        rise: root.page && root.page.modal ? (Theme.spaceXs - Theme.spaceM) * root.u
              : root.page && root.page.shadeOnBand ? 0 : Theme.shadeRise(root.u)
        Behavior on rise { NumberAnimation { duration: Theme.overlayMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap } }
        hintBar: hintBar
    }

    FocusedName {
        objectName: "focusedName"
        z: 30
        u: root.u
        marginX: root.marginX
        hintBar: hintBar
        fullName: root.page ? root.page.focusedName : ""
    }

    HintBar {
        id: hintBar
        objectName: "hintBar"
        z: 30
        x: root.marginX
        y: root.height - root.marginY - height
        u: root.u
        hints: root.hints
    }

    TabBar {
        id: tabBar
        objectName: "tabBar"
        x: root.marginX
        y: root.marginY
        u: root.u
        keys: root.tabKeys
        labels: root.tabLabels
        focus: true
        opacity: activeFocus || !root.page || root.page.barShown ? 1 : 0
        Behavior on opacity { NumberAnimation { duration: Theme.glideMs } }
        // Over a flat ground the glass blurs nothing: it reads as glassStrong over `background` (04 §5.6).
        blurSource: ground
        blurX: x
        blurY: y
        onCurrentIndexChanged: {
            // Back to the tab that is shown: the pill, put back while its page asks.
            if (romLibrary.phase === "loading" || (root.page && currentIndex === root.shownTab))
                return
            const wanted = currentIndex
            if (root.page?.guard?.ask(() => tabBar.currentIndex = wanted))
                currentIndex = root.shownTab
            else
                root.showTab(wanted, false)
        }
        onActiveFocusChanged: {
            if (!activeFocus)
                root.parked = null
        }
        onStepRequested: direction => root.stepTab(direction)
        onBackRequested: root.back()
        onDownRequested: root.returnToPage()
    }

    // Where a page puts its dialog (RomPage.overlay): over the page and the tab bar, under the hint shade and the hint
    // bar, which names the dialog's buttons (04 §3, the draw order: modals L3 at z 20, the hint bar at z 30).
    Item {
        id: dialogLayer
        objectName: "dialogLayer"
        z: 20
        anchors.fill: parent
    }

    Keys.onPressed: event => {
        if (event.key === Qt.Key_PageUp || event.key === Qt.Key_PageDown) {
            root.stepTab(event.key === Qt.Key_PageDown ? 1 : -1)
            event.accepted = true
        } else if (event.key === Qt.Key_Up && !tabBar.activeFocus) {
            root.leaveToTab()
            event.accepted = true
        } else if (BackKey.isBackOrBackspace(event.key)) {
            ControlState.once(event, root.back)      // one press, one level
        }
    }

    // Lifecycle (ADR-015 A3.1): register at start, so the console's events (and RomsManage's signals, which
    // reach only a registered connection) come to this instance; answer Stopping once the app's data is on
    // disk. The app keeps no data of its own yet, so it answers at once.
    Connections {
        target: Lifecycle

        function onRegisterInstanceFinished(call, status) {
            if (status !== "ok")
                console.warn("rom-manager: Lifecycle.Register answered", status)
        }

        function onStopping(deadlineMs) {
            Lifecycle.saveDone()
        }
    }

    Component.onCompleted: Lifecycle.registerInstance()
}
