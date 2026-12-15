pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The ROM door's cards over the app that asked (ADR-048 A11.3, A12.4; 04 §5.6 "The ROM door's shell surfaces";
// RUY-1736). One host in the Shell's modal layer for every request an app makes of the player: it takes the oldest
// request of the doors it has a card for (one `seq` counter numbers both of Platform's queues), shows one card at a
// time and builds each card when the first request needs it. Today: the manager door's delete (ManageConfirm); the ROM
// access card and picker join here (RUY-1738).
//
// A request is shown only while `canShowFor(app)` (the Shell's rule: that app's own window is in front, not frozen,
// with no Hub, other modal, launch or screen saver over it) and while Platform.mayManage() allows it; otherwise it is
// held, still current, until the app is in front again or the service ends it (600 s, ManageClosed: no shell timer).
// The app is not frozen while a card is up; the Shell routes its pads to "overlay" and the card has the keys.
// Before GameData has listed the request's entries nothing shows (nothing flashes); a failed list shows the card's
// generic words.
//
//   canShowFor(appId)  the Shell's front-app rule (function)
//   titleOf(appId)     the app's name for "Asked by %1." (function)
//   guideKey(key)      the Guide keys, which pass through to the Shell (the Hub opens and the card is held)
//   shown              a card is up (the Shell's input route, hint bar, focus and modalShown read it)
//   modalHints         what the hint bar says while it is up
//   focusCard()        gives the card the focus (Shell.focusCurrent), unless it has it
//   released()         a card that was up went away: the Shell gives the focus back when nothing else took it
Item {
    id: host

    property real u: 1
    property var canShowFor: null
    property var titleOf: null
    property var guideKey: null

    signal released()

    // The request to show: the oldest of the doors that have a card, or null. A door joins with its card.
    readonly property var current: {
        const doors = []
        const manage = Platform.manageRequest
        if (manage.request !== undefined)
            doors.push({ door: "manage", request: manage })
        let oldest = null
        for (const d of doors) {
            if (!oldest || d.request.seq < oldest.request.seq)
                oldest = d
        }
        return oldest
    }
    readonly property string currentId: current ? current.request.request : ""

    // The words of the current request: GameData's entries of its ids, once listed (`listedId` the request they
    // belong to; null entries: the list failed, the card says it without names).
    property string listedId: ""
    property var listedEntries: null
    property real listCall: 0
    // A manage request has come: the card is built (Loader below) and stays.
    property bool manageBuilt: false
    // The request the player has answered (Cancel, Back): hidden at once, before the service's reply removes it.
    property string answeredId: ""

    readonly property bool shown: {
        const r = current
        if (!r || listedId !== currentId || answeredId === currentId)
            return false
        // mayManage() has no notify signal: the binding reads the active profile and its role itself, so it is
        // evaluated again when either changes.
        const seat = Profiles.activeProfile + "/" + (Profiles.active.role ?? "")
        return seat !== "" && host.canShowFor !== null && host.canShowFor(r.request.app)
            && Platform.mayManage(r.request.profile)
    }
    // The manage card once it is built (null before the first request).
    readonly property ManageConfirm manageCard: manageLoader.item as ManageConfirm
    readonly property var modalHints: manageCard ? manageCard.modalHints : []

    function focusCard() {
        const card = manageCard
        if (shown && card && !card.activeFocus)
            card.present()
    }

    // Asks GameData for the entries of a new current request (one call for all its ids); an answer for a request
    // that is no longer current is dropped (the call number changes with each ask).
    onCurrentIdChanged: {
        listedId = ""
        listedEntries = null
        listCall = 0
        const r = current
        if (!r)
            return
        if (r.door === "manage")
            manageBuilt = true
        listCall = GameData.listEntries({ ids: r.request.ids }, 0, Math.min(r.request.count, 500))
    }
    Connections {
        target: GameData
        function onEntriesFinished(call, status, entries) {
            if (call !== host.listCall || host.currentId === "")
                return
            host.listCall = 0
            host.listedEntries = status === "ok" ? entries : null
            host.listedId = host.currentId
        }
    }

    onShownChanged: {
        const card = manageCard
        if (shown && card) {
            card.request = current.request
            card.entries = listedEntries
            card.appName = titleOf ? titleOf(current.request.app) : current.request.app
            card.shown = true
            card.present()
        } else if (card && card.shown) {
            card.shown = false
            released()
        }
    }

    // Counted by Shell.modalShown while the card is on screen (its fade-out too).
    visible: manageCard ? manageCard.opacity > 0 : false

    Loader {
        id: manageLoader
        anchors.fill: parent
        // Built for the first manage request, then kept (one card, reused by every request).
        active: host.manageBuilt
        sourceComponent: ManageConfirm {
            objectName: "manageConfirm"
            u: host.u
            guideKey: host.guideKey
            onAnswered: host.answeredId = host.currentId
        }
    }
}
