import QtQuick
import RuyaShell

// Steps behind "Delete" in Settings -> Manage profiles -> a person:
//
//   confirm (Cancel first) -> pin (the admin's) -> working
//
// Back or Cancel at any step aborts (aborted()). The outcome arrives as
// finished(id, status, attemptsLeft, retryAfterSecs).
QtObject {
    id: flow

    required property PinPad pad
    required property PowerConfirm confirm

    property string step: "idle"        // idle | confirm | pin | working
    readonly property bool active: step !== "idle"

    property string actorId
    property bool actorHasPin: false
    property string targetId
    property string targetName
    property int request: 0             // the call that is awaited (Profiles.deleteProfile's id)

    signal finished(string id, string status, int attemptsLeft, int retryAfterSecs)
    signal aborted()

    function startDelete(actor, hasPin, id, name) {
        if (active)
            return
        actorId = actor
        actorHasPin = hasPin
        targetId = id
        targetName = name
        step = "confirm"
        confirm.customTitle = qsTr("Delete %1?").arg(name)
        confirm.detail = qsTr("Their saved data and settings are removed. This can't be undone.")
        confirm.customConfirmName = qsTr("Delete %1").arg(name)
        confirm.open("custom")
    }

    function askPin() {
        if (!actorHasPin) {
            apply("")
            return
        }
        step = "pin"
        pad.collect(qsTr("Enter your PIN"), false)
    }

    function apply(pin) {
        step = "working"
        request = Profiles.deleteProfile(actorId, pin, targetId)
    }

    function abort() {
        step = "idle"
        aborted()
    }
    // Ends it from outside; the owner closes the question and the pad. An answer still to come is nobody's.
    function abandon() {
        if (active)
            abort()
    }

    property Connections confirmEvents: Connections {
        target: flow.confirm

        function onConfirmed() {
            if (flow.step === "confirm")
                flow.askPin()
        }
        function onClosed() {
            // Cancel and Back close the dialog without confirmed(); Confirm emits it after
            // closed(), so defer the check until it had the chance to move the step.
            Qt.callLater(() => {
                if (flow.step === "confirm")
                    flow.abort()
            })
        }
    }

    property Connections padEvents: Connections {
        target: flow.pad

        function onCollected(pin) {
            if (flow.step === "pin")
                flow.apply(pin)
        }
        function onCancelled() {
            if (flow.step === "pin")
                flow.abort()
        }
    }

    property Connections serviceEvents: Connections {
        target: Profiles

        function onDeleteFinished(id, status, attemptsLeft, retryAfterSecs, requestId) {
            if (requestId !== flow.request || flow.step !== "working" || id !== flow.targetId)
                return
            flow.step = "idle"
            flow.finished(id, status, attemptsLeft, retryAfterSecs)
        }
    }
}
