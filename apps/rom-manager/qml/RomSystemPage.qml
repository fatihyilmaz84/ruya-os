pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit
import RuyaPlatform

// One system, pushed over the Systems tab (04 §5.6 "One system", §5.13, RUY-1409, RM-1): the grid of its games, Medium cover
// cards (264 x 396 u and the caption) `cardGap` apart, 6 columns from the left safe edge (x 96 at 1080p; 04 §5.2 "Left edge"),
// from y 274, whole rows, the next row peeking (RomGrid). Where a whole card does not fit under the title (a large UI size),
// the title gives way while the focus is in the grid (CoverGrid). The frame creates it with `systemId` and `title` (the
// system's name). A card is a CoverCard: its picture is the entry's box art (RomsManage.artUrl, RUY-1800: the kit asks the
// door in batches, for the cards that exist), else the tint of the entry's id with the title's first letter; the title, and
// under it "2 discs" for a set (the record's `discs`; the page is titled with the system, so a card does not repeat it, and
// a one-disc game has no second line); a pill says Unavailable (a set with a member on a drive that is away) or, if that
// does not hold, Not identified. A set is one card.
//
// The games are RomEntries: ListEntries by system, pages of 500, read again when EntriesChanged says the collection
// changed. The grid keeps its rows by entry id (RomGrid.apply), so the focus stays on its card through every change; when
// the focused card goes the next one takes it, else the previous one; when the last game goes the page asks the frame
// to take it away (`popRequested`) and the frame lands on the Systems tab. A system that holds no game from the start (the
// tab lists every system, RUY-1890) is the page's empty state instead (the first run's panel with its own sentence; the
// Import button takes the focus, and the games that arrive bring the grid). Within one row of the last card the next
// page is read.
//
// A opens the game over this page (`pushRequested("game", ...)`); until the first answer (`entries.loaded`) the grid has no
// card, the hint bar has no A, and the first answer brings it; Back (the frame's) returns to the Systems tab with the
// system's tile focused. ListEntries failing is this page's failed state ("ROM Manager can't load these games.", the
// status word, Try again, which reads the library and the games again); the door refusing the profile mid-session is the
// not-allowed state.
RomPage {
    id: page

    property string systemId
    // The games the grid shows (the page's tests read the open call).
    readonly property RomEntries games: entries

    // A has a card to open only once the first answer has come (before it the grid is empty).
    readyHints: entries.loaded ? [{ action: "accept", text: qsTr("Details") }] : []
    // A system that holds no game is "empty" (the tab lists every system, RUY-1890): the first run's panel with the system's own
    // sentence, its Import button and the focus on it.
    condition: library.problem !== "" ? library.problem : (entries.problem !== "" ? entries.problem : (entries.loaded && entries.list.length === 0 ? "empty" : "ready"))
    firstStop: grid
    reading: entries.call !== 0
    headOpacity: ready ? grid.headOpacity : 1
    focusedName: grid.activeFocus && grid.currentItem ? (grid.currentItem as GameCard)?.fullName ?? "" : ""
    stateTexts: ({
        empty: {
            sentence: qsTr("No games in this system yet. Plug in a USB drive with your game files to add them.")
        },
        failed: {
            sentence: qsTr("ROM Manager can't load these games."),
            detail: qsTr("Details: %1").arg(entries.problem !== "" ? entries.status : library.status)
        }
    })

    // The rows the games ask for, in the door's order: every role every time (a ListModel takes its roles from what it
    // is given). The cover's URL is asked for at each reading: it changes only when there is another cover to ask for.
    function cards() {
        return entries.list.map(e => ({ entryId: e.id, title: e.title, region: e.region ?? "", discs: e.discs, available: e.available,
                                        identified: e.identified, cover: RomsManage.artUrl(e.id, e.art) }))
    }

    // A page that had games and has none left asks the frame to take it away; one that opens on a system with none (the
    // tab lists them) is the empty state and stays.
    function sync() {
        const had = grid.items.count > 0
        grid.apply(cards(), "entryId")
        if (entries.loaded && entries.list.length === 0) {
            if (had)
                popRequested()
        } else {
            grid.checkEnd()
        }
    }

    onRetried: entries.reload()
    // Back from a game: its page has read the entry again, so a cover that could not be had here may have come there.
    onVisibleChanged: {
        if (visible)
            grid.apply(cards(), "entryId")
    }

    RomEntries {
        id: entries
        systemId: page.systemId
        onListChanged: page.sync()
    }

    component GameCard: CoverCard {
        property string region: ""
        // A title from the database names its region in brackets; one the player gave may not.
        readonly property string fullName: region === "" || words((title.match(/[(\[][^)\]]*/g) ?? []).join(" ")).includes(words(region))
            ? title : title + " (" + region + ")"
        spokenTitle: fullName

        // `text` as lower case words with one space around each.
        function words(text) {
            return " " + text.toLowerCase().split(/[\s,()\[\]]+/).filter(w => w !== "").join(" ") + " "
        }
    }

    RomGrid {
        id: grid
        objectName: "entriesGrid"
        u: page.u
        topPad: Theme.spaceS
        headRoom: page.headRoom
        onTopReached: page.leaveRequested()
        onEndNear: entries.loadMore()
        onActivated: index => {
            const row = grid.items.get(index)
            page.pushRequested("game", { entryId: row.entryId, title: row.title })
        }

        delegate: GameCard {
            id: card

            required property var model

            objectName: "entryCard_" + card.model.entryId
            u: grid.u
            width: grid.itemWidth * grid.u
            captionLines: grid.captionLines
            itemId: card.model.entryId
            title: card.model.title
            region: card.model.region
            game: true
            art: ({ cover: card.model.cover })
            detail: card.model.discs > 1 ? qsTr("%n disc(s)", "A game card's second line: how many discs the set has", card.model.discs) : ""
            unavailable: !card.model.available
            unidentified: !card.model.identified
            pillOffered: !grid.peeks(card.y, card.height, GridView.isCurrentItem)
            focused: GridView.isCurrentItem && GridView.view.activeFocus
            opacity: grid.opacityOf(card.y, card.height, GridView.isCurrentItem)
            Behavior on opacity { NumberAnimation { duration: Theme.focusMs } }
        }
    }
}
