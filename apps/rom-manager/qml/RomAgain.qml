import QtQuick

// When to read again after a read of the door was refused (RUY-2298): a refusal says nothing of what is known already (a burst
// of signals reads more often than the door answers, "rate-limited"), so the reader keeps that and asks again. The first time
// after `shortest` ms, then each time twice as long up to `longest`, so a door that stays shut is not asked for ever at that pace.
// Only a read that was made because the time was up makes the wait longer: a refused one that a signal asked for starts the same
// wait again, so a burst of signals does not leave the page old for a minute.
//
//   refused()   the read was refused: `triggered` comes when it is time
//   answered()  a read was answered: nothing is waiting, and the next refusal starts at `shortest` again
//   stop()      a read is made now: it is the retry
Timer {
    id: again

    readonly property int shortest: 2000     // token-ok: not a visual duration: longer than the door's quota takes to refill
    readonly property int longest: 60000     // token-ok: not a visual duration
    // How often a read made here was refused since the last answer, and whether the read on its way is one.
    property int refusals: 0
    property bool asked: false

    onTriggered: asked = true

    function refused() {
        if (asked)
            refusals += 1
        asked = false
        interval = Math.min(longest, shortest * Math.pow(2, refusals))
        restart()
    }

    function answered() {
        stop()
        asked = false
        refusals = 0
    }
}
