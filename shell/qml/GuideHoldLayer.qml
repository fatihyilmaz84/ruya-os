import QtQuick
import RuyaShell

// What a held Guide shows (RUY-2171, 02 §1.4b, 04 §5.14): the screen dims a little from the press, and after
// `Theme.holdRingDelayMs` the Hold ring fills where the power card's first row will be. GuideHold has the time, Shell.qml
// says what is under it. While Guide is held it also takes the mouse and touch, as KeyRouter takes the keys. Never focusable.
Item {
    id: layer

    property real u: 1
    property real marginX: 0
    // Guide is held.
    property bool active: false
    // It lies on the screen itself: under the Hub or an Options menu the dim is theirs, there is never a second one.
    property bool dims: true
    property bool ringShown: false
    property real ringProgress: 0
    // The card's rows above its divider: the power actions the console allows.
    property int powerRows: 3

    // The card (04 §5.14): the rows `spaceXs` apart in `spaceS` of padding, and before Switch profile a divider with `spaceXs` on
    // both sides in place of the gap. It is centred on the screen's height.
    readonly property real cardHeight: (2 * Theme.spaceS + (powerRows + 1) * Theme.buttonHeight
                                        + Math.max(0, powerRows - 1) * Theme.spaceXs + 2 * Theme.spaceXs + Theme.hairline) * u

    Rectangle {
        objectName: "guideHoldDim"
        anchors.fill: parent
        color: Theme.menuDim
        opacity: layer.active && layer.dims ? 1 : 0
        visible: opacity > 0
        // On a release it goes as the Hub's own scrim comes, in the same time.
        Behavior on opacity { NumberAnimation { duration: Theme.overlayMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap } }
    }

    MouseArea {
        objectName: "guideHoldCatcher"
        anchors.fill: parent
        enabled: layer.active
        acceptedButtons: Qt.AllButtons
        onWheel: wheel => { wheel.accepted = true }
    }

    HoldRing {
        objectName: "guideHoldRing"
        x: layer.marginX + Theme.spaceS * layer.u
        y: Math.round((layer.height - layer.cardHeight) / 2) + Theme.spaceS * layer.u
        u: layer.u
        glyph: "power_settings_new"
        ground: Theme.panel
        shown: layer.ringShown
        progress: layer.ringProgress
    }
}
