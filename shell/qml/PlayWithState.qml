import QtQuick
import RuyaShell

// Play with of one ROM item (RUY-1415, 04 §5.6, ADR-048 A13): the signed-in profile's answer of Library1 PlayWith and
// the candidates of PlayWithCandidates, read together (load(): two calls, whatever the number of candidates), and what
// they mean for the game options page's row and for the picker. The Library facade follows the signed-in profile; a
// change of profile reads both again, and so does a change of the library (Library1 ItemsChanged: an emulator came or
// went). Nothing signals a change of the stored choice, so whoever stores one calls ask()
// after the "ok" (PlayWithPicker does). The game page's Play and its status line read the same object (RUY-1702).
//
// Every word is a binding that calls qsTr, so it follows a change of the UI language.
QtObject {
    id: playWith

    // The ROM item ("rom:<entry-id>") and its system's display name ("Super Nintendo").
    property string itemId
    property string systemName

    // { status, app, origin } of PlayWith and { status, candidates } of PlayWithCandidates; null until answered.
    property var answer: null
    property var listed: null

    readonly property bool ready: answer !== null && listed !== null
    // Library1 answered neither "ok" nor "no_app" (PlayWith), or not "ok" (the candidates).
    readonly property bool failed: ready && (listed.status !== "ok" || (answer.status !== "ok" && answer.status !== "no_app"))
    // [{ app, name, kind, chosen, isDefault }], by name (Library1's order).
    readonly property var candidates: listed !== null && listed.status === "ok" ? listed.candidates : []
    // Where Play's app comes from: "item_all" | "item" | "system_all" | "system" | "only", or "" (none).
    readonly property string origin: answer !== null && answer.status === "ok" ? answer.origin : ""
    readonly property string app: answer !== null && answer.status === "ok" ? answer.app : ""
    // A choice stored for this game (the profile's or the all-profiles one), which the picker can move or clear.
    readonly property bool perGame: origin === "item" || origin === "item_all"
    readonly property bool allProfilesChoice: origin === "item_all"
    // The Library1 key of this game's choice.
    readonly property string key: "item:" + itemId

    // "loading" | "failed" | "none" (no candidate) | "choose" (candidates, nothing stored: Library1's "no_app", or the
    // only candidate, which Session1 does not start: Session1.xml LaunchItem) | "default" (the system's) | "override".
    readonly property string state: !ready ? "loading" // lint-ok: not an Item (a QtObject)
        : failed ? "failed"
        : candidates.length === 0 ? "none"
        : origin === "system" || origin === "system_all" ? "default"
        : perGame ? "override"
        : "choose"

    function nameOf(appId) {
        return (candidates.find(c => c.app === appId) ?? {}).name ?? appId
    }
    // The system's default (Library1 `default`; with one candidate that candidate).
    readonly property string defaultApp: (candidates.find(c => c.isDefault) ?? {}).app ?? ""
    // The picker's default row, first in its list: the system's default when there are two or more candidates (with
    // one, choosing it stores it: the lead's decision 4 on RUY-1415).
    readonly property string defaultRowApp: candidates.length >= 2 ? defaultApp : ""
    // The row in use: the app Play uses, unless nothing is stored ("choose").
    readonly property string currentApp: state === "default" || state === "override" ? app : ""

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
    // The game page's status line under Play (RUY-1702, the RUY-838 table): which app Play starts and why, what the
    // player does first, or that nothing here plays the game; "" while loading or when Library1 does not answer (Play
    // then goes ahead and the launch's answer speaks).
    readonly property string statusLine: {
        switch (state) {
        case "default": return qsTr("Plays with %1, the default for %2 games.").arg(nameOf(app)).arg(systemName)
        case "override": return qsTr("Plays with %1, chosen for this game.").arg(nameOf(app))
        case "choose": return qsTr("Choose the app that plays this game.")
        case "none": return qsTr("No app on this console plays %1 games yet.").arg(systemName)
        }
        return ""
    }

    // Both answers again, from nothing (the page opens, the profile changes).
    function load() {
        answer = null
        listed = null
        ask()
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
            if (item === playWith.itemId)
                playWith.answer = { status: status, app: app, origin: origin }
        }
        function onPlayWithCandidatesListed(item, status, candidates) {
            if (item === playWith.itemId)
                playWith.listed = { status: status, candidates: candidates }
        }
        function onProfileChanged() { playWith.load() }
        // An app came or went (an emulator installed or removed): the candidates may differ.
        function onItemsChanged() { playWith.ask() }
    }
}
