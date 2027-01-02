.pragma library

// What is wrong with a dialog's button row (`DialogButtonRow`, 04 §5 "Dialog buttons", RUY-2534), "" when nothing is:
// every pill shows its words whole, and they stand side by side in one line each, or under each other at the row's full
// width. `tc` is the calling TestCase (for findChild).
function problem(tc, row) {
    row.forceLayout()
    const pills = row.shown
    if (pills.length === 0)
        return "no pill is shown"
    for (let i = 0; i < pills.length; ++i) {
        const pill = pills[i]
        const label = tc.findChild(pill, pill.objectName + "Label")
        const says = pill.objectName + " \"" + label.text + "\" "
        if (label.truncated || label.contentWidth > label.width + 0.5)
            return says + "is cut"
        if (label.width > pill.width - 2 * pill.labelPad + 0.5 || label.height > pill.height + 0.5)
            return says + "is wider or taller than its pill: " + [label.width, label.height, pill.width, pill.height]
        if (!row.stacked && label.lineCount !== 1)
            return says + "wraps beside another pill"
        if (row.stacked && Math.abs(pill.width - row.fullWidth) > 0.5)
            return says + "is not at the full width: " + [pill.width, row.fullWidth]
        if (i > 0) {
            const before = pills[i - 1]
            const under = pill.y >= before.y + before.height && Math.abs(pill.x - before.x) < 0.5
            const beside = pill.x >= before.x + before.width && Math.abs(pill.y - before.y) < 0.5
            if (!(row.stacked ? under : beside))
                return says + "is not " + (row.stacked ? "under" : "beside") + " the one before it"
        }
    }
    if (!row.stacked && row.width > row.fullWidth + 0.5)
        return "side by side but wider than the card's room: " + [row.width, row.fullWidth]
    return ""
}
