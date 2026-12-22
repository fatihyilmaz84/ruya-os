import QtQuick
import RuyaKit

// Accept on release, and a long press (02 §1.7, 04 §3.4), for an item that has an Options menu (Home's
// rows and hero buttons, the Games grid). The owner forwards the key events of the item to
// `press()` / `release()` from its own Keys handlers and listens to two signals:
//
//   tapped()       Accept was released before `Theme.longPressMs`: do what a press did before.
//   longPressed()  Accept was held for `Theme.longPressMs`: open the Options menu. Its release does nothing.
//
// The press must have been seen on this item: `press()` runs only for a key event the item received
// while it had the focus, so a release whose press began elsewhere (the press that opened the page, or
// that moved the focus here) finds `pressing` false and does nothing. The owner calls `cancel()` when the
// item it watches changes (the current card, the focused button) or loses the focus: a hold belongs to
// one item. Auto-repeat is the same physical press and is swallowed. `ringShown` and `ringProgress` feed
// the HoldRing; the time is the HoldClock's. A host that takes the keys ends the hold with `ControlState.cancelHold()`.
QtObject {
    id: hold

    // False: Accept is not handled here at all (the owner's item has nothing to act on).
    property bool active: true
    readonly property bool pressing: clock.running
    // Milliseconds since the press, only while `pressing`.
    readonly property real heldMs: clock.heldMs
    readonly property bool ringShown: clock.ringShown
    readonly property real ringProgress: clock.ringProgress

    signal tapped()
    signal longPressed()

    function isAcceptKey(key) {
        return key === Qt.Key_Return || key === Qt.Key_Enter
    }

    // A key press of the owner's item. True when it was an Accept key (the owner marks the event accepted).
    function press(event) {
        if (!active || !isAcceptKey(event.key))
            return false
        if (event.isAutoRepeat || pressing)
            return true
        ControlState.acceptHold = hold
        clock.start()
        return true
    }

    // A key release of the owner's item. True when it was an Accept key.
    function release(event) {
        if (!isAcceptKey(event.key))
            return false
        if (event.isAutoRepeat)
            return true
        if (pressing) {
            clock.stop()
            tapped()
        }
        return true
    }

    function cancel() {
        clock.stop()
    }

    property HoldClock clock: HoldClock {
        onElapsed: hold.longPressed()
    }
}
