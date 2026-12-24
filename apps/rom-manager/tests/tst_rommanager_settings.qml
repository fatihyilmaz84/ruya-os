import QtQuick
import QtTest
import RuyaKit
import RuyaPlatform
import RomManager

// The ROM Manager's Settings tab (RUY-1412, RM-4): the artwork switch (optimistic, sprung back on a refusal, one call
// at a time), the roles, Delete downloaded artwork (the confirm card, then DeleteArtwork; RUY-1842), the storage figures
// and the credits, on the mock backends. The screenshots (EN and TR, 720p and 1080p) are `dev.ps1 shots`'
// (rommanager-settings-<state>-*.png).
Item {
    id: host
    width: 1920
    height: 1080

    Component {
        id: appComponent
        RomManagerApp {
            focus: true
        }
    }

    SignalSpy { id: registerSpy; target: Lifecycle; signalName: "registerInstanceFinished" }
    SignalSpy { id: setSpy; target: RomsManage; signalName: "setSettingFinished" }
    SignalSpy { id: getSpy; target: RomsManage; signalName: "getSettingsFinished" }
    SignalSpy { id: entriesSpy; target: RomsManage; signalName: "listEntriesFinished" }
    SignalSpy { id: deleteSpy; target: RomsManage; signalName: "deleteArtworkFinished" }
    SignalSpy { id: locationsSpy; target: RomsManage; signalName: "listLocationsFinished" }
    SignalSpy { id: removeSpy; target: RomsManage; signalName: "deleteEntriesFinished" }

    TestCase {
        id: testCase
        name: "RomManagerSettings"
        when: windowShown

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            hooks.setLanguage("en")
            Lifecycle.mockReset()
            RomsManage.mockReset()
            registerSpy.clear()
            setSpy.clear()
            getSpy.clear()
            locationsSpy.clear()
            deleteSpy.clear()
            entriesSpy.clear()
            removeSpy.clear()
        }

        // The app at a size, on its Settings tab with the focus on the first row (the switch).
        function openSettings(w, h) {
            const app = createTemporaryObject(appComponent, host, { width: w ?? 1920, height: h ?? 1080 })
            verify(app, "the app was created")
            tryVerify(() => app.page !== null, 2000, "the first page is made")
            tryCompare(registerSpy, "count", 1)
            const tabs = child(app, "tabBar")
            tabs.currentIndex = 2
            tryCompare(app.page, "title", "Settings")
            tabs.forceActiveFocus()
            keyClick(Qt.Key_Down)
            return app
        }

        function child(app, name) {
            const item = findChild(app, name)
            verify(item, name + " exists")
            return item
        }

        function hintTexts(app) {
            return app.hints.map(h => h.text)
        }

        // The page has read both calls: the switch has the door's value, the figures their record.
        function settled(app) {
            tryVerify(() => getSpy.count >= 1 && locationsSpy.count >= 1, 2000, "the tab read the door")
            tryVerify(() => !app.page.settings.pending)
        }

        // The state of the door's artwork switch, asked fresh.
        function doorArtwork() {
            const before = getSpy.count
            RomsManage.getSettings()
            tryCompare(getSpy, "count", before + 1)
            return getSpy.signalArguments[before][2].artwork
        }

        // ---- the switch ---------------------------------------------------------------------------

        // The tab opens on the switch (on by default), its notes, and the hints A Change and Tabs.
        function test_opens_on_the_switch_with_its_notes() {
            const app = openSettings()
            const row = child(app, "artworkRow")
            settled(app)
            verify(row.activeFocus, "the switch is the first stop")
            verify(row.checked, "on by default")
            compare(row.label, "Download artwork and game info")
            compare(child(app, "artworkNote").text, "Artwork is looked up online by game name. Your files never leave the console.")
            verify(!child(app, "artworkOffNote").visible, "the second note is for the off state")
            verify(!child(app, "artworkProblem").visible)
            compare(hintTexts(app).join("|"), "Change|Tabs")
            compare(child(app, "creditsNote").text, "Game names and regions come from the libretro database (CC BY-SA 4.0).")
            compare(child(app, "storageLabel").text, "Storage")
            compare(child(app, "creditsLabel").text, "Credits")
        }

        // A row that does something says Change, the delete row (live for an admin) too; a fact names no A (the
        // resolver, ADR-054): Tabs only, and a dimmed row the same (test_a_refused_delete_...).
        function test_only_a_row_that_acts_says_change() {
            const app = openSettings()
            settled(app)
            verify(child(app, "artworkRow").activeFocus)
            compare(hintTexts(app).join("|"), "Change|Tabs")
            keyClick(Qt.Key_Down)
            verify(child(app, "deleteArtworkRow").activeFocus, "the delete row is a stop")
            verify(!child(app, "deleteArtworkRow").dimmed)
            compare(hintTexts(app).join("|"), "Change|Tabs", "a live row names its A")
            keyClick(Qt.Key_Down)
            verify(child(app, "removeNeedsSystemRow").activeFocus, "the remove row follows (the mock holds one entry that needs a system)")
            compare(hintTexts(app).join("|"), "Change|Tabs", "a live row names its A")
            keyClick(Qt.Key_Down)
            verify(child(app, "storageGames").activeFocus)
            compare(hintTexts(app).join("|"), "Tabs", "a fact names no A")
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Up)
            verify(child(app, "artworkRow").activeFocus)
            compare(hintTexts(app).join("|"), "Change|Tabs")
        }

        // A flips it and asks SetSetting once; "ok" keeps it, the door holds it, and the second note shows while it is off.
        function test_a_flips_the_switch_and_the_door_keeps_it() {
            const app = openSettings()
            const row = child(app, "artworkRow")
            settled(app)
            row.toggle()               // what A does; a key press lets the reply in before it returns
            verify(!row.checked, "the switch shows the new state at once")
            verify(app.page.settings.pending, "the call is open")
            tryCompare(setSpy, "count", 1)
            compare(setSpy.signalArguments[0][1], "ok")
            verify(!row.checked, "ok keeps it")
            verify(!app.page.settings.pending)
            compare(doorArtwork(), false, "the door holds it")
            verify(child(app, "artworkOffNote").visible)
            compare(child(app, "artworkOffNote").text, "With this off, games are not matched to names, regions or art.")
            verify(!child(app, "artworkProblem").visible)

            keyClick(Qt.Key_Return)
            tryCompare(setSpy, "count", 2)
            verify(row.checked)
            compare(doorArtwork(), true)
            verify(!child(app, "artworkOffNote").visible)
        }

        // A second press while the call is open is ignored: one call, no queue, and the switch keeps the state shown.
        function test_a_press_while_a_call_is_open_is_ignored() {
            const app = openSettings()
            const row = child(app, "artworkRow")
            settled(app)
            verify(app.page.settings.setArtwork(false), "the first flip is asked")
            verify(app.page.settings.pending)
            row.toggle()
            verify(!row.checked, "the press did not flip it back")
            verify(!app.page.settings.setArtwork(true), "a second ask is refused while one is open")
            tryVerify(() => !app.page.settings.pending)
            compare(setSpy.count, 1, "one call, nothing queued")
            compare(doorArtwork(), false)
            verify(!row.checked)
        }

        // A held A flips the switch once (the kit's rule; keySender sends the repeats), and the next press flips it again.
        function test_a_held_a_flips_the_switch_once() {
            const app = openSettings()
            const row = child(app, "artworkRow")
            settled(app)
            let flips = 0
            row.toggled.connect(() => ++flips)      // the switch's own count: the door refuses a second call while one is open
            keySender.hold(host.Window.window, Qt.Key_Return, 5)
            compare(flips, 1, "five repeats flip nothing more")
            tryCompare(setSpy, "count", 1)
            tryVerify(() => !app.page.settings.pending)
            wait(50)
            compare(setSpy.count, 1, "five repeats add no call")
            verify(!row.checked, "flipped once")
            compare(doorArtwork(), false)

            keySender.hold(host.Window.window, Qt.Key_Enter, 2)
            compare(flips, 2)
            tryCompare(setSpy, "count", 2)
            verify(row.checked, "a second, distinct press flips it back")
        }

        // A refusal (not-allowed, busy, failed, anything): the switch springs back, a caption stands under it, and the
        // next try clears the caption first.
        function test_a_refused_setting_springs_back_with_a_caption() {
            const app = openSettings()
            const row = child(app, "artworkRow")
            const caption = child(app, "artworkProblem")
            settled(app)
            for (const status of ["not-allowed", "busy", "failed", "rate-limited"]) {
                setSpy.clear()
                RomsManage.mockFail("SetSetting", status)
                row.toggle()
                verify(!row.checked, status + ": the new state shows while the call is open")
                tryCompare(setSpy, "count", 1)
                compare(setSpy.signalArguments[0][1], status)
                tryVerify(() => !app.page.settings.pending)
                verify(row.checked, status + ": the switch springs back")
                verify(caption.visible, status + ": the caption shows")
                compare(caption.text, "Could not change this. Try again.")
                compare(caption.color, Theme.errorText)
                verify(!child(app, "artworkOffNote").visible, "the switch is on again")
                verify(row.activeFocus, "the focus stays on the switch")
            }
            RomsManage.mockFail("SetSetting", "")
            row.toggle()
            verify(!caption.visible, "a new try clears the caption")
            tryVerify(() => !app.page.settings.pending)
            verify(!row.checked)
            verify(!caption.visible)
            compare(doorArtwork(), false)
        }

        // A reply of another call than the open one is dropped, a read on its way is cancelled by a change.
        function test_late_replies_are_dropped() {
            const app = openSettings()
            const settings = app.page.settings
            settled(app)
            verify(settings.artwork)
            RomsManage.getSettingsFinished(settings.getCall + 100, "ok", { artwork: false })
            verify(settings.artwork, "a reply nobody asked for changes nothing")
            RomsManage.setSettingFinished(settings.setCall + 100, "failed")
            compare(settings.problem, "")

            settings.readSettings()
            const read = settings.getCall
            verify(settings.setArtwork(false))
            compare(settings.getCall, 0, "the read it overtakes is cancelled")
            RomsManage.getSettingsFinished(read, "ok", { artwork: true })
            verify(!settings.artwork, "the old read does not replace the change")
            tryVerify(() => !settings.pending)
            verify(!settings.artwork)
        }

        // ---- the roles ----------------------------------------------------------------------------

        // The door serves no role: a standard profile sees the switch live until SetSetting refuses it; then the
        // switch springs back, the caption shows, the settings are read again and Delete says "Admin only".
        function test_a_standard_profile_learns_it_from_the_refusal() {
            verify(RomsManage.mockRole("standard"))
            const app = openSettings()
            const row = child(app, "artworkRow")
            const remove = child(app, "deleteArtworkRow")
            settled(app)
            verify(row.visible && row.checked, "the switch shows its current state")
            verify(!remove.dimmed)
            compare(remove.value, "", "nothing says it is not an admin before the door does")
            compare(child(app, "storageGames").value, "4", "the facts are read as they are")

            const reads = getSpy.count
            keyClick(Qt.Key_Return)
            tryCompare(setSpy, "count", 1)
            compare(setSpy.signalArguments[0][1], "not-allowed")
            tryVerify(() => getSpy.count > reads, 2000, "the settings are read again")
            tryVerify(() => !app.page.settings.pending)
            verify(row.checked, "the switch shows what the door holds")
            verify(child(app, "artworkProblem").visible)
            compare(remove.value, "Admin only")
            verify(remove.dimmed)
            compare(hintTexts(app).join("|"), "Change|Tabs", "the switch is still what A acts on")
        }

        // A role that changes under the app: the same refusal; the read after it shows the door's value, not the
        // optimistic one.
        function test_not_allowed_after_a_role_change_reads_the_door_again() {
            const app = openSettings()
            const row = child(app, "artworkRow")
            settled(app)
            verify(RomsManage.mockRole("standard"))
            row.toggle()
            verify(!row.checked)
            tryCompare(setSpy, "count", 1)
            tryVerify(() => !app.page.settings.pending && app.page.settings.getCall === 0, 2000, "the read answered")
            verify(row.checked, "the door still holds on")
            compare(doorArtwork(), true)
            compare(child(app, "deleteArtworkRow").value, "Admin only")

            // An admin again: ok clears what was learned.
            verify(RomsManage.mockRole("admin"))
            keyClick(Qt.Key_Return)
            tryCompare(setSpy, "count", 2)
            tryVerify(() => !app.page.settings.pending)
            verify(!row.checked)
            compare(child(app, "deleteArtworkRow").value, "", "an ok clears what was learned")
            verify(!child(app, "deleteArtworkRow").dimmed)
            verify(!child(app, "artworkProblem").visible)
        }

        // A guest never reaches the tab's rows: the frame's not-allowed page, the focus on the pill.
        function test_a_guest_gets_the_not_allowed_page() {
            verify(RomsManage.mockRole("guest"))
            const app = openSettings()
            tryCompare(app.page, "condition", "not-allowed")
            verify(!child(app, "artworkRow").enabled, "the rows are not reachable")
            verify(child(app, "tabBar").activeFocus)
            compare(child(app, "stateSentence").text, "This profile can't use ROM Manager.")
        }

        // ---- Delete downloaded artwork ------------------------------------------------------------

        // The door's entries that still have art, asked fresh.
        function entriesWithArt() {
            const call = RomsManage.listEntries({}, 0, 100)
            tryVerify(() => entriesSpy.signalArguments.some(a => a[0] === call), 2000, "the door listed the entries")
            return entriesSpy.signalArguments.find(a => a[0] === call)[2].filter(e => e.art !== "").length
        }

        // The row is on the focus, with nothing asked of the door yet.
        function onDeleteRow(app) {
            const remove = child(app, "deleteArtworkRow")
            settled(app)
            keyClick(Qt.Key_Down)
            verify(remove.activeFocus, "the delete row has the focus")
            return remove
        }

        // For an admin the row is live and has no value; A opens the confirm card with Cancel focused, the door is
        // not asked, and the card has the design's words, the dangerFill Delete and the hints Select and Cancel.
        function test_a_opens_the_confirm_card() {
            const app = openSettings()
            const remove = onDeleteRow(app)
            compare(remove.label, "Delete downloaded artwork")
            verify(!remove.dimmed)
            compare(remove.value, "")
            compare(hintTexts(app).join("|"), "Change|Tabs")
            const dialog = child(app, "artworkDialog")
            verify(!dialog.shown)
            const calls = [getSpy.count, setSpy.count, locationsSpy.count]
            keyClick(Qt.Key_Return)
            tryVerify(() => dialog.shown, 2000, "A opened the card")
            verify(child(app, "artworkCancel").activeFocus, "Cancel has the focus")
            compare(child(app, "artworkDialogTitle").text, "Delete downloaded artwork?")
            compare(child(app, "artworkDialogDetail").text, "The pictures are removed from this console. Your games are not touched.")
            compare(child(app, "artworkCancelLabel").text, "Cancel")
            compare(child(app, "artworkDeleteLabel").text, "Delete")
            compare(child(app, "artworkDelete").color, Theme.dangerFill, "Delete is a danger pill")
            verify(child(app, "artworkCancel").color !== Theme.dangerFill)
            compare(hintTexts(app).join("|"), "Select|Cancel", "the hint bar names the card's keys")
            compare(deleteSpy.count, 0, "opening asks nothing")
            compare([getSpy.count, setSpy.count, locationsSpy.count].join(), calls.join())

            // A modal: Down and Up move nothing under it, Right and Left move between its buttons.
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Up)
            verify(child(app, "artworkCancel").activeFocus, "the page under it did not move")
            keyClick(Qt.Key_Right)
            verify(child(app, "artworkDelete").activeFocus)
            keyClick(Qt.Key_Left)
            verify(child(app, "artworkCancel").activeFocus)
        }

        // Cancel and Back close the card with nothing asked and the focus on the row.
        // Back at the tab root leaves nothing, so it is silent (04 §5.6); in the confirm card it sounds.
        function test_back_at_the_tab_root_is_silent() {
            const app = openSettings()
            const remove = onDeleteRow(app)
            const backs = soundLog.backs()
            for (const key of [Qt.Key_Escape, Qt.Key_Backspace, Qt.Key_Left]) {
                keyClick(key)
                verify(remove.activeFocus, "the focus stays after key " + key)
                compare(soundLog.backs(), backs, "key " + key)
            }
            keyClick(Qt.Key_Return)
            tryVerify(() => child(app, "artworkDialog").shown)
            keyClick(Qt.Key_Escape)
            compare(soundLog.backs(), backs + 1)
        }

        function test_cancel_and_back_close_the_card_with_the_focus_on_the_row() {
            const app = openSettings()
            const remove = onDeleteRow(app)
            const dialog = child(app, "artworkDialog")
            keyClick(Qt.Key_Return)
            tryVerify(() => dialog.shown)
            keyClick(Qt.Key_Return)                     // Cancel
            tryVerify(() => !dialog.shown, 2000, "Cancel closed it")
            verify(remove.activeFocus, "the focus is back on the row")
            compare(remove.value, "")
            compare(hintTexts(app).join("|"), "Change|Tabs")

            keyClick(Qt.Key_Return)
            tryVerify(() => dialog.shown)
            keyClick(Qt.Key_Back)
            tryVerify(() => !dialog.shown, 2000, "Back closed it")
            verify(remove.activeFocus, "the focus is back on the row")

            keyClick(Qt.Key_Return)
            tryVerify(() => dialog.shown)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Back)                       // Back is Cancel from the Delete button too
            tryVerify(() => !dialog.shown)
            verify(remove.activeFocus)
            wait(50)
            compare(deleteSpy.count, 0, "nothing was asked of the door")
        }

        // Delete asks DeleteArtwork once, the art goes (the entries stay), and the row says "Deleted"; a repeat is the
        // same, and the answer clears when the tab is opened again.
        function test_delete_asks_the_door_once_and_the_row_says_deleted() {
            RomsManage.mockPut([{ id: "00000000000000000000000000000001", art: "c0ver1" }])
            const app = openSettings()
            const remove = onDeleteRow(app)
            const dialog = child(app, "artworkDialog")
            verify(entriesWithArt() > 0, "the collection has art to begin with")
            keyClick(Qt.Key_Return)
            tryVerify(() => dialog.shown)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)                     // Delete
            tryVerify(() => !dialog.shown, 2000, "the card closed")
            tryCompare(deleteSpy, "count", 1)
            compare(deleteSpy.signalArguments[0][1], "ok")
            tryCompare(remove, "value", "Deleted")
            verify(remove.activeFocus, "the focus is on the row")
            verify(!remove.dimmed, "an admin can do it again")
            compare(entriesWithArt(), 0, "the door holds no art")
            compare(hintTexts(app).join("|"), "Change|Tabs")

            keyClick(Qt.Key_Return)
            tryVerify(() => dialog.shown)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(deleteSpy, "count", 2)
            tryCompare(remove, "value", "Deleted")

            const tabs = child(app, "tabBar")
            tabs.currentIndex = 0
            tabs.currentIndex = 2
            tryCompare(app.page, "title", "Settings")
            compare(child(app, "deleteArtworkRow").value, "", "a new visit starts clean")
        }

        // While the call is open the row says "Deleting…", is dimmed and asks nothing more; the answer replaces it.
        function test_delete_in_flight_says_deleting_and_takes_no_second_call() {
            const app = openSettings()
            const remove = onDeleteRow(app)
            const settings = app.page.settings
            RomsManage.mockHold("DeleteArtwork", true)
            verify(settings.deleteArtwork(), "the first ask is made")
            compare(remove.value, "Deleting…")
            verify(remove.dimmed)
            compare(hintTexts(app).join("|"), "Tabs", "a dimmed row names no A")
            verify(!settings.deleteArtwork(), "a second ask is refused while one is open")
            keyClick(Qt.Key_Return)
            verify(!child(app, "artworkDialog").shown, "a dimmed row opens no card")
            RomsManage.mockHold("DeleteArtwork", false)
            tryCompare(remove, "value", "Deleted")
            compare(deleteSpy.count, 1, "one call")
            verify(!remove.dimmed)
        }

        // A refusal of a standard profile: "Admin only", the row dimmed, the cue and no card on A, no A on the hint bar.
        function test_a_refused_delete_says_admin_only_and_dims_the_row() {
            verify(RomsManage.mockRole("standard"))
            const app = openSettings()
            const remove = onDeleteRow(app)
            const dialog = child(app, "artworkDialog")
            verify(!remove.dimmed, "nothing says no before the door does")
            keyClick(Qt.Key_Return)
            tryVerify(() => dialog.shown)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(deleteSpy, "count", 1)
            compare(deleteSpy.signalArguments[0][1], "not-allowed")
            tryCompare(remove, "value", "Admin only")
            verify(remove.dimmed)
            verify(remove.activeFocus)
            compare(hintTexts(app).join("|"), "Tabs")
            keyClick(Qt.Key_Return)
            wait(50)
            verify(!dialog.shown, "a dimmed row opens no card")
            compare(deleteSpy.count, 1, "and asks nothing")
        }

        // Any other refusal or a failure: "Could not delete", the row stays live to try again.
        function test_a_failed_delete_says_so_and_stays_live() {
            const app = openSettings()
            const remove = onDeleteRow(app)
            const dialog = child(app, "artworkDialog")
            for (const status of ["failed", "rate-limited", "busy"]) {
                deleteSpy.clear()
                RomsManage.mockFail("DeleteArtwork", status)
                keyClick(Qt.Key_Return)
                tryVerify(() => dialog.shown)
                keyClick(Qt.Key_Right)
                keyClick(Qt.Key_Return)
                tryCompare(deleteSpy, "count", 1)
                compare(deleteSpy.signalArguments[0][1], status)
                tryCompare(remove, "value", "Could not delete", 2000, status)
                verify(!remove.dimmed, status + ": the row stays live")
                verify(remove.activeFocus)
            }
            RomsManage.mockFail("DeleteArtwork", "")
            keyClick(Qt.Key_Return)
            tryVerify(() => dialog.shown)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(remove, "value", "Deleted", 2000, "a new try clears the old word")
        }

        // A reply of another call than the open one is dropped.
        function test_a_late_delete_reply_is_dropped() {
            const app = openSettings()
            const settings = app.page.settings
            settled(app)
            RomsManage.deleteArtworkFinished(settings.deleteCall + 100, "not-allowed")
            compare(settings.deleteResult, "")
            verify(!settings.notAdmin)
        }

        // ---- the storage figures ------------------------------------------------------------------

        // Games, Space used and Free space from ListLocations' `internal`; EntriesChanged and LocationsChanged read them
        // again while the tab is open.
        function test_storage_figures_follow_the_door() {
            const app = openSettings()
            settled(app)
            compare(child(app, "storageGames").label, "Games")
            compare(child(app, "storageGames").value, "4", "the games: the entries that have a system")
            compare(child(app, "storageUsed").label, "Space used")
            compare(child(app, "storageUsed").value, Format.bytes(app.page.library.bytes))
            compare(child(app, "storageFree").label, "Free space")
            compare(child(app, "storageFree").value, "68.7 GB")

            RomsManage.mockClear()
            tryCompare(child(app, "storageGames"), "value", "0")
            compare(child(app, "storageUsed").value, "0 bytes")

            const reads = locationsSpy.count
            verify(RomsManage.mockFire("locations-changed"))
            tryVerify(() => locationsSpy.count > reads, 2000, "LocationsChanged reads again")
        }

        // The call failing, or no `internal` record: "–" in place of each figure, nothing hidden and no caption.
        function test_storage_shows_a_dash_when_it_cannot_be_read() {
            RomsManage.mockFail("ListLocations", "failed")
            const app = openSettings()
            tryVerify(() => locationsSpy.count >= 1)
            for (const name of ["storageGames", "storageUsed", "storageFree"]) {
                verify(child(app, name).visible, name + " stays")
                compare(child(app, name).value, "–")
            }
            verify(!child(app, "artworkProblem").visible)

            RomsManage.mockFail("ListLocations", "")
            verify(RomsManage.mockFire("locations-changed"))
            tryCompare(child(app, "storageGames"), "value", "4")

            // An answer without `internal` reads the same.
            const settings = app.page.settings
            settings.readStorage()
            RomsManage.listLocationsFinished(settings.locationsCall, "ok", [{ id: "0123456789abcdef0123456789abcdef", entries: 3 }])
            compare(child(app, "storageGames").value, "–")
        }

        // ---- the entries that need a system (RUY-1907, ADR-048 A20 point 8) ---------------------------

        // The mock's own entry that needs a system, and `n` more (ids "f000...<from>"): the pile.
        readonly property string mockPileId: "e5000000000000000000000000000005"
        function pileIds(n, from) {
            const ids = []
            for (let i = 0; i < n; ++i)
                ids.push("f" + String(from + i).padStart(31, "0"))
            return ids
        }
        function pile(n) {
            RomsManage.mockPut(pileIds(n, 1).map(id => ({ id: id, title: "file-" + id.slice(-4), system: "" })))
        }

        // The remove row has the focus (the switch, Delete downloaded artwork, then it).
        function onRemoveRow(app) {
            settled(app)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            const row = child(app, "removeNeedsSystemRow")
            verify(row.activeFocus, "the remove row has the focus")
            return row
        }

        // The shell has an open request that asks to delete `count` ids, and the ids it asks for.
        function askedIds() {
            tryVerify(() => RomsManage.mockOpenRequest() !== "", 2000, "the shell is asked (its card is the confirm)")
            const open = RomsManage.mockOpenAction()
            compare(open.action, "delete")
            return open.ids
        }

        // 4 games and 22 entries that need a system: the games count only the first, the pile has its own line, and an
        // empty pile has none (nor the remove row).
        function test_settings_counts_games_and_the_pile_apart() {
            pile(21)
            const app = openSettings()
            settled(app)
            compare(child(app, "storageGames").label, "Games")
            tryCompare(child(app, "storageGames"), "value", "4")
            const line = child(app, "storageNeedsSystem")
            verify(line.visible)
            compare(line.label, "Needs a system")
            tryCompare(line, "value", "22")
            verify(child(app, "removeNeedsSystemRow").visible)

            RomsManage.mockRemove(pileIds(21, 1))
            tryCompare(line, "value", "1")
            RomsManage.mockPut([{ id: mockPileId, system: "nes" }])             // the last one gets a system
            tryVerify(() => !line.visible, 2000, "an empty pile shows no line")
            verify(!child(app, "removeNeedsSystemRow").visible, "and no remove row")
            compare(child(app, "storageGames").value, "5")
        }

        // RUY-2235: the pile is everywhere, so its count is too; the storage figures are the console's own.
        function test_the_pile_counts_the_files_on_a_drive_too() {
            pile(3)
            verify(RomsManage.mockFire("drive-location", { state: "present", ids: pileIds(2, 1).concat("a1000000000000000000000000000001") }))
            const app = openSettings()
            settled(app)
            tryCompare(child(app, "storageNeedsSystem"), "value", "4")
            compare(child(app, "storageGames").value, "3", "the fourth game is on the drive")
            verify(RomsManage.mockFire("drive-location", { state: "absent", ids: pileIds(3, 1) }))
            tryCompare(child(app, "storageGames"), "value", "4")
            compare(child(app, "storageNeedsSystem").value, "4", "unplugged, they still need one")
        }

        // Admin: A asks Delete for the whole pile and the shell asks the player (the mock's open request is its card); the
        // row says Removing… and is dimmed meanwhile; the player's no changes nothing and says nothing; the yes removes the
        // files, the line goes, the games stay and the focus stays on the row, which says Removed.
        function test_remove_all_asks_delete_and_the_shells_card_decides() {
            pile(21)
            const app = openSettings()
            const row = onRemoveRow(app)
            compare(row.label, "Remove all files that need a system")
            verify(!row.dimmed)
            compare(row.value, "")
            compare(hintTexts(app).join("|"), "Change|Tabs")
            keyClick(Qt.Key_Return)
            let ids = askedIds()
            compare(ids.length, 22, "the card names the pile")
            compare(ids.slice().sort(), pileIds(21, 1).concat([mockPileId]).sort(), "every file that needs a system, nothing else")
            compare(row.value, "Removing…")
            verify(row.dimmed)
            verify(RomsManage.mockAnswer("cancelled"))
            tryCompare(row, "value", "", 2000, "the player's no says nothing")
            verify(!row.dimmed)
            compare(child(app, "storageNeedsSystem").value, "22", "nothing was deleted")
            verify(row.activeFocus)

            keyClick(Qt.Key_Return)
            ids = askedIds()
            compare(ids.length, 22)
            verify(RomsManage.mockAnswer("ok"))
            tryCompare(row, "value", "Removed")
            tryVerify(() => !child(app, "storageNeedsSystem").visible, 2000, "the line goes with the pile")
            compare(child(app, "storageGames").value, "4", "the games stay")
            verify(row.visible && row.activeFocus, "the focus stays on the row, which says what happened")
            compare(removeSpy.count, 2, "one Delete per ask")
        }

        // A profile that is no admin: Delete answers not-allowed before any request exists, so the shell draws no card; the
        // row says Admin only, is dimmed, and a second A plays the error cue and asks nothing.
        function test_remove_all_is_refused_before_any_card_for_a_standard_profile() {
            verify(RomsManage.mockRole("standard"))
            const app = openSettings()
            const row = onRemoveRow(app)
            compare(row.value, "", "nothing says it is not an admin before the door does")
            keyClick(Qt.Key_Return)
            tryCompare(row, "value", "Admin only")
            compare(RomsManage.mockOpenRequest(), "", "no request, so no card")
            compare(removeSpy.signalArguments[0][1], "not-allowed")
            verify(row.dimmed)
            compare(hintTexts(app).join("|"), "Tabs", "a dimmed row names no A")
            const asked = removeSpy.count
            keyClick(Qt.Key_Return)
            wait(100)
            compare(removeSpy.count, asked, "the second A asks nothing")
            compare(RomsManage.mockOpenRequest(), "")
            compare(child(app, "deleteArtworkRow").value, "Admin only", "the other admin row learned it too")
        }

        // Delete takes at most 500 ids: a pile of 1203 is three asks (500, 500, 203), each after the player confirmed the one
        // before.
        function test_a_large_pile_goes_in_chunks_of_at_most_500() {
            pile(1202)
            const app = openSettings()
            const row = onRemoveRow(app)
            tryCompare(child(app, "storageNeedsSystem"), "value", (1203).toLocaleString(Qt.locale(), "f", 0))
            keyClick(Qt.Key_Return)
            const sizes = []
            for (let i = 0; i < 3; ++i) {
                sizes.push(askedIds().length)
                verify(RomsManage.mockAnswer("ok"))
                if (i < 2)
                    tryVerify(() => RomsManage.mockOpenRequest() !== "", 2000, "the next chunk is asked")
            }
            compare(sizes, [500, 500, 203])
            tryCompare(row, "value", "Removed")
            compare(removeSpy.count, 3)
            verify(removeSpy.signalArguments.every(a => a[1] === "ok"))
            tryVerify(() => !child(app, "storageNeedsSystem").visible, 2000, "the pile is empty")
        }

        // The player's no on the second chunk stops the removal: no third ask, the rest stays.
        function test_a_no_stops_the_chunks() {
            pile(1202)
            const app = openSettings()
            const row = onRemoveRow(app)
            keyClick(Qt.Key_Return)
            compare(askedIds().length, 500)
            verify(RomsManage.mockAnswer("ok"))
            tryVerify(() => RomsManage.mockOpenRequest() !== "")
            compare(askedIds().length, 500)
            verify(RomsManage.mockAnswer("cancelled"))
            tryCompare(row, "value", "")
            compare(RomsManage.mockOpenRequest(), "", "no third ask after a no")
            compare(removeSpy.count, 2)
            tryCompare(child(app, "storageNeedsSystem"), "value", (703).toLocaleString(Qt.locale(), "f", 0))
        }

        // The door failing: the row says so, stays live, and the next try goes through.
        function test_a_failed_removal_says_so_and_can_be_tried_again() {
            const app = openSettings()
            const row = onRemoveRow(app)
            RomsManage.mockFail("Delete", "failed")
            keyClick(Qt.Key_Return)
            tryCompare(row, "value", "Could not remove")
            verify(!row.dimmed, "the row stays live")
            compare(RomsManage.mockOpenRequest(), "")
            RomsManage.mockFail("Delete", "")
            keyClick(Qt.Key_Return)
            askedIds()
            verify(RomsManage.mockAnswer("ok"))
            tryCompare(row, "value", "Removed")
        }

        // The needs-system line, the remove row and its outcomes in Turkish.
        function test_the_needs_system_rows_speak_turkish() {
            const app = openSettings()
            const row = onRemoveRow(app)
            hooks.setLanguage("tr")
            tryCompare(app.page, "title", "Ayarlar")
            compare(row.label, "Sistem gerektiren tüm dosyaları kaldır")
            compare(child(app, "storageNeedsSystem").label, "Sistem gerekiyor")
            keyClick(Qt.Key_Return)
            askedIds()
            compare(row.value, "Kaldırılıyor…")
            verify(RomsManage.mockAnswer("ok"))
            tryCompare(row, "value", "Kaldırıldı")
            RomsManage.mockPut([{ id: mockPileId, title: "again", system: "" }])
            RomsManage.mockFail("Delete", "failed")
            keyClick(Qt.Key_Return)
            tryCompare(row, "value", "Kaldırılamadı")
        }

        // ---- the keys -----------------------------------------------------------------------------

        // Down walks the switch, Delete and the fact rows (the pane scrolls with the focus); Up from the switch goes to
        // the tab pill and Down returns to it.
        function test_focus_order_and_the_way_to_the_tab_pill() {
            const app = openSettings()
            const tabs = child(app, "tabBar")
            settled(app)
            verify(child(app, "artworkRow").activeFocus)
            keyClick(Qt.Key_Down)
            verify(child(app, "deleteArtworkRow").activeFocus)
            keyClick(Qt.Key_Up)
            verify(child(app, "artworkRow").activeFocus)
            keyClick(Qt.Key_Up)
            verify(tabs.activeFocus, "Up from the first row goes to the tab pill")
            verify(!child(app, "artworkRow").activeFocus)
            keyClick(Qt.Key_Down)
            verify(child(app, "artworkRow").activeFocus, "Down returns to the row it left")
            keyClick(Qt.Key_Back)
            verify(child(app, "artworkRow").activeFocus, "Back at a tab root does nothing")
            compare(tabs.currentIndex, 2)
        }

        // The column is laid out again whenever the off note or the refusal caption shows or hides (a real window left
        // the pane one row high without it; offscreen the layout always works, so the calls are counted), and the
        // view holds every row up to the last one that fits.
        function test_the_pane_is_laid_out_again_when_a_note_comes_or_goes() {
            const app = openSettings()
            const page = app.page
            const pane = child(app, "settingsPane")
            settled(app)
            tryVerify(() => page.reflows >= 1, 2000, "laid out when the tab opened")
            let seen = page.reflows
            row_toggle(app)
            tryVerify(() => !page.settings.pending)
            tryVerify(() => page.reflows > seen, 2000, "the off note came: laid out again")
            verify(child(app, "artworkOffNote").visible)
            verify(pane.viewport.height > child(app, "artworkRow").height * 2, "the view holds more than the switch row")
            seen = page.reflows
            RomsManage.mockFail("SetSetting", "failed")
            row_toggle(app)
            tryVerify(() => page.reflows > seen, 2000, "the caption came: laid out again")
            verify(child(app, "artworkProblem").visible)
            verify(pane.viewport.height > child(app, "deleteArtworkRow").y, "the Delete row is in the view")
        }

        function row_toggle(app) {
            child(app, "artworkRow").toggle()
        }

        // The credits are owed to the player: with the focus on the last fact the whole note is inside the pane's view,
        // at 1080p and at 720p.
        function test_the_credits_note_scrolls_into_view() {
            for (const size of [{ w: 1920, h: 1080 }, { w: 1280, h: 720 }]) {
                init()
                const app = openSettings(size.w, size.h)
                settled(app)
                const pane = child(app, "settingsPane")
                const note = child(app, "creditsNote")
                for (let i = 0; i < 6; ++i)
                    keyClick(Qt.Key_Down)
                verify(child(app, "storageFree").activeFocus, "the last fact has the focus")
                tryVerify(() => note.mapToItem(pane.viewport, 0, note.height).y <= pane.viewport.height + 0.5,
                          2000, size.h + ": the whole credits note is in view")
                app.destroy()
            }
        }

        // ---- Turkish ------------------------------------------------------------------------------

        function test_the_tab_speaks_turkish() {
            verify(RomsManage.mockRole("standard"))
            const app = openSettings()
            settled(app)
            keyClick(Qt.Key_Return)                         // the refusal: its caption and "Admin only"
            tryVerify(() => child(app, "artworkProblem").visible)
            hooks.setLanguage("tr")
            tryCompare(app.page, "title", "Ayarlar")
            compare(child(app, "artworkRow").label, "Görselleri ve oyun bilgilerini indir")
            compare(child(app, "artworkNote").text, "Görseller, oyunun adına göre çevrimiçi aranır. Dosyalarınız konsoldan hiç çıkmaz.")
            compare(child(app, "artworkProblem").text, "Bu değiştirilemedi. Yeniden deneyin.")
            compare(child(app, "deleteArtworkRow").label, "İndirilen görselleri sil")
            compare(child(app, "deleteArtworkRow").value, "Yalnızca yönetici")
            compare(child(app, "storageLabel").text, "Depolama")
            compare(child(app, "storageGames").label, "Oyunlar")
            compare(child(app, "storageUsed").label, "Kullanılan alan")
            compare(child(app, "storageFree").label, "Boş alan")
            tryCompare(child(app, "storageFree"), "value", "68,7 GB")   // the figures follow the language too
            compare(child(app, "creditsLabel").text, "Katkılar")
            compare(child(app, "creditsNote").text, "Oyun adları ve bölgeleri libretro veritabanından gelir (CC BY-SA 4.0).")
            compare(hintTexts(app).join("|"), "Değiştir|Sekmeler")
            RomsManage.mockReset()
            child(app, "artworkRow").forceActiveFocus()
            keyClick(Qt.Key_Return)
            tryCompare(child(app, "artworkOffNote"), "text", "Bu kapalıyken oyunlar ad, bölge ya da görselle eşleştirilmez.")
        }

        // The confirm card and the row's answers in Turkish (the design board's words).
        function test_the_delete_card_speaks_turkish() {
            const app = openSettings()
            const remove = onDeleteRow(app)
            hooks.setLanguage("tr")
            tryCompare(app.page, "title", "Ayarlar")
            keyClick(Qt.Key_Return)
            tryVerify(() => child(app, "artworkDialog").shown)
            compare(child(app, "artworkDialogTitle").text, "İndirilen görseller silinsin mi?")
            compare(child(app, "artworkDialogDetail").text, "Görseller bu konsoldan kaldırılır. Oyunlarınıza dokunulmaz.")
            compare(child(app, "artworkCancelLabel").text, "İptal")
            compare(child(app, "artworkDeleteLabel").text, "Sil")
            compare(hintTexts(app).join("|"), "Seç|İptal")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(remove, "value", "Silindi")
            RomsManage.mockFail("DeleteArtwork", "failed")
            keyClick(Qt.Key_Return)
            tryVerify(() => child(app, "artworkDialog").shown)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(remove, "value", "Silinemedi")
        }

        // ---- the shots ----------------------------------------------------------------------------

        // The tab in its four looks, EN and TR, at 1080p and 720p: admin on, admin off, a standard profile after the
        // refusal (Admin only, the caption), and a refused change (admin, the door failing).
        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const setups = [
                { name: "settings-on", prepare: () => {}, act: false },
                { name: "settings-off", prepare: () => {}, act: true },
                { name: "settings-standard", prepare: () => RomsManage.mockRole("standard"), act: true },
                { name: "settings-refused", prepare: () => RomsManage.mockFail("SetSetting", "failed"), act: true },
                // The focus on the last fact: the pane has scrolled, the Credits group and its note are in view.
                { name: "settings-end", prepare: () => {}, act: false, end: true, only1080: true },
                // The focus on the delete row, live for an admin: the hint bar names A Change (RUY-1842).
                { name: "settings-delete", prepare: () => {}, act: false, onDelete: true, only1080: true },
                // The confirm card, Cancel focused (the design board's "Settings · Delete downloaded artwork confirm").
                { name: "settings-delete-confirm", prepare: () => {}, act: false, onDelete: true, confirm: true },
                // The row after a standard profile was refused: Admin only, dimmed, no A on the hint bar.
                { name: "settings-delete-refused", prepare: () => RomsManage.mockRole("standard"), act: false, onDelete: true, confirm: true, refuse: true, only1080: true },
                // The row after Delete: "Deleted".
                { name: "settings-delete-done", prepare: () => {}, act: false, onDelete: true, confirm: true, accept: true, only1080: true },
                // 4 games and 22 files that need a system (RUY-1907): the focus on the remove row, then on the Needs a system line,
                // then the row after A (Removing…, the shell's card is up over the app) and after a standard profile's refusal.
                { name: "settings-needs-row", prepare: () => pile(21), act: false, downs: 2, stop: "removeNeedsSystemRow" },
                { name: "settings-needs-line", prepare: () => pile(21), act: false, downs: 4, stop: "storageNeedsSystem" },
                { name: "settings-needs-removing", prepare: () => pile(21), act: false, downs: 2, stop: "removeNeedsSystemRow", press: "removing", only1080: true },
                { name: "settings-needs-refused", prepare: () => { pile(21); RomsManage.mockRole("standard") }, act: false, downs: 2, stop: "removeNeedsSystemRow", press: "refused", only1080: true }
            ]
            for (const size of [{ w: 1920, h: 1080, tag: "1080" }, { w: 1280, h: 720, tag: "720" }]) {
                for (const setup of setups) {
                    if (setup.only1080 && size.tag !== "1080")
                        continue
                    init()
                    setup.prepare()
                    const app = openSettings(size.w, size.h)
                    settled(app)
                    verify(child(app, "artworkRow").activeFocus)
                    if (setup.act) {
                        keyClick(Qt.Key_Return)
                        tryVerify(() => !app.page.settings.pending)
                        tryVerify(() => getSpy.count >= 1)
                    }
                    if (setup.onDelete) {
                        keyClick(Qt.Key_Down)
                        verify(child(app, "deleteArtworkRow").activeFocus)
                        compare(hintTexts(app).join("|"), "Change|Tabs")
                    }
                    for (let i = 0; i < (setup.downs ?? 0); ++i)
                        keyClick(Qt.Key_Down)
                    if (setup.stop)
                        verify(child(app, setup.stop).activeFocus, setup.stop + " has the focus")
                    if (setup.press) {
                        keyClick(Qt.Key_Return)
                        if (setup.press === "removing")
                            tryVerify(() => RomsManage.mockOpenRequest() !== "", 2000, "the shell is asked")
                        else
                            tryCompare(child(app, "removeNeedsSystemRow"), "value", "Admin only")
                    }
                    if (setup.confirm) {
                        keyClick(Qt.Key_Return)
                        tryVerify(() => child(app, "artworkDialog").shown)
                        verify(child(app, "artworkCancel").activeFocus)
                        if (setup.refuse || setup.accept) {
                            keyClick(Qt.Key_Right)
                            keyClick(Qt.Key_Return)
                            tryVerify(() => !child(app, "artworkDialog").shown)
                            tryCompare(child(app, "deleteArtworkRow"), "value", setup.refuse ? "Admin only" : "Deleted")
                        }
                    }
                    if (setup.end) {
                        for (let i = 0; i < 6; ++i)
                            keyClick(Qt.Key_Down)
                        verify(child(app, "storageFree").activeFocus)
                    }
                    for (const lang of ["en", "tr"]) {
                        hooks.setLanguage(lang)
                        tryCompare(app.page, "title", lang === "en" ? "Settings" : "Ayarlar")
                        wait(300)                                    // the focus fade and the switch's glide settle
                        grabImage(app).save(shotsDir + "/rommanager-" + setup.name + "-" + lang + "-" + size.tag + ".png")
                    }
                    app.destroy()
                    wait(50)
                }
            }
        }
    }
}
