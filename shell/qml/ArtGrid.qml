pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The grid of art cards of the Games and Apps pages (spec 02 §1, 04 §5.2, §5.6, §5.9): 2:3 cover cards (`cover`, Games) or
// 16:9 art cards (Apps) in the page's `cardSize`, as many columns as fit the place (`placeWidth`; 6 covers or 4 art cards
// at 1080p), the leftover width split left and right, cards `cardGap` apart.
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

    // The page shows 2:3 covers (else 16:9 art), and the size of its cards: "small", "medium" or "large" (04 §5.8 "Card
    // sizes"). A cover grid has no large size: it shows medium.
    property bool cover: false
    property string cardSize: "medium"

    // The width (design px) of the cover card shown, 0 when the grid shows 16:9 cards: the asked size when a whole focused
    // card, its caption included, fits the clear zone; else the small one; else none, and the grid keeps the 16:9 card (a
    // large UI size or overscan, 04 §5.9). Measured from the room alone, which does not depend on the card.
    readonly property real coverWidth: cover ? fittingCover(clearBottom - topMargin) : 0
    readonly property bool coversShown: coverWidth > 0
    readonly property real wideWidth: cover || cardSize === "medium" ? Theme.cardWidthHero
                                    : cardSize === "large" ? Theme.cardWidthLarge : Theme.cardWidthShelf

    // Ids of the items to show. The grid follows a change of the list (`sync`): the cards of the items that stay are kept.
    property var ids: []
    property bool entered: false            // the player has been in the grid: the cursor follows its item from then on
    property bool syncing: false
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

    // The item under the cursor has an Options menu with at least one row: the hint bar offers Options (02 §1.7) and its card
    // shows the options mark. An item with an empty menu gets neither; its Menu key still opens the empty menu.
    readonly property bool optionsOffered: activeFocus && currentIndex >= 0 && optionRows !== null
        && optionRows(surface, ids[currentIndex] ?? "").length > 0
    // The item under the cursor is running (the hint bar says Resume instead of Open).
    readonly property bool currentRunning: activeFocus && currentIndex >= 0 && runState !== null
        && runState(ids[currentIndex] ?? "") === "running"

    // The cover width for `room` px of height, 0 when none fits. A focused card grows `focusScale` about its centre, half
    // of it downwards. No height yet: the page is not laid out, so the asked size stands.
    function fittingCover(room) {
        const fits = width => height <= 0
            || (Theme.cardCoverHeight(width) + Theme.cardCaptionHeight) * u * (1 + Theme.focusScale) / 2 <= room
        const asked = cardSize === "small" ? Theme.cardWidthCoverSmall : Theme.cardWidthCover
        return [asked, Theme.cardWidthCoverSmall].find(fits) ?? 0
    }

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
        (currentItem as CardBase)?.pulse()
        launch(ids[currentIndex])
    }

    // The cursor follows its item to a new place, and with it the open Options menu; when its item left, the next card takes
    // over, else the last one. Before the player has been in the grid it stays at the first place: what arrives in front
    // (the Steam games just after the sign-in) is what the page shows first.
    function sync() {
        const itemAt = index => index >= 0 && index < cards.count ? cards.get(index).itemId : ""
        const before = itemAt(currentIndex)
        const first = !entered && currentIndex <= 0
        syncing = true
        cards.sync(ids)
        forceLayout()
        if (count > 0 && (first || currentIndex < 0))
            currentIndex = 0
        syncing = false
        if (itemAt(currentIndex) !== before)
            hold.cancel()
    }
    onIdsChanged: sync()
    Component.onCompleted: sync()

    IdModel { id: cards }

    // An item left the list (an uninstall, RUY-499): the cursor goes to the card now at its place, else the last.
    function focusNear(index) {
        currentIndex = Math.max(0, Math.min(index, count - 1))
        forceActiveFocus()
    }

    Accessible.role: Accessible.List
    Accessible.name: currentItem ? currentItem.Accessible.name : heading
    focus: true
    topPad: Theme.spaceS
    itemWidth: coversShown ? coverWidth : wideWidth
    itemHeight: coversShown ? Theme.cardCoverHeight(coverWidth) + Theme.cardCaptionHeight : Theme.cardArtHeight(wideWidth)
    model: cards
    onCurrentIndexChanged: {
        if (syncing)
            return                          // the list moved, not the player
        hold.cancel()
        if (activeFocus)
            Sfx.navigate()
    }

    // The two cards of the grid. Each passes the grid's state and the item's (`LibraryCardState`) to its card, the title
    // alone and no detail line (RUY-1870: a ROM game's system is on the game page and in the filters). A card not whole in
    // the clear zone (cut by the clip above or reaching into the shade's fade below) is drawn at `peekOpacity`, the scroll
    // cue; the focused card never is: the grid scrolls it into the clear zone.
    delegate: coversShown ? coverCard : wideCard

    Component {
        id: coverCard

        CoverCard {
            id: card

            required itemId
            readonly property LibraryCardState item: LibraryCardState { itemId: card.itemId; runState: grid.runState }

            objectName: grid.cardPrefix + itemId
            u: grid.u
            width: grid.cardWidth
            facts: item
            picture: ArtRoles.cover(item.entry.art)
            focused: GridView.isCurrentItem && GridView.view.activeFocus
            anchored: GridView.isCurrentItem && grid.optionsOpenFor === itemId
            optionsOffered: grid.optionsOffered
            holdShown: GridView.isCurrentItem && hold.ringShown
            holdProgress: hold.ringProgress
            opacity: grid.peeks(y, height, GridView.isCurrentItem) ? Theme.peekOpacity : 1
            Behavior on opacity { NumberAnimation { duration: Theme.focusMs } }
        }
    }

    Component {
        id: wideCard

        ArtCard {
            id: card

            required itemId
            readonly property LibraryCardState item: LibraryCardState { itemId: card.itemId; runState: grid.runState }

            objectName: grid.cardPrefix + itemId
            u: grid.u
            width: grid.cardWidth
            facts: item
            picture: ArtRoles.tile(item.entry.art)
            icon: grid.iconFallback ? (item.entry.art?.icon ?? "") : ""
            focused: GridView.isCurrentItem && GridView.view.activeFocus
            anchored: GridView.isCurrentItem && grid.optionsOpenFor === itemId
            optionsPlace: grid.optionRows !== null
            optionsOffered: grid.optionsOffered
            holdShown: GridView.isCurrentItem && hold.ringShown
            holdProgress: hold.ringProgress
            opacity: grid.peeks(y, height, GridView.isCurrentItem) ? Theme.peekOpacity : 1
            Behavior on opacity { NumberAnimation { duration: Theme.focusMs } }
        }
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
