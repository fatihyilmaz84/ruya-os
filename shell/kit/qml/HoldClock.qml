import QtQuick
import RuyaKit

// The time a button is held: the one clock of every hold (AcceptHold, the shell's Guide button). The owner
// calls `start()` on the press and `stop()` on the release. `elapsed()` comes once, when the button is still down
// after `holdMs`; the clock has stopped by then. `ringShown` and `ringProgress` feed a HoldRing: it shows after
// `Theme.holdRingDelayMs`, the arc linear from there to `holdMs`. These are input times, not multiplied by
// `Theme.motionScale` (04 §3.4).
//
// A busy GUI thread reads a release late, and Qt stamps a key when it is read (eglfs, libinput), so a key's own time
// cannot tell a tap from a hold there. So when `holdMs` is over, the events that waited are delivered first
// (`closing`): a release among them stops the clock, and what was a tap stays one.
QtObject {
    id: clock

    property int holdMs: Theme.longPressMs
    property bool running: false
    property bool closing: false
    // Milliseconds since `start()`, only while `running`.
    property real heldMs: 0

    readonly property bool ringShown: running && heldMs >= Theme.holdRingDelayMs
    readonly property real ringProgress: ringShown
        ? Math.max(0, Math.min(1, (heldMs - Theme.holdRingDelayMs) / (holdMs - Theme.holdRingDelayMs)))
        : 0

    signal elapsed()

    function start() {
        stop()
        running = true
        travel.restart()
        limit.restart()
    }

    function stop() {
        running = false
        closing = false
        limit.stop()
        lastTurn.stop()
        travel.stop()
        heldMs = 0
    }

    property Timer limit: Timer {
        interval: clock.holdMs
        onTriggered: {
            clock.lastTurn.restart()
            clock.closing = true
        }
    }

    // Not 0: a QML timer of 0 ms can fire in the same turn of the event loop, before the keys that wait.
    property Timer lastTurn: Timer {
        interval: 1
        onTriggered: {
            clock.stop()
            clock.elapsed()
        }
    }

    property NumberAnimation travel: NumberAnimation {
        target: clock
        property: "heldMs"
        from: 0
        to: clock.holdMs
        duration: clock.holdMs
    }
}
