import QtQuick
import RuyaShell

// Power: Suspend, Restart, Power off. Accept opens the confirmation (PowerConfirm, parented
// to the shell's modal layer); only Confirm reaches systemd-logind through Power.
Page {
    id: page

    title: qsTr("Power")

    // What logind allows; a row stays focusable either way, so focus never gets stuck.
    function allowed(action) {
        return action === "suspend" ? Power.canSuspend : action === "restart" ? Power.canRestart : Power.canPowerOff
    }

    function request(action, name) {
        if (allowed(action))
            confirm.open(action)
        else
            Notifications.show(qsTr("%1: %2").arg(name).arg(qsTr("Not available")), "warning")   // toast-ok: the power action's label and its value
    }

    PowerConfirm {
        id: confirm
        objectName: "powerConfirmDialog"
        parent: page.overlay
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        u: page.u
    }

    SettingsPane {
        id: pane
        objectName: "powerPane"
        anchors.fill: parent
        focus: true
        u: page.u
        onExitRequested: page.backRequested()

        SettingRow {
            objectName: "powerSuspend"
            kind: "action"
            dimmed: !Power.canSuspend
            u: page.u
            label: qsTr("Suspend")
            value: Power.canSuspend ? "" : qsTr("Not available")
            onActivated: page.request("suspend", label)
        }
        SettingRow {
            objectName: "powerRestart"
            kind: "action"
            dimmed: !Power.canRestart
            u: page.u
            label: qsTr("Restart")
            value: Power.canRestart ? "" : qsTr("Not available")
            onActivated: page.request("restart", label)
        }
        SettingRow {
            objectName: "powerOff"
            kind: "action"
            dimmed: !Power.canPowerOff
            u: page.u
            label: qsTr("Power off")
            value: Power.canPowerOff ? "" : qsTr("Not available")
            onActivated: page.request("poweroff", label)
        }
    }
}
