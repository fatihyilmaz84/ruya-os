pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The quick menu, the Quick Hub (04 §5, 02-shell §1.4/§1.5/§1.6, T-147, T-448, T-471): what Guide opens. A
// 640 px panel on the left over a scrim, over the live app, the open page or Home. One screen, no scroll,
// at most four focus stops (layout A, owner 2026-11-12; no Volume row since RUY-2032):
//   a status row first (clock, network, the muted microphone, device batteries; not focusable), then
//   over an app: the game card (the app's art, title and "Paused · 12 min": the Resume control, focus first),
//   Home | Close game (one row, Left/Right between them), the running strip (one art tile per other running
//   app, Left/Right along it, Accept switches to it; absent when nothing else runs) and the panel icons
//   (Audio, Controllers, Performance, Notifications, Power: Left/Right between them, Accept opens the panel).
//   Without an app: the strip and the icons; focus on the first that exists. The Hub sets no volume (owner,
//   2026-12-21): the volume keys do, with the volume OSD over it, and Settings > Audio.
// Power (its icon) swaps the list for the power choices (Sleep, Restart, Turn off
// as logind allows, then Switch profile and Back); a power choice asks the shell to do it
// (`powerRequested`). Modal: every key is taken here. The rows are tables, one file each (HubAppsTab, HubAudioTab, ...:
// HubTab); HubRowList shows them, has the focus and acts on the keys of a row. Here: the frame, which table shows, and Back
// or Guide, which close (Back leaves a panel or the power choices first). The fill is `glassOpaque` on every tier until the
// blurred glass of the quick menu is built (B-003, 04 §3.6).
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
    // The power choices instead of the actions.
    property bool powerMode: false
    // The Hold ring stands where the panel is (02 §1.4b): the panel slides out, the scrim stays.
    property bool stepsAside: false
    // The panel shown in place of the Quick Hub's content ("" = the Quick Hub itself; T-450, 02 §1.6).
    // To add a panel: give it a HubTab, and list it in `panelIds`, `panelTabs` and `iconOf` (below).
    property string panelId: ""
    // Where every open starts, nowhere deeper: the player has not gone on in it (the lost pad's Hub may close by itself).
    readonly property bool onFirstTab: panelId === "" && !powerMode
    // 0 -> 1 while the rows change between the Hub and a panel (the cross-fade; a cut under reduced motion).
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

    // The app in front, or null: { appId, title, picture, started, frozen } (started: unix seconds;
    // frozen: Session1 froze it, T-457, so the game card says "Paused").
    property var app: null
    // The other running apps (T-467): [{ appId, title, picture, hasWindow }], the running strip's tiles.
    // One with no window yet (hasWindow false) says so in its name.
    property var others: []

    readonly property bool hasApp: app !== null
    // The app in front is a game (the shell's `frontIsGame`, RUY-1856); read only while `hasApp`.
    property bool appIsGame: true
    readonly property alias panel: panel

    signal closeRequested()           // Back or the game card (Resume)
    signal homeRequested()
    signal closeGameRequested()
    signal switchToRequested(string appId)
    signal powerRequested(string action)    // suspend | restart | poweroff | switch (PowerChoices)
    signal settingsRequested(string category) // a panel's link to Settings: the shell leaves the Hub and opens it
    // The Notifications panel (RUY-414): "See all" opens the centre sheet above the Hub; A on an item runs its
    // first action (Shell.runNotificationAction) or opens its source (Shell.openNotificationSource).
    signal notificationsRequested()
    signal notificationActionRequested(var item, string action)
    signal notificationOpenRequested(var item)

    // The status row's content: at most two battery chips (lowest first, as the service sorts them)
    // and a "+N" for the rest.
    readonly property var chipIds: Batteries.chips.slice(0, 2).map(d => d.id)
    readonly property int chipOverflow: Batteries.chips.length + Batteries.more.length - chipIds.length

    // ---- the rows (T-471) ----------------------------------------------------------------------------------
    // The tables. The Quick Hub is the Apps tab's rows and the panel icons under them.
    HubAppsTab {
        id: appsTab
        u: menu.u
        active: menu.open && menu.onFirstTab
        app: menu.app
        others: menu.others
        appIsGame: menu.appIsGame
        artFit: menu.artFit
        onResumeRequested: menu.closeRequested()
        onHomeRequested: menu.homeRequested()
        onCloseGameRequested: menu.closeGameRequested()
        onSwitchToRequested: appId => menu.switchToRequested(appId)
    }
    HubAudioTab {
        id: audioTab
        active: menu.open && menu.panelId === "audio"
        onChoiceAnswered: (key, id, status) => list.answerChoice(key, id, status)
        onChoicesRefreshed: list.settleChoices()
    }
    HubControllersTab {
        id: controllersTab
        active: menu.open && menu.panelId === "controllers"
        onSettingsRequested: category => menu.settingsRequested(category)
    }
    HubPerformanceTab {
        id: performanceTab
        active: menu.open && menu.panelId === "performance"
    }
    HubNotificationsTab {
        id: notificationsTab
        active: menu.open && menu.panelId === "notifications"
        onNotificationsRequested: menu.notificationsRequested()
        onNotificationActionRequested: (item, action) => menu.notificationActionRequested(item, action)
        onNotificationOpenRequested: item => menu.notificationOpenRequested(item)
    }
    HubPowerTab {
        id: powerTab
        objectName: "hubPowerTab"
        active: menu.open && menu.powerMode
        onPowerRequested: action => menu.powerRequested(action)
    }
    readonly property var panelTabs: ({ audio: audioTab, controllers: controllersTab, performance: performanceTab,
                                        notifications: notificationsTab, power: powerTab })
    // The panel or the power choices that show now, or null on the Quick Hub.
    readonly property HubTab openTab: powerMode ? powerTab : panelId !== "" ? (panelTabs[panelId] ?? null) : null

    // The panel icons, in order (02 §1.6): the panels that exist, then Power (the power choices).
    // The Performance icon is there while the numbers can be shown: over Home or over a game, not over an app
    // (`appIsGame`, RUY-1856: the overlay is drawn only over games, so its switch is offered where it counts).
    readonly property var panelIds: ["audio", "controllers"].concat(hasApp && !appIsGame ? [] : ["performance"], ["notifications"])
    readonly property var iconIds: [...panelIds, "power"]
    property int iconCol: 0
    readonly property var iconsRow: ({
        key: "panels", kind: "custom", component: iconsComponent,
        controls: () => iconIds.map(id => ({ key: "panel:" + id, label: panelTabs[id].title, verb: qsTr("Open"), activate: () => menu.openPanel(id) })),
        column: () => menu.iconCol, setColumn: at => { menu.iconCol = at } })
    readonly property var rows: powerMode ? [...powerTab.rows, { key: "back", label: qsTr("Back"), kind: "action", verb: qsTr("Select"),
                                                                 activate: () => menu.closePanel() }]
                                : openTab ? openTab.rows : [...appsTab.rows, iconsRow]
    Component {
        id: iconsComponent
        HubIconRow {
            objectName: "hubIconRow"
            width: parent?.width ?? 0
            u: menu.u
            items: menu.iconIds.map(id => ({ key: "panel:" + id, icon: menu.iconOf(id), label: menu.panelTabs[id].title,
                                             badge: id === "notifications" && NotificationCentre.unreadCount > 0 }))
            currentIndex: menu.iconCol
            focused: (parent as HubRowContent)?.focused ?? false
        }
    }
    // A panel icon's glyph.
    function iconOf(id) {
        switch (id) {
        case "audio": return "volume_up"
        case "controllers": return "sports_esports"
        case "performance": return "monitoring"
        case "notifications": return "notifications"
        case "power": return "power_settings_new"
        }
        return ""
    }

    // Where the focus is: the list's (HubRowList).
    readonly property alias itemKeys: list.itemKeys
    readonly property alias currentRow: list.currentRow
    // The control that has the focus ("" while the list is empty).
    readonly property alias currentKey: list.currentKey
    // The column of the focused row (0 in a row of one control).
    readonly property int currentColumn: list.columnIn(currentRow)
    function controlsOf(row) { return list.controlsOf(row) }
    function rowKeyOf(key) { return list.rowKeyOf(key) }
    function columnOf(key) { return Math.max(0, list.controlsOf(list.rowKeyOf(key)).indexOf(key)) }
    function activate(key) { list.activate(key) }

    function openPanel(id) {
        if (id === "power")
            powerMode = true
        else
            panelId = id
        list.toFirst()
        if (id === "power")
            Sfx.navigate()
        else
            swapAnimation.restart()
    }
    // Back in a panel or the power choices: the Quick Hub again, with the focus on the icon that was opened.
    function closePanel() {
        const id = powerMode ? "power" : panelId
        powerMode = false
        panelId = ""
        iconCol = Math.max(0, iconIds.indexOf(id))
        list.toRow("panels")
        if (id !== "power")
            swapAnimation.restart()
    }
    // The focus on the row with this key of the open panel (the sheet over the Hub closed; a row that has gone leaves it where
    // it is).
    function focusRowKey(key) {
        list.toRow(key)
        list.takeFocus()
    }
    // The focus on the row the Hub stands on.
    function takeFocus() { list.takeFocus() }

    // What the buttons do on the focused control: the hint bar's list (02 §1.6). B resumes on the game card too, but the verb is
    // shown once (RUY-401).
    readonly property var hints: currentKey === "resume" ? list.hints
        : [...list.hints, { action: "back", text: !onFirstTab ? qsTr("Back") : (hasApp ? qsTr("Resume") : qsTr("Close")) }]

    // ---- the Hub at large UI sizes (RUY-401) ----------------------------------------------------------------
    // The Hub never scrolls. Above 100 % UI size the game card's art and the running strip's tiles shrink to
    // `artFit` (1 = full size) until the rows fit the room; the text and the focus ring keep the UI size.
    // The line under the strip and under the icon row for the focused item's name opens with the focus, so the
    // fit counts it as open (`nameFull`): the art does not change when the focus moves.
    property real artFit: 1
    readonly property real artFitMin: 0.35
    readonly property real nameFull: Theme.spaceXs * u + nameProbe.implicitHeight
    // The text of the game card is as tall as it is (a two-line title and the state), whatever the art does.
    readonly property real cardInfoHeight: appsTab.cardInfoHeight
    // The art's heights at full size: the card's, and a tile's.
    readonly property real cardArtNominal: Theme.cardArtHeight(256 * u) // token-ok: the Hub, 04 §5.6
    readonly property real tileNominal: Theme.cardArtHeight((list.width - 2 * Theme.spaceM * u - 2 * Theme.spaceS * u) / 3) // token-ok: the Hub, 04 §5.6
    // What does not scale (the card's padding, the pills, the strip's margins, the name line, the gaps).
    readonly property real fixedHeight: {
        const pill = Theme.buttonHeight * u
        return (hasApp ? 2 * Theme.spaceS * u + pill : 0) + (others.length > 0 ? 2 * Theme.spaceS * u : 0) + pill
               + nameFull + Math.max(0, itemKeys.length - 1) * Theme.spaceS * u
    }
    // What changes the room or the rows: the fit is worked out again (a function of these alone, no loop).
    readonly property string fitKey: [list.room, list.width, u, hasApp, others.length, powerMode, panelId, itemKeys.length,
                                      Math.round(cardInfoHeight), Math.round(nameFull)].join("|")
    onFitKeyChanged: refit()
    function refit() {
        if (powerMode || panelId !== "" || list.width <= 0)
            return
        const room = list.room - fixedHeight
        const card = hasApp ? cardArtNominal : 0
        const tiles = others.length > 0 ? tileNominal : 0
        let fit = 1
        if (card + tiles > room) {
            fit = room / (card + tiles)
            // The card is never shorter than its text: past that, the tiles take all that is left.
            if (hasApp && fit * card < cardInfoHeight && tiles > 0)
                fit = (room - cardInfoHeight) / tiles
        }
        fit = Math.max(artFitMin, Math.min(1, fit))
        if (Math.abs(fit - artFit) > 0.001)
            artFit = fit
    }
    Text {
        id: nameProbe
        visible: false
        text: "Ag"
        font.pixelSize: Theme.typeCaption * menu.u
        font.weight: Theme.weightDemiBold
    }

    // Opens the menu on its first row: the game card over an app, else the running strip, else the icons.
    // Nothing of an earlier visit is remembered (every row starts on its first control). Called by the shell after it
    // has noted where the focus was.
    function present() {
        powerMode = false
        panelId = ""
        iconCol = 0
        appsTab.reset()
        list.restart()
        list.takeFocus()
    }

    anchors.fill: parent
    opacity: open ? 1 : 0
    visible: open || opacity > 0       // from the open itself: the catcher takes input before the fade's first frame
    Behavior on opacity { NumberAnimation { duration: Theme.overlayMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap } }
    onPanelIdChanged: list.forgetChoices()
    // Modal: nothing leaks to what lies underneath. The rows' own keys are the list's; holding Back is not a second press.
    Keys.onPressed: event => {
        event.accepted = true
        if (event.isAutoRepeat || !BackKey.isBackOrBackspace(event.key))
            return
        if (onFirstTab) {
            menu.closeRequested()
        } else {
            Sfx.back()
            menu.closePanel()
        }
    }
    onOpenChanged: {
        powerMode = false
        panelId = ""
        if (open)
            Sfx.open()
        else
            Sfx.close()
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
            // The room the panel may take: inside the safe area, above the hint bar.
            readonly property real room: menu.height - 2 * menu.marginY - menu.bottomReserve
            x: menu.marginX
            y: menu.marginY + (room - height) / 2
            width: 640 * menu.u
            height: content.height + 2 * pad
            radius: Theme.radiusL * menu.u
            color: Theme.glassOpaque

            GlassLayers {
                objectName: "guideLayers"
                anchors.fill: parent
                u: menu.u
                radius: parent.radius
                grain: false            // opaque until B-003: nothing is blurred behind it
            }

            Column {
                id: content
                x: panel.pad
                y: panel.pad
                width: panel.width - 2 * panel.pad
                spacing: Theme.spaceM * menu.u

                // The status row (T-448): the clock, the network, the muted microphone (T-471) and the device
                // batteries. Never focusable.
                Item {
                    id: status
                    objectName: "hubStatus"
                    width: parent.width
                    height: Math.max(clock.implicitHeight, Theme.iconM * menu.u)
                    Accessible.role: Accessible.StaticText
                    Accessible.name: micMuted.visible ? qsTr("%1, %2, microphone muted").arg(clock.text).arg(networkText.text)
                                                      : qsTr("%1, %2").arg(clock.text).arg(networkText.text)

                    Text {
                        id: clock
                        objectName: "hubClock"
                        anchors { left: parent.left; verticalCenter: parent.verticalCenter }
                        text: TimeZone.clockText
                        color: Theme.text
                        font.pixelSize: Theme.typeHeadline * menu.u
                        font.weight: Theme.weightDemiBold
                    }
                    Row {
                        id: batteries
                        objectName: "hubBatteries"
                        visible: menu.chipIds.length > 0
                        anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                        spacing: Theme.spaceM * menu.u
                        Repeater {
                            model: menu.chipIds
                            BatteryChip {
                                required property string modelData
                                objectName: "hubBattery_" + modelData
                                deviceId: modelData
                                u: menu.u
                            }
                        }
                        Text {
                            objectName: "hubBatteryMore"
                            visible: menu.chipOverflow > 0
                            anchors.verticalCenter: parent.verticalCenter
                            text: "+" + menu.chipOverflow
                            color: Theme.textDim
                            font.pixelSize: Theme.typeBody * menu.u
                        }
                    }
                    Row {
                        id: network
                        objectName: "hubNetwork"
                        anchors { right: batteries.visible ? batteries.left : parent.right
                                  rightMargin: batteries.visible ? Theme.spaceM * menu.u : 0
                                  verticalCenter: parent.verticalCenter }
                        spacing: Theme.spaceXs * menu.u
                        // The microphone is muted (the Audio panel's Mute microphone): the glyph says so mid-game.
                        Icon {
                            id: micMuted
                            objectName: "hubMicMuted"
                            visible: Audio.inputMuted && Audio.inputs.length > 0
                            anchors.verticalCenter: parent.verticalCenter
                            u: menu.u
                            name: "mic_off"
                        }
                        Item {
                            visible: micMuted.visible
                            width: Theme.spaceXs * menu.u
                            height: 1
                        }
                        Icon {
                            anchors.verticalCenter: parent.verticalCenter
                            u: menu.u
                            name: Network.state === "disconnected" ? "wifi_off"
                                  : (Network.primary.kind === "ethernet" ? "lan" : "wifi")
                        }
                        Text {
                            id: networkText
                            objectName: "hubNetworkName"
                            anchors.verticalCenter: parent.verticalCenter
                            textFormat: Text.PlainText      // a network's name comes from outside
                            text: Network.state === "disconnected" ? qsTr("Not connected") : (Network.primary.name ?? "")
                            width: Math.min(implicitWidth, Math.max(0, status.width - clock.implicitWidth
                                            - (batteries.visible ? batteries.width + Theme.spaceM * menu.u : 0)
                                            - (micMuted.visible ? micMuted.width + 2 * Theme.spaceXs * menu.u : 0)
                                            - Theme.iconM * menu.u - 2 * Theme.spaceM * menu.u))
                            elide: Text.ElideRight
                            color: Theme.text
                            font.pixelSize: Theme.typeBody * menu.u
                        }
                    }
                }

                // The players row (RUY-629, 04 §5 "Quick menu"): while two or more play, each a chip with its
                // number and the name beside it; wraps to a second line `spaceS` below when they do not fit.
                // Never focusable, no focus stop.
                Item {
                    id: playersRow
                    objectName: "hubPlayers"
                    readonly property var seated: Input.players.slice().sort((a, b) => a.slot - b.slot)
                    visible: seated.length >= 2
                    width: parent.width
                    // The Flow's gap is `spaceM` both ways: its items are `spaceM - spaceS` short, so the lines are
                    // `spaceS` apart, and the row gives that back below.
                    readonly property real lineTrim: (Theme.spaceM - Theme.spaceS) * menu.u
                    height: visible ? flow.implicitHeight + lineTrim : 0
                    Flow {
                        id: flow
                        width: parent.width
                        spacing: Theme.spaceM * menu.u
                        Repeater {
                            model: playersRow.seated
                            Item {
                                id: entry
                                required property var modelData
                                objectName: "hubPlayer_" + modelData.slot
                                width: entryChip.width + Theme.spaceS * menu.u + entryName.width
                                height: entryChip.height - playersRow.lineTrim
                                // The chip inside carries the name; this wrapper is not read a second time.
                                Accessible.ignored: true
                                PlayerChip {
                                    id: entryChip
                                    anchors.verticalCenter: parent.verticalCenter
                                    u: menu.u
                                    profileId: entry.modelData.profile
                                    slot: entry.modelData.slot
                                    held: entry.modelData.held === true
                                    showNumber: true
                                }
                                Text {
                                    id: entryName
                                    objectName: "hubPlayerName"
                                    x: entryChip.width + Theme.spaceS * menu.u
                                    anchors.verticalCenter: parent.verticalCenter
                                    textFormat: Text.PlainText
                                    text: entryChip.displayName
                                    width: Math.min(implicitWidth, 110 * menu.u) // token-ok: component-local, 04 §5
                                    elide: Text.ElideRight
                                    color: Theme.text
                                    font.pixelSize: Theme.typeCaption * menu.u
                                }
                            }
                        }
                    }
                }

                // A panel's title row (T-450; the power choices' too): not focusable, under the status row.
                Item {
                    id: panelTitleText
                    visible: menu.openTab !== null
                    width: parent.width
                    height: visible ? panelTitle.implicitHeight : 0
                    opacity: menu.swap
                    Text {
                        id: panelTitle
                        objectName: "hubPanelTitle"
                        width: parent.width
                        textFormat: Text.PlainText
                        text: menu.openTab?.title ?? ""
                        color: Theme.text
                        font.pixelSize: Theme.typeTitle * menu.u
                        font.weight: Theme.weightDemiBold
                    }
                }

                // The Quick Hub fits without scrolling at the default UI size (T-471); a panel with many rows (pads) may not.
                HubRowList {
                    id: list
                    width: parent.width
                    u: menu.u
                    live: menu.open
                    rows: menu.rows
                    // The room under the status row and the title (gaps of the column).
                    room: panel.room - 2 * panel.pad - status.height
                          - (playersRow.visible ? playersRow.height + Theme.spaceM * menu.u : 0)
                          - (panelTitleText.visible ? panelTitleText.height + Theme.spaceM * menu.u : 0) - Theme.spaceM * menu.u
                    // Changing from the Hub to a panel and back: the rows fade in and slide by `pageSlide`
                    // (both are 0 under reduced motion, so it is a cut).
                    opacity: menu.swap
                    transform: Translate { x: (1 - menu.swap) * Theme.pageSlide * menu.u }
                }
            }
        }
    }
}
