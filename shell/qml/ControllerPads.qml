pragma Singleton
import QtQuick
import RuyaShell

// The connected controllers as the shell shows them, in one place (RUY-39): the Ruya Hub's
// Controllers tab (02 §1.6) and Settings > Controllers name a pad and say its battery the same
// way. Two sources:
//  - hubPads(): the pads of Devices1 (Bluetooth.gamepads, by Bluetooth address or USB port) with the
//    Bluetooth alias and the battery of UPower or BlueZ (the address match and the like-pad
//    tie-break of T-359);
//  - controllers(): the pads of Input1.ListDevices (stable ids, no address on the bus, 06 §4.1),
//    each matched to the one hub pad with the same kernel name and connection when exactly one of
//    each exists, so it gets the alias and the battery; otherwise its own record's name and battery.
QtObject {
    id: pads

    // Words for a pad's battery (04 §7: the words carry the state, all in `text`).
    // state: "charging" | "full" | "discharging" | "" (UPower's, or the record's).
    function batteryText(percent, state) {
        if (percent < 0)
            return qsTr("Battery not reported")
        if (state === "full")
            return qsTr("Battery full")
        if (state === "charging")
            return qsTr("Battery %1 %, charging").arg(percent)
        if (percent <= 15)
            return qsTr("Battery %1 %, low").arg(percent)
        return qsTr("Battery %1 %").arg(percent)
    }

    // "Bluetooth" | "USB" | "" (another connection has no word).
    function connectionText(connection) {
        return connection === "usb" ? qsTr("USB") : connection === "bluetooth" ? qsTr("Bluetooth") : ""
    }

    // The Hub's pads (a name alike another connected pad's gets its number): [{ id, name, rawName, family, model, transport, percent, state }], by name then id.
    function hubPads() {
        const batteries = Batteries.devices.filter(b => b.kind === "controller")
        const used = ({})
        const pads = []
        for (const g of Bluetooth.gamepads) {
            const bt = g.transport === "bluetooth"
            const id = bt ? String(g.id).toLowerCase() : g.id
            const paired = bt ? Bluetooth.devices.find(d => String(d.id).toLowerCase() === id) : undefined
            const battery = bt ? batteries.find(b => String(b.address ?? "").toLowerCase() === id) : undefined
            if (battery)
                used[battery.id] = true
            pads.push({ id: id,
                        name: DeviceIcons.gamepadBase(g) + DeviceIcons.padNumbers.tail(g.id),
                        nameBase: DeviceIcons.gamepadBase(g), nameTail: DeviceIcons.padNumbers.tail(g.id),
                        rawName: g.name,
                        family: g.family !== "" && g.family !== "generic" ? g.family
                                : (paired && paired.family ? paired.family : g.family),
                        model: (g.model ?? "") !== "" ? g.model : (paired ? (paired.model ?? "") : ""),
                        transport: g.transport,
                        btId: paired ? paired.id : "",
                        percent: battery ? battery.percent : (paired && paired.battery >= 0 ? paired.battery : -1),
                        state: battery ? battery.state : "" })
        }
        for (const p of pads) {
            if (p.transport === "bluetooth" || p.percent >= 0 || p.family === "" || p.family === "generic")
                continue
            const alike = pads.filter(q => q.transport !== "bluetooth" && q.percent < 0 && q.family === p.family)
            const spare = batteries.filter(b => !used[b.id] && String(b.address ?? "") === "" && b.family === p.family)
            if (alike.length === 1 && spare.length === 1) {
                used[spare[0].id] = true
                p.percent = spare[0].percent
                p.state = spare[0].state
            }
        }
        pads.sort((a, b) => a.name < b.name ? -1 : a.name > b.name ? 1 : (a.id < b.id ? -1 : a.id > b.id ? 1 : 0))
        return pads
    }

    // Input1's pads as rows: [{ id, name, family, model, connection, btId (the matched Bluetooth device's id, "" for USB or no match), layout, percent, state, slot }], sorted by
    // player (slot 1..n; none last), then name, then id.
    function controllers() {
        const devices = Input.devices
        const hub = hubPads()
        const key = d => DeviceIcons.plain(d).toLowerCase()
        const out = devices.map(d => {
            const twins = devices.filter(x => x.connection === d.connection && key(x.name) === key(d.name))
            const match = hub.filter(p => p.transport === d.connection && key(p.rawName) === key(d.name))
            const hubPad = twins.length === 1 && match.length === 1 ? match[0] : null
            const own = d.battery >= 0
            const nameBase = hubPad ? hubPad.nameBase : DeviceIcons.plain(d.name)
            const nameTail = hubPad ? hubPad.nameTail : DeviceIcons.inputNumbers.tail(d.id)
            return { id: d.id,
                     name: nameBase + nameTail,
                     nameBase: nameBase,
                     nameTail: nameTail,
                     family: d.family !== "generic" ? d.family : (hubPad ? hubPad.family : ""),
                     model: (d.model ?? "") !== "" ? d.model : (hubPad ? hubPad.model : ""),
                     connection: d.connection,
                     btId: hubPad ? hubPad.btId : "",
                     layout: d.layout ?? "",
                     percent: own ? d.battery : (hubPad ? hubPad.percent : -1),
                     state: own ? (d.charging ? "charging" : (d.battery >= 100 ? "full" : "discharging"))
                                : (hubPad ? hubPad.state : ""),
                     slot: d.slot ?? 0 }
        })
        const rank = s => s > 0 ? s : 1000
        out.sort((a, b) => rank(a.slot) - rank(b.slot) || (a.name < b.name ? -1 : a.name > b.name ? 1 : 0)
                           || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0))
        return out
    }

    // "Bluetooth · Battery 62 %, charging": the connection word, then the battery (no " · " without a word).
    function detailText(p) {
        const connection = connectionText(p.connection)
        const battery = batteryText(p.percent, p.state)
        return connection === "" ? battery : qsTr("%1 · %2").arg(connection).arg(battery)
    }

    // "Player 2", or "" when the record has no player (slot 0, before T-264).
    function playerText(slot) {
        return slot > 0 ? qsTr("Player %1").arg(slot) : ""
    }

    // The name of a seated player's profile, a temporary guest's too; it follows a rename.
    function playerName(profile) {
        const record = Profiles.profiles.find(p => p.id === profile)
        if (record)
            return record.name
        const guest = Profiles.guests.find(g => g.id === profile)
        return !guest ? Profiles.nameOf(profile) : guest.number <= 1 ? qsTr("Guest") : qsTr("Guest %1").arg(guest.number)
    }

    // "Controller disconnected", naming the pad, once per departure: pages about the same pad that are
    // stacked (the controller page, its Controls in games, its Remap buttons) all see it leave. The pad is
    // told again after it came back.
    property var toldGone: []
    function announceGone(pad) {
        if (toldGone.includes(pad.id))
            return
        toldGone = toldGone.concat([pad.id])
        Notifications.show(qsTr("Controller disconnected"), "info", "", DeviceIcons.iconFor("controller", pad.family, pad.model), pad.name)
    }
    property Connections devicesBack: Connections {
        target: Input
        function onDevicesChanged() {
            if (Input.devicesState === "ok")
                pads.toldGone = pads.toldGone.filter(id => !Input.devices.some(d => d.id === id))
        }
    }
}
