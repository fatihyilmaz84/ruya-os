import QtQuick
import RuyaKit

// The mark of what is picked up to be moved to another place (04 §5.7): a card (CardBase), a row of Home, a settings row. It
// says which place that is, of how many the player sees, and stays as wide while that changes.
Badge {
    id: moving

    property int place: 0       // from 1; 0: not known, only the word
    property int count: 0
    // As many digits as the last place has, each the font's widest.
    readonly property string widest: "4".repeat(String(count).length)

    solid: true
    kind: "info"
    glyph: "open_with"
    glyphText: place > 0 ? inShort(place) : ""
    glyphRoomText: place > 0 ? inShort(widest) : ""
    text: place > 0 ? inWords(place) : qsTr("Moving", "A badge: this game or row is picked up and is being moved to another place")
    roomText: place > 0 ? inWords(widest) : ""

    function inWords(at) {
        return qsTr("Moving · %1 of %2", "A badge: this game or row is being moved; it is now at place %1 of %2").arg(at).arg(count)
    }
    function inShort(at) {
        return at + "/" + count
    }
}
