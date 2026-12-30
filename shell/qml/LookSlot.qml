pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The sheet "Avatar and colour" (04 §5.19) of Edit profile, Add profile and first setup: LookSheet built on its first
// opening, then kept. Its owner gives it the person's name and look, and hears what was chosen.
Loader {
    id: slot

    property real u: 1
    property bool scrimShown: true
    property string sheetName       // the sheet's objectName
    property string personName
    property string avatar
    property string colorId
    readonly property LookSheet sheet: item as LookSheet
    readonly property bool shown: sheet?.shown ?? false

    signal avatarChosen(string id)
    signal colorChosen(string id)
    signal closed()                 // the sheet gave the focus back

    function open() {
        active = true
        sheet.open()
    }
    function close() {
        sheet?.close()
    }

    active: false
    sourceComponent: Component {
        LookSheet {
            objectName: slot.sheetName
            u: slot.u
            scrimShown: slot.scrimShown
            personName: slot.personName
            avatar: slot.avatar
            colorId: slot.colorId
            onAvatarChosen: id => slot.avatarChosen(id)
            onColorChosen: id => slot.colorChosen(id)
            onClosed: slot.closed()
        }
    }
}
