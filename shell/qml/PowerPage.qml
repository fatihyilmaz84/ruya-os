import QtQuick
import RuyaShell

// Power: Sleep, Restart, Turn off. Accept goes to PowerConfirm (parented to the shell's modal layer), which asks first when
// something would be lost.
Page {
    id: page

    shadeOnBand: true

    title: qsTr("Power")
    Component.onCompleted: RunningWork.refresh()

    // What logind allows; a row stays focusable either way, so focus never gets stuck.
    function allowed(action) {
        return action === "suspend" ? Power.canSuspend : action === "restart" ? Power.canRestart : Power.canPowerOff
    }

    function request(action, name) {
        if (allowed(action))
            confirm.request(action)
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
            label: qsTr("Sleep")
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
            label: qsTr("Turn off")
            value: Power.canPowerOff ? "" : qsTr("Not available")
            onActivated: page.request("poweroff", label)
        }
    }
}
