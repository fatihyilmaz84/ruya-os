import QtQuick
import RuyaShell

// The left column of Controls in games and Remap buttons (RUY-465, 02 §1.2): the pad's silhouette (its model, else its family's)
// at `cardIconSize` (the controller page's literal, 04 §5), "Changes here reach games only. Menus
// keep their buttons." and the console profile the controls belong to. Not focusable. For one game (`itemTitle`, RUY-2454)
// the sentence names it, and says for an emulator or a launcher (`runsGames`) that the games it runs have them too.
Column {
    id: intro

    property real u: 1
    property string family: ""
    property string model: ""
    property string itemTitle: ""
    property bool runsGames: false

    width: 470 * u
    spacing: Theme.spaceM * u

    Icon {
        objectName: "controlsGlyph"
        u: intro.u
        size: Theme.cardIconSize
        name: DeviceIcons.iconFor("controller", intro.family, intro.model)
    }
    Text {
        objectName: "controlsGamesOnly"
        width: parent.width
        textFormat: Text.PlainText          // a game's own name
        text: intro.itemTitle === "" ? qsTr("Changes here reach games only. Menus keep their buttons.")
            : intro.runsGames ? qsTr("Changes here count for %1 and the games it runs. Menus keep their buttons.").arg(intro.itemTitle)
            : qsTr("Changes here count for %1 only. Menus keep their buttons.").arg(intro.itemTitle)
        color: Theme.text
        font.pixelSize: Theme.typeBody * intro.u
        wrapMode: Text.Wrap
    }
    Text {
        objectName: "controlsProfileName"
        width: parent.width
        textFormat: Text.PlainText          // a profile's own name
        text: qsTr("Profile: %1").arg(Profiles.active.name ?? "")
        color: Theme.text
        font.pixelSize: Theme.typeBody * intro.u
        elide: Text.ElideRight
    }
}
