pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit

// The Systems tab (04 §5.6 "Systems", RUY-1409, RM-1): a grid of system tiles, 400 x 260 u, `spaceL` apart, 4 columns
// from the content area's left, rows at y 258 and 554 at 1080p, the third row peeking at `peekOpacity` (RomGrid). A tile
// holds the system's name and its game count (the count only: no badge, no app name, ADR-048 A12.1.7), and the tint of
// its id with the name's first letter until the kit binds the door's art (`OpenArt`, A11.10; RUY-1800).
//
// The tiles are `library.systems` (the systems that hold at least one game, by entries descending, then name): the page
// never asks the door itself. They follow the list when EntriesChanged made the library read again: a tile whose
// count goes from 0 to n appears, one that goes to 0 leaves, a tile that moves up or down takes its focus with it, and
// the focused tile that leaves hands the focus to the next tile, else the previous. When no game is left the page is the
// first run's panel (the library's `empty`, RomPage) and the panel's button takes the focus.
//
// A on a tile opens the system over this page (`pushRequested("system", ...)`); Back does nothing here (a tab root).
// Back from the system lands on the tile it was opened from: the page keeps its cursor while it lies under the other.
RomPage {
    id: page

    title: qsTr("Systems")
    readyHints: [{ action: "accept", text: qsTr("Open") }]
    condition: library.problem !== "" ? library.problem : (library.empty ? "empty" : "ready")
    firstStop: grid

    // The rows the library asks for, in its order: every role every time (a ListModel takes its roles from what it is
    // given).
    function tiles() {
        return library.systems.map(s => ({ systemId: s.id, name: s.name, count: s.entries }))
    }

    function sync() {
        grid.apply(tiles(), "systemId")
    }

    Component.onCompleted: sync()

    Connections {
        target: page.library

        function onSystemsChanged() {
            page.sync()
        }
    }

    RomGrid {
        id: grid
        objectName: "systemsGrid"
        u: page.u
        itemWidth: Theme.tileWidth
        itemHeight: Theme.tileHeight
        gap: Theme.spaceL
        onTopReached: page.leaveRequested()
        onActivated: index => {
            const row = grid.items.get(index)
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
            opacity: grid.peeks(tile.y, tile.height, GridView.isCurrentItem) ? Theme.peekOpacity : 1
            Behavior on opacity { NumberAnimation { duration: Theme.focusMs } }
        }
    }
}
