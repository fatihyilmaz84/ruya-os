pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// A manager app's RomsManage.Play (ADR-048 A12.1 point 2, RUY-1416; 02 §1.8): a request with no card. Platform hands
// over the active profile's request (playRequested); this reads the game's Play with answer (PlayWithState: two calls,
// as the game page reads it), then takes the Shell's one Play decision (`play`, Shell.playGame), the game page's own,
// and answers the app once (Platform.answerPlay):
//   ok         the act was taken: the game is starting (the splash, then Session1), or the Play with picker is shown
//   not-found  the Library holds no item "rom:<id>" (when asked, and again when the answer is in)
//   no-app     no installed app plays the game, of its system or made for it (PlayWithState.blockedStatus; ADR-048 A31)
//   unavailable a member's drive is absent (the same rule); neither shows a toast: the app shows the sentence
//   failed     the app that asked is not the one the player is using (`canStart(app)`: the Shell's front-app rule,
//              the ROM door cards' own: its window in front, not frozen, nothing over it, no launch or close, the
//              screen not covered), another play is being decided or its picker is open (until it has closed), or
//              the Shell's Play decision took no act
// Consent follows a player act (lead, RUY-1416): an app behind a game or behind Home never pulls the player to Home or
// starts a launch. A request the service closed meanwhile (its 600 s, a switch of profile) is dropped unanswered
// (Platform.playOpen).
//
// With nothing chosen the picker opens over the shell, in the modal layer: `toFront()` brings the shell forward first
// (the app goes behind Home, as Home from the Hub sends it). A choice starts the game; Back starts nothing and gives
// the app that asked its place in front again (`backTo`).
//
//   u                  the scale
//   play               the Shell's Play decision: function (itemId, playWith, openPicker) -> bool
//   canStart           function (appId) -> bool: that app is the one in front and may be answered with a start
//   toFront            function (): the shell over the apps
//   backTo             function (appId): that app in front again
//   storeRequested     the picker's Store row: the Store's apps that play `system`
Item {
    id: managePlay

    property real u: 1
    property var play: null
    property var canStart: null
    property var toFront: null
    property var backTo: null

    signal storeRequested(string system, string systemName)

    // The request being decided ("" when none) and the app that asked it.
    property string request: ""
    property string app: ""
    // The game of the request being decided, or of the picker that is open ("" otherwise): its item, title and system
    // (Library's record when asked).
    readonly property string itemId: playWith.itemId
    property string title: ""
    property string system: ""
    // The picker's choice was made (its `closed` comes first, then `chosen`).
    property bool chose: false

    readonly property PlayWithPicker picker: pickerSlot.item as PlayWithPicker
    // A play is being decided or its picker is open (until its close was handled): a second one is refused, so it never
    // re-points the picker that is open or starts a game under it. `itemId` is cleared only by idle().
    readonly property bool busy: request !== "" || itemId !== ""

    // Counted by Shell.modalShown while the picker is on screen (its fade-out too); visible from the moment it opens, so
    // the picker can take the focus before its fade-in has begun.
    visible: picker !== null && (picker.shown || picker.opacity > 0)

    function known(itemId) {
        return Library.item(itemId).id !== undefined
    }

    // A play request of the active profile (Platform.playRequested).
    function take(requestId, appId, id) {
        const item = "rom:" + id
        const status = busy || !canStart || !canStart(appId) ? "failed"
            : !known(item) ? "not-found" : ""
        if (status !== "") {
            Platform.answerPlay(requestId, status)
            return
        }
        const record = Library.item(item)
        request = requestId
        app = appId
        title = record.title ?? ""
        system = record.romSystem ?? ""
        playWith.asker = requestId
        playWith.systemName = record.romSystemName ?? ""
        playWith.itemId = item
        playWith.load()
    }

    // The game's Play with answer is in (its `state` has left "loading"): the decision, then the answer.
    function decide() {
        if (request === "" || playWith.state === "loading")
            return
        const r = request
        request = ""
        if (!Platform.playOpen(r)) {
            idle()
            return
        }
        // A game that cannot start is answered with its reason as a code (PlayWithState.blockedStatus, the game page's
        // rule) and the shell says nothing: the app shows the sentence (A22 point 3).
        const blocked = known(playWith.itemId) ? playWith.blockedStatus(Library.item(playWith.itemId)) : ""
        const status = !canStart(app) ? "failed"
            : !known(playWith.itemId) ? "not-found"
            : blocked !== "" ? blocked
            : play(playWith.itemId, playWith, openPicker) ? "ok" : "failed"
        Platform.answerPlay(r, status)
        if (!picker || !picker.shown)
            idle()
    }

    // Nothing to read any more: no Play with call follows a change of the library or of the profile.
    function idle() {
        playWith.itemId = ""
    }

    function openPicker() {
        if (toFront)
            toFront()
        chose = false
        pickerSlot.active = true
        picker?.open()
    }

    // Back from the picker (no choice): the app that asked is in front again.
    function pickerClosed() {
        if (!chose && backTo)
            backTo(app)
        chose = false
        idle()
    }

    PlayWithState {
        id: playWith
        // The state, not `ready`: it is the state the decision reads, and it follows `ready` only after it.
        onStateChanged: managePlay.decide()
    }

    Connections {
        target: Platform
        function onPlayRequested(requestId, appId, id) {
            managePlay.take(requestId, appId, id)
        }
    }

    Loader {
        id: pickerSlot
        anchors.fill: parent
        active: false
        sourceComponent: Component {
            PlayWithPicker {
                id: shellPicker
                objectName: "managePlayPicker"
                u: managePlay.u
                source: playWith
                gameTitle: managePlay.title
                storeSystem: managePlay.system
                onClosed: Qt.callLater(managePlay.pickerClosed)
                onChosen: {
                    managePlay.chose = true
                    managePlay.play(managePlay.itemId, null, null)
                }
                onStoreRequested: {
                    managePlay.chose = true         // the Store page opens over the shell: no way back to the app
                    managePlay.storeRequested(managePlay.system, playWith.systemName)
                }
            }
        }
    }
}
