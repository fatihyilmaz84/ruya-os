pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The Ruya Hub (02 §1.6, 04 §5.11, RUY-2033): what Guide opens. One fixed panel on the left over a scrim, over the live app, the
// open page or Home: the tab bar, the name of the tab on screen and one region with that tab's rows. The frame has the same size
// on every tab and never scrolls; the region does. Which tabs there are is HubTabs'; each tab is one HubTab file (HubAppsTab,
// HubAudioTab, ...), and only the one on screen exists. The clock, network, batteries and players are not here: the shell's
// status tray stands beside the panel.
//
// Focus: one FocusScope with two places, the bar and the region (whose tab has the list). LB/RB step the tabs from both; the
// focus goes to the new tab's first row, or stays on the bar when the player went up to it; a tab without a row leaves it on the
// bar. From the bar the way down is always to the first row. Back closes the Hub from everywhere, as Guide does. Modal: every
// key is taken here. A power choice asks the shell to do it (`powerRequested`). The fill is `glassOpaque` on every tier until the blurred glass of the Hub is built (B-003, 04 §3.6).
Item {
    id: menu

    property real u: 1
    property real marginX: 0
    property real marginY: 0
    // Room kept free at the bottom for the hint bar (the shell sets it, T-448): the panel never reaches it.
    property real bottomReserve: 0
    property bool open: false
    // Open and at rest: the fade and the slide have ended (the open-time probe, T-455).
    readonly property bool settled: open && opacity === 1 && slide.x === 0
    // The Hold ring stands where the panel is (02 §1.4b): the panel slides out, the scrim stays.
    property bool stepsAside: false

    // An app is in front: Back resumes it.
    property bool hasApp: false
    // The running apps (Shell.hubApps), the one in front first, then the last used first.
    property var apps: []
    // Their order as the Hub opened: it stays while the Hub is open, whatever comes to the front meanwhile. An app that starts
    // comes last.
    property var appOrder: []
    readonly property var listedApps: {
        const place = a => appOrder.includes(a.key) ? appOrder.indexOf(a.key) : appOrder.length
        return apps.slice().sort((a, b) => place(a) - place(b))
    }
    onAppsChanged: if (open) appOrder = listedApps.map(a => a.key)
    // The Apps tab has a Home button: an app or a page lies under the Hub.
    property bool homeOffered: false
    // The app whose Options menu is open over the Hub ("" for none).
    property string optionsKey: ""
    // What the app in front is (the shell's `frontKind`, RUY-1856): "game", "app", or "" while that cannot be said yet; until
    // then no tab goes for it. Read only while `hasApp`.
    property string appKind: "game"
    readonly property alias panel: panel

    signal closeRequested()           // Back, or A on the app in front (Resume)
    signal homeRequested()
    signal appOptionsRequested(string key, Item item)    // the Options menu of the app `key`, placed at its row
    signal switchToRequested(string appId)
    signal powerRequested(string action)    // suspend | restart | poweroff | switch (PowerChoices)
    signal settingsRequested(string category) // a tab's link to Settings: the shell leaves the Hub and opens it ("" its first)
    // The Notifications tab (RUY-414): "See all" opens the centre sheet above the Hub; A on an item runs its
    // first action (Shell.runNotificationAction) or opens its source (Shell.openNotificationSource).
    signal notificationsRequested()
    signal notificationActionRequested(var item, string action)
    signal notificationOpenRequested(var item)

    // The panel's right edge while it stands: what the Hub leaves free beside it (the tray, the volume OSD).
    readonly property real panelRight: marginX + panel.width

    // ---- the tabs ------------------------------------------------------------------------------------------
    HubTabs {
        id: tabs
        hasApp: menu.hasApp
        frontIsGame: menu.appKind !== "app"
        quietMode: NotificationCentre.quiet
        unread: NotificationCentre.unreadCount
        // The bar writes its own index on Left/Right, so the two follow each other by hand. The index moves without the tab
        // when another tab comes or goes.
        onCurrentIndexChanged: bar.currentIndex = currentIndex
        onCurrentChanged: if (menu.tab !== null) menu.showCurrentTab()      // null while the Hub is being built
    }
    readonly property string currentTab: tabs.current
    readonly property HubTab tab: region.item as HubTab
    // Where every open starts, nowhere deeper: the player has not gone on in it (the lost pad's Hub may close by itself).
    readonly property bool onFirstTab: currentTab === "apps"
    // The bar has the focus, or gets it back when what lies over the Hub closes.
    readonly property bool onBar: bar.focus
    // The player went to the bar himself (Up, or Left/Right on it); else the focus is there for want of a row.
    property bool barChosen: false

    readonly property var tabComponents: ({ apps: appsTab, notifications: notificationsTab, performance: performanceTab, audio: audioTab,
                                            controllers: controllersTab, power: powerTab })
    Component {
        id: appsTab
        HubAppsTab {
            u: menu.u
            active: menu.open
            heading: menu.regionHeading
            overhang: menu.regionOverhang
            onBar: menu.onBar
            apps: menu.listedApps
            homeOffered: menu.homeOffered
            optionsKey: menu.optionsKey
            onResumeRequested: menu.closeRequested()
            onHomeRequested: menu.homeRequested()
            onOptionsRequested: (key, item) => menu.appOptionsRequested(key, item)
            onSwitchToRequested: appId => menu.switchToRequested(appId)
        }
    }
    Component {
        id: notificationsTab
        HubNotificationsTab {
            u: menu.u
            active: menu.open
            heading: menu.regionHeading
            overhang: menu.regionOverhang
            onBar: menu.onBar
            onNotificationsRequested: menu.notificationsRequested()
            onNotificationActionRequested: (item, action) => menu.notificationActionRequested(item, action)
            onNotificationOpenRequested: item => menu.notificationOpenRequested(item)
        }
    }
    Component {
        id: performanceTab
        HubPerformanceTab {
            u: menu.u
            active: menu.open
            heading: menu.regionHeading
            overhang: menu.regionOverhang
            onBar: menu.onBar
        }
    }
    Component {
        id: audioTab
        HubAudioTab {
            u: menu.u
            active: menu.open
            heading: menu.regionHeading
            overhang: menu.regionOverhang
            onBar: menu.onBar
            onOutputListRequested: {
                outputSlot.active = true
                menu.outputList.open()
            }
        }
    }
    Component {
        id: controllersTab
        HubControllersTab {
            u: menu.u
            active: menu.open
            heading: menu.regionHeading
            overhang: menu.regionOverhang
            onBar: menu.onBar
            onSettingsRequested: category => menu.settingsRequested(category)
        }
    }
    Component {
        id: powerTab
        HubPowerTab {
            u: menu.u
            active: menu.open
            heading: menu.regionHeading
            overhang: menu.regionOverhang
            onBar: menu.onBar
            onSettingsRequested: category => menu.settingsRequested(category)
            onPowerRequested: action => menu.powerRequested(action)
        }
    }

    // The region gets the tab that HubTabs names, sliding in from the side of the step; a tab that took the place of one that
    // went (no side) is there at once. The rows that go take the focus with them, so `keeper` holds it meanwhile.
    function showCurrentTab() {
        const inRegion = region.focus
        if (inRegion)
            keeper.focus = true
        region.sourceComponent = tabComponents[tabs.current]
        if (inRegion)
            focusRows()
        if (tabs.direction === 0)
            endSwap()
        else
            swapAnimation.restart()
    }
    // The focus on the tab's current row, else on the bar.
    function focusRows() {
        barChosen = false
        if (tab.hasRows)
            region.focus = true
        else
            bar.focus = true
    }
    // From the bar into the rows: the first one, wherever the list stood (rows may have come over it meanwhile).
    function enterRows() {
        tab.list.toFirst()
        focusRows()
    }
    function step(delta) {
        if (!tabs.step(delta))
            return
        if (!onBar)                          // the bar has its own sound
            Sfx.navigate()
        else if (!barChosen)
            focusRows()
    }
    function backToFirstTab() {
        tabs.reset()
        endSwap()
        tab.list.toFirst()
        focusRows()
    }

    // 0 -> 1 while the region changes (a cut under reduced motion).
    property real swap: 1
    NumberAnimation {
        id: swapAnimation
        target: menu
        property: "swap"
        from: 0
        to: 1
        duration: Theme.focusMs
        easing.type: Easing.Bezier
        easing.bezierCurve: Theme.easeSnap
    }
    function endSwap() {
        swapAnimation.stop()
        swap = 1
    }

    Connections {
        target: menu.tab
        function onUpRequested() {
            menu.barChosen = true
            bar.focus = true
            Sfx.navigate()
        }
        function onHasRowsChanged() {
            if (region.focus)
                menu.focusRows()
        }
    }

    // Where the focus is in the tab's rows (HubRowList): `currentRow` also while it is on the bar, `currentKey` "" then.
    readonly property var itemKeys: tab?.list.itemKeys ?? []
    readonly property string currentRow: tab?.currentKey ?? ""
    readonly property string currentKey: onBar ? "" : currentRow

    // The focus on the row with this key (the sheet over the Hub closed; a row that has gone leaves it where it is).
    function focusRowKey(key) {
        tab.list.toRow(key)
        focusRows()
        takeFocus()
    }
    // The focus back where the Hub had it; on the bar where the tab has no row left (the last app ended under its menu).
    function takeFocus() {
        if (!onBar && !tab.hasRows)
            focusRows()
        const holder = outputList?.shown ? outputList : frame
        holder.forceActiveFocus()
    }
    readonly property OutputPicker outputList: outputSlot.item as OutputPicker

    // An app was closed from its row: A does nothing for a moment (HubRowList).
    function guardAccept() { tab.list.guardAccept() }

    // What the buttons do on the focused row: the hint bar's list (02 §1.6). B resumes on the row of the app in front too, but the
    // verb is shown once (RUY-401). The tabs' hint is the one that goes where the others need the room.
    readonly property var ownHints: [
        ...(!onBar ? (tab?.hints ?? []) : tab?.hasRows ? [{ action: "accept", text: qsTr("Select") }] : []),
        ...(!onBar && tab?.list.current?.resumes ? [] : [{ action: "back", text: hasApp ? qsTr("Resume") : qsTr("Close") }])
    ]
    readonly property var hints: outputList?.shown ? outputList.modalHints : hintProbe.implicitWidth <= width - 2 * marginX ? hintProbe.hints : ownHints
    HintBar {
        id: hintProbe
        visible: false
        u: menu.u
        hints: [...menu.ownHints, { actions: ["tabPrev", "tabNext"], text: qsTr("Tabs") }]
    }

    // Opens the Hub on its first tab: the first row there is (the app in front, when one is), else the bar. Nothing of an earlier
    // visit is remembered. Called by the shell after it has noted where the focus was.
    function present() {
        appOrder = apps.map(a => a.key)
        backToFirstTab()
        takeFocus()
    }

    anchors.fill: parent
    opacity: open ? 1 : 0
    visible: open || opacity > 0       // from the open itself: the catcher takes input before the fade's first frame
    Behavior on opacity { NumberAnimation { duration: Theme.overlayMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap } }
    // The first tab is there again before the next Guide, but not while the panel is still seen leaving.
    onVisibleChanged: if (!visible && tab !== null) backToFirstTab()
    // Modal: nothing leaks to what lies underneath. The rows' and the bar's own keys are theirs; holding Back is not a second press.
    Keys.onPressed: event => {
        event.accepted = true
        if (event.key === Qt.Key_PageDown || event.key === Qt.Key_PageUp)
            step(event.key === Qt.Key_PageDown ? 1 : -1)
        else if (!event.isAutoRepeat && BackKey.isBackOrBackspace(event.key))
            closeRequested()
    }
    onOpenChanged: {
        if (open) {
            Sfx.open()
        } else {
            Sfx.close()
            if (outputList)
                outputList.shown = false        // the shell gives the focus on
        }
    }

    Rectangle {
        anchors.fill: parent
        color: Theme.scrimOverlay
    }

    // Nothing of the mouse or touch reaches the app or the page under the open menu.
    PointerCatcher {
        objectName: "hubCatcher"
        anchors.fill: parent
        visible: menu.open
    }

    // The panel slides in from the left over overlayMs.
    Item {
        id: slide
        x: menu.open && !menu.stepsAside ? 0 : -(panel.width + menu.marginX)
        width: panel.width
        height: parent.height
        Behavior on x { NumberAnimation { duration: Theme.overlayMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap } }

        GlassShadow {
            objectName: "guideShadow"
            anchors.fill: panel
            u: menu.u
            radius: Theme.radiusL * menu.u
            kind: "panel"
        }
        Rectangle {
            id: panel
            objectName: "guidePanel"
            readonly property real pad: Theme.spaceL * menu.u
            x: menu.marginX
            y: menu.marginY
            width: 760 * menu.u
            // Inside the safe area, above the hint bar.
            height: menu.height - 2 * menu.marginY - menu.bottomReserve
            radius: Theme.radiusL * menu.u
            color: Theme.glassOpaque

            GlassLayers {
                objectName: "guideLayers"
                anchors.fill: parent
                u: menu.u
                radius: parent.radius
                grain: false            // opaque until B-003: nothing is blurred behind it
            }

            // The Hub's controls: the focus is on the bar or in the region.
            FocusScope {
                id: frame
                objectName: "systemActions"
                anchors { fill: parent; margins: panel.pad }

                Item { id: keeper }

                TabBar {
                    id: bar
                    objectName: "hubTabBar"
                    anchors.horizontalCenter: parent.horizontalCenter
                    maximumWidth: parent.width
                    u: menu.u
                    onPanel: true
                    keys: tabs.keys
                    labels: tabs.labels
                    icons: tabs.icons
                    badgeKeys: tabs.badgeKeys
                    badgeLabels: tabs.badgeLabels
                    canAccept: menu.tab?.hasRows ?? false
                    onCurrentIndexChanged: {
                        if (currentIndex === tabs.currentIndex)
                            return
                        menu.barChosen = true
                        tabs.step(currentIndex - tabs.currentIndex)
                    }
                    onActivated: menu.enterRows()
                    onDownRequested: {
                        if (!canAccept)
                            return
                        Sfx.navigate()
                        menu.enterRows()
                    }
                    onStepRequested: direction => menu.step(direction)
                    onBackRequested: menu.closeRequested()
                }

                // At a large UI size the region would be too low for a row and its fades: the name goes into it, as its first
                // line, and scrolls away.
                HubTabName {
                    id: tabName
                    objectName: "hubPanelTitle"
                    readonly property real below: y + height + Theme.spaceS * menu.u
                    readonly property bool fits: frame.height - below >= 320 * menu.u // token-ok: the Hub, 04 §5.11
                    y: bar.height + Theme.spaceM * menu.u
                    width: parent.width
                    u: menu.u
                    text: tabs.nameOf(tabs.current)
                    visible: fits
                    opacity: menu.swap
                }

                Loader {
                    id: region
                    objectName: "hubRegion"
                    focus: true
                    y: tabName.fits ? tabName.below : tabName.y
                    width: parent.width
                    height: parent.height - y
                    sourceComponent: appsTab
                    opacity: menu.swap
                    transform: Translate {
                        x: (1 - menu.swap) * Theme.pageSlide * menu.u * tabs.direction * (region.LayoutMirroring.enabled ? -1 : 1)
                    }
                }
            }
        }
    }
    readonly property string regionHeading: tabName.fits ? "" : tabName.text
    readonly property real regionOverhang: tabName.fits ? 0 : panel.pad - Theme.spaceXxs * u

    // The Audio tab's list of outputs, over the whole Hub; built when it first opens.
    Loader {
        id: outputSlot
        anchors.fill: parent
        active: false
        sourceComponent: Component {
            OutputPicker {
                objectName: "hubOutputPicker"
                u: menu.u
            }
        }
    }
}
