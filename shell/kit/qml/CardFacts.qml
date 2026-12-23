import QtQuick

// What an owner knows of the item on a card, as one object (`CardBase.facts`, RUY-1954): a list of the same items on either
// card (`CoverCard`, `ArtCard`) hands over one object instead of a binding for each state. The shell's Library items fill
// it in `LibraryCardState`.
QtObject {
    property string itemId
    property string title
    property string region                  // a ROM game's, as the identification database names it; "" when unknown
    property bool running: false
    property bool closing: false
    property bool unavailable: false
    property bool needsCopy: false
    // What a CoverCard draws (`CoverArt`): the item's art roles, null for none, and whether it is a game.
    property var art: null
    property bool game: false
}
