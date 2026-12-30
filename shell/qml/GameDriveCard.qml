pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The one card about games on drives (04 §5.18 "Cards", 02 §1.12, RUY-2296): "Use SANDISK for games?", "Stop
// using SANDISK for games?" and "Move 120 games to SANDISK?". Settings > Storage opens the first two; an app's request (RUY-2290,
// ManageDrive) gets the same card over that app, with
// "Asked by <app>." (`appName`), which is why it is a RomDoorDialog. In order: the title, the facts, what happens, who asks,
// then the safe button (first, focused; Back is that button) and the one that acts. An action is one entry of `words`.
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
//   openLeave(about)       a drive that leaves (GameDriveAway, whose card this is): `about` is GameDriveText.leaveWords' map. The
//                          answer changes no library, so it needs no PIN and calls nothing: the card closes, `outcome` "ok" for
//                          its second button
//                          The card of a pull comes unasked over live play: for `graceMs` after each time it is shown A, B and the
//                          directions do nothing (`acceptReady`)
//   openMove(filter, move) `move` is GameDriveText.moveWords' map; with nothing to act on it (no room, a game is open) there is
//                          Cancel alone
//   again(move), recount(games)  other numbers for the question that is up. When the card says something else by them, the focus is
//                          back on Cancel
//   counting               its owner reads the numbers again. A confirmation then waits for them (`waiting`), and is sent only when they
//                          are the ones the player confirmed; else the question is asked again
//   moveStopped(status)    "in-use" or "no-space": the answer of a move whose numbers were right when it was asked. The card stays "busy"
//                          until its owner says again(move)
//   held                   it is hidden and stays as it is (an app's card under the Hub)
//   mayAct                 asked at the confirmation and at Try again: false, and nothing is called (its owner closes the card)
//   refusesHere            false: a refusal closes the card, and its owner words it
//   closed()               for any reason; the focus is back on what had it, when that can still take it
//   outcome                how it ended, { status, job }: "ok", the word of the refusal it closed with, or "cancelled"
RomDoorDialog {
    id: card

    property string action: "add"           // "add" | "remove" | "look" | "move" | "leave"
    property string target: ""              // the volume ("add", "look") or the location ("remove", "move")
    property real asked: 0                  // the token of the call that is on its way for this card, 0 for none
    property string driveName: ""
    property int games: -1
    property string step: "ask"             // "ask" | "pin" | "busy" | "refused"
    property string refusedWith: ""         // the status it was refused with
    property bool counting: false
    property bool waiting: false
    property bool stopped: false            // the service refused the move, and the numbers that say why are read
    property string agreed: ""              // the `numbers` the player confirmed
    property Item returnTo: null
    property bool hadKeys: false            // the card had the focus when it closed (else whoever has it keeps it)
    property bool opened: false
    property bool held: false
    property var mayAct: null
    property bool refusesHere: true
    property var filter: ({})
    property var move: null
    property var about: null
    property var outcome: ({ status: "cancelled", job: "" })

    shown: opened && !held
    onShownChanged: if (shown) grace.restart()

    signal closed()
    signal moveStopped(string status)

    readonly property bool unasked: action === "leave" && about !== null && about.state === "pulled"
    readonly property bool acceptReady: !unasked || !grace.running
    property int graceMs: 1000
    AcceptGuard {
        id: grace
        interval: card.graceMs
    }

    readonly property bool busy: step === "busy"
    readonly property bool refused: step === "refused"
    readonly property bool goOffered: refused ? refusal.retry : words.go !== ""      // not `visible`: that is false while the card fades in

    // What the card says will move, or be removed.
    readonly property string numbers: action === "move" ? JSON.stringify(moveWords) : String(games)

    // ---- the words, per action ----
    readonly property var refusal: action === "remove" ? GameDriveText.removeRefusal(refusedWith) : GameDriveText.addRefusal(refusedWith)
    readonly property string shownName: GameDriveText.driveName(driveName)
    readonly property var words: action === "remove" ? removeWords : action === "move" && move ? moveWords
        : action === "leave" && about ? GameDriveText.leaveWords(about) : addWords
    readonly property var moveWords: Object.assign({ working: qsTr("Move", "Move games to another place"), kind: "neutral" }, move ? GameDriveText.moveWords(move) : {})
    readonly property var removeWords: ({
        title: (refused ? qsTr("%1 is still in use for games") : qsTr("Stop using %1 for games?")).arg(shownName),
        facts: games > 0 ? qsTr("Its %n game(s) leave the library, for every profile.", "", games) : "",
        body: games === 0 ? qsTr("Nothing on the drive changes.")
            : qsTr("The files stay on the drive, and your saves on this console. Use the drive for games again to add them back. Pins, names, matches, apps and controls you chose for these games are lost."),
        go: qsTr("Stop using"),
        working: qsTr("Stop using"),
        kind: "danger"
    })
    readonly property var addWords: ({
        title: (refused ? qsTr("%1 can't be used for games") : qsTr("Use %1 for games?")).arg(shownName),
        facts: qsTr("You can move games to it and play them from it."),
        body: busy ? qsTr("This can take a few minutes. Keep the drive connected.")
            : qsTr("A folder for games is added; nothing else on the drive changes. Games from another RuyaOS console join your library. Keep the drive connected while you play."),
        go: qsTr("Use for games"),
        working: qsTr("Setting up…"),
        kind: "neutral"
    })
    modalHints: busy ? []
        : [{ action: "accept", text: qsTr("Select") }, { action: "back", text: refused ? qsTr("Close") : words.back ?? qsTr("Cancel") }]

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
    function openMove(what, count) {
        filter = what
        move = count
        open("move", count.to, "", -1)
    }
    function openLeave(what) {
        about = what
        open("leave", "", "", -1)
    }
    function again(other) {
        const was = numbers
        move = other
        renumbered(was)
    }
    function recount(count) {
        const was = numbers
        games = count
        renumbered(was)
    }
    function renumbered(was) {
        if (waiting) {
            waiting = false
            send()
        } else if (stopped) {
            ask()
        } else if (step === "ask" && numbers !== was && shown) {
            present()
        }
    }
    function ask() {
        stopped = false
        step = "ask"
        if (shown)
            present()
    }
    function open(what, id, name, count) {
        returnTo = Window.activeFocusItem
        action = what
        target = id
        driveName = name
        games = count
        step = "ask"
        stopped = false
        outcome = { status: "cancelled", job: "" }
        opened = true
        if (what === "look")
            go()
        else if (shown)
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
        if (!opened)
            return
        hadKeys = activeFocus                   // it may end under a notice: then it moves no focus (RUY-2495)
        opened = false
        waiting = false
        release()
        const back = returnTo
        returnTo = null
        if (hadKeys && back && back.visible && back.enabled)
            back.forceActiveFocus()
        closed()
    }
    function release() {
        if (asked !== 0)
            GameDrives.release(asked)
        asked = 0
    }
    Component.onDestruction: release()
    // What was approved on this card was one person's (RUY-2495): a switch or a lost role ends it, so "Try again" never
    // sends on that word for the next one. Not the question about a drive that leaves, which approves nothing, nor a host's
    // card with `mayAct`: that host asks at every send who may, and ends the request itself.
    Connections {
        target: Profiles
        function onPersonChanged() {
            if (card.action !== "leave" && !card.mayAct)
                card.close()
        }
    }

    // The safe button and Back.
    function leave() {
        if (busy)
            return
        Sfx.back()
        close()
    }

    // ---- acting ----
    function go() {
        if (action === "leave") {
            outcome = { status: "ok", job: "" }
            close()
            return
        }
        agreed = numbers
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
    function focusGo() {
        if (shown)                          // not from under the Hub
            goButton.forceActiveFocus()
    }
    function send() {
        if (mayAct && !mayAct())
            return
        if (counting) {
            waiting = true
            step = "ask"
            focusGo()
            return
        }
        if (numbers !== agreed) {
            ask()
            return
        }
        step = "busy"
        focusGo()
        asked = action === "move" ? GameDrives.move(filter, target)
            : action === "remove" ? GameDrives.remove(target, driveName) : GameDrives.add(target, driveName, "add", true)
        if (asked === 0)                    // somebody else's is on its way for this drive
            refuse("busy")
    }
    Connections {
        target: GameDrives
        function onAnswered(token, status, job) {
            if (token === card.asked)
                card.answered(status, job)
        }
    }
    function answered(status, job) {
        asked = 0
        if (action === "move" && (status === "in-use" || status === "no-space")) {
            stopped = true
            moveStopped(status)
        } else if (status === "ok" || !refusesHere || (action === "remove" && status === "not-found")) {     // gone already: done
            outcome = { status: status, job: job }
            close()
        } else {
            refuse(status)
        }
    }
    function refuse(status) {
        outcome = { status: status, job: "" }
        refusedWith = status
        step = "refused"
        if (shown) {
            Sfx.error()
            present()
        }
    }
    Connections {
        target: Storage
        // "busy": the answer of the call says it.
        function onVolumeGone(id) {
            if (!card.opened || card.busy || (card.action !== "add" && card.action !== "look") || id !== card.target)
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
        text: card.words.title
        font.pixelSize: (card.compact ? card.compactTitle : Theme.typeTitle) * card.u
        font.weight: Theme.weightDemiBold
        Accessible.role: Accessible.StaticText
        Accessible.name: text
    }
    Line {
        objectName: "gameDriveFacts"
        visible: text !== ""
        text: card.refused ? card.refusal.text : card.words.facts
    }
    Line {
        objectName: "gameDriveBody"
        visible: !card.refused
        // At the largest size the question to move leaves out how a move works.
        text: card.compact && card.goOffered ? card.words.brief ?? card.words.body : card.words.body
        color: Theme.textDim
    }
    Line {
        objectName: "gameDriveLeft"
        visible: !card.refused && text !== ""
        text: card.words.left ?? ""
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
        columns: card.stacked || !(card.goOffered || card.busy) ? 1 : 2     // an empty column would keep its spacing
        columnSpacing: Theme.spaceM * card.u
        rowSpacing: Theme.spaceS * card.u

        DialogButton {
            id: safeButton
            objectName: "gameDriveCancel"
            u: card.u
            width: card.stacked ? card.contentWidth : implicitWidth
            dimmed: card.busy
            text: card.refused ? qsTr("Close") : card.words.safe ?? qsTr("Cancel")
            Keys.forwardTo: [early]
            onActivated: card.leave()
        }
        DialogButton {
            id: goButton
            objectName: "gameDriveGo"
            visible: card.goOffered || card.busy
            u: card.u
            maxWidth: card.contentWidth - safeButton.naturalWidth - Theme.spaceM * card.u
            width: card.stacked ? card.contentWidth : implicitWidth
            kind: card.refused ? "neutral" : card.words.kind
            dimmed: card.busy || card.waiting
            text: card.refused ? qsTr("Try again") : card.busy ? card.words.working : card.words.go
            Keys.forwardTo: [early]
            // An admin's word was given for this card already.
            onActivated: card.refused ? card.send() : card.go()
        }
    }

    above: [
        PinPad {
            id: pad
            objectName: "gameDrivePinPad"
            anchors.fill: parent
            u: card.u
            onVerified: card.approved()
            onCancelled: card.close()           // Back on the PIN pad cancels everything
        },
        // It has the buttons' keys before they do.
        Item {
            id: early
            Keys.onPressed: event => card.takeEarly(event)
        }
    ]

    // A press that was not made for this card: too early, or the repeat of a key that was down before it came.
    function takeEarly(event) {
        event.accepted = !acceptReady || event.isAutoRepeat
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
