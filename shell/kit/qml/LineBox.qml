import QtQuick

// The room a text with a fixed line height takes in a layout: its lines times `lineHeight`, and its top padding. A Text's own height
// is not that: with `Text.FixedHeight` it still takes in the whole of its last line's font box, which is rounded up to whole pixels and
// differs per platform (`typeBody` at 1080p is 37 px high on Linux, in a line box of 36). A layout that reads the Text's height is then a
// pixel off, and a Text that is given a smaller height may drop a line. So the Text stands in this box, with no height of its own, and the
// layout reads the box. `visible` belongs on the box: the text follows it.
Item {
    id: box

    required property Text line     // the one text inside

    implicitHeight: line.topPadding + line.lineCount * line.lineHeight
}
