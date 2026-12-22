pragma Singleton
import QtQuick
import RuyaKit

// Which of a Library item's art roles a surface draws (RUY-873, 04 art): one rule, so a .play app that ships
// only a card or a cover shows that picture everywhere and not its icon. `art` is the item's art map (hero,
// tile, card, cover, ...; RUY-856) and may be null or undefined. An empty string counts as absent (`||`, not
// `??`), and the result is "" when no role has a picture.
//
//   wide(art)  hero, card, cover, tile: the surfaces wider than tall. The launch splash and the close card,
//              the quick menu's picture, the app page's header, the Home hero and the screen saver (which
//              also keeps only the apps for which this is not "").
//   tile(art)  tile, card, cover, hero: the 16:9 cards. The Apps grid and the Hub's
//              running strip.
//   cover(art) the kit's rule for a cover card (`CoverArt`, 04 §5.13), asked as for a game (cover, tile, card, hero): the
//              cards of Home's rows (04 §5.7) and the Games grid (04 §5.9). An app's own order comes with RUY-2083.
//
// The install sheets read the Inspect record of a package that is not installed yet (its `icon` is the
// designed last fallback) and do not use this.
QtObject {
    function wide(art) {
        return art ? (art.hero || art.card || art.cover || art.tile || "") : ""
    }

    function tile(art) {
        return art ? (art.tile || art.card || art.cover || art.hero || "") : ""
    }

    function cover(art) {
        return CoverArt.pictureOf(art, true)
    }
}
