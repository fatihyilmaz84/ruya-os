import QtQuick

// One line of words with a name from outside in it (`subject`, "" for none): the name gives way, never the words around it
// (04 section 5, Toast: the title budget; Launch splash: the status line). The line is measured with the name left out, and
// the name's end is cut to what is left, with no space before the ellipsis, and one ellipsis where the words go on right
// after a cut name with theirs ("Closing %1…"). When that leaves fewer than `minName` characters, the name does not shrink to an ellipsis: the
// line stays whole and the Text cuts its own end, as for a line with no name.
Text {
    id: line

    property string words
    property string subject
    readonly property int minName: 4
    readonly property int nameAt: subject === "" ? -1 : words.indexOf(subject)
    readonly property string shownName: nameMetrics.elidedText.replace(/\s+…$/, "…")
    readonly property bool nameKept: nameAt >= 0 && (shownName === subject || (shownName.indexOf("…") >= 0 && shownName.length - 1 >= minName))

    readonly property string wordsAfter: words.slice(nameAt + subject.length)

    text: nameKept ? words.slice(0, nameAt) + shownName + (shownName !== subject && wordsAfter.startsWith("…") ? wordsAfter.slice(1) : wordsAfter) : words
    textFormat: Text.PlainText      // it may carry a name a device gave itself: never markup (T-260)
    elide: Text.ElideRight

    TextMetrics {
        id: frameMetrics
        font: line.font
        text: line.nameAt < 0 ? "" : line.words.slice(0, line.nameAt) + line.words.slice(line.nameAt + line.subject.length)
    }
    TextMetrics {
        id: nameMetrics
        font: line.font
        elide: Text.ElideRight
        // One pixel less: the Text rounds the width of the whole line up, and the two parts are measured apart.
        elideWidth: Math.max(0, line.width - Math.ceil(frameMetrics.advanceWidth) - 1)
        text: line.nameAt < 0 ? "" : line.subject
    }
}
