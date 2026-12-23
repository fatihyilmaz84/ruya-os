import QtQuick
import RuyaPlatform

// One game as the door lists it (ListEntries with the filter {ids: [id]}, RUY-1410): what the game page reads. One call
// when the page opens, and one more when EntriesChanged names the id as changed (or says "list again": all three lists
// empty); never a call per member, a ManageEntry carries them all.
//
//   record   the ManageEntry (id, title, system, region, hashes, members, discs, available, identified, match, added,
//            missing, art), null until the first answer
//   loaded   the first answer has come
//   gone     the game is not in the library any more: EntriesChanged names it as removed, or the door answers with no
//            record for it. The page asks the frame to take it away
//   problem  "failed" or "not-allowed" when the last answer was neither ok nor a reason to wait, else ""; an answer after
//            the first leaves the record as it was (the page shows its own failed state only while `loaded` is false)
//   status   the status word of the last answer ("" before the first), as the service sent it
//
//   stale    a game that was read once and whose last answer was refused: the record may be out of date
//
// A stale record is read again by itself once, `retryAfterMs` after the refusal (not for "not-allowed", which no wait
// mends), and by the page when it is shown again (RUY-1627): no loop, so a refusal of that read waits for the next one.
//
// Only the newest call counts: a reply to an older call is dropped (RomLibrary's rule), so a slow answer never replaces
// a newer one. The record is replaced as a whole; a page that keeps what it shows by the member's name keeps its focus.
QtObject {
    id: entry

    property string entryId
    property var record: null
    property bool loaded: false
    property bool gone: false
    property string status: ""
    readonly property string problem: status === "" || status === "ok" ? "" : (status === "not-allowed" ? "not-allowed" : "failed")

    readonly property bool stale: loaded && problem !== ""
    property int retryAfterMs: 3000

    // The newest call, 0 while none is open.
    property int call: 0
    // The newest call is the automatic one: its refusal asks for no other.
    property bool automatic: false

    function reload(byItself) {
        retry.stop()
        automatic = byItself === true
        call = RomsManage.listEntries({ ids: [entryId] }, 0, 1)
    }

    property Connections door: Connections {
        target: RomsManage

        function onListEntriesFinished(reply, status, records) {
            if (reply !== entry.call)
                return
            entry.call = 0
            entry.status = status
            if (status !== "ok") {
                if (entry.loaded && status !== "not-allowed" && !entry.automatic)
                    entry.retry.restart()
                return
            }
            if (records.length === 0) {
                entry.gone = true
            } else {
                entry.record = records[0]
                entry.loaded = true
            }
        }

        function onEntriesChanged(added, removed, changed) {
            if (removed.includes(entry.entryId))
                entry.gone = true
            else if (changed.includes(entry.entryId) || (added.length === 0 && removed.length === 0 && changed.length === 0))
                entry.reload()
        }
    }

    property Timer retry: Timer {
        interval: entry.retryAfterMs
        onTriggered: entry.reload(true)
    }

    Component.onCompleted: reload()
}
