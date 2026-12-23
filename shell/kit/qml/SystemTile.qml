import QtQuick
import RuyaKit

// System tile (04 §5.6 "ROM Manager", Kit-2c): a game system on the ROM Manager's Systems tab, 400 x 260 u
// (`tileWidth` x `tileHeight`). It is an ArtCard with the tile caption: the art fill (the picture, else the tint from
// the id hash and the system name's first letter, top 34 u), the 150 u fade, the name `typeHeadline` DemiBold and the
// count `typeCaption` under it, both elided. The card focus, shadow, ring and pulse are ArtCard's: this file holds no
// second copy. A tile whose art is dimmed (`artOpacity`: a system with no game) keeps the name in `text` and draws the
// count in `textDim`, both at full strength; while the owner fades the art in or out, the count's colour fades with it.
// The owner sets `focused` and handles Accept, as with every card.
ArtCard {
    id: tile

    property string systemId         // the system's id (the tint follows it)
    property string name             // the system's name ("PlayStation")
    property int count: 0            // the games in it ("214 games", "1 game")

    itemId: systemId
    title: name
    detail: qsTr("%n game(s)", "A system tile: how many games the system holds", count)
    headlineCaption: true
    // 0 at the dimmed art (`disabledOpacity`), 1 at full art, and between them while the owner fades it.
    readonly property real artLight: Math.max(0, Math.min(1, (artOpacity - Theme.disabledOpacity) / (1 - Theme.disabledOpacity)))

    detailColor: ThemeMath.blend(Theme.textDim, Theme.text, artLight)
    implicitWidth: Theme.tileWidth * u
    implicitHeight: Theme.tileHeight * u
}
