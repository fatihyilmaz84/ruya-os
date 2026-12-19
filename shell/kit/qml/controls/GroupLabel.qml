import QtQuick
import RuyaKit

// A heading that names the rows below it in a pane (RUY-512, 04 §5 "Setting row kinds"): `typeHeadline`
// DemiBold in `text`, flush with the pills' left edge, one line elided. Never focusable, so Up/Down skip
// it. In a pane column (spacing `spaceS`) it leaves `spaceXl` above its text and `spaceXs` between its text
// and the next row: the item is `spaceXl` of top padding, the text, and `spaceXs - spaceS` (a negative
// bottom padding, the column gap overlapping by 8) below.
// `headroom` is that top padding. A sheet whose groups are `spaceXl` apart counting the column gap (04 §5.8, the filter
// sheets) sets it to `spaceXl - spaceS`; a grouped SettingsPane scrolls a label at its top past its headroom, so the
// label's text sits flush with the column's top.
Item {
    id: heading

    property real u: 1
    property string text
    property real headroom: Theme.spaceXl * u

    width: parent ? parent.width : 900 * u
    height: headroom + label.implicitHeight + (Theme.spaceXs - Theme.spaceS) * u

    Accessible.role: Accessible.Heading
    Accessible.name: text

    Text {
        id: label
        objectName: "groupLabelText"
        anchors { left: parent.left; right: parent.right; top: parent.top; topMargin: heading.headroom }
        textFormat: Text.PlainText
        elide: Text.ElideRight
        text: heading.text
        color: Theme.text
        font.pixelSize: Theme.typeHeadline * heading.u
        font.weight: Theme.weightDemiBold
    }
}
