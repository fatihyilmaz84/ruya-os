import QtQuick
import QtTest
import RuyaShell

// The emergency pad reader (RUY-410, 06 section 8): when org.ruyaos.Input1 has had no owner for 3 s
// the shell reads the physical pads itself and sends the navigation keys of ruya-inputd's Phase 0
// table, until the name has an owner again. Two layers here: EmergencyReader (the 3 s rule, several
// pads, a vanished pad; the watcher is faked by setting serviceOwned, the pads by mockPadEvent and
// mockPadGone) and the Shell (the keys reach the focused page and never an app). The pad table
// (PadMapper) and the device source (PadDevices) are the kit's private pad library since RUY-1784:
// their tests are shell/kit/tests/tst_kitpads.cpp.
Item {
    id: host
    width: 1280
    height: 720

    // The kernel's numbers the reader's mapper reads.
    readonly property int evKey: 1
    readonly property int evAbs: 3
    readonly property int absX: 0x00
    readonly property int hatX: 0x10
    readonly property int hatY: 0x11
    readonly property int btnSouth: 0x130
    readonly property int btnEast: 0x131
    readonly property int btnStart: 0x13b
    readonly property int btnMode: 0x13c
    readonly property int dpadUp: 0x220

    // The type's own defaults.
    Component { id: plainReader; EmergencyReader { } }

    // A reader that logs its keys as "Up+" / "Up-" (a Qt key name is not needed: the code is enough).
    Component {
        id: readerComponent
        EmergencyReader {
            property var log: []
            readDevices: false
            graceMs: 40
            onKey: (key, pressed) => log = log.concat([key + (pressed ? "+" : "-")])
        }
    }

    // The same, logging to the host, which outlives it.
    property var observed: []
    Component {
        id: observedReaderComponent
        EmergencyReader {
            readDevices: false
            graceMs: 40
            onKey: (key, pressed) => host.observed = host.observed.concat([key + (pressed ? "+" : "-")])
        }
    }

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    // A window of an app that takes every key, like a game, and remembers them.
    Component {
        id: appComponent
        Item {
            objectName: "standInApp"
            property string appId: "org.example.Racer"
            property var seen: []
            Keys.onPressed: event => { seen = seen.concat([event.key]); event.accepted = true }
        }
    }

    SignalSpy { id: launchedSpy; target: Session; signalName: "launchFinished" }

    TestCase {
        id: tc
        name: "InputEmergency"
        when: windowShown

        property Shell shell: null
        // A QtObject property reads null once its object is deleted (a var keeps the wrapper).
        property QtObject subject: null

        function find(name) { return findChild(tc.shell, name) }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            Input.mockNameOwned(true)
            launchedSpy.clear()
        }

        function cleanup() {
            Input.mockNameOwned(true)
        }

        // ---- EmergencyReader teardown (a use-after-free once, review of round 1) ------------------

        // A smoke test of the reader's teardown with a key held: QML drops its own connections when an
        // object is destroyed, so it cannot observe a signal from the destructor (the device source's
        // silence is observed in tst_kitpads).
        function test_destroying_an_active_reader_with_a_key_held_is_clean() {
            host.observed = []
            let r = createTemporaryObject(observedReaderComponent, host)
            verify(r)
            r.serviceOwned = false
            tryCompare(r, "active", true)
            r.mockPadEvent(1, evAbs, hatY, 1)
            compare(host.observed, [Qt.Key_Down + "+"])
            tc.subject = r
            r.destroy()
            tryVerify(() => tc.subject === null, 2000, "the object is deleted")
            compare(host.observed, [Qt.Key_Down + "+"], "no release was sent by the time it is gone")
        }

        // ---- EmergencyReader: the 3 s rule, several pads ----------------------------------------

        function reader() {
            const r = createTemporaryObject(readerComponent, host)
            verify(r)
            return r
        }

        function test_the_grace_is_three_seconds_and_the_service_starts_present() {
            const plain = createTemporaryObject(plainReader, host)
            verify(plain)
            compare(plain.graceMs, 3000, "3 s without an owner (06 section 8)")
            compare(plain.serviceOwned, true, "the service is assumed present until the bus says otherwise")
            compare(plain.active, false)
            compare(plain.readDevices, true, "the real pads are read unless the mock services run")
        }

        function test_a_name_that_returns_within_the_grace_never_starts_it() {
            const r = reader()
            r.graceMs = 300
            r.serviceOwned = false
            wait(100)
            compare(r.active, false, "still inside the grace")
            r.serviceOwned = true                          // ruya-inputd restarted within the grace
            wait(400)
            compare(r.active, false, "the timer was stopped by the name coming back")
            compare(r.log, [])
        }

        function test_without_an_owner_the_reader_turns_on_after_the_grace_and_off_when_it_returns() {
            const r = reader()
            r.mockPadEvent(1, evKey, btnSouth, 1)
            compare(r.log, [], "inactive: a pad event is ignored")
            r.serviceOwned = false
            compare(r.active, false, "not at once")
            tryCompare(r, "active", true)
            r.mockPadEvent(1, evKey, btnSouth, 1)
            compare(r.log, [Qt.Key_Return + "+"])
            r.mockPadEvent(1, evKey, btnSouth, 0)
            compare(r.log, [Qt.Key_Return + "+", Qt.Key_Return + "-"])
            r.mockPadEvent(1, evAbs, hatY, 1)             // held when the service comes back
            r.log = []
            r.serviceOwned = true
            compare(r.active, false, "off at once")
            compare(r.log, [Qt.Key_Down + "-"], "going off releases what a pad held")
            r.mockPadEvent(1, evKey, btnSouth, 1)
            compare(r.log, [Qt.Key_Down + "-"], "and nothing more is read")
            compare(r.padCount, 0)
        }

        function test_two_pads_share_a_key_and_a_vanished_pad_releases_only_its_own() {
            const r = reader()
            r.serviceOwned = false
            tryCompare(r, "active", true)
            r.mockPadEvent(1, evAbs, hatY, 1)
            r.mockPadEvent(2, evAbs, hatY, 1)
            compare(r.log, [Qt.Key_Down + "+"], "down once, for the first pad")
            r.mockPadGone(1)
            compare(r.log, [Qt.Key_Down + "+"], "the other pad still holds it")
            compare(r.padCount, 1)
            r.mockPadGone(2)
            compare(r.log, [Qt.Key_Down + "+", Qt.Key_Down + "-"], "up with the last pad")
            compare(r.padCount, 0)
            r.mockPadGone(2)
            compare(r.log.length, 2, "a pad that is not there releases nothing")
        }

        function test_each_pad_has_its_own_stick_range() {
            const r = reader()
            r.serviceOwned = false
            tryCompare(r, "active", true)
            r.mockPadRange(7, absX, 0, 255)
            r.mockPadEvent(7, evAbs, absX, 210)
            compare(r.log, [Qt.Key_Right + "+"])
            r.mockPadEvent(8, evAbs, absX, 210)           // another pad, the default range: 0.6 not reached
            compare(r.log, [Qt.Key_Right + "+"])
        }

        function test_the_same_state_again_changes_nothing() {
            const r = reader()
            r.serviceOwned = false
            r.serviceOwned = false
            tryCompare(r, "active", true)
            r.serviceOwned = false
            compare(r.active, true)
            r.serviceOwned = true
            r.serviceOwned = true
            compare(r.active, false)
        }

        // ---- Shell: the keys reach the shell's pages, never an app ------------------------------

        function start() {
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            tryVerify(() => find("profileList").activeFocus, 2000, "picker has focus on start")
            find("emergencyReader").graceMs = 40
        }

        function goneAndOn() {
            Input.mockNameOwned(false)
            tryCompare(find("emergencyReader"), "active", true)
        }

        function pad(code, value, type) {
            find("emergencyReader").mockPadEvent(1, type === undefined ? evKey : type, code, value)
        }

        function test_the_pad_navigates_the_picker_and_signs_in_when_the_service_is_gone() {
            start()
            const list = find("profileList")
            for (let i = 0; i < 3; ++i)
                keyClick(Qt.Key_Left)
            compare(list.currentIndex, 0)

            // With the service present a pad event goes nowhere.
            pad(hatX, 1, evAbs)
            pad(hatX, 0, evAbs)
            compare(list.currentIndex, 0, "the reader is off while the service is there")

            goneAndOn()
            pad(hatX, 1, evAbs)                            // D-pad right
            pad(hatX, 0, evAbs)
            tryCompare(list, "currentIndex", 1)
            verify(list.activeFocus, "the picker keeps the focus")
            pad(btnSouth, 1)                               // A on Ada (no PIN)
            pad(btnSouth, 0)
            tryCompare(Profiles, "activeProfile", "p2")
            tryVerify(() => find("homePlay").activeFocus, 2000, "Home after sign-in with the pad alone")

            Input.mockNameOwned(true)
            tryCompare(find("emergencyReader"), "active", false)
            pad(hatX, -1, evAbs)
            pad(hatX, 0, evAbs)
            verify(find("homePlay").activeFocus, "the service is back: the reader is off again")
        }

        function test_the_pad_never_feeds_an_app_but_the_guide_still_opens_the_hub() {
            start()
            for (let i = 0; i < 3; ++i)
                keyClick(Qt.Key_Left)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(Profiles, "activeProfile", "p2")
            tryVerify(() => find("homePlay").activeFocus, 2000, "Home")
            tryVerify(() => Library.items.length === 10)
            keyClick(Qt.Key_Return)                        // Play
            tryCompare(launchedSpy, "count", 1)
            tryVerify(() => Session.running.length === 1)
            const app = createTemporaryObject(appComponent, host)
            verify(app)
            tc.shell.addApp(app, "p2")
            tryVerify(() => app.activeFocus, 2000, "the app takes the focus")

            goneAndOn()
            for (const code of [btnSouth, btnEast, btnStart, dpadUp])
                { pad(code, 1); pad(code, 0) }
            pad(hatX, 1, evAbs)
            pad(hatX, 0, evAbs)
            compare(app.seen, [], "no key of the emergency reader reaches the app")
            verify(app.activeFocus, "the app keeps the focus")

            pad(btnMode, 1)                                // Guide
            pad(btnMode, 0)
            tryVerify(() => find("systemActions").activeFocus, 2000, "the Guide key opens the Hub over the app")
            compare(app.seen, [], "and the app did not see it")
            pad(btnEast, 1)                                // B closes the Hub
            pad(btnEast, 0)
            tryVerify(() => app.activeFocus, 2000, "back to the app")
            compare(app.seen, [], "the app saw nothing at all")
        }
    }
}
