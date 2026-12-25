import QtQuick
import RuyaShell

// Apps (spec 02 §1, 04 §5.6): every installed app (Library kind "app"; a game is never here) in the Games page's bar and grid
// (`LibraryPage`). An app with no cover shows its icon, large, on the icon's colour. An empty page offers the Store.
LibraryPage {
    id: page

    title: qsTr("Apps")
    kind: "app"
    section: "apps"
    cardPrefix: "appCard_"
    emptyFocus: storeButton

    Column {
        objectName: "appsEmpty"
        visible: page.noItems && !page.loading
        anchors.centerIn: parent
        spacing: Theme.spaceL * page.u

        Text {
            objectName: "appsEmptyText"
            anchors.horizontalCenter: parent.horizontalCenter
            horizontalAlignment: Text.AlignHCenter
            text: qsTr("No apps yet. Apps you install from the Store show up here.")
            color: Theme.text
            font.pixelSize: Theme.typeBody * page.u
        }

        PrimaryButton {
            id: storeButton
            objectName: "appsOpenStore"
            anchors.horizontalCenter: parent.horizontalCenter
            u: page.u
            text: qsTr("Open Store")
            onAccepted: page.openRequested("store", {})
        }
    }
}
