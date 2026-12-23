pragma Singleton
import QtQuick
import RuyaKit

// Which picture a cover card draws (04 §5.13 "Picture", RUY-2082): the one rule, for the shell and for apps. `art` is an item's
// art map (its roles to paths or URLs) and may be null or undefined; an empty string counts as absent.
//
//   1  `cover`, the 2:3 picture
//   2  a game only: `tile`, `card`, `hero`, filling the card and cropped at the sides. An app's wide picture is never cropped
//      into a card: a third of a window says nothing
//
// "" when neither has one: the card then draws the item's `icon` large, else the id's tint and the first letter (CoverCard).
QtObject {
    function pictureOf(art, game) {
        if (!art)
            return ""
        return art.cover || (game ? art.tile || art.card || art.hero : "") || ""
    }

    // The icon's share of the art's width where there is no picture (04 §5.13 "Icon card").
    readonly property real iconShare: 0.6

    // The size a cover is decoded at: what the focused card draws (not the animated scale), as a cover file is several times
    // larger. The game page asks for the same, so its cover is the card's, already decoded.
    function decodeSize(width, height, dpr) {
        return Qt.size(Math.max(1, Math.ceil(width * Theme.focusScale * dpr)), Math.max(1, Math.ceil(height * Theme.focusScale * dpr)))
    }

    // The source of an Image for a picture of an art map: a path (Linux "/..." or a Windows drive "C:/...") becomes a file
    // URL, a URL stays as it is. A path is a name as the disk has it, so what a URL would read in it (`%`, `#`, `?`) is escaped.
    function urlOf(path) {
        const start = path.startsWith("/") ? "file://" : /^[A-Za-z]:\//.test(path) ? "file:///" : ""
        return start === "" ? path : start + path.replace(/[%#?]/g, encodeURIComponent)
    }
}
