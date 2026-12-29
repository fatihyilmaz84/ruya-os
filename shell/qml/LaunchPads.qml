import QtQuick
import RuyaShell

// Which pads a launch gets, and that they are there before the game (RUY-837, RUY-2303; 06 §5.1, §5.5). `begin` asks
// Library1 which controller the app sees for the signed-in profile (GetControllerChoice), then Input1 for those pads
// (PreparePads), and `ready` says the game may start. Both steps share one second (`limitMs`): Library1 has `askMs` of
// it, so that an answer that does not come still leaves the time to make Xbox pads. No answer, an error, no choice and
// an unknown word are all "xbox".
//
// One launch at a time: `begin` ends the one before it, `cancel` ends it when the splash goes. Every call has a number
// and only the answers of this launch's own calls count: a late one is dropped, whatever app it names.
//
// It also keeps what each run started with, by its instance: Input fixes the pads for the run, and every route that
// names the run says the same word again (`padsOf`, InputRoute), also when the player has changed the choice since.
// And the item it started (the ROM, else the app's own), which PreparePads names and a route names until Session1's
// record of the run does (`itemOf`, 06 §7.1).
QtObject {
    id: flow

    readonly property int limitMs: 1000
    readonly property int askMs: 400

    // The game may start now, whether its pads are ready or not.
    signal ready(string appId, string profile)

    // The launch whose pads are asked for: { appId, profile, item (the ROM, else ""), pads ("" until chosen) }, or null.
    property var current: null
    // The number of the call that is waited for, 0 when none is.
    property int asked: 0
    property int prepared: 0

    // Launches Session1 has not answered yet, by launchKey: { appId, profile, pads, item (the Library item that runs) }.
    property var starting: ({})
    // instance -> { appId, pads, item }. A run that has exited keeps its word until the next start: its window can still be in
    // front, and a route that names it must not say another one.
    property var runs: ({})

    function begin(appId, profile, item) {
        cancel()
        current = { appId: appId, profile: profile, item: item, pads: "" }
        limit.restart()
        if (Library.profile !== profile) {      // the answer would be someone else's
            choose("xbox")
            return
        }
        askLimit.restart()
        asked = Library.controllerChoiceOfApp(appId)
    }

    function cancel() {
        limit.stop()
        askLimit.stop()
        asked = 0
        prepared = 0
        current = null
    }

    function choose(pads) {
        askLimit.stop()
        asked = 0
        current = Object.assign({}, current, { pads: pads })
        prepared = Input.preparePads(current.appId, libraryItem(current), current.profile, pads)
    }

    // The Library item a launch runs: its ROM, also in an app chosen for this once, else the app's own.
    function libraryItem(launch) {
        return launch.item !== "" ? launch.item : "flatpak:" + launch.appId
    }

    function finish() {
        const launch = current
        cancel()
        const next = Object.assign({}, starting)
        next[launchKey(launch.item, launch.appId, launch.profile)] = { appId: launch.appId, profile: launch.profile,
                                                                       pads: launch.pads, item: libraryItem(launch) }
        starting = next
        ready(launch.appId, launch.profile)
    }

    // What Session1's answer names a launch by: the ROM for LaunchItem, else the app.
    function launchKey(item, appId, profile) {
        return (item !== "" ? item : appId) + "|" + profile
    }

    // Session1 answered: the run it started keeps its word under its instance.
    function answered(key, status, instance) {
        const launch = starting[key]
        if (launch === undefined)
            return
        if (status === "ok" && instance !== "") {
            const known = {}
            for (const run of Session.running) {
                if (runs[run.instance] !== undefined)
                    known[run.instance] = runs[run.instance]
            }
            known[instance] = { appId: launch.appId, pads: launch.pads, item: launch.item }
            runs = known
        }
        const next = Object.assign({}, starting)
        delete next[key]
        starting = next
    }

    // What this shell started the run with, undefined when it did not (or its app is another than the one asked for).
    function launchOf(instance, appId, profile) {
        const run = runs[instance]
        if (run !== undefined)
            return run.appId === appId ? run : undefined
        // Its window can be there before Session1's answer names the instance.
        return Object.values(starting).find(s => s.appId === appId && s.profile === profile)
    }
    // Its word for the pads, "" for a run it does not know.
    function startedWith(instance, appId, profile) {
        return launchOf(instance, appId, profile)?.pads ?? ""
    }
    // Its item, "" for a run it does not know.
    function itemOf(instance, appId, profile) {
        return launchOf(instance, appId, profile)?.item ?? ""
    }
    // The word for a route that names the run.
    function padsOf(instance, appId, profile) {
        return startedWith(instance, appId, profile) || "xbox"
    }

    readonly property Timer limit: Timer {
        interval: flow.limitMs
        onTriggered: {
            if (flow.current.pads === "")       // the shell itself stood still: the pads come late, not never
                flow.choose("xbox")
            console.warn("ruya-shell: Input1 PreparePads", flow.current.appId, "did not answer in time; the app starts anyway")
            flow.finish()
        }
    }
    readonly property Timer askLimit: Timer {
        interval: flow.askMs
        onTriggered: {
            console.warn("ruya-shell: Library1 GetControllerChoice", flow.current.appId, "did not answer in time; the app gets Xbox pads")
            flow.choose("xbox")
        }
    }

    readonly property Connections choices: Connections {
        target: Library
        function onControllerChoiceAnswered(id, status, choice, pads, why, ask) {
            if (flow.asked === 0 || ask !== flow.asked)
                return
            flow.choose(status === "ok" && pads === "match" ? "match" : "xbox")
        }
    }
    readonly property Connections preparations: Connections {
        target: Input
        function onPadsPrepared(call, status) {
            if (flow.prepared === 0 || call !== flow.prepared)
                return
            if (status !== "ok")
                console.warn("ruya-shell: Input1 PreparePads", flow.current.appId, "answered", status + "; the app starts anyway")
            flow.finish()
        }
    }
    readonly property Connections launches: Connections {
        target: Session
        function onLaunchFinished(appId, profile, status, instance) {
            flow.answered(flow.launchKey("", appId, profile), status, instance)
        }
        function onLaunchItemFinished(item, profile, status, instance) {
            flow.answered(flow.launchKey(item, "", profile), status, instance)
        }
    }
}
