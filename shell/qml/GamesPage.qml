pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// Games (spec 02 §1): the installed games as 2:3 cover cards (04 §5.9: 264 design px wide, as many columns as fit,
// 6 at 1080p; the grid is `ArtGrid`, which the Apps page uses too), with a source filter.
// Accept asks the library to launch the game (Library.launch; the shell shows the launch splash and starts it,
// T-147); a game with no launch path through Session1 opens its details. An empty library shows an empty state with a
// button to the Store.
Page {
    id: page

    title: qsTr("Games")

    property string sourceFilter: "all"

    // Ids of the games to show; a list of ids keeps the grid from rebuilding on unrelated changes.
    readonly property var shownIds: Library.games
        .filter(g => page.sourceFilter === "all" || g.source === page.sourceFilter)
        .map(g => g.id)

    // On the filter row A steps the choice: the row's own hints (Change, Next) and the section switch (RUY-542).
    // A on a card opens the game (resumes it while it runs), the verb the Apps page uses (RUY-1337); the empty page
    // has the Store button to select.
    readonly property string acceptVerb: Library.games.length === 0 ? qsTr("Select")
        : grid.currentRunning ? qsTr("Resume") : qsTr("Open", "Hint: start an app")
    hints: filterRow.activeFocus ? filterRow.hints.concat([{ actions: ["tabPrev", "tabNext"], text: qsTr("Sections") }])
         : grid.optionsOffered ? [{ action: "accept", text: page.acceptVerb },
                                  { action: "options", text: qsTr("Options") },
                                  { action: "back", text: qsTr("Back") },
                                  { actions: ["tabPrev", "tabNext"], text: qsTr("Sections") }]
                               : [{ action: "accept", text: page.acceptVerb },
                                  { action: "back", text: qsTr("Back") },
                                  { actions: ["tabPrev", "tabNext"], text: qsTr("Sections") }]

    function focusContent() {
        if (Library.games.length === 0)
            storeButton.forceActiveFocus()
        else if (grid.count > 0)
            grid.forceActiveFocus()
        else
            filterRow.forceActiveFocus()
    }

    function indexOfItem(itemId) {
        return grid.indexOfItem(itemId)
    }

    // A game was uninstalled from its menu and has left the list (RUY-499): the focus goes to the card now at
    // its place (the next one), else the last (the previous one), else the page's default (the Store button).
    function focusAfterRemoval(index) {
        if (Library.games.length === 0)
            storeButton.forceActiveFocus()
        else if (grid.count > 0)
            grid.focusNear(index)
        else
            filterRow.forceActiveFocus()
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

        ChoiceRow {
            id: filterRow
            objectName: "gamesFilter"
            visible: Library.games.length > 0
            width: parent.width * 0.5
            u: page.u
            label: qsTr("Show")
            options: [
                { value: "all", label: qsTr("All") },
                { value: "steam", label: qsTr("Steam") },
                { value: "flatpak", label: qsTr("Flatpak") },
                { value: "rom", label: InstallationText.sourceName("rom") }
            ]
            value: page.sourceFilter
            onEdited: v => page.sourceFilter = v
            Keys.onDownPressed: { if (grid.count > 0) { Sfx.navigate(); grid.forceActiveFocus() } }
        }

        ArtGrid {
            id: grid
            objectName: "gamesGrid"
            visible: Library.games.length > 0
            anchors {
                horizontalCenter: parent.horizontalCenter
                top: filterRow.bottom; topMargin: Theme.spaceM * page.u - grid.glowPadV
                bottom: parent.bottom; bottomMargin: -grid.glowPadV
            }
            u: page.u
            placeWidth: root.width
            cover: true
            ids: page.shownIds
            surface: "games"
            cardPrefix: "gameCard_"
            heading: qsTr("Games")
            optionsOpenFor: page.optionsOpenFor
            optionRows: page.optionRows
            runState: page.itemRunState
            onDetailsRequested: id => page.openRequested("appDetail", { id: id })
            onOptionsRequested: (id, anchor) => page.optionsRequested("games", id, anchor, "card")
            onTopReached: {
                Sfx.navigate()
                filterRow.forceActiveFocus()
            }
        }

        Column {
            objectName: "gamesEmpty"
            visible: Library.games.length === 0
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
                focus: true
                onActivated: page.openRequested("store", {})
            }
        }
    }

    Component.onCompleted: Qt.callLater(page.focusContent)
}
