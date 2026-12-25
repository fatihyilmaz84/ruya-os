import QtQuick
import RuyaShell

// What the status tray says over the open Ruya Hub and not on a page (02 §1.6, 04 §5.11): the network's glyph, off when there is
// none, and the muted microphone's. The words are for a screen reader.
Row {
    id: glyphs

    property real u: 1
    readonly property bool micMuted: Audio.inputMuted       // false while there is no microphone (Devices1)
    // How wide it is while it shows (a hidden Row has no width).
    readonly property real fullWidth: network.width + (micMuted ? spacing + mic.width : 0)

    objectName: "hubTrayGlyphs"
    spacing: Theme.spaceM * u

    Icon {
        id: network
        objectName: "hubTrayNetwork"
        u: glyphs.u
        name: Network.state === "disconnected" ? "wifi_off" : Network.primary.kind === "ethernet" ? "lan" : "wifi"
        color: Theme.text
        Accessible.role: Accessible.StaticText
        Accessible.name: Network.state === "disconnected" ? qsTr("Not connected") : (Network.primary.name ?? "")
    }
    Icon {
        id: mic
        objectName: "hubTrayMicMuted"
        visible: glyphs.micMuted
        u: glyphs.u
        name: "mic_off"
        color: Theme.text
        Accessible.role: Accessible.StaticText
        Accessible.name: qsTr("Microphone muted")
    }
}
