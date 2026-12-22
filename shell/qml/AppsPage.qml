pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// Apps (spec 02 §1, 04 §5.6): every installed app (Library kind "app"; a game is never here) as hero-size art cards in
// the Games page's grid (`ArtGrid`), with no filter row. An app with no picture shows its own icon on the tint.
// Order: running first, then last used (the library's order), then title. Accept opens the app (the launch splash,
// T-147) or resumes it when it runs; a long Accept or Menu opens the card's Options menu. An empty page offers the Store.
Page {
    id: page

    title: qsTr("Apps")

    // Ids of the apps in order. Running (or closing) ones come first; the rest keep the library's order (last used,
    // then title). A string key: the grid is given a new list only when the order changes, not at every Session1 update.
    readonly property string orderKey: {
        const busy = []
        const rest = []
        for (const app of Library.apps) {
            if ((page.itemRunState ? page.itemRunState(app.id) : "") !== "")
                busy.push(app.id)
            else
                rest.push(app.id)
        }
        return busy.concat(rest).join("|")
    }
    readonly property var shownIds: orderKey === "" ? [] : orderKey.split("|")

    // The empty page has the Store button to select; else A opens the app (resumes it while it runs).
    hints: [{ action: "accept", text: Library.apps.length === 0 ? qsTr("Select")
                                    : grid.currentRunning ? qsTr("Resume") : qsTr("Open", "Hint: start an app") }]
        .concat(grid.optionsOffered ? [{ action: "options", text: qsTr("Options") }] : [])
        .concat([{ action: "back", text: qsTr("Back") }, { actions: ["tabPrev", "tabNext"], text: qsTr("Sections") }])

    function focusContent() {
        if (Library.apps.length === 0)
            storeButton.forceActiveFocus()
        else if (grid.count > 0)
            grid.forceActiveFocus()
    }

    function indexOfItem(itemId) {
        return grid.indexOfItem(itemId)
    }

    // An app was uninstalled from its menu and has left the list (RUY-499): the focus goes to the card now at its
    // place (the next one), else the last (the previous one), else the Store button.
    function focusAfterRemoval(index) {
        if (grid.count > 0)
            grid.focusNear(index)
        else
            storeButton.forceActiveFocus()
    }

    // The library answers after the page opens: take focus once something can hold it.
    function settleFocus() {
        const holder = Window.activeFocusItem
        if (!holder || holder === root || holder === page)
            page.focusContent()
    }

    Connections {
        target: Library
        function onItemsChanged() { Qt.callLater(page.settleFocus) }
    }

    FocusScope {
        id: root
        anchors.fill: parent
        focus: true

        ArtGrid {
            id: grid
            objectName: "appsGrid"
            visible: Library.apps.length > 0
            anchors {
                horizontalCenter: parent.horizontalCenter
                top: parent.top; topMargin: -grid.glowPadV
                bottom: parent.bottom; bottomMargin: -grid.glowPadV
            }
            u: page.u
            placeWidth: root.width
            ids: page.shownIds
            surface: "apps"
            cardPrefix: "appCard_"
            heading: qsTr("Apps")
            iconFallback: true
            optionsOpenFor: page.optionsOpenFor
            optionRows: page.optionRows
            runState: page.itemRunState
            onDetailsRequested: id => page.openRequested("appDetail", { id: id })
            onOptionsRequested: (id, anchor) => page.optionsRequested("apps", id, anchor, "card")
            onTopReached: page.upFromTop()
        }

        Column {
            objectName: "appsEmpty"
            visible: Library.apps.length === 0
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
                focus: true
                onAccepted: page.openRequested("store", {})
            }
        }
    }

    Component.onCompleted: Qt.callLater(page.focusContent)
}
