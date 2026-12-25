import QtQuick
import QtTest
import RuyaShell

// RUY-1741 (04 §5.6 "Settings > Privacy > the app", canvas a-priv): an app's permissions page lists the ROM keys the
// app holds for the signed-in profile as the group "Your games (ROM Manager)": a ChoiceRow per `roms.all`,
// `roms.<system>` and `rom.<sha1>` (Always allowed / Ask each time / Not allowed = allowed, unset, denied), the counts
// from GameData.systemCounts() and the titles from GameData.listEntries by primary sha1, one read of each and none per
// row. A change goes through Platform.setPermission / clearPermission (Platform.mayChange is the rule); a
// `limit-reached` shows its caption under that row until the next change. Against the mocks: the Store's Block Puzzle,
// GameData's default collection (42 games in 5 systems: Mock Quest is the first, a Super Nintendo game), Platform's
// permissions. Mock profiles: p1 Player One (admin, PIN 1234), p2 Ada (standard), p3 Sam (guest role).
Item {
    id: host
    width: 1920
    height: 1080

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    SignalSpy { id: setSpy; target: Platform; signalName: "setPermissionFinished" }
    SignalSpy { id: clearSpy; target: Platform; signalName: "clearPermissionFinished" }
    // One per answered ListPermissions.
    SignalSpy { id: readSpy; target: Platform; signalName: "permissionsChanged" }

    TestCase {
        id: tc
        name: "AppRomKeys"
        when: windowShown

        property Shell shell: null

        readonly property string app: "org.example.Puzzle"
        readonly property string editor: "org.example.Editor"

        // The primary sha1 of the mock's entry `n` (MockGameDataBackend: its id, then the member's number).
        function sha1Of(n) { return n.toString(16).padStart(32, "0") + "00000000" }
        readonly property string quest: sha1Of(1)          // Mock Quest, Super Nintendo
        readonly property string gone: "f".repeat(40)      // no such game
        function find(name) { return findChild(tc.shell, name) }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            host.width = 1920
            host.height = 1080
            DeviceSettings.language = "en"
            Store.mockReset()
            Session.mockReset()
            Platform.mockReset()
            GameData.mockReset()
            tryVerify(() => Store.installed.length === 3)
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            setSpy.clear()
            clearSpy.clear()
            tc.shell = createTemporaryObject(shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            tryVerify(() => find("profileList").activeFocus, 2000)
        }

        function cleanup() {
            Platform.mockPermissionFault("")
            GameData.mockFault("")
            GameData.mockReplyDelay(0)
            Platform.mockReset()
            GameData.mockReset()
            Store.mockReset()
            Session.mockReset()
            Profiles.lock()
            DeviceSettings.language = "en"
        }

        function signIn(id, pin) {
            Profiles.switchTo(id, pin)
            tryCompare(Profiles, "activeProfile", id)
            tryVerify(() => find("homePlay").activeFocus, 2000, "home after the sign-in")
        }

        // Platform's families (mayChange fails closed without them; the page reads them itself, a test that seeds first
        // needs them first).
        function loadCapabilities() {
            Platform.refreshCapabilities()
            tryVerify(() => Platform.capabilities.length > 0)
        }
        // A choice of `profile` for `appId`, as the service stores it; the answer's status.
        function seed(profile, appId, key, allowed) {
            if (Platform.capabilities.length === 0)
                loadCapabilities()
            const before = setSpy.count
            Platform.setPermission(profile, appId, key, allowed)
            tryCompare(setSpy, "count", before + 1)
            return setSpy.signalArguments[before][3]
        }
        function seedOk(profile, appId, key, allowed) {
            compare(seed(profile, appId, key, allowed), "ok", "seeded " + key)
        }
        function seedAll(profile, appId, keys, allowed) {
            if (Platform.capabilities.length === 0)
                loadCapabilities()
            const before = setSpy.count
            for (const key of keys)
                Platform.setPermission(profile, appId, key, allowed)
            tryCompare(setSpy, "count", before + keys.length, 20000)
            for (let i = before; i < before + keys.length; ++i)
                verify(setSpy.signalArguments[i][3] === "ok", "seeded " + setSpy.signalArguments[i][2])
        }
        // What Platform lists for `profile` (the page's own list is the same singleton's).
        function listed(profile) {
            Platform.refreshPermissions(profile)
            tryCompare(Platform, "permissionsProfile", profile)
            tryVerify(() => Platform.mockPendingReplies() === 0)
            return Platform.permissions
        }
        function choiceOf(profile, appId, key) {
            const hit = listed(profile).find(p => p.appId === appId && p.capability === key)
            return hit === undefined ? "unset" : hit.allowed ? "allowed" : "denied"
        }

        function openPage(appId) {
            tc.shell.openPage("appPermissions", { appId: appId })
            tryCompare(tc.shell, "currentPage", "appPermissions")
            const page = find("page_appPermissions")
            tryVerify(() => page.answered, 2000, "the Store's answer")
            return page
        }
        function row(key) { return find("romPerm_" + key) }
        function caption(key) { return find("romCaption_" + key) }
        function rowKeys() {
            const page = find("page_appPermissions")
            return (page ? findChildrenWithPrefix(page, "romPerm_") : []).map(r => r.objectName.slice(8))
        }
        // The rows whose objectName starts with `prefix`, top to bottom (a Repeater's items sit in the pane's column).
        function collectRows(item, prefix, out) {
            for (let i = 0; i < item.children.length; ++i) {
                const child = item.children[i]
                if (child.objectName && child.objectName.startsWith(prefix))
                    out.push(child)
                collectRows(child, prefix, out)
            }
        }
        function findChildrenWithPrefix(root, prefix) {
            const out = []
            collectRows(root, prefix, out)
            return out.sort((a, b) => a.mapToItem(root, 0, 0).y - b.mapToItem(root, 0, 0).y)
        }
        function gameDataCalls(op) { return GameData.mockCalls().filter(c => c.op === op).length }

        function test_no_group_without_keys() {
            signIn("p1", "1234")
            compare(Platform.capabilities.length, 0, "the families are not listed yet")
            seedOk("p1", tc.editor, "roms.snes", true)         // another app's key
            seedOk("p1", tc.app, "roms.manage", true)          // the ROM Manager's own interface: no game choice
            seedOk("p1", tc.app, "lifecycle", false)
            seedOk("p2", tc.app, "roms.all", true)             // another profile's
            openPage(tc.app)
            tryVerify(() => Platform.permissionsProfile === "p1" && Platform.mockPendingReplies() === 0)
            wait(100)
            verify(!find("romGroup").visible)
            compare(rowKeys().length, 0)
            compare(gameDataCalls("systems") + gameDataCalls("list"), 0, "nothing read for an app with no ROM keys")
            verify(!find("romReadOnlyNote").visible)
        }

        // "This app asks for no special permissions." is for a page with no rows at all: no Store key and no ROM key.
        function test_the_no_permissions_line_shows_only_without_any_row() {
            signIn("p1", "1234")
            Store.mockInstallOutside("org.example.Bare", "Bare App", [])
            Store.refreshInstalled()
            tryVerify(() => Store.installed.some(a => a.id === "org.example.Bare"))
            openPage("org.example.Bare")
            tryVerify(() => find("permNone").visible, 2000, "no rows at all: the line")
            verify(!find("romGroup").visible)
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("page_appPermissions") === null, 2000, "the old page is gone")
            seedOk("p1", "org.example.Bare", "roms.all", true)
            openPage("org.example.Bare")
            tryVerify(() => find("romGroup").visible, 2000, "a ROM key is a row")
            tryVerify(() => row("roms.all") !== null && row("roms.all").visible, 2000)
            verify(!find("permNone").visible, "a page with the group says nothing about no permissions")
        }

        // mayChange fails closed without the families: the page asks for them itself.
        function test_the_page_lists_the_families_mayChange_needs() {
            signIn("p1", "1234")
            compare(Platform.capabilities.length, 0)
            openPage(tc.app)
            tryVerify(() => Platform.capabilities.length > 0, 2000)
        }

        function test_the_rows_of_the_keys_the_app_holds_with_their_words() {
            signIn("p1", "1234")
            seedOk("p1", tc.app, "rom." + tc.gone, false)
            seedOk("p1", tc.app, "rom." + tc.quest, true)
            seedOk("p1", tc.app, "roms.psx", true)
            seedOk("p1", tc.app, "roms.all", true)
            openPage(tc.app)
            tryVerify(() => find("romGroup").visible, 2000)
            compare(find("romGroup").text, "Your games (ROM Manager)")
            compare(rowKeys().join(","), ["roms.all", "roms.psx", "rom." + tc.quest, "rom." + tc.gone].join(","))
            tryCompare(row("roms.all"), "label", "All your games")
            tryCompare(row("roms.all"), "detail", "42 games · 5 systems · can list and open")
            compare(row("roms.psx").label, "PlayStation games")
            compare(row("roms.psx").detail, "10 games · can list and open")
            compare(row("rom." + tc.quest).label, "Mock Quest")
            compare(row("rom." + tc.quest).detail, "One game")
            compare(row("rom." + tc.gone).label, "A game that is no longer here")
            compare(row("roms.all").currentLabel, "Always allowed")
            compare(row("roms.psx").currentLabel, "Always allowed")
            compare(row("rom." + tc.gone).currentLabel, "Not allowed")
            // The group sits below the Store's rows, and the rows are not in the Store's `keys`.
            verify(find("permServicesNote").y < find("romGroup").y)
            verify(!find("permReset").visible)
            // The cost: one read of each kind for the visit, none per row.
            compare(gameDataCalls("systems"), 1)
            compare(gameDataCalls("list"), 1)
            const list = GameData.mockCalls().find(c => c.op === "list")
            compare(list.filter.sha1s.length, 2, "one list for every game key")
        }

        function test_the_group_lists_each_kind_in_its_place() {
            signIn("p1", "1234")
            seedOk("p1", tc.app, "rom." + tc.sha1Of(2), true)
            seedOk("p1", tc.app, "rom." + tc.quest, true)
            seedOk("p1", tc.app, "roms.snes", true)
            seedOk("p1", tc.app, "roms.all", false)
            seedOk("p1", tc.app, "roms.psx", false)
            openPage(tc.app)
            tryVerify(() => rowKeys().length === 5, 2000)
            compare(rowKeys().join(","), ["roms.all", "roms.psx", "roms.snes", "rom." + tc.quest, "rom." + tc.sha1Of(2)].join(","))
        }

        // RUY-1787: the games stand by key until the titles are in, then by title in the UI language's order; the focused row
        // keeps the focus while it moves. A title in lower case shows that order ("homebrew-demo" before "Mock").
        function test_late_titles_put_the_games_in_order_of_title() {
            const chronicle = sha1Of(5).slice(0, -1) + "1"          // a set: its primary is the first disc
            const homebrew = sha1Of(6)
            signIn("p1", "1234")
            for (const sha1 of [tc.quest, chronicle, homebrew, tc.gone])
                seedOk("p1", tc.app, "rom." + sha1, true)
            seedOk("p1", tc.app, "roms.snes", true)
            seedOk("p1", tc.app, "roms.all", true)
            GameData.mockReplyDelay(800)
            openPage(tc.app)
            tryVerify(() => row("rom." + homebrew) !== null && row("rom." + homebrew).visible, 2000)
            const first = ["roms.all", "roms.snes"]
            compare(rowKeys().join(","), first.concat(["rom." + tc.quest, "rom." + chronicle, "rom." + homebrew, "rom." + tc.gone]).join(","))
            const quest = row("rom." + tc.quest)
            tryVerify(() => !quest.dimmed, 2000)
            quest.forceActiveFocus()
            tryCompare(quest, "label", "Mock Quest", 5000)
            const byTitle = first.concat(["rom." + homebrew, "rom." + chronicle, "rom." + tc.quest, "rom." + tc.gone])
            tryVerify(() => rowKeys().join(",") === byTitle.join(","), 2000, "by title")
            compare(row("rom." + tc.quest), quest, "the same row, moved")
            verify(quest.activeFocus, "the focus stays on its key")
            // Up and Down follow the new order.
            keyClick(Qt.Key_Up)
            verify(row("rom." + chronicle).activeFocus)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            verify(row("rom." + tc.gone).activeFocus)
            // Two games with one title stand by key.
            const choices = find("romKeys")
            choices.titles = { [homebrew]: "Zed", [chronicle]: "Zed", [tc.quest]: "Abc", [tc.gone]: null }
            const tied = first.concat(["rom." + tc.quest, "rom." + chronicle, "rom." + homebrew, "rom." + tc.gone])
            tryVerify(() => rowKeys().join(",") === tied.join(","), 2000, "ties by key")
            verify(row("rom." + tc.gone).activeFocus)
            // The UI language decides the order, also when it changes while the page is open.
            choices.titles = { [homebrew]: "Dama", [chronicle]: "Cep", [tc.quest]: "Çay", [tc.gone]: null }
            const placed = (...games) => rowKeys().join(",") === first.concat([...games, tc.gone].map(g => "rom." + g)).join(",")
            tryVerify(() => placed(tc.quest, chronicle, homebrew), 2000, "English: ç is a c")
            DeviceSettings.language = "tr"
            tryVerify(() => placed(chronicle, tc.quest, homebrew), 2000, "Turkish: ç comes after c")
        }

        // The focused row that moves far takes the view with it: "Mock Quest" goes from the first game to the last.
        function test_a_focused_row_that_moves_stays_in_view() {
            signIn("p1", "1234")
            for (let i = 0; i < 12; ++i)
                seedOk("p1", tc.app, "rom." + sha1Of(0x1000 + i), true)
            seedOk("p1", tc.app, "rom." + tc.quest, true)
            GameData.mockReplyDelay(800)
            openPage(tc.app)
            const quest = row("rom." + tc.quest)
            tryVerify(() => quest !== null && quest.visible && !quest.dimmed, 2000)
            quest.forceActiveFocus()
            const pane = find("appPermissionsBody")
            const topInView = () => quest.mapToItem(pane.viewport, 0, 0).y
            const inView = () => topInView() >= -0.5 && topInView() + quest.height <= pane.viewport.height + 0.5
            tryVerify(inView, 2000)
            compare(rowKeys()[0], "rom." + tc.quest)
            tryVerify(() => rowKeys()[12] === "rom." + tc.quest, 5000, "last by title")
            verify(quest.activeFocus)
            tryVerify(inView, 2000, "the view follows the focused row")
        }

        // A change that is refused reads the list again, once (an answered "ok" does too).
        function test_a_refused_change_reads_the_list_again_once() {
            signIn("p1", "1234")
            seedOk("p1", tc.app, "roms.psx", true)
            openPage(tc.app)
            const r = row("roms.psx")
            tryVerify(() => r !== null && r.visible && !r.dimmed, 2000)
            r.forceActiveFocus()
            // What the row says when the refusal arrives, before the list is read (connected after the page's own handler).
            let atAnswer = ""
            const look = () => atAnswer = r.currentLabel
            Platform.setPermissionFinished.connect(look)
            Platform.clearPermissionFinished.connect(look)
            for (const fault of ["limit-reached", "failed"]) {
                Platform.mockPermissionFault(fault)
                tryVerify(() => Platform.mockPendingReplies() === 0)
                readSpy.clear()
                keyClick(Qt.Key_Right)
                tryVerify(() => caption("roms.psx").visible, 2000)
                compare(atAnswer, "Always allowed", "taken back at once: " + fault)
                tryCompare(readSpy, "count", 1)
                wait(100)
                compare(readSpy.count, 1, "once: " + fault)
            }
            Platform.setPermissionFinished.disconnect(look)
            Platform.clearPermissionFinished.disconnect(look)
        }

        function test_the_three_values_are_allowed_unset_and_denied() {
            signIn("p1", "1234")
            seedOk("p1", tc.app, "roms.snes", true)
            openPage(tc.app)
            const r = row("roms.snes")
            tryVerify(() => r !== null && r.visible, 2000)
            tryCompare(r, "detail", "9 games · can list and open")
            r.forceActiveFocus()
            verify(r.activeFocus)
            compare(r.currentLabel, "Always allowed")
            compare(find("page_appPermissions").hints.map(h => h.text).join(","), "Change,Back")
            // Right: Ask each time = unset: the service forgets it, the row stays.
            keyClick(Qt.Key_Right)
            compare(r.currentLabel, "Ask each time")
            tryCompare(clearSpy, "count", 1)
            compare(Array.from(clearSpy.signalArguments[0]).join(","), "p1," + tc.app + ",roms.snes,ok")
            tryCompare(Platform, "permissionsProfile", "p1")
            tryVerify(() => Platform.permissions.every(p => p.capability !== "roms.snes"))
            tryVerify(() => find("page_appPermissions") && r.currentLabel === "Ask each time")
            verify(r.visible, "the row stays so the player can change it back")
            verify(r.activeFocus, "the focus stays on the row")
            // Right: Not allowed = denied.
            keyClick(Qt.Key_Right)
            compare(r.currentLabel, "Not allowed")
            tryVerify(() => Platform.permissions.some(p => p.capability === "roms.snes" && p.allowed === false))
            verify(r.activeFocus)
            // Left twice: back to Always allowed = allowed.
            tryVerify(() => find("page_appPermissions").answered && Platform.mockPendingReplies() === 0)
            keyClick(Qt.Key_Left)
            tryVerify(() => Platform.permissions.every(p => p.capability !== "roms.snes"))
            keyClick(Qt.Key_Left)
            tryVerify(() => Platform.permissions.some(p => p.capability === "roms.snes" && p.allowed === true))
            compare(r.currentLabel, "Always allowed")
            // Counts and titles were read once; a change reads neither again.
            compare(gameDataCalls("systems"), 1)
            compare(gameDataCalls("list"), 0, "no game key, no title list")
        }

        function test_a_standard_profile_changes_its_own() {
            signIn("p2", "")
            loadCapabilities()
            seedOk("p2", tc.app, "roms.all", true)
            openPage(tc.app)
            const r = row("roms.all")
            tryVerify(() => r !== null && r.visible, 2000)
            tryVerify(() => !r.dimmed, 2000, "the families are listed: the profile may change its own")
            r.forceActiveFocus()
            keyClick(Qt.Key_Right)
            tryVerify(() => choiceOf("p2", tc.app, "roms.all") === "unset")
            keyClick(Qt.Key_Escape)
            tryVerify(() => tc.shell.currentPage !== "appPermissions", 2000, "Back leaves the page")
        }

        // A guest sees what is there and changes nothing (Platform.mayChange: a guest changes nothing).
        function test_a_guest_cannot_change() {
            signIn("p1", "1234")
            loadCapabilities()
            seedOk("p3", tc.app, "roms.psx", true)
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            signIn("p3", "")
            const sets = setSpy.count
            const clears = clearSpy.count
            openPage(tc.app)
            const r = row("roms.psx")
            tryVerify(() => r !== null && r.visible, 2000)
            tryCompare(r, "dimmed", true)
            tryVerify(() => find("romReadOnlyNote").visible)
            compare(find("romReadOnlyNote").text, "Guests can't change these choices.")
            r.forceActiveFocus()
            verify(r.activeFocus)
            compare(find("page_appPermissions").hints.map(h => h.action).join(","), "back", "no verbs on a read-only row")
            verify(!r.arrowsShown)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Left)
            keyClick(Qt.Key_Return)
            wait(100)
            compare(r.currentLabel, "Always allowed", "unchanged")
            compare(setSpy.count, sets, "no change was sent")
            compare(clearSpy.count, clears)
            compare(choiceOf("p3", tc.app, "roms.psx"), "allowed")
        }

        // The mock keeps the store's caps, so the page meets the real refusal: 256 `rom.<sha1>` choices.
        function seedFull(first) {
            const keys = []
            for (let i = 0; i < 255; ++i)
                keys.push("rom." + (0x1000 + i).toString(16).padStart(40, "0"))
            seedAll("p1", tc.app, keys, true)
            seedOk("p1", tc.app, "rom." + first, true)
        }

        function test_limit_reached_shows_its_caption_under_the_row_until_the_next_change() {
            signIn("p1", "1234")
            loadCapabilities()
            seedFull(tc.quest)
            openPage(tc.app)
            const r = row("rom." + tc.quest)
            tryVerify(() => r !== null && r.visible, 5000)
            compare(rowKeys().length, 256)
            r.forceActiveFocus()
            tryVerify(() => !r.dimmed)
            // Make room, then fill the place again from outside (another instance of the app asked "always").
            keyClick(Qt.Key_Right)                                            // Ask each time: unset
            tryVerify(() => r.currentLabel === "Ask each time" && Platform.permissions.every(p => p.capability !== "rom." + tc.quest))
            const other = "rom." + "e".repeat(40)
            seedOk("p1", tc.app, other, true)
            verify(!caption("rom." + tc.quest).visible, "no refusal yet")
            // The 257th key is refused: nothing stored, the row shows the truth, the caption names the row.
            keyClick(Qt.Key_Right)                                            // Not allowed: a new key, one too many
            tryVerify(() => caption("rom." + tc.quest).visible, 5000)
            compare(caption("rom." + tc.quest).text, "Block Puzzle can't keep more choices. Remove one first.")
            verify(Qt.colorEqual(caption("rom." + tc.quest).color, Theme.errorText))
            compare(r.currentLabel, "Ask each time", "back to what is true")
            compare(choiceOf("p1", tc.app, "rom." + tc.quest), "unset")
            // The read after the refusal brought the other instance's key: no title was asked for it.
            tryVerify(() => row(other) !== null)
            compare(row(other).label, "A game")
            verify(rowKeys().every(k => k === "rom." + tc.quest || !caption(k).visible), "under that row only")
            verify(r.activeFocus)
            // The next change (here one that fits, after another choice is removed) takes it away.
            Platform.clearPermission("p1", tc.app, other)
            tryCompare(clearSpy, "count", 2)
            keyClick(Qt.Key_Left)                                             // Always allowed: allowed again
            tryVerify(() => !caption("rom." + tc.quest).visible)
            tryVerify(() => choiceOf("p1", tc.app, "rom." + tc.quest) === "allowed")
        }

        function test_the_caption_goes_when_the_page_is_left() {
            signIn("p1", "1234")
            seedOk("p1", tc.app, "roms.psx", true)
            Platform.mockPermissionFault("limit-reached")
            openPage(tc.app)
            const r = row("roms.psx")
            tryVerify(() => r !== null && r.visible, 2000)
            tryVerify(() => !r.dimmed, 2000)
            r.forceActiveFocus()
            keyClick(Qt.Key_Right)
            tryVerify(() => caption("roms.psx").visible, 2000)
            compare(r.currentLabel, "Always allowed", "the refusal changed nothing")
            keyClick(Qt.Key_Escape)
            tryVerify(() => tc.shell.currentPage !== "appPermissions", 2000, "Back leaves the page")
            Platform.mockPermissionFault("")
            tryVerify(() => find("page_appPermissions") === null, 2000, "the old page is gone")
            openPage(tc.app)
            tryVerify(() => row("roms.psx") !== null && row("roms.psx").visible, 2000)
            verify(!caption("roms.psx").visible, "a new visit starts clean")
        }

        function test_another_refusal_says_so_in_its_own_words() {
            signIn("p1", "1234")
            seedOk("p1", tc.app, "roms.psx", true)
            Platform.mockPermissionFault("failed")
            openPage(tc.app)
            const r = row("roms.psx")
            tryVerify(() => r !== null && r.visible && !r.dimmed, 2000)
            r.forceActiveFocus()
            keyClick(Qt.Key_Right)
            tryVerify(() => caption("roms.psx").visible, 2000)
            compare(caption("roms.psx").text, "The choice could not be saved. Try again.")
            compare(r.currentLabel, "Always allowed")
            Platform.mockPermissionFault("")
            keyClick(Qt.Key_Right)
            tryVerify(() => !caption("roms.psx").visible)
            tryVerify(() => r.currentLabel === "Ask each time")
            tryVerify(() => choiceOf("p1", tc.app, "roms.psx") === "unset")
        }

        function test_a_late_or_failed_read_shows_plain_words_and_blocks_nothing() {
            signIn("p1", "1234")
            seedOk("p1", tc.app, "roms.psx", true)
            seedOk("p1", tc.app, "rom." + tc.quest, true)
            // Late: the rows are there with their plain words, the names come when the reads land.
            GameData.mockReplyDelay(500)
            openPage(tc.app)
            const psx = row("roms.psx")
            const quest = row("rom." + tc.quest)
            tryVerify(() => psx !== null && psx.visible && quest !== null, 2000)
            compare(quest.label, "A game")
            compare(psx.label, "psx games")
            compare(psx.detail, "can list and open")
            tryVerify(() => !psx.dimmed, 2000)
            psx.forceActiveFocus()
            keyClick(Qt.Key_Right)
            tryVerify(() => psx.currentLabel === "Ask each time", 2000, "a row changes while the reads are out")
            tryCompare(quest, "label", "Mock Quest", 5000)
            tryCompare(psx, "label", "PlayStation games")
            compare(psx.detail, "10 games · can list and open")
        }

        function test_a_failed_read_leaves_the_plain_words() {
            signIn("p1", "1234")
            seedOk("p1", tc.app, "roms.psx", true)
            seedOk("p1", tc.app, "rom." + tc.quest, true)
            GameData.mockFault("failed")
            openPage(tc.app)
            const psx = row("roms.psx")
            tryVerify(() => psx !== null && psx.visible, 2000)
            tryVerify(() => GameData.mockPendingReplies() === 0 && gameDataCalls("systems") === 1 && gameDataCalls("list") === 1)
            wait(100)
            compare(psx.label, "psx games")
            compare(psx.detail, "can list and open")
            compare(row("rom." + tc.quest).label, "A game")
            compare(row("rom." + tc.quest).detail, "One game")
        }

        // The facade keeps ONE list, for the last profile asked: another profile's answer must not paint.
        function test_an_answer_for_another_profile_does_not_paint() {
            signIn("p1", "1234")
            loadCapabilities()
            seedOk("p1", tc.app, "roms.psx", true)
            seedOk("p2", tc.app, "roms.snes", true)
            openPage(tc.app)
            tryVerify(() => row("roms.psx") !== null && row("roms.psx").visible, 2000)
            Platform.refreshPermissions("p2")
            tryCompare(Platform, "permissionsProfile", "p2")
            wait(100)
            compare(rowKeys().join(","), "roms.psx", "the other profile's key has no row")
            // And a late answer of the profile's own list after a newer one is the facade's to drop: the row keeps the truth.
            Platform.refreshPermissions("p1")
            tryCompare(Platform, "permissionsProfile", "p1")
            Platform.mockRefreshDelayed(300, "p1")
            const r = row("roms.psx")
            r.forceActiveFocus()
            tryVerify(() => !r.dimmed, 2000)
            keyClick(Qt.Key_Right)
            tryVerify(() => r.currentLabel === "Ask each time" && choiceOf("p1", tc.app, "roms.psx") === "unset", 3000)
            tryVerify(() => Platform.mockPendingReplies() === 0, 3000, "the slow answer landed")
            compare(r.currentLabel, "Ask each time", "the old answer was dropped")
        }

        // Reset is the Store's: it takes back what an admin withdrew and nothing of the game choices.
        function test_reset_does_not_touch_the_game_choices() {
            signIn("p1", "1234")
            seedOk("p1", tc.editor, "roms.all", false)
            openPage(tc.editor)
            verify(find("permReset").visible, "the Editor has a withdrawn permission")
            tryVerify(() => row("roms.all") !== null && row("roms.all").visible, 2000)
            find("permReset").forceActiveFocus()
            keyClick(Qt.Key_Return)
            tryVerify(() => !find("permReset").visible, 2000)
            wait(100)
            compare(row("roms.all").currentLabel, "Not allowed")
            compare(choiceOf("p1", tc.editor, "roms.all"), "denied")
        }

        function test_the_words_follow_the_language() {
            signIn("p1", "1234")
            seedOk("p1", tc.app, "roms.all", true)
            seedOk("p1", tc.app, "roms.psx", true)
            openPage(tc.app)
            tryCompare(row("roms.all"), "detail", "42 games · 5 systems · can list and open")
            DeviceSettings.language = "tr"
            tryCompare(find("romGroup"), "text", "Oyunlarınız (ROM Yöneticisi)")
            tryCompare(row("roms.all"), "label", "Tüm oyunlarınız")
            compare(row("roms.all").detail, "42 oyun · 5 sistem · listeleyip açabilir")
            compare(row("roms.psx").label, "PlayStation oyunları")
            compare(row("roms.all").currentLabel, "Her zaman izinli")
            row("roms.all").forceActiveFocus()
            compare(find("page_appPermissions").hints.map(h => h.text).join(","), "Değiştir,Geri")
        }

        // ---- screenshots (dev.ps1 shots): the canvas board a-priv, EN and TR at 720p and 1080p ----
        function shot(dir, lang, w, h) {
            DeviceSettings.language = lang
            host.width = w
            host.height = h
            signIn("p1", "1234")
            seedOk("p1", tc.app, "roms.all", true)
            seedOk("p1", tc.app, "roms.psx", true)
            seedOk("p1", tc.app, "rom." + tc.quest, false)
            openPage(tc.app)
            tryVerify(() => row("roms.psx") !== null && row("roms.psx").visible && !row("roms.psx").dimmed, 2000)
            tryVerify(() => row("rom." + tc.quest).label === "Mock Quest")
            const psx = row("roms.psx")
            psx.forceActiveFocus()
            keyClick(Qt.Key_Right)                       // PlayStation games: Ask each time (the board's focused row)
            tryVerify(() => psx.currentLabel !== row("roms.all").currentLabel)
            Platform.mockPermissionFault("limit-reached")
            keyClick(Qt.Key_Right)                       // refused: the caption under it
            tryVerify(() => caption("roms.psx").visible, 2000)
            wait(900)
            grabImage(tc.shell)
            wait(300)
            grabImage(tc.shell).save(dir + "app-rom-keys-" + lang + "-" + h + "p.png")
        }
        function test_zz_screenshots_rom_keys() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            shot(shotsDir + "/", "en", 1920, 1080)
        }
        function test_zz_screenshots_rom_keys_tr() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            shot(shotsDir + "/", "tr", 1920, 1080)
        }
        function test_zz_screenshots_rom_keys_720() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            shot(shotsDir + "/", "en", 1280, 720)
        }
        function test_zz_screenshots_rom_keys_720_tr() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            shot(shotsDir + "/", "tr", 1280, 720)
        }
    }
}
