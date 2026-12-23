pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// Settings -> Home (RUY-1883, 02 §1.10, 04 §5.7): the signed-in profile's rows of Home in its order, each with a switch
// (off: the row is hidden), then the items it has hidden, by title; Accept on one shows it on Home again. Not in the list
// for a guest, who changes no Home (SettingsPage). Nothing is read here: the Library has the profile's Home since the
// sign-in. The Move chip (reorder) comes with RUY-2077.
//
// Home changes when the Library has answered. The Shell says why nothing changed (its toast, as for the menus on Home);
// here the switch goes back.
SettingsPane {
    id: pane

    HomeRowModel {
        id: home
        items: Library.items
        layout: Library.homeRows
        hiddenIds: Library.hiddenItemIds
    }

    // The rows follow the lists by id and stay, with the focus, when something else changes.
    IdModel { id: rowIds }
    IdModel { id: hiddenIds }
    readonly property string listed: home.allRows.map(r => r.id).join("|") + "||" + home.hiddenItems.map(i => i.id).join("|")
    onListedChanged: sync()
    Component.onCompleted: sync()
    function sync() {
        const before = focusedRowIndex()        // to put the focus on a neighbour if its row goes
        rowIds.sync(home.allRows.map(r => r.id))
        hiddenIds.sync(home.hiddenItems.map(i => i.id))
        if (before >= 0)
            Qt.callLater(refocusNear, before)
        reflow()
    }

    component RowSwitch: ToggleRow {
        id: row
        required property string itemId
        readonly property var entry: home.allRows.find(r => r.id === itemId) ?? ({})
        readonly property bool shownOnHome: !(entry.hidden ?? false)

        objectName: "rowHome_" + itemId
        u: pane.u
        label: entry.title ?? ""
        detail: itemId.startsWith("app:") ? qsTr("App row") : ""
        height: (hasDetail ? 112 : Theme.rowHeight) * u       // token-ok: a row with a second line, 04 §5 "Setting rows"
        cornerRadius: Theme.rowHeight * u / 2
        onToggled: checked => Library.setHomeRowHidden(itemId, !checked)

        Binding { target: row; property: "checked"; value: row.shownOnHome }
        Connections {
            target: Library
            function onHomeCallFinished(call, target, status, hidden) {
                if (target === row.itemId && status !== "ok")
                    row.checked = row.shownOnHome
            }
        }
    }

    Repeater {
        model: rowIds
        RowSwitch {}
    }

    GroupLabel {
        u: pane.u
        text: qsTr("Hidden items")
    }

    // Library1 lists a hidden game once it has read it, so an empty list means nothing before that.
    SettingRow {
        readonly property bool read: Library.homeLoaded && Library.itemsLoaded
        objectName: "rowHomeNothingHidden"
        kind: "info"
        enabled: false
        u: pane.u
        visible: hiddenIds.count === 0
        label: read ? qsTr("Nothing is hidden.") : qsTr("Loading…")
    }

    Repeater {
        model: hiddenIds
        SettingRow {
            required property string itemId
            objectName: "rowHomeHidden_" + itemId
            kind: "item"
            u: pane.u
            label: home.hiddenItems.find(i => i.id === itemId)?.title ?? ""
            value: qsTr("Show on Home")
            acceptVerb: qsTr("Show")
            onActivated: Library.setItemHidden(itemId, false)
        }
    }
}
