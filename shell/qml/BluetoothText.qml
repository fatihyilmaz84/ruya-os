pragma Singleton
import QtQuick

// What a Bluetooth service status says in words (T-301): the one mapping the Bluetooth pane
// (a toast after a failed pair, connect or disconnect) and the controller pairing screen (the reason
// under a pad that failed) both use, so a new status is added once. `subject` is "device" (the pane,
// any kind) or "controller" (the pairing screen, which only ever deals with pads); it changes the
// noun and nothing else.
//
// The statuses are the ones of api/dbus/org.ruyaos.Devices1.xml: "pairing-failed", "timeout",
// "unavailable", "unknown-device", "not-confirmed"; anything else (including "failed") gets the plain "could not ..."
// of the operation.
QtObject {
    id: text

    // The adapter as a person knows it: the service says "usb" or "built-in" when the two differ, else "hciN" (04 section 6).
    function adapterWords(token, subject) {
        if (token === "usb") {
            if (subject) {
                //: Starts the toast title "%1 is off": the USB adapter is the SUBJECT, the one that is off (capital T).
                return qsTr("The USB adapter")
            }
            //: Ends the line "Bluetooth uses %1." under the toast: the USB adapter is the OBJECT, the one in use (lower-case t).
            return qsTr("the USB adapter")
        }
        if (token === "built-in") {
            if (subject) {
                //: Starts the toast title "%1 is off": the built-in adapter is the SUBJECT, the one that is off (capital T).
                return qsTr("The built-in adapter")
            }
            //: Ends the line "Bluetooth uses %1." under the toast: the built-in adapter is the OBJECT, the one in use (lower-case t).
            return qsTr("the built-in adapter")
        }
        return token
    }

    // "unavailable" while Bluetooth is on: the console's main adapter is off and another one is on (RUY-21),
    // so the adapter is named. { title, detail }: the toast's title and its next step (04 section 6).
    function unavailableParts() {
        if (Bluetooth.primaryAdapterOff !== "" && Bluetooth.adapterInUse !== "") {
            const off = adapterWords(Bluetooth.primaryAdapterOff, true)
            const inUse = adapterWords(Bluetooth.adapterInUse, false)
            return {
                //: A toast title. %1: the adapter that is off ("The USB adapter", or a name such as "hci1"). Names such as hci0 stay as they are.
                title: qsTr("%1 is off").arg(off),
                //: The line under "%1 is off". %1: the adapter in use ("the built-in adapter" or "hci0").
                detail: qsTr("Bluetooth uses %1.").arg(inUse)
            }
        }
        return { title: qsTr("Bluetooth is off"), detail: "" }
    }

    // A { title, detail } as the one sentence a status line shows ("Pairing failed. Try again."): the title has no
    // full stop (04 section 6), the detail keeps its own.
    function sentence(parts) {
        return parts.detail === "" ? parts.title + "." : parts.title + ". " + parts.detail
    }

    function unavailableText() {
        return sentence(unavailableParts())
    }

    // What a toast says of a failed operation: { title, detail }, the title one sentence with no full stop and the
    // next step in the detail line.
    function toast(op, status, subject) {
        const pad = subject === "controller"
        switch (status) {
        case "pairing-failed":
            return { title: qsTr("Pairing failed"),
                     detail: pad ? qsTr("Put the controller in pairing mode again.")
                                 : qsTr("Put the device in pairing mode and try again.") }
        case "timeout":
            return { title: pad ? qsTr("The controller did not answer") : qsTr("The device did not answer"), detail: "" }
        case "unavailable":
            return unavailableParts()
        case "not-confirmed":
            return { title: qsTr("That keyboard was not confirmed"), detail: "" }
        case "unknown-device":
            return { title: pad ? qsTr("The controller went away") : qsTr("That device is no longer available"), detail: "" }
        }
        if (op === "pair")
            return { title: pad ? qsTr("Could not pair the controller") : qsTr("Could not pair the device"), detail: "" }
        return { title: op === "disconnect" ? qsTr("Could not disconnect") : qsTr("Could not connect"), detail: "" }
    }

    // The same words as one sentence, for the line under a pad on the pairing screen.
    function statusText(op, status, subject) {
        return sentence(toast(op, status, subject))
    }
}
