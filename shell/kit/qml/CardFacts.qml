import QtQuick

// What an owner knows of the item on a card, as one object (`CardBase.facts`, RUY-1954): a list of the same items on either
// card (`ArtCard`, `CoverCard`) hands over one object instead of a binding for each state. The shell's Library items fill
// it in `LibraryCardState`.
QtObject {
    property string itemId
    property string title
    property bool running: false
    property bool closing: false
    property bool unavailable: false
    property bool needsCopy: false
}
