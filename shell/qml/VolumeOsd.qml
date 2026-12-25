import QtQuick
import RuyaShell

// Volume indicator, bottom centre; beside the Ruya Hub's panel while the Hub is open and there is room (04 §5.11). Appears on
// any volume or mute change and hides by itself `Theme.osdMs` after the last one, over an app and the open Hub too (RUY-2032).
// Display only: never focusable, never takes input.
Item {
    id: osd

    property real u: 1
    property real marginX: 0
    property real marginY: 0
    // The right edge of the Hub's panel while the Hub is open, else 0.
    property real panelRight: 0
    // Decided as it comes up: a Hub that opens or closes meanwhile leaves it where it is until it has gone.
    property bool beside: false
    readonly property real roomBeside: parent.width - marginX - panelRight
    readonly property real middle: beside ? placedAt : parent.width / 2
    property real placedAt: 0
    function place() {
        beside = panelRight > 0 && roomBeside >= width + 2 * Theme.spaceM * u
        placedAt = panelRight + roomBeside / 2
    }

    property bool shown: false

    width: 520 * u
    height: 96 * u
    x: middle - width / 2
    y: parent.height - marginY - height - 30 * u
    opacity: shown ? 1 : 0
    visible: opacity > 0
    Behavior on opacity { NumberAnimation { duration: Theme.focusMs; easing.type: Easing.OutCubic } }

    Connections {
        target: Audio
        function onAdjusted() {
            if (!Audio.muted)
                Sfx.volume()
            if (!osd.visible)
                osd.place()
            osd.shown = true
            hideTimer.restart()
        }
    }
    Timer {
        id: hideTimer
        interval: Theme.osdMs
        onTriggered: osd.shown = false
    }

    Rectangle {
        anchors.fill: parent
        radius: height / 2
        color: Theme.toastBackground
        border.width: Theme.hairlineAt(osd.u)
        border.color: Theme.glassBorder
    }

    Icon {
        id: icon
        objectName: "volumeIcon"
        anchors { left: parent.left; leftMargin: Theme.spaceL * osd.u; verticalCenter: parent.verticalCenter }
        u: osd.u
        name: Audio.muted ? "volume_off" : "volume_up"
        color: Audio.muted ? Theme.toastWarning : Theme.text
    }
    Text {
        id: label
        objectName: "volumeLabel"
        anchors { left: icon.right; leftMargin: Theme.spaceS * osd.u; verticalCenter: parent.verticalCenter }
        visible: Audio.muted
        text: qsTr("Muted")
        color: Theme.toastWarning
        font.pixelSize: Theme.typeBody * osd.u
    }
    Rectangle {
        id: track
        objectName: "volumeTrack"
        anchors { left: Audio.muted ? label.right : icon.right; leftMargin: Theme.spaceM * osd.u; right: value.left; rightMargin: Theme.spaceM * osd.u; verticalCenter: parent.verticalCenter }
        height: 12 * osd.u
        radius: height / 2
        color: Theme.glass
        Rectangle {
            width: parent.width * (Audio.muted ? 0 : Audio.volume) / 100
            height: parent.height
            radius: parent.radius
            color: Theme.text
        }
    }
    Text {
        id: value
        objectName: "volumeValue"
        anchors { right: parent.right; rightMargin: Theme.spaceL * osd.u; verticalCenter: parent.verticalCenter }
        width: 70 * osd.u
        horizontalAlignment: Text.AlignRight
        text: Audio.muted ? "–" : Audio.volume
        color: Theme.text
        font.pixelSize: Theme.typeBody * osd.u
    }
}
