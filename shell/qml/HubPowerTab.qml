import QtQuick
import RuyaShell

// The power rows (02 §1.4, §1.6): what logind allows (Sleep, Restart, Turn off), then Switch profile. The shell does what each
// means (`choosePower`), and asks first when something would be lost.
HubTab {
    id: tab
    signal powerRequested(string action)

    title: qsTr("Power")
    rows: [...PowerChoices.allowed, "switch"].map(id => ({ key: id, label: PowerChoices.label(id), kind: "action", verb: qsTr("Select"),
                                                           activate: () => tab.powerRequested(id) }))
    focusAfter: (key, at) => PowerChoices.focusAfter(rows.map(r => r.key), key, at)
}
