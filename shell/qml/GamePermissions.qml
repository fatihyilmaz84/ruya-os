pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// "This app can" on the game page (02 §1.8): the Store's words for the record's permissions in two columns, one focus stop;
// a sentence and no stop while there are none.
Column {
    id: perms

    property real u: 1
    property var permissions: []
    property bool ready: true           // false: the record's details are not in yet
    readonly property alias block: block

    width: parent ? parent.width : 0
    spacing: Theme.spaceS * u

    Text {
        width: parent.width
        textFormat: Text.PlainText
        color: Theme.text
        font.pixelSize: Theme.typeHeadline * perms.u
        font.weight: Theme.weightDemiBold
        elide: Text.ElideRight
        text: qsTr("This app can")
    }

    SettingControl {
        id: block
        objectName: "detailPermissions"
        visible: perms.permissions.length > 0
        width: parent.width
        height: grid.height + 2 * Theme.spaceM * perms.u
        u: perms.u
        label: qsTr("This app can")
        labelVisible: false
        flat: true
        cornerRadius: Theme.radiusL * perms.u
        hintKind: "info"
        accessibleValue: perms.permissions.map(p => PermissionText.words(p)).join(", ")

        PermissionList {
            id: grid
            x: Theme.spaceL * perms.u
            y: Theme.spaceM * perms.u
            width: block.width - 2 * Theme.spaceL * perms.u
            u: perms.u
            columns: 2
            shellWords: false       // the Store's words (PermissionText), not the .play table
            entries: perms.permissions.map(id => ({
                key: id, words: PermissionText.words(id),
                risk: PermissionText.isHighRisk(id) ? "high" : "low" }))
        }
    }

    SettingRow {
        objectName: "detailPermissionsNote"
        visible: !block.visible
        width: parent.width
        u: perms.u
        kind: "info"
        enabled: false
        label: perms.ready ? qsTr("No special permissions.") : qsTr("Loading…")
    }
}
