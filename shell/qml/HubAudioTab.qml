import QtQuick
import RuyaShell

// The Audio tab's rows (T-450, 02 §1.6): the output, Mute, and with a microphone which one and its mute. No volume (RUY-2032).
HubTab {
    id: tab
    title: qsTr("Audio")
    rows: [
        { key: "audio:output", label: qsTr("Output"), kind: "choice", async: true,
          // an output whose route says "no" is not offered
          choices: () => Audio.outputs.filter(o => o.available !== "no").map(o => ({ id: o.id, name: o.name, current: o.isDefault })),
          value: () => (Audio.outputs.find(o => o.isDefault) ?? { name: "" }).name,
          select: id => Audio.setOutput(id) },
        { key: "audio:mute", label: qsTr("Mute"), kind: "toggle",
          value: () => Audio.muted ? qsTr("On") : qsTr("Off"),
          activate: () => Audio.toggleMute() },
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
        function onInputsChanged() { tab.choicesRefreshed() }
        function onOutputsChanged() { tab.choicesRefreshed() }
        function onSetOutputFinished(id, status) {
            tab.choiceAnswered("audio:output", id, status)
            if (tab.active && status !== "ok")
                Notifications.show(qsTr("Could not switch the audio output"), "warning")
        }
        function onSetInputFinished(id, status) {
            tab.choiceAnswered("audio:mic", id, status)
            if (tab.active && status !== "ok")
                Notifications.show(qsTr("Could not switch the microphone"), "warning")
        }
    }
}
