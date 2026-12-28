import QtQuick
import RuyaShell

// Which controller a game sees (RUY-2303; 04 §5.6, 06 §5.5), for the controller row of GameOptionsPage: the
// signed-in profile's choice for the app Play starts, the row's label and the words under it. Library1 keeps the choice and decides
// what it comes to (GetControllerChoice): one call when the row shows, another when the library or the choice changes.
//
// The words speak of the choice, never of the pad in use: "match" gives an Xbox pad to a controller the console has no
// matching pad for, and when the matching one is not ready in time.
QtObject {
    id: controller

    // The game (its Library record now) while its row shows, else null.
    property var item: null
    readonly property string itemId: item?.id ?? ""
    // The app Play starts, read again with every record: another installation has its own choice.
    readonly property string appId: item !== null ? Library.sessionAppId(item.id) : ""
    // An emulator or a launcher (Library1 `runs_games`): the choice counts for every game it runs, and the words say so.
    readonly property bool runsGames: item?.runsGames === true
    readonly property string label: runsGames ? qsTr("Controller in its games") : qsTr("Controller in this game")
    // What the app's run started with, "match" or "xbox"; "unknown" when it runs and the shell cannot tell; "" while it
    // does not run.
    property string runPads: ""

    // Library1's last answer (all "" until it came) and the number of the call that is waited for.
    property string status: ""
    property string choice: ""
    property string pads: ""
    property string why: ""
    property int asked: 0
    // The choice on its way to Library1 ("" none), and whether the last one was refused.
    property string saving: ""
    property bool refused: false

    readonly property bool failed: status !== "" && status !== "ok"
    readonly property bool loaded: !failed && status === "ok"
    readonly property string value: saving !== "" ? saving : choice

    readonly property var options: failed ? [{ value: "", label: qsTr("Not available") }]
        : !loaded ? []
        : [{ value: "auto", label: qsTr("Automatic") },
           { value: "match", label: qsTr("Match my controller") },
           { value: "xbox", label: qsTr("Xbox") }]

    // What the game sees at its next start and who decided when the player did not. While it runs with other pads, only
    // what it sees and that the change counts from the next start: nothing else matters then.
    readonly property string sees: pads === "match"
        ? (runsGames ? qsTr("Its games see a PlayStation controller as PlayStation when they can. For now, other controllers are seen as Xbox.")
                     : qsTr("The game sees a PlayStation controller as PlayStation when it can. For now, other controllers are seen as Xbox."))
        : pads === "xbox" ? (runsGames ? qsTr("Its games see an Xbox controller.") : qsTr("The game sees an Xbox controller."))
        : ""
    // It reads its pads through XInput all the same (06 §1b).
    readonly property string buttons: pads === "match" && item?.windows === true
        ? qsTr("Windows games may still show Xbox buttons.") : ""
    readonly property string decidedBy: choice !== "auto" || pads === "" ? ""
        : why === "package" ? (runsGames ? qsTr("Chosen by its maker.") : qsTr("Chosen by the game's maker."))
        : runsGames ? qsTr("Chosen for this kind of app.") : qsTr("Chosen for this kind of game.")
    readonly property string later: runPads !== "" && pads !== "" && runPads !== pads
        ? (runsGames ? qsTr("The change counts the next time it starts.") : qsTr("The change counts the next time the game starts."))
        : ""
    readonly property string note: !loaded || saving !== "" ? ""
        : (later !== "" ? [sees, later] : [sees, buttons, decidedBy]).filter(t => t !== "").join(" ")
    readonly property string error: refused ? qsTr("The choice could not be saved. Try again.") : ""

    // One question per event-loop turn (callers use Qt.callLater): a new list can also change the app.
    function ask() {
        asked = itemId !== "" ? Library.controllerChoice(itemId) : 0
    }
    function forget() {
        status = ""
        choice = ""
        pads = ""
        why = ""
        saving = ""
        refused = false
        asked = 0
        Qt.callLater(ask)
    }
    onAppIdChanged: forget()
    Component.onCompleted: Qt.callLater(ask)

    // One store at a time; false when nothing is stored for it.
    function store(next) {
        if (!loaded || saving !== "" || next === choice)
            return false
        refused = false
        saving = next
        Library.setControllerChoice(itemId, next)
        return true
    }

    readonly property Connections replies: Connections {
        target: Library
        enabled: controller.itemId !== ""
        function onControllerChoiceAnswered(id, status, choice, pads, why, ask) {
            if (ask !== controller.asked)
                return                          // an older question's, or a launch's
            controller.status = status
            controller.choice = choice
            controller.pads = pads
            controller.why = why
        }
        function onControllerChoiceSet(id, choice, status) {
            if (id !== controller.itemId || choice !== controller.saving)
                return
            if (status === "ok") {              // what it comes to is asked below; the row does not step back meanwhile
                controller.choice = choice
                controller.pads = choice === "auto" ? "" : choice
                controller.why = ""
            } else {
                Sfx.back()
                controller.refused = true
            }
            controller.saving = ""
            controller.asked = 0                // an answer from before the store says the old choice
            Qt.callLater(controller.ask)
        }
        // Stored by anyone for the signed-in profile. Our own store asks when it is answered.
        function onControllerChoiceChanged(id, choice) {
            if (id === controller.itemId && controller.saving === "")
                Qt.callLater(controller.ask)
        }
        // What Automatic comes to follows the installed app (Library1).
        function onItemsChanged() {
            if (controller.saving === "")
                Qt.callLater(controller.ask)
        }
        function onProfileChanged() { controller.forget() }
    }
}
