import QtQuick
import QtTest
import RuyaShell
import "ItemTexts.js" as ItemTexts

// RUY-1986 (04 §5.10, 02 §1.8 "A port that needs your copy"): a .play port with requires.rom against the mock Library's
// "romports" scenario. Lanternfall DX has two matches (several: Europe, USA), Tiny Tanks DX one (has), Pong Remix none
// (needs), Blip Quest DX one on an absent drive (absent). One test per header state (the badge, the button, where the focus
// is, the line), the card's pill and Accept, the Your copy and Games that use this copy rows (focus order, Accept opens the
// other page, Back returns to the row), the import sheet from the page and the live switch to has. Signs in as Ada (p2,
// standard); the guest is Sam (p3). Mock profiles: p1 Player One (admin, PIN 1234), p2 Ada, p3 Sam (guest role).
Item {
    id: host
    width: 1280
    height: 720

    Component { id: copyStateComponent; PortCopyState {} }
    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    SignalSpy { id: launchSpy; target: Library; signalName: "launchRequested" }
    SignalSpy { id: pulseSpy; signalName: "runningChanged" }
    SignalSpy { id: setSpy; target: Platform; signalName: "setPermissionFinished" }
    SignalSpy { id: entriesSpy; target: GameData; signalName: "entriesFinished" }

    // What an elided text draws (a Text's own `text` is always the whole one).
    TextMetrics { id: drawn; elide: Text.ElideRight }

    TestCase {
        id: tc
        name: "PortCopy"
        when: windowShown

        property Shell shell: null

        readonly property string dx: "flatpak:play.com.example.lanternfalldx"    // two matches
        readonly property string tanks: "flatpak:play.com.example.tinytanksdx"   // one match
        readonly property string pong: "flatpak:play.com.example.pongremix"      // none
        readonly property string blip: "flatpak:play.com.example.blipquestdx"    // one, on an absent drive
        readonly property string europe: "rom:1a2b3c4d5e6f708192a3b4c5d6e7f801"
        readonly property string usa: "rom:2b3c4d5e6f708192a3b4c5d6e7f8011a"
        readonly property string tanksRom: "rom:3c4d5e6f708192a3b4c5d6e7f8011a2b"
        readonly property string blipRom: "rom:4d5e6f708192a3b4c5d6e7f8011a2b3c"

        function find(name) { return findChild(tc.shell, name) }
        // The page on top (a game page opened from a game page stacks a second one of the same name).
        function page() { return tc.shell.slots.length > 0 ? tc.shell.slots[tc.shell.slots.length - 1].page : null }
        function line() { return find("detailPortCopy") }
        function note() { return find("detailPortNote") }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.language = "en"
            DeviceSettings.reducedMotion = false
            Library.resetMockForTests("romports")
            Session.mockReset()
            Platform.mockReset()
            GameData.mockReset()
            GameData.mockSetImportAvailable(true)           // a USB drive is plugged in (the mock's Storage has one)
            Storage.mockReset()
            ImportSession.cancel()
            launchSpy.clear()
            setSpy.clear()
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }

        function cleanup() {
            GameData.mockHoldJob(false)
            Display.setUiScale(0)
            DeviceSettings.language = "en"
            host.width = 1280
            host.height = 720
        }

        // Signs in as `id` (Ada p2 by default; the guest Sam is p3).
        function start(id) {
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            tryVerify(() => find("profileList").activeFocus, 2000, "picker has focus on start")
            Profiles.switchTo(id ?? "p2", "")
            tryCompare(Profiles, "activeProfile", id ?? "p2")
            tryVerify(() => Library.item(tc.dx).id === tc.dx, 2000, "the ports are listed")
            tryVerify(() => find("homePlay") || find("homeDetails"), 2000)
            Storage.mockPlug(["vol-stick"])
            tryVerify(() => Storage.volumes.some(v => v.id === "vol-stick" && v.mounted === true), 2000, "the mock's USB stick")
            tryVerify(() => GameData.importAvailable, 2000, "a drive is plugged in")
        }

        // Opens the port's page; the focus lands on `focusName` (the header's first button by default).
        function openPage(id, focusName) {
            tc.shell.openPage("appDetail", { id: id })
            tryCompare(tc.shell, "currentPage", "appDetail")
            const name = focusName ?? "detailPrimary"
            tryVerify(() => find(name) && find(name).activeFocus, 2000, "focus starts on " + name)
        }

        // The words of the toasts on screen and of those waiting for their turn.
        function toastTexts() {
            const out = Notifications.pending.map(t => t.text)
            for (let i = 0; i < Notifications.model.count; ++i)
                out.push(Notifications.model.get(i).text)
            return out
        }

        function visibleBadge(name) {
            const b = find(name)
            return b !== null && b.visible
        }

        function primary() { return find("detailPrimary") }

        // ---- the five states of a port with no copy ----

        function test_needs_your_copy() {
            start()
            openPage(tc.pong)
            compare(page().portCopy.copyState, "needs")
            verify(visibleBadge("detailNeedsCopy"), "the badge")
            compare(find("detailNeedsCopy").text, "Needs your copy")
            compare(primary().text, "Import from USB")
            verify(!primary().dimmed)
            compare(line().text, "It plays your own copy of Pong (CHIP-8). Import it from a USB drive.")
            verify(!find("detailPortNote").visible, "nothing under the line")
            verify(find("detailCopySection").visible, "Your copy says it too, where nothing can drop it (RUY-2153)")
            compare(find("copyRow_note").label, line().text)
            verify(!visibleBadge("detailUnavailable"))
        }

        // Until the library has read the collection a port does not say that it has no copy (RUY-2009): no badge, and Play as
        // any game's; the read turns the page to its state.
        function test_before_the_collection_is_read_nothing_is_called_missing() {
            start()
            Library.mockSetCollectionRead(false)
            tryVerify(() => Library.item(tc.pong).playRomMatches === undefined)
            verify(!PortCopy.needsCopy(tc.pong))
            verify(PortCopy.canPlay(tc.pong))
            openPage(tc.pong)
            compare(page().portCopy.copyState, "unknown")
            verify(!visibleBadge("detailNeedsCopy"))
            compare(primary().text, "Play")
            verify(!primary().dimmed)
            compare(line().text, "It plays your own copy of Pong (CHIP-8).")
            verify(!find("detailCopySection").visible)
            verify(!page().portCopy.sectionShown)
            Library.mockSetCollectionRead(true)
            tryCompare(page().portCopy, "copyState", "needs")
            tryVerify(() => primary() !== null && primary().text === "Import from USB" && primary().activeFocus, 2000)
            verify(visibleBadge("detailNeedsCopy"))
        }

        // A name is the package's own text: a "%1" in it is part of the name (TextTemplate).
        function test_a_name_with_a_place_marker_stays_a_name() {
            for (const before of [false, true]) {
                const copy = createTemporaryObject(copyStateComponent, host, { beforeInstall: before,
                    item: { play: true, playRomSystem: "chip8", playRomSystemName: "CHIP-8", playRomName: "100%1 %2", playRomMatches: [] } })
                compare(copy.statusText, "It plays your own copy of 100%1 %2 (CHIP-8). Import it from a USB drive.")
                copy.item = { play: true, playRomSystem: "chip8", playRomSystemName: "CHIP-8", playRomName: "100%1 %2" }
                compare(copy.statusText, "It plays your own copy of 100%1 %2 (CHIP-8).")
            }
        }

        function test_the_size_is_in_the_line_when_the_package_names_one() {
            start()
            openPage(tc.tanks)
            Library.mockSetRomMatches(tc.tanks, [])
            tryCompare(page().portCopy, "copyState", "needs")
            compare(line().text, "It plays your own copy of Tiny Tanks (Sega Mega Drive / Genesis · 524.3 kB). Import it from a USB drive.")
        }

        function test_no_drive_dims_import_and_it_lights_up_when_a_drive_comes() {
            start()
            GameData.mockSetImportAvailable(false)
            openPage(tc.pong)
            compare(page().portCopy.copyState, "nodrive")
            verify(primary().dimmed)
            verify(primary().activeFocus, "a dimmed Import keeps the focus")
            compare(note().text, "Plug in a USB drive first.")
            keyClick(Qt.Key_Return)
            verify(!find("detailImportSheet") || !find("detailImportSheet").shown, "Accept on a dimmed Import opens nothing")
            const verbs = []
            for (const b of ["accept", "back"]) {
                if (findChild(find("hintBar"), "hint_" + b))
                    verbs.push(b)
            }
            compare(verbs.join("|"), "back", "a dimmed button: B Back only")
            GameData.mockSetImportAvailable(true)
            tryCompare(page().portCopy, "copyState", "needs")
            verify(!primary().dimmed, "lights up live")
            verify(primary().activeFocus)
            verify(!note().visible)
        }

        function test_a_guest_has_no_import_and_the_focus_starts_on_the_gear() {
            start("p3")
            openPage(tc.pong, "detail_options")
            compare(page().portCopy.copyState, "guest")
            verify(!find("detailPrimary"), "no Play and no Import: App options is the only button")
            verify(visibleBadge("detailNeedsCopy"))
            compare(line().text, "It plays your own copy of Pong (CHIP-8). Import it from a USB drive.")
            compare(note().text, "Guests can't import games. Switch to your profile to add some.")
        }

        function test_import_opens_the_sheet_and_back_returns_to_the_button() {
            start()
            openPage(tc.pong)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("detailImportSheet") && find("detailImportSheet").shown, 2000, "the sheet opens")
            const sheet = find("detailImportSheet")
            tryCompare(sheet, "view", "preview")
            verify(sheet.activeFocus, "the sheet has the focus")
            verify(!primary().activeFocus)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !sheet.shown, 2000, "Back closes it")
            tryVerify(() => primary().activeFocus, 2000, "the focus is back on Import from USB")
            compare(tc.shell.currentPage, "appDetail")
        }

        function test_importing_then_no_match_then_the_page_turns_to_has_with_focus_on_play() {
            start()
            GameData.mockHoldJob(true)
            openPage(tc.pong)
            keyClick(Qt.Key_Return)
            const sheet = find("detailImportSheet")
            tryCompare(sheet, "view", "preview")
            keyClick(Qt.Key_Return)                                      // Import (the button has the focus)
            tryVerify(() => !sheet.shown, 4000, "the sheet closes with the job running")
            tryVerify(() => toastTexts().includes("Importing from Ruya Stick"), 2000, "the sheet's own toast (a local request answers nobody)")
            compare(Notifications.model.get(0).detail, "Follow it in ROM Manager.", "said where the ROM Manager is not in front")
            tryCompare(page().portCopy, "copyState", "importing")
            verify(primary().dimmed, "Import is dimmed while it runs")
            verify(primary().activeFocus, "and keeps the focus")
            compare(line().text, "Importing from MOCK USB · Looking at the drive…")
            // The copy in the ROM Manager's words (ImportWords), then the last step (RUY-1877).
            GameData.mockStepJob()
            GameData.mockStepJob()
            const job = GameData.jobs[0]
            verify(job.bytesDone > 0 && job.rateBps > 0 && job.etaS > 0)
            compare(line().text, "Importing from MOCK USB · " + ImportWords.figures(job.bytesDone, job.bytesTotal, job.rateBps, job.etaS).join(" · "))
            GameData.mockStepJob()
            GameData.mockStepJob()
            compare(line().text, "Importing from MOCK USB · Adding to your library…")
            // The job ends and brought nothing this port accepts.
            GameData.mockStepJob()
            tryCompare(page().portCopy, "copyState", "nomatch")
            compare(note().text, "That import had no version this game accepts.")
            compare(note().color, Theme.warningText, "in warningText")
            verify(!primary().dimmed)
            verify(primary().activeFocus, "Import is focused again")
            // A copy arrives (Library1's change): the page is has, the focus on Play in the same slot.
            Library.mockSetRomMatches(tc.pong, [tc.tanksRom])
            tryCompare(page().portCopy, "copyState", "has")
            tryCompare(primary(), "text", "Play")
            verify(primary().activeFocus, "the focus is on Play")
            verify(!note().visible, "the no-match line is gone")
            verify(!visibleBadge("detailNeedsCopy"))
        }

        // ---- the states of a port with a copy ----

        function test_has_one_copy() {
            start()
            openPage(tc.tanks)
            compare(page().portCopy.copyState, "has")
            verify(!visibleBadge("detailNeedsCopy"))
            compare(primary().text, "Play")
            verify(!primary().dimmed)
            compare(line().text, "Uses your copy of Tiny Tanks.")
            verify(!note().visible)
            // Play starts the port the plain way: no launch binding to the entry (the door's card asks the first time).
            keyClick(Qt.Key_Return)
            tryCompare(launchSpy, "count", 1)
            compare(launchSpy.signalArguments[0][0], tc.tanks)
        }

        function test_several_copies() {
            start()
            openPage(tc.dx)
            compare(page().portCopy.copyState, "several")
            compare(primary().text, "Play")
            compare(line().text, "You have 2 versions it accepts. It asks which one the first time it starts.")
        }

        // Two matches that are installations of ONE game (RUY-137 linking): the page is still *several*, and the line counts
        // the matches the port accepts, not the one game's rows (04 §5.10: Your copy has one row per holding game).
        function test_several_counts_matches_not_rows() {
            start()
            Library.linkInstallations(tc.europe, tc.usa)
            tryVerify(() => PortCopy.itemHolding(tc.usa).id === PortCopy.itemHolding(tc.europe).id, 2000, "one game holds both")
            openPage(tc.dx)
            tryCompare(page().portCopy, "copyState", "several")
            compare(line().text, "You have 2 versions it accepts. It asks which one the first time it starts.")
            compare(page().portCopy.copies.length, 1, "one row for the one holding game")
        }

        // The page of a port that needs your copy is not "closing" (it never ran, and has no Play row either): no Closing
        // button and Uninstall stays.
        function test_a_needs_page_is_not_closing_and_keeps_uninstall() {
            start()
            openPage(tc.pong)
            compare(page().portCopy.copyState, "needs")
            verify(!page().closing)
            compare(page().primaryKind, "import")
            verify(find("detailUninstall").visible, "Uninstall stays")
        }

        function test_absent_drive_dims_play_and_accept_says_why() {
            start()
            openPage(tc.blip)
            compare(page().portCopy.copyState, "absent")
            verify(visibleBadge("detailUnavailable"), "the Unavailable badge")
            verify(!visibleBadge("detailNeedsCopy"))
            verify(primary().dimmed)
            verify(primary().activeFocus, "a dimmed Play keeps the focus")
            compare(line().text, "Connect the drive with your copy of Blip Quest.")
            keyClick(Qt.Key_Return)
            tryVerify(() => toastTexts().includes("Blip Quest DX could not start"), 2000, "the toast names the game")
            const toast = Notifications.model.get(toastTexts().indexOf("Blip Quest DX could not start"))
            compare([toast.kind, toast.detail], ["warning", "Connect the drive with your copy of Blip Quest."], "and says why in the line that wraps")
            compare(launchSpy.count, 0, "nothing starts")
        }

        // The drive of the copy is known (04 §5.10): the sentence names it, unless the drive is there and the copy is gone from it.
        function test_absent_copy_names_its_drive() {
            const before = GameDrives.locations, at = "c".repeat(32)
            const drive = { id: at, kind: "drive", name: "SANDISK", size: 64e9, present: false }
            start()
            openPage(tc.blip)
            tryVerify(() => !GameDrives.reading)
            GameDrives.locations = [drive]
            Library.mockSetRomPlace([tc.blipRom], at, false)
            tryVerify(() => line().text === "Connect SANDISK, the drive with your copy of Blip Quest.", 2000, line().text)
            DeviceSettings.language = "tr"
            tryVerify(() => line().text === "Kendi Blip Quest kopyanızın bulunduğu SANDISK sürücüsünü takın.", 2000, line().text)
            DeviceSettings.language = "en"
            GameDrives.locations = [Object.assign({}, drive, { name: "%2" })]
            compare(line().text, "Connect %2, the drive with your copy of Blip Quest.")
            GameDrives.locations = [Object.assign({}, drive, { present: true })]
            compare(line().text, "Connect the drive with your copy of Blip Quest.")
            GameDrives.locations = before
        }

        function test_denied_by_a_stored_choice_for_a_hash_key() {
            start()
            Platform.refreshCapabilities()
            tryVerify(() => Platform.capabilities.length > 0)
            Platform.setPermission("p2", "play.com.example.tinytanksdx", "rom." + "ab".repeat(20), false)
            tryCompare(setSpy, "count", 1)
            compare(setSpy.signalArguments[0][3], "ok")
            openPage(tc.tanks)
            tryCompare(page().portCopy, "copyState", "denied")
            compare(primary().text, "Play")
            verify(!primary().dimmed, "Play stays enabled: the port hears cancelled and may say so")
            compare(line().text, "You didn't allow it to use your copy. Change this in Settings, Privacy, Tiny Tanks DX.")
        }

        // RUY-2202 (ADR-048 A39), the door's rule: a no refuses its own copy only. Beside an allow the page asks once which
        // copy each key is about; a copy no key is about counts as allowed only under a library key.
        function test_a_no_denies_only_while_no_copy_here_is_allowed_data() {
            return [
                { tag: "one refused, one allowed", port: tc.dx, no: [tc.usa], yes: [tc.europe], state: "several" },
                { tag: "one refused, one unset", port: tc.dx, no: [tc.usa], yes: [], state: "denied" },
                { tag: "one refused, the system allowed", port: tc.dx, no: [tc.usa], yes: ["roms.megadrive"], state: "several" },
                { tag: "both refused, all allowed", port: tc.dx, no: [tc.usa, tc.europe], yes: ["roms.all"], state: "denied" },
                { tag: "a no for a dump that is not here", port: tc.tanks, no: ["rom." + "ab".repeat(20)], yes: [tc.tanksRom], state: "has" },
                { tag: "an allow for a dump that is not here", port: tc.tanks, no: [tc.tanksRom], yes: ["rom." + "ab".repeat(20)], state: "denied" }
            ]
        }
        function test_a_no_denies_only_while_no_copy_here_is_allowed(data) {
            const ids = [tc.europe, tc.usa, tc.tanksRom].map(id => id.slice(4))
            const sizes = {}
            for (const id of ids)
                sizes[id] = 1024
            GameData.mockSetEntries(sizes)
            entriesSpy.clear()
            GameData.listEntries({ ids: ids }, 0, ids.length)
            tryCompare(entriesSpy, "count", 1)
            const entries = entriesSpy.signalArguments[0][2]
            const keyOf = k => k.startsWith("rom:") ? "rom." + entries.find(e => e.id === k.slice(4)).sha1 : k
            start()
            Platform.refreshCapabilities()
            tryVerify(() => Platform.capabilities.length > 0)
            const appId = data.port.slice("flatpak:".length)
            for (const k of data.no)
                Platform.setPermission("p2", appId, keyOf(k), false)
            for (const k of data.yes)
                Platform.setPermission("p2", appId, keyOf(k), true)
            tryCompare(setSpy, "count", data.no.length + data.yes.length)
            verify(setSpy.signalArguments.every(a => a[3] === "ok"))
            // Platform keeps the list it read last (the row before this one's, mockReset does not clear it): read this row's.
            const want = data.no.map(k => keyOf(k) + " false").concat(data.yes.map(k => keyOf(k) + " true")).sort().join()
            Platform.refreshPermissions("p2")
            tryVerify(() => Platform.permissions.map(p => p.capability + " " + p.allowed).sort().join() === want)
            const before = GameData.mockCalls().filter(c => c.op === "list").length
            openPage(data.port)
            tryVerify(() => page().portCopy.refusedOne, 2000, "the page read the choices")
            if (data.yes.length > 0)
                tryVerify(() => page().portCopy.copySha1s !== null, 2000, "and which copies they are about")
            compare(page().portCopy.copyState, data.state)
            const reads = GameData.mockCalls().filter(c => c.op === "list").slice(before).filter(c => c.filter.ids !== undefined)
            compare(reads.length, data.yes.length > 0 ? 1 : 0, "one read, and none without an allow")
        }

        // A failed read never says "denied".
        function test_a_failed_read_of_the_copies_is_not_denied() {
            start()
            Platform.refreshCapabilities()
            tryVerify(() => Platform.capabilities.length > 0)
            Platform.setPermission("p2", "play.com.example.tinytanksdx", "rom." + "ab".repeat(20), false)
            Platform.setPermission("p2", "play.com.example.tinytanksdx", "rom." + "cd".repeat(20), true)
            tryCompare(setSpy, "count", 2)
            GameData.mockFault("failed")
            entriesSpy.clear()
            openPage(tc.tanks)
            tryVerify(() => page().portCopy.refusedOne)
            tryVerify(() => entriesSpy.count > 0)
            compare(page().portCopy.copyState, "has")
        }

        function test_a_system_or_all_denial_does_not_deny_a_hash_request() {
            start()
            Platform.refreshCapabilities()
            tryVerify(() => Platform.capabilities.length > 0)
            Platform.setPermission("p2", "play.com.example.tinytanksdx", "roms.all", false)
            Platform.setPermission("p2", "play.com.example.tinytanksdx", "roms.megadrive", false)
            tryCompare(setSpy, "count", 2)
            openPage(tc.tanks)
            tryVerify(() => Platform.permissions.length === 2, 2000, "the page read them")
            compare(page().portCopy.copyState, "has", "the door answers a hash request by rom.<sha1> only")
        }

        function test_a_denial_of_another_profile_does_not_count() {
            start()
            Platform.refreshCapabilities()
            tryVerify(() => Platform.capabilities.length > 0)
            Platform.setPermission("p1", "play.com.example.tinytanksdx", "rom." + "cd".repeat(20), false)
            tryCompare(setSpy, "count", 1)
            openPage(tc.tanks)
            tryVerify(() => Platform.permissionsProfile === "p2", 2000)
            compare(page().portCopy.copyState, "has")
        }

        // ---- Your copy, Games that use this copy ----

        function test_your_copy_rows_focus_order_and_accept_and_back() {
            start()
            openPage(tc.dx)
            verify(find("detailCopySection").visible)
            const first = find("copyRow_" + tc.europe)
            const second = find("copyRow_" + tc.usa)
            verify(first && second, "one row per match")
            verify(!findChild(first, "linkRowUnavailable").visible, "a copy that is there has no badge")
            compare(findChild(first, "linkRowTitle").text, "Lanternfall")
            compare(findChild(first, "linkRowLine").text, "Europe, Rev 1 · Sega Mega Drive / Genesis", "its own dump's label, for its region")
            compare(findChild(first, "linkRowLineTail").text, " · 1 MB")
            compare(findChild(second, "linkRowLine").text, "USA, Rev 2 · Sega Mega Drive / Genesis")
            verify(first.y < second.y, "in Library1's order")
            compare(first.width, 852 * page().u)
            compare(first.height, 140 * page().u)
            // The trust row stands over the buttons (04 §5.16, until RUY-2156); Down goes to the first block, Your copy.
            keyClick(Qt.Key_Up)
            verify(find("detailTrustRow").activeFocus, "Up from Play: the trust row")
            keyClick(Qt.Key_Down)
            verify(find("detailPrimary").activeFocus)
            keyClick(Qt.Key_Down)
            verify(first.activeFocus, "Down from Play: the first Your copy row")
            const verbs = []
            for (const b of ["accept", "back"]) {
                const h = findChild(find("hintBar"), "hint_" + b)
                if (h)
                    verbs.push(b + " " + h.verb)
            }
            compare(verbs.join("|"), "accept Open|back Back")
            keyClick(Qt.Key_Down)
            verify(second.activeFocus)
            keyClick(Qt.Key_Up)
            verify(first.activeFocus)
            keyClick(Qt.Key_Return)
            tryVerify(() => tc.shell.currentPage === "appDetail" && page().item.id === tc.europe, 2000, "the ROM's page")
            keyClick(Qt.Key_Escape)
            tryVerify(() => page().item.id === tc.dx, 2000, "Back is the page stack's")
            tryVerify(() => find("copyRow_" + tc.europe).activeFocus, 2000, "and returns to the row")
        }

        // ADR-039 amendment 3: a package that names no label for the dump leaves the line as it was, the entry's region.
        function test_a_copy_without_a_label_shows_its_region() {
            start()
            openPage(tc.tanks)
            compare(findChild(find("copyRow_" + tc.tanksRom), "linkRowLine").text, "Japan · Sega Mega Drive / Genesis")
        }

        // Two matches linked into one game (RUY-137) are one row: it names the first in the pick order, whichever that is.
        function test_a_row_of_two_matches_names_the_first_in_the_pick_order() {
            start()
            Library.linkInstallations(tc.europe, tc.usa)
            tryVerify(() => PortCopy.itemHolding(tc.usa).id === PortCopy.itemHolding(tc.europe).id, 2000, "one game holds both")
            openPage(tc.dx)
            tryVerify(() => page().portCopy.copies.length === 1, 2000)
            const row = () => findChild(find("copyRow_" + page().portCopy.copies[0].id), "linkRowLine")
            compare(row().text, "Europe, Rev 1 · Sega Mega Drive / Genesis")
            Library.mockSetRomMatches(tc.dx, [tc.usa, tc.europe])
            tryCompare(row(), "text", "USA, Rev 2 · Sega Mega Drive / Genesis")
        }

        // A copy linked into a game that Play starts another way (RUY-137) has no key of the ROM's own: the label still names the
        // dump, the port's system stands in, and no size is shown (the port's is its preferred dump's, not this copy's).
        function test_a_copy_linked_into_another_game_has_the_label_and_no_size() {
            const racer = "flatpak:org.example.Racer"
            start()
            Library.linkInstallations(racer, tc.usa)
            tryVerify(() => PortCopy.itemHolding(tc.usa).id === racer, 2000, "the game holds the copy")
            compare(PortCopy.itemHolding(tc.usa).romSize, undefined)
            openPage(tc.dx)
            const row = find("copyRow_" + racer)
            compare(findChild(row, "linkRowLine").text, "USA, Rev 2 · Sega Mega Drive / Genesis")
            verify(!findChild(row, "linkRowLineTail").visible)
        }

        // The label is the package's text: drawn as it is, never as markup, and it gives way before the size, last of the line.
        function test_a_label_is_plain_text_and_gives_way_before_the_size() {
            start()
            openPage(tc.dx)
            const row = find("copyRow_" + tc.europe)
            const text = findChild(row, "linkRowLine")
            const tail = findChild(row, "linkRowLineTail")
            compare(text.textFormat, Text.PlainText)
            row.width = 640 * page().u
            tryVerify(() => text.truncated, 2000, "a narrow row cuts the line")
            drawn.font = text.font
            drawn.text = text.text
            drawn.elideWidth = text.width
            verify(drawn.elidedText.startsWith("Europe, Rev 1") && !drawn.elidedText.includes("Genesis"),
                   "the system goes first, the label is whole: " + drawn.elidedText)
            verify(tail.visible && tail.width === tail.implicitWidth, "the size is whole")
        }

        // The longest label beside the Unavailable badge is cut at its end; a screen reader still gets it whole (04 §5.10).
        function test_the_longest_label_beside_the_badge_is_cut_at_its_end() {
            const label = "Europe, Australia, New Zealand 2"
            compare(label.length, 32)
            start()
            Library.mockSetRomMatches(tc.blip, [tc.blipRom], { [tc.blipRom]: label })
            openPage(tc.blip)
            const row = find("copyRow_" + tc.blipRom)
            verify(findChild(row, "linkRowUnavailable").visible)
            const text = findChild(row, "linkRowLine")
            tryVerify(() => text.truncated, 2000, "the line is cut")
            verify(row.accessibleValue.startsWith(label + " · "), row.accessibleValue)
            const tail = findChild(row, "linkRowLineTail")
            verify(tail.visible && tail.width === tail.implicitWidth, "the size is whole")
        }

        // Shown on the port's own page only: not on the ROM's page, whose text has its region.
        function test_the_label_is_not_on_the_roms_page() {
            start()
            openPage(tc.dx)
            verify(ItemTexts.textsIn(page()).some(t => t.includes("Rev 1")), "the port's page has it")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "")
            openPage(tc.europe, "detailPrimary")
            const texts = ItemTexts.textsIn(page())
            verify(texts.some(t => t.includes("Lanternfall DX")), "the ROM's page is drawn")
            verify(!texts.some(t => t.includes("Rev ")), texts.join("|"))
        }

        function test_an_absent_copy_row_has_the_unavailable_badge() {
            start()
            openPage(tc.blip)
            const row = find("copyRow_" + tc.blipRom)
            verify(findChild(row, "linkRowUnavailable").visible)
            // The badge never cuts the size (04 §5.10): the line gives way first, the tail ends before the badge.
            const tail = findChild(row, "linkRowLineTail")
            verify(tail.visible && tail.text.endsWith("B"), "the size is there")
            verify(tail.mapToItem(row, tail.width, 0).x <= findChild(row, "linkRowUnavailable").x, "the size ends before the badge")
            verify(findChild(row, "linkRowLine").width <= findChild(row, "linkRowLine").implicitWidth)
        }

        function test_the_rom_page_lists_its_ports() {
            start()
            openPage(tc.europe, "detailPrimary")
            verify(!find("detailCopySection").visible, "a ROM is not a port")
            verify(find("detailPortsSection").visible)
            const row = find("portRow_" + tc.dx)
            verify(row)
            compare(findChild(row, "linkRowTitle").text, "Lanternfall DX")
            // Down to the row (the ROM's header buttons, then the section), Accept opens the port, Back returns.
            for (let i = 0; i < 4 && !row.activeFocus; ++i)
                keyClick(Qt.Key_Down)
            verify(row.activeFocus, "the row is a focus stop")
            keyClick(Qt.Key_Return)
            tryVerify(() => page().item.id === tc.dx, 2000, "the port's page")
            keyClick(Qt.Key_Escape)
            tryVerify(() => page().item.id === tc.europe, 2000)
            tryVerify(() => find("portRow_" + tc.dx).activeFocus, 2000, "Back returns to the row")
        }

        // ---- the card ----

        function openGames() {
            keyClick(Qt.Key_Up)                           // the section nav
            keyClick(Qt.Key_Right)
            compare(find("sectionNav").currentKey, "games")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "games")
            tryVerify(() => find("gamesGrid").activeFocus, 2000)
        }

        function focusCard(id) {
            const grid = find("gamesGrid")
            const at = grid.ids.indexOf(id)
            verify(at >= 0, id + " is in the grid")
            grid.currentIndex = at
            grid.forceLayout()
            tryVerify(() => grid.currentItem && grid.currentItem.itemId === id, 2000)
            return grid.currentItem
        }

        function test_the_card_has_the_pill_and_accept_opens_the_page() {
            start()
            tryVerify(() => find("homePlay") !== null || find("homeDetails") !== null)
            openGames()
            const card = focusCard(tc.pong)
            const pill = findChild(card, "artCardPill")
            verify(pill.visible)
            compare(card.stateText, "Copy needed")
            verify(!findChild(focusCard(tc.tanks), "artCardPill").visible, "a port with a copy has no pill")
            verify(!findChild(focusCard(tc.dx), "artCardPill").visible)
            compare(focusCard(tc.blip).stateText, "Unavailable", "every copy on an absent drive: the ROM card's pill")
            focusCard(tc.pong)
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "appDetail")
            compare(page().item.id, tc.pong)
            compare(launchSpy.count, 0, "Accept on a needs card launches nothing")
        }

        function test_the_options_menu_of_a_needs_card_has_no_play_row() {
            start()
            openGames()
            focusCard(tc.pong)
            const rows = tc.shell.gameRows(tc.pong).map(r => r.id)
            verify(!rows.includes("play"), "no Play: " + rows.join(","))
            verify(rows.includes("details"))
            verify(tc.shell.gameRows(tc.tanks).map(r => r.id).includes("play"), "a port with a copy keeps Play")
        }

        function test_card_pill_follows_the_library_live() {
            start()
            openGames()
            const card = focusCard(tc.pong)
            compare(card.stateText, "Copy needed")
            Library.mockSetRomMatches(tc.pong, [tc.tanksRom])
            tryCompare(card, "stateText", "")
            Library.mockSetRomMatches(tc.pong, [])
            tryCompare(card, "stateText", "Copy needed")
        }

        // Home: the port that needs a copy is the newest played item, so it is the hero: Details only, focused; Accept on its
        // Recent card opens the page and launches nothing (04 §5.10).
        function test_home_hero_has_details_only_for_a_needs_port() {
            start()
            tryCompare(tc.shell, "currentPage", "")
            tryVerify(() => tc.shell.heroItem.id === tc.pong, 2000, "the needs port is the hero")
            verify(!find("homePlay").visible, "no Play on the hero")
            verify(find("homeDetails").visible)
            tryVerify(() => find("homeDetails").activeFocus, 2000, "Details is focused")
            keyClick(Qt.Key_Down)                                // the Recent row, on the same item
            tryVerify(() => find("homeRow_continue").focused, 2000)
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "appDetail")
            compare(page().item.id, tc.pong)
            compare(launchSpy.count, 0, "nothing launches")
        }

        // ---- Play while the copy's drive is absent, away from the game page (RUY-2075) ----

        // The focus on what the player presses to play the port from `from`; returns the item that has it.
        function goToPlay(from, id) {
            if (from === "grid") {
                openGames()
                focusCard(id)
                return find("gamesGrid")
            }
            if (!find("homeColumn").select(id)) {
                Library.pinItem(id)                 // never played: in no row of its own
                tryVerify(() => find("homeColumn").select(id), 2000, "it is on Home")
            }
            find("homeColumn").forceActiveFocus()
            tryVerify(() => tc.shell.heroItem.id === id, 2000)
            if (from === "card")
                return find("homeColumn")
            if (from === "menu") {
                keyClick(Qt.Key_Menu)
                tryVerify(() => find("optionsMenu").shown && find("optionsMenu").activeFocus, 2000, "the Options menu")
                compare(find("optionsMenu").rows[0].id, "play")
                return find("homeColumn")
            }
            // The hero shows the first row's game: only the row with the port stays.
            for (const row of find("homeColumn").rows.filter(r => !r.ids.includes(id)))
                Library.setHomeRowHidden(row.id, true)
            tryVerify(() => find("homeColumn").rows[0].ids.includes(id) && find("homeColumn").select(id), 2000)
            find("heroBlock").focusFirst()
            tryVerify(() => find("homePlay").activeFocus, 2000, "the hero's Play")
            return find("homePlay")
        }

        function test_play_says_why_everywhere_data() {
            const rows = []
            for (const from of ["card", "hero", "grid", "menu"]) {
                rows.push({ tag: from + "-en", from: from, lang: "en", title: "Blip Quest DX could not start",
                            text: "Connect the drive with your copy of Blip Quest." })
                rows.push({ tag: from + "-tr", from: from, lang: "tr", title: "Blip Quest DX başlatılamadı",
                            text: "Kendi Blip Quest kopyanızın sürücüsünü takın." })
            }
            return rows
        }
        function test_play_says_why_everywhere(data) {
            DeviceSettings.language = data.lang
            start()
            const back = goToPlay(data.from, tc.blip)
            const card = data.from === "grid" ? back.currentItem : find("homeColumn").currentCard()
            pulseSpy.target = findChild(card, "pulseAnimation")
            verify(pulseSpy.valid)
            pulseSpy.clear()
            keyClick(Qt.Key_Return)
            tryVerify(() => toastTexts().includes(data.title), 2000, toastTexts().join("|"))
            const toast = Notifications.model.get(toastTexts().indexOf(data.title))
            compare([toast.kind, toast.detail], ["warning", data.text], "the game page's words, in the line that wraps")
            compare(launchSpy.count, 0, "nothing starts")
            compare(pulseSpy.count, 0, "so no card pulses, on Home and in Games")
            compare(tc.shell.launchState, null)
            verify(tc.shell.currentPage !== "appDetail")
            tryVerify(() => back.activeFocus, 2000, "the focus stays")
            openPage(tc.blip)
            compare(line().text, data.text, "one text")
        }

        // A name from outside is capped in a toast (04 §6), so what to do is whole there; Home's line has the name whole.
        function test_a_long_name_never_cuts_what_to_do_data() { return [{ tag: "en", rest: "Connect the drive with your copy of " }, { tag: "tr", rest: " kopyanızın sürücüsünü takın." }] }
        function test_a_long_name_never_cuts_what_to_do(data) {
            const name = "The Extraordinarily Long Adventures of the Lighthouse Keeper"
            DeviceSettings.language = data.tag
            start()
            Library.mockSetRomName(tc.blip, name)
            goToPlay("hero", tc.blip)
            verify(find("heroNote").text.includes(name) && find("heroNote").text.includes(data.rest), find("heroNote").text)
            compare(find("heroNote").text, PortCopy.playBlockedReason(Library.item(tc.blip)))
            dropToasts()
            keyClick(Qt.Key_Return)
            tryVerify(() => toastDetailWith(data.rest) !== "")
            const detail = toastDetailWith(data.rest)
            verify(detail.includes(Notifications.named(name)) && detail.includes(data.rest) && !detail.includes(name), detail)
            tryVerify(() => toastLine(tc.shell, detail) !== null)
            verify(!toastLine(tc.shell, detail).truncated, "every word is on the card")
        }

        // Home's hero dims Play as the game page does, and lights it up when a copy is there.
        function test_the_hero_dims_play_while_the_drive_is_absent() {
            start()
            const play = goToPlay("hero", tc.blip)
            verify(play.dimmed)
            const note = find("heroNote")
            verify(note.visible && !note.truncated, "and says why at once (RUY-2075)")
            compare(note.text, "Connect the drive with your copy of Blip Quest.")
            const top = find("heroTitle").mapToItem(tc.shell, 0, find("heroTitle").height).y
            verify(note.mapToItem(tc.shell, 0, 0).y >= top && note.mapToItem(tc.shell, 0, note.height).y < play.mapToItem(tc.shell, 0, 0).y,
                   "between the title and the buttons")
            verify(!tc.shell.hintList.some(h => h.action === "accept"), "no A verb for a dimmed Play")
            Library.mockSetRomMatches(tc.blip, [tc.tanksRom])
            tryCompare(play, "dimmed", false)
            tryCompare(note, "visible", false)          // it fades (04 §5.18)
            compare(find("heroBlock").height, 218 * tc.shell.u, "the hero is its own height again")
            verify(play.activeFocus)
            keyClick(Qt.Key_Return)
            tryCompare(launchSpy, "count", 1)
            compare(launchSpy.signalArguments[0][0], tc.blip)
        }

        // On a card in the rows the line is one line high, and the hero still stands whole under the top bar.
        function test_the_reason_fits_over_the_rows_data() { return shotData() }
        function test_the_reason_fits_over_the_rows(data) {
            host.width = data.w
            host.height = data.h
            DeviceSettings.language = data.lang
            start()
            const column = goToPlay("card", tc.blip)
            tryCompare(column, "lift", 1, 2000)
            const note = find("heroNote")
            verify(note.visible && !note.truncated && note.lineCount === 1, note.text + " in " + note.lineCount + " lines")
            fuzzyCompare(find("heroBlock").height, (218 + 8 + 36) * tc.shell.u, 0.01, "a line of 36, on every platform")
            verify(column.heroFits, "the hero does not fade: " + (column.rowsTop - column.heroRoom) + " of " + column.topLimit)
            compare(find("heroBlock").opacity, 1)
            Library.mockSetRomName(tc.blip, "The Extraordinarily Long Adventures of a Very Small Blip and All of Its Friends: Special Edition")
            tryVerify(() => note.truncated, 1000, "a long name is cut there, the whole line is on the hero and the game page")
            compare(note.lineCount, 1)
            verify(column.heroFits)
        }

        // ---- Library1's record reaches the item whole (RUY-1985 review, DBusLibraryBackend::toItem) ----

        function test_the_client_reads_every_play_rom_and_rom_key() {
            compare(libraryItemCheck, "")
        }

        // ---- screenshots (dev.ps1 shots): needs, has, several, absent and the ROM page; 1080 and 720, English and Turkish ----

        function shotData() {
            return [{ tag: "1080-en", w: 1920, h: 1080, lang: "en" }, { tag: "1080-tr", w: 1920, h: 1080, lang: "tr" },
                    { tag: "720-en", w: 1280, h: 720, lang: "en" }, { tag: "720-tr", w: 1280, h: 720, lang: "tr" }]
        }

        // Opens the page at the shot's size and language; each shot function saves its own file (the shots runner finds the
        // functions that name shotsDir).
        // Starts at the shot's size and language, and sends the mock stick's "Drive inserted" toast away (it covers the art).
        function startAt(data) {
            host.width = data.w
            host.height = data.h
            DeviceSettings.language = data.lang
            start()
            tryVerify(() => toastTexts().length > 0, 2000, "the mock stick's toast")
            dropToasts()
        }
        // A toast by its own words: another one (the drive that went) may come late and lie on top.
        function toastDetailWith(words) {
            for (let i = 0; i < Notifications.model.count; ++i)
                if (Notifications.model.get(i).detail.includes(words))
                    return Notifications.model.get(i).detail
            return ""
        }
        function toastLine(item, detail) {
            return item.objectName === "toastDetail" && item.text === detail ? item
                 : Array.from(item.children).reduce((found, child) => found ?? toastLine(child, detail), null)
        }
        function dropToasts() {
            Notifications.pending = []
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            tryCompare(Notifications.model, "count", 0)
        }

        function shootPage(data, id) {
            startAt(data)
            openPage(id)
            wait(1200)
        }

        function test_zz_shot_needs_data() { return shotData() }
        function test_zz_shot_needs(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            shootPage(data, tc.pong)
            grabImage(tc.shell).save(shotsDir + "/needs-copy-needs-" + data.tag + ".png")
        }

        // The import the page started, while it copies (RUY-1877), at 100 and 150 %.
        function test_zz_shot_importing_data() {
            const big = shotData().slice(0, 2)
            return big.concat(big.map(d => Object.assign({}, d, { tag: d.tag + "-150", size: 150 })))
        }
        function test_zz_shot_importing(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            Display.setUiScale(data.size ?? 0)
            GameData.mockHoldJob(true)
            startAt(data)
            openPage(tc.pong)
            keyClick(Qt.Key_Return)
            const sheet = find("detailImportSheet")
            tryCompare(sheet, "view", "preview")
            keyClick(Qt.Key_Return)
            tryVerify(() => !sheet.shown, 4000)
            tryCompare(page().portCopy, "copyState", "importing")
            GameData.mockStepJob()
            GameData.mockStepJob()
            dropToasts()
            wait(1200)
            grabImage(tc.shell).save(shotsDir + "/needs-copy-importing-" + data.tag + ".png")
        }

        function test_zz_shot_has_data() { return shotData() }
        function test_zz_shot_has(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            shootPage(data, tc.tanks)
            grabImage(tc.shell).save(shotsDir + "/needs-copy-has-" + data.tag + ".png")
        }

        function test_zz_shot_several_data() { return shotData() }
        function test_zz_shot_several(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            startAt(data)
            openPage(tc.dx)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            wait(1200)
            grabImage(tc.shell).save(shotsDir + "/needs-copy-several-" + data.tag + ".png")
        }

        function test_zz_shot_absent_data() { return shotData() }
        function test_zz_shot_absent(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            shootPage(data, tc.blip)
            grabImage(tc.shell).save(shotsDir + "/needs-copy-absent-" + data.tag + ".png")
        }

        // Home's hero with the dimmed Play and the toast of an Accept on it.
        function test_zz_shot_absent_home_data() {
            return shotData().concat([{ tag: "200-tr", w: 1920, h: 1080, lang: "tr", size: 200 }])
        }
        function test_zz_shot_absent_home(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            Display.setUiScale(data.size ?? 0)
            startAt(data)
            goToPlay("hero", tc.blip)
            dropToasts()                // the hidden rows'
            wait(1200)
            keyClick(Qt.Key_Return)
            wait(1200)
            grabImage(tc.shell).save(shotsDir + "/needs-copy-absent-home-" + data.tag + ".png")
        }

        function test_zz_shot_rom_page_data() { return shotData() }
        function test_zz_shot_rom_page(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            startAt(data)
            openPage(tc.europe)
            for (let i = 0; i < 8 && !(find("portRow_" + tc.dx)?.activeFocus ?? false); ++i)
                keyClick(Qt.Key_Down)
            verify(find("portRow_" + tc.dx).activeFocus, "the link row has the focus")
            wait(1200)
            grabImage(tc.shell).save(shotsDir + "/needs-copy-rom-page-" + data.tag + ".png")
        }

        function test_zz_shot_card_data() { return shotData() }
        function test_zz_shot_card(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            startAt(data)
            openGames()
            focusCard(tc.pong)
            wait(1200)
            grabImage(tc.shell).save(shotsDir + "/needs-copy-card-" + data.tag + ".png")
        }
    }
}
