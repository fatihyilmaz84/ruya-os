import QtQuick
import RuyaShell

// "Do you hear the sound?" (RUY-1626): shown by the shell, on top of everything, while the sound plays on an output the
// player has just picked and not kept yet (Audio.outputPending). The service has played the test sound there, counts the
// time and goes back by itself; the countdown here only shows it. "I hear it" keeps the output; "No sound" goes back and
// is the player's verdict, which an HDMI output keeps as its mark; Back only goes back. The question closes when the
// service says that the change is over: a way back that is refused leaves it up, says so, and it can still be answered.
TrialConfirm {
    id: dialog

    // It goes back now: the time is up, or the player said so.
    property bool goingBack: false
    // The way back is refused: the service goes on trying, and what is shown must not say that it is on its way.
    property bool refused: false
    readonly property string before: Audio.pendingBeforeName

    namePrefix: "output"
    title: qsTr("Do you hear the sound?")
    line: Audio.pendingOutputName
    detail: refused ? (before === "" ? qsTr("The sound could not go back yet.") : qsTr("The sound could not go back to %1 yet.", "%1 is a sound output").arg(before))
          : goingBack ? (before === "" ? qsTr("The sound goes back.") : qsTr("The sound goes back to %1.", "%1 is a sound output").arg(before))
          : before === "" ? qsTr("If you do nothing, the sound goes back in %n second(s).", "", secondsLeft)
                          : qsTr("If you do nothing, the sound goes back to %1 in %n second(s).", "%1 is a sound output", secondsLeft).arg(before)
    keepText: qsTr("I hear it")
    revertText: qsTr("No sound")
    backText: qsTr("Go back")
    seconds: Audio.pendingSecondsLeft

    onShownChanged: {
        late.stop()
        if (shown)
            goingBack = refused = false
    }
    onCountdownEnded: {
        goingBack = true
        late.restart()
    }
    onKeepRequested: Audio.keepOutput()
    onRevertRequested: answered => {
        goingBack = true
        Audio.revertOutput(answered)
    }

    // At the end of the time the service goes back by itself and nobody gets an answer: still here means refused.
    Timer {
        id: late
        interval: 2000
        onTriggered: dialog.refused = true
    }

    Connections {
        target: Audio
        function onRevertOutputFinished(status) {
            if (dialog.shown && status === "failed")
                dialog.refused = true
        }
        function onKeepOutputFinished(status) {
            if (!dialog.shown)
                return
            dialog.keeping = false
            if (status !== "ok" && status !== "no-pending")
                Notifications.show(qsTr("The setting could not be kept"), "error", "", "", qsTr("The previous one comes back when the time is up."))
        }
    }
}
