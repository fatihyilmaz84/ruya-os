pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit

// The Systems tab (04 §5.6 "Systems", RUY-1409, RM-1): a grid of system tiles, 400 x 260 u, `spaceL` apart, 4 columns
// from the content area's left, rows at y 258 and 554 at 1080p, the third row peeking at `peekOpacity` (RomGrid). A tile
// holds the system's name and its game count (the count only: no badge, no app name, ADR-048 A12.1.7), and the tint of
// its id with the name's first letter until the kit binds the door's art (`OpenArt`, A11.10; RUY-1800).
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
// A on a tile opens the system over this page (`pushRequested("system", ...)`); Back does nothing here (a tab root).
// Back from the system lands on the tile it was opened from: the page keeps its cursor while it lies under the other.
RomPage {
    id: page

    title: qsTr("Systems")
    readyHints: [{ action: "accept", text: qsTr("Open") }]
    condition: library.problem !== "" ? library.problem : (library.empty ? "empty" : "ready")
    firstStop: grid

    // The rows the library asks for, in its order: every role every time (a ListModel takes its roles from what it is
    // given). None while the library holds no game: that is the first run's panel, not a grid of zeros.
    function tiles() {
        return library.empty ? [] : library.systems.map(s => ({ systemId: s.id, name: s.name, count: s.entries }))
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
            // A system with no game is dimmed at rest; the peek cue dims a row further only when it is the lesser of the two.
            readonly property real restOpacity: tile.count === 0 && !tile.focused ? Theme.disabledOpacity : 1
            opacity: Math.min(tile.restOpacity, grid.peeks(tile.y, tile.height, GridView.isCurrentItem) ? Theme.peekOpacity : 1)
            Behavior on opacity { NumberAnimation { duration: Theme.focusMs } }
        }
    }
}
