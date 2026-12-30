pragma Singleton
import QtQuick

// One user-facing message per Profiles1 status (api/dbus/org.ruyaos.Profiles1.xml), shared by
// Settings -> Profiles and the first-boot setup.
QtObject {
    // The sentence of a status the player can act on; "" for `failed` and any status not listed.
    // `name` is the name that was asked for: only "name-taken" says it, cut as a toast does, so the sentence stays whole.
    function known(status, attemptsLeft, retryAfterSecs, name) {
        switch (status) {
        case "wrong-pin":
            return attemptsLeft > 0 ? qsTr("Wrong PIN. %n attempt(s) left.", "", attemptsLeft) : qsTr("Wrong PIN.")
        case "locked-out":
            return retryAfterSecs > 0 ? qsTr("Too many attempts. Try again in %1 s.").arg(retryAfterSecs)
                                      : qsTr("Too many attempts. Try again later.")
        case "pin-required":
            return qsTr("A PIN is required.")
        case "unknown-profile":
            return qsTr("That profile no longer exists.")
        case "invalid":
            return qsTr("That isn't allowed. Check the name and the PIN (4 to 6 digits).")
        case "name-taken":
            return name ? qsTr("Someone here is already called %1.").arg(Notifications.named(name)) : ""
        case "not-allowed":
            return qsTr("Only an admin can do that.")
        default:
            return ""
        }
    }

    function describe(status, attemptsLeft, retryAfterSecs, name) {
        return known(status, attemptsLeft, retryAfterSecs, name) || qsTr("Something went wrong. Please try again.")
    }

    // A CreateProfile that did not make the profile (RUY-1347): `failed` and any other status
    // without a sentence say what happened and what to do, no code (04 section 6); `detail` has it.
    // `name` is the name that was asked for.
    function describeCreate(status, attemptsLeft, retryAfterSecs, name) {
        return known(status, attemptsLeft, retryAfterSecs, name) || qsTr("The profile could not be created. Try again.")
    }

    // An UpdateProfile that changed nothing (04 section 5.19): only a name that is in use has words of its own. `name` is
    // the name that was asked for.
    function describeUpdate(status, name) {
        return (status === "name-taken" ? known(status, 0, 0, name) : "") || qsTr("Could not save the change. Try again.")
    }

    // The details line under such a message: the status itself, for a support question; "" for a
    // status that has its own sentence.
    function detail(status) {
        return status && !known(status, 0, 0) ? qsTr("Details: %1").arg(status) : ""
    }
}
