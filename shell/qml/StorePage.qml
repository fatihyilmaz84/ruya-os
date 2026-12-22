pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The Store (spec 02 §1, 03 §4.2): a toolbar (Search, Show all apps) above four rows of cover
// cards (04 §5.13). Apps without controller support are hidden unless "Show all apps" is on; the service
// does the filtering (Store.controllerFilter). A search replaces the rows with its results
// until Back. Accept on a card opens the detail page.
//
// Opened with params { system, systemName } (the "storeSystem" page, RUY-1685: the Play with picker's "Find more apps
// in the Store" and the game options' "None installed"), it is a pushed view of the apps that play that system: no
// toolbar and no rows, one grid of Store.idsForSystem (the catalogue the shell holds, filtered in C++, no service
// call), the focus on its first card, "No apps for <system> yet." when there is none ("Loading…" until the first read of
// the catalogue has ended, Store.catalogueRead; RUY-1706). A title too long for the safe area elides at its right edge
// (PageTitle). It ignores the controller filter
// (an emulator need not name its controller support) and leaves Store.controllerFilter and the Store section's search
// as they were. Back returns to the page that opened it.
Page {
    id: page

    readonly property string system: String((params ?? {}).system ?? "")
    readonly property string systemName: String((params ?? {}).systemName ?? "") || system
    readonly property bool bySystem: system !== ""
    // The view by system before the first read of the catalogue ended: there is nothing to say yet (RUY-1706).
    readonly property bool loading: bySystem && !Store.catalogueRead
    // The apps that play `system` (bySystem only), again whenever the catalogue changes.
    property var systemIds: []
    // What the grid shows: the apps of the system, or a search's results.
    readonly property var gridIds: bySystem ? systemIds : resultIds

    title: bySystem ? qsTr("Apps that play %1").arg(systemName) : qsTr("Store")
    focusedName: resultsGrid.focusedName
    headOpacity: searching || bySystem ? resultsGrid.headOpacity : rowRoom.headOpacity
    // The view by system with no app has nothing to select: B only.
    hints: page.bySystem && page.systemIds.length === 0 ? page.backOnlyHints : page.selectHints

    // Row keys never change with the language; titles are bindings (PATTERNS.md).
    readonly property var rowKeys: ["featured", "games", "apps", "installed"]
    property bool searching: false
    // Back from a search: the first row takes focus when the empty search's answer arrives.
    property bool focusOnRows: false
    property string query: ""
    property var resultIds: []
    // The ids of each row (rowKeys) and of the search grid ("all"), from Store.rowIds (rebuildRows).
    // Neither the rows nor the cards search the catalogue themselves: with a real remote's thousands
    // of apps a scan per card made the Store's first frames take hundreds of milliseconds (T-377).
    property var rowIds: ({ all: [], featured: [], games: [], apps: [], installed: [] })
    // How many times a row's place (slotY) was set: updateSlots touches only the rows whose place moved (T-428).
    property int slotUpdates: 0
    // Counts the catalogue's changes: a card looks its record up again when it moves (Store.app).
    property int catalogueRevision: 0

    // The rows' cards: the small cover, or what the room leaves of it (04 §5.13 "Room").
    readonly property real cardWidth: rowRoom.coverWidth * u
    readonly property real cardHeight: rowRoom.cardHeight * u
    readonly property real rowTitleHeight: 56 * u
    // From a row's top to its cards.
    readonly property real cardsTop: rowTitleHeight + Theme.spaceS * u
    readonly property real rowHeight: rowTitleHeight + cardHeight + Theme.spaceL * u
    // The lists are `glowPad` larger than their place on every side, so the glow of a card at an edge
    // is not cut off (04 §3.8).
    readonly property real glowPad: Theme.glowPad * u
    // Above and below the free gap is only `spaceM` (the toolbar, the hint bar): a list extends that far
    // and no more, so no card is drawn over the hint bar; the glow is clipped there.
    readonly property real glowPadV: Math.min(Theme.glowPad, Theme.spaceM) * u

    function rowTitle(key) {
        switch (key) {
        case "featured": return qsTr("Featured")
        case "games": return qsTr("Games")
        case "apps": return qsTr("Apps & media")
        case "installed": return qsTr("Installed")
        }
        return ""
    }

    // The spec has no genre yet, so the rows follow what the record says: official apps, apps that
    // play with a controller, everything else, and what is installed (Store.rowIds, one pass in C++:
    // with a real remote's thousands of apps, reading every record in QML cost a long frame, T-377).
    // Every row whose ids changed then takes its new list.
    //
    // While the results are still those of the other filter (the page sets "gamepad" when it opens,
    // and the service's answer follows a moment later) rowIds applies the filter's rule itself, so
    // the rows built in the first frame are already the ones the answer brings and are not built a
    // second time when it arrives. The answer is still what counts: the rows follow it.
    function rebuildRows() {
        const rows = Store.rowIds(Store.controllerFilter === "gamepad")
        page.rowIds = rows
        page.updateSlots()
        if (rows.all.join("|") !== page.resultIds.join("|"))
            page.resultIds = rows.all
        for (let r = 0; r < rowRepeater.count; ++r) {
            const row = rowRepeater.itemAt(r) as StoreRow
            if (row)
                row.refresh()
        }
    }

    // The place each row has in the Column (the rows above it that have apps, times their height),
    // set on the rows whose place moved and on no other (a row's `onScreen` follows it).
    function updateSlots() {
        let above = 0
        for (let r = 0; r < rowRepeater.count; ++r) {
            const row = rowRepeater.itemAt(r) as StoreRow
            if (!row)
                continue
            const y = above * page.rowHeight
            if (row.slotY !== y) {
                row.slotY = y
                page.slotUpdates += 1
            }
            if ((page.rowIds[row.modelData] ?? []).length > 0)
                above += 1
        }
    }

    // The places are multiples of the row height, which follows the UI size `u` (the window's height,
    // Theme.uiScale; the shell binds `u` after the page is made, and the page lives on behind other pages).
    onRowHeightChanged: page.updateSlots()

    // The rows scroll by whole rows, as the grids do, just far enough that the row the player is in (or was in last) is whole
    // above the hint shade: `wholeRows` is how many fit there while he is in them, `rowsAbove` how many are scrolled away.
    property StoreRow currentRow: null
    property int rowsAbove: 0
    readonly property int wholeRows: Math.max(1, Math.floor((rowsPlace.height + (rowRoom.rises ? rowRoom.rise : 0)
        - Theme.spaceXxl * u + Theme.spaceL * u) / rowHeight))
    function showRow() {
        if (!currentRow)
            return
        const at = Math.round(currentRow.slotY / rowHeight)
        rowsAbove = at < rowsAbove ? at : Math.max(rowsAbove, at - wholeRows + 1)
    }
    onWholeRowsChanged: page.showRow()

    function sourceKind(source) {
        return source === "official" ? "success" : source === "developer" ? "warning" : "info"
    }

    function sourceText(source) {
        return source === "official" ? qsTr("Official") : source === "developer" ? qsTr("Developer") : qsTr("Community")
    }

    function rebuildSystem() {
        const ids = Store.idsForSystem(page.system)
        if (ids.join("|") !== page.systemIds.join("|"))
            page.systemIds = ids
    }

    function openApp(id) {
        Sfx.select()
        page.openRequested("appDetail", { appId: id })
    }

    function beginSearch(text) {
        page.focusOnRows = false
        page.query = text
        page.searching = text.length > 0
        Store.search(text)
        page.toContent()
    }

    // The rows come back with the empty search's answer, which is asynchronous (always later than a
    // callLater over D-Bus): the first row takes focus when that answer arrives (onSearchFinished).
    // `toContent` stays as the fallback for a reply that never comes (no failure signal exists).
    function endSearch() {
        page.searching = false
        page.query = ""
        page.focusOnRows = true
        Store.search("")
        page.toContent()
    }

    // First card of the first non-empty row, or the results grid, else the toolbar. The view by system has no toolbar: its
    // grid keeps the focus while it is empty, and an app that arrives has it then.
    function focusContent() {
        if (page.bySystem) {
            resultsGrid.forceActiveFocus()
            return
        }
        if (page.searching) {
            if (resultsGrid.count > 0)
                resultsGrid.forceActiveFocus()
            else
                searchRow.forceActiveFocus()
            return
        }
        for (let i = 0; i < rowRepeater.count; ++i) {
            const row = rowRepeater.itemAt(i) as FocusScope
            if (row && row.visible) {
                row.forceActiveFocus()
                return
            }
        }
        searchRow.forceActiveFocus()
    }

    // Rows fill in after the service answers, and a row can vanish under the focus: `settleFocus` then takes the first card.
    idleHolders: resultsGrid.count === 0 ? [root, rowsPlace, resultsGrid] : [root, rowsPlace]

    function currentRowIndex() {
        for (let i = 0; i < rowRepeater.count; ++i) {
            if (rowRepeater.itemAt(i).activeFocus)
                return i
        }
        return -1
    }

    function moveRow(delta) {
        let i = page.currentRowIndex() + delta
        while (i >= 0 && i < rowRepeater.count && !rowRepeater.itemAt(i).visible)
            i += delta
        if (i < 0) {
            Sfx.navigate()
            searchRow.forceActiveFocus()
        } else if (i < rowRepeater.count) {
            Sfx.navigate()
            rowRepeater.itemAt(i).forceActiveFocus()
        }
    }

    // The section sets its controller filter and leaves the whole catalogue behind it; the view by system touches neither.
    Component.onCompleted: {
        if (page.bySystem) {
            page.rebuildSystem()
            return
        }
        Store.controllerFilter = "gamepad"
        rebuildRows()
    }
    Component.onDestruction: {
        if (page.bySystem)
            return          // the section's filter and search are not this view's
        Store.search("")
        Store.controllerFilter = "any"
    }

    Connections {
        target: Store
        enabled: !page.bySystem
        function onResultsChanged() { page.rebuildRows(); Qt.callLater(page.settleFocus) }
        // After Back from a search: the rows are rebuilt (resultsChanged comes first), so focus the first
        // one now rather than on a guessed callLater order (lead-21: Linux CI lost it to another callLater).
        function onSearchFinished(query) {
            if (page.focusOnRows && query === "" && !page.searching) {
                page.focusOnRows = false
                page.contentWanted = true
                page.settleFocus()
            }
        }
        function onInstalledChanged() { page.rebuildRows(); Qt.callLater(page.settleFocus) }
    }
    Connections {
        target: Store
        function onCatalogueChanged() {
            page.catalogueRevision += 1
            if (page.bySystem)
                page.rebuildSystem()
        }
    }

    // A card of the Store: the small cover, the source on its art, and under it the name and one line: an update, else
    // "Installed", else who made it.
    component AppCard: CoverCard {
        id: card

        required property string modelData

        // The record from the Store's index (one lookup, not a scan of the catalogue: T-377), again
        // whenever the catalogue changes (installed flags, details).
        readonly property var app: page.catalogueRevision >= 0 ? Store.app(modelData) : ({})

        objectName: "appCard_" + modelData
        u: page.u
        itemId: modelData
        // A .play app is named by the title of its package (the Library's), as on its page: the Store only knows the id's
        // last part (RUY-1244). Only a play.* id asks AppName, so a card of a real catalogue costs no Library lookup.
        title: (Play.isPlayApp(modelData) ? AppName.of(modelData) : "") || (app.name ?? "")
        detail: app.updateAvailable ? qsTr("Update available") : app.installed ? qsTr("Installed") : (app.developer ?? "")
        detailColor: app.updateAvailable ? Theme.warningText : Theme.textDim
        art: ({ tile: app.tile ?? "", hero: app.hero ?? "", icon: app.icon ?? "" })
        game: (app.categories ?? []).includes("Game")
        focused: ListView.view ? ListView.isCurrentItem && ListView.view.activeFocus
                               : GridView.isCurrentItem && GridView.view.activeFocus
        artContent: Badge {
            objectName: "storeSource"
            solid: true         // its own ground: readable on any picture (04 §5.9 "Pills")
            anchors { left: parent.left; bottom: parent.bottom; margins: Theme.spaceXs * card.u }
            u: card.u
            text: page ? page.sourceText(card.app.source ?? "") : ""
            kind: page ? page.sourceKind(card.app.source ?? "") : "info"
        }
    }

    // One row: a heading and a horizontal list of cards. Its ids come from the page (rebuildRows);
    // `refresh` keeps the list (and its current card) when they did not change.
    component StoreRow: FocusScope {
        id: row

        required property int index
        required property string modelData
        property var ids: []
        // A row below the fold has no cards until it scrolls into view or takes focus (then keeps
        // them): opening the Store builds the cards of the rows on screen only (T-377). Its height
        // and visibility follow `ids`, so the layout does not wait for the cards.
        // Where the Column puts it (the rows above it that have apps), known before the Column lays out;
        // set by the page's updateSlots, only when it moved.
        property real slotY: 0
        // The card the player left this row on, kept while the row has no cards to hold it (not built
        // yet, or emptied for a moment); applied when its model fills.
        property int pendingIndex: -1
        readonly property bool onScreen: page.glowPadV + slotY < flick.contentY + flick.height
        property bool cardsBuilt: false
        // Asked once the change that moved the rows is over: half way through a new layout every row is on screen.
        function buildCards() {
            if (onScreen)
                cardsBuilt = true
        }
        onOnScreenChanged: Qt.callLater(row.buildCards)

        function refresh() {
            const next = page.rowIds[modelData] ?? []
            if (next.join("|") === ids.join("|"))
                return
            const keep = cards.count > 0 ? Math.max(0, cards.currentIndex) : Math.max(0, pendingIndex)
            ids = next
            pendingIndex = keep
            row.applyPendingIndex()
        }

        // The remembered card goes to the list as soon as it has cards (they may come later: a row
        // below the fold builds them when it shows). A list that fills puts its current card on the
        // first one when it lays out, so it is laid out first.
        function applyPendingIndex() {
            if (pendingIndex < 0 || cards.count === 0)
                return
            cards.forceLayout()
            cards.currentIndex = Math.min(pendingIndex, cards.count - 1)
            pendingIndex = -1
        }

        objectName: "storeRow_" + modelData
        width: rowColumn.width
        onActiveFocusChanged: {
            if (activeFocus) {
                cardsBuilt = true
                page.currentRow = row
                page.showRow()
            }
        }
        onSlotYChanged: if (page.currentRow === row) page.showRow()
        visible: ids.length > 0
        height: visible ? page.rowHeight : 0
        Component.onCompleted: {
            refresh()
            Qt.callLater(row.buildCards)        // on screen from the start: no change signal says so
        }

        Text {
            id: rowHeading
            objectName: "storeRowHeading"
            height: page.rowTitleHeight
            verticalAlignment: Text.AlignVCenter
            textFormat: Text.PlainText
            text: page.rowTitle(row.modelData)
            color: Theme.text
            font.pixelSize: Theme.typeHeadline * page.u
            font.weight: Theme.weightDemiBold
        }

        ListView {
            id: cards
            objectName: "storeCards_" + row.modelData
            Accessible.role: Accessible.List
            Accessible.name: currentItem ? currentItem.Accessible.name : page.rowTitle(row.modelData)
            anchors { left: parent.left; right: parent.right }
            y: page.cardsTop
            height: page.cardHeight
            focus: true
            orientation: ListView.Horizontal
            spacing: Theme.cardGap * page.u
            keyNavigationEnabled: true
            highlightMoveDuration: 0
            model: row.cardsBuilt ? row.ids : []
            onCurrentIndexChanged: if (activeFocus) Sfx.navigate()
            onCountChanged: Qt.callLater(row.applyPendingIndex)

            delegate: AppCard { width: page.cardWidth; captionLines: rowRoom.captionLines }

            Keys.onReturnPressed: if (currentIndex >= 0) page.openApp(row.ids[currentIndex])
            Keys.onEnterPressed: if (currentIndex >= 0) page.openApp(row.ids[currentIndex])
            Keys.onUpPressed: page.moveRow(-1)
            Keys.onDownPressed: page.moveRow(1)
        }
    }

    FocusScope {
        id: root
        anchors.fill: parent
        focus: true

        // Back leaves a search first; only then the page.
        Keys.onPressed: event => {
            if (page.searching && BackKey.isBackOrBackspace(event.key)) {
                Sfx.back()
                page.endSearch()
                event.accepted = true
            }
        }

        FocusScope {
            id: toolbar
            objectName: "storeToolbar"
            visible: !page.bySystem
            opacity: page.headOpacity
            width: parent.width
            height: page.bySystem ? 0 : Theme.rowHeight * page.u      // not `visible`: that follows the page's
            // Search, Show all apps and Install from USB share the width (two when the last is not offered).
            readonly property real gap: 2 * Theme.spaceS * page.u
            readonly property int cells: PlayCopy.installFromUsbAllowed ? 3 : 2
            readonly property real cellWidth: (width - (cells - 1) * gap) / cells

            SettingRow {
                id: searchRow
                objectName: "storeSearch"
                kind: "page"
                width: toolbar.cellWidth
                u: page.u
                label: qsTr("Search")
                value: page.query
                onActivated: searchEntry.open(qsTr("Search the Store"), page.query, {})
                Keys.onRightPressed: { Sfx.navigate(); showAll.forceActiveFocus() }
                Keys.onDownPressed: { Sfx.navigate(); page.focusContent() }
            }

            ToggleRow {
                id: showAll
                objectName: "storeShowAll"
                x: toolbar.cellWidth + toolbar.gap
                width: toolbar.cellWidth
                u: page.u
                label: qsTr("Show all apps")
                checked: Store.controllerFilter === "any"
                onToggled: checked => Store.controllerFilter = checked ? "any" : "gamepad"
                Keys.onLeftPressed: { Sfx.navigate(); searchRow.forceActiveFocus() }
                Keys.onRightPressed: if (usbRow.visible) { Sfx.navigate(); usbRow.forceActiveFocus() }
                Keys.onDownPressed: { Sfx.navigate(); page.focusContent() }
            }

            // Install from USB (RUY-98): the .play packages on the plugged-in drives.
            SettingRow {
                id: usbRow
                objectName: "storeInstallUsb"
                visible: PlayCopy.installFromUsbAllowed
                kind: "page"
                x: 2 * (toolbar.cellWidth + toolbar.gap)
                width: toolbar.cellWidth
                u: page.u
                label: qsTr("Install from USB")
                onActivated: page.openRequested("installSources", ({}))
                Keys.onLeftPressed: { Sfx.navigate(); showAll.forceActiveFocus() }
                Keys.onDownPressed: { Sfx.navigate(); page.focusContent() }
            }
        }

        // The rows. Where a whole row does not fit under the toolbar they rise over it, and over the title, while the player
        // is in them: a row then starts `spaceS` under the top bar.
        FocusScope {
            id: rowsPlace
            visible: !page.searching && !page.bySystem
            anchors {
                left: parent.left; right: parent.right
                top: toolbar.bottom; topMargin: Theme.spaceM * page.u
                bottom: parent.bottom
            }

            CoverRoom {
                id: rowRoom
                u: page.u
                cardSize: "small"
                restRoom: rowsPlace.height - Theme.spaceXxl * page.u - page.cardsTop
                rise: Math.max(0, page.headRoom + rowsPlace.y - Theme.spaceS * page.u)
                known: rowsPlace.height > 0
                active: rowsPlace.activeFocus
                keep: page.covered
                live: rowsPlace.visible && rowsPlace.Window.activeFocusItem !== null
            }

            Flickable {
                id: flick
                objectName: "storeRows"
                x: -page.glowPad
                y: -page.glowPadV - rowRoom.risen * rowRoom.rise
                width: rowsPlace.width + 2 * page.glowPad
                height: rowsPlace.height + 2 * page.glowPadV + rowRoom.risen * rowRoom.rise
                contentWidth: width
                contentHeight: rowColumn.height + height      // so the last row can rest at the top too
                contentY: page.rowsAbove * page.rowHeight
                clip: true
                interactive: false
                Behavior on contentY { NumberAnimation { duration: Theme.focusMs; easing.type: Easing.OutCubic } }

                Column {
                    id: rowColumn
                    x: page.glowPad
                    y: page.glowPadV
                    width: rowsPlace.width

                    Repeater {
                        id: rowRepeater
                        model: page.bySystem ? [] : page.rowKeys

                        delegate: StoreRow { }
                    }
                }
            }
        }

        Item {
            id: resultsPlace
            visible: page.searching || page.bySystem
            anchors.fill: rowsPlace

            CoverGrid {
                id: resultsGrid
                objectName: "storeResults"
                Accessible.role: Accessible.List
                Accessible.name: currentItem ? currentItem.Accessible.name : page.bySystem ? page.title : qsTr("Search results")
                // The view by system opens with its first card focused (Shell focuses the page, the page its grid).
                focus: page.bySystem
                u: page.u
                cardSize: "small"
                topPad: Theme.spaceS
                headRoom: page.headRoom + rowsPlace.y
                keepRaised: page.covered
                // Only while searching: hidden behind the rows, it would build a screen of cards for nothing (T-377).
                model: page.searching || page.bySystem ? page.gridIds : []
                onCurrentIndexChanged: if (activeFocus) Sfx.navigate()

                delegate: AppCard {
                    width: resultsGrid.itemWidth * page.u
                    captionLines: resultsGrid.captionLines
                    opacity: resultsGrid.opacityOf(y, height, GridView.isCurrentItem)
                    pillOffered: !resultsGrid.peeks(y, height, GridView.isCurrentItem)
                    Behavior on opacity { NumberAnimation { duration: Theme.focusMs } }
                }

                Keys.onReturnPressed: if (currentIndex >= 0) page.openApp(page.gridIds[currentIndex])
                Keys.onEnterPressed: if (currentIndex >= 0) page.openApp(page.gridIds[currentIndex])
                Keys.onUpPressed: event => {
                    if (currentIndex >= columns) {
                        moveCurrentIndexUp()
                    } else if (page.bySystem) {
                        event.accepted = false      // no toolbar above: the page's Up
                    } else {
                        Sfx.navigate()
                        searchRow.forceActiveFocus()
                    }
                }
            }
        }

        // The empty state of the grid: "Loading…" before the first read of the catalogue ended (the view by system only),
        // then the line for no app.
        Text {
            objectName: "storeMessage"
            visible: (page.searching || page.bySystem) && page.gridIds.length === 0
            anchors { horizontalCenter: parent.horizontalCenter; top: toolbar.bottom; topMargin: Theme.spaceXxl * page.u }
            textFormat: Text.PlainText
            text: page.loading ? qsTr("Loading…")
                : page.bySystem ? qsTr("No apps for %1 yet.").arg(page.systemName) : qsTr("No apps found for \"%1\"").arg(page.query)
            color: Theme.text
            font.pixelSize: Theme.typeBody * page.u
        }
    }

    TextEntry {
        id: searchEntry
        objectName: "storeSearchEntry"
        parent: page.overlay
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        u: page.u
        onAccepted: text => page.beginSearch(text.trim())
    }
}
