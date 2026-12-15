pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// "Delete “<game>”?" (ADR-048 A12.4, 04 §5.6 "The ROM door's shell surfaces", RUY-1736): the card a manager app's
// delete request (Platform.manageRequest) gets over that app. RomDoorHost shows it, one request at a time, only while
// the app is in front. The card reads its own words: one GameData list of the request's ids when the request becomes
// current (`ready` once it is in; null entries when it failed). With no entry known (a failed list, or entries gone
// meanwhile) the card says it without names: "Delete this game?" / "Delete %n games?". RuyaKit's Dialog card, as
// UninstallConfirm, sharing nothing with it but DialogCard and DialogButton.
//
// The card never deletes and never answers the app itself: Cancel and Back call Platform.cancelManage(), the danger
// pill Platform.confirmManage() (which asks mayManage() again, deletes through GameData and answers the app with the
// outcome). While that delete runs (Platform.manageBusy) both calls do nothing; the host closes the card when the
// request leaves the queue (answered or closed by the service). A refusal shows nothing here: the app words it.
//
// The host's side (RomDoorHost reads every card of the ROM door the same way):
//   requestId, seq, appId   the current manager request ("" when none), its arrival number and the app that asked
//   pending     a request the card has words for (every manager request)
//   ready       its entries are listed: before that nothing shows (nothing flashes)
//   allowed     the active profile may carry it out (Platform.mayManage: the admin who asked)
//   appName     the app's name for "Asked by %1." (the host sets it when it shows the card)
//   present()   gives the focus to Cancel (the host calls it each time the card shows)
//   answered()  the player answered (Cancel or Back): the host hides the card at once
//
// Modal: every key is taken, but Guide (`guideKey`), which the Shell turns into the Hub; the card is held then.
DialogCard {
    id: card

    // The request the words are of: Platform's, as it was when its entries were listed (so a card fading out after
    // its answer keeps its words).
    property var request: ({})
    // The entries of the request's ids ({ id, title, discs }, GameData's records), or null: the list failed.
    property var entries: null
    property string appName: ""
    property var guideKey: null      // function (key) -> bool

    readonly property var modalHints: [{ action: "accept", text: qsTr("Select") }, { action: "back", text: qsTr("Cancel") }]

    // ---- the host's side ----
    readonly property var live: Platform.manageRequest
    readonly property string requestId: live.request ?? ""
    readonly property real seq: live.seq ?? 0
    readonly property string appId: live.app ?? ""
    readonly property bool pending: requestId !== ""
    // The request whose entries are listed.
    property string readyId: ""
    readonly property bool ready: pending && readyId === requestId
    readonly property bool allowed: {
        // mayManage() has no notify signal: the binding reads the active profile and its role itself, so it is
        // evaluated again when either changes.
        const seat = Profiles.activeProfile + "/" + (Profiles.active.role ?? "")
        return pending && seat !== "/" && Platform.mayManage(live.profile)
    }

    signal answered()

    // One list of the request's ids, once per request (`readFor`: the card can be built while Platform's change is
    // still being delivered, and then hears it too); an answer for a request that is no longer current is dropped (the
    // call number changes with each ask).
    property real listCall: 0
    property string readFor: ""
    // It reads Platform's request itself, never a derived property: those may not be evaluated yet while
    // `requestId` changes.
    function read() {
        const r = Platform.manageRequest
        const id = r.request ?? ""
        if (readFor === id)
            return
        readFor = id
        listCall = 0
        if (id === "")
            return
        listCall = GameData.listEntries({ ids: r.ids }, 0, Math.min(r.count, 500))
    }
    onRequestIdChanged: read()
    Component.onCompleted: read()
    Connections {
        target: GameData
        function onEntriesFinished(call, status, entries) {
            if (call !== card.listCall)
                return
            card.listCall = 0
            card.request = card.live
            card.entries = status === "ok" ? entries : null
            card.readyId = card.requestId
        }
    }

    // ---- the words, from the request and its entries ----
    readonly property int count: card.request.count ?? 0
    readonly property bool several: count > 1
    // The listed entries in the request's order (the service lists by system and title).
    readonly property var ordered: {
        const byId = {}
        for (const e of card.entries ?? [])
            byId[e.id] = e
        return (card.request.ids ?? []).map(id => byId[id]).filter(e => e !== undefined)
    }
    readonly property string firstTitle: ordered.length > 0 ? (ordered[0].title ?? "") : ""
    readonly property int firstDiscs: ordered.length > 0 ? (ordered[0].discs ?? 1) : 1
    readonly property int sets: ordered.filter(e => (e.discs ?? 1) > 1).length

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
        const names = ordered.slice(0, 3).map(e => e.title ?? "").join(", ")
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
        Platform.cancelManage()
        answered()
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
        elide: Text.ElideRight
        elideWidth: Math.max(0, card.contentWidth - frameMetrics.advanceWidth)
        text: card.firstTitle
    }

    Text {
        id: title
        objectName: "manageConfirmTitle"
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
        textFormat: Text.PlainText
        text: card.several ? qsTr("Delete %n game(s)?", "", card.count)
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
        text: qsTr("The files are removed from this console. This can't be undone.")
        color: Theme.textDim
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
            text: card.several ? qsTr("Delete %n game(s)", "", card.count) : qsTr("Delete")
            onActivated: Platform.confirmManage()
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
