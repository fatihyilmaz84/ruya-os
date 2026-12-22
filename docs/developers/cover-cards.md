# Cover cards: show games and apps as the console does

*Experimental, for the console's own apps today.* RuyaKit, the console's QML module, is not available to other apps yet ([The public surface](api-surface.md)). This chapter says how its cover grid works, so an app that will use it can plan its pictures now.

The console draws every game and every app as the same card: a **2:3 cover** with the name under it. In RuyaKit that is `CoverCard`, and `CoverGrid` is the grid it stands in. `ArtCard`, the wide 16:9 card, is for what is not an item, such as a system's tile; do not use it for games or apps.

## A page of covers

This is a whole page (`samples/kit-covers/CoverWall.qml`):

```qml
// sample: samples/kit-covers/CoverWall.qml
import QtQuick
import RuyaKit

FocusScope {
    id: page

    property var items: []      // { id, title, game, art: { cover, icon, ... } }
    readonly property real u: height / 1080 * Theme.uiScale
    readonly property real marginX: width * Theme.safeArea
    readonly property real marginY: height * Theme.safeArea
    signal opened(string id)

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
        height: page.height - page.marginY - 64 * page.u - y

        CoverGrid {
            id: grid
            u: page.u
            headRoom: place.y - page.marginY
            focus: true
            model: page.items
            Keys.onReturnPressed: event => ControlState.once(event, () => page.opened(page.items[currentIndex].id))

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
```

What you get from it: the columns that fit, the first one in line with the title; scrolling by whole rows, with the next row dimmed as a hint; the focused card's scale, ring and glow; and the rule for large UI sizes below. `CoverCard` also draws the state pills (`running`, `installing`, `unavailable`, ...) and a second line (`detail`).

## Which picture a card shows

You hand the card the item's `art`, a map of roles to local paths or URLs, and say whether it is a `game`. The card draws the first of these it finds:

| Order | Picture | How it is drawn |
|---|---|---|
| 1 | `cover` | 2:3, fills the card. Another shape is cropped to fill, never letterboxed |
| 2 | `tile`, `card`, then `hero`, **for a game only** | fills the card, cropped at the sides. An app's wide picture is never used: too little of it would be left |
| 3 | `icon` | whole, 0.6 of the card's width, on a ground in the icon's own colour (a black, white or grey icon: the colour of row 4) |
| 4 | none of these | a colour made from the item's id, with the first letter of its name |

The rule is one function, `CoverArt.pictureOf(art, game)`. A picture that is not a local file shows, but the card's glow takes its colour only where the host reads that kind of URL.

**So ship a 2:3 cover.** In a `.play` package it is `art.cover`: at least 600 x 900, 1200 x 1800 recommended ([Play packages](play-packages.md)). The console stores it as `cover-900` (600 x 900) and hands it out as the item's `cover`.

## Sizes

All sizes are in design pixels of a 1080p screen; multiply by `u`, as the page above does.

| Card | Art | With the name | Columns at 1080p |
|---|---|---|---|
| Medium (`cardSize: "medium"`, the default) | 264 x 396 | 264 x 468 | 6 |
| Small (`cardSize: "small"`) | 224 x 336 | 224 x 408 | 7 |

The width always comes from the grid (`itemWidth`), and so does `captionLines`: 2 as a rule (a name on two lines, or a name and the `detail`), 1 where there is little room.

## When a whole card does not fit

A player can choose a UI size of up to 200 %. The card keeps its size and the page makes room:

1. While the focus is in the grid, the grid rises over the title. Tell it how much room is above it (`headRoom`, in pixels, from the foot of whatever stays on screen) and draw the title at `headOpacity`. The title comes back when the focus leaves the grid. Without `headRoom` the grid never rises.
2. Where that is still too little, the cards shrink, keep 2:3 and show the name on one line.

If you open a menu over the grid, set `keepRaised` before the menu takes the focus, so the grid does not move under it.

## The focused card's full name

A card cuts a long name at its end, which is where two versions of one game differ: "(Europe) (Rev 1)". `FocusedName` shows the whole name of the focused card in one line over the hint bar. Put it beside your `HintBar`, over the hint shade:

```qml
FocusedName {
    z: 30
    u: page.u
    marginX: page.marginX
    hintBar: hints
    fullName: grid.activeFocus && grid.currentItem ? grid.currentItem.title : ""
}
```

Give it an empty text while no card has the focus. A name that is wider than the page is cut before the brackets at its end; those stay whole. Leave the band between the grid's place and the hint bar free, as the console's pages do: the line stands there at every UI size.

## Sources

Checked on 2026-12-22 against: `docs/specs/04-design-system.md` sections 5.9 and 5.13; `shell/kit/qml/CoverCard.qml`, `CoverGrid.qml`, `CoverArt.qml`, `RowGrid.qml`, `FocusedName.qml` and `AppArt.qml`; `services/ruya-play-art` (`cover-900`); `samples/kit-covers/CoverWall.qml`, which `shell/kit/tests/tst_ruyakit.qml` loads and drives.
