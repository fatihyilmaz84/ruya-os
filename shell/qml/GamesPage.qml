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
    headOpacity: grid.headOpacity
    focusedName: grid.focusedName

    property string sourceFilter: "all"

    // Ids of the games to show; the grid keeps the cards of the ids that stay.
    readonly property var shownIds: Library.games
        .filter(g => page.sourceFilter === "all" || g.source === page.sourceFilter)
        .map(g => g.id)

    // On the filter row A steps the choice: the row's own hints (Change, Next) and the section switch (RUY-542).
    // A on a card opens the game (resumes it while it runs), the verb the Apps page uses (RUY-1337); the empty page
    // has the Store button to select.
    // No game is known. While the library is still read that says nothing (`Library.itemsLoaded`): the page says "Loading…".
    readonly property bool noGames: Library.games.length === 0
    readonly property bool loading: noGames && !Library.itemsLoaded
    readonly property string acceptVerb: noGames ? qsTr("Select")
        : grid.currentRunning ? qsTr("Resume") : qsTr("Open", "Hint: A on a game or app card: it starts, or its game page opens")
    hints: page.loading ? [{ action: "back", text: qsTr("Back") }, { actions: ["tabPrev", "tabNext"], text: qsTr("Sections") }]
         : filterRow.activeFocus ? filterRow.hints.concat([{ actions: ["tabPrev", "tabNext"], text: qsTr("Sections") }])
         : grid.optionsOffered ? [{ action: "accept", text: page.acceptVerb },
                                  { action: "options", text: qsTr("Options") },
                                  { action: "back", text: qsTr("Back") },
                                  { actions: ["tabPrev", "tabNext"], text: qsTr("Sections") }]
                               : [{ action: "accept", text: page.acceptVerb },
                                  { action: "back", text: qsTr("Back") },
                                  { actions: ["tabPrev", "tabNext"], text: qsTr("Sections") }]

    function focusContent() {
        if (page.loading)
            loadingText.forceActiveFocus()
        else if (page.noGames)
            storeButton.forceActiveFocus()
        else if (grid.count > 0)
            grid.forceActiveFocus()
        else
            filterRow.forceActiveFocus()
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

        ChoiceRow {
            id: filterRow
            objectName: "gamesFilter"
            visible: !page.noGames
            width: parent.width * 0.5
            u: page.u
            opacity: page.headOpacity
            label: qsTr("Show")
            options: [
                { value: "all", label: qsTr("All") },
                { value: "steam", label: qsTr("Steam") },
                { value: "flatpak", label: qsTr("Flatpak") },
                { value: "rom", label: InstallationText.sourceName("rom") }
            ]
            value: page.sourceFilter
            onEdited: v => {
                grid.startOver()
                page.sourceFilter = v
            }
            Keys.onDownPressed: { if (grid.count > 0) { Sfx.navigate(); grid.forceActiveFocus() } }
        }

        Item {
            id: gridPlace
            anchors {
                left: parent.left; right: parent.right
                top: filterRow.bottom; topMargin: Theme.spaceM * page.u
                bottom: parent.bottom
            }

            ArtGrid {
                id: grid
                objectName: "gamesGrid"
                visible: !page.noGames
                u: page.u
                headRoom: page.headRoom + gridPlace.y
                keepRaised: page.covered
                ids: page.shownIds
                surface: "games"
                cardPrefix: "gameCard_"
                heading: qsTr("Games")
                optionsOpenFor: page.optionsOpenFor
                optionRows: page.optionRows
                runState: page.itemRunState
                acceptItem: page.acceptItem
                onOptionsRequested: (id, anchor) => page.optionsRequested("games", id, anchor, "card")
                onTopReached: {
                    Sfx.navigate()
                    filterRow.forceActiveFocus()
                }
            }
        }

        Text {
            id: loadingText
            objectName: "gamesLoading"
            visible: page.loading
            anchors.centerIn: parent
            text: qsTr("Loading…")
            color: Theme.text
            font.pixelSize: Theme.typeBody * page.u
        }

        Column {
            objectName: "gamesEmpty"
            visible: page.noGames && !page.loading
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

    Component.onCompleted: page.toContent()
}
