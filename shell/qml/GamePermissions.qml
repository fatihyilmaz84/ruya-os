pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// "This game can" ("This app can") on the game page (02 §1.8): the Store's words for the record's permissions in two columns (one in a narrow page), one focus stop;
// a sentence and no stop while there are none, or while they can't be read (never "none" then).
// `adds` says first what an update would add: the header may have no room for it (04 §5.16 "Room").
GlideBlock {
    id: perms

    heading: isApp ? qsTr("This app can") : qsTr("This game can")
    headingName: "permissionsHeading"

    property var permissions: []
    property string adds
    property bool addsHighRisk: false
    property bool isApp: false
    property bool ready: true           // false: the record's details are not in yet
    property bool unknown: false        // nobody can read now what an install or the update may do
    readonly property alias block: block

    SettingControl {
        id: block
        objectName: "detailPermissions"
        visible: perms.permissions.length > 0 || perms.adds !== ""
        width: parent.width
        height: words.height + 2 * Theme.spaceM * perms.u
        u: perms.u
        label: perms.heading
        labelVisible: false
        flat: true
        cornerRadius: Theme.radiusL * perms.u
        hintKind: "info"
        accessibleValue: [perms.adds, perms.permissions.map(p => PermissionText.words(p)).join(", ")].filter(t => t !== "").join(". ")

        Column {
            id: words
            x: Theme.spaceL * perms.u
            y: Theme.spaceM * perms.u
            width: block.width - 2 * Theme.spaceL * perms.u
            spacing: Theme.spaceS * perms.u

            Text {
                objectName: "permissionsAdded"
                visible: perms.adds !== ""
                width: parent.width
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
                text: perms.adds
                color: perms.addsHighRisk ? Theme.warningText : Theme.text
                font.pixelSize: Theme.typeBody * perms.u
            }
            PermissionList {
                visible: perms.permissions.length > 0
                width: parent.width
                u: perms.u
                columns: perms.width >= 1300 * perms.u ? 2 : 1 // token-ok: component-local, 04 §5.16 "Larger UI"
                shellWords: false       // the Store's words (PermissionText), not the .play table
                entries: perms.permissions.map(id => ({
                    key: id, words: PermissionText.words(id),
                    risk: PermissionText.isHighRisk(id) ? "high" : "low" }))
            }
        }
    }

    SettingRow {
        objectName: "detailPermissionsNote"
        visible: !block.visible || perms.unknown
        width: parent.width
        u: perms.u
        kind: "info"
        enabled: false
        label: !perms.ready ? qsTr("Loading…") : !perms.unknown ? qsTr("No special permissions.")
            : block.visible ? qsTr("What the update may do can't be read right now.") : qsTr("What it may do can't be read right now.")
    }
}
