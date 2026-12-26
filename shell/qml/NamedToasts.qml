pragma Singleton
import QtQuick
import RuyaShell

// The titles of the toasts that name a game, an app, a device or a person (RUY-1704, RUY-1712): the formats
// `Notifications.showNamed` is given, %1 being the name. One place, so a call site never writes its own words
// (`scripts/lint-toast-titles.ps1` fails on a title built with `.arg(` in a `show(` call) and `tst_toast_title.qml`
// measures every one of them, in English and Turkish, with a 30-character name. One sentence each, no full stop;
// a next step is the toast's detail line, never part of the title (04 section 6); the details are below. The words
// around the name are at most 15 characters, 12 where the compact card should keep the name too (04 section 5,
// Toast): they are what the card keeps whole.
QtObject {
    readonly property string stillClosing: qsTr("%1 is closing")
    readonly property string busy: qsTr("%1 is busy")
    readonly property string alreadyOpen: qsTr("%1 is already open", "An app that runs without the game that was asked for")
    readonly property string running: qsTr("%1 is running")
    readonly property string notReady: qsTr("%1 is not ready", "A running game or app whose window has not come yet")
    readonly property string couldNotStart: qsTr("%1 could not start")
    readonly property string crashed: qsTr("%1 crashed", "A game or app that stopped on its own")
    readonly property string couldNotClose: qsTr("Could not close %1")
    readonly property string couldNotStop: qsTr("Could not stop %1", "A game or app that did not quit when it was forced to")
    readonly property string didNotClose: qsTr("%1 did not close")
    readonly property string notChanged: qsTr("%1 was not changed", "A refused installation change; %1 is the game")
    readonly property string hidden: qsTr("%1 is hidden", "A game, an app or a row was taken off Home; %1 is its name")
    readonly property string notRemoved: qsTr("%1 was not removed", "An uninstall that failed; %1 is the game or app")
    readonly property string uninstalled: qsTr("%1 was uninstalled")
    readonly property string couldNotJoin: qsTr("%1 could not join")
    readonly property string notSavedFor: qsTr("Not saved for %1", "A refused controls save; %1 is the controller it was for")
    readonly property string connected: qsTr("%1 connected", "A controller, keyboard or other device was plugged in or paired")
    readonly property string disconnected: qsTr("%1 disconnected")
    readonly property string batteryLow: qsTr("%1 battery low", "A device's battery; %1 is the device")
    readonly property string soundMovedTo: qsTr("Sound moved to %1", "The sound output changed; %1 is the device")
    readonly property string soundBackOn: qsTr("Sound back on %1", "A new sound output was not kept; %1 is the one before")
    readonly property string soundTheme: qsTr("Sound theme: %1", "A sound theme was chosen; %1 is its name")
    readonly property string rolledBackTo: qsTr("Rolled back to %1", "Toast: the rollback finished; %1 is the version")
    readonly property string profileCreated: qsTr("%1 was created", "A profile was added; %1 is its name")
    readonly property string profileDeleted: qsTr("%1 was deleted", "A profile was removed; %1 is its name")
    readonly property string importingFrom: qsTr("Importing from %1", "An import of games started; %1 is the drive's label")
    readonly property string noLongerUsed: qsTr("%1 no longer used", "A drive that held games is not used for them any more; %1 is its name")
    readonly property string notSetUp: qsTr("%1 not set up", "A drive could not be used for games; %1 is its name")
    readonly property string notSearched: qsTr("%1 not searched", "A drive could not be searched for new games; %1 is its name")
    readonly property string unplugged: qsTr("%1 was unplugged", "A drive that holds games was pulled out; %1 is its name")
    readonly property string notEjected: qsTr("%1 was not ejected", "The player chose to wait for a game of the drive; %1 is the drive's name")
    readonly property string nothingNew: qsTr("%1: no new games", "A drive was searched for new games; %1 is its name")

    // The next steps that go in the detail line under a title (04 section 6); the compact card has no detail line.
    readonly property string tryAgain: qsTr("Try again.")
    readonly property string stillPlaying: qsTr("It is playing another game. Close it first.")
    readonly property string closeGameFirst: qsTr("Close %1 first.", "Under \"<app> is busy\": the app plays this game; %1 is the game (Notifications' `detailSubject`)")
    readonly property string closeFirst: qsTr("Close it first.")
    readonly property string restartIfRunning: qsTr("Restart the console if it keeps running.")

    // Why a .play game could not start (ADR-060): the detail line under "%1 could not start" for each code its
    // launcher can leave (Session1 LaunchFailed, ruya_play_format::state::launch_codes). RunnerText has the words of two.
    readonly property var launchFailedDetails: ({
        "launch.setup_failed": qsTr("Its setup did not finish. Try again.", "A game's first-time setup, run before its first start"),
        "launch.no_runner": RunnerText.refusal("resolve.no_system_runner"),
        "launch.damaged": RunnerText.refusal("launch.damaged"),
        "launch.no_space": qsTr("There is not enough free space for its files."),
        "launch.rom_cancelled": qsTr("No copy of the game was given to it.", "A game that needs the player's own copy (a ROM) got none: refused, cancelled or timed out"),
        "launch.rom_not_allowed": qsTr("Only the profile that is playing can give it your copy."),
        "launch.rom_unavailable": qsTr("Your copy was deleted, or its drive is not connected."),
        "launch.rom_failed": qsTr("The console could not give it your copy. Try again."),
        "launch.rom_bus": qsTr("The console could not reach your copies. Try again."),
        "launch.rom_mismatch": qsTr("The copy it was given is not one it can use.")
    })

    // The detail line for a launcher's `code`; "" for an unknown code (the caller then says what it says
    // without one).
    function launchFailedDetail(code) {
        return Object.prototype.hasOwnProperty.call(launchFailedDetails, code) ? launchFailedDetails[code] : ""
    }

    // Every title above, for the test that measures them.
    readonly property var all: [stillClosing, busy, alreadyOpen, running, notReady, couldNotStart, crashed, couldNotClose, couldNotStop,
                                didNotClose, notChanged, hidden, notRemoved, uninstalled, couldNotJoin, notSavedFor, connected,
                                disconnected, batteryLow, soundMovedTo, soundBackOn, soundTheme, rolledBackTo, profileCreated, profileDeleted,
                                importingFrom, noLongerUsed, notSetUp, notSearched, unplugged, notEjected, nothingNew]
}
