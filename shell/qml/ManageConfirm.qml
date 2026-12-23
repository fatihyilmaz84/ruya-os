pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// "Delete “<game>”?" (ADR-048 A12.4, 04 §5.6 "The ROM door's shell surfaces", RUY-1736): the card a manager app's
// delete request (one of Platform.manageRequests, the one RomDoorHost chose: `request`) gets over that app.
// RomDoorHost shows it, one request at a time, only while the app is in front. The card reads its own words: one
// GameData list of the request's ids when the host hands it a request (`ready` once it is in; null entries when it
// failed). With no entry known (a failed list, or entries gone meanwhile) the card says it without names: "Delete this
// game?" / "Delete %n games?". The list is the manager's (GameData.listManagedEntries, RUY-1907): the entries that need
// a system are in it, and when every id of the request is one (the ROM Manager's Remove all) several read "Delete %n
// files?", since they are not games yet; files are named by their file name, with the extension, and the card says how much
// they hold together. RuyaKit's Dialog card, as UninstallConfirm, sharing nothing with it but DialogCard and
// DialogButton.
//
// When every file is a copy of a game the library keeps (RUY-2086), the card says so: "The game in your library stays." That is a
// promise, so the card finds the other copy itself, never from the app's word: one GameData list of the entries that hold the
// files' primary sha1s, and each file needs one with exactly the same member sha1s that is not deleted with it. It is asked only
// for files, before the card shows (`ready` waits for it); a list that fails leaves the sentence out.
//
// The card never deletes and never answers the app itself: Cancel and Back call Platform.cancelManage(requestId), the
// danger pill Platform.confirmManage(requestId) (which asks mayManage() again, deletes through GameData and answers the
// app with the outcome). While that delete runs (Platform.manageBusy) both calls do nothing; once the answer is sent
// the request is `answering` and the host hides the card. A refusal shows nothing here: the app words it.
//
// The host's side (RomDoorHost reads every card of the ROM door the same way):
//   request     the manager request the host chose ({} for none): the one thing of Platform's queue the card reads
//   requestId, seq, appId   its id ("" when none), its arrival number and the app that asked
//   pending     a request the card has words for (every manager request)
//   ready       its entries are listed: before that nothing shows (nothing flashes)
//   allowed     the active profile may carry it out (Platform.mayManage: the admin who asked)
//   appName     the app's name for "Asked by %1." (the host sets it when it shows the card)
//   present()   gives the focus to Cancel (the host calls it each time the card shows)
//
// Modal: every key is taken, but Guide (`guideKey`), which the Shell turns into the Hub; the card is held then.
RomDoorDialog {
    id: card

    // The request the words are of: `request` as it was when its entries were listed (so a card fading out after its
    // answer keeps its words).
    property var asked: ({})
    // The entries of the request's ids ({ id, title, fileName, size, discs }, GameData's records), or null: the list failed.
    property var entries: null

    // ---- the host's side (request, requestId, seq, appId, appName, guideKey, modalHints: RomDoorDialog's) ----
    readonly property bool pending: requestId !== ""
    // The request whose entries are listed.
    property string readyId: ""
    readonly property bool ready: pending && readyId === requestId
    readonly property bool allowed: {
        // mayManage() has no notify signal: the binding reads the active profile and its role itself, so it is
        // evaluated again when either changes.
        const seat = Profiles.activeProfile + "/" + (Profiles.active.role ?? "")
        return pending && seat !== "/" && Platform.mayManage(request.profile)
    }

    // One list of the request's ids, once per request (`readFor`: the same request comes again as a new map whenever
    // Platform's list changes); an answer for a request that is no longer the card's is dropped (the call number
    // changes with each ask).
    property real listCall: 0
    property real copiesCall: 0
    property string readFor: ""
    // It reads `request` itself, never a derived property: those may not be evaluated yet while it changes.
    function read() {
        const r = card.request
        const id = r.request ?? ""
        if (readFor === id)
            return
        readFor = id
        listCall = 0
        copiesCall = 0
        if (id === "")
            return
        listCall = GameData.listManagedEntries({ ids: r.ids }, 0, Math.min(r.count, 500))
    }
    onRequestChanged: read()
    Component.onCompleted: read()
    Connections {
        target: GameData
        function onEntriesFinished(call, status, entries) {
            if (call === card.copiesCall && call !== 0) {
                card.copiesCall = 0
                card.gameStays = status === "ok" && card.allStay(entries)
                card.readyId = card.readFor
                return
            }
            if (call !== card.listCall)
                return
            card.listCall = 0
            card.asked = card.request
            card.entries = status === "ok" ? entries : null
            card.gameStays = false
            if (card.files) {
                const sha1s = Array.from(new Set(card.ordered.map(e => e.sha1)))
                card.copiesCall = GameData.listEntries({ sha1s: sha1s }, 0, 500)
            } else {
                card.readyId = card.readFor
            }
        }
    }

    // ---- the words, from the request and its entries ----
    readonly property int count: card.asked.count ?? 0
    readonly property bool several: count > 1
    // The listed entries in the request's order (the service lists by system and title).
    readonly property var ordered: {
        const byId = {}
        for (const e of card.entries ?? [])
            byId[e.id] = e
        return (card.asked.ids ?? []).map(id => byId[id]).filter(e => e !== undefined)
    }
    function nameOf(entry) {
        return (files ? entry.fileName : entry.title) ?? ""
    }
    readonly property string firstTitle: ordered.length > 0 ? nameOf(ordered[0]) : ""
    readonly property int firstDiscs: ordered.length > 0 ? (ordered[0].discs ?? 1) : 1
    readonly property int sets: ordered.filter(e => (e.discs ?? 1) > 1).length
    // Every id of the request is an entry that needs a system (system ""): files, not games.
    readonly property bool files: ordered.length > 0 && ordered.length === (asked.ids ?? []).length
                                  && ordered.every(e => (e.system ?? "") === "")

    // One such entry of one member: the card's words are in the singular.
    readonly property bool oneFile: files && !several && ordered[0].memberSha1s?.length === 1

    // Every file has a copy that stays in the library.
    property bool gameStays: false
    function allStay(games) {
        const going = new Set(asked.ids)
        const key = e => e.memberSha1s.join(" ")
        const stay = new Set(games.filter(e => !going.has(e.id)).map(key))
        return ordered.every(e => e.memberSha1s.length > 0 && stay.has(key(e)))
    }

    // ---- geometry (pixels): content 900 u, capped by the screen minus `spaceXl` each side; the band is DialogCard's ----
    readonly property real contentWidth: Math.max(240 * u, Math.min(900 * u, width - 2 * paddingX - 2 * Theme.spaceXl * u))
    readonly property real cancelWidth: cancelButton.naturalWidth
    readonly property bool stacked: cancelWidth + Theme.spaceM * u + goButton.naturalWidth > contentWidth

    // The question, with the game's (cut) name in it.
    function titleText(name) {
        return qsTr("Delete “%1”?").arg(name)
    }

    // The first three names, then how many more.
    function namesText() {
        const names = ordered.slice(0, 3).map(nameOf).join(", ")
        const more = count - Math.min(3, ordered.length)
        return more > 0 ? qsTr("%1 and %n more", "", more).arg(names) : names
    }

    function present() {
        cancelButton.forceActiveFocus()
    }

    function cancel() {
        if (Platform.manageBusy)
            return                          // the delete runs: its outcome is the answer
        Sfx.back()
        Platform.cancelManage(card.requestId)
    }

    modal: false                            // the keys are taken below, all but Guide
    panel.objectName: "manageConfirmPanel"
    column.objectName: "manageConfirmCard"
    column.width: card.contentWidth
    fitAboveHints: true                     // centred above the hint bar, scaled down where it is taller

    // Only the game's name is cut, so the question always survives ("“%1” silinsin mi?").
    TextMetrics {
        id: frameMetrics
        font: title.font
        text: card.titleText("")
    }
    TextMetrics {
        id: nameMetrics
        font: title.font
        elide: card.files ? Text.ElideMiddle : Text.ElideRight      // a file name's end tells it apart
        elideWidth: Math.max(0, card.contentWidth - frameMetrics.advanceWidth)
        text: card.firstTitle
    }

    Text {
        id: title
        objectName: "manageConfirmTitle"
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
        textFormat: Text.PlainText
        text: card.several ? (card.files ? qsTr("Delete %n file(s)?", "", card.count) : qsTr("Delete %n game(s)?", "", card.count))
            : card.firstTitle === "" ? qsTr("Delete this game?")
            : card.titleText(nameMetrics.elidedText)
        color: Theme.text
        font.pixelSize: Theme.typeTitle * card.u
        font.weight: Theme.weightDemiBold
        Accessible.role: Accessible.StaticText
        Accessible.name: card.several || card.firstTitle === "" ? text : card.titleText(card.firstTitle)
    }

    // Several games: whose they are, two lines at most.
    Text {
        objectName: "manageConfirmNames"
        visible: card.several && card.ordered.length > 0
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.Wrap
        maximumLineCount: 2
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: card.namesText()
        color: Theme.text
        font.pixelSize: Theme.typeBody * card.u
    }

    // Files: how much they hold together.
    Text {
        objectName: "manageConfirmSize"
        visible: card.files
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
        textFormat: Text.PlainText
        text: Storage.formatBytes(card.ordered.reduce((sum, e) => sum + (e.size ?? 0), 0))
        color: Theme.text
        font.pixelSize: Theme.typeBody * card.u
    }

    // Disc sets: every disc goes.
    Text {
        objectName: "manageConfirmSets"
        visible: card.several ? card.sets > 0 : card.ordered.length > 0 && card.firstDiscs > 1
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.Wrap
        textFormat: Text.PlainText
        text: card.several ? qsTr("%n of them have several discs. Every disc is deleted.", "", card.sets)
                           : qsTr("All %n disc(s) are deleted.", "", card.firstDiscs)
        color: Theme.text
        font.pixelSize: Theme.typeBody * card.u
    }

    Text {
        objectName: "manageConfirmLine"
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.Wrap
        textFormat: Text.PlainText
        text: card.oneFile ? qsTr("The file is removed from this console's ROM collection, for every profile. The drive it came from keeps its own copy. This can't be undone.")
            : qsTr("The files are removed from this console's ROM collection, for every profile. The drive they came from keeps its own copies. This can't be undone.")
        color: Theme.textDim
        font.pixelSize: Theme.typeBody * card.u
    }

    Text {
        objectName: "manageConfirmStays"
        visible: card.gameStays
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.Wrap
        text: card.several ? qsTr("The games in your library stay.") : qsTr("The game in your library stays.")
        color: Theme.text
        font.pixelSize: Theme.typeBody * card.u
    }

    Text {
        objectName: "manageConfirmAsker"
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.Wrap
        textFormat: Text.PlainText
        text: qsTr("Asked by %1.").arg(card.appName)
        color: Theme.textDim
        font.pixelSize: Theme.typeCaption * card.u
    }

    Grid {
        objectName: "manageConfirmButtons"
        anchors.horizontalCenter: parent.horizontalCenter
        columns: card.stacked ? 1 : 2
        columnSpacing: Theme.spaceM * card.u
        rowSpacing: Theme.spaceS * card.u

        DialogButton {
            id: cancelButton
            objectName: "manageConfirmCancel"
            u: card.u
            fixedWidth: true
            width: card.stacked ? card.contentWidth : implicitWidth
            text: qsTr("Cancel")
            onActivated: card.cancel()
            Keys.onRightPressed: if (!card.stacked) { Sfx.navigate(); goButton.forceActiveFocus() }
            Keys.onDownPressed: if (card.stacked) { Sfx.navigate(); goButton.forceActiveFocus() }
        }

        DialogButton {
            id: goButton
            objectName: "manageConfirmDelete"
            u: card.u
            maxWidth: card.contentWidth - card.cancelWidth - Theme.spaceM * card.u
            width: card.stacked ? card.contentWidth : implicitWidth
            kind: "danger"
            text: card.several ? (card.files ? qsTr("Delete %n file(s)", "", card.count) : qsTr("Delete %n game(s)", "", card.count))
                : qsTr("Delete")
            onActivated: Platform.confirmManage(card.requestId)
            Keys.onLeftPressed: if (!card.stacked) { Sfx.navigate(); cancelButton.forceActiveFocus() }
            Keys.onUpPressed: if (card.stacked) { Sfx.navigate(); cancelButton.forceActiveFocus() }
        }
    }

    // Every key but Guide stops here; Back is Cancel, once per press.
    Keys.onPressed: event => {
        if (card.guideKey && card.guideKey(event.key))
            return
        if (BackKey.isBackOrBackspace(event.key))
            ControlState.once(event, card.cancel)
        event.accepted = true
    }
}
