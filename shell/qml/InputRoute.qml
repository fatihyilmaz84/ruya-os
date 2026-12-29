import QtQuick
import RuyaShell

// Tells Ruya Input who is in front (RUY-409, 06 §5.1-5.2, Input1.SetRoute), as UsagePresence tells
// the play ledger: the shell is the only source of the route. Shell.qml feeds it what it already
// knows; this object works out the route and sends it on every change:
//   locked   nobody is signed in (the picker, its PIN pad after Lock or a switch, no profile yet):
//            never with a profile, so no game can keep a pad
//   shell    Home, a page, the Hub over Home, or a window whose running instance the shell does not
//            know (Input1 needs the instance and the app id for "app"), with no game held (below)
//   overlay  the Hub, a held Guide, a system dialog or the screen saver over the app in front, or that app frozen:
//            always with its instance and app id, so its pads stay, held in neutral (RUY-541: a
//            Freeze by the Hub keeps them; a one-pad game keeps the player's pad). Also with no app
//            in front while Shell.qml names a held game (RUY-611): one frozen behind Home or the Hub,
//            or one being stopped (any stop: Close, Force quit, the system going down; RUY-1238) until
//            it has exited, so a game that saves its controller choice on quit (LibreQuake: "Gamepad
//            removed" -> joy_device -1) still finds its pads; a stopping game's own window in front
//            (`heldInFront`) holds them the same way
//   app      the app in front has the keys and is not frozen
// Two gaps between windows keep the pads (RUY-814; Input destroys them on "shell"):
//   - a new window whose instance Session1 has not yet named (`lookupPending`) holds the last sent
//     "app"/"overlay" of this profile while that instance still runs, until the reply comes (no timer):
//     the reply naming the same instance changes nothing, another instance or none sends where it ends up;
//   - the last window of a running instance closing, and the next one not mapped yet (an installer, then
//     the game): Shell.qml names the instance as the held game ("overlay") for `windowGapMs`.
// A window of the same client (same pid) takes its sibling's instance at once and has no lookup.
// The Thaw (overlay -> app with the same instance) gives the app the same pads back. Lock, a profile
// change and Home with no game held ("locked" or "shell", no instance) still make Input destroy them. The calls are
// coalesced to one per event-loop turn (Qt.callLater), so a change that moves several inputs at once
// (Lock clears the profile and the app in front) sends only where it ends up. A failed call is
// logged by Input and sent again with the next change; Input also sends the route again when the
// service restarts.
QtObject {
    id: router

    property bool signedIn: false
    // Profiles.activeProfile.
    property string profile: ""
    // An app item has the screen (not behind Home, shown to the signed-in profile).
    property bool appInFront: false
    // Session1's instance and Flatpak id of the app in front ("" when the shell does not know them).
    property string instance: ""
    property string appId: ""
    // The `item` of that instance's Session1 record, "" while there is none.
    property string recordItem: ""
    // The Library item id the shell started a run with, function (instance, appId) (LaunchPads.itemOf; "" for a run it
    // does not know).
    property var itemOf: (instance, appId) => ""
    // The item of what the app in front runs (itemFor). Another one for the same instance is sent at once: Input gives
    // the same pads that game's controls (06 §7.1).
    property string item: itemFor(instance, appId, recordItem)
    // The app in front is frozen (the Hub paused it; a Thaw may be on its way).
    property bool frozen: false
    // Which pads the run a route names started with, function (instance, appId) -> "match" or "xbox" (LaunchPads.padsOf;
    // "xbox" for a run it does not know). Sent with every route that names one (Input1.SetRoute): Input fixes them for
    // the run, and one that restarted has only this to make them again.
    property var padsOf: (instance, appId) => "xbox"
    // Something of the shell covers the app and takes the keys (the Hub, a system dialog, the saver).
    property bool overlay: false
    // A game whose pads outlive the screen (RUY-611), used with no app in front: Session1's instance and
    // Flatpak id of a frozen game behind Home, or of a game being stopped until it has exited (the stop
    // hold, RUY-1238: Close, Force quit, the system going down; Shell.qml).
    property string heldInstance: ""
    property string heldAppId: ""
    // The `item` of its record, as `recordItem` is for the app in front.
    property string heldRecordItem: ""
    readonly property string heldItem: itemFor(heldInstance, heldAppId, heldRecordItem)
    // The window in front is the held game's own, which is being stopped (RUY-1238): the hold applies
    // with it in front too, as the shell no longer names the instance of a stopping app's window.
    property bool heldInFront: false

    // The instance lookup of the app in front is pending (RUY-814): a window just mapped and Session1
    // has not yet said which instance its process belongs to (Shell.qml: the focused record's `pending`).
    property bool lookupPending: false
    // The instances Session1 lists as running, for the window hold below.
    property var runningInstances: []

    // What was last sent (the hold below keeps it).
    property string sentRoute: ""
    property string sentInstance: ""
    property string sentAppId: ""
    property string sentItem: ""
    property string sentProfile: ""

    readonly property bool holding: signedIn && (!appInFront || heldInFront) && heldInstance !== "" && heldAppId !== ""

    // The window hold (RUY-814): while the front window's instance is not yet known, the last sent
    // "app"/"overlay" of this profile stays, as long as that instance still runs. A second window of a
    // running game (xwayland-satellite gives each X window its own surface) would else send "shell" for
    // one reply's time, and Input destroys the pads on "shell". It needs no timer: the reply ends it
    // (a reply naming another instance or none sends where things end up).
    readonly property bool windowHold: signedIn && appInFront && lookupPending && instance === ""
                                       && (sentRoute === "app" || sentRoute === "overlay")
                                       && sentInstance !== "" && sentAppId !== "" && sentProfile === profile
                                       && runningInstances.includes(sentInstance)

    readonly property string route: !signedIn ? "locked"
                                  : holding ? "overlay"
                                  : windowHold ? (overlay ? "overlay" : sentRoute)
                                  : !appInFront || instance === "" || appId === "" ? "shell"
                                  : overlay || frozen ? "overlay" : "app"
    readonly property string routeInstance: holding ? heldInstance
                                          : windowHold ? sentInstance
                                          : route === "app" || route === "overlay" ? instance : ""
    readonly property string routeAppId: holding ? heldAppId
                                       : windowHold ? sentAppId : routeInstance !== "" ? appId : ""
    readonly property string routeItem: holding ? heldItem
                                      : windowHold ? sentItem : routeInstance !== "" ? item : ""
    readonly property string routeProfile: route === "locked" ? "" : profile

    readonly property string routePads: routeInstance !== "" ? padsOf(routeInstance, routeAppId) : ""

    readonly property string request: route + "|" + routeInstance + "|" + routeAppId + "|" + routeItem + "|" + routeProfile
                                      + "|" + routePads

    // The one order for the item of a run (06 §7.1): its record's; else what was last sent for this instance, so that a
    // record that is gone for a moment does not turn a ROM into its emulator and back (Input lets go of what is held at
    // every change); else what the shell started it with; else the app's own. One Input1 would answer "invalid" for this
    // app is passed over: a failed route means no pads in the game.
    function itemFor(instance, appId, recordItem) {
        if (instance === "" || appId === "")
            return ""
        const own = "flatpak:" + appId
        const takes = item => item === own || /^(rom:[0-9a-f]{32}|steam:[0-9]{1,10})$/.test(item)
        if (takes(recordItem))
            return recordItem
        if (instance === sentInstance && takes(sentItem))
            return sentItem
        const started = itemOf(instance, appId)
        return takes(started) ? started : own
    }

    function send() {
        // Read before any "sent" value changes: `item` follows them.
        const now = { route: route, instance: routeInstance, appId: routeAppId, item: routeItem, profile: routeProfile,
                      pads: routePads }
        sentRoute = now.route
        sentAppId = now.appId
        sentProfile = now.profile
        sentItem = now.item
        sentInstance = now.instance
        Input.setRoute(now.route, now.instance, now.appId, now.item, now.profile, now.pads)
    }

    onRequestChanged: Qt.callLater(router.send)
    Component.onCompleted: send()
}
