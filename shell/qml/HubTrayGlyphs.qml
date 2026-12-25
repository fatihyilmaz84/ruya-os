import QtQuick
import RuyaShell

// What the status tray says over the open Ruya Hub and not on a page (02 §1.6, 04 §5.11): the network's glyph, off when there is
// none, and the muted microphone's. The words are for a screen reader.
Row {
    id: glyphs

    property real u: 1
    // What the tray has room for.
    property bool showNetwork: true
    property bool showMic: true
    readonly property bool micMuted: Audio.inputMuted       // false while there is no microphone (Devices1)
    readonly property real gap: Theme.spaceL * u            // before the tray's first item
    // What the two take of the tray's room, the gap included, with those that show.
    function widthOf(withNetwork, withMic) {
        const shown = [...(withNetwork ? [network.width] : []), ...(withMic && micMuted ? [mic.width] : [])]
        return shown.reduce((sum, w) => sum + w, 0) + (shown.length > 1 ? spacing : 0) + (shown.length > 0 ? gap : 0)
    }

    objectName: "hubTrayGlyphs"
    spacing: Theme.spaceM * u

    Icon {
        id: network
        objectName: "hubTrayNetwork"
        visible: glyphs.showNetwork
        u: glyphs.u
        name: Network.state === "disconnected" ? "wifi_off" : Network.primary.kind === "ethernet" ? "lan" : "wifi"
        color: Theme.text
        Accessible.role: Accessible.StaticText
        Accessible.name: Network.state === "disconnected" ? qsTr("Not connected") : (Network.primary.name ?? "")
    }
    Icon {
        id: mic
        objectName: "hubTrayMicMuted"
        visible: glyphs.showMic && glyphs.micMuted
        u: glyphs.u
        name: "mic_off"
        color: Theme.text
        Accessible.role: Accessible.StaticText
        Accessible.name: qsTr("Microphone muted")
    }
}
