import QtQuick
import RuyaKit

// The dot that says "something is going on here", never a count (04 §5 "Tab bar"): it sits in the top right corner of the
// round button or pill it is placed in, with a ring in the panel's fill so it stands apart from the glyph under it. The owner
// says when it is `visible`, and says the same in its accessible name.
Rectangle {
    property real u: 1

    x: parent.width - width - 12 * u
    y: 12 * u
    width: 18 * u
    height: width
    radius: width / 2
    color: Theme.primaryFill
    border.width: 2 * u
    border.color: Theme.glassOpaque
}
