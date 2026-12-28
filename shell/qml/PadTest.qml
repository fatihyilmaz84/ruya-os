import QtQuick
import RuyaShell

// The one rule of every screen that reads a pad's live test stream (Input1.StartTest / StopTest, 06 §4.4):
// ButtonTestPage, StickPage and RemapCapture. The test runs while `padId` is set and the screen is not
// `covered`: under the Hub, a dialog, another page or the screen saver it stops, so nothing behind them reads
// the pad, and it starts again on return. The service runs one only in "shell" and "overlay" (a game held
// behind Home, RUY-611); one it ended with "route" starts again when such a route is back, and so does one a
// restarted service lost. `padId: ""` stops it. A stop is at once; a start waits for the end of the event, so
// a screen whose `covered` settles while it opens asks once.
QtObject {
    id: stream

    property string padId: ""
    property bool holdLeftStick: false
    property bool covered: false

    // The pad a test was asked for and not ended since ("" none).
    property string testedId: ""
    // A refusal is said once until a start succeeds: a changed pad list asks again.
    property bool toldRefused: false

    signal input(string input, int value, string source)
    // StartTest did not answer "ok". "busy" is another client's test: nothing of it comes here.
    signal refused()
    // No test runs any more: what it showed live is stale.
    signal interrupted()
    // The service ended it: "idle" | "route" | "gone" | "caller" (our own StopTest is not told).
    signal ended(string reason)

    readonly property bool testRoute: Input.route === "shell" || Input.route === "overlay"

    readonly property string wanted: covered || IdleClock.covered ? "" : padId

    function forget() {
        testedId = ""
        interrupted()
    }
    function sync() {
        if (testedId === "" && wanted !== "" && testRoute && Input.serviceOwned) {
            testedId = wanted
            Input.startTest(wanted, holdLeftStick)
        }
    }

    onWantedChanged: {
        if (testedId !== "" && testedId !== wanted) {
            Input.stopTest(testedId)
            forget()
        }
        Qt.callLater(stream.sync)
    }
    Component.onCompleted: Qt.callLater(stream.sync)
    Component.onDestruction: {
        if (testedId !== "")
            Input.stopTest(testedId)
    }

    property Connections service: Connections {
        target: Input
        function onTestInput(deviceId, input, value, source) {
            if (deviceId === stream.testedId)
                stream.input(input, value, source)
        }
        function onTestStartFinished(deviceId, status) {
            if (deviceId !== stream.testedId)
                return
            if (status === "ok") {
                stream.toldRefused = false
                return
            }
            stream.forget()
            // A pad that went has its own toast, and a route that changed starts the test again when it is back.
            if (status !== "unknown-device" && status !== "not-allowed" && !stream.toldRefused) {
                stream.toldRefused = true
                Notifications.show(qsTr("Controllers can't be read right now"), "error")
            }
            stream.refused()
        }
        function onTestEnded(deviceId, reason) {
            // "stopped" answers our own StopTest, maybe after the next StartTest went out.
            if (deviceId !== stream.testedId || reason === "stopped")
                return
            stream.forget()
            if (reason === "route")
                Qt.callLater(stream.sync)       // the route that ended it may be over already
            stream.ended(reason)
        }
        // Later: the facade announces the route before it sends SetRoute.
        function onRouteChanged() { Qt.callLater(stream.sync) }
        // A pad that went and was back before the list was read: the service ended its test ("gone").
        function onDevicesChanged() { Qt.callLater(stream.sync) }
        function onServiceOwnedChanged() {
            stream.forget()                     // a service that left or is new has no test
            Qt.callLater(stream.sync)
        }
    }
}
