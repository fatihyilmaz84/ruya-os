pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The grid of hero-size art cards of the Games and Apps pages (spec 02 §1, 04 §5 "Art card, hero", §5.6): as many
// columns as fit the place (`placeWidth`; 4 at 1080p), the leftover width split left and right, cards `cardGap` apart.
// One home for the column rule, the glow room, the Accept-on-release / hold-for-Options keys, the launch rule and the
// state of a card, so a page only says which ids it lists, where the grid sits and what Up from its top row does.
//
// The grid is `glowPad` larger than its place on every side, so the glow of a card at an edge is not cut off (04 §3.8).
// Above and below the free gap is only `spaceM` (the filter row, the hint bar): the grid extends that far and no more,
// so no card is drawn over the hint bar; the glow is clipped there. The grid scrolls by whole rows, just far enough that
// the focused card lies above the Shell's hint shade (`clearBottom`, RUY-1336); a card that is not whole in that clear
// zone, the row that lies beyond the first or last whole row, is drawn at `peekOpacity` (the scroll cue of the
// Settings pane), never the focused one.
//
// Accept starts the item (Library.launch; the shell shows the launch splash and starts it, T-147, or resumes a running
// one); an item with no launch path through Session1 (a Steam game) has no Play, so Accept asks for its details
// (`detailsRequested`). A long Accept, or the Menu key, asks for the item's Options menu (`optionsRequested`).
GridView {
    id: grid

    property real u: 1
    // The width of the place the grid fills: `columns` is what fits in it.
    property real placeWidth: 0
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

    readonly property real gap: Theme.cardGap * u
    readonly property real cardWidth: Theme.cardWidthHero * u
    readonly property real glowPad: Theme.glowPad * u
    readonly property real glowPadV: Math.min(Theme.glowPad, Theme.spaceM) * u
    readonly property int columns: Math.max(1, Math.floor((placeWidth + gap) / (cardWidth + gap)))
    readonly property real cardHeight: Theme.cardArtHeight(cardWidth)

    // The clear zone (RUY-1336, 04 §5): the Shell's hint shade (`hintShade`) fades the content out over the last
    // `spaceXxl` above the page's content bottom, which lies `glowPadV` above the grid's own bottom. A card the shade
    // reaches is dim and its caption (at the card's foot) would sit in the fade, so the grid scrolls by whole rows until
    // the focused card's foot is above it, and a card the clip or the shade cuts is a peek card.
    readonly property real shadeReach: Theme.spaceXxl * u
    readonly property real clearBottom: height - glowPadV - shadeReach
    // The rows that lie whole in the clear zone, from the top margin down (at least one).
    readonly property int wholeRows: Math.max(1, Math.floor((clearBottom - topMargin - cardHeight) / cellHeight) + 1)
    // Where the first row rests: `contentY` is always this plus a whole number of rows.
    readonly property real restY: originY - topMargin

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
        if (Library.sessionAppId(id) === "")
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

    // Scroll by whole rows so the current card lies whole above the shade's fade and below the top: the view moves
    // only when it must (the row left the clear zone), never to a fraction of a row, and not past the last row.
    function scrollToCurrent() {
        if (currentIndex < 0 || count === 0 || height <= 0)
            return
        const row = Math.floor(currentIndex / columns)
        const lastRow = Math.floor((count - 1) / columns)
        const shown = Math.round((contentY - restY) / cellHeight)
        const lowest = Math.max(0, lastRow - wholeRows + 1)
        const top = row < shown ? row : Math.max(shown, row - wholeRows + 1)
        contentY = restY + Math.max(0, Math.min(top, lowest)) * cellHeight
    }

    // An item left the list (an uninstall, RUY-499): the cursor goes to the card now at its place, else the last.
    function focusNear(index) {
        currentIndex = Math.max(0, Math.min(index, count - 1))
        forceActiveFocus()
    }

    Accessible.role: Accessible.List
    Accessible.name: currentItem ? currentItem.Accessible.name : heading
    width: columns * cellWidth - gap + 2 * glowPad
    clip: true
    focus: true
    leftMargin: glowPad
    topMargin: glowPadV + Theme.spaceS * u
    // The last whole row may rest at the top of the view's last page, so the view can scroll that far.
    bottomMargin: Math.max(0, height - topMargin - wholeRows * cellHeight)
    cellWidth: cardWidth + gap
    cellHeight: cardHeight + gap
    keyNavigationEnabled: true
    highlightMoveDuration: 0
    model: ids
    onCurrentIndexChanged: {
        hold.cancel()
        scrollToCurrent()
        if (activeFocus)
            Sfx.navigate()
    }
    // A change of the list or the room: after the bindings that derive from it (`wholeRows`, `restY`) have settled.
    onCountChanged: Qt.callLater(scrollToCurrent)
    onHeightChanged: Qt.callLater(scrollToCurrent)
    onColumnsChanged: Qt.callLater(scrollToCurrent)

    delegate: ArtCard {
        id: card

        required property int index
        required property string modelData
        readonly property var entry: Library.item(modelData)
        readonly property string runStateNow: grid.runState ? grid.runState(modelData) : ""
        // Not whole in the clear zone (cut by the clip above or reaching into the shade's fade below): the row beyond the
        // whole ones (the scroll cue). The focused card never is: the grid scrolls it into the clear zone.
        readonly property bool peek: !GridView.isCurrentItem
            && (y - grid.contentY < grid.glowPadV - 1 || y + height - grid.contentY > grid.clearBottom + 1)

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
        // A ROM game (RUY-144): its system and disc count under the title, the pill while its files are absent.
        detail: InstallationText.romLine(entry)
        unavailable: InstallationText.unavailable(entry)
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
