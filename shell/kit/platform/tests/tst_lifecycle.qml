import QtQuick
import QtTest
import RuyaPlatform

// RuyaPlatform's Lifecycle on its mock backend, as an app's offscreen test uses it (RUY-1407): the mock
// answers as ruya-platform does (services/ruya-platform/src/lifecycle.rs), the test plays the console
// (mockFire, mockFail). Each reply carries the call number its method returned.
TestCase {
    id: root
    name: "Lifecycle"

    SignalSpy {
        id: backgroundSpy
        target: Lifecycle
        signalName: "background"
    }
    SignalSpy {
        id: resumeSpy
        target: Lifecycle
        signalName: "resume"
    }
    SignalSpy {
        id: stoppingSpy
        target: Lifecycle
        signalName: "stopping"
    }

    // Calls Lifecycle.<method>() and waits for its own <method>Finished: [call, status].
    function ask(method) {
        let reply = null
        let call = -1
        const done = function() {
            if (arguments[0] === call)
                reply = Array.prototype.slice.call(arguments)
        }
        Lifecycle[method + "Finished"].connect(done)
        call = Lifecycle[method]()
        tryVerify(() => reply !== null, 2000, method + " answered")
        Lifecycle[method + "Finished"].disconnect(done)
        compare(reply[0], call)
        return reply
    }

    function init() {
        Lifecycle.mockReset()
        backgroundSpy.clear()
        resumeSpy.clear()
        stoppingSpy.clear()
    }

    function test_the_mock_is_selected() {
        verify(Lifecycle.mock, "RUYA_SERVICES=mock selects the mock backend")
    }

    function test_each_reply_carries_its_call_number() {
        let replies = []
        const done = (call, status) => replies.push([call, status])
        Lifecycle.registerInstanceFinished.connect(done)
        const first = Lifecycle.registerInstance()
        const second = Lifecycle.registerInstance()
        verify(first !== second, "two calls, two numbers")
        tryVerify(() => replies.length === 2, 2000, "both answered")
        Lifecycle.registerInstanceFinished.disconnect(done)
        compare(replies[0][0], first)
        compare(replies[1][0], second)
        compare(replies[1][1], "ok", "Register again is ok")
    }

    // A signal arrives, and only at a registered connection.
    function test_signals_reach_only_a_registered_connection() {
        verify(Lifecycle.mockFire("resume", 1500))
        compare(ask("registerInstance")[1], "ok")
        verify(Lifecycle.mockFire("resume", 2500))
        tryCompare(resumeSpy, "count", 1)
        compare(resumeSpy.signalArguments[0][0], 2500, "the Resume sent before Register never arrives")
        verify(Lifecycle.mockFire("background"))
        tryCompare(backgroundSpy, "count", 1)
        verify(Lifecycle.mockFire("stopping", 5000))
        tryCompare(stoppingSpy, "count", 1)
        compare(stoppingSpy.signalArguments[0][0], 5000)
    }

    // SaveDone is valid once per Stopping (Platform1.xml :143-147).
    function test_save_done_answers_as_the_service() {
        compare(ask("saveDone")[1], "not-registered", "no Register: not-registered")
        compare(ask("registerInstance")[1], "ok")
        compare(ask("saveDone")[1], "not-allowed", "no Stopping before it: not-allowed")
        verify(Lifecycle.mockFire("stopping", 5000))
        tryCompare(stoppingSpy, "count", 1)
        compare(ask("saveDone")[1], "ok")
        compare(ask("saveDone")[1], "not-allowed", "once per Stopping")
    }

    // An error status reaches the app as the XML's word, unchanged; a refused Register registers nothing.
    function test_an_error_status_passes_unchanged() {
        Lifecycle.mockFail("Register", "not-allowed")
        compare(ask("registerInstance")[1], "not-allowed")
        Lifecycle.mockFail("Register", "rate-limited")
        compare(ask("registerInstance")[1], "rate-limited")
        verify(Lifecycle.mockFire("background"))
        Lifecycle.mockFail("Register", "")
        compare(ask("registerInstance")[1], "ok")
        verify(Lifecycle.mockFire("resume", 0))
        tryCompare(resumeSpy, "count", 1)
        compare(backgroundSpy.count, 0, "the Background fired while Register was refused never arrives")
    }

    function test_an_unknown_event_is_refused() {
        ignoreWarning(/mockFire: no Lifecycle event "pause"/)
        verify(!Lifecycle.mockFire("pause"))
    }
}
