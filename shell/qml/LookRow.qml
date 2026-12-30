import QtQuick
import RuyaShell

// The row "Avatar and colour" (04 §5.19) of Edit profile and Add profile: the person's disc and the avatar's name; A
// opens LookSheet.
SettingRow {
    id: row

    property string lookName            // whose letter the disc shows without a picture
    property string avatar
    property string colorId
    property bool discShown: true       // false where the disc stands elsewhere (first setup)

    kind: "page"
    label: qsTr("Avatar and colour")
    value: ProfileLooks.avatar(avatar).name
    accessibleValue: value + ", " + ProfileLooks.color(colorId).name
    innerRoom: discShown ? Theme.statusAvatarSize + Theme.spaceS : 0

    PersonDisc {
        objectName: "lookRowDisc"
        visible: row.discShown
        // `trailingWidth` ends the label before the disc's gap; the disc stands between that gap and the value.
        anchors {
            right: parent.right
            rightMargin: row.trailingWidth + (Theme.spaceL - row.innerRoom) * row.u
            verticalCenter: parent.verticalCenter
        }
        width: row.discShown ? Theme.statusAvatarSize * row.u : 0     // 0: it decodes nothing
        name: row.lookName
        fill: ProfileLooks.color(row.colorId).value
        picture: ProfileLooks.avatar(row.avatar).picture
    }
}
