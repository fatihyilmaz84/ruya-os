pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// Apps (spec 02 §1, 04 §5.6): every installed app (Library kind "app"; a game is never here) as 2:3 cover cards in
// the Games page's grid (`ArtGrid`), with no filter row. An app with no cover shows its icon, large, on the icon's colour.
// Order: running first, then last used (the library's order), then title. Accept opens the app (the launch splash,
// T-147) or resumes it when it runs; a long Accept or Menu opens the card's Options menu. An empty page offers the Store.
Page {
    id: page

    title: qsTr("Apps")
    headOpacity: grid.headOpacity
    focusedName: grid.focusedName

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

    // No app is known. While the library is still read that says nothing (`Library.itemsLoaded`): the page says "Loading…".
    readonly property bool noApps: Library.apps.length === 0
    readonly property bool loading: noApps && !Library.itemsLoaded

    // The empty page has the Store button to select; else A opens the app (resumes it while it runs).
    hints: (page.loading ? [] : [{ action: "accept", text: page.noApps ? qsTr("Select")
                                    : grid.currentRunning ? qsTr("Resume") : qsTr("Open", "Hint: A on a game or app card: it starts, or its game page opens") }])
        .concat(grid.optionsOffered ? [{ action: "options", text: qsTr("Options") }] : [])
        .concat([{ action: "back", text: qsTr("Back") }, { actions: ["tabPrev", "tabNext"], text: qsTr("Sections") }])

    function focusContent() {
        if (page.loading)
            loadingText.forceActiveFocus()
        else if (page.noApps)
            storeButton.forceActiveFocus()
        else if (grid.count > 0)
            grid.forceActiveFocus()
    }

    // The library answers after the page opens, and the last card may go: the focus then finds its place again (`settleFocus`).
    // As long as the grid has cards, its cursor finds its own.
    idleHolders: grid.count === 0 ? [root, grid] : [root]

    Connections {
        target: Library
        function onItemsChanged() { Qt.callLater(page.settleFocus) }
        function onItemsLoadedChanged() { Qt.callLater(page.settleFocus) }
    }

    FocusScope {
        id: root
        anchors.fill: parent
        focus: true

        ArtGrid {
            id: grid
            objectName: "appsGrid"
            visible: !page.noApps
            u: page.u
            headRoom: page.headRoom
            keepRaised: page.covered
            ids: page.shownIds
            surface: "apps"
            cardPrefix: "appCard_"
            heading: qsTr("Apps")
            optionsOpenFor: page.optionsOpenFor
            optionRows: page.optionRows
            runState: page.itemRunState
            acceptItem: page.acceptItem
            onOptionsRequested: (id, anchor) => page.optionsRequested("apps", id, anchor, "card")
            onTopReached: page.upFromTop()
        }

        Text {
            id: loadingText
            objectName: "appsLoading"
            visible: page.loading
            anchors.centerIn: parent
            text: qsTr("Loading…")
            color: Theme.text
            font.pixelSize: Theme.typeBody * page.u
        }

        Column {
            objectName: "appsEmpty"
            visible: page.noApps && !page.loading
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

    Component.onCompleted: page.toContent()
}
