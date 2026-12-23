import QtQuick
import RuyaShell

// Moving one element of the player's Home, a row or a pinned game (RUY-2077, 02 §1.10 "Reorder mode"): the one object
// behind Home and Settings > Home. It holds which element is lifted and where it stands, says what every key does to it,
// and writes the new place once, at the drop. The look and the focus are the view's.
//
// The view draws `arrange(ids)` in place of its own list. The Library's lists stay as the service gave them; the order
// here lies over them from the lift until the service's own new order is in, so nothing jumps back in between.
QtObject {
    id: order

    property bool pins: false       // pinned games (Library1 MovePin); else rows (MoveHomeRow)
    property var ids: []            // what the view shows, in the Library's order: a step goes one place along these
    property var stored: []         // the Library's own list, with what the view leaves out: the index of a write counts these
    property int previousKey: Qt.Key_Up
    property int nextKey: Qt.Key_Down

    // The element that is lifted, "" for none.
    readonly property string lifted: move && !move.dropped ? move.id : ""
    // Where it stands now, from 1, of `count`: what the player sees, so without what the view leaves out.
    readonly property int place: lifted !== "" ? move.to + 1 : 0
    readonly property int count: ids.length
    // True while the order changes by a step, a cancel or a refusal: the view glides to the new places then, and only then.
    property bool gliding: false

    // From the lift until the end: { id, from, to: places in `ids`, key: the `ids` it is about, dropped: written, and the new
    // order is not in yet }.
    property var move: null
    readonly property string idsKey: keyOf(ids)
    readonly property string storedKey: keyOf(stored)

    // The list changed under it: the lift ends, and a written move is in. (Then `arrange` leaves the new list alone already.)
    onIdsKeyChanged: move = null
    onStoredKeyChanged: if (lifted !== "") move = null

    property Connections answers: Connections {
        target: Library
        function onHomeCallFinished(call, target, status) {
            if (order.move?.dropped && call === (order.pins ? "MovePin" : "MoveHomeRow") && target === order.move.id && status !== "ok")
                order.change(null)          // the Shell says so (its toast)
        }
    }

    // `list` with the element at its new place; `list` itself when nothing moves or it is not the list the move is about.
    function arrange(list) {
        if (!move || keyOf(list) !== move.key)
            return list
        const out = list.filter(id => id !== move.id)
        out.splice(move.to, 0, move.id)
        return out
    }

    // Element `id` can be picked up now: there is another place for it, no move is going on or waits for the changed Home, and
    // the Library has everything that is shown (else a place here is none there).
    function canLift(id) {
        return !move && ids.length > 1 && ids.includes(id) && ids.every(i => stored.includes(i))
    }
    // Picks element `id` up; false when it cannot be moved now.
    function lift(id) {
        if (!canLift(id))
            return false
        const at = ids.indexOf(id)
        move = { id: id, from: at, to: at, key: idsKey, dropped: false }
        return true
    }
    // One place along; false at the ends.
    function step(direction) {
        const to = move.to + direction
        if (to < 0 || to >= ids.length)
            return false
        change(Object.assign({}, move, { to: to }))
        return true
    }
    // Leaves it where it is, and saves that. It takes the place of the element that stands there in the Library's list, so
    // what the view leaves out is counted and stays where it is.
    function drop() {
        const m = move
        if (m.to === m.from) {
            move = null
            return
        }
        move = Object.assign({}, m, { dropped: true })
        if (pins)
            Library.movePin(m.id, stored.indexOf(ids[m.to]))
        else
            Library.moveHomeRow(m.id, stored.indexOf(ids[m.to]))
    }
    // Puts a lifted element back; nothing is saved. The view calls it when it loses the focus.
    function cancel() {
        if (lifted !== "")
            change(null)
    }

    // The key whose press dropped or cancelled. While it is held it does nothing more: its repeats are not the view's.
    property int endKey: 0

    // A key press, before the view's own keys. While an element is lifted it moves, drops or cancels, and every other key is
    // taken, so nothing under it acts. Only Guide is left to the Shell; the Hub then takes the focus, which cancels. False:
    // the view's to handle (nothing is lifted), or Guide.
    function press(event) {
        if (event.isAutoRepeat && event.key === endKey) {
            event.accepted = true
            return true
        }
        endKey = 0
        if (lifted === "" || guide.isGuideKey(event.key))
            return false
        if (event.key === previousKey || event.key === nextKey) {
            if (step(event.key === nextKey ? 1 : -1))
                Sfx.navigate()
        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            ControlState.once(event, () => { endKey = event.key; Sfx.select(); drop() })
        } else if (BackKey.isBackOrBackspace(event.key)) {
            ControlState.once(event, () => { endKey = event.key; Sfx.back(); cancel() })
        }
        event.accepted = true
        return true
    }

    readonly property var hints: [{ actions: pins ? ["left", "right"] : ["up", "down"], text: qsTr("Move") },
                                  { action: "accept", text: qsTr("Drop", "Hint: put the moved row or game down here") },
                                  { action: "back", text: qsTr("Cancel") }]
    // What a screen reader says of the lifted element `name`.
    function spoken(name) {
        const button = action => Glyphs.glyphFor(action, InputSource.activeFamily, InputSource.confirmButton).name
        const text = pins ? qsTr("%5, moving, %1 of %2. Left and right to move, %3 to drop, %4 to cancel", "%5: a game, at place %1 of %2; %3 and %4: buttons")
                          : qsTr("%5, moving, %1 of %2. Up and down to move, %3 to drop, %4 to cancel", "%5: a row of Home, at place %1 of %2; %3 and %4: buttons")
        return text.arg(place).arg(count).arg(button("accept")).arg(button("back")).arg(name)     // the name last: it may hold a "%1"
    }

    // For its table of the Guide keys only.
    property KeyRouter guide: KeyRouter {}

    function change(next) {
        gliding = true
        move = next
        gliding = false
    }
    function keyOf(list) {
        return list.join("|")
    }
}
