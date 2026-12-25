import QtQuick
import RuyaShell

// The Audio tab's rows (T-450, 02 §1.6): the output (its list opens over the Hub, RUY-1626), a line while the volume is 0, Mute,
// Test sound (one line instead of all of these while there is no output), and with a microphone which one and its mute. No volume to set (RUY-2032).
HubTab {
    id: tab
    signal outputListRequested()

    // The volume and the output are what the service says now, not what it said last.
    Component.onCompleted: Audio.refresh()

    rows: [
        ...(Audio.noOutput ? [
            { key: "audio:none", label: qsTr("No sound output"), kind: "info", icon: "volume_off" }
        ] : [
        { key: "audio:output", label: qsTr("Output"), kind: "toggle", verb: qsTr("Change"),
          value: () => Audio.outputName,
          activate: () => tab.outputListRequested() },
        ...(Audio.volume === 0 && Audio.silent ? [
            { key: "audio:silent", label: qsTr("The volume is 0"), kind: "info", icon: "volume_off" }
        ] : []),
        { key: "audio:mute", label: qsTr("Mute"), kind: "toggle",
          value: () => Audio.muted ? qsTr("On") : qsTr("Off"),
          activate: () => Audio.toggleMute() },
        { key: "audio:test", label: qsTr("Test sound"), kind: "toggle", verb: qsTr("Play", "Hint: A plays the test sound"),
          activate: () => Audio.testOutput(Audio.output) }
        ]),
        ...(Audio.inputs.length > 0 ? [
            { key: "audio:mic", label: qsTr("Microphone"), kind: "choice", async: true,
              choices: () => Audio.inputs.map(i => ({ id: i.id, name: i.name, current: i.isDefault })),
              value: () => (Audio.inputs.find(i => i.isDefault) ?? { name: "" }).name,
              select: id => Audio.setInput(id) },
            { key: "audio:micmute", label: qsTr("Mute microphone"), kind: "toggle",
              value: () => Audio.inputMuted ? qsTr("On") : qsTr("Off"),
              activate: () => Audio.toggleInputMute() }
        ] : [])
    ]
    Connections {
        target: Audio
        function onInputsChanged() { tab.list.settleChoices() }
        function onTestOutputFinished(id, status) {
            if (tab.active && status !== "ok")
                Notifications.show(qsTr("Could not play the test sound"), "warning")
        }
        function onSetInputFinished(id, status) {
            tab.list.answerChoice("audio:mic", id, status)
            if (tab.active && status !== "ok")
                Notifications.show(qsTr("Could not switch the microphone"), "warning")
        }
    }
}
