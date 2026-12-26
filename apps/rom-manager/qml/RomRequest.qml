import QtQuick
import RuyaPlatform

// One request of the manager door that the shell answers (RUY-1410): StartImport (the shell's import sheet), Delete
// (the shell's confirm card) and Play (no card: the shell starts the game, RUY-1416). The call returns a call number; its answer carries the request the shell opened
// (`answer`, which the owner forwards from the member's Finished signal); the player's choice there comes later on
// ManageResponse for that request id and no other (this object listens to it itself). The state it keeps:
//
//   begin(call)   the owner made the call: `problem` is cleared and the call is awaited
//   open          a call or a request is outstanding (an owner whose second Accept must do nothing asks it first)
//   problem       the status word of a refusal, "" when there is none: the call's own answer, or the request's outcome
//                 (the player cancelling is none: `cancelled` is no error)
//   taken         the door took the call: a `problem` is then what became of the request, not the answer to the call ("busy" is
//                 another request of this app before it, a job that runs after it)
//   outcome(status, job)   the request ended on ManageResponse: "ok" (job: an import's job id), "cancelled" or a refusal
//
// The owner calls `begin(RomsManage.<member>(...))`. Only the call it began counts, and only the request that call
// opened: an answer or a response for any other is dropped.
QtObject {
    id: req

    property int call: 0
    property string request: ""
    property string problem: ""
    property bool taken: false
    readonly property bool open: call !== 0 || request !== ""

    signal outcome(string status, string job)

    function begin(number) {
        problem = ""
        taken = false
        call = number
    }

    // The member's answer: `call` is the number it returned. A refusal is `problem`; "ok" carries the request id.
    function answer(number, status, requestId) {
        if (number !== call)
            return
        call = 0
        taken = status === "ok"
        if (taken)
            request = requestId
        else
            problem = status
    }

    property Connections door: Connections {
        target: RomsManage

        function onManageResponse(requestId, status, job) {
            if (requestId !== req.request || requestId === "")
                return
            req.request = ""
            if (status !== "ok" && status !== "cancelled")
                req.problem = status
            req.outcome(status, job)
        }
    }
}
