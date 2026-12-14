pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// "Delete “<game>”?" (ADR-048 A12.4, 04 §5.6 "The ROM door's shell surfaces", RUY-1736): the card a manager app's
// delete request (Platform.manageRequest) gets over that app. RomDoorHost shows it, one request at a time, only while
// the app is in front, and hands it the words: the request, the entries GameData listed for its ids (null when that
// list failed) and the app's name. With no entry known (a failed list, or entries gone meanwhile) the card says it
// without names: "Delete this game?" / "Delete %n games?". RuyaKit's Dialog card, as UninstallConfirm,
// sharing nothing with it but DialogCard and DialogButton.
//
// The card never deletes and never answers the app itself: Cancel and Back call Platform.cancelManage(), the danger
// pill Platform.confirmManage() (which asks mayManage() again, deletes through GameData and answers the app with the
// outcome). While that delete runs (Platform.manageBusy) both calls do nothing; the host closes the card when the
// request leaves the queue (answered or closed by the service). A refusal shows nothing here: the app words it.
//
//   present()   gives the focus to Cancel (the host calls it each time the card shows)
//   answered()  the player answered (Cancel or Back): the host hides the card at once
//
// Modal: every key is taken, but Guide (`guideKey`), which the Shell turns into the Hub; the card is held then.
DialogCard {
    id: card

    property var request: ({})
    // The entries of the request's ids ({ id, title, discs }, GameData's records), or null: the list failed.
    property var entries: null
    property string appName: ""
    property var guideKey: null      // function (key) -> bool

    readonly property var modalHints: [{ action: "accept", text: qsTr("Select") }, { action: "back", text: qsTr("Cancel") }]

    signal answered()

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

    // ---- geometry (pixels), as UninstallConfirm: content 900 u, capped by the screen minus `spaceXl` each side ----
    readonly property real contentWidth: Math.max(240 * u, Math.min(900 * u, width - 2 * paddingX - 2 * Theme.spaceXl * u))
    readonly property real cancelWidth: cancelButton.naturalWidth
    readonly property bool stacked: cancelWidth + Theme.spaceM * u + goButton.naturalWidth > contentWidth
    readonly property real bandTop: height * Theme.safeArea
    readonly property real bandBottom: height - height * Theme.safeArea - (Theme.glyphSize + Theme.spaceM) * u
    readonly property real fit: Math.min(1, (bandBottom - bandTop) / (column.height + 2 * paddingY))
    readonly property real bandShift: (bandTop + bandBottom) / 2 - height / 2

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
    cardScale: card.fit
    cardShift: card.bandShift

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
