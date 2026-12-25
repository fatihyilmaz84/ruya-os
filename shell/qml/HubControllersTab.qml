import QtQuick
import RuyaShell

// The Controllers tab's rows (T-453, 02 §1.6): the pads present now, each with its battery and transport, then Controller
// settings. The pads are the service's (ListGamepads); their names, batteries and order (by name, so that a battery change
// never moves a row) are ControllerPads', as in Settings > Controllers.
HubTab {
    id: tab
    signal settingsRequested(string category)

    title: qsTr("Controllers")
    readonly property var pads: ControllerPads.hubPads()
    rows: [
        ...(pads.length === 0 ? [
            { key: "controllers:none", label: qsTr("No controllers connected."), kind: "info" }
        ] : pads.map(p => ({ key: "controllers:pad:" + p.id, label: p.name, kind: "info",
                             icon: DeviceIcons.iconFor("controller", p.family, p.model),
                             value: () => tab.padText(p) }))),
        { key: "controllers:settings", label: qsTr("Controller settings"), kind: "action",
          activate: () => tab.settingsRequested("controllers") }
    ]
    // "Battery 62 %, charging · Bluetooth": every word in `text` (04 §7), the words carry the state.
    function padText(p) {
        const battery = ControllerPads.batteryText(p.percent, p.state)
        if (p.transport !== "usb" && p.transport !== "bluetooth")
            return battery
        return qsTr("%1 · %2").arg(battery).arg(p.transport === "usb" ? qsTr("USB") : qsTr("Bluetooth"))
    }
}
