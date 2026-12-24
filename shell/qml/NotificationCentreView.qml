pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The notification centre's content (RUY-2138, 02 §1.6 "Notifications: one list", 04 §5.5 "Notifications page"): one copy, shown
// as the bell's section page (NotificationsPage) and in the sheet the Hub's Notifications panel opens (NotificationSheet).
//
// One list: the Quiet mode row, which scrolls away with it, then every item, pinned ones first, then newest first, with no
// captions (NotificationRow). `begin()` (the host's opening) marks everything read (the badge empties) and puts the focus on
// the first item, else on Quiet mode; the items that were unread then, and those that arrive while it is `active`, keep their
// dot until the next opening. Up from Quiet mode is not taken (a page hands it to the nav).
//
// On an item A does its first action (`actionsOf`), named in the hint bar; one without an action has no A. The options button,
// or holding A, asks the host for its Options menu (`optionsRequested`, whose rows are `surfaceOptions`): the actions, then
// Clear and Clear all. A pinned item has only its actions, and no menu when that is one or none. When the focused item goes, the focus
// goes to the one now at its place, else the one before, else Quiet mode. Back is the host's.
//
// On an opaque panel (`opaque`, the sheet) the list has fades at an edge that hides rows. On a page it scrolls by whole rows:
// one that does not fit is not drawn, and while more lies beyond the first or last row in view, that row (never the focused
// one) is drawn at `peekOpacity`. The focused row is always drawn; one taller than the list is read with Down and Up, which
// scroll through it before they leave it. The focus moves inside with `focus = true` only, so a covered page never pulls it
// (PATTERNS.md, T-356).
FocusScope {
    id: view

    property real u: 1
    // The host is showing it (the sheet is open, the page is on top): items that arrive now are new and seen.
    property bool active: false
    // The title line (the sheet's); a page shows its own title instead.
    property bool showTitle: true
    // On an opaque panel (the sheet) and not on a page (the blurred backdrop).
    property bool opaque: true
    // The width the empty state is centred in: a page's whole place, wider than the list.
    property real placeWidth: width
    // The Back hint's verb ("Close" in the sheet, "Back" on a page).
    property string backText: ""
    // The id of the item whose Options menu is open, set by the host; "" for none.
    property string optionsOpenFor: ""

    // The ids that were unread when the centre opened, and those that arrived while it was active.
    property var freshIds: []
    // The clock the times are read against: set at the opening and each minute while active.
    property double nowMs: 0
    // The ids of the items as the list shows them.
    property var ids: []
    // The focused item's id; "" while the focus is on Quiet mode.
    property string focusId: ""

    // An action of an item (Shell.runNotificationAction decides what it does: an app's action goes back to the app; the
    // console's own run in the shell, a restart after a confirmation).
    signal actionRequested(var item, string action)
    // Open, the action of an item that has none of its own but an app: its app opens.
    signal openRequested(var item)
    // The Options menu of an item: the host opens it beside `anchor` with the rows of `surfaceOptions`.
    signal optionsRequested(string id, Item anchor)
    // The signed-in profile changed under it (a lock, a switch): another profile's list is never shown.
    signal profileLeft()

    readonly property var items: NotificationCentre.items
    readonly property var byId: {
        const m = {}
        for (let i = 0; i < items.length; ++i)
            m[String(items[i].id)] = items[i]
        return m
    }
    readonly property var currentItem: focusId !== "" ? (byId[focusId] ?? null) : null
    readonly property NotificationRow currentRow: focusId !== "" ? (list.currentItem as NotificationRow) : null

    // ---- what can be done to an item ----

    // Its actions as { id, label, icon }, the first is A's: its own (at most two), else Open when it has an app.
    function actionsOf(item) {
        const own = item?.actions ?? []
        if (own.length === 0)
            return (item?.appId ?? "") === "" ? [] : [{ id: "", label: qsTr("Open"), icon: "play_arrow" }]
        // An app's action has no glyph: only its words say what it does.
        const glyph = id => item.source === "app" ? "" : id === "restart" ? "restart_alt" : id.startsWith("settings:") ? "settings" : ""
        return own.map(a => ({ id: a.id, label: a.label, icon: glyph(a.id) }))
    }
    function runAction(item, index) {
        const action = actionsOf(item)[index]
        if (!action)
            return
        if ((item.actions ?? []).length === 0)
            openRequested(item)
        else
            actionRequested(item, action.id)
    }
    // The rows of its Options menu; [] when it has none.
    function menuRows(item) {
        if (!item)
            return []
        const rows = actionsOf(item).map((a, i) => ({ id: "action:" + i, label: a.label, icon: a.icon }))
        if (item.pinned)
            return rows.length > 1 ? rows : []
        rows.push({ id: "clear", label: qsTr("Clear"), icon: "close", divider: rows.length > 0 },
                  { id: "clearAll", label: qsTr("Clear all"), icon: "clear_all" })
        return rows
    }
    // The contract of `Page.surfaceOptions`; the id is the item's, as a string.
    readonly property var surfaceOptions: ({
        rows: id => view.menuRows(view.byId[id]),
        title: id => view.byId[id]?.title ?? "",
        note: id => "",
        exists: id => view.byId[id] !== undefined,
        run: (id, action) => {
            const item = view.byId[id]
            if (!item)
                return
            if (action === "clear")
                NotificationCentre.dismiss(item.id)
            else if (action === "clearAll")
                view.clearAll()
            else
                view.runAction(item, Number(action.slice(7)))       // "action:<index>"
        }
    })
    // Every item but the pinned ones. The focus goes first: to the first pinned item, else to Quiet mode.
    function clearAll() {
        if (items.length > 0 && items[0].pinned)
            focusItem(ids.indexOf(String(items[0].id)))
        else
            focusQuiet()
        NotificationCentre.dismissAll()
    }

    // What the hint bar says for the focused row (the sheet's `modalHints`, the page's `hints`).
    readonly property var hints: {
        const back = { action: "back", text: backText }
        if (!currentItem)
            return focusId === "" ? [{ action: "accept", text: qsTr("Toggle") }, back] : [back]
        const out = []
        const actions = actionsOf(currentItem)
        if (actions.length > 0)
            out.push({ action: "accept", text: Notifications.named(actions[0].label) })      // may be an app's own words
        if (menuRows(currentItem).length > 0)
            out.push({ action: "options", text: qsTr("Options") })
        out.push(back)
        return out
    }

    // ---- the list and the focus ----

    // The host opens the centre: the list as it is now, everything read, the focus on the first item.
    function begin() {
        nowMs = NotificationCentre.nowMs()
        freshIds = items.filter(i => i.unread).map(i => i.id)
        NotificationCentre.markRead()
        syncIds()
        if (ids.length > 0)
            focusItem(0)
        else
            focusQuiet()
    }

    function syncIds() {
        const pinned = items.filter(i => i.pinned)      // each part is newest first already (Notifications1)
        ids = pinned.concat(items.filter(i => !i.pinned)).map(i => String(i.id))
        idModel.sync(ids)
    }

    function focusItem(at) {
        focusId = ids[at]
        list.currentIndex = at
        if (list.headerItem)
            list.headerItem.focus = false
        list.focus = true
        list.reveal()
    }

    function focusQuiet() {
        focusId = ""
        list.currentIndex = -1          // else the view gives its current row the focus back when the rows change
        list.focus = true
        if (list.headerItem)
            list.headerItem.focus = true
        list.reveal()
    }

    // The items changed: the rows follow, and the focus stays on its item, or moves on from one that went.
    function rebuild() {
        if (!active)
            return
        // An item that arrives while the centre is shown is new, and seen.
        const arrived = items.filter(i => i.unread && freshIds.indexOf(i.id) < 0).map(i => i.id)
        if (arrived.length > 0) {
            freshIds = freshIds.concat(arrived)
            NotificationCentre.markRead()
        }
        const old = ids
        syncIds()
        if (focusId === "" || old.join() === ids.join())
            return
        const was = old.indexOf(focusId)
        const stays = id => ids.indexOf(id) >= 0
        const next = old.slice(was).find(stays) ?? old.slice(0, was).reverse().find(stays)
        if (next === undefined)
            focusQuiet()
        else
            focusItem(ids.indexOf(next))
    }
    onActiveChanged: rebuild()

    // One row up or down, Quiet mode above the first item; through a row taller than the list first. False when there is none.
    function move(step) {
        if (list.readOn(step)) {
            Sfx.navigate()
            return true
        }
        const at = (focusId === "" ? -1 : list.currentIndex) + step
        if (at < -1 || at >= ids.length)
            return false
        Sfx.navigate()
        if (at < 0)
            focusQuiet()
        else
            focusItem(at)
        return true
    }

    function activate() {
        if (actionsOf(currentItem).length === 0)
            return
        Sfx.select()
        runAction(currentItem, 0)
    }

    function askOptions() {
        if (currentRow && currentRow.hasOptions)
            optionsRequested(focusId, currentRow)
    }

    // A acts on release, so that holding it can open the menu; on a row without one it acts at once. A hold belongs to one item.
    AcceptHold {
        id: hold
        objectName: "centreHold"
        active: view.currentRow !== null && view.currentRow.hasOptions
        onTapped: view.activate()
        onLongPressed: view.askOptions()
    }
    onFocusIdChanged: hold.cancel()
    onActiveFocusChanged: if (!activeFocus) hold.cancel()

    Connections {
        target: NotificationCentre
        function onItemsChanged() { view.rebuild() }
        function onProfileChanged() { view.profileLeft() }
    }
    // The times move on while the centre is shown (not a decoration: the words change).
    Timer {
        interval: 60000
        repeat: true
        running: view.active
        onTriggered: view.nowMs = NotificationCentre.nowMs()
    }

    Text {
        id: titleText
        objectName: "centreTitle"
        visible: view.showTitle
        width: parent.width
        text: qsTr("Notifications")
        color: Theme.text
        font.pixelSize: Theme.typeTitle * view.u
        font.weight: Theme.weightDemiBold
        elide: Text.ElideRight
    }

    Item {
        id: listBox
        objectName: "centreListBox"
        anchors { left: parent.left; right: parent.right; bottom: parent.bottom
                  top: view.showTitle ? titleText.bottom : parent.top; topMargin: view.showTitle ? Theme.spaceM * view.u : 0 }

        ListView {
            id: list
            objectName: "centreList"
            Accessible.role: Accessible.List
            Accessible.name: qsTr("Notifications")
            anchors.fill: parent
            spacing: Theme.spaceS * view.u
            interactive: false
            keyNavigationEnabled: false     // the view moves the focus, Quiet mode included
            activeFocusOnTab: false
            clip: true
            highlightFollowsCurrentItem: false      // reveal() is the only one that scrolls
            currentIndex: -1
            model: IdModel { id: idModel }

            // Room to have a row's top at the list's top at the end too: without it the view goes back to its foot.
            bottomMargin: view.opaque ? 0 : height
            readonly property real foot: originY + contentHeight       // the end of the last row

            header: FocusScope {
                objectName: "centreQuietRow"
                width: ListView.view.width
                height: quietRow.height + Theme.spaceS * view.u
                visible: list.opaqueOrWhole(y, quietRow.height)
                ToggleRow {
                    id: quietRow
                    objectName: "centreQuiet"
                    focus: true
                    height: Theme.buttonHeight * view.u
                    u: view.u
                    label: qsTr("Quiet mode")
                    iconName: "notifications_paused"
                    onToggled: on => NotificationCentre.setQuiet(on)
                }
                Binding { target: quietRow; property: "checked"; value: NotificationCentre.quiet }
            }

            // On a page only whole rows are drawn.
            function opaqueOrWhole(top, height) {
                return view.opaque || (top >= contentY - 0.5 && top + height <= contentY + list.height + 0.5)
            }

            // A row taller than the list (a pinned item is never cut, 04 §5.5) starts at the list's top and is read by
            // `readOn`: `lead` and `tail` keep its two ends clear of the sheet's fades and of the page's shade over the hint bar.
            readonly property real lead: view.opaque ? Theme.spaceL * view.u : 0
            readonly property real tail: (view.opaque ? Theme.spaceL : Theme.spaceXxl) * view.u
            readonly property real readRoom: height - lead - tail
            // Where such a row is read from and to, as `contentY`; null for a row that fits.
            function readSpan(row) {
                if (!row || row.height <= readRoom)
                    return null
                const end = row.y + row.height + tail
                return { from: row.y - lead, to: (view.opaque ? Math.min(end, foot) : end) - height }   // no fade at the foot
            }
            // One step through it, a line less than the room so that none is cut at both stops. False at its end.
            function readOn(step) {
                const row = itemAtIndex(currentIndex) as NotificationRow
                const span = readSpan(row)
                if (!span)
                    return false
                const next = Math.max(span.from, Math.min(span.to, contentY + step * (readRoom - row.lineStep)))
                if (Math.abs(next - contentY) < 1)
                    return false
                contentY = next
                return true
            }

            // Brings the focused row into view: on the sheet clear of the fade at the edge that hides rows (`spaceL` high,
            // the Hub's reveal, T-450); on a page with a row's top at the list's top. The first item brings Quiet mode along.
            function reveal() {
                if (height <= 0)
                    return              // not laid out yet (the page opening): onHeightChanged reveals again
                if (currentIndex < 0) {
                    contentY = originY
                    return
                }
                const span = readSpan(itemAtIndex(currentIndex))
                if (span && contentY >= span.from - 0.5 && contentY <= span.to + 0.5)
                    return              // it is being read
                positionViewAtIndex(currentIndex, ListView.Contain)
                forceLayout()           // the rows that came into view with it
                const row = itemAtIndex(currentIndex)
                if (!row)
                    return
                const end = row.y + row.height
                if (currentIndex === 0 && end - originY <= height + 0.5) {
                    contentY = originY
                } else if (readSpan(row)) {
                    contentY = readSpan(row).from
                } else if (view.opaque) {
                    const fade = Theme.spaceL * view.u
                    if (row.y - contentY < fade)
                        contentY = Math.max(originY, row.y - fade)
                    else if (end - contentY > height - fade)
                        contentY = Math.max(originY, Math.min(foot - height, end + fade - height))
                } else {
                    if (foot - contentY < height)       // rows went: no empty place under the last one while more lie above
                        contentY = Math.max(originY, foot - height)
                    if (contentY <= originY + 0.5)
                        return
                    forceLayout()
                    // The first row that is whole; the focused one itself when it alone fills the list.
                    let top = row.y
                    for (let i = currentIndex - 1; i >= 0; --i) {
                        const above = itemAtIndex(i)
                        if (!above || above.y < contentY - 0.5)
                            break
                        top = above.y
                    }
                    contentY = top
                }
            }
            onHeightChanged: reveal()
            onContentHeightChanged: reveal()        // the focused row grows with its text, and its row above shrinks

            readonly property bool moreAbove: contentY > originY + 1
            readonly property bool moreBelow: contentY + height < foot - 1

            delegate: NotificationRow {
                id: entry
                required property string itemId
                required property int index
                objectName: "centreRow_" + itemId
                width: ListView.view.width
                height: implicitHeight
                visible: itemId === view.focusId || list.opaqueOrWhole(y, height)
                u: view.u
                item: view.byId[itemId] ?? ({})
                anchored: view.optionsOpenFor === itemId
                focused: (list.activeFocus || anchored) && itemId === view.focusId
                fresh: view.freshIds.indexOf(item.id) >= 0
                onPanel: view.opaque
                hasOptions: view.menuRows(item).length > 0
                holdShown: focused && hold.ringShown
                holdProgress: hold.ringProgress
                timeText: Notifications.ageText(item.time ?? 0, view.nowMs)
                // The scroll cue on a page (on the sheet it is the fades): the first whole row, which stands at the list's top,
                // while more lies above, and the last one, whose next does not fit, while more lies below.
                readonly property real nextHeight: list.count > index + 1 ? (list.itemAtIndex(index + 1)?.height ?? restHeight) : 0
                readonly property bool peek: !view.opaque && !focused
                                             && (list.moreAbove && Math.abs(y - list.contentY) < 1
                                                 || list.moreBelow && !list.opaqueOrWhole(y + height + list.spacing, nextHeight))
                opacity: peek ? Theme.peekOpacity : 1
                Behavior on opacity { NumberAnimation { duration: Theme.focusMs } }   // instant under reduced motion
            }
        }

        Rectangle {
            objectName: "centreMoreAbove"
            visible: view.opaque && list.moreAbove
            anchors { left: parent.left; right: parent.right; top: parent.top }
            height: Theme.spaceL * view.u
            gradient: Gradient {
                GradientStop { position: 0.0; color: Theme.glassOpaque }
                GradientStop { position: 1.0; color: Qt.alpha(Theme.glassOpaque, 0) }
            }
        }
        Rectangle {
            objectName: "centreMoreBelow"
            visible: view.opaque && list.moreBelow
            anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
            height: Theme.spaceL * view.u
            gradient: Gradient {
                GradientStop { position: 0.0; color: Qt.alpha(Theme.glassOpaque, 0) }
                GradientStop { position: 1.0; color: Theme.glassOpaque }
            }
        }

        // Nothing kept: in the middle of what Quiet mode leaves, on a page clear of the shade over the hint bar.
        Item {
            id: empty
            objectName: "centreEmpty"
            visible: view.ids.length === 0
            anchors { top: parent.top; topMargin: (Theme.buttonHeight + Theme.spaceS) * view.u
                      bottom: parent.bottom; bottomMargin: view.opaque ? 0 : Theme.spaceXxl * view.u }
            width: view.placeWidth
            Column {
                anchors.centerIn: parent
                width: parent.width
                spacing: Theme.spaceM * view.u
                Icon {
                    objectName: "centreEmptyGlyph"
                    anchors.horizontalCenter: parent.horizontalCenter
                    // Only the words where there is no room for it (200 %).
                    visible: empty.height >= emptyTitle.height + emptyText.height + (Theme.iconL + 2 * Theme.spaceM) * view.u
                    u: view.u
                    size: Theme.iconL
                    name: "notifications"
                    color: Theme.text
                }
                Text {
                    id: emptyTitle
                    objectName: "centreEmptyTitle"
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    text: qsTr("No notifications")
                    color: Theme.text
                    font.pixelSize: Theme.typeHeadline * view.u
                    font.weight: Theme.weightDemiBold
                    wrapMode: Text.Wrap
                }
                Text {
                    id: emptyText
                    objectName: "centreEmptyText"
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    text: qsTr("New ones show up here.")
                    color: Theme.text
                    font.pixelSize: Theme.typeBody * view.u
                    wrapMode: Text.Wrap
                }
            }
        }
    }

    // The centre's keys; Back and anything not taken here are the host's (a page: Up at the top goes to the nav, LB/RB step
    // the section). A on Quiet mode is the control's own.
    Keys.onPressed: event => {
        const k = event.key
        if (k === Qt.Key_Up) {
            event.accepted = view.move(-1)
        } else if (k === Qt.Key_Down) {
            view.move(1)
            event.accepted = true
        } else if (k === Qt.Key_Left || k === Qt.Key_Right) {
            event.accepted = true           // nothing to the sides of a list
        } else if (hold.isAcceptKey(k)) {
            if (!hold.press(event))
                ControlState.once(event, view.activate)
            event.accepted = true
        } else if (k === Qt.Key_Menu) {
            ControlState.once(event, view.askOptions)
        }
    }
    Keys.onReleased: event => event.accepted = hold.release(event)
}
