import QtQuick
import RuyaShell

// "Keep this resolution?" (T-198): shown by the shell, on top of everything, while the screen runs
// on a mode that is not confirmed yet (Display.confirming). The countdown runs from
// Display.confirmSeconds; when it reaches zero, or on Back, the previous mode is restored
// (Display.revert, which restarts the shell, whatever the service answers). A screen that cannot show the mode shows
// nothing, and the owner presses buttons blind: TrialConfirm has the rules for that. A Keep the service refuses shows a toast and
// the countdown goes on, so it still reverts.
// `shown` is true while the shell runs on a mode nobody has confirmed; the Shell sets it (it first opens
// the page the owner made the change on, so that focus returns there).
TrialConfirm {
    id: dialog

    namePrefix: "mode"
    title: qsTr("Keep this resolution?")
    // The mode on trial: "3840 × 2160, 60 Hz".
    line: DisplayText.modeLabel(Display.pendingWidth, Display.pendingHeight, Display.pendingRefreshMhz)
    detail: qsTr("If you do nothing, the previous setting comes back in %n second(s).", "", secondsLeft)
    revertText: qsTr("Revert")
    seconds: Display.confirmSeconds
    tickMs: Display.countdownTickMs
    graceMs: Display.acceptGraceMs

    onKeepRequested: Display.keep()
    onRevertRequested: Display.revert()
    onCountdownEnded: revert()

    Connections {
        target: Display
        function onKeepFinished(status) {
            if (!dialog.shown)
                return
            dialog.keeping = false
            if (status === "ok")
                return
            // The service did not take it: say so, and let the countdown revert.
            Notifications.show(qsTr("The setting could not be kept"), "error", "", "", qsTr("The previous one comes back when the time is up."))
            if (dialog.secondsLeft === 0)
                dialog.revert()
        }
    }
}
