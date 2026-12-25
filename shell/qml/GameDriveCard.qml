pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The one card about a drive that holds games (04 §5.18 "Cards", 02 §1.12, RUY-2296): "Use SANDISK for games?" and "Stop
// using SANDISK for games?". Settings > Storage opens it; an app's request (RUY-2290) gets the same card over that app, with
// "Asked by <app>." (`appName`), which is why it is a RomDoorDialog. In order: the title, the facts, what happens, who asks,
// then the safe button (first, focused; Back is that button) and the one that acts. An action is one entry of `words`:
// Move becomes the next.
//
// Steps: "ask"; "pin" (a profile that is not an admin's enters an admin's PIN, PinPad.approve(); the card hides); "busy"
// (the call is on its way, minutes for a slow drive: both buttons are dimmed and Back does nothing); "refused" (the title
// and the sentence of the service's answer, Close, and Try again where the answer can change). An "ok" closes it.
//
// GameDrives makes the calls. The card holds the token of its own (`asked`) and shows the answer of that one alone; when the
// card is gone (its page was left, the profile switched) it lets go of it, and the answer is a toast. When the drive goes, a question about it is over ("The drive is no longer connected."): the next drive can
// have the same volume id. A location's id is its own, so the question to stop using it stays. `lookFor` is the way to "Look for new games", which asks nothing but the PIN.
//
//   openAdd(volume, name)  openRemove(location, name, games)  lookFor(volume, name)   games: -1 while it is not known
//   closed()               for any reason; the focus is back on what had it, when that can still take it
RomDoorDialog {
    id: card

    property string action: "add"           // "add" | "remove" | "look"
    property string target: ""              // the volume ("add", "look") or the location ("remove")
    property real asked: 0                  // the token of the call that is on its way for this card, 0 for none
    property string driveName: ""
    property int games: -1
    property string step: "ask"             // "ask" | "pin" | "busy" | "refused"
    property string refusalText: ""
    property bool mayRetry: false
    property Item returnTo: null

    signal closed()

    readonly property bool busy: step === "busy"
    readonly property bool refused: step === "refused"
    readonly property bool goOffered: !refused || mayRetry      // not `visible`: that is false while the card fades in

    // ---- the words, per action ----
    readonly property string shownName: GameDriveText.driveName(driveName)
    readonly property var words: action === "remove" ? removeWords : addWords
    readonly property var removeWords: ({
        title: refused ? qsTr("%1 is still in use for games") : qsTr("Stop using %1 for games?"),
        facts: games > 0 ? qsTr("Its %n game(s) leave the library, for every profile.", "", games) : "",
        body: games === 0 ? qsTr("Nothing on the drive changes.")
            : qsTr("The files stay on the drive, and your saves on this console. Use the drive for games again to add them back. Pins, names, matches and apps you chose for these games are lost."),
        go: qsTr("Stop using"),
        working: qsTr("Stop using"),
        kind: "danger"
    })
    readonly property var addWords: ({
        title: refused ? qsTr("%1 can't be used for games") : qsTr("Use %1 for games?"),
        facts: qsTr("You can play games from it."),
        body: busy ? qsTr("This can take a few minutes. Keep the drive connected.")
            : qsTr("A folder for games is added; nothing else on the drive changes. Games from another RuyaOS console join your library. Keep the drive connected while you play."),
        go: qsTr("Use for games"),
        working: qsTr("Setting up…"),
        kind: "neutral"
    })
    modalHints: busy ? []
        : [{ action: "accept", text: qsTr("Select") }, { action: "back", text: refused ? qsTr("Close") : qsTr("Cancel") }]

    // ---- opening and closing ----
    function openAdd(volume, name) {
        open("add", volume, name, -1)
    }
    function openRemove(location, name, count) {
        open("remove", location, name, count)
    }
    function lookFor(volume, name) {
        open("look", volume, name, -1)
    }
    function open(what, id, name, count) {
        returnTo = Window.activeFocusItem
        action = what
        target = id
        driveName = name
        games = count
        step = "ask"
        shown = true
        if (what === "look")
            go()
        else
            present()
    }
    // The host of an app's request calls it each time the card shows.
    function present() {
        if (step === "ask" || step === "refused")
            safeButton.forceActiveFocus()
        else if (step === "busy")
            goButton.forceActiveFocus()
    }
    function close() {
        if (!shown)
            return
        shown = false
        release()
        const back = returnTo
        returnTo = null
        if (back && back.visible && back.enabled)
            back.forceActiveFocus()
        closed()
    }
    function release() {
        if (asked !== 0)
            GameDrives.release(asked)
        asked = 0
    }
    Component.onDestruction: release()

    // The safe button and Back.
    function leave() {
        if (busy)
            return
        Sfx.back()
        close()
    }

    // ---- acting ----
    function go() {
        step = "pin"
        pad.approve()
    }
    function approved() {
        const volume = target
        const name = driveName
        if (action === "look") {
            close()
            if (GameDrives.add(volume, name, "look", false) === 0)
                GameDrives.sayRefusal("look", name, "busy")
            return
        }
        send()
    }
    function send() {
        step = "busy"
        goButton.forceActiveFocus()
        asked = action === "remove" ? GameDrives.remove(target, driveName) : GameDrives.add(target, driveName, "add", true)
        if (asked === 0)                    // somebody else's is on its way for this drive
            refuse("busy")
    }
    Connections {
        target: GameDrives
        function onAnswered(token, status) {
            if (token !== card.asked)
                return
            card.asked = 0
            if (status === "ok")
                card.close()
            else
                card.refuse(status)
        }
    }
    function refuse(status) {
        const refusal = action === "remove" ? GameDriveText.removeRefusal(status) : GameDriveText.addRefusal(status)
        refusalText = refusal.text
        mayRetry = refusal.retry
        step = "refused"
        Sfx.error()
        safeButton.forceActiveFocus()
    }
    Connections {
        target: Storage
        // "busy": the answer of the call says it.
        function onVolumeGone(id) {
            if (!card.shown || card.busy || card.action === "remove" || id !== card.target)
                return
            pad.close()
            if (card.action === "look") {
                GameDrives.sayRefusal("look", card.driveName, "not-found")
                card.close()
            } else {
                card.refuse("not-found")
            }
        }
    }

    // ---- geometry (pixels): content 900 u, capped by the screen; the band is DialogCard's ----
    readonly property real contentWidth: Math.max(240 * u, Math.min(900 * u, width - 2 * paddingX - 2 * Theme.spaceXl * u))
    readonly property bool stacked: goOffered && safeButton.naturalWidth + Theme.spaceM * u + goButton.naturalWidth > contentWidth

    modal: true
    panel.objectName: "gameDrivePanel"
    column.objectName: "gameDriveCard"
    column.width: card.contentWidth
    cardShown: card.step !== "pin"
    compact: Theme.uiScale >= 2
    fitAboveHints: true

    component Line: Text {
        width: parent ? parent.width : 0
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.Wrap
        textFormat: Text.PlainText              // a drive's label, an app's name
        color: Theme.text
        font.pixelSize: Theme.typeBody * card.u
    }

    Line {
        objectName: "gameDriveTitle"
        text: card.words.title.arg(card.shownName)
        font.pixelSize: (card.compact ? card.compactTitle : Theme.typeTitle) * card.u
        font.weight: Theme.weightDemiBold
        Accessible.role: Accessible.StaticText
        Accessible.name: text
    }
    Line {
        objectName: "gameDriveFacts"
        visible: text !== ""
        text: card.refused ? card.refusalText : card.words.facts
    }
    Line {
        objectName: "gameDriveBody"
        visible: !card.refused
        text: card.words.body
        color: Theme.textDim
    }
    Line {
        objectName: "gameDriveAsker"
        visible: card.appName !== ""
        text: qsTr("Asked by %1.").arg(card.appName)
        color: Theme.textDim
        font.pixelSize: Theme.typeCaption * card.u
    }

    Grid {
        objectName: "gameDriveButtons"
        anchors.horizontalCenter: parent.horizontalCenter
        columns: card.stacked ? 1 : 2
        columnSpacing: Theme.spaceM * card.u
        rowSpacing: Theme.spaceS * card.u

        DialogButton {
            id: safeButton
            objectName: "gameDriveCancel"
            u: card.u
            fixedWidth: true
            width: card.stacked ? card.contentWidth : implicitWidth
            dimmed: card.busy
            text: card.refused ? qsTr("Close") : qsTr("Cancel")
            onActivated: card.leave()
        }
        DialogButton {
            id: goButton
            objectName: "gameDriveGo"
            visible: card.goOffered
            u: card.u
            maxWidth: card.contentWidth - safeButton.naturalWidth - Theme.spaceM * card.u
            width: card.stacked ? card.contentWidth : implicitWidth
            kind: card.refused ? "neutral" : card.words.kind
            dimmed: card.busy
            text: card.refused ? qsTr("Try again") : card.busy ? card.words.working : card.words.go
            // An admin's word was given for this card already.
            onActivated: card.refused ? card.send() : card.go()
        }
    }

    above: PinPad {
        id: pad
        objectName: "gameDrivePinPad"
        anchors.fill: parent
        u: card.u
        onVerified: card.approved()
        onCancelled: card.close()               // Back on the PIN pad cancels everything
    }

    function focusOn(to, sideways) {
        if (sideways === stacked || busy || !goOffered || to.activeFocus)
            return
        Sfx.navigate()
        to.forceActiveFocus()
    }
    Keys.onPressed: event => {
        if (BackKey.isBackOrBackspace(event.key))
            ControlState.once(event, card.leave)
        else if (event.key === Qt.Key_Right || event.key === Qt.Key_Down)
            card.focusOn(goButton, event.key === Qt.Key_Right)
        else if (event.key === Qt.Key_Left || event.key === Qt.Key_Up)
            card.focusOn(safeButton, event.key === Qt.Key_Left)
    }
}
