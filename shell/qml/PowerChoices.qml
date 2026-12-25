pragma Singleton
import QtQuick
import RuyaShell

// The power choices (02 §1.4, §1.4b): which ones this console allows, in their order, with their names and glyphs. The power
// card and the Hub's power choices both list these, and the Shell does what each means (`choosePower`).
QtObject {
    // "suspend" | "restart" | "poweroff": what logind allows. Every profile gets the same ones.
    readonly property var allowed: [...(Power.canSuspend ? ["suspend"] : []), ...(Power.canRestart ? ["restart"] : []),
                                    ...(Power.canPowerOff ? ["poweroff"] : [])]

    // Which of `ids` has the focus when they changed (logind changed its mind): the same action `id`, else the one now at its old
    // place `at`, but not Restart while there is another. "" when there are none.
    function focusAfter(ids, id, at) {
        if (ids.includes(id))
            return id
        const next = Math.max(0, Math.min(at, ids.length - 1))
        if (ids[next] === "restart" && ids.length > 1)
            return ids[next + 1] ?? ids[next - 1]
        return ids[next] ?? ""
    }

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
