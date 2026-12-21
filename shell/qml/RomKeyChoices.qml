pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The ROM key choices of one app for the active profile (RUY-1741; 04 §5.6 "Settings > Privacy > the app", ADR-048 A3):
// what AppPermissionsPage's group "Your games (ROM Manager)" shows and changes. Not visual: it holds the state, the page
// draws the rows from `rows` (one `choice` and one `caption` entry per key; the delegates read their words through the
// functions below, so the model never changes with the language, PATTERNS.md "Translations").
//
// The keys are the app's `roms.all`, `roms.<system>` and `rom.<sha1>` pairs of Platform.permissions for the profile
// (`roms.manage` is the ROM Manager's own interface, not a game choice). A key stays a row for the whole visit once seen:
// "Ask each time" clears it from the service's list, and the player must be able to change it back. Values: Always
// allowed = allowed, Ask each time = unset (clearPermission), Not allowed = denied. The one rule of who may change is
// Platform.mayChange (a profile its own, an admin any, a guest none); nothing here repeats it.
//
// Reads, each once per visit and only when a key needs it (none per row): Platform.refreshPermissions (and the
// families once, mayChange fails closed without them), GameData.systemCounts() for the systems' names and counts
// (`roms.all`, `roms.<system>`: the card's own read, AccessCard) and GameData.listEntries({ sha1s }) for the titles
// (`rom.<sha1>`: an entry matches by its primary sha1). A read that is late or failed leaves the plain words ("A game",
// the system's id): it never blocks a row. An answer of Platform for another profile never paints (`Platform` keeps one
// list for the last profile asked), and these handlers die with the page.
//
// One change at a time (as the page's switches): a press while one is unanswered is dropped and the rows show the truth
// when it has settled. A change is answered, then the list is read again; `limit-reached` (the app already holds 256
// `rom.<sha1>` choices or 512 in all, Platform1.xml) or any other refusal puts its caption under THAT row (`captionOf`)
// until the next change; it dies with the page. Reset to the app's defaults is the Store's and never touches these.
Item {
    id: choices
    visible: false

    property string appId
    // For the caption ("%1 can't keep more choices").
    property string appName

    readonly property string profile: Profiles.activeProfile
    // Every key held in this visit, sorted (`roms.all`, the systems by id, the games by sha1): a Repeater does not
    // reorder items, so the order is the keys' own and never waits for a read.
    property var keys: []
    // The rows of `keys`: { kind: "choice" | "caption", key }, in pairs.
    readonly property ListModel rows: ListModel {}
    // The last answer's choices of the app: key -> allowed.
    property var held: ({})
    // Whether this visit has had its answer (for the profile that is signed in).
    property bool answered: false
    // GameData.systemCounts() rows ({ id, name, entries, bytes }) and the titles by primary sha1; null while unread or failed.
    property var systems: null
    property var titles: null
    // The key whose change is unanswered ("" none), whether its answer is in and the list is being read again, and what
    // the last refusal was.
    property string pending: ""
    property bool refreshing: false
    property string failedKey: ""
    property string failedStatus: ""
    // Bumped when the rows must take their value from `held` again (a row flips itself before the answer).
    property int resync: 0

    // The profile's choices may be changed by the signed-in profile (the families listed, mayChange). The role test only gives
    // the binding its dependency on Profiles.active (mayChange reads it where QML cannot see).
    readonly property bool editable: Platform.capabilities.length > 0 && (Profiles.active.role ?? "") !== ""
                                     && Platform.mayChange(profile)
    // Listed but not changeable: a guest sees what is there.
    readonly property bool readOnly: Platform.capabilities.length > 0 && !editable

    readonly property var options: [
        { value: "allow", label: qsTr("Always allowed") },
        { value: "ask", label: qsTr("Ask each time") },
        { value: "deny", label: qsTr("Not allowed") }
    ]
    readonly property var changeHints: [{ actions: ["left", "right"], text: qsTr("Change") }, { action: "back", text: qsTr("Back") }]
    readonly property var backHints: [{ action: "back", text: qsTr("Back") }]

    function isRomKey(key) {
        return key === "roms.all" || PermissionText.isRomEntryKey(key) || (key.startsWith("roms.") && key !== "roms.manage")
    }
    function rank(key) {
        return key === "roms.all" ? 0 : key.startsWith("roms.") ? 1 : 2
    }
    function compareKeys(a, b) {
        return rank(a) - rank(b) || (a < b ? -1 : a > b ? 1 : 0)
    }

    // ---- what the rows say ----
    function valueOf(key) {
        const allowed = held[key]
        return allowed === undefined ? "ask" : allowed ? "allow" : "deny"
    }
    function systemOf(id) {
        return (systems ?? []).find(s => s.id === id)
    }
    function labelOf(key) {
        if (key === "roms.all")
            return qsTr("All your games")
        if (key.startsWith("roms."))
            return qsTr("%1 games").arg((systemOf(key.slice(5)) ?? { name: key.slice(5) }).name)
        // Unread or failed: plain words; read, and no entry has that hash: the game is gone.
        if (titles === null)
            return qsTr("A game")
        return titles[key.slice(4)] ?? qsTr("A game that is no longer here")
    }
    function detailOf(key) {
        if (PermissionText.isRomEntryKey(key))
            return qsTr("One game")
        const use = qsTr("can list and open")
        if (systems === null)
            return use
        let games = 0
        let kinds = 0
        if (key === "roms.all") {
            for (const s of systems) {
                games += s.entries
                kinds += s.entries > 0 ? 1 : 0
            }
        } else {
            games = (systemOf(key.slice(5)) ?? { entries: 0 }).entries
        }
        if (games === 0)
            return qsTr("No games yet") + " · " + use
        return qsTr("%n game(s)", "", games) + " · " + (key === "roms.all" ? qsTr("%n system(s)", "", kinds) + " · " : "") + use
    }
    function captionOf(key) {
        if (failedKey !== key)
            return ""
        return failedStatus === "limit-reached" ? qsTr("%1 can't keep more choices. Remove one first.").arg(appName)
                                                : qsTr("The choice could not be saved. Try again.")
    }

    // ---- the answers ----
    // Takes the choices of the app from Platform's list (the profile's, whole) and adds the rows of keys not seen before.
    function absorb() {
        const now = {}
        for (const p of Platform.permissions) {
            if (p.appId === appId && isRomKey(p.capability))
                now[p.capability] = p.allowed
        }
        held = now
        const added = Object.keys(now).filter(k => keys.indexOf(k) < 0)
        if (added.length > 0) {
            keys = keys.concat(added).sort(compareKeys)
            syncRows()
        }
    }
    // Inserts the pair of a key that has none, at its place (a key never leaves).
    function syncRows() {
        for (let i = 0; i < keys.length; ++i) {
            if (rows.count > 2 * i && rows.get(2 * i).key === keys[i])
                continue
            rows.insert(2 * i, { kind: "choice", key: keys[i] })
            rows.insert(2 * i + 1, { kind: "caption", key: keys[i] })
        }
    }
    // The reads the words need, asked once, when the first answer says which keys there are.
    property real systemsCall: 0
    property real titlesCall: 0
    function read() {
        if (keys.some(k => k.startsWith("roms.")))
            systemsCall = GameData.systemCounts()
        const sha1s = keys.filter(k => PermissionText.isRomEntryKey(k)).map(k => k.slice(4))
        if (sha1s.length > 0)
            titlesCall = GameData.listEntries({ sha1s: sha1s }, 0, sha1s.length)
    }
    function settle() {
        pending = ""
        refreshing = false
        resync++
    }

    function choose(key, value) {
        if (pending !== "")
            return
        failedKey = ""
        pending = key
        if (value === "ask")
            Platform.clearPermission(profile, appId, key)
        else
            Platform.setPermission(profile, appId, key, value === "allow")
    }
    function finished(profileId, app, key, status) {
        if (pending === "" || refreshing || profileId !== profile || app !== appId || key !== pending)
            return
        if (status === "ok") {
            refreshing = true
            Platform.refreshPermissions(profile)
            return
        }
        Sfx.error()
        failedKey = key
        failedStatus = status
        settle()
    }

    Connections {
        target: Platform
        function onPermissionsChanged() {
            if (choices.profile === "" || Platform.permissionsProfile !== choices.profile)
                return
            choices.absorb()
            if (!choices.answered) {
                choices.answered = true
                choices.read()
            }
            if (choices.refreshing)
                choices.settle()
            else if (choices.pending === "")
                choices.resync++
        }
        function onPermissionsFailed(profileId, status) {
            if (choices.refreshing && profileId === choices.profile)
                choices.settle()
        }
        function onSetPermissionFinished(profileId, app, key, status) { choices.finished(profileId, app, key, status) }
        function onClearPermissionFinished(profileId, app, key, status) { choices.finished(profileId, app, key, status) }
    }
    Connections {
        target: GameData
        function onSystemCountsFinished(call, status, systems) {
            if (call !== choices.systemsCall)
                return
            choices.systemsCall = 0
            choices.systems = status === "ok" ? systems : null
        }
        function onEntriesFinished(call, status, entries) {
            if (call !== choices.titlesCall)
                return
            choices.titlesCall = 0
            if (status !== "ok") {
                choices.titles = null
                return
            }
            const byHash = {}
            for (const e of entries)
                byHash[e.sha1] = e.title
            choices.titles = byHash
        }
    }

    Component.onCompleted: {
        if (Platform.capabilities.length === 0)
            Platform.refreshCapabilities()
        if (profile !== "")
            Platform.refreshPermissions(profile)
    }
}
