import QtQuick
import QtTest
import RuyaShell

// Fixture for the WindowGuard (RUY-2070): a binding loop in a test whose init() asked the guard must fail that test. It is
// a red-by-design check, so a normal run skips it. To see the failure ("Received a warning that resulted in a failure"):
//   $env:RUYA_ACTIVATION_FIXTURE = "1"; .\scripts\dev.ps1 qml tst_binding_loop_fixture
Item {
    width: 400
    height: 300

    Component {
        id: looping
        Item {
            width: height + 1
            height: width + 1
        }
    }

    TestCase {
        name: "BindingLoopFixture"
        when: windowShown

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
        }

        function test_a_binding_loop_fails_the_test() {
            if (!windowGuard.fixtureEnabled)
                skip("fixture: set RUYA_ACTIVATION_FIXTURE=1 to run it (it fails by design)")
            verify(createTemporaryObject(looping, this.parent) !== null)
        }
    }
}
