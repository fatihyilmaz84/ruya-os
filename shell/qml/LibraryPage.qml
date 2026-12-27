pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// A page of the Library (spec 02 §1, §1.11, 04 §5.8, §5.9): the Games and the Apps page. A filter bar (Search, the chips,
// Filter, Sort & view) over the grid of 2:3 covers; which items, in which order and at which size is `LibraryQuery`'s answer
// to the player's `choice`. A result without a card says so with a focused Clear filters; a library without an item has no bar
// and shows what the page puts in (its Store button, `emptyFocus`).
// Accept asks the library to launch the item (Library.launch; the shell shows the launch splash and starts it, T-147) or
// resumes it while it runs; a game with no launch path through Session1 opens its details. A long Accept or Menu opens the
// card's Options menu.
Page {
    id: page

    // Set by the page: the items' Library kind ("game" or "app"), the section's key ("games", "apps": the Options menu's
    // surface and the prefix of the object names), the prefix of the cards' object names, and the item that has the focus
    // while the library has nothing for this page.
    required property string kind
    required property string section
    required property string cardPrefix
    property Item emptyFocus: null

    headOpacity: Math.min(grid.headOpacity, 1 - noMatch.risen)
    focusedName: grid.focusedName
    focusedLead: grid.focusedLead
    focusedLeadTail: grid.focusedLeadTail

    // ---- what it shows ----
    // The player's choice (LibraryQuery), as the profile left this page (Library.views, RUY-1914); null until that is read. The
    // list below reads this one property alone, so it is never made from the defaults in between.
    readonly property var stored: Library.viewsLoaded ? LibraryQuery.choice(Library.views[page.section]) : null
    readonly property var choice: page.stored ?? LibraryQuery.defaults()
    readonly property var facts: LibraryQuery.facts(page.kind === "app" ? Library.apps : Library.games)
    readonly property var known: LibraryQuery.known(page.facts)
    // The ids that run (or close), and the ids to show, as strings: the grid gets a new list only when the list differs, not at
    // every Session1 update or play record.
    readonly property string runningKey: page.itemRunState === null ? ""
        : page.facts.filter(f => page.itemRunState(f.id) !== "").map(f => f.id).join("|")
    readonly property string shownKey: page.stored === null ? ""
        : LibraryQuery.ids(page.facts, page.known, page.stored, page.runningKey.split("|")).join("|")
    readonly property var shownIds: page.shownKey === "" ? [] : page.shownKey.split("|")

    // No item is known. While the library is still read that says nothing (`Library.itemsLoaded`): the page says "Loading…". So
    // it does until the profile's view of it is read: what it shows first is what the player left.
    readonly property bool noItems: page.facts.length === 0
    readonly property bool loading: page.stored === null || (page.noItems && !Library.itemsLoaded)
    readonly property bool showsItems: !page.noItems && !page.loading
    readonly property bool nothingMatches: page.showsItems && page.shownIds.length === 0

    // The player changes what is shown: another list starts at its top, on its first card; the focus stays on the bar or the
    // sheet, but a list that has become empty hands it to Clear filters (a sheet keeps it until it is closed). What was
    // already chosen changes nothing, the place in the list too.
    function choose(next) {
        if (LibraryQuery.same(next, page.choice))
            return
        if (next.size === page.choice.size)
            grid.startOver()
        Library.setView(page.section, next)
        if (page.nothingMatches && !bar.sheetOpen)
            noMatch.forceActiveFocus()
    }
    function clearFilters() {
        page.choose(LibraryQuery.cleared(page.choice))
        page.focusContent()
    }

    // ---- hints: the bar and the empty result say their own; the empty library has a button to select ----
    hints: {
        const back = { action: "back", text: qsTr("Back") }
        const sections = { actions: ["tabPrev", "tabNext"], text: qsTr("Sections") }
        if (page.loading)
            return [back, sections]
        if (page.noItems)
            return [{ action: "accept", text: qsTr("Select") }, back, sections]
        if (bar.activeFocus)
            return bar.hints
        if (page.nothingMatches)
            return noMatch.hints
        const open = { action: "accept", text: grid.currentRunning ? qsTr("Resume")
                                             : qsTr("Open", "Hint: A on a game or app card: it starts, or its game page opens") }
        return grid.optionsOffered ? [open, { action: "options", text: qsTr("Options") }, back, sections] : [open, back, sections]
    }

    // ---- focus ----
    function focusContent() {
        const target = page.loading ? loadingText : page.noItems ? page.emptyFocus : page.nothingMatches ? noMatch : grid
        target?.forceActiveFocus()
    }

    // The library answers after the page opens, and the last card may go: the focus then finds its place again (`settleFocus`).
    // As long as the grid has cards, its cursor finds its own.
    idleHolders: grid.count === 0 ? [root, grid] : [root]

    Connections {
        target: Library
        function onItemsChanged() { Qt.callLater(page.settleFocus) }
        function onItemsLoadedChanged() { Qt.callLater(page.settleFocus) }
        function onViewsChanged() { Qt.callLater(page.settleFocus) }
        // The words in an open keyboard are the player's before.
        function onProfileChanged() { page.searchEntry?.close() }
    }

    FocusScope {
        id: root
        anchors.fill: parent
        focus: true

        FilterBar {
            id: bar
            objectName: page.section + "Bar"
            visible: page.showsItems
            width: parent.width
            u: page.u
            opacity: page.headOpacity
            overlay: page.overlay
            groups: LibraryQuery.groups(page.known, page.choice)
            buttons: LibraryQuery.buttons()
            query: page.choice.query
            onToggled: (group, value) => page.choose(LibraryQuery.toggled(page.choice, group, value))
            onChosen: (group, value) => page.choose(LibraryQuery.changed(page.choice, group, value))
            onCleared: page.choose(LibraryQuery.cleared(page.choice))
            onSearchRequested: {
                searchSlot.active = true
                page.searchEntry.open(qsTr("Search"), page.choice.query,
                                      { allowEmpty: true, maxLength: LibraryQuery.longestQuery })
            }
            onExitUp: page.upFromTop()
            onExitDown: {
                Sfx.navigate()
                page.focusContent()
            }
        }

        Item {
            id: gridPlace
            anchors {
                left: parent.left; right: parent.right
                top: bar.bottom; topMargin: Theme.spaceM * page.u
                bottom: parent.bottom
            }

            ArtGrid {
                id: grid
                objectName: page.section + "Grid"
                visible: page.showsItems
                u: page.u
                cardSize: LibraryQuery.cardSize(page.choice)
                headRoom: page.headRoom + gridPlace.y
                keepRaised: page.covered
                ids: page.shownIds
                surface: page.section
                cardPrefix: page.cardPrefix
                heading: page.title
                optionsOpenFor: page.optionsOpenFor
                optionRows: page.optionRows
                runState: page.itemRunState
                acceptItem: page.acceptItem
                onOptionsRequested: (id, anchor) => page.optionsRequested(page.section, id, anchor, "card")
                onTopReached: page.toBar()
            }
        }

        // Where the two do not fit under the bar (a large UI size), they take the title's and the bar's room while they have
        // the focus, as the covers do (04 §5.13 "Room").
        FilterEmpty {
            id: noMatch
            objectName: page.section + "NoMatch"
            readonly property real restHeight: root.height - bar.height
            property bool raised: false
            property real risen: raised && visible && neededHeight > restHeight ? 1 : 0
            Behavior on risen { NumberAnimation { duration: Theme.glideMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeGlide } }
            function settle() { raised = activeFocus || (raised && page.covered) }
            onActiveFocusChanged: Qt.callLater(settle)

            visible: page.nothingMatches
            anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
            height: restHeight + risen * (bar.height + page.headRoom)
            u: page.u
            onCleared: page.clearFilters()
            Keys.onUpPressed: page.toBar()
        }

        Text {
            id: loadingText
            objectName: page.section + "Loading"
            visible: page.loading
            anchors.centerIn: parent
            text: qsTr("Loading…")
            color: Theme.text
            font.pixelSize: Theme.typeBody * page.u
        }
    }

    function toBar() {
        Sfx.navigate()
        bar.forceActiveFocus()
    }

    // The keyboard of the Search field, built at its first use. The words count when it is Done, not while typing.
    Loader {
        id: searchSlot
        parent: page.overlay
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        active: false
        sourceComponent: Component {
            TextEntry {
                objectName: page.section + "SearchEntry"
                u: page.u
                onAccepted: text => page.choose(LibraryQuery.changed(page.choice, "query", text.trim()))
            }
        }
    }
    readonly property TextEntry searchEntry: searchSlot.item as TextEntry

    Component.onCompleted: page.toContent()
}
