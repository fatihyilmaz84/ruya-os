pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The Notifications tab (02 §1.6, 04 §5.11, RUY-2035): Quiet mode, then every item of the centre in the order and with the row
// and the Options menu of the bell's page (NotificationItems, NotificationRow). The focus comes to the first item, else to Quiet
// mode.
//
// Read state: a player who only passes with LB/RB leaves everything unread. The items are read with the first key used in the
// rows, when the tab has been looked at for `lookMs`, or when the Hub closes on it.
HubTab {
    id: tab

    // The id of the item whose Options menu is open ("" for none), and its rows by the item's id.
    property string optionsId: ""
    readonly property var surfaceOptions: centre.surfaceOptions
    readonly property int lookMs: 1500

    // A picked action of an item, and Open on one that only has an app: the shell does both.
    signal notificationActionRequested(var item, string action)
    signal notificationOpenRequested(var item)
    // The Options menu of the item `id`, placed at `item`.
    signal optionsRequested(string id, Item item)

    function keyOf(id) { return "notifications:n:" + id }

    optionsKey: optionsId === "" ? "" : keyOf(optionsId)
    firstKey: centre.ids.length > 0 ? keyOf(centre.ids[0]) : ""
    rows: [
        { key: "notifications:quiet", label: qsTr("Quiet mode"), kind: "toggle",
          value: () => NotificationCentre.quiet ? qsTr("On")
                       : (Notifications.inQuietHours ? qsTr("Quiet hours until %1").arg(Notifications.quietUntil) : qsTr("Off")),
          activate: () => NotificationCentre.setQuiet(!NotificationCentre.quiet) },
        ...centre.ordered.map(item => itemRow(item))
    ]
    // A does the item's first action; one without an action has no A, and nothing but its menu clears an item.
    function itemRow(item) {
        const id = String(item.id), first = centre.actionsOf(item)[0]
        const row = { key: keyOf(id), kind: "custom", component: rowComponent, bare: true, item: item, label: item.title ?? "" }
        if (first) {
            row.verb = Notifications.named(first.label)         // may be an app's own words
            row.activate = () => centre.runAction(item, 0)
        }
        if (centre.menuRows(item).length > 0)
            row.options = at => tab.optionsRequested(id, at)
        return row
    }

    NotificationItems {
        id: centre
        shown: tab.active
        onActionRequested: (item, action) => tab.notificationActionRequested(item, action)
        onOpenRequested: item => tab.notificationOpenRequested(item)
        // To the first pinned item, else to Quiet mode.
        onClearingAll: tab.list.toRow(items.some(i => i.pinned) ? tab.firstKey : "notifications:quiet")
    }
    Component.onCompleted: centre.begin()
    onKeyUsed: if (!centre.seen) centre.markSeen()
    onActiveChanged: if (!active && !centre.seen) centre.markSeen()
    Timer {
        objectName: "hubNotificationsLook"
        interval: tab.lookMs
        running: tab.active && !centre.seen
        onTriggered: centre.markSeen()
    }

    Component {
        id: rowComponent
        NotificationRow {
            readonly property HubRowContent place: parent as HubRowContent
            objectName: "hubNotification"
            width: parent?.width ?? 0
            height: implicitHeight
            u: tab.u
            item: place?.row?.item ?? ({})
            focused: place?.focused ?? false
            anchored: place?.anchored ?? false
            holdShown: place?.holdShown ?? false
            holdProgress: place?.holdProgress ?? 0
            hasOptions: place?.row?.options !== undefined
            fresh: centre.isFresh(item)
            timeText: centre.timeOf(item)
            onPanel: true
            uncut: true
        }
    }

    HubEmpty {
        objectName: "hubNotificationsEmpty"
        visible: centre.ids.length === 0
        width: parent.width
        u: tab.u
        from: tab.list.headingHeight + (Theme.buttonHeight + Theme.spaceS) * tab.u         // under Quiet mode
        room: tab.height + tab.overhang - from
        icon: "notifications"
        title: qsTr("No notifications")
        line: qsTr("New ones show up here.")
    }
}
