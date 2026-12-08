pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit
import "modelSync.js" as ModelSync

// The grid of the Systems tab (tiles) and of one system (game cards), 04 §5.6 "Systems" and "One system" (RUY-1409): the
// kit's `RowGrid` (columns, glow room, whole-row scroll and the peek cue, shared with the shell's ArtGrid) with what the
// ROM Manager's pages need. A page gives it the size of an item, the gap and a delegate. What it adds:
//
//   place     `x`, `y` and `height` from its parent (the page's content area): the first row rests at the area's top, y 258 at
//             1080p, with the glow room above and below it; with `split` the columns start `inset` in (the cards, x 124)
//   model     `items` (a ListModel) is kept in step with the page's list by `apply()`: rows are matched by their key, so a
//             delegate and the focus on it survive an update, and the focus follows the key: a removed focused row moves it
//             to the next row, else the previous one
//   keys      Accept is one press (ControlState.once: a key held down opens nothing again), Up from the first row is the
//             page's `topReached()` (the frame takes the focus to the tab pill and Down brings it back to this item)
//   endNear() the focus is within one row of the last item: the page loads the next page of a long list
RowGrid {
    id: grid

    // The rows of the grid; the page fills it with `apply()`.
    readonly property ListModel items: ListModel {}
    // A change of the rows is under way (`apply()`): the cursor moves with them, which is no step of the player's.
    property bool applying: false

    // Accept on the current item, and Up from the first row.
    signal activated(int index)
    signal topReached()
    // The focus is within one row of the last item (or the list grew and it still is).
    signal endNear()

    // The key of the current row (`role` of the model), "" when none.
    function currentKey(role) {
        return currentIndex >= 0 && currentIndex < items.count ? items.get(currentIndex)[role] : ""
    }

    function indexOfKey(role, key) {
        for (let i = 0; i < items.count; ++i) {
            if (items.get(i)[role] === key)
                return i
        }
        return -1
    }

    // Makes `items` say `wanted` (rows with every role; `keyRole` names the one that tells rows apart). The cursor
    // follows the key it was on; when that row is gone the row that now stands in its place takes it (the next one),
    // else the last (the previous one); with no cursor yet it goes to the first row.
    function apply(wanted, keyRole) {
        const key = currentKey(keyRole)
        const was = currentIndex
        applying = true
        ModelSync.patch(items, wanted, (have, want) => have[keyRole] === want[keyRole])
        const at = key === "" ? -1 : indexOfKey(keyRole, key)
        currentIndex = items.count === 0 ? -1 : (at >= 0 ? at : (key === "" ? 0 : Math.min(Math.max(was, 0), items.count - 1)))
        applying = false
        Qt.callLater(scrollToCurrent)
    }

    function checkEnd() {
        if (count > 0 && currentIndex >= 0 && count - 1 - currentIndex <= columns)
            endNear()
    }

    // Accept: the card's pulse, the select cue, then the page's `activated`.
    function accept() {
        if (currentIndex < 0 || currentIndex >= count)
            return
        const card = currentItem as ArtCard
        card?.pulse()
        Sfx.select()
        activated(currentIndex)
    }

    x: inset - glowPad
    y: -glowPadV
    height: parent ? parent.height + 2 * glowPadV : 0
    placeWidth: parent ? parent.width : 0
    focus: true
    model: items

    Accessible.role: Accessible.List
    Accessible.name: currentItem ? currentItem.Accessible.name : ""

    onCurrentIndexChanged: {
        if (activeFocus && !applying)
            Sfx.navigate()
        checkEnd()
    }
    onCountChanged: checkEnd()

    // A press is one Accept; a key held down repeats nothing (ControlState.once).
    Keys.onReturnPressed: event => ControlState.once(event, grid.accept)
    Keys.onEnterPressed: event => ControlState.once(event, grid.accept)
    Keys.onUpPressed: event => {
        if (currentIndex < columns) {
            event.accepted = true
            grid.topReached()
        } else {
            moveCurrentIndexUp()
        }
    }
}
