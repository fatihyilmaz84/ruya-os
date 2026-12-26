pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The card of GameDriveAway's question, in the Shell's modal layer (02 §1.12, 04 §5.18, RUY-2297): "“Lanternfall” is open" before an
// eject, "SANDISK was unplugged" over the game that plays from it. The Shell reads it as it reads the ROM door's cards: it holds the
// pads of the app in front, its hints are the bar's, and under the Hub or another dialog it waits (`canShow`) and comes back.
//
//   canShow          the Shell's rule: nothing else is over what is in front
//   titleOf(appId)   an app's name (function)
//   shown, modalHints, focusCard()   as RomDoorHost's
//   released(target) the card went away; `target` had the focus before it
Item {
    id: host

    property real u: 1
    property bool canShow: false
    property var titleOf: null
    signal released(Item target)

    readonly property var question: GameDriveAway.question?.id === answered ? null : GameDriveAway.question
    readonly property bool shown: question !== null && canShow
    readonly property GameDriveCard card: loader.item as GameDriveCard
    readonly property var modalHints: shown && card ? card.modalHints : []

    property int openFor: 0                 // the question the card is about, 0 for none
    property int answered: 0                // the last one the player answered: its card is not up any more when the focus goes back
    property Item returnTo: null

    visible: shown || (card !== null && card.opacity > 0)       // counted by Shell.modalShown, its fade-out too

    onQuestionChanged: sync()
    onShownChanged: sync()
    Component.onCompleted: sync()

    function sync() {
        const id = question?.id ?? 0
        if (openFor !== 0 && openFor !== id) {      // what it asked is over
            openFor = 0
            card.close()
            release()
        }
        if (id === 0)
            return
        loader.active = true
        const was = card.shown
        if (shown && !was && returnTo === null)
            returnTo = Window.activeFocusItem
        card.held = !shown
        if (openFor === 0) {
            openFor = id
            const about = question.about
            card.openLeave(Object.assign({}, about, { app: about.app ? (titleOf ? titleOf(about.app) : about.app) : "" }))
            card.returnTo = null                    // `released` gives the focus back
        } else if (shown && !was) {
            card.present()
        } else if (!shown && was) {
            released(null)
        }
    }
    function release() {
        const target = returnTo
        returnTo = null
        released(target)
    }
    function focusCard() {
        if (shown && card && !card.activeFocus)
            card.present()
    }
    function closed() {
        if (openFor === 0)
            return
        const id = openFor
        openFor = 0
        answered = id
        release()                                   // before the answer: closing a game takes the focus from there
        GameDriveAway.answer(id, card.outcome.status === "ok")
    }

    Loader {
        id: loader
        anchors.fill: parent
        active: false
        sourceComponent: GameDriveCard {
            objectName: "driveLeaveCard"
            u: host.u
            onClosed: host.closed()
        }
    }
}
