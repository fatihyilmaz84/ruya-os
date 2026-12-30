import QtQuick
import RuyaShell

// The row "Avatar and colour" (04 §5.19) of Edit profile and Add profile: the person's disc and the avatar's name; A
// opens LookSheet.
SettingRow {
    id: row

    property string lookName            // whose letter the disc shows without a picture
    property string avatar
    property string colorId

    kind: "page"
    label: qsTr("Avatar and colour")
    value: ProfileLooks.avatar(avatar).name
    accessibleValue: value + ", " + ProfileLooks.color(colorId).name
    innerRoom: Theme.statusAvatarSize + Theme.spaceS

    PersonDisc {
        objectName: "lookRowDisc"
        // `trailingWidth` ends the label before the disc's gap; the disc stands between that gap and the value.
        anchors {
            right: parent.right
            rightMargin: row.trailingWidth + (Theme.spaceL - row.innerRoom) * row.u
            verticalCenter: parent.verticalCenter
        }
        width: Theme.statusAvatarSize * row.u
        name: row.lookName
        fill: ProfileLooks.color(row.colorId).value
        picture: ProfileLooks.avatar(row.avatar).picture
    }
}
