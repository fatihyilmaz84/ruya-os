import QtQuick
import RuyaPlatform

// Deletes entries through the app's delete door (RomsManage.Delete; RUY-1907, RUY-1872): any number of them, in requests of at
// most 500 (the door's limit), one after another. The shell answers each with its own confirm card (the app draws none), and the
// next goes only after the player confirmed the one before. Settings' Remove all and the page of the files that need a system use it.
//
//   begin(ids)        starts; `open` until `finished(status)`: "ok" when every request was confirmed, "cancelled" when the
//                     player said no to one, else the status word that stopped it
//   removed(ids)      one request's entries are gone
QtObject {
    id: removal

    property bool open: false
    property var waiting: []
    property var asked: []

    signal removed(var ids)
    signal finished(string status)

    function begin(ids) {
        waiting = ids
        open = true
        next()
    }

    function next() {
        if (waiting.length === 0) {
            end("ok")
            return
        }
        asked = waiting.slice(0, 500)
        waiting = waiting.slice(500)
        request.begin(RomsManage.deleteEntries(asked))
    }

    function end(status) {
        waiting = []
        asked = []
        open = false
        finished(status)
    }

    property RomRequest request: RomRequest {
        onProblemChanged: {
            if (problem !== "")
                removal.end(problem)
        }
        onOutcome: status => {
            if (status === "ok") {
                removal.removed(removal.asked)
                removal.next()
            } else if (status === "cancelled") {
                removal.end(status)
            }
        }
    }

    property Connections door: Connections {
        target: RomsManage

        function onDeleteEntriesFinished(call, status, request) {
            removal.request.answer(call, status, request)
        }
    }
}
