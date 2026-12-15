pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The ROM access card (ADR-048 A11.3, 04 §5.6 "The ROM door's shell surfaces", RUY-1738): what an app's ROM request
// (Platform.accessRequest) of scope `hash`, `system` or `all` asks the player, over that app. RomDoorHost shows it, one
// request at a time, only while the app is in front, as ManageConfirm; `pick` and a `hash` that several entries
// match are the picker's (AccessPicker, RUY-1766): the card leaves them (`pending` false); for a hash its read tells
// (`several`), and the host hands that request to the picker.
//
// The card reads its own words when its request becomes current (each read once per request):
//   hash    GameData.listEntries({ system, sha1s }, 0, 16) (every match: one entry per distinct primary sha1, and a
//           request names at most 16) and systemCounts() (the system's name for the match line); several matches go to
//           the picker with what was read, so it reads nothing again: "Allow %1 to use your copy of %2?" with the one match, never a
//           count or another title; none: "You don't have this game" with Cancel only (the import button is RUY-1740's;
//           the request names no title, so the card names none)
//   system  systemCounts(): the system's name and its games ("38 games · PlayStation", "No games yet")
//   all     systemCounts(): the games and the systems that hold any ("611 games · 9 systems"), and the systems line,
//           largest first, at most two lines, then "and %n more"
// A failed systemCounts() leaves out the size and systems lines and names the system by its id; a failed hash list is
// the "Your game library can't be read." card with Cancel only.
//
// Buttons: Don't allow (`deny`, stored) · Only this time (`once`, focused first: it works and keeps nothing) · Always
// allow (`always`); a guest (a temporary guest or a guest-role profile, Platform.mayChange's rule) has no Always allow:
// the service would keep nothing. Back answers `cancel` (stores nothing). Both Back and Don't allow count toward the
// service's three refusals of an app instance: after three, its further requests end cancelled at once
// (Platform1.xml, RequestRomAccess and AnswerAccess). Each answer goes to Platform.answerAccess(), which sends it once.
// An answer the service could not take (`failed`, the request stays open) brings the card back with "Couldn't send
// your answer. Try again." under the buttons.
//
// The host's side: requestId, seq, appId, pending, ready, allowed, appName, present(), answered() as ManageConfirm's,
// answerFailed() (the host shows the card again), `several` and `guest` (the host's). `allowed`: the request is the active profile's (guests and
// non-admins included).
//
// Modal: every key is taken, but Guide (`guideKey`), which the Shell turns into the Hub; the card is held then.
DialogCard {
    id: card

    property string appName: ""
    property var guideKey: null      // function (key) -> bool

    readonly property var modalHints: [{ action: "accept", text: qsTr("Select") }, { action: "back", text: qsTr("Cancel") }]

    signal answered()
    signal answerFailed()

    // ---- the host's side ----
    readonly property var live: Platform.accessRequest
    readonly property string requestId: live.request ?? ""
    readonly property real seq: live.seq ?? 0
    readonly property string appId: live.app ?? ""
    // The scopes the card asks (`pick` is the picker's).
    function takes(scope) {
        return scope === "hash" || scope === "system" || scope === "all"
    }
    readonly property bool handles: takes(live.scope)
    // A hash that several entries match: the picker's (the host hands it over).
    readonly property bool several: ready && request.scope === "hash" && matches !== null && matches.length > 1
    // A request the card has words for.
    readonly property bool pending: requestId !== "" && handles && !several
    readonly property bool ready: requestId !== "" && readyId === requestId
    readonly property bool allowed: requestId !== "" && live.profile === Profiles.activeProfile

    // ---- the words: the request and what was read for it, kept together when the reads are in ----
    property string readyId: ""
    property var request: ({})
    property var matches: null       // hash: GameData's entries (every match), null when the list failed
    property string listStatus: ""   // hash: the list's status word ("Details: %1" when it failed)
    property var systems: null       // GameData.systemCounts() rows, null when it failed
    // The answer of this request did not reach the service: the retry line shows.
    property bool failedAnswer: false

    readonly property string scope: request.scope ?? ""
    readonly property var match: scope === "hash" && matches !== null && matches.length === 1 ? matches[0] : null
    // "match", "none", "error", "system" or "all".
    readonly property string kind: scope !== "hash" ? scope : matches === null ? "error" : match !== null ? "match" : "none"
    // The active profile keeps no choice (the host's rule, RomDoorHost.guestSeat).
    property bool guest: false

    function systemOf(id) {
        return (systems ?? []).find(s => s.id === id)
    }
    readonly property string systemName: {
        const s = systemOf(request.system ?? "")
        return s ? s.name : (request.system ?? "")
    }
    // The systems that hold games, largest first (then by name).
    readonly property var systemRows: (systems ?? []).filter(s => s.entries > 0)
                                                     .sort((a, b) => b.entries - a.entries || a.name.localeCompare(b.name))
    readonly property int totalGames: systemRows.reduce((sum, s) => sum + s.entries, 0)
    readonly property int systemGames: (systemOf(request.system ?? "") ?? { entries: 0 }).entries

    // ---- reading ----
    // A hash request names 1 to 16 sha1s (Platform1.xml, RequestRomAccess) and an entry matches by its one primary
    // sha1, so 16 entries are every match.
    readonly property int hashMatchesMax: 16
    property real listCall: 0
    property real systemsCall: 0
    property var readMatches: null
    property var readSystems: null
    property string readStatus: ""
    // Once per request (`readFor`: the card can be built while Platform's change is still being delivered, and then
    // hears it too).
    property string readFor: ""
    // It reads Platform's request itself, never a derived property: those may not be evaluated yet while
    // `requestId` changes.
    function read() {
        const r = Platform.accessRequest
        const id = r.request ?? ""
        if (readFor === id)
            return
        readFor = id
        listCall = 0
        systemsCall = 0
        readMatches = null
        readSystems = null
        readStatus = ""
        failedAnswer = false
        if (id === "" || !takes(r.scope))
            return
        if (r.scope === "hash") {
            const filter = { sha1s: r.sha1s }
            if ((r.system ?? "") !== "")
                filter.system = r.system
            listCall = GameData.listEntries(filter, 0, hashMatchesMax)
        }
        systemsCall = GameData.systemCounts()
    }
    function settle() {
        if (listCall !== 0 || systemsCall !== 0)
            return
        request = live
        matches = readMatches
        listStatus = readStatus
        systems = readSystems
        readyId = requestId
    }
    onRequestIdChanged: read()
    Component.onCompleted: read()
    Connections {
        target: GameData
        function onEntriesFinished(call, status, entries) {
            if (call !== card.listCall)
                return
            card.readMatches = status === "ok" ? entries : null
            card.readStatus = status
            card.listCall = 0
            card.settle()
        }
        function onSystemCountsFinished(call, status, systems) {
            if (call !== card.systemsCall)
                return
            card.readSystems = status === "ok" ? systems : null
            card.systemsCall = 0
            card.settle()
        }
    }
    Connections {
        target: Platform
        function onAccessAnswered(request, choice, result) {
            if (request !== card.requestId || result !== "failed" || !card.pending)     // the picker's own answer
                return
            card.failedAnswer = true
            card.answerFailed()
        }
    }

    // ---- answering ----
    function answer(choice) {
        // Back and Don't allow both count toward the service's three refusals of this app instance (Platform1.xml):
        // `cancel` stores nothing, `deny` stores a no.
        const ids = (choice === "once" || choice === "always") && match !== null ? [match.id] : []
        Platform.answerAccess(choice, ids)
        answered()
    }
    function back() {
        Sfx.back()
        answer("cancel")
    }

    // The buttons, by key (the model never changes with the language: the words are a binding in the delegate).
    readonly property var buttonKeys: kind === "none" || kind === "error" ? ["cancel"]
                                      : guest ? ["deny", "once"] : ["deny", "once", "always"]
    readonly property string firstKey: buttonKeys.indexOf("once") >= 0 ? "once" : "cancel"
    function labelOf(key) {
        switch (key) {
        case "deny": return qsTr("Don't allow")
        case "once": return qsTr("Only this time")
        case "always": return qsTr("Always allow")
        default: return qsTr("Cancel")
        }
    }
    function button(i) {
        return buttons.itemAt(i)
    }
    function present() {
        const first = button(buttonKeys.indexOf(firstKey))
        if (first)
            first.forceActiveFocus()
    }

    // ---- geometry (pixels): content 1040 u (the card 1160 u), capped by the screen minus `spaceXl` each side ----
    readonly property real contentWidth: Math.max(240 * u, Math.min(1040 * u, width - 2 * paddingX - 2 * Theme.spaceXl * u))
    readonly property real textWidth: Math.min(900 * u, contentWidth)
    readonly property real rowWidth: {
        let w = 0
        for (let i = 0; i < buttons.count; ++i)
            w += button(i) ? button(i).naturalWidth : 0
        return w + Math.max(0, buttons.count - 1) * Theme.spaceM * u
    }
    readonly property bool stacked: rowWidth > contentWidth

    // ---- the words ----
    function titleText() {
        switch (kind) {
        case "match": return qsTr("Allow %1 to use your copy of %2?").arg(appName).arg(match.title ?? "")
        case "none": return qsTr("You don't have this game")
        case "error": return qsTr("Your game library can't be read.")
        case "system": return qsTr("Allow %1 to see and open your %2 games?").arg(appName).arg(systemName)
        default: return qsTr("Allow %1 to see and open all your games?").arg(appName)
        }
    }
    function sizeText() {
        if (systems === null || (kind !== "system" && kind !== "all"))
            return ""
        const games = kind === "system" ? systemGames : totalGames
        if (games === 0)
            return qsTr("No games yet")
        return kind === "system" ? qsTr("%n game(s) · %1", "", games).arg(systemName)
                                 : qsTr("%n game(s)", "", games) + " · " + qsTr("%n system(s)", "", systemRows.length)
    }
    function detailText() {
        switch (kind) {
        case "match": return qsTr("%1 gets a read-only copy of that one game. It never sees your other games or where they are kept.").arg(appName)
        case "none": return qsTr("%1 needs your own copy of this %2 game. Import it from a USB drive.").arg(appName).arg(systemName)
        case "error": return qsTr("Details: %1").arg(listStatus)
        case "system": return qsTr("%1 can list your %2 games with their details and open one when you start it, also the ones you add later. It never sees where they are kept.").arg(appName).arg(systemName)
        default: return qsTr("%1 can list all your games with their details and open one when you start it, also the ones you add later. It never sees where they are kept.").arg(appName)
        }
    }
    function noteText() {
        if (kind === "none" || kind === "error")
            return ""
        if (guest)
            return qsTr("Guests can't keep this choice: it lasts until %1 closes.").arg(appName)
        return qsTr("“Only this time” lasts until %1 closes. You can change this in Settings, Privacy, %1.").arg(appName)
    }
    // The systems line of `all`: the names, largest first, as many as two lines hold, then "and %n more". Each
    // candidate (the first k names, k = 1 .. all) is laid out by its own hidden Text below (`systemsFits`, the line's
    // width and font), and the line is the longest one that takes two lines at most (the first when none does).
    function systemsCandidate(k) {
        const rows = systemRows
        const parts = rows.slice(0, k).map(s => s.name)
        if (k < rows.length)
            parts.push(qsTr("and %n more", "", rows.length - k))
        return parts.join(" · ")
    }
    readonly property string systemsLine: {
        let best = ""
        for (let i = 0; i < systemsFits.count; ++i) {
            const fit = systemsFits.itemAt(i) as Text
            if (fit && (best === "" || fit.lineCount <= 2))
                best = fit.text
        }
        return best
    }
    function matchLine() {
        if (match === null)
            return ""
        return [match.region ?? "", systemName, (match.size ?? 0) > 0 ? Storage.formatBytes(match.size) : ""]
            .filter(t => t !== "").join(" · ")
    }

    modal: false                            // the keys are taken below, all but Guide
    panel.objectName: "accessCardPanel"
    column.objectName: "accessCardColumn"
    column.width: card.contentWidth
    fitAboveHints: true                     // centred above the hint bar, scaled down where it is taller

    // The candidates of the systems line, measured (not shown): one per number of names, `all` only.
    Repeater {
        id: systemsFits
        model: card.kind === "all" ? card.systemRows.length : 0
        Text {
            required property int index
            visible: false
            width: card.textWidth
            wrapMode: Text.Wrap
            textFormat: Text.PlainText
            text: card.systemsCandidate(index + 1)
            font.pixelSize: Theme.typeCaption * card.u
        }
    }

    // The app that asks (no art of its own: AppArt's tint and letter, or the Library item's icon).
    AppArt {
        objectName: "accessCardIcon"
        anchors.horizontalCenter: parent.horizontalCenter
        width: 76 * card.u // token-ok: the ROM door's app icon, 04 §5.6
        height: width
        u: card.u
        appId: card.appId
        appName: card.appName
        picture: Library.itemForApp(card.appId).art?.icon ?? ""
        monogramSize: Theme.typeHeadline
        shimmer: false
    }

    Text {
        objectName: "accessCardTitle"
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.Wrap
        maximumLineCount: 2
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: card.titleText()
        color: Theme.text
        font.pixelSize: Theme.typeTitle * card.u
        font.weight: Theme.weightDemiBold
        Accessible.role: Accessible.StaticText
        Accessible.name: text
    }

    Text {
        objectName: "accessCardSize"
        visible: text !== ""
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
        textFormat: Text.PlainText
        text: card.sizeText()
        color: card.kind === "system" && card.systemGames === 0 || card.kind === "all" && card.totalGames === 0
               ? Theme.textDim : Theme.text
        font.pixelSize: Theme.typeHeadline * card.u
        font.weight: Theme.weightDemiBold
    }

    Text {
        objectName: "accessCardSystems"
        visible: text !== ""
        anchors.horizontalCenter: parent.horizontalCenter
        width: card.textWidth
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.Wrap
        maximumLineCount: 2
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: card.systemsLine
        color: Theme.text
        font.pixelSize: Theme.typeCaption * card.u
    }

    // The one game it would get (hash): its art, title and a line, in a glass pill (padding 12 u top and bottom,
    // `spaceL` left and right; no blur behind a Dialog card: the fill and the layers only).
    Rectangle {
        id: matchPill
        objectName: "accessCardMatch"
        readonly property real padY: 12 * card.u // token-ok: the match line's padding, 04 §5.6
        readonly property real padX: Theme.spaceL * card.u
        visible: card.match !== null
        anchors.horizontalCenter: parent.horizontalCenter
        width: Math.min(card.contentWidth, matchRow.implicitWidth + 2 * padX)
        height: matchRow.implicitHeight + 2 * padY
        radius: Theme.radiusM * card.u
        color: Theme.glass

        GlassLayers {
            anchors.fill: parent
            u: card.u
            radius: parent.radius
            grain: false
        }

        Row {
            id: matchRow
            x: matchPill.padX
            anchors.verticalCenter: parent.verticalCenter
            spacing: Theme.spaceM * card.u

            AppArt {
                objectName: "accessCardMatchArt"
                width: 128 * card.u // token-ok: the match line's art, 04 §5.6
                height: 72 * card.u // token-ok: the match line's art, 04 §5.6
                radius: Theme.radiusS * card.u
                u: card.u
                appId: card.match ? card.match.id : ""
                appName: card.match ? (card.match.title ?? "") : ""
                monogramSize: Theme.typeTitle
                shimmer: false
            }
            Column {
                anchors.verticalCenter: parent.verticalCenter
                spacing: Theme.spaceXs * card.u
                // As wide as the longer line, cut where the pill meets the card's content width.
                width: Math.min(Math.max(matchTitle.implicitWidth, matchDetail.implicitWidth),
                                card.contentWidth - 128 * card.u - Theme.spaceM * card.u - 2 * matchPill.padX) // token-ok: the match line's art, 04 §5.6
                Text {
                    id: matchTitle
                    objectName: "accessCardMatchTitle"
                    width: parent.width
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    text: card.match ? (card.match.title ?? "") : ""
                    color: Theme.text
                    font.pixelSize: Theme.typeBody * card.u
                    font.weight: Theme.weightDemiBold
                }
                Text {
                    id: matchDetail
                    objectName: "accessCardMatchLine"
                    width: parent.width
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    text: card.matchLine()
                    color: Theme.textDim
                    font.pixelSize: Theme.typeCaption * card.u
                }
            }
        }
    }

    Text {
        objectName: "accessCardDetail"
        anchors.horizontalCenter: parent.horizontalCenter
        width: card.textWidth
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.Wrap
        textFormat: Text.PlainText
        text: card.detailText()
        color: card.kind === "error" ? Theme.text : Theme.textDim
        font.pixelSize: (card.kind === "error" ? Theme.typeCaption : Theme.typeBody) * card.u
    }

    Grid {
        objectName: "accessCardButtons"
        anchors.horizontalCenter: parent.horizontalCenter
        columns: card.stacked ? 1 : Math.max(1, card.buttonKeys.length)
        columnSpacing: Theme.spaceM * card.u
        rowSpacing: Theme.spaceS * card.u

        Repeater {
            id: buttons
            model: card.buttonKeys
            DialogButton {
                required property string modelData
                required property int index
                objectName: "accessCard_" + modelData
                u: card.u
                fixedWidth: modelData === "cancel"
                width: card.stacked ? card.contentWidth : implicitWidth
                text: card.labelOf(modelData)
                onActivated: card.answer(modelData)
                Keys.onLeftPressed: if (!card.stacked) card.step(index, -1)
                Keys.onRightPressed: if (!card.stacked) card.step(index, 1)
                Keys.onUpPressed: if (card.stacked) card.step(index, -1)
                Keys.onDownPressed: if (card.stacked) card.step(index, 1)
            }
        }
    }

    // The answer did not reach the service: the request is still open, the player answers again.
    Text {
        objectName: "accessCardRetry"
        visible: card.failedAnswer
        anchors.horizontalCenter: parent.horizontalCenter
        width: card.textWidth
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.Wrap
        textFormat: Text.PlainText
        text: qsTr("Couldn't send your answer. Try again.")
        color: Theme.errorText
        font.pixelSize: Theme.typeCaption * card.u
    }

    Text {
        objectName: "accessCardNote"
        visible: text !== ""
        anchors.horizontalCenter: parent.horizontalCenter
        width: card.textWidth
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.Wrap
        textFormat: Text.PlainText
        text: card.noteText()
        color: Theme.textDim
        font.pixelSize: Theme.typeCaption * card.u
    }

    function step(index, by) {
        const next = button(index + by)
        if (next) {
            Sfx.navigate()
            next.forceActiveFocus()
        }
    }

    // Every key but Guide stops here; Back is `cancel`, once per press.
    Keys.onPressed: event => {
        if (card.guideKey && card.guideKey(event.key))
            return
        if (BackKey.isBackOrBackspace(event.key))
            ControlState.once(event, card.back)
        event.accepted = true
    }
}
