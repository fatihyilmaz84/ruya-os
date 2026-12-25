import QtQuick
import RuyaShell

// "Do you hear the sound?" (RUY-1626): shown by the shell, on top of everything, while the sound plays on an output the
// player has just picked and not kept yet (Audio.outputPending). The service has played the test sound there, counts the
// time and goes back by itself; the countdown here only shows it. "Go back" says that nothing was heard, which an HDMI
// output keeps as its mark. A Keep that cannot be saved leaves the change waiting, so it still goes back.
TrialConfirm {
    id: dialog

    namePrefix: "output"
    title: qsTr("Do you hear the sound?")
    line: Audio.pendingOutputName
    detail: Audio.pendingBeforeName === ""
            ? qsTr("If you do nothing, the sound goes back in %n second(s).", "", secondsLeft)
            : qsTr("If you do nothing, the sound goes back to %1 in %n second(s).", "%1 is a sound output", secondsLeft).arg(Audio.pendingBeforeName)
    revertText: qsTr("Go back")
    seconds: Audio.pendingSecondsLeft

    onKeepRequested: Audio.keepOutput()
    onRevertRequested: Audio.revertOutput(true)

    Connections {
        target: Audio
        function onKeepOutputFinished(status) {
            if (!dialog.shown)
                return
            dialog.keeping = false
            if (status === "failed")
                Notifications.show(qsTr("The setting could not be kept"), "error", "", "", qsTr("The previous one comes back when the time is up."))
        }
    }
}
