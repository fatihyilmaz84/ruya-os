import QtQuick
import RuyaShell

// What a held Guide shows (RUY-2171, 02 §1.4b, 04 §5.14): the screen dims a little from the press, and after
// `Theme.holdRingDelayMs` the Hold ring fills where the power card's focused row will be. The dim stays under the open card.
// GuideHold has the time, PowerCard the place, Shell.qml says what is under it. It also takes the mouse and touch, as
// KeyRouter and the card take the keys. Never focusable.
Item {
    id: layer

    property real u: 1
    // Where the ring stands: the power card's focused row.
    property real ringX: 0
    property real ringY: 0
    // Guide is held, or the card is open.
    property bool active: false
    // It lies on the screen itself: under the Hub, an Options menu or the question of a power choice the dim is theirs, there is never a second one.
    property bool dims: true
    property bool ringShown: false
    property real ringProgress: 0

    Rectangle {
        objectName: "guideHoldDim"
        anchors.fill: parent
        color: Theme.menuDim
        opacity: layer.active && layer.dims ? 1 : 0
        visible: opacity > 0
        // On a release it goes as the Hub's own scrim comes, in the same time.
        Behavior on opacity { NumberAnimation { duration: Theme.overlayMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap } }
    }

    PointerCatcher {
        objectName: "guideHoldCatcher"
        anchors.fill: parent
        visible: layer.active
    }

    HoldRing {
        objectName: "guideHoldRing"
        x: layer.ringX
        y: layer.ringY
        u: layer.u
        glyph: PowerChoices.icon("poweroff")
        ground: Theme.panel
        shown: layer.ringShown
        progress: layer.ringProgress
    }
}
