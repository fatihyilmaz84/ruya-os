import QtQuick
import RuyaShell

// The head of a page about one pad's controls in games (Controls in games, Remap buttons, a stick; RUY-465): the pad is
// that of params { id } ("": the first connected one), and the hint bar draws its buttons (RUY-41). Rows reach the band.
//
// The controls of one game (RUY-2454, 06 §7.1) are the same pages with more params: `item`, whose they are ("" or none:
// all games); `app` and `appName`, the app that runs it when that is another one; `title`, the item's name; `runsGames`,
// an emulator or a launcher, whose controls count for what it runs. A page opened from here gets them all. There `id` ""
// is no pad: what is set is for all controllers.
Page {
    id: padPage

    shadeOnBand: true

    readonly property string padId: String((params ?? {}).id ?? "")
    readonly property string itemKey: String((params ?? {}).item ?? "")
    readonly property bool ofGame: itemKey !== ""
    readonly property string runBy: String((params ?? {}).app ?? "")
    readonly property string runByName: String((params ?? {}).appName ?? "")
    readonly property string itemTitle: String((params ?? {}).title ?? "")
    readonly property bool runsGames: (params ?? {}).runsGames === true
    // `name` after the game whose controls these are, the title of every page of them (all games: `name` alone).
    titleSubject: itemTitle
    function titleOf(name) {
        return itemTitle !== "" ? itemTitle + " · " + name : name
    }
    readonly property var pad: GameControls.padFor(padId, itemKey)
    readonly property string family: pad ? pad.family : ""
    glyphFamily: family
    glyphConfirmMode: String(Input.confirmButtons[padId] ?? "family")

    // Whose controls these are, one line over the page's content while a guest or another player navigates (RUY-2500):
    // outside the rows, so it is in view from the start at every size. The page leaves `whoseHeight` over its pane (and
    // whatever stands beside it). `whoseInColumn`: the page's left column says it instead. A long name gives way,
    // never the words.
    property bool whoseInColumn: false
    readonly property real whoseHeight: whoseText.visible ? whoseText.height : 0
    NamedText {
        id: whoseText
        objectName: "whoseLine"
        visible: !padPage.whoseInColumn && !padPage.unread && words !== ""
        width: parent?.width ?? 0
        leftPadding: Theme.spaceL * padPage.u
        rightPadding: Theme.spaceL * padPage.u
        words: GameControls.whoseLine
        subject: ControllerPads.playerName(GameControls.owner)
        color: Theme.text
        font.pixelSize: Theme.typeCaption * padPage.u
    }

    Component.onCompleted: GameControls.show(padId, itemKey, runBy)
    onCoveredChanged: if (!covered) GameControls.showAgain(padId, itemKey, runBy)

    // The page's pane of rows. While the controls can't be read its rows would do nothing: another pane says so in its place
    // and asks again, as the Controllers pane does.
    property SettingsPane pane: null
    readonly property bool unread: GameControls.loadState === "failed"
    hints: unread || pane === null ? unreadPane.hints : pane.hints
    onUnreadChanged: Qt.callLater(settleFocus)
    function focusContent() {
        const shown = unread || pane === null ? unreadPane : pane
        shown.forceActiveFocus()
    }
    Binding { target: padPage.pane; property: "visible"; value: !padPage.unread; when: padPage.pane !== null }
    SettingsPane {
        id: unreadPane
        objectName: "controlsUnread"
        anchors.fill: padPage.pane
        u: padPage.u
        visible: padPage.unread
        onExitRequested: padPage.backRequested()

        SettingRow {
            objectName: "rowControlsUnread"
            kind: "info"
            enabled: false
            u: padPage.u
            label: qsTr("Controllers can't be read right now.")
        }
        SettingRow {
            objectName: "rowControlsRetry"
            kind: "action"
            u: padPage.u
            label: qsTr("Try again")
            onActivated: GameControls.refresh()
        }
    }

    // The params of a page of the same pad and game, with `more`.
    function samePlace(more) {
        return Object.assign({}, params, { id: padId }, more)
    }

    // The value of a row about `part` (GameControls.holds) that holds nothing of its own.
    function unsetText(part) {
        return ofGame ? GameControls.belowText(pad, runBy, runByName, part) : qsTr("Default")
    }
}
