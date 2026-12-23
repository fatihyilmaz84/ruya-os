import QtQuick
import RuyaShell

// A manager app's `choose-default-app` request (ADR-048 A17.5, RomsManage.ChooseDefaultApp; 02 §1.8, 04 §5.6; RUY-1818):
// the Play with picker (PlayWithPicker, the one the game page and the game options use) in system mode over the app
// that asked. RomDoorHost shows it, one request at a time, only while that app is in front, as the other cards of the
// ROM door; the app is not frozen and learns no app's id or name here.
//
// The picker's source is PlayWithState with the item "system:<id>": the system's apps, the one stored as its default
// marked, and a choice goes to Library1 SetPlayWith under the system's key, in the layer the toggle names. No installed
// app plays the system: the picker says "None installed" over its Store row.
//
// The answer (Platform.answerDefaultApp) is sent once, when the picker has closed:
//   ok         a row was chosen and is stored (also the row already in use: nothing to store)
//   cancelled  Back, or the Store row, also after a move to the other layer that was stored
//   failed     the last choice or move could not be stored (the picker stays open and says so; this is the word when the
//              player then goes back), or Library1 does not answer (the picker never shows)
// Back while the store is on its way waits for its outcome, so the app that reads DefaultApp again after the answer never
// reads the choice of before. The request closed by the service, or held (the Hub, another app in front): the picker
// goes without an answer; held, it comes back as it was when the app is in front. A store that outlives its request
// says nothing to the next one (PlayWithState.asker).
//
// Cost of one request: PlayWith, PlayWithCandidates and GameData.systemCounts() (the system's name), once each.
//
// The host's side: request, requestId, seq, appId, pending, ready, allowed, appName, shown, present(), modalHints, as
// AccessCard's; `guest` as AccessPicker's.
FocusScope {
    id: card

    property real u: 1
    property bool shown: false
    property string appName: ""
    property var guideKey: null      // function (key) -> bool
    // The active profile is a temporary guest or a guest-role one (the door asks for neither).
    property bool guest: false

    // The picker's Store row: the shell opens the Store's apps that play `system`.
    signal storeRequested(string system, string systemName)

    // ---- the host's side ----
    property var request: ({})
    readonly property string requestId: request.request ?? ""
    readonly property real seq: request.seq ?? 0
    readonly property string appId: request.app ?? ""
    readonly property bool pending: requestId !== ""
    // Both answers and the name are in, and the picker has not closed for this request.
    readonly property bool ready: pending && openFor === requestId && !gone && systemsCall === 0
                                  && playWith.ready && !playWith.failed
    readonly property bool allowed: pending && !guest && request.profile === Profiles.activeProfile
    readonly property var modalHints: picker.modalHints

    // ---- per request ----
    property string openFor: ""      // the request whose system is read ("" while none)
    property string system: ""
    property bool gone: false        // the picker closed, or cannot show: the answer is due
    property string outcome: ""      // "ok" or "failed" as the last store ended, "" with none or one under way
    property bool opened: false      // the picker was opened for this request: from then on it is held and resumed
    property real systemsCall: 0

    // Once per request (the same request comes again as a new map whenever Platform's list changes).
    function take() {
        const id = card.request.request ?? ""
        if (openFor === id)
            return
        openFor = id
        gone = false
        outcome = ""
        opened = false
        systemsCall = 0
        playWith.asker = id
        if (id === "") {
            playWith.itemId = ""     // no read follows a change of the library or the profile any more
            return
        }
        system = card.request.args.system
        playWith.systemName = system
        playWith.itemId = "system:" + system
        playWith.load()
        systemsCall = GameData.systemCounts()
    }
    onRequestChanged: take()
    Component.onCompleted: take()

    // The host calls it each time the card shows, and when the keys must come back to it.
    function present() {
        if (picker.shown) {
            picker.forceActiveFocus()
            return
        }
        if (opened) {
            picker.resume()
            return
        }
        opened = true
        picker.open()
        picker.returnTo = null       // the host's `released` gives the focus back
    }
    onShownChanged: if (!shown) picker.hold()      // no answer

    function leave() {
        gone = true
        Qt.callLater(card.finish)    // after what the source says in the same turn
    }
    function finish() {
        if (!gone || openFor === "" || playWith.busy)
            return
        Platform.answerDefaultApp(openFor, outcome !== "" ? outcome : playWith.failed ? "failed" : "cancelled")
    }

    PlayWithState {
        id: playWith
        // Also while the Hub holds the picker (Guide during the store): the choice is made, nothing comes back.
        onSettled: {
            card.outcome = "ok"
            card.leave()
        }
        onRefused: card.outcome = "failed"
        onBusyChanged: {
            if (busy)
                card.outcome = ""    // a new try: a refusal before it no longer counts
            Qt.callLater(card.finish)
        }
        // Library1 does not answer: there is nothing to show (any more).
        onFailedChanged: if (failed && card.pending) card.leave()
    }

    Connections {
        target: GameData
        function onSystemCountsFinished(call, status, systems) {
            if (call !== card.systemsCall)
                return
            const row = systems.find(s => s.id === card.system)
            if (status === "ok" && row)
                playWith.systemName = row.name       // else the id stands in
            card.systemsCall = 0
        }
    }

    // The host counts a card by its opacity: 1 from the moment the picker opens until it has faded out.
    opacity: picker.shown || picker.opacity > 0 ? 1 : 0

    PlayWithPicker {
        id: picker
        objectName: "defaultAppPicker"
        anchors.fill: parent
        u: card.u
        source: playWith
        storeSystem: card.system
        guideKey: card.guideKey
        subtitle: qsTr("Default app for %1 games").arg(playWith.systemName)
        askedBy: qsTr("Asked by %1.").arg(card.appName)
        onClosed: card.leave()
        onStoreRequested: {
            card.outcome = ""        // the player left for the Store, whatever was refused before
            card.storeRequested(card.system, playWith.systemName)
        }
    }
}
