import QtQuick
import RuyaShell

// Settings -> Manage profiles -> Add profile (04 §5.15, RUY-2128): the popup with the name and "Protect with a PIN", and the
// keyboard and PIN pad it needs. ProfileAddFlow has the steps after Create profile. A profile made here is Standard (RUY-716).
// The name and the switch are kept while this object lives (Settings is open), so they are there again after a Cancel; a
// created profile and another admin, or none, clear them (`adminId`).
FormSheet {
    id: sheet

    // The signed-in admin, "" for anybody else: changes on a switch, a lock and a lost role, never when only the list is told
    // again. The popup, its keyboard and its pad belong to that admin.
    readonly property string adminId: Profiles.active.role === "admin" ? Profiles.activeProfile : ""
    onAdminIdChanged: reset()

    property string newName: ""
    property bool newUsePin: false

    readonly property alias flow: addFlow

    title: qsTr("Add profile")
    acceptText: qsTr("Create profile")
    busyText: qsTr("Creating…")
    acceptDimmed: newName === ""
    busy: addFlow.step === "creating"
    cardShown: !pinPad.shown && !nameEntry.shown

    onRefused: say(qsTr("Enter a name first."))
    onAccepted: {
        line = ""
        addFlow.start(Profiles.active, newName, newUsePin)
    }
    onClosed: line = ""

    function say(text) {
        Sfx.error()
        line = text
    }

    function clearForm() {
        newName = ""
        newUsePin = false
    }

    // The sheet first: it has the focus to give back, and then the pad and the keyboard have none.
    function reset() {
        clearForm()
        close()
        addFlow.abandon()
        addFlow.givenUp = 0
        if (pinPad.shown)
            pinPad.close()
        if (nameEntry.shown)
            nameEntry.close()
    }

    ProfileAddFlow {
        id: addFlow
        pad: pinPad
        canAsk: sheet.activeFocus
        onAborted: sheet.focusAccept()
        // The draft was that profile's, unless another name stands there by now or its creation is under way again.
        onMadeLate: name => {
            if (!addFlow.active && sheet.newName === name)
                sheet.clearForm()
        }
        onFinished: (status, attemptsLeft, retryAfterSecs) => {
            if (status === "ok") {
                const created = sheet.newName
                sheet.clearForm()
                sheet.close()
                Notifications.showNamed(NamedToasts.profileCreated, created, "success")
            } else {
                sheet.say(ProfileStatus.describeCreate(status, attemptsLeft, retryAfterSecs, sheet.newName))
                if (status === "name-taken")
                    sheet.focusRow(nameRow)
            }
        }
    }

    SettingRow {
        id: nameRow
        objectName: "rowNewName"
        kind: "page"
        u: sheet.du
        label: qsTr("Name")
        value: sheet.newName !== "" ? sheet.newName : qsTr("Not set")
        onActivated: nameEntry.open(qsTr("Name"), sheet.newName, { maxLength: 32, layout: "text" })
    }
    ToggleRow {
        id: pinRow
        objectName: "rowNewPin"
        u: sheet.du
        label: qsTr("Protect with a PIN")
        checked: sheet.newUsePin
        onToggled: checked => {
            sheet.newUsePin = checked
            sheet.line = ""
            pinRow.checked = Qt.binding(() => sheet.newUsePin)      // the switch's own flip took the binding
        }
    }

    above: [
        TextEntry {
            id: nameEntry
            objectName: "profileNameEntry"
            anchors.fill: parent
            u: sheet.u
            scrimShown: false
            onAccepted: text => {
                sheet.newName = text.trim()
                sheet.line = ""
                sheet.focusAfter(nameRow)
            }
            onCancelled: sheet.focusRow(nameRow)
        },
        PinPad {
            id: pinPad
            objectName: "profilesPinPad"
            anchors.fill: parent
            u: sheet.u
            scrimShown: false
        }
    ]
}
