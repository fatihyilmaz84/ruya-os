pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The ROM door's cards over the app that asked (ADR-048 A11.3, A12.4; 04 §5.6 "The ROM door's shell surfaces";
// RUY-1736, RUY-1738, RUY-1766). One host in the Shell's modal layer for every request an app makes of the player: it takes the
// oldest request of the doors it has a card for (one `seq` counter numbers both of Platform's queues), shows one card
// at a time and builds each card when the first request of its door comes. The cards: the manager door's delete
// (ManageConfirm), the ROM access card (AccessCard: hash, system, all) and the ROM access picker (AccessPicker: pick,
// and a hash that several entries match, which the access card reads and hands over here).
//
// The host keeps the queue, the front-app rule and the one-card rule; each card reads its own words and says when it
// is `ready` (before that nothing shows: nothing flashes), whether it takes its request at all (`pending`: a `pick`
// is the picker's, a hash the access card's until its read finds several matches, then the picker's) and whether the active profile may answer it (`allowed`: a manage request needs the admin who asked, Platform.mayManage;
// an access request only needs to be the active profile's, guests and non-admins included). A request is shown only
// while `canShowFor(app)` (the Shell's rule: that app's own window is in front, not frozen, with no Hub, other modal,
// launch or screen saver over it); otherwise it is held, still current, until the app is in front again or the service
// ends it (600 s, ManageClosed / AccessClosed: no shell timer). The app is not frozen while a card is up; the Shell
// routes its pads to "overlay" and the card has the keys.
//
// An answered request is hidden at once, before the service's reply removes it; an access answer the service could
// not take (`failed`: the request stays open) brings its card back. An `always` that the store could keep only this
// time (Platform.limitReached) is the warning toast "Saved for this time only".
//
//   canShowFor(appId)  the Shell's front-app rule (function)
//   titleOf(appId)     the app's name for the card's words (function)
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

    // Each card is built for the first request of its door, then kept (one card, reused by every request).
    property bool manageBuilt: false
    property bool accessBuilt: false
    property bool pickerBuilt: false
    function build() {
        if (Platform.manageRequest.request !== undefined)
            manageBuilt = true
        if (Platform.accessRequest.request !== undefined)
            accessBuilt = true
        if (Platform.accessRequest.scope === "pick" || severalHash !== null)
            pickerBuilt = true
    }
    Component.onCompleted: build()

    readonly property ManageConfirm manageCard: manageLoader.item as ManageConfirm
    readonly property AccessCard accessCard: accessLoader.item as AccessCard
    readonly property AccessPicker accessPicker: pickerLoader.item as AccessPicker
    // The hash request that the access card found several matches for, with what it read: the picker's, which reads
    // nothing again ({ request, matches, systems }, or null).
    readonly property var severalHash: accessCard && accessCard.several
                                       ? { request: accessCard.requestId, matches: accessCard.matches, systems: accessCard.systems }
                                       : null
    onSeveralHashChanged: build()
    // The active profile keeps no choice of the ROM door (a temporary guest or a guest-role profile, Platform.mayChange's
    // rule): no Always allow on the card, no Import in the picker's empty message.
    readonly property bool guestSeat: Object.keys(Profiles.active).length === 0 || Profiles.active.role === "guest"

    // The card of the request to show: the oldest of the cards that have one, or null.
    readonly property var current: {
        let oldest = null
        for (const card of [manageCard, accessCard, accessPicker]) {
            if (card && card.pending && (!oldest || card.seq < oldest.seq))
                oldest = card
        }
        return oldest
    }
    readonly property string currentId: current ? current.requestId : ""

    // The request the player has answered: hidden at once, before the service's reply removes it.
    property string answeredId: ""

    readonly property bool shown: {
        const card = current
        if (!card || !card.ready || answeredId === card.requestId)
            return false
        return host.canShowFor !== null && host.canShowFor(card.appId) && card.allowed
    }
    readonly property var modalHints: shown ? current.modalHints : []

    function focusCard() {
        const card = current
        if (shown && card && !card.activeFocus)
            card.present()
    }

    // The card on screen (null: none). It follows `shown` and `current`: a card goes when its request is held,
    // answered or ended, and the next shows when its turn comes.
    property var shownCard: null
    function sync() {
        const next = shown ? current : null
        if (shownCard === next)
            return
        const was = shownCard
        if (was)
            was.shown = false
        shownCard = next
        if (next) {
            next.appName = titleOf ? titleOf(next.appId) : next.appId
            next.shown = true
            next.present()
        } else if (was) {
            released()
        }
    }
    onShownChanged: sync()
    onCurrentChanged: sync()

    Connections {
        target: Platform
        function onManageRequestChanged() { host.build() }
        function onAccessRequestChanged() { host.build() }
        // Only an `always` comes here (Platform.limitReached): the answer counted only this time.
        function onLimitReached(request, app) {
            Notifications.show(qsTr("Saved for this time only"), "warning", "", "",
                               qsTr("%1 can't keep more choices. Remove one in Settings, Privacy.")
                                   .arg(host.titleOf ? host.titleOf(app) : app))
        }
    }

    // Counted by Shell.modalShown while a card is on screen (its fade-out too).
    visible: (manageCard ? manageCard.opacity > 0 : false) || (accessCard ? accessCard.opacity > 0 : false)
             || (accessPicker ? accessPicker.opacity > 0 : false)

    Loader {
        id: manageLoader
        anchors.fill: parent
        active: host.manageBuilt
        sourceComponent: ManageConfirm {
            id: manageItem
            objectName: "manageConfirm"
            u: host.u
            guideKey: host.guideKey
            onAnswered: host.answeredId = manageItem.requestId
        }
    }

    Loader {
        id: accessLoader
        anchors.fill: parent
        active: host.accessBuilt
        sourceComponent: AccessCard {
            id: accessItem
            objectName: "accessCard"
            u: host.u
            guideKey: host.guideKey
            guest: host.guestSeat
            onAnswered: host.answeredId = accessItem.requestId
            onAnswerFailed: {
                if (host.answeredId === accessItem.requestId)
                    host.answeredId = ""
            }
        }
    }

    Loader {
        id: pickerLoader
        anchors.fill: parent
        active: host.pickerBuilt
        sourceComponent: AccessPicker {
            id: pickerItem
            objectName: "accessPicker"
            u: host.u
            guideKey: host.guideKey
            guest: host.guestSeat
            severalHash: host.severalHash
            onAnswered: host.answeredId = pickerItem.requestId
            onAnswerFailed: {
                if (host.answeredId === pickerItem.requestId)
                    host.answeredId = ""
            }
        }
    }
}
