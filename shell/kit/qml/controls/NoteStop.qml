import QtQuick
import RuyaKit

// The focus of a note that is a stop of its own (04 §5.20): behind its note, the row focus. Internal (RUY-2499).
Rectangle {
    property real u: 1

    z: -1
    anchors.fill: parent
    visible: parent.activeFocus
    radius: Theme.radiusM * u
    color: Theme.focusFill
    border.width: Theme.focusRingWidth * u
    border.color: Theme.focusRing
}
