import QtQuick
import RuyaShell

// The Controllers tab's rows (T-453, 02 §1.6): who plays, each seated player with their controller (the status tray may have no
// room for them), then the pads present now, each with its battery and transport, then Controller settings. The pads are the
// service's (ListGamepads); their names, batteries and order (by name, so that a battery change never moves a row) are
// ControllerPads', as in Settings > Controllers.
HubTab {
    id: tab
    signal settingsRequested(string category)

    readonly property var pads: ControllerPads.hubPads()
    rows: [
        ...Input.players.slice().sort((a, b) => a.slot - b.slot).map(p => (
            { key: "controllers:player:" + p.slot, label: ControllerPads.playerName(p.profile), kind: "info", value: () => tab.playerText(p) })),
        ...(pads.length === 0 ? [
            { key: "controllers:none", label: qsTr("No controllers connected."), kind: "info" }
        ] : pads.map(p => ({ key: "controllers:pad:" + p.id, label: p.name, kind: "info",
                             icon: DeviceIcons.iconFor("controller", p.family, p.model),
                             value: () => tab.padText(p) }))),
        { key: "controllers:settings", label: qsTr("Controller settings"), kind: "action",
          activate: () => tab.settingsRequested("controllers") }
    ]
    // "Player 2 · Xbox Controller"; the number alone for a player with no pad.
    function playerText(p) {
        const player = ControllerPads.playerText(p.slot)
        const pad = p.held === true ? qsTr("Controller disconnected")
                                    : (ControllerPads.controllers().find(c => c.id === p.device_id)?.name ?? "")
        return pad === "" ? player : qsTr("%1 · %2").arg(player).arg(pad)
    }
    // "Battery 62 %, charging · Bluetooth": every word in `text` (04 §7), the words carry the state.
    function padText(p) {
        const battery = ControllerPads.batteryText(p.percent, p.state)
        if (p.transport !== "usb" && p.transport !== "bluetooth")
            return battery
        return qsTr("%1 · %2").arg(battery).arg(p.transport === "usb" ? qsTr("USB") : qsTr("Bluetooth"))
    }
}
