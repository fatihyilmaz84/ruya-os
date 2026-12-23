pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// Play of a ROM with no game page open: the shell's own (a card, Home's Play, the Options menu; Shell.acceptItem, RUY-1703,
// `start`) and a manager app's RomsManage.Play. Both read the game's Play with answer and take the Shell's one Play
// decision, one at a time.
//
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
// The shell's own play has no app to answer (`app` is ""): the decision itself says why a drive is absent, a game no app
// plays opens its game page (`detailsRequested`), and it is dropped without a word when the player is not where Play was
// pressed any more (`placeNow` when asked, `canGoOn` when answered). A change of profile
// ends either one, its picker too: it was the profile's that left.
//
//   u                  the scale
//   play               the Shell's Play decision: function (itemId, playWith, openPicker) -> bool
//   canStart           function (appId) -> bool: that app is the one in front and may be answered with a start
//   placeNow           function () -> the player's place in the shell, for its own play
//   canGoOn            function (place) -> bool: the player is still there, and nothing is over it
//   toFront            function (): the shell over the apps
//   backTo             function (appId): that app in front again
//   storeRequested     the picker's Store row: the Store's apps that play `system`
//   detailsRequested   the game page of `itemId`, which says that no app plays the game
Item {
    id: managePlay

    property real u: 1
    property var play: null
    property var canStart: null
    property var placeNow: null
    property var canGoOn: null
    property var toFront: null
    property var backTo: null

    signal storeRequested(string system, string systemName)
    signal detailsRequested(string itemId)

    // The answer is still being read, for `request` of `app` (both "" for the shell's own play).
    property bool reading: false
    property string request: ""
    property string app: ""
    property var place: null        // the shell's own play: where the player pressed
    property int starts: 0          // the shell's own plays so far: each has its own stores (PlayWithState.asker)
    // The game being decided, or of the picker that is open ("" otherwise): its item, title and system (Library's record
    // when asked).
    property string itemId: ""
    property string title: ""
    property string system: ""
    // The picker's choice was made (its `closed` comes first, then `chosen`).
    property bool chose: false

    readonly property PlayWithPicker picker: pickerSlot.item as PlayWithPicker
    // A play is being decided or its picker is open (until its close was handled): a second one is refused, so it never
    // re-points the picker that is open or starts a game under it. `itemId` is cleared only by idle().
    readonly property bool busy: itemId !== ""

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
        read(requestId, appId, item, item)
    }

    // The shell's own Play of Library item `id`, whose Play goes to a ROM (InstallationText.romOf).
    function start(id) {
        if (busy || !known(id))
            return
        starts += 1
        place = placeNow()
        read("", "", id, InstallationText.romOf(Library.item(id)))
    }

    function read(requestId, appId, item, rom) {
        const record = Library.item(item)
        request = requestId
        app = appId
        itemId = item
        title = record.title ?? ""
        system = record.romSystem ?? ""
        reading = true
        playWith.asker = requestId !== "" ? requestId : "shell " + starts
        playWith.systemName = record.romSystemName ?? ""
        playWith.itemId = rom
        playWith.load()
    }

    // The game's Play with answer is in (its `state` has left "loading"): the decision, then the answer.
    function decide() {
        if (!reading || playWith.state === "loading")
            return
        reading = false
        const r = request
        request = ""
        if (app === "") {
            decideOwn()
            return
        }
        if (!Platform.playOpen(r)) {
            idle()
            return
        }
        // A game that cannot start is answered with its reason as a code (PlayWithState.blockedStatus, the game page's
        // rule) and the shell says nothing: the app shows the sentence (A22 point 3).
        const blocked = known(itemId) ? playWith.blockedStatus(Library.item(itemId)) : ""
        const status = !canStart(app) ? "failed"
            : !known(itemId) ? "not-found"
            : blocked !== "" ? blocked
            : play(itemId, playWith, openPicker) ? "ok" : "failed"
        Platform.answerPlay(r, status)
        if (!picker || !picker.shown)
            idle()
    }

    function decideOwn() {
        const id = itemId
        if (canGoOn(place) && known(id)) {
            if (playWith.blockedStatus(Library.item(id)) === "no-app")
                detailsRequested(id)
            else
                play(id, playWith, openPicker)
        }
        if (!picker || !picker.shown)
            idle()
    }

    // Nothing to read any more: no Play with call follows a change of the library or of the profile.
    function idle() {
        playWith.itemId = ""
        itemId = ""
    }

    Connections {
        target: Library
        function onProfileChanged() {
            managePlay.reading = false
            managePlay.request = ""
            if (managePlay.picker?.shown)
                managePlay.picker.close()       // -> pickerClosed
            else
                managePlay.idle()
        }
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
