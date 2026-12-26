import QtQuick

// When to read again after a read of the door was refused (RUY-2298): a refusal says nothing of what is known already (a burst
// of signals reads more often than the door answers, "rate-limited"), so the reader keeps that and asks again. The first time
// after `shortest` ms, then each time twice as long up to `longest`, so a door that stays shut is not asked for ever at that pace.
//
//   refused()   the read was refused: `triggered` comes when it is time
//   answered()  a read was answered: nothing is waiting, and the next refusal starts at `shortest` again
Timer {
    id: again

    readonly property int shortest: 2000     // token-ok: not a visual duration: longer than the door's quota takes to refill
    readonly property int longest: 60000     // token-ok: not a visual duration
    property int refusals: 0

    function refused() {
        interval = Math.min(longest, shortest * Math.pow(2, refusals))
        refusals += 1
        restart()
    }

    function answered() {
        stop()
        refusals = 0
    }
}
