import QtQuick
import RuyaPlatform

// Files entries under a system (RomsManage.SetSystem, RUY-1872): any number of them, in calls of at most 500 (the door's
// limit), one after another. It stops at the first refusal: what it has not asked for yet is not touched, and the page
// keeps it chosen.
//
//   begin(ids, systemId)   starts; `open` until `finished(status)`: "ok" when every call was answered, else the status word
//                          of the call that was refused
//   filed                  how many entries the calls filed
//   kept                   the records of those they did not file ({ id, reason, twin, twin_title }), of every call
//   waiting                the ids that no answered call has: none after "ok"
//
// docs/developers/rom-manager-door.md shows this code: its sample is checked against this file.
QtObject {
    id: filing

    property string system: ""
    property var waiting: []
    property var asked: []
    property var kept: []
    property int filed: 0
    property int call: 0
    readonly property bool open: call !== 0

    signal finished(string status)

    function begin(ids, systemId) {
        system = systemId
        waiting = ids
        kept = []
        filed = 0
        next()
    }

    function next() {
        asked = waiting.slice(0, 500)
        call = RomsManage.setSystem(asked, system)
    }

    property Connections door: Connections {
        target: RomsManage

        function onSetSystemFinished(call, status, kept) {
            if (call !== filing.call)
                return
            filing.call = 0
            if (status === "ok") {
                filing.kept = filing.kept.concat(kept)
                filing.filed += filing.asked.length - kept.length
                filing.waiting = filing.waiting.slice(filing.asked.length)
            }
            if (status === "ok" && filing.waiting.length > 0)
                filing.next()
            else
                filing.finished(status)
        }
    }
}
