import QtQuick

// Takes the mouse and touch from what lies below a layer of the shell's (02 §1.4b, RUY-2171): clicks, the wheel, mouse motion
// and every finger. A game under it gets none of them. Switch it with `visible`, never with `enabled`: a MouseArea with
// `hoverEnabled` under a disabled parent still takes the mouse's motion.
Item {
    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.AllButtons
        hoverEnabled: true                  // without it a mouse move goes to the item below
        onWheel: wheel => { wheel.accepted = true }
    }
    // A MouseArea takes one touch point only.
    MultiPointTouchArea {
        anchors.fill: parent
        mouseEnabled: false
    }
}
