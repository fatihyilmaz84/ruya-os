import QtQuick
import RuyaShell

// Steps behind "Create profile": [new PIN, entered twice] -> [the signed-in admin's PIN] -> createProfile.
// Non-visual; ProfileAddSheet owns the form (name, look, PIN yes/no) and the PinPad.
//
//   idle -> newPin (with a PIN only) -> adminPin -> creating -> idle
//                                          ^            |
//                                          +-- wrong PIN, lockout: that pad again, with what the service said
//
// The new PIN lives here only from its second entry until the profile is made or refused: forget() drops it on every
// other way out (Back on a pad, the screen saver, abandon()). Every other answer arrives as
// finished(status, attemptsLeft, retryAfterSecs). After aborted() or abandon() the answer that still comes is nobody's.
QtObject {
    id: flow

    required property PinPad pad
    // The popup has the focus. Without it (the power card came over it) a refused PIN opens no pad, which would take the
    // keys: it is told as any other error.
    required property bool canAsk

    property string step: "idle"
    readonly property bool active: step !== "idle"

    property string adminId
    property string adminName
    property string name
    property var look: ({})             // { avatar, color }, as CreateProfile takes them
    property string newPin
    property int request: 0             // the CreateProfile whose answer is awaited; 0: none
    // The one given up under the screen saver, while its answer may still come, and its name.
    property int givenUp: 0
    property string givenUpName

    signal finished(string status, int attemptsLeft, int retryAfterSecs)
    signal aborted()
    signal madeLate(string name)        // the profile that was given up was made after all

    // `admin`: the signed-in admin's profile.
    function start(admin, name, usePin, look) {
        if (active)
            return
        adminId = admin.id
        adminName = admin.name
        flow.name = name
        flow.look = look
        if (usePin) {
            step = "newPin"
            pad.collect(qsTr("Choose a PIN for %1"), true, name)
        } else {
            askAdminPin("", 0)
            askLockout()
        }
    }

    function askAdminPin(message, lockSecs) {
        step = "adminPin"
        pad.collect(qsTr("%1, enter your PIN"), false, adminName, { admin: adminId, message: message, lockSecs: lockSecs })
    }
    // The admin may be locked out already, from a sign-in: the pad then opens on the countdown.
    function askLockout() {
        Profiles.askAdminLockout(adminId)
    }

    function forget() {
        step = "idle"
        newPin = ""
        request = 0
    }
    // Ends it from outside (a lock, a profile switch); the owner closes the pad.
    function abandon() {
        if (!active)
            return
        forget()
        aborted()
    }

    property Connections padEvents: Connections {
        target: flow.pad

        function onCollected(pin, admin) {
            if (flow.step === "newPin") {
                flow.newPin = pin
                flow.askAdminPin("", 0)
                flow.askLockout()
            } else if (flow.step === "adminPin") {
                flow.step = "creating"
                flow.request = Profiles.createProfile(admin, pin,
                                                      Object.assign({ name: flow.name, role: "standard" }, flow.look), flow.newPin)
            }
        }
        function onCancelled() { flow.abandon() }
    }

    // While the profile is being made no pad is up to close itself: a wrong PIN would open one under the screen saver.
    property Connections idleEvents: Connections {
        target: IdleClock

        function onSaverStarted() {
            if (flow.request !== 0) {
                flow.givenUp = flow.request
                flow.givenUpName = flow.name
            }
            flow.abandon()
        }
    }

    property Connections serviceEvents: Connections {
        target: Profiles

        function onCreateFinished(status, id, attemptsLeft, retryAfterSecs, requestId) {
            if (flow.givenUp !== 0 && requestId === flow.givenUp) {
                flow.givenUp = 0
                if (status === "ok")
                    flow.madeLate(flow.givenUpName)
                return
            }
            if (requestId !== flow.request)
                return
            flow.request = 0
            if (status === "wrong-pin" && flow.canAsk) {
                flow.askAdminPin(ProfileStatus.describe(status, attemptsLeft, retryAfterSecs), 0)
            } else if (status === "locked-out" && flow.canAsk) {
                flow.askAdminPin("", retryAfterSecs)
            } else {
                flow.forget()
                flow.finished(status, attemptsLeft, retryAfterSecs)
            }
        }
    }
}
