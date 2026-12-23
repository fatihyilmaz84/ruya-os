import QtQuick
import RuyaShell

// Play with of one ROM item (RUY-1415, 04 §5.6, ADR-048 A13): the signed-in profile's answer of Library1 PlayWith and
// the candidates of PlayWithCandidates, read together (load(): two calls, whatever the number of candidates), and what
// they mean for the game options page's row and for the picker. The Library facade follows the signed-in profile; a
// change of profile reads both again, and so does a change of the library (Library1 ItemsChanged: an emulator came or
// went). The game page's Play and its status line read the same object (RUY-1702).
//
// It is also the Play with picker's source (PlayWithSource, RUY-1684): the rows are the candidates (the system's default
// first, then the other emulators, then the .play ports made for this ROM), and a choice goes to Library1 SetPlayWith
// in the layer the picker's toggle names. Nothing signals a change of the stored choice, so the source asks again after
// its own last "ok" (and after a refusal).
//
// A store belongs to the one it was asked for: `asker` (the request, for an owner that is kept for every request; "" on
// a page), the item and the signed-in profile. Only its own asker hears `settled` or `refused` and is `busy` with it; for
// another one it finishes in silence (a move between the layers takes its second step), and what that one stores waits
// for it. A change of profile ends every store: the answer to a profile that left never comes, and no step of its goes
// to another.
//
// `itemId` may also be a system ("system:<id>", ADR-048 A17.2; RUY-1818: a manager app's ChooseDefaultApp): the answers
// are then the system's apps and its default, and a choice is stored as that default. There is no row to follow a
// default with, and no app at all is said in the picker (`emptyLabel`).
//
// Every word is a binding that calls qsTr, so it follows a change of the UI language.
PlayWithSource {
    id: playWith

    // The ROM item ("rom:<entry-id>") or the system ("system:<id>"); `systemName` (PlayWithSource) is its system's display name ("Super Nintendo").
    property string itemId
    // The system's id ("snes"), for a surface that may point at the Store's apps for it (`storeHasApps`).
    property string system
    // Who asks now: what is stored from here on is theirs, and nothing that was under way before is.
    property string asker
    readonly property bool ofSystem: itemId.startsWith("system:")

    // { status, app, origin } of PlayWith and { status, candidates } of PlayWithCandidates; null until answered.
    property var answer: null
    property var listed: null

    // Both answers are in, and everything read from them here has followed: set last (take(), load()), so whoever acts on it
    // never sees one binding ahead of another. Act on `ready`, never on a change of `state` or of another binding here.
    property bool ready: false
    // Library1 answered neither "ok" nor "no_app" (PlayWith), or not "ok" (the candidates).
    readonly property bool failed: state === "failed"
    // [{ app, name, kind, chosen, isDefault }], by name (Library1's order).
    readonly property var candidates: listed !== null && listed.status === "ok" ? listed.candidates : []
    // Where Play's app comes from: "item_all" | "item" | "system_all" | "system" | "only", or "" (none).
    readonly property string origin: answer !== null && answer.status === "ok" ? answer.origin : ""
    readonly property string app: answer !== null && answer.status === "ok" ? answer.app : ""
    // A choice stored for this game (the profile's or the all-profiles one), which the picker can move or clear.
    readonly property bool perGame: origin === "item" || origin === "item_all"
    // A choice is stored under `key` itself: the game's own, or the system's default; and whether it is all profiles'.
    readonly property bool ownChoice: ofSystem ? origin === "system" || origin === "system_all" : perGame
    readonly property bool allProfilesChoice: origin === (ofSystem ? "system_all" : "item_all")
    // The Library1 key of the choice.
    readonly property string key: ofSystem ? itemId : "item:" + itemId

    // "loading" | "failed" | "none" (no candidate) | "choose" (candidates, nothing stored: Library1's "no_app", or the
    // only candidate, which Session1 does not start: Session1.xml LaunchItem) | "default" (the system's) | "override".
    // Read from the two answers alone, not from the bindings above, so it never passes through a state they do not name.
    readonly property string state: { // lint-ok: not an Item (a QtObject)
        if (answer === null || listed === null)
            return "loading"
        if (listed.status !== "ok" || (answer.status !== "ok" && answer.status !== "no_app"))
            return "failed"
        if (listed.candidates.length === 0)
            return "none"
        switch (answer.origin) {
        case "system":
        case "system_all": return "default"
        case "item":
        case "item_all": return "override"
        }
        return "choose"
    }

    // Why Play of `item` (this ROM's Library record) cannot start now, "" when it can: its drive first, then no app at
    // all. The game page dims Play with it (RUY-1702); the Shell's one Play decision refuses with it (RUY-1416).
    function blockedReason(item) {
        const status = blockedStatus(item)
        return status === "unavailable" ? InstallationText.romPlayReason(item)
            : status === "no-app" ? statusLine : ""
    }
    // The same rule as a code, never the translated words (ADR-048 A22, A31; a manager app's Play is answered
    // with it, in Platform1's words): "unavailable" (its drive is absent), "no-app" (no app plays the game: none of its
    // system and no port of it) or "" (it can start).
    function blockedStatus(item) {
        return InstallationText.unavailable(item) ? "unavailable"
            : state === "none" ? "no-app" : ""
    }

    function nameOf(appId) {
        return (candidates.find(c => c.app === appId) ?? {}).name ?? appId
    }
    // The system's default the player stored (Library1 `default` with a system layer's `origin`): what the game follows
    // with no choice of its own. The system's only app ("only") is none: Play does not start it unchosen, also when a
    // port stands beside it (RUY-2095).
    readonly property string defaultApp: (candidates.find(c => c.isDefault && c.origin !== "only") ?? {}).app ?? ""
    // The picker's default row, first in its list: that default when there are two or more candidates (with one,
    // choosing it stores it: the lead's decision 4 on RUY-1415).
    readonly property string defaultRowApp: !ofSystem && candidates.length >= 2 ? defaultApp : ""
    // The row in use: the app Play uses, unless nothing is stored ("choose").
    readonly property string currentApp: state === "default" || state === "override" ? app : ""

    // ---- The picker's source (PlayWithSource) ----
    // The rows as app ids, the default row first (a new answer with the same apps keeps the picker's rows).
    readonly property var rowApps: {
        const apps = candidates.map(c => c.app)
        return defaultRowApp !== "" ? [defaultRowApp].concat(apps.filter(a => a !== defaultRowApp)) : apps
    }
    entries: rowApps.map(a => ({ key: a, label: nameOf(a), detail: detailOf(a) }))
    // What a row's app is: an emulator, the system's default, or a .play port made for this ROM (Library1 `kind`; nothing
    // is said of a kind this shell does not know).
    function detailOf(appId) {
        if (appId === defaultRowApp)
            return qsTr("Emulator · default for %1").arg(systemName)
        const kind = (candidates.find(c => c.app === appId) ?? {}).kind
        return kind === "port" ? qsTr("Made for this game's file (recomp)") : kind === "emulator" ? qsTr("Emulator") : ""
    }
    currentKey: currentApp
    layered: true
    stored: ownChoice
    emptyLabel: ofSystem && state === "none" ? value : ""
    emptyDetail: detail
    storedAll: allProfilesChoice
    busy: stores.some(s => isOurs(s))

    // The stores not finished yet, in order: [{ asker, item, settles, steps: [{ key, app, all }], call }]. The first
    // one's first step is on its way as `call` (Library.setPlayWith's number); after the last "ok" the source asks again
    // and, for a row's choice (`settles`), says it is stored.
    property var stores: []

    function isOurs(store) {
        return store.asker === asker && store.item === itemId
    }
    function store(steps, settles) {
        stores = stores.concat([{ asker: asker, item: itemId, settles: settles, steps: steps, call: 0 }])
        if (stores.length === 1)
            sendStep()
    }
    function sendStep() {
        if (stores.length === 0)
            return
        const step = stores[0].steps[0]
        const call = Library.setPlayWith(step.key, step.app, step.all)
        stores = [Object.assign({}, stores[0], { call: call })].concat(stores.slice(1))
    }
    function stepDone(ok) {
        const done = stores[0]
        const others = stores.slice(1)
        if (ok && done.steps.length > 1) {
            stores = [Object.assign({}, done, { steps: done.steps.slice(1) })].concat(others)
            sendStep()
            return
        }
        const ours = isOurs(done)
        stores = others
        sendStep()
        if (done.item === itemId)
            ask()                         // what is stored now (after a refusal too: a first step may have landed)
        if (!ours)
            return
        if (!ok)
            refused()
        else if (done.settles)
            settled(true)
    }

    // A row: an app is stored for this game (or system) in the layer `all` names; the default row clears the game's own choice
    // (the game then follows the system's default); the row already stored there stores nothing.
    onChooseRequested: (choice, all) => {
        if (busy)
            return
        if (choice === defaultRowApp) {
            if (perGame)
                store([{ key: key, app: "", all: allProfilesChoice }], true)
            else
                settled(false)
            return
        }
        if (choice === app && ownChoice && allProfilesChoice === all) {
            settled(false)
            return
        }
        store([{ key: key, app: choice, all: all }], true)
    }
    // The toggle with a choice stored: set in the new layer first, then clear the old one (the game never loses its
    // choice on the way).
    onLayerRequested: all => {
        if (busy || !ownChoice || all === allProfilesChoice)
            return
        store([{ key: key, app: app, all: all }, { key: key, app: "", all: !all }], false)
    }

    // The row's value and detail (RUY-838 "Design: Play with" copy; lead decision 2 for the choose state).
    readonly property string value: {
        switch (state) {
        case "loading": return qsTr("Loading…")
        case "failed": return qsTr("Not available")
        case "none": return qsTr("None installed")
        case "choose": return qsTr("Choose")
        }
        return nameOf(app)
    }
    readonly property string detail: {
        switch (state) {
        case "none": return qsTr("No app here plays %1 games").arg(systemName)
        case "choose": return qsTr("Not chosen yet")
        case "default": return qsTr("Default for %1").arg(systemName)
        case "override":
            return defaultApp !== "" && defaultApp !== app ? qsTr("This game only · default: %1").arg(nameOf(defaultApp))
                                                           : qsTr("This game only")
        }
        return ""
    }
    // The Store's view by system lists an app that plays it (the game options' Play with opens that view).
    readonly property bool storeHasApps: Store.catalogue.length > 0 && Store.idsForSystem(system).length > 0
    // The game page's status line under Play (RUY-1702, the RUY-838 table): which app Play starts and why, what the
    // player does first, or that nothing here plays the game; "" while loading or when Library1 does not answer (Play
    // then goes ahead and the launch's answer speaks).
    readonly property string statusLine: {
        switch (state) {
        case "default": return qsTr("Plays with %1, the default for %2 games.").arg(nameOf(app)).arg(systemName)
        case "override": return qsTr("Plays with %1, chosen for this game.").arg(nameOf(app))
        case "choose": return qsTr("Choose the app that plays this game.")
        case "none": {
            const none = qsTr("No app on this console plays %1 games yet.").arg(systemName)
            return storeHasApps ? none + " " + qsTr("Get one in the Store.") : none
        }
        }
        return ""
    }

    // Both answers again, from nothing (the page opens, the profile changes).
    function load() {
        ready = false
        answer = null
        listed = null
        ask()
    }
    // One of the two answers is in (`answer` or `listed` was set).
    function take() {
        ready = answer !== null && listed !== null
    }
    // Both answers again; the old ones stay shown until the new ones come.
    function ask() {
        if (itemId === "")
            return
        Library.playWith(itemId)
        Library.playWithCandidates(itemId)
    }

    readonly property Connections replies: Connections {
        target: Library
        function onPlayWithAnswered(item, status, app, origin) {
            if (item !== playWith.itemId)
                return
            playWith.answer = { status: status, app: app, origin: origin }
            playWith.take()
        }
        function onPlayWithCandidatesListed(item, status, candidates) {
            if (item !== playWith.itemId)
                return
            playWith.listed = { status: status, candidates: candidates }
            playWith.take()
        }
        function onPlayWithSet(key, app, all, status, call) {
            if (playWith.stores.length > 0 && playWith.stores[0].call === call)
                playWith.stepDone(status === "ok")
        }
        function onProfileChanged() {
            playWith.stores = []
            playWith.load()
        }
        // An app came or went (an emulator installed or removed): the candidates may differ.
        function onItemsChanged() { playWith.ask() }
    }
}
