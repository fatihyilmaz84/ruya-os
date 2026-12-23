import QtQuick

// A stand-in surface under the shell: counts what of the mouse and of two fingers gets through to it.
MouseArea {
    id: probe

    property int clicks: 0
    property int moves: 0
    property int fingers: 0
    property int down: 0                // fingers on it now

    width: 1280
    height: 720
    hoverEnabled: true
    onClicked: ++clicks
    onPositionChanged: ++moves

    MultiPointTouchArea {
        anchors.fill: parent
        mouseEnabled: false
        onPressed: points => {
            probe.fingers += points.length
            probe.down += points.length
        }
        onReleased: points => probe.down -= points.length
        onCanceled: points => probe.down -= points.length
    }

    // One click, two mouse moves and two fingers together on `target`, right of the Hub's panel: what arrived here,
    // as "clicks moves fingers". `test` is the calling TestCase.
    function poke(test, target) {
        clicks = 0
        test.mouseClick(target, 900, 300)
        moves = 0
        test.mouseMove(target, 920, 320)
        test.mouseMove(target, 940, 340)
        fingers = 0
        const touch = test.touchEvent(target)
        touch.press(0, target, 900, 300).commit()
        touch.stationary(0).press(1, target, 1000, 300).commit()
        touch.release(0, target, 900, 300).release(1, target, 1000, 300).commit()
        return clicks + " " + (moves > 0 ? "moves" : "still") + " " + fingers
    }
}
