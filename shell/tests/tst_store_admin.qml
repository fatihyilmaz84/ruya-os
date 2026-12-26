import QtQuick
import QtTest
import RuyaShell

// An admin installs a high-risk app without a PIN (T-152). Signs in as Player One (p1, PIN 1234).
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    TestCase {
        id: tc
        name: "StoreAdmin"
        when: windowShown

        property Shell shell: null

        function find(name) { return findChild(tc.shell, name) }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            Store.mockReset()
            Profiles.lock()
            Profiles.resetMockForTests("seeded")
            tryVerify(() => Profiles.profiles.length === 3)
            tryCompare(Profiles, "activeProfile", "")
        }

        function test_high_risk_admin_installs_directly() {
            tc.shell = createTemporaryObject(shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            Profiles.switchTo("p1", "1234")
            tryCompare(Profiles, "activeProfile", "p1")
            tryVerify(() => find("homePlay").activeFocus, 2000, "Play takes focus after sign-in")
            tryVerify(() => Store.catalogue.length > 0)
            tc.shell.openPage("appDetail", { appId: "org.example.Stream" })
            tryCompare(tc.shell, "currentPage", "appDetail")
            tryVerify(() => find("detailPrimary") && find("detailPrimary").activeFocus, 2000)
            tryCompare(find("page_appDetail"), "detailsReady", true)
            verify(!find("detailAdminNote").visible)
            keyClick(Qt.Key_Return)
            verify(find("page_appDetail").working, "Install starts at once")
            verify(!find("detailPinPad").shown)
            tryVerify(() => Store.app("org.example.Stream").installed === true)
        }

        // Install or Update pressed before the page shows what it grants. An admin's yes is to what was shown: what needs one
        // takes a second press, and what needs none goes on by itself.
        function test_a_press_before_the_details_data() {
            const again = " again to go on."
            return [{ tag: "high-risk", app: "org.example.Stream", line: "Check what this app can do, then press Install again." },
                    { tag: "an update that adds it", app: "org.example.Chess", line: "Check what this app can do, then press Update again." },
                    { tag: "nobody can read it", app: "org.example.Racer", unread: true,
                      line: "What this app may do can't be read right now. Press Install" + again },
                    { tag: "nobody can read the update", app: "org.example.Editor", unread: true,
                      line: "What this app may do can't be read right now. Press Update" + again },
                    { tag: "harmless", app: "org.example.Racer", line: "" }]
        }
        function test_a_press_before_the_details(data) {
            tc.shell = createTemporaryObject(shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            Profiles.switchTo("p1", "1234")
            tryCompare(Profiles, "activeProfile", "p1")
            tryVerify(() => find("homePlay").activeFocus, 2000, "Play takes focus after sign-in")
            tryVerify(() => Store.catalogue.length > 0)
            Store.mockPermissionsReadable(data.unread !== true)
            tc.shell.openPage("appDetail", { appId: data.app })
            const page = find("page_appDetail"), again = find("detailPressAgain")
            tryVerify(() => find("detailPrimary") && find("detailPrimary").activeFocus && page.detailsReady, 2000)
            page.detailsReady = false                       // the mock answers at once
            keyClick(Qt.Key_Return)
            verify(page.actionPending && !page.working)
            Store.loadApp(data.app)
            tryVerify(() => page.detailsReady && !page.actionPending, 2000)
            compare(page.working, data.line === "", "goes on by itself")
            compare(again.visible, data.line !== "")
            if (data.line !== "") {
                compare(again.text, data.line)
                verify(find("detailPrimary").activeFocus)
                compare(Store.queue.length, 0, "nothing was asked for")
                keyClick(Qt.Key_Return)
                verify(page.working, "the second press is the yes")
                verify(!again.visible)
            }
            verify(!find("detailPinPad").shown)
            tryVerify(() => Store.app(data.app).installed && !Store.app(data.app).updateAvailable, 10000)
        }

        // What nobody could read turns out harmless: nothing is left to say yes to, so the line goes.
        function test_the_line_goes_when_nothing_needs_a_yes() {
            tc.shell = createTemporaryObject(shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            Profiles.switchTo("p1", "1234")
            tryCompare(Profiles, "activeProfile", "p1")
            tryVerify(() => find("homePlay").activeFocus, 2000)
            Store.mockPermissionsReadable(false)
            tc.shell.openPage("appDetail", { appId: "org.example.Racer" })
            const page = find("page_appDetail")
            tryVerify(() => find("detailPrimary") && find("detailPrimary").activeFocus && page.detailsReady, 2000)
            page.detailsReady = false
            keyClick(Qt.Key_Return)
            Store.loadApp("org.example.Racer")
            tryVerify(() => find("detailPressAgain").visible, 2000)
            Store.mockPermissionsReadable(true)
            tryVerify(() => !find("detailPressAgain").visible, 2000)
            verify(!page.working && find("detailPrimary").activeFocus)
        }

        function test_update_adding_high_risk_admin_updates_directly() {
            tc.shell = createTemporaryObject(shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            Profiles.switchTo("p1", "1234")
            tryCompare(Profiles, "activeProfile", "p1")
            tryVerify(() => find("homePlay").activeFocus, 2000, "Play takes focus after sign-in")
            tryVerify(() => Store.catalogue.length > 0)
            tc.shell.openPage("appDetail", { appId: "org.example.Chess" })
            tryCompare(tc.shell, "currentPage", "appDetail")
            tryVerify(() => find("detailPrimary") && find("detailPrimary").activeFocus, 2000)
            tryCompare(find("page_appDetail"), "detailsReady", true)
            compare(find("detailPrimary").text, "Update")
            verify(find("detailUpdateAdds").visible, "the page still says what is new")
            verify(!find("detailAdminNote").visible)
            keyClick(Qt.Key_Return)
            verify(find("page_appDetail").working, "Update starts at once")
            verify(!find("detailPinPad").shown)
            tryVerify(() => Store.app("org.example.Chess").updateAvailable === false)
        }
    }
}
