pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The Play with picker (RUY-1415, 04 §5.6, the RUY-838 comment "Design: Play with"): the Controls import picker's
// look, a GlassSheet 996 u wide centred over `scrim`, padding `spaceXl`; the title "Play with" `typeTitle` DemiBold, the
// game and its system `typeBody` under it; then two-line SettingRows 900 u wide, `spaceS` apart, at most six visible
// (the list scrolls by row): its source's rows, then "Find more apps in the Store" (a ROM game's: `storeSystem` set;
// RUY-1685) and the "Use for all profiles" toggle last (a layered source, not for a temporary guest). The row in use
// has `check_circle`; the focus opens on it (else on the first row); Up/Down stop at the ends. Modal: it takes every
// key. Accept on the Store row closes the picker (the focus back on the row that opened it) and asks its page for the
// Store's apps that play the system (`storeRequested`).
//
// One picker, two sources (PlayWithSource, RUY-1684): a ROM game's apps (PlayWithState: the system's default app
// first, the others by name; Library1 SetPlayWith) and a game's installations (InstallationChoice: Library1
// SetPreferredInstallation, no toggle). What a row does is the source's:
//  - a row's choice stored: the picker closes (focus back on the row that opened it) and emits `chosen` (the game
//    page's Play in the choose state starts the game on it, RUY-1702); nothing to store (the row already in use):
//    it closes;
//  - the toggle, with a choice stored for the game: the source moves it to the other layer and the picker stays open;
//    with none it only says which layer the next choice goes to.
// A source with no row closes the picker, or says so in a message row over the Store row (`emptyLabel`, the system's
// default of a manager app, ManageDefaultApp: "None installed"; the toggle has nothing to say then).
// A refusal stays open with a caption in `errorText`. A temporary guest whose game has an all-profiles choice sees it
// checked, the other rows dimmed; Accept on a row says "Chosen for all profiles." (lead decision 3). Back closes it and
// changes nothing.
FocusScope {
    id: picker

    property real u: 1
    property PlayWithSource source: null
    property string gameTitle
    // The line under the title, and who asked for the picker ("" none: the shell's own page did).
    property string subtitle: source ? [gameTitle, source.systemName].filter(t => t !== "").join(" · ") : ""
    property string askedBy: ""
    property bool shown: false
    property Item returnTo: null
    property int visibleRows: 6
    property var guideKey: null      // function (key) -> bool: the Guide keys are not taken, the Shell opens the Hub
    // The ROM system of the game (a systems.toml id): the "Find more apps in the Store" row shows for it.
    property string storeSystem: ""
    readonly property bool storeShown: storeSystem !== ""
    // No row to list, and the source says so.
    readonly property bool emptyShown: storeShown && rows.length === 0 && source !== null && source.emptyLabel !== ""

    // The signed-in profile is a temporary guest (Profiles.guests): no all-profiles layer for it.
    readonly property bool temporaryGuest: Profiles.guests.some(g => g.id === Library.profile)
    readonly property bool layered: source !== null && source.layered
    readonly property bool toggleShown: layered && !temporaryGuest && !emptyShown
    // An all-profiles choice a guest may not change.
    readonly property bool locked: layered && temporaryGuest && source.storedAll
    // Which layer the next choice goes to while nothing is stored for the game (a stored choice's layer is the toggle).
    property bool nextAllProfiles: false
    readonly property bool allProfiles: layered && (source.stored ? source.storedAll : nextAllProfiles)

    // The rows, as the source's keys (the model holds keys only: a new answer with the same rows keeps them and the
    // focus).
    readonly property string rowKeys: source ? source.entries.map(e => e.key).join("\n") : ""
    readonly property var rows: rowKeys !== "" ? rowKeys.split("\n") : []
    function entryOf(key) {
        return (source ? source.entries.find(e => e.key === key) : undefined) ?? ({})
    }
    // The apps changed while it is open (one was installed or removed): the focus goes back on the row in use, else
    // the first; on the toggle it stays. No row left: nothing to pick, it closes.
    onRowKeysChanged: if (shown) Qt.callLater(picker.settleRows)
    function settleRows() {
        if (!shown)
            return
        if (emptyShown) {
            focusList()
            return
        }
        if (rows.length === 0) {
            close()
            return
        }
        if (toggleRow.activeFocus || storeRow.activeFocus)
            return
        list.currentIndex = Math.max(0, rows.indexOf(source.currentKey))
        focusList()
    }

    // A row's choice was asked of the source and it has not settled yet. Back drops it (close()).
    property bool waiting: false
    readonly property bool busy: source !== null && source.busy
    property string errorText: ""

    // A names what Accept does where the focus is: Select on an app row, Open on "Find more apps in the Store" (it opens
    // a page), Toggle on "Use for all profiles". On a dimmed row (a guest's locked choice: Accept only says "Chosen for
    // all profiles") the hint bar's resolver drops the A (ControlState.resolveHints, ADR-054): Close only; the list declares it once.
    readonly property var modalHints: [{ action: "accept", text: toggleRow.activeFocus ? qsTr("Toggle")
                                                             : storeRow.activeFocus ? qsTr("Open") : qsTr("Select") },
                                       { action: "back", text: qsTr("Close") }]

    // The picker closed, whatever closed it (Back too).
    signal closed()
    // A row's choice was stored ("ok") and the picker has closed (RUY-1702: the game page's Play then starts the game).
    // Never on Back (also a Back before the "ok" came), a refusal, the toggle or a row that stores nothing.
    signal chosen()
    // "Find more apps in the Store" was chosen; the picker has closed.
    signal storeRequested()

    function open() {
        if (!source)
            return
        returnTo = Window.activeFocusItem
        waiting = false
        errorText = ""
        nextAllProfiles = false
        shown = true
        picker.forceActiveFocus()
        list.currentIndex = Math.max(0, rows.indexOf(source.currentKey))
        list.positionViewAtIndex(list.currentIndex, ListView.Contain)
        focusList()
    }

    // Off the screen for a while (a card of the ROM door under the Hub): not closed, nobody is told, and resume() shows
    // it as it was, with the row, the layer and what was said of a refusal, also one that came meanwhile.
    function hold() {
        shown = false
    }
    function resume() {
        shown = true
        picker.forceActiveFocus()
        list.currentIndex = Math.max(0, Math.min(list.currentIndex, rows.length - 1))
        focusList()
    }

    // Calls on their way go on (a move clears its old layer even after Back), and the source reads them after the last;
    // what a choice does after its "ok" (closeChosen: the game page starts the game) is dropped, so nothing starts after
    // Back, also when the picker is opened again before the "ok" came (RUY-1702 review).
    function close() {
        if (!shown)
            return
        waiting = false
        shown = false
        const target = returnTo
        returnTo = null
        if (target && target.visible && target.enabled)
            target.forceActiveFocus()
        closed()
    }

    function focusList() {
        if (emptyShown) {
            storeRow.forceActiveFocus()
            return
        }
        list.forceLayout()
        if (list.currentItem)
            list.currentItem.forceActiveFocus()
    }

    function choose(key) {
        if (busy)
            return
        if (locked) {
            Sfx.error()
            Notifications.show(qsTr("Chosen for all profiles"), "info", "", "", "", { answersPlayer: true })
            return
        }
        errorText = ""
        waiting = true
        source.chooseRequested(key, allProfiles)
    }

    // After a row's stored "ok": close, then say a choice was made.
    function closeChosen() {
        close()
        chosen()
    }

    // The toggle shows the layer again after its own flip did not change it (a call on its way, a refusal).
    function syncToggle() {
        toggleRow.checked = picker.allProfiles
    }

    function toggle(checked) {
        if (busy) {
            syncToggle()
            return
        }
        if (!source.stored) {
            nextAllProfiles = checked
            return
        }
        errorText = ""
        source.layerRequested(checked)
    }

    Connections {
        target: picker.source
        // A row's choice is settled: stored (closes and says so) or nothing to store (closes); dropped after Back.
        function onSettled(changed) {
            if (!picker.waiting)
                return
            picker.waiting = false
            if (changed)
                picker.closeChosen()
            else
                picker.close()
        }
        function onRefused() {
            Sfx.error()
            picker.waiting = false
            picker.errorText = qsTr("The choice could not be saved. Try again.")
            picker.syncToggle()
        }
    }

    visible: opacity > 0
    opacity: shown ? 1 : 0
    enabled: shown
    Behavior on opacity { NumberAnimation { duration: Theme.pageMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap } }

    Rectangle {
        anchors.fill: parent
        color: Theme.scrim
    }

    GlassSheet {
        objectName: "playWithPanel"
        anchors.centerIn: parent
        width: 996 * picker.u
        height: content.height + 2 * Theme.spaceXl * picker.u
        u: picker.u
        shown: picker.shown
    }

    Column {
        id: content
        objectName: "playWithContent"
        anchors.centerIn: parent
        width: 900 * picker.u
        spacing: Theme.spaceS * picker.u

        Column {
            width: parent.width
            Text {
                objectName: "playWithTitle"
                text: qsTr("Play with")
                color: Theme.text
                font.pixelSize: Theme.typeTitle * picker.u
                font.weight: Theme.weightDemiBold
            }
            Text {
                objectName: "playWithGame"
                width: parent.width
                textFormat: Text.PlainText      // a game's title from its file or its record
                text: picker.subtitle
                color: Theme.text
                font.pixelSize: Theme.typeBody * picker.u
                elide: Text.ElideRight
            }
            Text {
                objectName: "playWithAskedBy"
                visible: text !== ""
                width: parent.width
                textFormat: Text.PlainText      // an app's own name
                text: picker.askedBy
                color: Theme.textDim
                font.pixelSize: Theme.typeCaption * picker.u
                elide: Text.ElideRight
            }
        }

        ListView {
            id: list
            objectName: "playWithList"
            visible: !picker.emptyShown
            Accessible.role: Accessible.List
            Accessible.name: qsTr("Play with")
            width: parent.width
            readonly property real rowStep: (Theme.rowHeight + Theme.spaceS) * picker.u
            readonly property int listRows: Math.max(1, picker.visibleRows - (picker.toggleShown ? 1 : 0) - (picker.storeShown ? 1 : 0))
            height: Math.min(Math.max(1, picker.rows.length), listRows) * rowStep - Theme.spaceS * picker.u
            clip: true
            interactive: false
            keyNavigationEnabled: false
            spacing: Theme.spaceS * picker.u
            model: picker.rows
            currentIndex: 0
            onCurrentIndexChanged: {
                positionViewAtIndex(currentIndex, ListView.Contain)
                if (currentItem && picker.shown && !toggleRow.activeFocus && !storeRow.activeFocus)
                    currentItem.forceActiveFocus()
            }

            delegate: SettingRow {
                id: entry
                required property int index
                required property string modelData
                objectName: "playWithRow_" + modelData
                kind: "item"
                width: list.width
                u: picker.u
                label: picker.entryOf(modelData).label ?? ""
                detail: picker.entryOf(modelData).detail ?? ""
                current: picker.source !== null && modelData === picker.source.currentKey
                dimmed: picker.locked && !current
                onActivated: {
                    list.currentIndex = entry.index
                    picker.choose(entry.modelData)
                }
            }
        }

        SettingRow {
            objectName: "playWithNone"
            visible: picker.emptyShown
            enabled: false
            kind: "info"
            width: parent.width
            u: picker.u
            label: picker.source ? picker.source.emptyLabel : ""
            detail: picker.source ? picker.source.emptyDetail : ""
        }

        SettingRow {
            id: storeRow
            objectName: "playWithStore"
            visible: picker.storeShown
            kind: "page"
            width: parent.width
            u: picker.u
            label: qsTr("Find more apps in the Store")
            detail: picker.source ? qsTr("Apps that play %1").arg(picker.source.systemName) : ""
            onActivated: {
                picker.close()
                picker.storeRequested()
            }
        }

        ToggleRow {
            id: toggleRow
            objectName: "playWithAllProfiles"
            visible: picker.toggleShown
            width: parent.width
            u: picker.u
            label: qsTr("Use for all profiles")
            detail: qsTr("Otherwise only for %1").arg(Profiles.nameOf(Library.profile))
            onToggled: checked => picker.toggle(checked)
        }
        // The toggle shows the layer of the stored choice (or of the next one), also after a refused move.
        Binding {
            target: toggleRow
            property: "checked"
            value: picker.allProfiles
        }

        Text {
            objectName: "playWithError"
            visible: text !== ""
            width: parent.width
            wrapMode: Text.Wrap
            text: picker.errorText
            color: Theme.errorText
            font.pixelSize: Theme.typeCaption * picker.u
        }
    }

    // Modal: every key stops here. Up/Down move between the rows, the Store row and the toggle by hand and stop at the
    // ends.
    Keys.onPressed: event => {
        if (picker.guideKey && picker.guideKey(event.key))
            return                          // on to the Shell: the Hub opens
        if (BackKey.isBackOrBackspace(event.key)) {
            if (!event.isAutoRepeat) {
                Sfx.back()
                picker.close()
            }
        } else if (event.key === Qt.Key_Down && !toggleRow.activeFocus) {      // the toggle is the last row
            if (storeRow.activeFocus) {
                if (picker.toggleShown) {
                    Sfx.navigate()
                    toggleRow.forceActiveFocus()
                }
            } else if (list.currentIndex < picker.rows.length - 1) {
                Sfx.navigate()
                list.incrementCurrentIndex()
            } else if (picker.storeShown) {
                Sfx.navigate()
                storeRow.forceActiveFocus()
            } else if (picker.toggleShown) {
                Sfx.navigate()
                toggleRow.forceActiveFocus()
            }
        } else if (event.key === Qt.Key_Up) {
            if (toggleRow.activeFocus && picker.storeShown) {
                Sfx.navigate()
                storeRow.forceActiveFocus()
            } else if (picker.emptyShown) {
                // The Store row is the only one.
            } else if (toggleRow.activeFocus || storeRow.activeFocus) {
                Sfx.navigate()
                picker.focusList()
            } else if (list.currentIndex > 0) {
                Sfx.navigate()
                list.decrementCurrentIndex()
            }
        }
        event.accepted = true
    }
}
