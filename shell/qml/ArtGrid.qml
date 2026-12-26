pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The grid of cover cards of the Games and Apps pages (spec 02 §1, 04 §5.2, §5.9, §5.13): 2:3 covers in the page's
// `cardSize`, as many columns as fit the place (6 medium ones at 1080p), from the left edge, cards `cardGap` apart.
// One home for the column rule, the glow room, the Accept-on-release / hold-for-Options keys and the state of a card, so a
// page only says which ids it lists, where the grid sits and what Up from its top row does.
//
// The size and room of the cards are the kit's `CoverGrid`, the columns, the glow room and the scroll by whole rows (with
// the peek cue) its base `RowGrid`, which the ROM Manager uses too; this file adds what the shell's pages need: the ids, the
// keys and the state of a card.
//
// Accept is the Shell's to answer (`acceptItem`, Shell.acceptItem: it starts, comes back or opens its game page). A long
// Accept, or the Menu key, asks for the item's Options menu (`optionsRequested`).
CoverGrid {
    id: grid

    // Ids of the items to show. The grid follows a change of the list (`sync`): the cards of the items that stay are kept.
    property var ids: []
    property bool entered: false            // the player has been in the grid: the cursor follows its item from then on
    // The page's surface name for the Options menu ("games", "apps"), and the prefix of its cards' object names.
    property string surface
    property string cardPrefix: "gameCard_"
    // The name a screen reader says while no card is current.
    property string heading
    // The ids whose Options menu is open (Page.optionsOpenFor) and the Shell's function that lists an item's rows
    // (Page.optionRows): the card keeps its lift while its menu is open, and the hint bar offers Options.
    property string optionsOpenFor
    property var optionRows: null
    // The Shell's function (itemId) -> "running" | "closing" | "" (Page.itemRunState): the card's pill.
    property var runState: null
    // The Shell's function (itemId) that does what Accept does (Page.acceptItem); true: the card pulses.
    property var acceptItem: null

    readonly property real cardWidth: itemWidth * u
    readonly property real cardHeight: itemHeight * u

    // The item under the cursor has an Options menu with at least one row: the hint bar offers Options (02 §1.7) and its card
    // shows the options mark. An item with an empty menu gets neither; its Menu key still opens the empty menu.
    readonly property bool optionsOffered: activeFocus && currentIndex >= 0 && optionRows !== null
        && optionRows(surface, ids[currentIndex] ?? "").length > 0
    // The item under the cursor is running (the hint bar says Resume instead of Open).
    readonly property bool currentRunning: activeFocus && currentIndex >= 0 && runState !== null
        && runState(ids[currentIndex] ?? "") === "running"

    // The focused card's name for the line over the hint bar. While its drive is away the drive comes first: the card has no
    // room for that line at a large UI size, and the name's end, which tells two versions apart, stays the end.
    readonly property string focusedLine: {
        const drive = focusedName !== "" ? (currentItem as CoverCard)?.detail ?? "" : ""
        return drive !== "" ? drive + " · " + focusedName : focusedName
    }

    signal optionsRequested(string id, Item anchor)
    // Up from the top row.
    signal topReached()

    function openOptions() {
        forceLayout()
        if (currentIndex >= 0 && currentItem)
            optionsRequested(ids[currentIndex], currentItem)
    }

    function acceptCurrent() {
        if (currentIndex < 0)
            return
        const card = currentItem as CardBase
        Sfx.select()
        if (acceptItem && acceptItem(ids[currentIndex]))
            card?.pulse()
    }

    // The cursor follows its item to a new place, and with it the open Options menu; when its item left, the next card takes
    // over, else the last one. Before the player has been in the grid it stays at the first place: what arrives in front
    // (the Steam games just after the sign-in) is what the page shows first.
    function sync() {
        const itemAt = index => index >= 0 && index < cards.count ? cards.get(index).itemId : ""
        const before = itemAt(currentIndex)
        const first = !entered && currentIndex <= 0
        changeList(() => {
            cards.sync(ids)
            if (count > 0 && (first || currentIndex < 0))
                currentIndex = 0
        })
        if (itemAt(currentIndex) !== before)
            hold.cancel()
    }
    // The player asked for another list (a filter): it starts at its top, on its first item, whatever the cursor was on.
    function startOver() {
        currentIndex = count > 0 ? 0 : -1
        entered = false
    }
    onIdsChanged: sync()
    Component.onCompleted: sync()

    IdModel { id: cards }

    Accessible.role: Accessible.List
    Accessible.name: currentItem ? currentItem.Accessible.name : heading
    focus: true
    topPad: Theme.spaceS
    model: cards
    onCurrentIndexChanged: {
        if (listChanging)
            return                          // the list moved, not the player
        hold.cancel()
        if (activeFocus)
            Sfx.navigate()
    }

    // A card shows the grid's state and the item's (`LibraryCardState`), the title alone (RUY-1870: a ROM game's system is on
    // the game page and in the filters) but for a game whose drive is away: the line under it names the drive (RUY-2330). A card not whole in the clear zone (cut by the clip above or
    // reaching into the shade's fade below) is drawn at `peekOpacity`, the scroll cue; the focused card never is: the grid
    // scrolls it into the clear zone.
    delegate: CoverCard {
        id: card

        required itemId
        readonly property LibraryCardState item: LibraryCardState { itemId: card.itemId; runState: grid.runState }

        objectName: grid.cardPrefix + itemId
        u: grid.u
        width: grid.cardWidth
        captionLines: grid.captionLines
        facts: item
        detail: item.driveLine
        focused: GridView.isCurrentItem && GridView.view.activeFocus
        anchored: GridView.isCurrentItem && grid.optionsOpenFor === itemId
        optionsOffered: grid.optionsOffered
        holdShown: GridView.isCurrentItem && hold.ringShown
        holdProgress: hold.ringProgress
        opacity: grid.opacityOf(y, height, GridView.isCurrentItem)
        pillOffered: !grid.peeks(y, height, GridView.isCurrentItem)
        Behavior on opacity { NumberAnimation { duration: Theme.focusMs } }
    }

    onActiveFocusChanged: {
        if (activeFocus)
            entered = true
        else
            hold.cancel()
    }
    // Accept acts on release and a long press opens the Options menu (02 §1.7); Menu opens it at once.
    Keys.onPressed: event => {
        if (hold.press(event)) {
            event.accepted = true
        } else if (event.key === Qt.Key_Menu) {
            if (!event.isAutoRepeat)
                grid.openOptions()
            event.accepted = true
        }
    }
    Keys.onReleased: event => {
        if (hold.release(event))
            event.accepted = true
    }
    Keys.onUpPressed: {
        if (currentIndex < columns)
            grid.topReached()
        else
            moveCurrentIndexUp()
    }

    AcceptHold {
        id: hold
        objectName: grid.objectName.replace("Grid", "Hold")
        onTapped: grid.acceptCurrent()
        onLongPressed: grid.openOptions()
    }
}
