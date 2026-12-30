import QtQuick

// Words with a name from outside in them (`subject`, "" for none): the name gives way, never the words around it
// (04 section 5, Toast: the title budget; Launch splash: the status line; 5.21). On one line, or on as many as
// `wrapMode` and `maximumLineCount` give it, the name's end is cut until the whole fits, with no space before the
// ellipsis, and one ellipsis where the words go on right after a cut name with theirs ("Closing %1…"). When that leaves
// fewer than `minName` characters, the name does not shrink to an ellipsis: the words stay whole and the Text cuts its
// own end, as with no name. What fits is asked of a Text laid out as this one is, so it is the drawn result with every
// Qt (never a width added up from FontMetrics). The owner gives the width, never from this item's implicitWidth.
Text {
    id: line

    property string words
    property string subject
    readonly property int minName: 4
    property string shownName
    readonly property bool nameKept: subject !== "" && words.indexOf(subject) >= 0
        && (shownName === subject || (shownName.endsWith("…") && shownName.length - 1 >= minName))

    text: nameKept ? composed(shownName) : words
    textFormat: Text.PlainText      // it may carry a name a device gave itself: never markup (T-260)
    elide: Text.ElideRight

    // The words with `name` in the subject's place.
    function composed(name) {
        const at = words.indexOf(subject)
        const after = words.slice(at + subject.length)
        return words.slice(0, at) + name + (name !== subject && after.startsWith("…") ? after.slice(1) : after)
    }
    function fits(whole) {
        probe.text = whole
        return !probe.truncated
    }
    // The longest start of the name, with an ellipsis, that lets the whole fit (a binary search, a few layouts).
    function fit() {
        // The probe is given this Text's layout here, not by bindings: a change handler runs before those have the
        // new value.
        probe.width = width
        probe.font = font
        probe.wrapMode = wrapMode
        probe.maximumLineCount = maximumLineCount
        probe.lineHeightMode = lineHeightMode
        probe.lineHeight = lineHeight
        if (subject === "" || words.indexOf(subject) < 0 || width <= 0 || fits(words)) {
            shownName = subject
        } else {
            const letters = Array.from(subject)
            const cut = n => letters.slice(0, n).join("").replace(/\s+$/, "") + "…"
            let low = 0
            let high = letters.length - 1
            while (low < high) {
                const middle = Math.ceil((low + high) / 2)
                if (fits(composed(cut(middle))))
                    low = middle
                else
                    high = middle - 1
            }
            shownName = cut(low)
        }
        probe.text = ""
    }
    onWordsChanged: fit()
    onSubjectChanged: fit()
    onWidthChanged: fit()
    onFontChanged: fit()
    onWrapModeChanged: fit()
    onMaximumLineCountChanged: fit()
    onLineHeightChanged: fit()
    onLineHeightModeChanged: fit()
    Component.onCompleted: fit()

    Text {
        id: probe
        visible: false
        textFormat: Text.PlainText
        elide: Text.ElideRight
    }
}
