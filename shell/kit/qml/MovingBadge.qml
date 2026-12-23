import QtQuick
import RuyaKit

// The mark of what is picked up to be moved to another place (04 §5.7): a card (CardBase), a row of Home, a settings row.
Badge {
    solid: true
    kind: "info"
    glyph: "open_with"
    text: qsTr("Moving", "A badge: this game or row is picked up and is being moved to another place")
}
