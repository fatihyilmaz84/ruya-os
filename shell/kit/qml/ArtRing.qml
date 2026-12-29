import QtQuick
import RuyaKit

// The focus ring of an item that is a picture (04 §4 "The ring on art"): the ring on the art's own outline, and just inside
// it a thin edge of the opposite lightness, so that one of the two stands out on white, black and busy art alike. Lay it over
// the art with the art's radius, above all that is drawn on it. A ring outside its item, or on glass, needs no edge.
Rectangle {
    id: ring

    property real u: 1
    property bool shown: false
    property real ringWidth: Theme.focusRingWidth   // design px; the profile card's ring is wider
    property bool edge: true                        // false where the item shows no picture just now

    color: "transparent"
    border.width: shown ? ringWidth * u : 0
    border.color: Theme.focusRing

    // Under the ring (z -1), from its middle inwards: no seam where the two meet, and nothing of it outside the ring.
    Rectangle {
        objectName: "artRingEdge"
        z: -1
        visible: ring.shown && ring.edge
        anchors.fill: parent
        anchors.margins: ring.ringWidth * ring.u / 2
        radius: Math.max(0, ring.radius - anchors.margins)
        color: "transparent"
        border.width: (ring.ringWidth / 2 + Theme.focusRingEdgeWidth) * ring.u
        border.color: Theme.focusRingEdge
    }
}
