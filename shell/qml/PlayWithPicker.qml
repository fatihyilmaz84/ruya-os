pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The Play with picker (RUY-1415, 04 §5.6, the RUY-838 comment "Design: Play with"): the Controls import picker's
// look, a GlassSheet 996 u wide centred over `scrim`, padding `spaceXl`; the title "Play with" `typeTitle` DemiBold, the
// game and its system `typeBody` under it; then two-line SettingRows 900 u wide, `spaceS` apart, at most six visible
// (the list scrolls by row): the system's default app first (with two or more candidates), the others by name, then
// "Find more apps in the Store" (a ROM game's: `storeSystem` set; RUY-1685) and the "Use for all profiles" toggle last
// (not for a temporary guest). The row in use has `check_circle`; the focus opens on it (else on the first row);
// Up/Down stop at the ends. Modal: it takes every key. Accept on the Store row closes the picker (the focus back on the
// row that opened it) and asks its page for the Store's apps that play the system (`storeRequested`).
//
// What it stores (Library1 SetPlayWith, through the Library facade, for the signed-in profile):
//  - an app: the game's key in the toggle's layer, then it closes (focus back on the row that opened it) and emits
//    `chosen` (the game page's Play in the choose state starts the game on it, RUY-1702);
//  - the default row: clears the game's stored choice (the game then follows the system's default), then closes
//    (`chosen` too);
//  - the toggle, with a choice stored for the game: moves it to the other layer (set there, then clear the old one)
//    and stays open; with none it only says which layer the next choice goes to.
// After an "ok" the source asks Library1 again (no signal says the choice changed). A refusal stays open with a
// caption in `errorText`. A temporary guest whose game has an all-profiles choice sees it checked, the other rows
// dimmed; Accept on a row says "Chosen for all profiles." (lead decision 3). Back closes it and changes nothing.
FocusScope {
    id: picker

    property real u: 1
    property PlayWithState source: null
    property string gameTitle
    property bool shown: false
    property Item returnTo: null
    property int visibleRows: 6
    // The ROM system of the game (a systems.toml id): the "Find more apps in the Store" row shows for it.
    property string storeSystem: ""
    readonly property bool storeShown: storeSystem !== ""

    // The signed-in profile is a temporary guest (Profiles.guests): no all-profiles layer for it.
    readonly property bool temporaryGuest: Profiles.guests.some(g => g.id === Library.profile)
    readonly property bool toggleShown: !temporaryGuest
    // An all-profiles choice a guest may not change.
    readonly property bool locked: temporaryGuest && source !== null && source.allProfilesChoice
    // Which layer the next choice goes to while nothing is stored for the game (a stored choice's layer is the toggle).
    property bool nextAllProfiles: false
    readonly property bool allProfiles: source !== null && source.perGame ? source.allProfilesChoice : nextAllProfiles

    // The rows, as app ids (the model holds keys only: a new answer with the same apps keeps the rows and the focus).
    readonly property string rowKeys: {
        if (!source)
            return ""
        const first = source.defaultRowApp
        const apps = source.candidates.map(c => c.app)
        return (first !== "" ? [first].concat(apps.filter(a => a !== first)) : apps).join("\n")
    }
    readonly property var rows: rowKeys !== "" ? rowKeys.split("\n") : []
    // The apps changed while it is open (one was installed or removed): the focus goes back on the row in use, else
    // the first; on the toggle it stays. No row left: nothing to pick, it closes.
    onRowKeysChanged: if (shown) Qt.callLater(picker.settleRows)
    function settleRows() {
        if (!shown)
            return
        if (rows.length === 0) {
            close()
            return
        }
        if (toggleRow.activeFocus || storeRow.activeFocus)
            return
        list.currentIndex = Math.max(0, rows.indexOf(source.currentApp))
        focusList()
    }

    // The SetPlayWith calls on their way: [{ key, app, all }], the first one is due; done() runs after the last "ok".
    property var steps: []
    property var done: null
    readonly property bool busy: steps.length > 0
    property string errorText: ""

    // A names what Accept does where the focus is: Select on an app row, Open on "Find more apps in the Store" (it opens
    // a page), Toggle on "Use for all profiles".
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
        errorText = ""
        nextAllProfiles = false
        shown = true
        picker.forceActiveFocus()
        list.currentIndex = Math.max(0, rows.indexOf(source.currentApp))
        list.positionViewAtIndex(list.currentIndex, ListView.Contain)
        focusList()
    }

    // Calls on their way go on (a move clears its old layer even after Back), and the source reads them after the last;
    // what a choice does after its "ok" (closeChosen: the game page starts the game) is dropped, so nothing starts after
    // Back, also when the picker is opened again before the "ok" came (RUY-1702 review).
    function close() {
        if (!shown)
            return
        done = null
        shown = false
        const target = returnTo
        returnTo = null
        if (target && target.visible && target.enabled)
            target.forceActiveFocus()
        closed()
    }

    function focusList() {
        list.forceLayout()
        if (list.currentItem)
            list.currentItem.forceActiveFocus()
    }

    // The SetPlayWith calls in order; `then` after the last "ok".
    function store(calls, then) {
        errorText = ""
        steps = calls
        done = then
        Library.setPlayWith(calls[0].key, calls[0].app, calls[0].all)
    }

    function choose(app) {
        if (busy)
            return
        if (locked) {
            Sfx.error()
            Notifications.show(qsTr("Chosen for all profiles."), "info")
            return
        }
        const key = source.key
        if (app === source.defaultRowApp) {
            // The game follows the system's default again: its own choice (if any) goes.
            if (source.perGame)
                store([{ key: key, app: "", all: source.allProfilesChoice }], () => picker.closeChosen())
            else
                close()
            return
        }
        if (app === source.app && source.perGame && source.allProfilesChoice === allProfiles) {
            close()                                  // already stored there
            return
        }
        store([{ key: key, app: app, all: allProfiles }], () => picker.closeChosen())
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
        if (!source.perGame) {
            nextAllProfiles = checked
            return
        }
        if (checked === source.allProfilesChoice)
            return
        // Set in the new layer first, then clear the old one: the game never loses its choice on the way.
        store([{ key: source.key, app: source.app, all: checked }, { key: source.key, app: "", all: !checked }], null)
    }

    Connections {
        target: Library
        function onPlayWithSet(key, app, all, status) {
            const step = picker.steps[0]
            if (!step || key !== step.key || app !== step.app || all !== step.all)
                return
            if (status !== "ok") {
                Sfx.error()
                picker.steps = []
                picker.done = null
                picker.errorText = qsTr("The choice could not be saved. Try again.")
                picker.syncToggle()
                picker.source.ask()           // what is stored now (a first step may have landed)
                return
            }
            const rest = picker.steps.slice(1)
            picker.steps = rest
            if (rest.length > 0) {
                Library.setPlayWith(rest[0].key, rest[0].app, rest[0].all)
                return
            }
            const then = picker.done
            picker.done = null
            picker.source.ask()
            if (then)
                then()
        }
    }

    // The picker's words for a candidate's second line.
    function detailOf(app) {
        if (app === source.defaultRowApp)
            return qsTr("Emulator · default for %1").arg(source.systemName)
        return qsTr("Emulator")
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
                text: picker.source ? [picker.gameTitle, picker.source.systemName].filter(t => t !== "").join(" · ") : ""
                color: Theme.text
                font.pixelSize: Theme.typeBody * picker.u
                elide: Text.ElideRight
            }
        }

        ListView {
            id: list
            objectName: "playWithList"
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
                label: picker.source ? picker.source.nameOf(modelData) : ""
                detail: picker.source ? picker.detailOf(modelData) : ""
                current: picker.source !== null && modelData === picker.source.currentApp
                dimmed: picker.locked && !current
                onActivated: {
                    list.currentIndex = entry.index
                    picker.choose(entry.modelData)
                }
            }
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
