pragma Singleton
import QtQuick

// Which of a Library item's art roles a surface draws (RUY-873, 04 art): one rule, so a .play app that ships
// only a card or a cover shows that picture everywhere and not its icon. `art` is the item's art map (hero,
// tile, card, cover, ...; RUY-856) and may be null or undefined. An empty string counts as absent (`||`, not
// `??`), and the result is "" when no role has a picture.
//
//   wide(art)  hero, card, cover, tile: the surfaces wider than tall. The quick menu's picture and the screen saver
//              (which also keeps only the apps for which this is not "").
//   tile(art)  tile, card, cover, hero: the 16:9 cards of the Hub's running strip and of the game page's versions.
//   poster(art)  the still of a .play app's trailer: its own poster, else hero, cover, card.
//   behind(item, known)  the picture behind a page or a hero (Home's, the game page's, the launch splash and the close card;
//              02 §1.8 "Target", 04 §5.16, RUY-2154).
//              Not `wide`: that takes the cover and the tile as any other wide picture.
//
// A cover card (Home's rows, the Games and Apps pages) has the kit's own rule, `CoverArt` (04 §5.13).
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

    function poster(art) {
        return art ? (art.poster || art.hero || art.cover || art.card || "") : ""
    }

    // The art map of a Store record, for a cover card.
    function ofRecord(app) {
        return { tile: app?.tile ?? "", hero: app?.hero ?? "", icon: app?.icon ?? "" }
    }

    // { picture, kind }: the first of these that `item` (a Library item, null for none) has. A game: hero, card,
    // first screenshot, a ROM's snap, its title picture, its own cover; an app (`kind` "app") its hero only, as a
    // screenshot of a window is no background. `known` (may be absent, as may each key) is what the item does not
    // carry: { hero (a Store record's, ahead of the item's), screenshot (else the item's `playScreenshots`),
    // snap, title }. The kind says how to draw it: "wide" (hero, card, screenshot), "pixel" (snap, title: sharp,
    // at a whole multiple), "cover" (only a cover: blurred on a page); "" with no picture: the console's ground.
    function behind(item, known) {
        const art = item?.art ?? {}
        const more = known ?? {}
        const steps = [["wide", more.hero || art.hero]]
        if (item?.kind !== "app") {
            steps.push(["wide", art.card],
                       ["wide", more.screenshot || item?.playScreenshots?.[0]],
                       ["pixel", more.snap],
                       ["pixel", more.title],
                       ["cover", art.cover])
        }
        const found = steps.find(step => step[1])
        return found ? { picture: found[1], kind: found[0] } : { picture: "", kind: "" }
    }
}
