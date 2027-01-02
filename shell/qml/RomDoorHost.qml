pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The ROM door's cards over the app that asked (ADR-048 A11.3, A12.4; 04 §5.6 "The ROM door's shell surfaces";
// RUY-1736, RUY-1738, RUY-1766, RUY-1770). One host in the Shell's modal layer for every request an app makes of the
// player: it shows one card at a time and builds each card when the first request of its kind comes. The cards: the
// manager door's delete (ManageConfirm), start-import (ImportSheet, RUY-1740), choose-default-app (ManageDefaultApp,
// RUY-1818: the Play with picker for a system) and move, add-location and remove-location (ManageDrive, RUY-2290), the ROM access card (AccessCard:
// hash, system, all) and the ROM access picker (AccessPicker: pick, and a hash that several entries match, which the
// access card reads and hands over here).
//
// Which request (RUY-1770): per kind (Platform.manageRequests by action, Platform.accessRequests, all oldest first) the
// host hands its cards one request, the oldest of `frontApp` (the app in front, the Shell's romDoorApp), else the
// oldest of that kind; of the cards that take theirs, the front app's goes first, then the oldest (one `seq` counter
// numbers both doors). So an older request of an app that is not in front never holds the front app's: it keeps its place, and its
// card shows when its app comes to the front, until the service ends it (600 s, ManageClosed / AccessClosed: no shell
// timer). The choice is a pure binding of the two lists and `frontApp`: the Hub or a modal over the app changes
// neither, so a held card is handed nothing new and reads nothing again. Each answer names its request.
//
// The host keeps the choice, the front-app rule and the one-card rule; each card reads its own words (from its
// `request` only) and says when it is `ready` (before that nothing shows: nothing flashes), whether it takes its
// request at all (`pending`: a `pick` is the picker's, a hash the access card's until its read finds several matches,
// then the picker's) and whether the active profile may answer it (`allowed`: a delete and the drives' three need the admin who
// asked, Platform.mayManage; an import and a default app the profile that asked, no guest; an access request only needs to be the active profile's, guests and non-admins included).
// A card is shown only while `canShowFor(app)` (the Shell's rule: that app is `frontApp`, with no Hub, other modal,
// close screen or screen saver over it); otherwise it is held. The app is not frozen while a card is up; the Shell routes
// its pads to "overlay" and the card has the keys. While an app is launched, `frontApp` is that app once Session1 started
// it (RUY-1940): its card shows over the launch splash, which keeps its place under the card ("Still starting" waits),
// and stays up when the app's window takes over; every other app's request is held until the splash is gone.
//
// An answered request (`answering`, Platform's: from the answer's send until the service's reply) is hidden at once; an
// access answer the service could not take (`failed`: the request stays open, no longer answering) brings its card
// back. A confirmed delete hides when its answer is sent, after the delete returned. An `always` that the store could
// keep only this time (Platform.limitReached) is the warning toast "Saved for this time only".
//
//   frontApp           the app in front for the ROM door ("" for none; the Shell's romDoorApp)
//   canShowFor(appId)  the Shell's front-app rule (function)
//   titleOf(appId)     the app's name for the card's words (function)
//   hubOpened()        the player opened the Hub from a card (the Shell takes Guide before the card sees it)
//   shown              a card is up (the Shell's input route, hint bar, focus and modalShown read it)
//   modalHints         what the hint bar says while it is up
//   focusCard()        gives the card the focus (Shell.focusCurrent), unless it has it
//   released()         a card that was up went away: the Shell gives the focus back when nothing else took it
Item {
    id: host

    property real u: 1
    property string frontApp: ""
    property var canShowFor: null
    property var titleOf: null

    signal released()
    // The Play with picker's Store row (choose-default-app): the Store's apps that play `system`.
    signal storeRequested(string system, string systemName)

    // The request of a door's list (oldest first) that its cards get: the oldest of the app in front, else the oldest
    // ({} for none).
    function choose(requests) {
        const own = host.frontApp !== "" ? requests.find(r => r.app === host.frontApp) : undefined
        return own ?? requests[0] ?? ({})
    }
    // The manager door holds four kinds of card: the delete card, the import sheet, the default app's picker and the drives' card each
    // get the request of their actions (one open request per instance, A12.4, so each kind is chosen the same way).
    readonly property var deleteRequest: choose(Platform.manageRequests.filter(r => r.action === "delete"))
    readonly property var importRequest: choose(Platform.manageRequests.filter(r => r.action === "start-import"))
    readonly property var defaultAppRequest: choose(Platform.manageRequests.filter(r => r.action === "choose-default-app"))
    readonly property var driveRequest: choose(Platform.manageRequests.filter(r => ["move", "add-location", "remove-location"].includes(r.action)))
    readonly property var accessRequest: choose(Platform.accessRequests)

    // Each card is built for the first request of its door, then kept (one card, reused by every request).
    property bool manageBuilt: false
    property bool importBuilt: false
    property bool defaultAppBuilt: false
    property bool driveBuilt: false
    property bool accessBuilt: false
    property bool pickerBuilt: false
    function build() {
        if (deleteRequest.request !== undefined)
            manageBuilt = true
        if (importRequest.request !== undefined)
            importBuilt = true
        if (defaultAppRequest.request !== undefined)
            defaultAppBuilt = true
        if (driveRequest.request !== undefined)
            driveBuilt = true
        if (accessRequest.request !== undefined)
            accessBuilt = true
        if (accessRequest.scope === "pick" || severalHash !== null)
            pickerBuilt = true
    }
    onDeleteRequestChanged: build()
    onImportRequestChanged: build()
    onDefaultAppRequestChanged: build()
    onDriveRequestChanged: build()
    onAccessRequestChanged: build()
    Component.onCompleted: build()

    readonly property ManageConfirm manageCard: manageLoader.item as ManageConfirm
    readonly property ImportSheet importSheet: importLoader.item as ImportSheet
    readonly property ManageDefaultApp defaultAppCard: defaultAppLoader.item as ManageDefaultApp
    readonly property ManageDrive driveCard: driveLoader.item as ManageDrive
    readonly property AccessCard accessCard: accessLoader.item as AccessCard
    readonly property AccessPicker accessPicker: pickerLoader.item as AccessPicker
    // The hash request that the access card found several matches for, with what it read: the picker's, which reads
    // nothing again ({ request, matches, systems }, or null).
    readonly property var severalHash: accessCard && accessCard.several
                                       ? { request: accessCard.requestId, matches: accessCard.matches, systems: accessCard.systems }
                                       : null
    onSeveralHashChanged: build()

    // The card of the request to show, or null: of the cards that take theirs, the front app's first, then the oldest.
    readonly property var current: {
        let best = null
        for (const card of [manageCard, importSheet, defaultAppCard, driveCard, accessCard, accessPicker]) {
            if (!card || !card.pending)
                continue
            const front = host.frontApp !== "" && card.appId === host.frontApp
            const bestFront = best !== null && host.frontApp !== "" && best.appId === host.frontApp
            if (!best || (front && !bestFront) || (front === bestFront && card.seq < best.seq))
                best = card
        }
        return best
    }
    readonly property string currentId: current ? current.requestId : ""

    readonly property bool shown: {
        const card = current
        if (!card || !card.ready || card.request.answering === true)
            return false
        return host.canShowFor !== null && host.canShowFor(card.appId) && card.allowed
    }
    readonly property var modalHints: shown ? current.modalHints : []

    // The player opened the Hub from a card: the picker's request is answered `cancel`; the other cards are held and come back.
    function hubOpened() {
        if (accessPicker && current === accessPicker)
            accessPicker.cancel()
    }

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
        // Only an `always` comes here (Platform.limitReached): the answer counted only this time.
        function onLimitReached(request, app) {
            Notifications.show(qsTr("Saved for this time only"), "warning", "", "",
                               qsTr("%1 can't keep more choices. Remove one in Settings, Privacy.")
                                   .arg(Notifications.named(host.titleOf ? host.titleOf(app) : app)),
                               { answersPlayer: true })     // the answer to the player's own choice: shows at once (RUY-1772)
        }
    }

    // Counted by Shell.modalShown while a card is on screen (its fade-out too). From the card's first moment, when its
    // fade is still at 0: it takes the keys then, and its buttons have to be there for them (RUY-2534).
    visible: shownCard !== null || (manageCard ? manageCard.opacity > 0 : false) || (importSheet ? importSheet.opacity > 0 : false)
             || (defaultAppCard ? defaultAppCard.opacity > 0 : false)
             || (driveCard ? driveCard.opacity > 0 : false)
             || (accessCard ? accessCard.opacity > 0 : false) || (accessPicker ? accessPicker.opacity > 0 : false)

    Loader {
        id: manageLoader
        anchors.fill: parent
        active: host.manageBuilt
        sourceComponent: ManageConfirm {
            objectName: "manageConfirm"
            u: host.u
            request: host.deleteRequest
        }
    }

    Loader {
        id: importLoader
        anchors.fill: parent
        active: host.importBuilt
        sourceComponent: ImportSheet {
            objectName: "importSheet"
            u: host.u
            request: host.importRequest
        }
    }

    Loader {
        id: defaultAppLoader
        anchors.fill: parent
        active: host.defaultAppBuilt
        sourceComponent: ManageDefaultApp {
            objectName: "manageDefaultApp"
            u: host.u
            guest: Profiles.activeIsGuest
            request: host.defaultAppRequest
            onStoreRequested: (system, systemName) => host.storeRequested(system, systemName)
        }
    }

    Loader {
        id: driveLoader
        anchors.fill: parent
        active: host.driveBuilt
        sourceComponent: ManageDrive {
            objectName: "manageDrive"
            u: host.u
            titleOf: host.titleOf
            request: host.driveRequest
        }
    }

    Loader {
        id: accessLoader
        anchors.fill: parent
        active: host.accessBuilt
        sourceComponent: AccessCard {
            objectName: "accessCard"
            u: host.u
            guest: Profiles.activeIsGuest
            request: host.accessRequest
        }
    }

    Loader {
        id: pickerLoader
        anchors.fill: parent
        active: host.pickerBuilt
        sourceComponent: AccessPicker {
            objectName: "accessPicker"
            u: host.u
            guest: Profiles.activeIsGuest
            severalHash: host.severalHash
            request: host.accessRequest
        }
    }
}
