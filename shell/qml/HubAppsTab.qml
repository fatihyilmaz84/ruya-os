pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The Apps tab's rows (02 §1.6): over an app the game card (its Resume control) and Home | Close game, then the running strip
// while other apps run. With nothing running it has no rows and says so.
HubTab {
    id: tab

    // The app in front, or null: { appId, title, picture, started, frozen } (QuickMenu.app).
    property var app: null
    // The other running apps: [{ appId, title, picture, hasWindow }] (QuickMenu.others).
    property var others: []
    // The app in front is a game; read only while there is one.
    property bool appIsGame: true
    readonly property bool hasApp: app !== null

    signal resumeRequested()
    signal homeRequested()
    signal closeGameRequested()
    signal switchToRequested(string appId)

    rows: [
        ...(hasApp ? [
            { key: "resume", kind: "custom", component: cardComponent, button: true, label: qsTr("Resume"), verb: qsTr("Resume"),
              spoken: () => qsTr("Resume %1, %2").arg(tab.app ? tab.app.title : "").arg(tab.appState),
              activate: () => tab.resumeRequested() },
            { key: "leave", kind: "custom", component: leaveComponent, controls: () => tab.leaveControls,
              column: () => tab.leaveCol, setColumn: at => { tab.leaveCol = at } }
        ] : []),
        ...(others.length > 0 ? [
            { key: "running", kind: "custom", component: stripComponent,
              controls: () => tab.others.map(o => ({ key: "to:" + o.appId, label: tab.switchLabel(o), verb: qsTr("Switch"),
                                                     activate: () => tab.switchToRequested(o.appId) })),
              column: () => tab.runningIndex,
              setColumn: at => {
                  tab.runningCol = at
                  tab.runningId = tab.others[at].appId
              },
              // Up into Home | Close game lands on the column nearest to the tile it left: Home only for a tile clearly in the
              // left half (a tile in the middle slot, the rightmost of two apps, goes to Close game: a tolerance of a pixel, so
              // a tie is never decided by rounding).
              leftUp: () => {
                  if (tab.hasApp)
                      tab.leaveCol = tab.stripCentre < tab.stripWidth / 2 - 1 ? 0 : 1
              } }
        ] : [])
    ]

    // A row of several controls keeps the column Left/Right stand on; every open starts each on its first control.
    property int leaveCol: 0
    // The strip follows the app, not the place: a tile that comes or goes before it keeps the focus on the same app.
    property int runningCol: 0
    property string runningId: ""
    readonly property int runningIndex: {
        const at = others.findIndex(o => o.appId === runningId)
        return at >= 0 ? at : Math.max(0, Math.min(runningCol, others.length - 1))
    }
    // The app of the focused tile has come to the front (a game that was starting): the game card is its place now. Asked
    // when the app changes and when the rows have followed it: the strip still has the tile then, `others` comes after `app`.
    function followTile() {
        if (list.currentRow === "running" && others[runningIndex]?.appId === app?.appId)
            list.toRow("resume")
    }
    onAppChanged: followTile()
    Connections {
        target: tab.list
        function onRebuilt() { tab.followTile() }
    }
    function restart() {
        leaveCol = 0
        runningCol = 0
        runningId = ""
        list.restart()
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

    readonly property var leaveIds: ["home", "closeGame"]           // the pills' model: it never changes, their words do
    // Both hints name the button (UX review, T-471).
    readonly property var leaveControls: [
        { key: leaveIds[0], label: qsTr("Home"), verb: qsTr("Home"), activate: () => tab.homeRequested() },
        // The key stays; the word follows the front window (RUY-1864).
        { key: leaveIds[1], label: closeLabel, verb: closeLabel, activate: () => tab.closeGameRequested() }
    ]
    readonly property string closeLabel: appIsGame ? qsTr("Close game") : qsTr("Close app")

    function switchLabel(o) {
        const name = Notifications.named(o.title)
        return o.hasWindow === false ? qsTr("Switch to %1 (no window yet)").arg(name) : qsTr("Switch to %1").arg(name)
    }
    // A running tile's name under it: the title, and that it has no window yet.
    function runningName(o) {
        const name = Notifications.named(o.title)
        return o.hasWindow === false ? qsTr("%1 (no window yet)").arg(name) : name
    }

    // The game card's second line: "Paused · 12 min" while Session1 reports the game frozen (T-457: only once
    // it says so, so a failed freeze never shows it), else "Running for 12 min"; under a minute "Paused" /
    // "Just started".
    readonly property real elapsed: app ? now - app.started : 0
    readonly property bool paused: app !== null && (app.frozen ?? false)
    readonly property string appState: !app ? ""
        : paused ? (elapsed < 60 ? qsTr("Paused") : qsTr("Paused · %1").arg(DurationText.plain(elapsed)))
        : (elapsed < 60 ? qsTr("Just started") : qsTr("Running for %1").arg(DurationText.plain(elapsed)))
    // How long the app has been running, read again every 15 s while the tab is shown.
    property real now: Date.now() / 1000
    Timer {
        objectName: "hubAppsClock"
        interval: 15000
        repeat: true
        running: tab.active && tab.hasApp
        triggeredOnStart: true
        onTriggered: tab.now = Date.now() / 1000
    }

    Component {
        id: cardComponent
        HubGameCard {
            objectName: "hubGameCard"
            width: parent?.width ?? 0
            u: tab.u
            appId: tab.app ? tab.app.appId : ""
            title: tab.app ? tab.app.title : ""
            picture: tab.app ? tab.app.picture : ""
            stateText: tab.appState
            paused: tab.paused
            focused: (parent as HubRowContent)?.focused ?? false
        }
    }
    // Home | Close game: two pills of half the row, `spaceS` apart. A label too long for its half takes the room
    // the other one does not need: what gets closed is read whole.
    Component {
        id: leaveComponent
        Row {
            id: leaveRow
            objectName: "hubLeaveRow"
            readonly property bool focused: (parent as HubRowContent)?.focused ?? false
            width: parent?.width ?? 0
            height: Theme.buttonHeight * tab.u
            spacing: Theme.spaceS * tab.u
            Repeater {
                model: tab.leaveIds
                Rectangle {
                    id: leavePill
                    required property int index
                    required property string modelData
                    readonly property bool focused: leaveRow.focused && tab.leaveCol === index
                    readonly property string label: tab.leaveControls[index].label
                    readonly property real half: (leaveRow.width - leaveRow.spacing) / 2
                    readonly property real padding: Theme.spaceS * tab.u
                    function need(metrics) {
                        return Math.ceil(metrics.advanceWidth) + 2 * padding
                    }
                    // What the pill of label `taker` takes from the pill of label `giver`: no more than it lacks, nor
                    // than the other half can spare. Two labels that are both too long keep their halves.
                    function taken(taker, giver) {
                        return Math.max(0, Math.min(need(taker) - half, half - need(giver)))
                    }
                    TextMetrics { id: ownLabel; font: leaveText.font; text: leavePill.label }
                    TextMetrics { id: otherLabel; font: leaveText.font; text: tab.leaveControls[1 - leavePill.index].label }
                    objectName: "quickMenuItem_" + modelData
                    Accessible.role: Accessible.Button
                    Accessible.name: label
                    width: half + taken(ownLabel, otherLabel) - taken(otherLabel, ownLabel)
                    height: leaveRow.height
                    radius: height / 2
                    color: focused ? Theme.focusFill : Theme.glass
                    border.width: focused ? Theme.focusRingWidth * tab.u : 1
                    border.color: focused ? Theme.focusRing : Theme.glassBorder
                    Text {
                        id: leaveText
                        objectName: "hubLeaveLabel_" + leavePill.modelData
                        anchors.centerIn: parent
                        width: Math.min(implicitWidth, parent.width - 2 * leavePill.padding)
                        textFormat: Text.PlainText
                        text: leavePill.label
                        color: Theme.text
                        font.pixelSize: Theme.typeHeadline * tab.u
                        font.weight: Theme.weightDemiBold
                        elide: Text.ElideRight
                    }
                }
            }
        }
    }
    // The focused tile's centre in the strip, and the strip's width (`leftUp`).
    property real stripCentre: 0
    property real stripWidth: 0
    Component {
        id: stripComponent
        RunningStrip {
            objectName: "hubRunningStrip"
            width: parent?.width ?? 0
            u: tab.u
            apps: tab.others.map(o => ({ appId: o.appId, title: o.title, picture: o.picture ?? "",
                                         name: tab.runningName(o), label: tab.switchLabel(o) }))
            currentIndex: tab.runningIndex
            focused: (parent as HubRowContent)?.focused ?? false
            onCurrentCentreChanged: tab.stripCentre = currentCentre
            onWidthChanged: tab.stripWidth = width
            Component.onCompleted: {
                tab.stripCentre = currentCentre
                tab.stripWidth = width
            }
        }
    }
}
