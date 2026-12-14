import QtQuick
import QtTest
import RuyaKit
import RuyaPlatform
import RomManager

// The ROM Manager's Settings tab (RUY-1412, RM-4): the artwork switch (optimistic, sprung back on a refusal, one call
// at a time), the roles, Delete downloaded artwork (dimmed until DeleteArtwork is served), the storage figures and
// the credits, on the mock backends. The screenshots (EN and TR, 720p and 1080p) are `dev.ps1 shots`'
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
    SignalSpy { id: locationsSpy; target: RomsManage; signalName: "listLocationsFinished" }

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

        // A row that does something says Change; the dimmed delete row and the facts name no A (the resolver, ADR-054): Tabs only.
        function test_only_a_row_that_acts_says_change() {
            const app = openSettings()
            settled(app)
            verify(child(app, "artworkRow").activeFocus)
            compare(hintTexts(app).join("|"), "Change|Tabs")
            keyClick(Qt.Key_Down)
            verify(child(app, "deleteArtworkRow").activeFocus, "the dimmed delete row is a stop")
            verify(child(app, "deleteArtworkRow").dimmed)
            compare(hintTexts(app).join("|"), "Tabs", "a dimmed row names no A")
            keyClick(Qt.Key_Down)
            verify(child(app, "storageGames").activeFocus)
            compare(hintTexts(app).join("|"), "Tabs", "a fact names no A")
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
            verify(remove.dimmed)
            compare(remove.value, "Not available yet", "nothing says it is not an admin before the door does")
            compare(child(app, "storageGames").value, "5", "the facts are read as they are")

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
            compare(child(app, "deleteArtworkRow").value, "Not available yet")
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

        // Dimmed, still a stop, with its reason as the value; A asks nothing of the door and opens nothing.
        function test_delete_row_is_dimmed_and_does_nothing() {
            const app = openSettings()
            const remove = child(app, "deleteArtworkRow")
            settled(app)
            compare(remove.label, "Delete downloaded artwork")
            verify(remove.dimmed)
            compare(remove.value, "Not available yet")
            keyClick(Qt.Key_Down)
            verify(remove.activeFocus, "a dimmed row still takes the focus")
            compare(hintTexts(app).join("|"), "Tabs", "nothing here for A to do")
            const calls = [getSpy.count, setSpy.count, locationsSpy.count]
            keyClick(Qt.Key_Return)
            wait(50)
            compare([getSpy.count, setSpy.count, locationsSpy.count].join(), calls.join(), "the door was not asked")
            verify(remove.activeFocus, "no dialog took the focus")
            verify(child(app, "artworkRow").checked, "the switch is untouched")
        }

        // ---- the storage figures ------------------------------------------------------------------

        // Games, Space used and Free space from ListLocations' `internal`; EntriesChanged and LocationsChanged read them
        // again while the tab is open.
        function test_storage_figures_follow_the_door() {
            const app = openSettings()
            settled(app)
            compare(child(app, "storageGames").label, "Games")
            compare(child(app, "storageGames").value, "5")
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
            tryCompare(child(app, "storageGames"), "value", "5")

            // An answer without `internal` reads the same.
            const settings = app.page.settings
            settings.readStorage()
            RomsManage.listLocationsFinished(settings.locationsCall, "ok", [{ id: "0123456789abcdef0123456789abcdef", entries: 3 }])
            compare(child(app, "storageGames").value, "–")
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
                for (let i = 0; i < 4; ++i)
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
                // The focus on the dimmed delete row: the hint bar names Tabs only, no A (RUY-1734).
                { name: "settings-delete", prepare: () => {}, act: false, onDelete: true, only1080: true }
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
                        compare(hintTexts(app).join("|"), "Tabs")
                    }
                    if (setup.end) {
                        for (let i = 0; i < 4; ++i)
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
