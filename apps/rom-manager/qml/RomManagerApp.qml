import QtQuick
import RuyaKit
import RuyaPlatform

// The ROM Manager's UI (org.ruyaos.RomManager, 04 §5.6), one FocusScope that RomManagerWindow and the tests
// host. RM-0a (RUY-1408) is the harness only: a plain Theme.background ground (lead-73: the shell's Backdrop
// is not in the kit, and the console hides its L0 while an app is in front, 04 L0) and the app's lifecycle.
// The frame (tabs, pages, states) is RM-0b (RUY-1569).
FocusScope {
    id: root
    objectName: "romManager"

    // The app's name in the UI language: the window's title.
    readonly property string appName: qsTr("ROM Manager")

    Rectangle {
        anchors.fill: parent
        color: Theme.background
    }

    // Lifecycle (ADR-015 A3.1): register at start, so the console's events (and RomsManage's signals, which
    // reach only a registered connection) come to this instance; answer Stopping once the app's data is on
    // disk. The app keeps no data of its own yet, so it answers at once.
    Connections {
        target: Lifecycle

        function onRegisterInstanceFinished(call, status) {
            if (status !== "ok")
                console.warn("rom-manager: Lifecycle.Register answered", status)
        }

        function onStopping(deadlineMs) {
            Lifecycle.saveDone()
        }
    }

    Component.onCompleted: Lifecycle.registerInstance()
}
