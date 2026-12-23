import QtQuick
import RuyaKit

// A block of a GlideColumn (04 §5.16 "Blocks"): its heading, `typeHeadline` DemiBold on one line, then what is declared inside
// it, `spaceS` apart, as wide as the column.
//
//   heading, headingName   the heading's words and objectName
//   rows          what fades out one by one, after the heading, at the top of a scrolled column (GlideColumn `safeTop`): the
//                 items declared inside, unless the block says better (the rows of a list). A block with one tall child
//                 fades it out whole as soon as its top is cut: name its pieces here
//
// A block without a `heading` keeps the heading's empty line.
Column {
    id: block

    property real u: 1
    property string heading
    property string headingName
    property var rows: Array.from(content.children)
    readonly property var glideParts: [headingText, ...rows]
    default property alias blockContent: content.data

    width: parent ? parent.width : 0
    spacing: Theme.spaceS * u

    Text {
        id: headingText
        objectName: block.headingName
        width: parent.width
        textFormat: Text.PlainText
        elide: Text.ElideRight
        text: block.heading
        color: Theme.text
        font.pixelSize: Theme.typeHeadline * block.u
        font.weight: Theme.weightDemiBold
        Accessible.role: Accessible.Heading
        Accessible.name: text
    }

    Column {
        id: content
        width: parent.width
        spacing: Theme.spaceS * block.u
    }
}
