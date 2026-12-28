import QtQuick
import RuyaShell

// The one rule of every screen that reads a pad's live test stream (Input1.StartTest / StopTest, 06 §4.4):
// ButtonTestPage, StickPage and RemapCapture. The test runs while `padId` is set and the screen is not
// `covered`: under the Hub, a dialog or another page it stops, so nothing behind them reads the pad, and it
// starts again on return. The service runs one only in "shell" and "overlay" (a game held behind Home,
// RUY-611); one it ended with "route" starts again when such a route is back, and so does one a restarted
// service lost. `padId: ""` stops it.
QtObject {
    id: stream

    property string padId: ""
    property bool holdLeftStick: false
    property bool covered: false

    // The pad a test was asked for and not ended since ("" none).
    property string testedId: ""

    signal input(string input, int value, string source)
    // StartTest answered neither "ok" nor "busy".
    signal refused()
    // The service ended it: "idle" | "route" | "gone" | "caller" (our own StopTest is not told).
    signal ended(string reason)

    readonly property bool testRoute: Input.route === "shell" || Input.route === "overlay"

    function sync() {
        const wanted = covered ? "" : padId
        if (testedId !== "" && testedId !== wanted) {
            Input.stopTest(testedId)
            testedId = ""
        }
        if (testedId === "" && wanted !== "" && testRoute) {
            testedId = wanted
            Input.startTest(wanted, holdLeftStick)
        }
    }

    onPadIdChanged: sync()
    onCoveredChanged: sync()
    Component.onCompleted: sync()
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
            if (deviceId !== stream.testedId || status === "ok" || status === "busy")
                return
            stream.testedId = ""
            stream.refused()
        }
        function onTestEnded(deviceId, reason) {
            // "stopped" answers our own StopTest, maybe after the next StartTest went out.
            if (deviceId !== stream.testedId || reason === "stopped")
                return
            stream.testedId = ""
            if (reason === "route")
                Qt.callLater(stream.sync)       // the route that ended it may be over already
            stream.ended(reason)
        }
        // Later: the facade announces the route before it sends SetRoute.
        function onRouteChanged() { Qt.callLater(stream.sync) }
        function onServiceOwnedChanged() {
            if (!Input.serviceOwned)
                return
            stream.testedId = ""                // a restarted service has no test
            Qt.callLater(stream.sync)
        }
    }
}
