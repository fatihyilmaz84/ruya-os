import QtQuick

// One line of a name from outside (a device's, a game's) that may end in a tail that must stay whole: the end of its
// address, "(00:05)" (DeviceIcons.shownParts, T-334/T-359), or a game's region and revision (FocusedName). When the line
// is too long the NAME is cut at its end and the tail follows: "Wireless Controll… (00:05)" (04 section 3, "Names from
// outside"). A tail that is too wide by itself is cut in the line's middle, so both ends stay. `maxWidth` is the
// width the whole line may take (the caller sets the item's `width` too: `Math.min(implicitWidth, maxWidth)`, or
// anchors); the full text, name and tail, is the accessible name. Plain text, never markup.
Text {
    id: line

    property string name: ""
    property string tail: ""
    property real maxWidth: -1                       // < 0: no cap
    readonly property string fullText: line.name + line.tail

    // The joined line is measured, by the element that draws it: a sum of TextMetrics widths is some px off (its elided text
    // is cut by the font's rounded widths, which the drawn line does not use).
    Text {
        id: probe
        visible: false
        textFormat: Text.PlainText
        Accessible.ignored: true
    }

    // Another name with its tail, in one step: set one after the other they are measured twice, the first time as a line that
    // nobody asked for. For an owner without bindings on them (FocusedName).
    function show(name, tail) {
        held = true
        line.name = name
        line.tail = tail
        held = false
        fit()
    }
    property bool held: false

    function fits(candidate) {
        probe.text = candidate
        return probe.implicitWidth <= maxWidth
    }

    // The whole line when it fits, or when not even the tail does (`elide` then cuts its middle); else as much of the name as
    // fits before the tail.
    function fit() {
        if (held)
            return
        const full = name + tail                    // not `fullText`: it follows a step behind the change that calls this
        probe.font = font
        const tailFits = maxWidth < 0 || fits(full) || fits("…" + tail)
        elide = tailFits ? Text.ElideNone : Text.ElideMiddle
        if (maxWidth < 0 || !tailFits || fits(full)) {
            text = full
            return
        }
        const letters = Array.from(name)             // by code point: an emoji is never cut in two
        const cut = n => letters.slice(0, n).join("").replace(/\s+$/, "") + "…" + tail
        let most = 0
        for (let over = letters.length; over - most > 1;) {
            const n = Math.floor((most + over) / 2)
            if (fits(cut(n)))
                most = n
            else
                over = n
        }
        text = cut(most)
    }

    textFormat: Text.PlainText
    maximumLineCount: 1
    Accessible.role: Accessible.StaticText
    Accessible.name: line.fullText

    onNameChanged: fit()
    onTailChanged: fit()
    onMaxWidthChanged: fit()
    onFontChanged: fit()
    Component.onCompleted: fit()
}
