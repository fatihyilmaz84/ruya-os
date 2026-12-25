import QtQuick
import RuyaShell

// Games (spec 02 §1): the installed games (`LibraryPage`). An empty library shows an empty state with a button to the Store.
LibraryPage {
    id: page

    title: qsTr("Games")
    kind: "game"
    section: "games"
    cardPrefix: "gameCard_"
    emptyFocus: storeButton

    Column {
        objectName: "gamesEmpty"
        visible: page.noItems && !page.loading
        anchors.centerIn: parent
        spacing: Theme.spaceL * page.u

        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            text: qsTr("No games yet — visit the Store")
            color: Theme.text
            font.pixelSize: Theme.typeBody * page.u
        }

        SettingRow {
            id: storeButton
            objectName: "gamesOpenStore"
            kind: "action"
            width: 480 * page.u
            u: page.u
            label: qsTr("Open the Store")
            onActivated: page.openRequested("store", {})
        }
    }
}
