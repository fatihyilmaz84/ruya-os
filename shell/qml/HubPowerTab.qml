import QtQuick
import RuyaShell

// The Settings & power tab's rows (02 §1.4, §1.6): Settings and Switch profile first, so that a stray A never puts the console to
// sleep, then what logind allows (Sleep, Restart, Turn off). The shell does what each means (`choosePower`), and asks first when
// something would be lost.
HubTab {
    id: tab
    signal settingsRequested(string category)
    signal powerRequested(string action)

    rows: [{ key: "settings", label: qsTr("Settings"), kind: "action", activate: () => tab.settingsRequested("") }]
          .concat(["switch", ...PowerChoices.allowed].map(id => ({ key: id, label: PowerChoices.label(id), kind: "action", verb: qsTr("Select"),
                                                                   activate: () => tab.powerRequested(id) })))
    focusAfter: (key, at) => PowerChoices.focusAfter(rows.map(r => r.key), key, at)
}
