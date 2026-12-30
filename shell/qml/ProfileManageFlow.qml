import QtQuick
import RuyaShell

// Steps behind "Rename" and "Delete" in Settings -> Profiles:
//
//   rename: name (TextEntry) -> working (no PIN: the signed-in profile changes it, RUY-74)
//   delete: confirm (Cancel first) -> pin (the admin's) -> working
//
// Back or Cancel at any step aborts (aborted()). The outcome arrives as
// finished(kind, id, status, attemptsLeft, retryAfterSecs), kind "rename" or "delete".
QtObject {
    id: flow

    required property PinPad pad
    required property TextEntry entry
    required property PowerConfirm confirm

    property string step: "idle"        // idle | name | confirm | pin | working
    readonly property bool active: step !== "idle"

    property string kind                // "rename" | "delete"
    property string actorId
    property bool actorHasPin: false
    property string targetId
    property string targetName
    property string newName
    property int request: 0             // the call that is awaited (Profiles.updateProfile's or deleteProfile's id)

    signal finished(string kind, string id, string status, int attemptsLeft, int retryAfterSecs)
    signal aborted()

    function startRename(id, currentName) {
        if (active)
            return
        kind = "rename"
        targetId = id
        targetName = currentName
        step = "name"
        entry.open(qsTr("Profile name"), currentName, { maxLength: 32, layout: "text" })
    }

    function startDelete(actor, hasPin, id, name) {
        if (active)
            return
        kind = "delete"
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
    // Ends it from outside; the owner closes the keyboard, the question and the pad. An answer still to come is nobody's.
    function abandon() {
        if (active)
            abort()
    }

    property Connections entryEvents: Connections {
        target: flow.entry

        function onAccepted(text) {
            if (flow.step !== "name")
                return
            flow.newName = text.trim()
            flow.step = "working"
            flow.request = Profiles.updateProfile(flow.targetId, { name: flow.newName })
        }
        function onCancelled() {
            if (flow.step === "name")
                flow.abort()
        }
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

        function onUpdateFinished(id, status, requestId) {
            if (requestId === flow.request)
                flow.done("rename", id, status, 0, 0)
        }
        function onDeleteFinished(id, status, attemptsLeft, retryAfterSecs, requestId) {
            if (requestId === flow.request)
                flow.done("delete", id, status, attemptsLeft, retryAfterSecs)
        }
    }

    function done(which, id, status, attemptsLeft, retryAfterSecs) {
        if (step !== "working" || which !== kind || id !== targetId)
            return
        step = "idle"
        finished(which, id, status, attemptsLeft, retryAfterSecs)
    }
}
