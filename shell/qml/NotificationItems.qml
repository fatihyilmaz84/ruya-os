import QtQuick
import RuyaShell

// The notification centre's items as its two lists show them, the bell's page (NotificationCentreView) and the Hub's tab
// (HubNotificationsTab): their order, which of them are new, what can be done to one, and the rows of its Options menu. No
// visuals and no focus: those are the lists' (02 §1.6 "Notifications: one list").
//
// New are the items that were unread as the list opened (`begin`) and those that arrive while it is `shown`: they keep their dot
// until the next opening. `markSeen()` marks them read, and from then on what arrives is read at once; when it is time for that
// is the list's rule.
QtObject {
    id: centre

    // The list is on the screen.
    property bool shown: false

    readonly property var items: NotificationCentre.items
    readonly property var byId: {
        const m = {}
        for (const item of items)
            m[String(item.id)] = item
        return m
    }
    // Pinned ones first; each part is newest first already (Notifications1).
    readonly property var ordered: items.filter(i => i.pinned).concat(items.filter(i => !i.pinned))
    readonly property var ids: ordered.map(i => String(i.id))
    // Clear all has something to clear.
    readonly property bool clearable: items.some(i => !i.pinned)

    property var freshIds: []
    property bool seen: false
    // The clock the times are read against: as the list opens, with an arrival, and each minute while it is shown.
    property double nowMs: 0

    // An action of an item (Shell.runNotificationAction decides what it does).
    signal actionRequested(var item, string action)
    // Open, the action of an item that has none of its own but an app: its app opens.
    signal openRequested(var item)
    // Every item but the pinned ones is about to go: the list moves its focus first.
    signal clearingAll()

    function begin() {
        nowMs = NotificationCentre.nowMs()
        seen = false
        freshIds = items.filter(i => i.unread).map(i => i.id)
    }
    function markSeen() {
        seen = true
        NotificationCentre.markRead()
    }
    function noteArrivals() {
        if (!shown)
            return
        const arrived = items.filter(i => i.unread && !freshIds.includes(i.id)).map(i => i.id)
        if (arrived.length === 0)
            return
        nowMs = NotificationCentre.nowMs()
        freshIds = freshIds.concat(arrived)
        if (seen)
            NotificationCentre.markRead()
    }
    onItemsChanged: noteArrivals()
    onShownChanged: noteArrivals()

    // The times move on (not a decoration: the words change).
    readonly property Timer minute: Timer {
        interval: 60000
        repeat: true
        running: centre.shown
        onTriggered: centre.nowMs = NotificationCentre.nowMs()
    }

    function isFresh(item) { return freshIds.includes(item.id) }
    function timeOf(item) { return Notifications.ageText(item.time ?? 0, nowMs) }

    // Its actions as { id, label, icon }, the first is A's: its own (at most two), else Open when it has an app.
    function actionsOf(item) {
        const own = item?.actions ?? []
        if (own.length === 0)
            return (item?.appId ?? "") === "" ? [] : [{ id: "", label: qsTr("Open"), icon: "play_arrow" }]
        // An app's action has no glyph: only its words say what it does.
        const glyph = id => item.source === "app" ? "" : id === "restart" ? "restart_alt" : id.startsWith("settings:") ? "settings" : id.startsWith("result:") ? "info" : ""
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
    // The rows of its Options menu; [] when it has none. Clear all is on a pinned item too, which is often the first one, while
    // there is another to clear.
    function menuRows(item) {
        if (!item)
            return []
        const rows = actionsOf(item).map((a, i) => ({ id: "action:" + i, label: a.label, icon: a.icon }))
        if (item.pinned && !clearable)
            return rows.length > 1 ? rows : []
        const divider = rows.length > 0
        if (!item.pinned)
            rows.push({ id: "clear", label: qsTr("Clear"), icon: "close", divider: divider })
        rows.push({ id: "clearAll", label: qsTr("Clear all"), icon: "clear_all", divider: divider && item.pinned })
        return rows
    }
    // The contract of `Page.surfaceOptions`; the id is the item's, as a string.
    readonly property var surfaceOptions: ({
        rows: id => centre.menuRows(centre.byId[id]),
        title: id => centre.byId[id]?.title ?? "",
        note: id => "",
        exists: id => centre.menuRows(centre.byId[id]).length > 0,
        run: (id, action) => {
            const item = centre.byId[id]
            if (!item)
                return
            if (action === "clear") {
                NotificationCentre.dismiss(item.id)
            } else if (action === "clearAll") {
                centre.clearingAll()
                NotificationCentre.dismissAll()
            } else {
                centre.runAction(item, Number(action.slice(7)))       // "action:<index>"
            }
        }
    })
}
