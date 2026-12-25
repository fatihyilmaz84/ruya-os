pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The Apps tab's rows (02 §1.6): every running app, the one in front first (A resumes it, or switches to another; its Options
// menu closes it), and Home under them where something else than Home lies under the Hub. With nothing running it has no rows and
// says so.
HubTab {
    id: tab

    // The running apps in the order they are shown (QuickMenu.listedApps; a record: Shell.hubApps).
    property var apps: []
    // Home has somewhere to go: an app or a page lies under the Hub.
    property bool homeOffered: false

    signal resumeRequested()
    signal homeRequested()
    signal switchToRequested(string appId)
    // The Options menu of the app `key`, placed at `item`.
    signal optionsRequested(string key, Item item)

    rows: apps.map(a => ({
        key: a.key, kind: "custom", component: rowComponent, button: true, app: a, resumes: a.front,
        label: nameOf(a), verb: a.front ? qsTr("Resume") : qsTr("Switch"),
        spoken: () => qsTr("%1, %2, %3", "A running app read aloud: name, state, time").arg(nameOf(a)).arg(stateOf(a)).arg(timeOf(a)),
        activate: () => a.front ? tab.resumeRequested() : tab.switchToRequested(a.appId),
        options: item => tab.optionsRequested(a.key, item)
    }))
    foot: homeOffered && apps.length > 0
          ? { key: "home", kind: "action", icon: "home", label: qsTr("Home"), verb: qsTr("Home"), activate: () => tab.homeRequested() }
          : null

    function nameOf(app) { return Notifications.named(app.title) }
    // Paused only once Session1 says that the app is frozen: a freeze that failed never shows it.
    function stateOf(app) { return app.frozen ? qsTr("Paused") : app.starting ? qsTr("Starting") : qsTr("Running") }
    function timeOf(app) {
        const open = now - app.started
        if (open < 60)
            return qsTr("Just started")
        const total = totalOf(app)
        if (total < 60)
            return qsTr("Open for %1").arg(DurationText.brief(open))
        return (app.game ? qsTr("Open for %1 · %2 played", "A game. %1: since it was started; %2: in all")
                         : qsTr("Open for %1 · %2 used", "An app that is no game. %1: since it was started; %2: in all"))
               .arg(DurationText.brief(open)).arg(DurationText.brief(total))
    }
    // The ledger's seconds of an app, 0 for one it has none of. It counts the session that runs, so nothing is added here: the
    // number would fall back when the app ends.
    function totalOf(app) { return ledgerTick >= 0 && app.ledgerId !== "" && Usage.ready ? Usage.game(app.ledgerId).total ?? 0 : 0 }
    property int ledgerTick: 0
    Connections {
        target: Usage
        function onDataChanged() { tab.ledgerTick++ }
    }
    onActiveChanged: Usage.setWatching(tab, active)
    Component.onCompleted: Usage.setWatching(tab, active)

    // Read again every 15 s while the tab is shown.
    property real now: Date.now() / 1000
    Timer {
        objectName: "hubAppsClock"
        interval: 15000
        repeat: true
        running: tab.active && tab.apps.length > 0
        triggeredOnStart: true
        onTriggered: tab.now = Date.now() / 1000
    }

    Component {
        id: rowComponent
        HubAppRow {
            id: appRow
            readonly property var record: (parent as HubRowContent)?.row?.app ?? null
            objectName: "hubApp_" + (record?.appId ?? "")
            width: parent?.width ?? 0
            u: tab.u
            app: record
            name: record ? tab.nameOf(record) : ""
            stateText: record ? tab.stateOf(record) : ""
            timeText: record ? tab.timeOf(record) : ""
        }
    }

    // Nothing runs: words in the middle of what the tab's name leaves, no focus stop. The glyph goes where they have no room.
    Column {
        id: nothing
        objectName: "hubAppsEmpty"
        readonly property real room: tab.height - tab.list.headingHeight
        readonly property real words: title.implicitHeight + spacing + line.implicitHeight
        visible: !tab.hasRows
        y: tab.list.headingHeight + Math.max(0, (room - height) / 2)
        width: parent.width
        spacing: Theme.spaceM * tab.u
        Icon {
            objectName: "hubAppsEmptyIcon"
            visible: nothing.words + nothing.spacing + Theme.iconL * tab.u <= nothing.room
            anchors.horizontalCenter: parent.horizontalCenter
            u: tab.u
            name: "apps"
            size: Theme.iconL
            color: Theme.textDim
        }
        Text {
            id: title
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
            text: qsTr("No app running")
            color: Theme.text
            font.pixelSize: Theme.typeBody * tab.u
            font.weight: Theme.weightDemiBold
        }
        Text {
            id: line
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
            text: qsTr("An app you start shows up here.")
            color: Theme.text
            font.pixelSize: Theme.typeCaption * tab.u
        }
    }
}
