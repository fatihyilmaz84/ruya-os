import QtQuick
import RuyaShell

// The left column of Controls in games and Remap buttons (RUY-465, 02 §1.2): the pad's silhouette (its model, else its family's)
// at `cardIconSize` (the controller page's literal, 04 §5), "Changes here reach games only. Menus
// keep their buttons." and the console profile the controls belong to. Not focusable. For one game (`itemTitle`, RUY-2454)
// the sentence names it, and says for an emulator or a launcher (`runsGames`) that the games it runs have them too.
// A column taller than `room` is drawn without the silhouette. Where the page has no room for the column (04 §5.20),
// `note` is what it says, for a note first in the pane.
Column {
    id: intro

    property real u: 1
    property string family: ""
    property string model: ""
    property string itemTitle: ""
    property bool runsGames: false
    property real room: 0

    readonly property string profileName: Profiles.active.name ?? ""
    readonly property string reach: itemTitle === "" ? qsTr("Changes here reach games only · Profile: %1").arg(profileName)
        : runsGames ? qsTr("Changes here count for %1 and the games it runs · Profile: %2").arg(itemTitle).arg(profileName)
        : qsTr("Changes here count for %1 only · Profile: %2").arg(itemTitle).arg(profileName)
    readonly property string note: [GameControls.whoseLine, reach].filter(line => line !== "").join("\n")

    width: 470 * u
    spacing: Theme.spaceM * u

    Icon {
        objectName: "controlsGlyph"
        visible: height + intro.spacing + sentence.height + intro.spacing + profile.height
                 + (whose.visible ? whose.height + intro.spacing : 0) <= intro.room + 0.5
        u: intro.u
        size: Theme.cardIconSize
        name: DeviceIcons.iconFor("controller", intro.family, intro.model)
    }
    Text {
        id: whose
        objectName: "controlsWhose"
        width: parent.width
        visible: text !== ""
        textFormat: Text.PlainText          // a profile's own name
        text: GameControls.whoseLine
        color: Theme.text
        font.pixelSize: Theme.typeBody * intro.u
        wrapMode: Text.Wrap
    }
    Text {
        id: sentence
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
        id: profile
        objectName: "controlsProfileName"
        width: parent.width
        textFormat: Text.PlainText          // a profile's own name
        text: qsTr("Profile: %1").arg(intro.profileName)
        color: Theme.text
        font.pixelSize: Theme.typeBody * intro.u
        elide: Text.ElideRight
    }
}
