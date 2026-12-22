pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// One row of Home (04 §5.7, RUY-1881): its title, and under it a line of 2:3 cover cards with a one-line name. A view only:
// `HomeColumn` has the keys and the focus and says which row is the current one; the row keeps its own card and its
// sideways place while the player is in another row. A list, not a Repeater: only the cards near the screen exist, so a row
// may be any length.
Item {
    id: row

    property real u: 1
    // The safe area left and right: the focused card stays inside it, and a card it cuts is drawn at `peekOpacity`.
    property real marginX: 0
    // The row's parts (HomeColumn has the rule): the title's room above the cards, a card's width and its name's height.
    property real cardsTop: 0
    property real cardWidth: Theme.cardWidthCoverSmall * u
    property real nameHeight: 0
    property string rowId
    property string title
    property var ids: []
    property bool focused: false            // the player is on this row's current card
    property bool titleFocused: false       // the player is on this row's title
    property bool titleAnchored: false      // the title's menu is open
    property bool entered: false            // the player is in this row, also while a page or a menu has the focus
    property bool cardsShown: true          // false: only the title is drawn (a row that waits below)
    property bool holdShown: false
    property real holdProgress: 0
    property string optionsOpenFor          // the id whose Options menu is open on this row, or ""
    property bool optionsOffered: false     // HomeColumn.optionsOffered
    property var runState: null             // Shell.itemRunState

    readonly property alias count: cards.count
    readonly property alias currentIndex: list.currentIndex
    readonly property alias currentItem: list.currentItem
    readonly property alias titlePill: titlePill      // what the title's menu is anchored to
    // The id of the current card, "" while the row has none. Written after the list has taken a change in, so it never
    // names a card by a place that is about to move.
    property string currentId

    readonly property real cardHeight: Theme.cardCoverHeight(cardWidth) + nameHeight

    // The sideways scroll (04 §5.7): 0 with the first card at the safe area's edge. It moves by the least that brings the
    // current card into the safe area. Worked out here (as `RowGrid` does), not by the list's highlight range, which only
    // follows a moving highlight and so stays wrong after a change of the size or of the cards.
    property real offset: 0
    readonly property real cardStep: cardWidth + Theme.cardGap * u
    readonly property real room: width - 2 * marginX

    function scrollToCurrent() {
        if (room < cardWidth)
            return                          // not laid out yet
        const at = Math.max(0, list.currentIndex) * cardStep
        const end = Math.max(0, count * cardStep - Theme.cardGap * u - room)
        offset = Math.min(end, at, Math.max(offset, at + cardWidth - room))
    }
    onRoomChanged: scrollToCurrent()
    onCardStepChanged: scrollToCurrent()

    implicitHeight: cardsTop + cardHeight

    // Moves the row to the card at `index`, kept to its length.
    function show(index) {
        list.currentIndex = Math.max(0, Math.min(index, count - 1))
    }
    // One card along the row; false at its ends.
    function step(direction) {
        const to = list.currentIndex + direction
        if (to < 0 || to >= count)
            return false
        list.currentIndex = to
        return true
    }
    function indexOf(id) {
        return cards.indexOf(id)
    }
    // The current card, laid out: right after a key it may not exist yet.
    function currentCard() {
        list.forceLayout()
        return list.currentItem as CoverCard
    }

    // The current card follows its item to a new place; when its item left, the next card takes over, else the last one. A
    // row at its first card that the player is not in stays at the first: what arrives in front (the Steam games just
    // after the sign-in, a game that starts) is what Home shows first.
    function sync() {
        const first = !entered && list.currentIndex <= 0
        cards.sync(ids)
        list.forceLayout()
        if (count > 0 && (first || list.currentIndex < 0))
            list.currentIndex = 0
        scrollToCurrent()
        settle()
    }
    function settle() {
        currentId = list.currentIndex >= 0 && list.currentIndex < count ? cards.get(list.currentIndex).itemId : ""
    }

    onIdsChanged: sync()
    Component.onCompleted: sync()

    IdModel { id: cards }

    ListView {
        id: list
        objectName: "homeCards_" + row.rowId
        Accessible.role: Accessible.List
        Accessible.name: row.title
        y: row.cardsTop
        width: row.width
        height: row.cardHeight
        visible: row.cardsShown
        leftMargin: row.marginX
        rightMargin: row.marginX
        orientation: ListView.Horizontal
        spacing: Theme.cardGap * row.u
        highlightFollowsCurrentItem: false
        property real shown: row.offset
        Behavior on shown { NumberAnimation { duration: Theme.focusMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeGlide } }
        contentX: originX - row.marginX + shown
        interactive: false           // no flicking; the column moves `currentIndex`
        clip: false                  // the lift and the glow reach past the cards
        model: cards
        onCurrentIndexChanged: {
            row.scrollToCurrent()
            row.settle()
        }

        delegate: CoverCard {
            id: card

            required property int index
            required itemId
            readonly property LibraryCardState item: LibraryCardState { itemId: card.itemId; runState: row.runState }
            // Cut by the safe area's edge, so there is more that way.
            readonly property bool cut: x - list.contentX < row.marginX - 1
                                        || x + width - list.contentX > row.width - row.marginX + 1

            objectName: "homeCard_" + row.rowId + "_" + itemId
            u: row.u
            width: row.cardWidth
            captionLines: 1
            facts: item
            picture: ArtRoles.cover(item.entry.art)
            focused: ListView.isCurrentItem && row.focused
            anchored: ListView.isCurrentItem && row.optionsOpenFor === itemId
            optionsOffered: row.optionsOffered
            holdShown: ListView.isCurrentItem && row.holdShown
            holdProgress: row.holdProgress
            opacity: cut && !lit ? Theme.peekOpacity : 1
            Behavior on opacity { NumberAnimation { duration: Theme.focusMs } }
        }
    }

    // The title, a pill of its own when the player is on it (04 §5.7 "The title pill as an item"). Above the cards: the glow
    // of a focused one reaches up to it. It is longer by the options mark while that shows; the text never moves, and is cut
    // where the mark still fits.
    Rectangle {
        id: titlePill
        objectName: "homeRowPill_" + row.rowId

        readonly property real padding: Theme.spaceM * row.u
        readonly property real markRoom: Theme.spaceS * row.u + titleMark.width

        x: row.marginX
        width: titleText.width + (titleMark.shown ? markRoom : 0) + 2 * padding
        height: row.cardsTop - Theme.spaceXs * row.u
        radius: height / 2
        color: row.titleAnchored ? Theme.selectedFill : row.titleFocused ? Theme.focusFill : Qt.alpha(Theme.focusFill, 0)
        Behavior on color { ColorAnimation { duration: Theme.focusMs } }
        border.width: row.titleFocused && !row.titleAnchored ? Theme.focusRingWidth * row.u : 0
        border.color: Theme.focusRing

        Text {
            id: titleText
            objectName: "homeRowTitle_" + row.rowId
            x: titlePill.padding
            width: Math.min(implicitWidth, Math.max(0, row.room - titlePill.markRoom - 2 * titlePill.padding))
            height: parent.height
            verticalAlignment: Text.AlignVCenter
            textFormat: Text.PlainText
            text: row.title
            color: Theme.text
            font.pixelSize: Theme.typeBody * row.u
            font.weight: Theme.weightDemiBold
            elide: Text.ElideRight
        }

        OptionsMark {
            id: titleMark
            objectName: "homeRowMark_" + row.rowId
            u: row.u
            anchors { right: parent.right; rightMargin: titlePill.padding; verticalCenter: parent.verticalCenter }
            shown: row.titleFocused && !row.titleAnchored
        }
    }
}
