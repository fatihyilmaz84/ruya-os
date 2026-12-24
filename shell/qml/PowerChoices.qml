pragma Singleton
import QtQuick
import RuyaShell

// The power choices (02 §1.4, §1.4b): which ones this console allows, in their order, with their names and glyphs. The power
// card and the Hub's power choices both list these, and the Shell does what each means (`choosePower`).
QtObject {
    // "suspend" | "restart" | "poweroff": what logind allows. Every profile gets the same ones.
    readonly property var allowed: [...(Power.canSuspend ? ["suspend"] : []), ...(Power.canRestart ? ["restart"] : []),
                                    ...(Power.canPowerOff ? ["poweroff"] : [])]

    // "switch" (Switch profile) stands beside them where a profile is signed in.
    function label(id) {
        switch (id) {
        case "suspend": return qsTr("Sleep")
        case "restart": return qsTr("Restart")
        case "poweroff": return qsTr("Turn off")
        case "switch": return qsTr("Switch profile")
        }
        return ""
    }
    function icon(id) {
        switch (id) {
        case "suspend": return "bedtime"
        case "restart": return "restart_alt"
        case "poweroff": return "power_settings_new"
        case "switch": return "switch_account"
        }
        return ""
    }
}
