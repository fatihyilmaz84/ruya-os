pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The grid of hero-size art cards of the Games and Apps pages (spec 02 §1, 04 §5 "Art card, hero", §5.6): as many
// columns as fit the place (`placeWidth`; 4 at 1080p), the leftover width split left and right, cards `cardGap` apart.
// One home for the column rule, the glow room, the Accept-on-release / hold-for-Options keys, the launch rule and the
// state of a card, so a page only says which ids it lists, where the grid sits and what Up from its top row does.
//
// The columns, the glow room and the scroll by whole rows (with the peek cue) are the kit's `RowGrid`, which the ROM
// Manager's grids use too; this file adds what the shell's pages need: the ids, the keys, the launch rule and the state of
// a card.
//
// Accept starts the item (Library.launch; the shell shows the launch splash and starts it, T-147, or resumes a running
// one); an item with no launch path through Session1 (a Steam game), or a port that still needs the player's copy
// (PortCopy, RUY-1986), has no Play, so Accept asks for its details (`detailsRequested`). A long Accept, or the Menu key, asks for the item's Options menu (`optionsRequested`).
RowGrid {
    id: grid

    // Ids of the items to show; a list of ids keeps the grid from rebuilding on unrelated changes.
    property var ids: []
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
    // An app draws its own icon on the tint when it has no picture (04 §5.6); a game keeps the letter.
    property bool iconFallback: false

    readonly property real cardWidth: itemWidth * u
    readonly property real cardHeight: itemHeight * u

    // The item under the cursor has an Options menu with at least one row: the hint bar offers Options (02 §1.7). An
    // item with an empty menu gets no Options hint; its Menu key still opens the empty menu.
    readonly property bool optionsOffered: activeFocus && currentIndex >= 0 && optionRows !== null
        && optionRows(surface, ids[currentIndex] ?? "").length > 0
    // The item under the cursor is running (the hint bar says Resume instead of Open).
    readonly property bool currentRunning: activeFocus && currentIndex >= 0 && runState !== null
        && runState(ids[currentIndex] ?? "") === "running"

    signal detailsRequested(string id)
    signal optionsRequested(string id, Item anchor)
    // Up from the top row.
    signal topReached()

    function indexOfItem(id) {
        return ids.indexOf(id)
    }

    function launch(id) {
        Sfx.select()
        if (!PortCopy.canPlay(id))
            grid.detailsRequested(id)
        else
            Library.launch(id)
    }

    function openOptions() {
        forceLayout()
        if (currentIndex >= 0 && currentItem)
            optionsRequested(ids[currentIndex], currentItem)
    }

    function acceptCurrent() {
        if (currentIndex < 0)
            return
        (currentItem as ArtCard)?.pulse()
        launch(ids[currentIndex])
    }

    // An item left the list (an uninstall, RUY-499): the cursor goes to the card now at its place, else the last.
    function focusNear(index) {
        currentIndex = Math.max(0, Math.min(index, count - 1))
        forceActiveFocus()
    }

    Accessible.role: Accessible.List
    Accessible.name: currentItem ? currentItem.Accessible.name : heading
    focus: true
    topPad: Theme.spaceS
    model: ids
    onCurrentIndexChanged: {
        hold.cancel()
        if (activeFocus)
            Sfx.navigate()
    }

    delegate: ArtCard {
        id: card

        required property int index
        required property string modelData
        readonly property var entry: Library.item(modelData)
        readonly property string runStateNow: grid.runState ? grid.runState(modelData) : ""
        // Not whole in the clear zone (cut by the clip above or reaching into the shade's fade below): the row beyond the
        // whole ones (the scroll cue). The focused card never is: the grid scrolls it into the clear zone.
        readonly property bool peek: grid.peeks(y, height, GridView.isCurrentItem)

        objectName: grid.cardPrefix + modelData
        u: grid.u
        width: grid.cardWidth
        itemId: modelData
        title: entry.title ?? ""
        picture: ArtRoles.tile(entry.art)
        icon: grid.iconFallback ? (entry.art?.icon ?? "") : ""
        focused: GridView.isCurrentItem && GridView.view.activeFocus
        anchored: GridView.isCurrentItem && grid.optionsOpenFor === modelData
        holdShown: GridView.isCurrentItem && hold.ringShown
        holdProgress: hold.ringProgress
        running: runStateNow === "running"
        closing: runStateNow === "closing"
        // A ROM game (RUY-144): the title alone, as every game's card (RUY-1870: its system is on the game page and in
        // the filters); the pill while its files are absent.
        unavailable: InstallationText.unavailable(entry) || PortCopy.copyAbsent(modelData)
        needsCopy: PortCopy.needsCopy(modelData)
        opacity: peek ? Theme.peekOpacity : 1
        Behavior on opacity { NumberAnimation { duration: Theme.focusMs } }
    }

    onActiveFocusChanged: if (!activeFocus) hold.cancel()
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
