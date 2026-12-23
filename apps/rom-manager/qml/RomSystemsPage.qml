pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit
import RuyaPlatform

// The Systems tab (04 §5.6 "Systems", RUY-1409, RM-1): a grid of system tiles, 400 x 260 u, `spaceL` apart, 4 columns
// from the content area's left, rows at y 258 and 554 at 1080p, the third row peeking at `peekOpacity` (RomGrid). A tile
// holds the system's name and its game count (the count only: no badge, no app name, ADR-048 A12.1.7), and the tint of
// its id with the name's first letter (a system has no art of its own).
//
// The tiles are `library.systems`, every system the door lists (by entries descending, then name, so the systems that hold
// no game come last): the page never asks the door itself. A system with no game is a tile like the others, "0 games", dimmed
// at rest (`disabledOpacity`; it takes full strength while it has the focus, as a dimmed button does) and focusable, and A opens
// its page, which says it holds no game (RomSystemPage); so a player sees that a system is known (RUY-1890). The tiles follow
// the list when EntriesChanged made the library read again: a tile whose count changes is dimmed or lit in place, one
// that moves up or down takes its focus with it (no tile leaves: the focus stays on its tile by id). When no game is left at
// all the page is the first run's panel (the library's `empty`, RomPage), not a grid of zeros, and the panel's button takes
// the focus.
//
// Over the tiles, only while there are files that need a system (`settings.needsSystem`, ListLocations' own count, read when the
// tab shows and on EntriesChanged), stands the row that opens their page (`pushRequested("needs", ...)`, RUY-1872), 900 x 112 u;
// the tiles then start 136 u lower. The focus still starts on the first tile: Up reaches the row, Up again the tab pill. With no
// games but such files the row stands over the first run's panel and takes the focus. While the row shows, the tiles may rise
// over it and the title where there is little room, as one system's games do over theirs. Back from that page lands on the row,
// or, when the page closed because no file is left, on the tile of the system it filed them under (`library.landing`).
//
// A on a tile opens the system over this page (`pushRequested("system", ...)`); Back does nothing here (a tab root).
// Back from the system lands on the tile it was opened from: the page keeps its cursor while it lies under the other.
RomPage {
    id: page

    required property RomSettings settings

    title: qsTr("Systems")
    readyHints: [{ action: "accept", text: qsTr("Open") }]
    condition: library.problem !== "" ? library.problem : (library.empty ? "empty" : "ready")
    firstStop: fromRow && needsRow.visible ? needsRow : grid
    headStop: needsRow.visible ? needsRow : null
    panelTop: gridPlace.y
    headOpacity: ready && needsRow.visible ? grid.headOpacity : 1

    // The page of the files that need a system was opened last: Back from it lands on its row.
    property bool fromRow: false

    // The rows the library asks for, in its order: every role every time (a ListModel takes its roles from what it is
    // given). None while the library holds no game: that is the first run's panel, not a grid of zeros.
    function tiles() {
        return library.empty ? [] : library.systems.map(s => ({ systemId: s.id, name: s.name, count: s.entries }))
    }

    function sync() {
        grid.apply(tiles(), "systemId")
        land()
    }

    // No file is left that needs a system: the cursor goes to the tile of the system they went to, else the first one.
    function land() {
        if (library.landing === null || grid.count === 0)
            return
        fromRow = false
        grid.currentIndex = Math.max(0, grid.indexOfKey("systemId", library.landing))
        library.landing = null
    }

    function openNeeds() {
        fromRow = true
        pushRequested("needs", {})
    }

    Component.onCompleted: {
        sync()
        settings.readStorage()
    }
    onVisibleChanged: {
        if (!visible)
            return
        if (library.landing !== null)
            fromRow = false
        land()
        settings.readStorage()
    }

    Connections {
        target: RomsManage

        function onEntriesChanged() {
            page.settings.readStorage()
        }
        function onLocationsChanged() {
            page.settings.readStorage()
        }
    }

    Connections {
        target: page.library

        function onSystemsChanged() {
            page.sync()
        }
    }

    SettingRow {
        id: needsRow
        objectName: "needsRow"
        // Over the state panel too: it is the page's, not its content's.
        parent: page
        visible: page.settings.needsSystem > 0 && (page.condition === "ready" || page.condition === "empty")
        enabled: visible            // a hidden item would keep the focus
        width: Math.min(900 * page.u, parent.width)          // token-ok: component-local, 04 §5.6 "Files that need a system"
        height: 112 * page.u            // token-ok: a row with a second line, 04 §5 "Setting rows"
        cornerRadius: Theme.rowHeight * page.u / 2
        opacity: page.headOpacity
        u: page.u
        kind: "page"
        iconName: "info"
        label: qsTr("%Ln file(s) need a system", "The row over the systems", page.settings.needsSystem)
        detail: page.settings.needsSystem === 1 ? qsTr("Choose its system so you can play it.") : qsTr("Choose their system so you can play them.")
        onActivated: page.openNeeds()
        // It came over the first run's panel (its count answers after the systems): it is the first stop there. It went: the
        // frame gives the focus back to the page.
        onVisibleChanged: {
            if (visible && !page.ready && page.activeFocus)
                forceActiveFocus()
            else if (!visible)
                page.focusStopChanged()
        }
        Keys.onDownPressed: {
            if (!page.ready) {
                page.focusPanel()
            } else if (grid.count > 0) {
                Sfx.navigate()
                grid.forceActiveFocus()
            }
        }
    }

    Item {
        id: gridPlace
        anchors.fill: parent
        anchors.topMargin: needsRow.visible ? needsRow.height + Theme.spaceM * page.u : 0

        RomGrid {
            id: grid
            objectName: "systemsGrid"
            u: page.u
            itemWidth: Theme.tileWidth
            itemHeight: Theme.tileHeight
            gap: Theme.spaceL
            headRoom: needsRow.visible ? page.headRoom + gridPlace.y : 0
            onTopReached: {
                if (!needsRow.visible) {
                    page.leaveRequested()
                    return
                }
                Sfx.navigate()
                needsRow.forceActiveFocus()
            }
            onActivated: index => {
                const row = grid.items.get(index)
                page.fromRow = false
                page.pushRequested("system", { systemId: row.systemId, title: row.name })
            }

            delegate: SystemTile {
                id: tile

                required property var model

                systemId: tile.model.systemId
                name: tile.model.name
                count: tile.model.count
                objectName: "systemTile_" + tile.model.systemId
                u: grid.u
                focused: GridView.isCurrentItem && GridView.view.activeFocus
                // A system with no game has its art dimmed at rest; its name and count stay readable. The peek cue dims the
                // whole tile.
                artOpacity: tile.count === 0 && !tile.focused ? Theme.disabledOpacity : 1
                opacity: grid.opacityOf(tile.y, tile.height, GridView.isCurrentItem)
                Behavior on artOpacity { NumberAnimation { duration: Theme.focusMs } }
                Behavior on opacity { NumberAnimation { duration: Theme.focusMs } }
            }
        }
    }
}
