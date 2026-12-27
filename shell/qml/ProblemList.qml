pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The files a job or a scan did not take, one row each with the reason under the name (04 §5.6 "The result of an import"
// and the import sheet's Problems view, RUY-1898): read-only rows that take the focus so that Up and Down scroll them.
// The owner gives the records and the words, moves `currentIndex` and leaves `room` (WholeRowsList).
//
//   prefix        the rows' objectNames: "<prefix>Problem_<n>", "<prefix>ProblemFile", "...Reason", "...Details"
//   nameOf(record), reasonOf(record), detailsOf(record)   the words; details "" leaves the Details word out
//   wraps         the sentence is never cut: when one does not fit on a line, the rows are 126 u high and it takes two
//   detailsBelow  the Details word under the sentence, which has the row's width (rows 160 u): large text (RUY-2408)
WholeRowsList {
    id: list

    property real u: 1
    property string prefix
    property var nameOf: record => ""
    property var reasonOf: record => ""
    property var detailsOf: record => ""
    property bool wraps: false
    property bool detailsBelow: false

    readonly property real textWidth: width - 2 * Theme.spaceL * u
    // The metrics' advance can be a few pixels under what the Text lays out: `spaceS` of slack, so that a sentence
    // just over the line gets its second one (RUY-2408).
    readonly property bool twoLines: wraps && (model ?? []).some(p => reasonMetrics.advanceWidth(reasonOf(p))
                                     > textWidth - Theme.spaceS * u - (detailsOf(p) === "" || detailsBelow ? 0 : textWidth / 3))

    rowHeight: (detailsBelow ? 160 : twoLines ? 126 : 96) * u // token-ok: a problem's row, 04 §5.6
    peek: 48 * u // token-ok: the next row's peek under the viewport, 04 §5.6
    leastPeek: Theme.radiusM * u
    spacing: Theme.spaceS * u
    Accessible.role: Accessible.List

    FontMetrics {
        id: reasonMetrics
        font.pixelSize: Theme.typeCaption * list.u
    }

    delegate: SettingControl {
        id: problem
        required property int index
        required property var modelData
        objectName: list.prefix + "Problem_" + index
        width: list.width
        height: list.rowHeight
        cornerRadius: Theme.radiusL * list.u
        labelVisible: false
        u: list.u
        label: list.nameOf(modelData)
        accessibleValue: detailsLine.visible ? reasonLine.text + ", " + detailsLine.text : reasonLine.text
        opacity: index === list.peekIndex && !activeFocus ? Theme.peekOpacity : 1

        Column {
            x: Theme.spaceL * list.u
            anchors.verticalCenter: parent.verticalCenter
            width: list.textWidth
            spacing: Theme.spaceXxs * list.u
            Text {
                objectName: list.prefix + "ProblemFile"
                width: parent.width
                elide: Text.ElideMiddle
                textFormat: Text.PlainText      // a file name from the drive: never markup
                text: problem.label
                color: Theme.text
                font.pixelSize: Theme.typeBody * list.u
            }
            Item {
                width: parent.width
                height: reasonLine.implicitHeight + (list.detailsBelow && detailsLine.visible ? detailsLine.implicitHeight : 0)
                Text {
                    id: reasonLine
                    objectName: list.prefix + "ProblemReason"
                    width: parent.width - (detailsLine.visible && !list.detailsBelow ? detailsLine.width + Theme.spaceM * list.u : 0)
                    elide: Text.ElideRight
                    wrapMode: list.twoLines ? Text.Wrap : Text.NoWrap
                    maximumLineCount: list.twoLines ? 2 : 1
                    textFormat: Text.PlainText
                    text: list.reasonOf(problem.modelData)
                    color: Theme.text
                    font.pixelSize: Theme.typeCaption * list.u
                }
                Text {
                    id: detailsLine
                    objectName: list.prefix + "ProblemDetails"
                    readonly property string word: list.detailsOf(problem.modelData)
                    visible: word !== ""
                    x: list.detailsBelow ? 0 : parent.width - width
                    y: list.detailsBelow ? reasonLine.height : 0
                    width: Math.min(implicitWidth, list.detailsBelow ? parent.width : parent.width / 2)
                    elide: Text.ElideRight
                    textFormat: Text.PlainText      // the helper's word, as it is
                    text: qsTr("Details: %1").arg(word)
                    color: Theme.text
                    font.pixelSize: Theme.typeCaption * list.u
                }
            }
        }
    }
}
