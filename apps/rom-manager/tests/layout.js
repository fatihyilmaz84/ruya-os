.pragma library
// What a test waits for before it measures: an answer or a new state reaches an item's text at once, its place only with the
// next layout. `test` is the TestCase (it asks whether an item still waits for its layout).
function laidOut(test, item) {
    return !test.isPolishScheduled(item) && Array.from(item.children).every(child => laidOut(test, child))
}

// The column of a scrolling page stands still where it is going. Before its layout is done nothing in it has its place:
// `offset` is 0 as `y` is, which looks like rest, and moves on with the layout.
function settled(test, viewport) {
    return laidOut(test, viewport.column) && Math.abs(viewport.column.y + viewport.offset) < 0.5
}
