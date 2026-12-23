// SPDX-License-Identifier: CC0-1.0
import QtQuick
import RuyaKit

FocusScope {
    id: page

    property var items: []      // { id, title, game, art: { cover, icon, ... } }
    readonly property real u: height / 1080 * Theme.uiScale
    readonly property real marginX: width * Theme.safeArea
    readonly property real marginY: height * Theme.safeArea
    signal opened(string id)

    // Once per press: a held button does not open again and again. An empty grid has nothing to open.
    function open(event) {
        ControlState.once(event, () => {
            if (grid.currentIndex >= 0)
                page.opened(page.items[grid.currentIndex].id)
        })
    }

    PageTitle {
        u: page.u
        marginX: page.marginX
        marginY: page.marginY
        text: "Games"
        opacity: grid.headOpacity
    }

    Item {
        id: place
        x: page.marginX
        y: page.marginY + 220 * page.u
        width: page.width - 2 * page.marginX
        height: page.height - page.marginY - 64 * page.u - y      // 64: the hint bar's row

        CoverGrid {
            id: grid
            u: page.u
            headRoom: place.y - page.marginY
            focus: true
            model: page.items
            Keys.onReturnPressed: event => page.open(event)
            Keys.onEnterPressed: event => page.open(event)

            delegate: CoverCard {
                id: card
                required property var modelData
                u: grid.u
                width: grid.itemWidth * grid.u
                captionLines: grid.captionLines
                itemId: card.modelData.id
                title: card.modelData.title
                game: card.modelData.game
                art: card.modelData.art
                focused: GridView.isCurrentItem && grid.activeFocus
                opacity: grid.opacityOf(card.y, card.height, GridView.isCurrentItem)
            }
        }
    }
}
