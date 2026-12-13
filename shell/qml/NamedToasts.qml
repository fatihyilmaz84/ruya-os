pragma Singleton
import QtQuick

// The titles of the toasts that name a game, an app or a person (RUY-1704): the formats `Notifications.showNamed`
// is given, %1 being the name. One place, so a call site never writes its own words and `tst_toast_title.qml`
// measures every one of them, in English and Turkish, with a 30-character name. One sentence each, no full stop;
// a next step is the toast's detail line, never part of the title (04 section 6); the details are below. Keep the words around the name
// short: they are what the card keeps whole (04 section 5, Toast).
QtObject {
    readonly property string stillClosing: qsTr("%1 is still closing")
    readonly property string busy: qsTr("%1 is busy")
    readonly property string running: qsTr("%1 is running")
    readonly property string noWindowYet: qsTr("%1 has no window yet")
    readonly property string couldNotStart: qsTr("%1 could not start")
    readonly property string stoppedUnexpectedly: qsTr("%1 stopped unexpectedly")
    readonly property string couldNotClose: qsTr("Could not close %1")
    readonly property string couldNotForceQuit: qsTr("Could not force quit %1")
    readonly property string didNotClose: qsTr("%1 did not close")
    readonly property string couldNotChange: qsTr("Could not change %1", "A refused installation change; %1 is the game")
    readonly property string couldNotUninstall: qsTr("Could not uninstall %1")
    readonly property string uninstalled: qsTr("%1 was uninstalled")
    readonly property string couldNotJoin: qsTr("%1 could not join")

    // The next steps that go in the detail line under a title (04 section 6); the compact card has no detail line.
    readonly property string tryAgain: qsTr("Try again.")
    readonly property string stillPlaying: qsTr("It is playing another game. Close it first.")
    readonly property string restartIfRunning: qsTr("Restart the console if it keeps running.")

    // Every title above, for the test that measures them.
    readonly property var all: [stillClosing, busy, running, noWindowYet, couldNotStart, stoppedUnexpectedly, couldNotClose,
                                couldNotForceQuit, didNotClose, couldNotChange, couldNotUninstall, uninstalled, couldNotJoin]
}
