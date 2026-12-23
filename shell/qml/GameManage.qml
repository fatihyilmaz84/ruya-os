pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// "Manage" on the game page (02 §1.8): what the player may do with the installed app: its permissions, back to the build before
// an update, Uninstall; or why it cannot be uninstalled now.
GlideBlock {
    id: manage

    heading: qsTr("Manage")

    required property GamePageItem about

    signal permissionsRequested()
    signal rollbackRequested()
    signal uninstallRequested()
    signal rowFocused(Item row)

    readonly property real rowWidth: Math.min(852 * u, width) // token-ok: component-local, 04 §5.16 "Blocks"

    // The rows of focus stops.
    function stopRows() {
        const rows = []
        if (about.permissionsShown)
            rows.push([permissionsRow])
        if (about.rollbackShown)
            rows.push([rollbackRow])
        if (about.uninstallShown)
            rows.push([uninstallRow])
        return rows
    }

    // What the app may do on this console (RUY-744): the page Settings -> Privacy opens too.
    SettingRow {
        id: permissionsRow
        objectName: "detailPermissionsRow"
        visible: manage.about.permissionsShown
        width: manage.rowWidth
        u: manage.u
        kind: "page"
        label: qsTr("Permissions")
        onActivated: manage.permissionsRequested()
        onActiveFocusChanged: if (activeFocus) manage.rowFocused(permissionsRow)
    }

    // A .play app that was updated keeps its previous build (RUY-1245): one row to go back to it.
    SettingRow {
        id: rollbackRow
        objectName: "detailRollback"
        visible: manage.about.rollbackShown
        width: manage.rowWidth
        u: manage.u
        kind: "action"
        label: PlayCopy.rollbackLabel(manage.about.previousVersion)
        onActivated: manage.rollbackRequested()
        onActiveFocusChanged: if (activeFocus) manage.rowFocused(rollbackRow)
    }

    SettingRow {
        id: uninstallRow
        objectName: "detailUninstall"
        visible: manage.about.uninstallShown
        width: manage.rowWidth
        u: manage.u
        kind: "action"
        label: qsTr("Uninstall…")
        onActivated: manage.uninstallRequested()
        onActiveFocusChanged: if (activeFocus) manage.rowFocused(uninstallRow)
    }

    SettingRow {
        objectName: "detailManageNote"
        visible: manage.about.manageShown && !manage.about.uninstallShown
        width: manage.rowWidth
        u: manage.u
        kind: "info"
        enabled: false
        label: manage.about.isApp ? qsTr("Close the app to uninstall it.") : qsTr("Close the game to uninstall it.")
    }
}
