import QtQuick
import QtTest
import RuyaShell

// Fixture for the test runner's binding loop guard (BindingLoops.h, RUY-2070): a loop fails the function that is running, in
// initTestCase() and in a file that never asks `windowGuard` too. It is a red-by-design check, so a normal run skips it. To
// see its two failures ("Binding loop detected"):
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

        function test_a_binding_loop_fails_the_test() {
            if (!windowGuard.fixtureEnabled)
                skip("fixture: set RUYA_ACTIVATION_FIXTURE=1 to run it (it fails by design)")
            verify(createTemporaryObject(looping, this.parent) !== null)
        }
    }

    // On its own: a red initTestCase() ends its TestCase.
    TestCase {
        name: "BindingLoopFixtureInit"
        when: windowShown

        function initTestCase() {
            if (windowGuard.fixtureEnabled)
                createTemporaryObject(looping, this.parent)
        }
        function test_nothing() {}
    }
}
