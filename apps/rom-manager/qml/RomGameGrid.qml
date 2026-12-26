pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit
import RuyaPlatform

// The games of a RomEntries as cover cards (04 §5.6 "One system", §5.18 "A place"; RUY-1409, a part of its own since RUY-2298:
// one system's page and one place's page have it). A card is a CoverCard: its picture is the entry's box art (RomsManage.artUrl,
// RUY-1800: the kit asks the door in batches, for the cards that exist), else the tint of the entry's id with the title's first
// letter; the title, and under it what the page's `secondLine` says of the card; a pill says Unavailable (a member is on a drive
// that is away) or, if that does not hold, Not identified. A set is one card.
//
//   sync()     the cards follow `entries.list`, kept by the entry's id (RomGrid.apply), and the next page of a long list is read
//              within one row of the last card. The page calls it when the list changed, and when it is shown again: a cover
//              that could not be had may have come (the URL changes only when there is another cover to ask for)
//   opened(card)   A on a card: its entryId, title and systemId
RomGrid {
    id: grid

    required property RomEntries entries
    // The words under a card's title: a function of the card (entryId, title, systemId, discs, ...).
    property var secondLine: card => ""

    signal opened(var card)

    // Every role every time: a ListModel takes its roles from what it is given.
    function sync() {
        apply(entries.list.map(e => ({ entryId: e.id, title: e.title, region: e.region ?? "", systemId: e.system, discs: e.discs,
                                       available: e.available, identified: e.identified, cover: RomsManage.artUrl(e.id, e.art) })), "entryId")
        checkEnd()
    }

    onEndNear: entries.loadMore()
    onActivated: index => opened(items.get(index))

    delegate: CoverCard {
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
        detail: grid.secondLine(card.model)
        unavailable: !card.model.available
        unidentified: !card.model.identified
        pillOffered: !grid.peeks(card.y, card.height, GridView.isCurrentItem)
        focused: GridView.isCurrentItem && GridView.view.activeFocus
        opacity: grid.opacityOf(card.y, card.height, GridView.isCurrentItem)
        Behavior on opacity { NumberAnimation { duration: Theme.focusMs } }
    }
}
