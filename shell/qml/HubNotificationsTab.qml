import QtQuick
import RuyaShell

// The Notifications tab's rows (RUY-414, 02 §1.6): Quiet mode (focus lands here), the four newest items (pinned first, as the
// centre lists them), Clear all while there is something to clear, and See all (N), which opens the centre sheet over the Hub.
HubTab {
    id: tab
    signal notificationsRequested()
    // A on an item runs its first action (the shell does; an app's goes back to the app) or opens its source.
    signal notificationActionRequested(var item, string action)
    signal notificationOpenRequested(var item)

    title: qsTr("Notifications")
    readonly property var items: NotificationCentre.items
    rows: [
        { key: "notifications:quiet", label: qsTr("Quiet mode"), kind: "toggle",
          value: () => NotificationCentre.quiet ? qsTr("On")
                       : (Notifications.inQuietHours ? qsTr("Quiet hours until %1").arg(Notifications.quietUntil) : qsTr("Off")),
          activate: () => NotificationCentre.setQuiet(!NotificationCentre.quiet) },
        ...(items.length === 0 ? [
            { key: "notifications:none", label: qsTr("No notifications"), kind: "info" }
        ] : items.slice(0, 4).map(it => itemRow(it))),
        ...(items.some(i => !i.pinned) ? [
            { key: "notifications:clear", label: qsTr("Clear all"), kind: "action", verb: qsTr("Clear all"),
              activate: () => NotificationCentre.dismissAll() }
        ] : []),
        ...(items.length > 0 ? [
            { key: "notifications:all", label: qsTr("See all (%n)", "", items.length), kind: "action",
              activate: () => tab.notificationsRequested() }
        ] : [])
    ]
    // A runs the item's first action, else opens its app, else clears it. The item goes with it (a pinned one stays until its
    // source ends it, and with no action and no app A does nothing on it, RUY-638). Start clears it, a pinned one never.
    function itemRow(it) {
        const first = (it.actions ?? [])[0]
        const row = { key: "notifications:n:" + it.id, label: it.title ?? "", kind: "item", item: it, value: () => itemDetail(it) }
        if (!it.pinned)
            row.clear = () => NotificationCentre.dismiss(it.id)
        if (first) {
            row.verb = first.label
            row.activate = () => tab.notificationActionRequested(it, first.id)
        } else if ((it.appId ?? "") !== "") {
            row.verb = qsTr("Open")
            row.activate = () => tab.notificationOpenRequested(it)          // the shell clears it when the app opens
        } else if (!it.pinned) {
            row.verb = qsTr("Clear")
            row.activate = row.clear
        }
        return row
    }
    // "2 min ago · Download finished": the age first, then the item's detail.
    function itemDetail(it) {
        const age = Notifications.ageText(it.time ?? 0, now)
        return (it.body ?? "") !== "" ? qsTr("%1 · %2").arg(age).arg(it.body) : age
    }

    // The clock the ages are read against: read as the tab is shown, with every change of the items, and each minute while it is
    // shown, and only then (the Hub polls nothing while hidden).
    property double now: 0
    function readClock() { now = NotificationCentre.nowMs() }
    onActiveChanged: if (active) readClock()
    onItemsChanged: if (active) readClock()
    Timer {
        interval: 60000
        repeat: true
        running: tab.active
        onTriggered: tab.readClock()
    }
}
