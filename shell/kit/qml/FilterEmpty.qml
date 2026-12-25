import QtQuick
import RuyaKit

// What a page with a FilterBar shows when its filters and search words match nothing (RUY-1915, 04 §5.8 "The empty result"):
// a message and the primary Clear filters under it, in the middle of the item's own size (the place under the bar). The
// owner shows it, gives it the focus and clears the filters in `cleared()`; Up, Down and Back bubble to it.
FocusScope {
    id: empty

    property real u: 1
    signal cleared()

    readonly property var hints: [
        { action: "accept", text: qsTr("Clear filters") },
        { action: "back", text: qsTr("Back") },
        { actions: ["tabPrev", "tabNext"], text: qsTr("Sections") }
    ]
    // The height the two need (px): with less, the owner makes room.
    readonly property real neededHeight: pair.height

    Column {
        id: pair
        objectName: "filterEmptyPair"
        y: Math.max(0, (empty.height - height) / 2)
        width: parent.width
        spacing: Theme.spaceL * empty.u

        Text {
            objectName: "filterEmptyText"
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            text: qsTr("Nothing matches these filters.")
            color: Theme.textDim
            font.pixelSize: Theme.typeBody * empty.u
        }

        PrimaryButton {
            objectName: "filterEmptyClear"
            anchors.horizontalCenter: parent.horizontalCenter
            width: Math.min(parent.width, 480 * empty.u)        // token-ok: component-local, 04 §5.8
            focus: true
            u: empty.u
            text: qsTr("Clear filters")
            onAccepted: empty.cleared()
        }
    }
}
