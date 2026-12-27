import QtQuick
import QtTest
import RuyaShell

// Whose PIN (RUY-2310, 04 "PIN pad"): with two or more admins who have a PIN, approve() and collectAdmin() list them
// first, in the place of the keys. The PIN and its wrong tries are the chosen one's alone; an admin without a PIN is no way
// in; the list and the keys follow the profiles while the pad is open. With one admin the pad opens on the keys as before.
// The four doors that use it are in tst_store_ui, tst_uninstall, tst_storage_games and tst_installusb (Admins.js).
Item {
    id: host
    width: 1920
    height: 1080

    readonly property string longName: "Wilhelmina Alexandra Oosterhuis"       // 31 characters

    Component {
        id: screenComponent
        Rectangle {
            id: screen
            property real uiSize: 1
            readonly property real u: height / 1080 * uiSize
            property alias pad: pinPad
            width: host.width
            height: host.height
            color: Theme.background
            HintBar {
                x: screen.width * Theme.safeArea
                y: screen.height * (1 - Theme.safeArea) - height
                z: 1
                u: screen.u
                hints: pinPad.modalHints
            }
            PinPad { id: pinPad; anchors.fill: parent; u: screen.u }
        }
    }

    TestCase {
        id: tc
        name: "PinPadAdmins"
        when: windowShown

        property PinPad pad: null
        property var screen: null
        SignalSpy { id: verifiedSpy; signalName: "verified" }
        SignalSpy { id: collectedSpy; signalName: "collected" }
        SignalSpy { id: cancelledSpy; signalName: "cancelled" }
        SignalSpy { id: createdSpy; target: Profiles; signalName: "createFinished" }
        SignalSpy { id: answerSpy; target: Profiles; signalName: "verifyAdminFinished" }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.language = "en"
            Profiles.resetMockForTests("seeded")
            tryVerify(() => Profiles.profiles.length === 3 && Profiles.profiles[0].role === "admin"
                            && Profiles.profiles[2].role === "guest" && Profiles.activeProfile === "")
            Profiles.switchTo("p2", "")
            tryCompare(Profiles, "activeProfile", "p2")
            open(1)
        }
        function cleanup() {
            DeviceSettings.language = "en"
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }

        function open(uiSize) {
            tc.screen = createTemporaryObject(screenComponent, host, { uiSize: uiSize })
            tc.pad = tc.screen.pad
            for (const spy of [verifiedSpy, collectedSpy, cancelledSpy]) {
                spy.target = tc.pad
                spy.clear()
            }
        }
        function find(name) { return findChild(tc.pad, name) }
        function row(id) { return find("pinAdmin_" + id) }
        function title() { return find("pinTitle").text }
        function message() { return find("pinMessage").text }
        function rows() {
            const list = find("pinAdmins")
            const out = []
            for (let i = 0; i < list.count; ++i)
                out.push(list.itemAtIndex(i).label)
            return out.join()
        }
        // The next id is p4, p5, ...
        function addAdmin(name, pin) {
            createdSpy.clear()
            Profiles.createProfile("p1", "1234", name, "admin", pin)
            tryCompare(createdSpy, "count", 1)
            compare(createdSpy.signalArguments[0][0], "ok")
        }
        function type(pin) {
            for (const ch of pin)
                keyClick(Qt.Key_0 + Number(ch))
        }
        function enter(pin) {
            type(pin)
            keyClick(Qt.Key_Enter)
        }
        function onList(id) {
            verify(tc.pad.shown && tc.pad.choosing, "the list of admins")
            verify(row(id).activeFocus, "the focus is on " + id)
            verify(!find("pinKeys").visible && !find("pinDots").visible)
        }
        function onKeys() {
            verify(tc.pad.shown && !tc.pad.choosing, "the keys")
            verify(find("pinKeys").activeFocus, "the keys have the focus")
            verify(!find("pinAdmins").visible)
        }

        function test_one_admin_with_a_pin_opens_on_the_keys() {
            Profiles.mockSetRole("p3", "admin")         // Sam has no PIN: no way in, so not a choice
            tryVerify(() => Profiles.profiles[2].role === "admin")
            answerSpy.clear()
            tc.pad.approve()
            onKeys()
            compare(title(), "Enter an admin's PIN")
            wait(0)
            compare(answerSpy.count, 0, "the service is asked nothing before the PIN")
            keyClick(Qt.Key_Escape)
            verify(!tc.pad.shown)
            compare(cancelledSpy.count, 1)
        }

        function test_an_admin_without_a_pin_is_never_a_way_in() {
            Profiles.mockSetRole("p3", "admin")
            Profiles.mockSetRole("p1", "standard")
            tryVerify(() => Profiles.profiles[0].role === "standard" && Profiles.profiles[2].role === "admin")
            tc.pad.approve()
            verify(!tc.pad.shown)
            compare(cancelledSpy.count, 1)
            compare(verifiedSpy.count, 0)
            tryCompare(Notifications.model, "count", 1)
            compare(tc.pad.collectAdmin(), false)
            verify(!tc.pad.shown)
            for (const pin of ["", "1234"]) {
                answerSpy.clear()
                Profiles.verifyAdmin("p3", pin)
                tryCompare(answerSpy, "count", 1)
                compare(answerSpy.signalArguments[0][1], "not-allowed")
            }
        }

        function test_two_admins_are_asked_who_first() {
            addAdmin("Grace", "5678")
            Profiles.mockSetRole("p3", "admin")
            tryVerify(() => Profiles.profiles[2].role === "admin")
            tc.pad.approve()
            onList("p1")
            tryVerify(() => find("pinAdmins").visible, 1000)
            compare(title(), "Whose PIN?")
            compare(rows(), "Player One,Grace", "in the profiles' order, without Sam, who has no PIN")
            verify(Qt.colorEqual(row("p4").swatch, Profiles.profiles[3].avatar))
            compare(tc.pad.modalHints.map(h => h.text).join(), "Select,Back")
            keyClick(Qt.Key_Up)
            onList("p1")                                // no wrap
            keyClick(Qt.Key_Down)
            onList("p4")
            keyClick(Qt.Key_Down)
            onList("p4")
            keyClick(Qt.Key_Return)
            onKeys()
            compare(title(), "Enter Grace's PIN")
            compare(message(), "")
            type("12")
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Escape)
            onKeys()                                    // Back deletes first
            keyClick(Qt.Key_Escape)
            onList("p4")
            compare(cancelledSpy.count, 0)
            keyClick(Qt.Key_Escape)
            verify(!tc.pad.shown)
            compare(cancelledSpy.count, 1)
            compare(verifiedSpy.count, 0)
        }

        function test_each_admin_has_a_pin_and_a_lockout_of_their_own() {
            addAdmin("Grace", "5678")
            tc.pad.approve()
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            enter("1234")                               // the first admin's PIN is not hers
            tryCompare(find("pinMessage"), "text", "Wrong PIN. 4 attempts left.")
            for (let left = 3; left > 0; --left) {
                enter("0000")
                tryVerify(() => message().includes(left + " attempt"), 1000, message())
            }
            enter("0000")
            tryVerify(() => tc.pad.locked)
            keyClick(Qt.Key_Escape)
            onList("p4")
            verify(!tc.pad.locked, "the wait is hers, not the list's")

            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Return)
            onKeys()
            wait(50)                                    // the answer about a lockout is in
            verify(!tc.pad.locked, "the first admin is not locked out")
            enter("0000")
            tryCompare(find("pinMessage"), "text", "Wrong PIN. 4 attempts left.")
            keyClick(Qt.Key_Escape)
            onList("p1")

            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            tryVerify(() => tc.pad.locked, 1000, "her wait shows again")
            verify(message().startsWith("Too many attempts."), message())
            keyClick(Qt.Key_1)
            compare(tc.pad.entered, "")
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Return)
            enter("1234")
            tryCompare(verifiedSpy, "count", 1)
            verify(!tc.pad.shown)
        }

        function test_the_second_admins_pin_approves() {
            addAdmin("Grace", "5678")
            tc.pad.approve()
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            enter("5678")
            tryCompare(verifiedSpy, "count", 1)
            verify(!tc.pad.shown)
            compare(cancelledSpy.count, 0)
        }

        function test_collect_admin_says_whose_pin_it_is() {
            compare(tc.pad.collectAdmin(), true)
            onKeys()
            compare(title(), "Enter an admin's PIN")
            enter("1234")
            compare(Array.from(collectedSpy.signalArguments[0]).join(), "1234,p1")
            addAdmin("Grace", "5678")
            compare(tc.pad.collectAdmin(), true)
            onList("p1")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            enter("5678")
            compare(Array.from(collectedSpy.signalArguments[1]).join(), "5678,p4")
            verify(!tc.pad.shown)
            // Any other PIN is nobody's, also after an admin's.
            tc.pad.collect("Choose a PIN", false)
            enter("1111")
            compare(Array.from(collectedSpy.signalArguments[2]).join(), "1111,")

            // The caller had wrong tries: the pad shows the wait to the next who picks her.
            for (let i = 0; i < 5; ++i)
                Profiles.verifyAdmin("p4", "0000")
            tc.pad.collectAdmin()
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            tryVerify(() => tc.pad.locked)
        }

        function test_the_list_follows_the_profiles() {
            addAdmin("Grace", "5678")
            addAdmin("Lin", "9012")
            tc.pad.approve()
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            onList("p5")
            Profiles.mockSetRole("p4", "standard")
            tryVerify(() => find("pinAdmins").count === 2)
            compare(rows(), "Player One,Lin")
            onList("p5")                                // the same admin, one row up
            Profiles.mockSetRole("p5", "standard")
            tryVerify(() => find("pinAdmins").count === 1)
            onList("p1")
            Profiles.mockSetRole("p1", "standard")
            tryVerify(() => !tc.pad.shown, 1000, "nobody is left who can approve")
            compare(cancelledSpy.count, 1)
            compare(verifiedSpy.count, 0)
            compare(Notifications.model.count, 1)
        }

        function test_the_keys_follow_the_profiles() {
            addAdmin("Grace", "5678")
            tc.pad.approve()
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            type("56")
            Profiles.renameProfile("p4", "5678", "p4", "Hopper")
            tryCompare(find("pinTitle"), "text", "Enter Hopper's PIN")
            compare(tc.pad.entered, "56")
            answerSpy.clear()
            Profiles.mockSetRole("p4", "standard")
            tryVerify(() => tc.pad.choosing, 1000, "who, again: a PIN half typed for her goes to nobody")
            onList("p1")
            compare(rows(), "Player One")
            compare(tc.pad.entered, "")
            keyClick(Qt.Key_Return)
            onKeys()
            compare(title(), "Enter Player One's PIN")
            tryCompare(answerSpy, "count", 1)
            compare(answerSpy.signalArguments[0][0], "p1", "the one who is gone was never verified")
        }

        // The only admin, whose pad opened without a list, is replaced while it is up.
        function test_the_only_admin_is_replaced() {
            addAdmin("Grace", "5678")
            Profiles.mockSetRole("p4", "standard")
            tryVerify(() => Profiles.profiles[3].role === "standard")
            tc.pad.approve()
            onKeys()
            type("12")
            Profiles.mockSetRole("p4", "admin")
            wait(50)
            onKeys()
            compare(tc.pad.entered, "12", "another admin more changes nothing")
            Profiles.mockSetRole("p1", "standard")
            tryVerify(() => tc.pad.choosing)
            onList("p4")
            compare(tc.pad.entered, "")
        }

        function test_a_held_key_does_one_thing() {
            const win = tc.pad.Window.window
            addAdmin("Grace", "5678")
            tc.pad.approve()
            keySender.hold(win, Qt.Key_Return, 4)
            onKeys()
            compare(tc.pad.entered, "", "the A that chose an admin types nothing")
            type("123")
            keySender.hold(win, Qt.Key_Escape, 6)
            onKeys()
            compare(tc.pad.entered, "", "a held Back deletes and stops")
            keySender.hold(win, Qt.Key_Escape, 4)
            onList("p1")
            keySender.hold(win, Qt.Key_Escape, 4)
            verify(!tc.pad.shown)
            compare(cancelledSpy.count, 1)
        }

        function test_the_screen_saver_closes_the_list() {
            addAdmin("Grace", "5678")
            tc.pad.approve()
            IdleClock.saverStarted()
            verify(!tc.pad.shown)
            compare(cancelledSpy.count, 1)
        }

        // Every size: the title and the list lie in the band, the focused row is whole, the next one peeks.
        function test_many_admins_scroll_by_whole_rows_data() {
            return [{ tag: "100 %", size: 1, whole: true }, { tag: "200 %", size: 2, whole: false }]
        }
        function test_many_admins_scroll_by_whole_rows(data) {
            for (let i = 0; i < 6; ++i)
                addAdmin("Admin " + i, "1111")
            open(data.size)
            tc.pad.approve()
            const list = find("pinAdmins")
            compare(list.count, 7)
            compare(!list.scrolls, data.whole)
            const top = Theme.bandTop(tc.screen.height)
            const bottom = Theme.bandBottom(tc.screen.height, tc.screen.u)
            for (let i = 0; i < 7; ++i) {
                compare(list.currentIndex, i)
                verify(list.currentItem.activeFocus)
                tryCompare(list.currentItem, "opacity", 1)      // the peek is dim, the row with the focus is not
                tryVerify(() => find("pinTitle").mapToItem(tc.screen, 0, 0).y >= top - 1, 1000)
                const at = list.currentItem.mapToItem(tc.screen, 0, 0).y
                const listAt = list.mapToItem(tc.screen, 0, 0).y
                verify(at >= listAt - 1 && at + list.currentItem.height <= listAt + list.height + 1, "row " + i + " is whole")
                verify(listAt + list.height <= bottom + 1, "the list ends at " + (listAt + list.height) + ", the band at " + bottom)
                keyClick(Qt.Key_Down)
            }
            keyClick(Qt.Key_Return)
            onKeys()
            tryVerify(() => find("pinKeys").mapToItem(tc.screen, 0, find("pinKeys").height).y <= bottom + 1, 1000, "the keys fit again")
            keyClick(Qt.Key_Escape)
            compare(list.currentIndex, 6)
        }

        function test_a_long_name_is_cut_and_not_the_words() {
            addAdmin(host.longName, "5678")
            DeviceSettings.language = "tr"
            tc.pad.approve()
            compare(title(), "Kimin PIN'i?")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            tryVerify(() => title().includes("…"), 1000, title())
            verify(title().startsWith("Wilhel") && title().endsWith(" profilinin PIN'ini girin"), title())
            verify(!find("pinTitle").truncated)
            compare(find("pinTitle").Accessible.name, host.longName + " profilinin PIN'ini girin")
        }

        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            addAdmin(host.longName, "5678")
            for (const many of [false, true]) {
                if (many)
                    for (const name of ["Grace", "Lin", "Omar", "Ayşe", "Jo"])
                        addAdmin(name, "1111")
                for (const lang of ["en", "tr"]) {
                    DeviceSettings.language = lang
                    for (const size of [1, 2]) {
                        const tag = (many ? "seven-" : "two-") + size * 100 + "-" + lang
                        open(size)
                        tc.pad.approve()
                        keyClick(Qt.Key_Down)
                        wait(500)
                        grabImage(tc.screen).save(shotsDir + "/pinpad-who-" + tag + ".png")
                        if (!many) {
                            keyClick(Qt.Key_Return)
                            wait(500)
                            grabImage(tc.screen).save(shotsDir + "/pinpad-who-keys-" + tag + ".png")
                        }
                        tc.screen.destroy()
                        wait(50)
                    }
                }
            }
        }
    }
}
