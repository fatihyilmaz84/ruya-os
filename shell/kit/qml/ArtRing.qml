import QtQuick
import RuyaKit

// The focus ring of an item that is a picture (04 §4 "The ring on art"): the ring on the art's own outline, and just inside
// it a thin edge of the opposite lightness, so that one of the two stands out on white, black and busy art alike. Lay it over
// the art with the art's radius, above all that is drawn on it. A ring outside its item, or on glass, needs no edge.
Rectangle {
    id: ring

    property real u: 1
    property bool shown: false

    color: "transparent"
    border.width: shown ? Theme.focusRingWidth * u : 0
    border.color: Theme.focusRing

    // Under the ring (z -1), from its middle inwards: no seam where the two meet, and nothing of it outside the ring.
    Rectangle {
        objectName: "artRingEdge"
        z: -1
        visible: ring.shown
        anchors.fill: parent
        anchors.margins: Theme.focusRingWidth * ring.u / 2
        radius: Math.max(0, ring.radius - anchors.margins)
        color: "transparent"
        border.width: (Theme.focusRingWidth / 2 + Theme.focusRingEdgeWidth) * ring.u
        border.color: Theme.focusRingEdge
    }
}
