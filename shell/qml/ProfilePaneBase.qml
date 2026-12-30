pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// What the profile panes share (T-315): Settings -> My profile (MyProfilePane), Settings -> Manage
// profiles (ManageProfilesPane) and a managed profile's page (ManagedProfilePage, RUY-715). It
// holds the signed-in profile (`me`, `isAdmin`), the full-screen PIN pad and delete confirmation those panes
// open, the delete flow behind them, the one-line result message, and how focus returns
// to the row a modal came from. The panes only declare their rows (and a Text for `message`
// as their last child); each reacts to manageFlow.finished.
SettingsPane {
    id: pane

    // Full-screen layer for the PIN pad and the confirmation (set by the shell through the page).
    property Item overlay

    // The modals get objectNames from this, so the two panes (both alive at once) don't share any.
    property string namePrefix: "profiles"

    readonly property var me: Profiles.active
    readonly property string myRole: me.role ?? ""
    readonly property bool isAdmin: myRole === "admin"

    // The modals (PIN pad, delete confirmation) are built on the first modal this
    // pane opens (beginModal, T-349), both at once: the delete flow uses them together.
    property bool modalsBuilt: false
    readonly property PinPad pad: padSlot.item as PinPad
    readonly property ProfileManageFlow manageFlow: flow

    property string message: ""
    property bool messageIsError: false

    // Where focus returns after a modal closes, and the row to use when that row is gone
    // (e.g. "Remove my PIN" after the PIN was removed).
    property Item returnTo: null
    property Item fallbackRow: null

    function roleText(role) {
        return role === "admin" ? qsTr("Admin") : role === "guest" ? qsTr("Guest") : qsTr("Standard")
    }

    function describe(status, attemptsLeft, retryAfterSecs) {
        return ProfileStatus.describe(status, attemptsLeft, retryAfterSecs)
    }

    function report(text, isError) {
        message = text
        messageIsError = isError
    }

    function beginModal() {
        returnTo = Window.activeFocusItem
        modalsBuilt = true
    }
    function restoreFocus() {
        const target = returnTo
        if (target && target.visible && target.enabled)
            takeFocus(target)
        Qt.callLater(keepFocus)
    }
    // Focus is never lost: if the row that had it is gone, go to the fallback row, else the
    // first row. Does nothing while a modal (PIN pad, confirmation) holds focus, since then the pane
    // is not active.
    function keepFocus() {
        if (!activeFocus)
            return
        if (!focusableRows().some(r => r.activeFocus))
            (fallbackRow && fallbackRow.visible ? fallbackRow : focusableRows()[0])?.forceActiveFocus()
        ensureFocusedVisible()
    }

    // The deletion of another profile (an admin's, from its page in ManagedProfilePage).
    function startDelete(id, name) {
        report("", false)
        beginModal()
        flow.startDelete(Profiles.activeProfile, me.hasPin ?? false, id, name)
    }

    // Another person, or the same one with another role: what was begun here ends, with what it holds and what it said (the pad
    // closes itself).
    function abandon() {
        flow.abandon()
        const confirm = confirmSlot.item as PowerConfirm
        if (confirm?.shown)
            confirm.close()
        report("", false)
    }
    Connections {
        target: Profiles
        function onPersonChanged() { pane.abandon() }
    }

    // Each modal sits in a Loader on the overlay, which sizes it (T-349, shell/PATTERNS.md).
    Loader {
        id: padSlot
        parent: pane.overlay
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        active: pane.modalsBuilt
        sourceComponent: Component {
            PinPad {
                objectName: pane.namePrefix + "PinPad"
                u: pane.u
                owner: pane
                onClosed: pane.restoreFocus()
            }
        }
    }

    Loader {
        id: confirmSlot
        parent: pane.overlay
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        active: pane.modalsBuilt
        sourceComponent: Component {
            PowerConfirm {
                objectName: pane.namePrefix + "DeleteConfirm"
                u: pane.u
                onClosed: pane.restoreFocus()
            }
        }
    }

    ProfileManageFlow {
        id: flow
        pad: pane.pad
        confirm: confirmSlot.item as PowerConfirm
        onAborted: pane.restoreFocus()
    }
}
