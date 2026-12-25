import QtQuick
import RuyaShell

// The Ruya Hub pauses the game (T-457, 02 §1.6, ADR-033 point 3), and so does "Who's playing?" (RUY-122,
// 02 §1.9), and so does Guide from its press on (GuideHold, 02 §1.4b): `overlayOpen` is any of them, and the rest reads
// "the Hub" for all. When the Hub opens over an app it asks Session1 to freeze that app, and an app that comes to the front
// under the open Hub (a game that was starting) is frozen there; whenever the Hub is closed and an app this object froze is the
// one in front again, it thaws it. So Resume, B and Guide thaw the app they return to, Home leaves it
// frozen behind Home (ADR-019) until its Running card brings it back, and "Switch to" brings the
// chosen app to the front (thawed if it was frozen) while the old one stays frozen. Close game is a
// plain Stop: ruya-session thaws a frozen app before it stops it. With the setting off nothing is
// frozen by the Hub.
//
// `asked` holds the instances this object asked to freeze and has not thawed: a Freeze still on its
// way counts (a quick B after Guide sends Thaw right behind it; the service serves them in order). A
// refused or failed Freeze takes the instance out again, so no Thaw follows and nothing is shown as
// paused (the Hub reads the record's `frozen`, which only the service's answer sets). `thawing` holds
// the Thaws on their way; an instance leaves it only with the answer. A failed Thaw says so in a toast;
// the game is then frozen and in neither list, so the sweep (below) or the next Hub over it retries.
//
// **Steam and its games are one whole (RUY-2258).** Session1 freezes and thaws a parent's games with it (ADR-041 point 7), a
// sleep marks the games alone (Steam itself is never frozen, ADR-042), a change of profile marks Steam too (ADR-046), and
// the window in front is Steam's for an X11 game (its X server's process) and the game's own for a Wayland one. So what is
// asked, thawed and remembered here is always `whole(instance)`: the parent of a game, else the instance itself. Two games of
// one Steam pause and resume together.
//
// The sweep: a frozen app of the signed-in profile that is in neither list was frozen behind this
// object's back (a shell restart while a game was frozen, a Thaw the service refused because the
// profile was switched as the Hub closed, a Freeze served after its Thaw, which since RUY-570 can only
// happen for `asked` apps: the service announces the profile change's freezes inside the freezer's turn): it is thawed. It runs on
// every change of the running list and of the signed-in profile.
//
// Without a window nothing waits for the player (RUY-2285): a game that is starting opens and closes windows (a Windows
// game's setup), and one of them under the Hub had it frozen for good, for no Resume reaches a game that is never in front.
// So a whole this object froze whose last window went runs on (`runWindowless`), also under the open Hub. Under a pausing
// overlay it is paused again as its next window comes; behind Home that window comes to the front, running. One the sleep
// froze waits all the same (ADR-051): its Running card and Switch to resume it.
//
// The belt (T-464): an app that waits, was seen frozen (`paused`) and runs again while another app or Home is in front is frozen
// again (`rebelt`). Shell never makes a frozen app the front app by itself (Shell.fallbackFront).
//
// The sleep (ADR-051, RUY-1548): ruya-session freezes every app before the system sleeps (the record's
// `frozenBy` "sleep") and answers a Thaw with "sleeping" until the wake. Only the player resumes such an
// app: this object adopts it into `asked` (the sweep never thaws it), so Resume, B, Guide, the Running card
// and Switch to thaw it like a game the Hub paused, and when it is the app in front with no pausing overlay
// open, `sleptInFront` asks Shell to open the Hub over it. A Thaw answered "sleeping" (a Resume that crossed
// the sleep) is adopted the same way: the game is frozen again by then.
QtObject {
    id: pause

    // A pausing overlay is open: the Hub (QuickMenu), "Who's playing?" (RUY-122) or a held Guide. All pause alike.
    property bool overlayOpen: false
    // The Session1 instance of the app in front ("" when none is: Home, a page, nobody signed in).
    property string front: ""
    // The Session1 instance of each window the signed-in profile has, behind Home too; "" for a window whose app is not known
    // (yet): it may be any app's.
    property var windows: []
    // DeviceSettings.pauseGamesInHub.
    property bool pauseOn: true
    // Profiles.activeProfile: only its apps can be thawed (Session1 refuses the others).
    property string profile: ""

    // The Hub closed over a game this object froze and its Thaw goes out (Resume, B, Guide; the sweep's
    // Thaws are not this): the shell times it (HubProbe, RUY-405).
    signal resuming(string instance)
    // The app in front, with no pausing overlay open, was frozen by the sleep (ADR-051): Shell opens the Hub
    // over it, so the player sees how to resume.
    signal sleptInFront(string instance)

    property var asked: []                  // of wholes, as `thawing`
    property var thawing: []
    // The Freezes on their way (the Hub's and the belt's, below); an instance leaves it with the answer.
    property var freezing: []
    // The instances that wait for the player and were seen frozen since: what the belt may freeze again. A game that starts
    // while Steam waits behind Home is not one: it has to run until its window is there (RUY-2258).
    property var paused: []
    onAskedChanged: notePaused()

    function forget(instance) {
        if (asked.includes(instance))
            asked = asked.filter(i => i !== instance)
    }

    // What `instance` is frozen and thawed with: its parent while that runs, else itself ("" for no app in front).
    function whole(instance) {
        const parent = Session.running.find(r => r.instance === instance)?.parent ?? ""
        return Session.running.some(r => r.instance === parent) ? parent : instance
    }

    // `instance` waits for the player.
    function holds(instance) {
        return asked.includes(whole(instance))
    }

    function notePaused() {
        paused = Session.running.filter(r => holds(r.instance) && (r.frozen === true || paused.includes(r.instance)))
                                .map(r => r.instance)
    }

    function thaw(instance) {
        const all = whole(instance)
        forget(all)
        if (!thawing.includes(all))
            thawing = thawing.concat([all])
        Session.thaw(all)
    }

    // Thaws `instance` if it was frozen here.
    function release(instance) {
        if (holds(instance)) {
            resuming(whole(instance))           // whose Thaw is answered
            thaw(instance)
        }
    }

    // The app in front, with the Hub closed, runs: thaw it if it was frozen here.
    function sync() {
        if (!overlayOpen && front !== "")
            release(front)
    }

    // An app the sleep froze (ADR-051) waits for the player: it is this object's to resume from now on, and
    // with no pausing overlay over it in front, the Hub is asked for.
    function adopt(instance) {
        if (!holds(instance))
            asked = asked.concat([whole(instance)])
        if (!overlayOpen && whole(front) === whole(instance))
            sleptInFront(front)
    }

    // A whole of which the sleep froze any part waits for the player, whatever froze the rest.
    function sweep() {
        if (profile === "")
            return
        for (const r of Session.running) {
            const all = whole(r.instance)
            if (r.profile !== profile || r.frozen !== true || asked.includes(all) || thawing.includes(all))
                continue
            if (Session.running.some(o => o.frozen === true && o.frozenBy === "sleep" && whole(o.instance) === all))
                adopt(all)
            else
                thaw(all)
        }
    }

    // The belt (T-464): an app this object froze that runs again while another app (or Home) is in
    // front was thawed by something else, and would run unseen: it is frozen again. This lives here,
    // not in Shell, because `asked` is this object's state and the Thaws it sends itself leave `asked`
    // first (a Resume, Switch to and B are never undone). Only a running instance is frozen again: a
    // game being closed (Close game, a thermal stop) is thawed on purpose so that it can quit.
    function rebelt() {
        notePaused()
        if (profile === "")
            return
        for (const r of Session.running) {
            if (r.profile === profile && r.frozen !== true && r.state === "running" && r.instance !== front
                    && paused.includes(r.instance) && !freezing.includes(r.instance)) {
                freezing = freezing.concat([r.instance])
                Session.freeze(r.instance)
            }
        }
    }

    // A whole that waits with no window left runs on (above). Not while a window's app is unknown: it may be the game's.
    function runWindowless() {
        if (windows.includes(""))
            return
        for (const all of asked) {
            const parts = Session.running.filter(r => whole(r.instance) === all)
            if (parts.length > 0 && parts.every(r => r.profile === profile && r.frozenBy !== "sleep" && !windows.includes(r.instance)))
                thaw(all)
        }
    }

    // The app in front, under the open Hub, is paused: also a game that was starting when the Hub paused its Steam, once its
    // own window comes (that Freeze did not reach it).
    function pauseFront() {
        if (!overlayOpen || !pauseOn || front === "")
            return
        const all = whole(front)
        const missed = front !== all && Session.running.some(r => r.instance === front && r.frozen !== true)
        if (holds(front) && !missed)
            return
        if (!holds(front))
            asked = asked.concat([all])
        freezing = freezing.concat([all])
        Session.freeze(all)
    }

    onOverlayOpenChanged: {
        if (overlayOpen)
            pauseFront()
        else
            sync()
    }
    onFrontChanged: {
        sync()
        // Once the event is over: "Switch to" brings its app to the front and closes the Hub right after.
        Qt.callLater(pauseFront)
    }
    // Once the event is over: the windows, the front and the profile then belong to one state.
    onWindowsChanged: Qt.callLater(runWindowless)
    onProfileChanged: sweep()

    property Connections answers: Connections {
        target: Session
        function onRunningChanged() {
            pause.sweep()
            pause.rebelt()
        }
        function onFreezeFinished(instance, status) {
            pause.freezing = pause.freezing.filter(i => i !== instance)
            if (status !== "ok") {              // the game keeps running: no Thaw will be needed
                pause.paused = pause.paused.filter(i => i !== instance)
                pause.forget(instance)
            }
        }
        function onThawFinished(instance, status) {
            pause.thawing = pause.thawing.filter(i => i !== instance)
            if (status === "failed") {
                // Still frozen: the next Hub over it freezes it again (a no-op for the service) and
                // its close thaws it; the sweep also tries again on the next change of the list.
                // Critical (RUY-413): the game stays frozen in front, so the player must see how to go on.
                Notifications.show(qsTr("Could not resume the game"), "warning", "", "", qsTr("Open Ruya Hub and choose Resume."),
                                   { urgency: "critical" })
            }
            // "sleeping" (ADR-051): the Thaw crossed the sleep, which froze the game again; it is the
            // player's to resume after the wake.
            if (status === "sleeping")
                pause.adopt(instance)
            // "not-allowed" (the profile changed as the Hub closed): the sweep thaws it when the
            // profile is back; "not-running": it is gone.
        }
        function onAppExited(instance) {
            pause.forget(instance)
            pause.thawing = pause.thawing.filter(i => i !== instance)
            pause.freezing = pause.freezing.filter(i => i !== instance)
        }
    }
}
