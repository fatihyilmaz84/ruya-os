import QtQuick
import RuyaKit

// The ROM Manager's window (RUY-1408): fullscreen on the console, a window with --windowed (development).
// It only hosts RomManagerApp, the whole UI as one FocusScope, so the tests host the UI in their own window.
Window {
    id: window

    property bool windowed: false

    width: 1920
    height: 1080
    visibility: windowed ? Window.Windowed : Window.FullScreen   // implies visible; don't also set `visible`
    color: Theme.background
    title: app.appName

    RomManagerApp {
        id: app
        anchors.fill: parent
        focus: true
    }
}
