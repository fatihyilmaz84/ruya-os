import QtQuick
import RuyaShell

// The list of sound outputs (RUY-1626), opened from the Hub's Audio tab and from Settings > Audio: those that can be used
// now, the one in use marked. Accept on another one moves the sound there and "Do you hear the sound?" follows (OutputConfirm);
// Accept on the one in use only makes it the player's choice.
ModePicker {
    title: qsTr("Sound output")
    currentKey: Audio.output
    entries: Audio.outputs.filter(o => o.available !== "no").map(o => ({
        key: o.id, label: o.name, current: o.isDefault,
        note: o.isDefault ? qsTr("Current") : o.noSound ? qsTr("No sound heard", "Beside a sound output: the player said so") : ""
    }))
    onChosen: key => Audio.setOutput(key)

    // The last output went: nothing is left to choose.
    readonly property bool none: Audio.noOutput
    onNoneChanged: if (none && shown) close()
}
