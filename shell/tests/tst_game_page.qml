import QtQuick
import QtTest
import RuyaShell
import "HubKeys.js" as HubKeys

// The game page, part 1 (02 §1.8, RUY-524): one page per Library or Store item (`appDetail`), a header that
// changes with the state (not installed, a Store job, installed, update, running, no launch path, the Store
// not answering), then the blocks; focus stops, the column's offset and Back. Where things stand on the screen is in
// tst_game_page_screen.
// Signs in as "Ada" (p2, a Standard profile).
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    Component {
        id: appComponent
        Item {
            property string appId: "org.example.Puzzle"
            property int pid: 0
            objectName: "standInApp"
            Keys.onPressed: event => { event.accepted = true }
        }
    }

    SignalSpy { id: launchedSpy; target: Session; signalName: "launchFinished" }
    SignalSpy { id: launchSpy; target: Library; signalName: "launchRequested" }
    SignalSpy { id: pidSpy; target: Session; signalName: "instanceOfPidFinished" }
    SignalSpy { id: playAnsweredSpy; target: Play; signalName: "answered" }

    TestCase {
        id: tc
        name: "GamePage"
        when: windowShown

        property Shell shell: null
        readonly property string racer: "flatpak:org.example.Racer"
        readonly property string puzzle: "flatpak:org.example.Puzzle"

        function find(name) { return findChild(tc.shell, name) }
        function page() { return find("page_appDetail") }
        function facts() { return find("detailHeader").factsLabel.text }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.reducedMotion = false
            DeviceSettings.language = "en"
            Library.resetMockForTests("")
            Session.mockReset()
            Store.mockReset()
            Play.mockReset()
            Usage.mockReset()
            launchedSpy.clear()
            launchSpy.clear()
            pidSpy.clear()
            playAnsweredSpy.clear()
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }

        function cleanup() {
            DeviceSettings.language = "en"
            Store.mockPauseJobs(false)
            host.width = 1280
            host.height = 720
        }

        // Signs in as Ada (p2, standard); `admin` true as Player One (p1, PIN 1234): no admin's PIN is asked then.
        function start(itemCount, admin) {
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            tryVerify(() => find("profileList").activeFocus, 2000, "picker has focus on start")
            if (admin) {
                Profiles.switchTo("p1", "1234")
                tryCompare(Profiles, "activeProfile", "p1")
            } else {
                keyClick(Qt.Key_Right)
                keyClick(Qt.Key_Return)
                tryCompare(Profiles, "activeProfile", "p2")
            }
            tryVerify(() => Library.items.length === (itemCount ?? 10))
            tryVerify(() => Store.available && Store.catalogue.length > 0)
            tryVerify(() => find("homePlay").activeFocus, 2000, "Play takes focus after sign-in")
            wait(50)
        }

        // Opens the page with `params` and waits until it is settled and focused.
        function openPage(params, focusName) {
            tc.shell.openPage("appDetail", params)
            tryCompare(tc.shell, "currentPage", "appDetail")
            tryVerify(() => find(focusName ?? "detailPrimary") && find(focusName ?? "detailPrimary").activeFocus, 2000,
                      "focus starts on " + (focusName ?? "detailPrimary"))
        }

        function hintVerbs() {
            const bar = find("hintBar")
            const parts = []
            for (const b of ["accept", "back", "options"]) {
                const h = findChild(bar, "hint_" + b)
                if (h)
                    parts.push(b + " " + h.verb)
            }
            return parts.join("|")
        }

        function recordOf(instance) { return Session.running.find(r => r.instance === instance) }

        function launchBare(appId) {
            const n = launchedSpy.count
            Session.launch(appId, "p2")
            tryCompare(launchedSpy, "count", n + 1)
            const instance = launchedSpy.signalArguments[n][3]
            verify(instance !== "")
            tryVerify(() => recordOf(instance) !== undefined && recordOf(instance).state === "running")
            return instance
        }

        function addWindow(props) {
            const n = pidSpy.count
            const app = createTemporaryObject(appComponent, host, props ?? {})
            verify(app)
            tc.shell.addApp(app, "p2")
            if ((app.pid ?? 0) > 0)
                tryCompare(pidSpy, "count", n + 1)
            return app
        }

        function goHome() {
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemActions").activeFocus, 2000, "the Hub opens")
            HubKeys.goTo(tc, "home")
            keyClick(Qt.Key_Return)
            tryVerify(() => !tc.shell.appOpen, 2000, "Home is in front")
            tryVerify(() => find("homeRow_continue").focused || find("homePlay").activeFocus, 2000)
        }

        // ---- the header by state ----

        function test_not_installed_shows_install_and_the_sizes() {
            start()
            openPage({ appId: "org.example.Racer" })
            compare(page().title, "Turbo Racer")
            compare(find("detailPrimary").text, "Install")
            compare(find("detailPrimary").dimmed, false)
            verify(find("detailPrimary").width >= 280 * page().u, "at least 280 wide")
            compare(find("fact_source").value, "Official")
            compare(find("fact_age").value, "Ages 7+")
            compare(facts(), "Example Games · Full controller support")
            verify(!find("detailRunning").visible)
            verify(!find("detailUpdateBadge").visible)
            verify(find("detailDownload").visible)
            verify(/^Download .+ · .+ on disk$/.test(find("detailDownload").text), find("detailDownload").text)
            compare(find("detail_update"), null, "no secondary button")
            verify(!find("detailManage").visible, "nothing to manage before it is installed")
            verify(find("detailPermissions").visible)
            compare(hintVerbs(), "accept Select|back Back")
        }

        function test_the_same_item_from_a_library_id_and_from_the_store() {
            start()
            openPage({ id: tc.racer })
            const fromId = [page().title, page().appId, find("detailPrimary").text]
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "")
            tryVerify(() => find("homePlay").activeFocus, 2000)
            openPage({ appId: "org.example.Racer" })
            compare([page().title, page().appId, find("detailPrimary").text], fromId)
            compare(fromId[0], "Turbo Racer")
            compare(fromId[1], "org.example.Racer")
        }

        function test_installed_game_plays_and_manages() {
            start()
            openPage({ id: tc.puzzle })
            compare(find("detailPrimary").text, "Play")
            compare(find("detailPrimary").dimmed, false)
            compare(find("detail_update"), null)
            verify(!find("detailDownload").visible, "no download line once installed")
            verify(find("detailUninstall").visible)
            keyClick(Qt.Key_Return)
            tryCompare(launchSpy, "count", 1)
            compare(launchSpy.signalArguments[0][0], tc.puzzle)
        }

        function test_update_adds_a_button_and_the_status_lines() {
            Library.resetMockForTests("chess")
            start(11)
            openPage({ id: "flatpak:org.example.Chess" })
            tryCompare(page(), "hasUpdate", true)
            compare(find("detailPrimary").text, "Play")
            compare(find("detail_update").text, "Update")
            verify(find("detailUpdateBadge").visible, "the Update ready badge")
            compare(find("detailUpdateBadge").text, "Update ready")
            compare(find("detailUpdateReady").text, "Update ready: version 1.5.0")
            verify(find("detailUpdateAdds").visible, "the adds line")
            verify(find("detailUpdateAdds").text.indexOf("Accesses all devices") >= 0, "adds: " + find("detailUpdateAdds").text)
            verify(find("detailAdminNote").visible, "Ada is not an admin: the PIN line")
            keyClick(Qt.Key_Right)
            verify(find("detail_options").activeFocus, "the gear after Play")
            keyClick(Qt.Key_Right)
            verify(find("detail_update").activeFocus, "Left and Right move between the buttons")
            keyClick(Qt.Key_Left)
            keyClick(Qt.Key_Left)
            verify(find("detailPrimary").activeFocus)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Right)
            verify(find("detail_update").activeFocus, "Update has the focus")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("detailPinPad").shown, 2000, "the update needs an admin's PIN")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("detailPinPad").shown)
            tryVerify(() => find("detailPrimary").activeFocus || find("detail_update").activeFocus, 2000)
        }

        function test_a_store_job_dims_the_primary_and_hides_the_rest() {
            Library.resetMockForTests("chess")
            start(11)
            Store.install("org.example.Racer")
            tryVerify(() => Store.jobs["org.example.Racer"] !== undefined, 2000, "progress arrived")
            Store.mockPauseJobs(true)
            openPage({ appId: "org.example.Racer" })
            verify(page().working)
            compare(find("detailPrimary").dimmed, true)
            verify(find("detailPrimary").text.endsWith("…"), find("detailPrimary").text)
            verify(find("detailProgress").visible)
            verify(/^Downloading… · \d+ % · It keeps going if you leave this page\.$/.test(find("detailPhase").text), find("detailPhase").text)
            verify(!find("detailDownload").visible)
            verify(!find("detailManage").visible, "no Manage while a job runs")
            keyClick(Qt.Key_Return)
            tryVerify(() => Notifications.model.count > 0, 2000)
            compare(Notifications.model.get(0).text, "Another change is running. Try again in a moment.")
            verify(find("detailPrimary").activeFocus, "the dimmed button keeps the focus")
            compare(hintVerbs(), "back Back", "Accept on a dimmed button only says why: no A verb (RUY-1719)")
        }

        function test_running_shows_resume_and_close_and_blocks_uninstall() {
            start()
            const instance = launchBare("org.example.Puzzle")
            const app = addWindow({ pid: Session.mockPidOf(instance) })
            tryVerify(() => app.activeFocus, 2000)
            goHome()
            openPage({ id: tc.puzzle })
            compare(find("detailPrimary").text, "Resume")
            compare(find("detail_close").text, "Close app")
            verify(find("detailRunning").visible, "the Running badge")
            compare(find("detailRunning").text, "Running")
            verify(!find("detailUninstall").visible, "no Uninstall… while it runs")
            verify(find("detailManageNote").visible, "the note instead")
            compare(find("detailManageNote").label, "Close the game to uninstall it.")
        }

        // RUY-1279: the service refuses a removal while any profile's instance runs, so the page does not offer it
        // either; the same note as for the signed-in profile's own instance.
        function test_another_profiles_instance_blocks_uninstall_too() {
            start()
            openPage({ id: tc.puzzle })
            verify(find("detailUninstall").visible, "idle: Uninstall… is offered")
            const n = launchedSpy.count
            Session.launch("org.example.Puzzle", "p1")
            tryCompare(launchedSpy, "count", n + 1)
            tryVerify(() => !find("detailUninstall").visible, 2000, "no Uninstall… while Player One runs it")
            verify(find("detailManageNote").visible, "the note instead")
            compare(find("detailManageNote").label, "Close the game to uninstall it.")
        }

        function test_an_app_says_open() {
            start()
            Store.install("org.example.Player", "", "", ["host-files"])
            tryVerify(() => Store.app("org.example.Player").installed === true, 5000)
            tryVerify(() => Store.jobs["org.example.Player"] === undefined, 5000)
            openPage({ id: "flatpak:org.example.Player" })
            compare(find("detailPrimary").text, "Open")
            // The Options menu says it too (02 §1.7).
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "")
            compare(tc.shell.gameRows("flatpak:org.example.Player")[0].label, "Open")
        }

        function test_a_steam_item_has_no_buttons_and_starts_on_a_fact() {
            start()
            openPage({ id: "steam:730" }, "fact_source")
            compare(page().title, "Counter Strike")
            compare(find("detailPrimary"), null, "no launch path: no buttons")
            verify(find("detailNoLaunch").visible)
            compare(find("detailNoLaunch").text, "Start this game from Steam for now.")
            compare(find("fact_source").value, "Steam")
            verify(facts().startsWith("Steam · "), facts())
            compare(page().offset, 0, "the focus the page starts on does not scroll the header away")
            verify(!find("detailPermissionsSection").visible, "no permissions for Steam")
            verify(!find("detailManage").visible)
            compare(find("fact_steamId").value, "730")
            verify(find("fact_lastPlayed").value !== "")
            compare(find("fact_developer"), null, "a fact with no value is left out")
            verify(find("detailSteamPlayTime").visible)
            compare(hintVerbs(), "back Back")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "")
        }

        function test_the_store_not_answering_offers_try_again() {
            Library.resetMockForTests("unlisted")
            start(11)
            openPage({ id: "flatpak:org.example.Unlisted" })
            compare(page().title, "Unlisted App")
            compare(find("detailPrimary").text, "Open", "an app")
            compare(find("detail_retry").text, "Try again")
            verify(find("detailStoreDown").visible)
            compare(find("detailStoreDown").text, "Store details are unavailable right now.")
            compare(find("fact_age"), null)
            verify(!find("detailPermissionsSection").visible)
            compare(find("fact_source").value, "Flatpak")
            compare(find("fact_appId").value, "org.example.Unlisted")
            verify(!find("detailManage").visible, "no uninstall without a record")
            keyClick(Qt.Key_Right)
            verify(find("detail_retry").activeFocus)
            keyClick(Qt.Key_Return)
            verify(find("detail_retry").activeFocus, "Try again keeps the focus")
        }

        // RUY-2312: a console that started before its network. The page follows the catalogue when it is read again.
        function test_the_librarys_name_and_icon_stand_in_until_the_catalogue_is_read() {
            Library.resetMockForTests("apps:/nowhere")
            tryVerify(() => Library.item("flatpak:org.example.Music").id !== undefined)
            start(Library.items.length)
            const icon = Library.item("flatpak:org.example.Music").art.icon
            verify(icon !== "")
            Store.mockOffer("org.example.Music", "Music")       // all the service knows: the id's last part, no picture
            tryVerify(() => Store.app("org.example.Music").name === "Music")
            openPage({ id: "flatpak:org.example.Music" })
            compare(page().title, "Music Player")
            compare(find("detailHeader").art.icon, icon)
            Store.mockSetAppText("org.example.Music", "Music Player Deluxe", "Plays music", "Example")
            tryVerify(() => page().title === "Music Player Deluxe", 2000, "the page is still open")
            verify(find("detailPrimary").activeFocus, "and the focus is where it was")
        }

        function test_a_page_asks_again_when_the_catalogue_is_read_again() {
            Library.resetMockForTests("unlisted")
            start(11)
            openPage({ id: "flatpak:org.example.Unlisted" })
            tryVerify(() => find("detail_retry") !== null)
            Store.mockOffer("org.example.Unlisted", "Listed Now")
            Store.mockCatalogChanged()
            tryVerify(() => find("detail_retry") === null, 2000, "the Store has answered about it")
            verify(!find("detailStoreDown").visible)
            compare(page().title, "Listed Now")
        }

        function test_the_service_going_away_offers_try_again() {
            start()
            openPage({ id: tc.puzzle })
            compare(find("detail_retry"), null, "the Store answers: no Try again")
            Store.mockServiceLost()
            tryVerify(() => !Store.available)
            tryVerify(() => find("detail_retry") !== null, 2000, "Try again appears")
            verify(find("detailStoreDown").visible)
            compare(find("detailPrimary").text, "Play", "the Library data and Play stay")
            Store.mockServiceRegained()
            tryVerify(() => Store.available)
            tryVerify(() => find("detail_retry") === null, 2000, "and goes when it answers again")
        }

        // The cover stands on the safe area's left edge: x 96..360 at 1080p, its bottom at y 702 (04 §5.16).
        function test_the_cover_sits_at_x_96_to_360_at_1080p() {
            host.width = 1920
            host.height = 1080
            start()
            openPage({ appId: "org.example.Racer" })
            tryCompare(tc.shell, "u", 1)
            tryVerify(() => tc.shell.slots[tc.shell.slots.length - 1].settled, 2000, "the page has finished sliding in")
            const art = find("detailHeader").cover
            const at = art.mapToItem(tc.shell, 0, 0)
            // The content box is the column; the clipping viewport spans the screen's width (a side bleed of the safe-area margin).
            const column = find("detailColumn")
            const view = column.mapToItem(tc.shell, 0, 0)
            compare(Math.round(view.x), Math.round(tc.shell.marginX), "the content starts at the safe-area margin: " + view.x + " " + tc.shell.marginX)
            fuzzyCompare(at.x, 96, 1)
            compare(Qt.size(art.width, art.height), Qt.size(264, 396))
            fuzzyCompare(at.y + art.height, 702, 1)
            // Owner (lead-27): the focused Play button's ring was cut at the left edge. The whole ring lies
            // inside the clipping viewport, also on the right of the column's edge; the viewport reaches
            // both screen edges.
            const viewport = find("detailViewport")
            const play = find("detailPrimary")
            tryVerify(() => play.activeFocus, 2000, "Play has the focus")
            const ring = findChild(play, "focusRing")
            verify(ring && ring.visible, "Play shows its focus ring")
            const r = ring.mapToItem(viewport, 0, 0)
            verify(r.x >= 0, "the ring's left edge lies inside the viewport: " + r.x)
            verify(view.x + column.width + Theme.focusRingOffset + Theme.focusRingWidth
                   <= viewport.mapToItem(tc.shell, 0, 0).x + viewport.width + 0.5, "a ring around the right edge would fit too")
            const edges = viewport.mapToItem(tc.shell, 0, 0)
            fuzzyCompare(edges.x, 0, 0.5, "the viewport reaches the screen's left edge")
            fuzzyCompare(edges.x + viewport.width, tc.shell.width, 0.5, "and its right edge")
            host.width = 1280
            host.height = 720
        }

        // Owner (lead-27): no hard edge above the hints. The Shell's hint shade spans the screen's width
        // under the hint bar (and the version tag) and above the page; the game page's viewport reaches the
        // screen's bottom so its content runs into the shade, while it scrolls by the room above the hints.
        function test_the_hint_shade_and_the_viewport_under_it() {
            host.width = 1920
            host.height = 1080
            start()
            openPage({ appId: "org.example.Racer" })
            tryCompare(tc.shell, "u", 1)
            tryVerify(() => tc.shell.slots[tc.shell.slots.length - 1].settled, 2000, "the page has finished sliding in")
            const shade = find("hintShade")
            const bar = find("hintBar")
            verify(shade.visible, "the shade is drawn with the hints")
            compare(shade.width, tc.shell.width, "full width")
            fuzzyCompare(shade.y + shade.height, tc.shell.height, 0.5, "down to the screen's edge")
            verify(shade.y < bar.y, "it starts above the hint bar")
            // Opaque from the hint bar's top down: content scrolled under it never shows behind the hints.
            fuzzyCompare(shade.y + shade.solidAt * shade.height, bar.y, 0.5, "the shade is solid from the hint bar's top")
            verify(shade.solidAt > 0.2 && shade.solidAt < 1, "with a fade above it: " + shade.solidAt)
            verify(shade.z < bar.z && find("versionTag").z >= bar.z, "under the hints and the version tag")
            const viewport = find("detailViewport")
            const bottom = viewport.mapToItem(tc.shell, 0, viewport.height).y
            fuzzyCompare(bottom, tc.shell.height, 0.5, "the viewport reaches the screen's bottom")
            verify(viewport.mapToItem(tc.shell, 0, page().viewHeight).y <= bar.y, "the scroll room ends above the hint bar")
            host.width = 1280
            host.height = 720
        }

        // After Uninstall… the Library drops the item; a page opened with { id } keeps the app and shows the Store record.
        function test_uninstalling_from_an_id_page_keeps_the_page() {
            start()
            openPage({ id: tc.puzzle })
            compare(page().title, "Block Puzzle")
            Store.uninstall("org.example.Puzzle", false)
            tryVerify(() => Library.item(tc.puzzle).id === undefined, 5000, "the Library drops the item")
            tryVerify(() => Store.app("org.example.Puzzle").installed === false, 5000)
            compare(page().title, "Block Puzzle", "the title stays")
            compare(page().appId, "org.example.Puzzle")
            tryCompare(find("detailPrimary"), "text", "Install")
        }

        function test_an_install_error_is_a_status_line() {
            start()
            tc.shell.openPage("appDetail", { appId: "org.example.Broken" })
            tryVerify(() => find("detailPrimary") && find("detailPrimary").activeFocus, 2000)
            tryCompare(page(), "detailsReady", true)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("detailError").visible, 5000)
            compare(find("detailError").color, Theme.errorText)
            compare(find("detailPrimary").text, "Install")
        }

        // ---- the sections ----

        function test_facts_are_left_out_when_they_have_no_value() {
            start()
            openPage({ id: tc.puzzle })
            tryCompare(page(), "detailsReady", true)
            verify(find("fact_developer") !== null)
            verify(find("fact_size") !== null, "installed: the size on disk")
            compare(find("fact_downloadSize"), null)
            compare(find("fact_license"), null, "Block Puzzle has no licence in the mock")
            compare(find("fact_source").value, "Official")
            compare(find("fact_controller").value, "Full controller support")
        }

        function test_information_of_a_not_installed_app() {
            start()
            openPage({ appId: "org.example.Racer" })
            tryCompare(page(), "detailsReady", true)
            compare(find("fact_version").value, "1.4.2")
            verify(find("fact_updated").value.indexOf("2024") >= 0, find("fact_updated").value)
            verify(find("fact_downloadSize") !== null && find("fact_installedSize") !== null)
            compare(find("fact_size"), null)
            compare(find("fact_license").value, "MIT")
            compare(find("fact_categories").value, "Adventure, Puzzle", "known words only, Game dropped")
            compare(find("fact_age").value, "Ages 7+")
        }

        function test_turkish_words() {
            DeviceSettings.language = "tr"
            start()
            openPage({ appId: "org.example.Racer" })
            tryCompare(page(), "detailsReady", true)
            compare(find("detailPrimary").text, "Kur")
            compare(find("fact_categories").value, "Macera, Bulmaca")
            compare(find("fact_license").label, "Lisans")
            verify(/^İndirme .+ · Diskte .+$/.test(find("detailDownload").text), find("detailDownload").text)
        }

        // ---- focus, scrolling, Back ----

        function test_focus_goes_stop_to_stop_and_the_column_follows() {
            start()
            openPage({ appId: "org.example.Racer" })
            tryCompare(page(), "detailsReady", true)
            const column = find("detailColumn")
            const viewport = find("detailViewport")
            compare(page().offset, 0, "in the header the column is at 0")
            keyClick(Qt.Key_Up)
            verify(find("sectionNav").activeFocus, "Up from the first stop goes to the top bar")
            keyClick(Qt.Key_Down)
            verify(find("detailPrimary").activeFocus, "and Down comes back to it")
            keyClick(Qt.Key_Down)
            verify(find("screenshotStrip").activeFocus, "Screenshots is one stop (RUY-533)")
            keyClick(Qt.Key_Down)
            verify(find("detailAbout").activeFocus, "About is one stop, before This game can (RUY-534)")
            keyClick(Qt.Key_Down)
            verify(find("detailPermissions").activeFocus, "This game can is one stop")
            compare(hintVerbs(), "back Back")
            keyClick(Qt.Key_Down)
            verify(find("fact_developer").activeFocus, "the first fact")
            const info = find("detailInformation")
            tryVerify(() => Math.abs(page().offset - Math.min(info.y - viewport.restAt, column.height - page().viewHeight)) < 0.5, 2000)
            verify(page().offset > 0, "the heading of Information moved up")
            tryVerify(() => Math.abs(column.y + page().offset) < 0.5, 2000, "the column glides to the offset")
            keyClick(Qt.Key_Right)
            verify(find("fact_source").activeFocus, "Right: the other column")
            keyClick(Qt.Key_Down)
            verify(find("fact_updated").activeFocus, "Down keeps the column")
            keyClick(Qt.Key_Left)
            verify(find("fact_version").activeFocus)
            // to the last fact: the end of the page stops it
            for (let i = 0; i < 12; ++i)
                keyClick(Qt.Key_Down)
            const last = find("fact_appId")
            verify(last.activeFocus || find("fact_controller").activeFocus)
            tryCompare(page(), "offset", Math.max(0, column.height - page().viewHeight), 2000, "never past the end")
            // and back up to the header: offset 0
            for (let i = 0; i < 20 && !find("detailPrimary").activeFocus; ++i)
                keyClick(Qt.Key_Up)
            verify(find("detailPrimary").activeFocus)
            tryCompare(page(), "offset", 0)
            compare(hintVerbs(), "accept Select|back Back")
        }

        function test_back_closes_the_page_and_returns_the_focus() {
            start()
            keyClick(Qt.Key_Right)                       // Details
            tryVerify(() => find("homeDetails").activeFocus)
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "appDetail")
            compare(tc.shell.currentParams.id, tc.racer)
            tryVerify(() => find("detailPrimary") && find("detailPrimary").activeFocus, 2000)
            keyClick(Qt.Key_Menu)
            verify(!find("optionsMenu").shown, "the options button does nothing on this page")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "")
            tryVerify(() => find("homeDetails").activeFocus, 2000, "back on Details")
        }

        function test_the_options_menus_details_opens_the_page_for_a_steam_card() {
            start()
            keyClick(Qt.Key_Down)
            tryVerify(() => find("homeRow_continue").focused, 2000)
            keyClick(Qt.Key_Right)                       // Counter Strike
            compare(find("homeRow_continue").currentItem.itemId, "steam:730")
            keyClick(Qt.Key_Menu)
            tryVerify(() => find("optionsMenu").shown)
            compare(find("optionsMenu").rows[0].id, "details")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "appDetail")
            compare(tc.shell.currentParams.id, "steam:730")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "")
            tryVerify(() => find("homeRow_continue").focused, 2000, "the card has the focus again")
        }

        function test_uninstall_asks_the_shared_dialog() {
            start()
            openPage({ id: tc.puzzle })
            find("detailUninstall").forceActiveFocus()
            keyClick(Qt.Key_Return)
            tryVerify(() => find("uninstallCancel").activeFocus, 2000)
            compare(find("uninstallTitle").text, "Uninstall Block Puzzle?")
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("detailUninstall").activeFocus, 2000, "Cancel returns to the row")
        }

        // ---- an installed .play game: Play removes it (RUY-925) ----

        readonly property string hopper: "flatpak:play.com.example.starhopper"

        function installedHopper() {
            Library.resetMockForTests("play")
            Play.mockSetInstalled("com.example.starhopper", 3)
            start(11, true)
        }

        function test_a_play_game_page_offers_uninstall_and_removes_it_through_play() {
            installedHopper()
            openPage({ id: tc.hopper })
            verify(find("detailManage").visible)
            verify(find("detailUninstall").visible, "no Store record, and still Uninstall")
            find("detailUninstall").forceActiveFocus()
            keyClick(Qt.Key_Return)
            tryVerify(() => find("uninstallCancel").activeFocus, 2000)
            compare(find("uninstallConfirm").appId, "play.com.example.starhopper")
            verify(!find("uninstallDeleteData").visible, "Play keeps the saved data")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryVerify(() => !find("uninstallConfirm").shown, 2000)
            // A removed .play app has no Store record to fall back to: the page is over, back at its opener.
            tryCompare(tc.shell, "currentPage", "", 15000)
            tryVerify(() => find("homePlay").activeFocus, 2000, "the focus is back on the item that opened the page")
        }

        // The page is keyed on the app id: when the Library drops the item under it, it is still a .play page (RUY-989).
        function test_a_play_page_whose_item_leaves_stays_a_play_page() {
            installedHopper()
            openPage({ id: tc.hopper })
            const name = page().title
            verify(name !== "" && name !== "starhopper", "the title is the package's name: " + name)
            Library.mockRemoveItem(tc.hopper)
            tryVerify(() => Library.items.find(i => i.id === tc.hopper) === undefined, 2000)
            compare(tc.shell.currentPage, "appDetail", "the page is still open")
            compare(page().title, name, "the name it had, not the id's last part")
            verify(!page().storeDown, "a .play page is never Store-down")
            verify(!find("detailStoreDown").visible)
            verify(find("detail_retry") === null || !find("detail_retry").visible, "no Retry")
            verify(find("fact_source") === null || !find("fact_source").visible, "no Source: Flatpak")
            verify(!find("detailPrimary") || !find("detailPrimary").visible || !find("detailPrimary").text, "nothing to start")
            tryVerify(() => find("fact_appId").activeFocus, 2000, "the focus stays on the page, on its first stop")
        }

        // A standard profile asks an admin's PIN, as for a Flatpak (RUY-499).
        function test_a_standard_profile_enters_an_admin_pin_to_remove_a_play_game() {
            Library.resetMockForTests("play")
            Play.mockSetInstalled("com.example.starhopper", 3)
            start(11)
            openPage({ id: tc.hopper })
            find("detailUninstall").forceActiveFocus()
            keyClick(Qt.Key_Return)
            tryVerify(() => find("uninstallCancel").activeFocus, 2000)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            const pad = find("uninstallPinPad")
            tryVerify(() => pad.shown && pad.activeFocus, 2000, "the admin's PIN pad")
            verify(Play.jobs["play.com.example.starhopper"] === undefined, "nothing runs before the PIN")
            compare(tc.shell.currentPage, "appDetail")
            for (const ch of "1234")
                keyClick(Qt.Key_0 + Number(ch))
            keyClick(Qt.Key_Enter)
            tryCompare(tc.shell, "currentPage", "", 15000)
            tryVerify(() => find("homePlay").activeFocus, 2000)
        }

        // The page was covered (Your activity) while Play removed the game: it goes when it is uncovered.
        function test_a_covered_play_page_closes_when_it_is_uncovered() {
            installedHopper()
            openPage({ id: tc.hopper })
            Play.mockPauseAtPercent(40)
            find("detailUninstall").forceActiveFocus()
            keyClick(Qt.Key_Return)
            tryVerify(() => find("uninstallCancel").activeFocus, 2000)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryVerify(() => page().job !== null && page().job.percent >= 40, 15000)
            page().openRequested("activityGame", { appId: "play.com.example.starhopper" })
            tryCompare(tc.shell, "currentPage", "activityGame")
            Play.mockPauseJobs(false)
            tryVerify(() => Play.jobs["play.com.example.starhopper"] === undefined, 15000)
            compare(tc.shell.currentPage, "activityGame", "the covering page stays")
            tc.shell.closePage()
            tryCompare(tc.shell, "currentPage", "", 5000)
            tryVerify(() => find("homePlay").activeFocus, 2000, "the focus is back on the item that opened the game page")
        }

        // Every phase the two contracts list has its own word on the page: "Working…" is only for one this shell does not know.
        function test_every_job_phase_has_a_word_data() { return [{ tag: "store", least: 4 }, { tag: "play", least: 7 }] }
        function test_every_job_phase_has_a_word(data) {
            const phases = jobPhases[data.tag]
            verify(phases.length >= data.least, "the contract lists them: " + phases)
            verify(phases.every(p => /^[a-z-]*$/.test(p)), "and nothing else: " + phases)
            for (const lang of ["en", "tr"]) {
                DeviceSettings.language = lang
                const unknown = GamePageText.jobPhase("a phase of a later version")
                compare(unknown, lang === "en" ? "Working…" : "Çalışıyor…")
                for (const phase of phases)
                    verify(GamePageText.jobPhase(phase) !== unknown, data.tag + " " + phase + ", " + lang)
            }
            DeviceSettings.language = "en"
        }

        function test_a_running_play_removal_hides_uninstall() {
            installedHopper()
            openPage({ id: tc.hopper })
            Play.mockPauseAtPercent(40)
            Play.remove("play.com.example.starhopper", true)
            tryVerify(() => page().job !== null && page().job.percent >= 40 && page().working, 15000, "Play's job is the page's job")
            verify(!find("detailUninstall").visible, "no second Remove while one runs")
            compare(find("detailPrimary").text, "Removing…", "the button says what runs")
            verify(find("detailPhase").text.startsWith("Removing… · 40 %"), find("detailPhase").text)
            Play.mockPauseJobs(false)
            tryVerify(() => !page().working, 15000)
        }

        // ---- Roll back to the build Play1 kept (RUY-1246) ----

        readonly property string hopperApp: "play.com.example.starhopper"

        // The hopper is installed at build 3 and keeps build 2 (version "1.2.0" in the mock); `admin` as for start().
        function keptHopper(admin) {
            Library.resetMockForTests("play")
            Play.mockSetInstalled("com.example.starhopper", 3)
            Play.mockSetPrevious("com.example.starhopper", 2)
            start(11, admin)
        }

        function toasts() {
            const out = []
            for (let i = 0; i < Notifications.model.count; ++i)
                out.push({ text: Notifications.model.get(i).text, detail: Notifications.model.get(i).detail })
            return out
        }

        function toastWith(text) { return toasts().find(t => t.text === text) }

        // Play answered the page's read of what it keeps.
        function previousAnswered() {
            return playAnsweredSpy.signalArguments.some(a => a[0] === "previous" && a[1] === tc.hopperApp)
        }

        // Focus on the row, Accept: the card is up with Cancel focused.
        function openRollbackCard() {
            tryVerify(() => find("detailRollback").visible, 5000)
            find("detailRollback").forceActiveFocus()
            keyClick(Qt.Key_Return)
            tryVerify(() => find("uninstallCancel").activeFocus, 2000)
        }

        function test_the_rollback_row_needs_a_kept_build() {
            installedHopper()                                   // installed, nothing kept
            openPage({ id: tc.hopper })
            tryVerify(() => previousAnswered(), 5000)
            verify(find("detailUninstall").visible)
            verify(!find("detailRollback").visible, "no kept build, no row")
            compare(page().previous, null)
        }

        function test_the_rollback_row_names_the_kept_version_and_sits_before_uninstall() {
            keptHopper(true)
            openPage({ id: tc.hopper })
            tryVerify(() => find("detailRollback").visible, 5000)
            compare(find("detailRollback").label, "Roll back to 1.2.0")
            find("detailUninstall").forceActiveFocus()
            keyClick(Qt.Key_Up)
            verify(find("detailRollback").activeFocus, "Up from Uninstall… reaches it")
            keyClick(Qt.Key_Down)
            verify(find("detailUninstall").activeFocus, "and Down leaves it for Uninstall…")
        }

        // `version` is free text and only the build number orders updates: two builds of one version are not told apart by it.
        function test_a_kept_build_of_the_same_version_is_the_previous_build() {
            keptHopper(true)
            Play.mockSetPrevious("com.example.starhopper", 2, "1.3.0")
            openPage({ id: tc.hopper })
            tryVerify(() => find("detailRollback").visible, 5000)
            compare(find("detailRollback").label, "Undo the last update")
            DeviceSettings.language = "tr"
            compare(find("detailRollback").label, "Son güncellemeyi geri al")
            DeviceSettings.language = "en"
            openRollbackCard()
            compare(find("uninstallLine").text, "The game goes back to how it was before. Saved games and settings stay on this console.")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryVerify(() => toastWith("Last update undone") !== undefined, 15000)
            compare(toastWith("Last update undone").detail, page().title)
        }

        function test_a_non_play_game_has_no_rollback_row() {
            start()
            openPage({ id: tc.puzzle })
            verify(!find("detailRollback").visible)
            compare(page().previous, null)
        }

        function test_back_from_the_rollback_card_returns_to_the_row() {
            keptHopper(true)
            openPage({ id: tc.hopper })
            openRollbackCard()
            compare(find("uninstallTitle").text, "Roll back " + page().title + "?")
            verify(find("uninstallLine").text.includes("1.2.0"), "the card says which version: " + find("uninstallLine").text)
            verify(!find("uninstallDeleteData").visible)
            compare(find("uninstallGo").text, "Roll back")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("uninstallConfirm").shown, 2000)
            tryVerify(() => find("detailRollback").activeFocus, 2000, "Back: the row has the focus")
            verify(Play.jobs[tc.hopperApp] === undefined, "nothing was asked")
        }

        function test_an_admin_rolls_back_and_follows_the_job() {
            keptHopper(true)
            openPage({ id: tc.hopper })
            Play.mockPauseAtPercent(40)
            openRollbackCard()
            keyClick(Qt.Key_Right)
            verify(find("uninstallGo").activeFocus)
            keyClick(Qt.Key_Return)
            tryVerify(() => !find("uninstallConfirm").shown, 2000)
            verify(!find("uninstallPinPad").shown, "an admin is not asked for a PIN")
            tryVerify(() => page().job !== null && page().job.percent >= 40 && page().working, 15000, "Play's job is the page's job")
            verify(!find("detailRollback").visible, "no second call while it runs")
            verify(find("detailProgress").visible)
            verify(find("detailPhase").text.startsWith("Rolling back… · 40 %"), find("detailPhase").text)
            compare(find("detailPrimary").text, "Rolling back…", "the button says what runs")
            Play.mockPauseJobs(false)
            tryVerify(() => !page().working, 15000)
            tryVerify(() => toastWith("Rolled back to 1.2.0") !== undefined, 5000)
            compare(toastWith("Rolled back to 1.2.0").detail, page().title)
            tryVerify(() => page().previous === null, 5000, "nothing is kept any more")
            verify(!find("detailRollback").visible)
            tryVerify(() => find("detailPrimary").activeFocus, 2000, "the focus is on a stop of the page")
        }

        function test_a_standard_profile_enters_an_admin_pin_to_roll_back() {
            keptHopper(false)
            openPage({ id: tc.hopper })
            openRollbackCard()
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            const pad = find("uninstallPinPad")
            tryVerify(() => pad.shown && pad.activeFocus, 2000, "the admin's PIN pad")
            verify(Play.jobs[tc.hopperApp] === undefined, "nothing runs before the PIN")
            keyClick(Qt.Key_Escape)                              // Back on the PIN pad cancels everything
            tryVerify(() => !find("uninstallConfirm").shown && !pad.shown, 2000)
            tryVerify(() => find("detailRollback").activeFocus, 2000, "Back: the row has the focus")
            verify(Play.jobs[tc.hopperApp] === undefined)
            openRollbackCard()
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryVerify(() => pad.shown && pad.activeFocus, 2000)
            for (const ch of "1234")
                keyClick(Qt.Key_0 + Number(ch))
            keyClick(Qt.Key_Enter)
            tryVerify(() => toastWith("Rolled back to 1.2.0") !== undefined, 15000)
            tryVerify(() => page().previous === null, 5000)
        }

        // The service refuses a rollback the page offered (the row was stale): the sentence, the row goes.
        function test_a_refused_rollback_says_why_and_the_row_follows_the_service() {
            keptHopper(true)
            openPage({ id: tc.hopper })
            tryVerify(() => find("detailRollback").visible, 5000)
            Play.mockSetPrevious("com.example.starhopper", 0)    // it was dropped behind the page's back
            openRollbackCard()
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryVerify(() => toastWith("Not rolled back") !== undefined, 5000)
            compare(toastWith("Not rolled back").detail, "There is no earlier version to go back to.")
            tryVerify(() => !page().working, 5000)
            tryVerify(() => page().previous === null && !find("detailRollback").visible, 5000, "the page reads what Play keeps again")
            tryVerify(() => find("detailPrimary").activeFocus, 2000, "the focus is on a stop of the page")
        }

        function test_a_rollback_that_fails_keeps_the_row() {
            keptHopper(true)
            openPage({ id: tc.hopper })
            openRollbackCard()
            Play.mockFailNext()
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryVerify(() => toastWith("Not rolled back") !== undefined, 5000)
            compare(toastWith("Not rolled back").detail, "The game wasn't rolled back. Try again.")
            tryVerify(() => !page().working && find("detailRollback").visible, 5000, "still kept, still offered")
        }

        // RUY-1265: Play refuses the removal of a game that started (its running-app guard): the page stays and says why;
        // Uninstall comes back, and the focus is where the page put it while the job hid the row (its first stop, Play),
        // as after any removal that did not finish.
        function test_a_play_removal_of_a_running_game_says_close_it_first() {
            installedHopper()
            openPage({ id: tc.hopper })
            Play.mockSetRunning("play.com.example.starhopper", true)
            find("detailUninstall").forceActiveFocus()
            keyClick(Qt.Key_Return)
            tryVerify(() => find("uninstallCancel").activeFocus, 2000)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("detailError").visible, 15000)
            compare(find("detailError").text, "Close the game to uninstall it.")
            compare(tc.shell.currentPage, "appDetail", "the page stays: the game is still installed")
            tryVerify(() => find("detailUninstall").visible, 3000, "Uninstall is offered again")
            tryVerify(() => find("detailPrimary").activeFocus, 3000, "the focus is on the page's first stop")
        }

        // A rollback keeps the data and the newer build can come back: its pill is the neutral glass one; Uninstall's
        // is the danger pill (04 §5 Dialog buttons).
        function test_the_rollback_pill_is_neutral_and_the_uninstall_pill_is_danger() {
            keptHopper(true)
            openPage({ id: tc.hopper })
            openRollbackCard()
            verify(!find("uninstallGo").danger, "Roll back is not a danger pill")
            verify(find("uninstallGo").color !== Theme.dangerFill)
            keyClick(Qt.Key_Right)
            compare(find("uninstallGo").color, Theme.focusFill, "focused: the neutral focus fill")
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("detailRollback").activeFocus, 2000)
            find("detailUninstall").forceActiveFocus()
            keyClick(Qt.Key_Return)
            tryVerify(() => find("uninstallCancel").activeFocus, 2000)
            verify(find("uninstallGo").danger, "Uninstall stays a danger pill")
            compare(find("uninstallGo").color, Theme.dangerFill)
        }

        // RUY-1265: Play refuses a rollback of a game that started: the sentence is the guard's, the game page stays.
        function test_a_rollback_of_a_running_game_says_close_it_first() {
            keptHopper(true)
            openPage({ id: tc.hopper })
            Play.mockSetRunning(tc.hopperApp, true)
            openRollbackCard()
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryVerify(() => toastWith("Not rolled back") !== undefined, 15000)
            compare(toastWith("Not rolled back").detail, "Close the game to roll it back.")
            compare(tc.shell.currentPage, "appDetail")
            tryVerify(() => !page().working && find("detailRollback").visible, 5000, "still kept, still offered")
        }

        // ---- screenshots (dev.ps1 shots; English and Turkish, 1080p and 720p) ----

        // ---- Your activity (RUY-532) ----

        readonly property string today: "2026-11-07"

        // One session: `ago` days before today, at 18:00 UTC, `secs` of play.
        function mk(app, ago, secs) {
            const d = new Date(Date.UTC(2026, 10, 7 - ago, 18, 0))
            return { appId: app, start: d.getTime() / 1000, seconds: secs, reason: "quit",
                     day: d.toISOString().slice(0, 10) }
        }

        function seedRuns() {
            Usage.mockSetData("p2", [mk("org.example.Puzzle", 0, 1800), mk("org.example.Puzzle", 3, 3000),
                                     mk("org.example.Puzzle", 20, 600), mk("org.example.Racer", 1, 900),
                                     mk("org.example.Player", 1, 7200), mk("org.example.Player", 2, 60)], today)
        }

        // [value, caption] of a stat.
        function stat(name) {
            const item = find(name)
            return [item.children[0].text, item.children[1].text]
        }

        function test_activity_shows_for_an_installed_game_with_its_numbers() {
            seedRuns()
            start()
            openPage({ id: tc.puzzle })
            tryVerify(() => find("detailActivity").visible, 2000)
            compare(find("detailActivitySection").visible, true)
            compare(find("activityHeading").text, "Your activity")
            compare(stat("activityTotal"), ["1 h 30 min", "Time played"])
            compare(stat("activityLast"), ["Today", "Last played"])
            compare(stat("activitySessions"), ["3", "Times played"])
            compare(find("detailActivity").width, find("detailColumn").width)
            compare(find("detailActivity").height, 176 * page().u)
            compare(find("activityBars").highlightIndex, 29)
            compare(find("activityBars").values.length, 30)
            verify(!find("activityMessage").visible)
            // the first block of a game with no pictures and no description: 64 under the header
            tryVerify(() => Math.abs(find("detailActivitySection").y - find("detailHeader").coverBottom - Theme.spaceXxl * page().u) <= 1, 3000)
        }

        function test_an_app_says_used_and_opened() {
            seedRuns()
            start()
            Store.install("org.example.Player", "", "", ["host-files"])
            tryVerify(() => Store.app("org.example.Player").installed === true, 5000)
            tryVerify(() => Store.jobs["org.example.Player"] === undefined, 5000)
            openPage({ id: "flatpak:org.example.Player" })
            tryVerify(() => find("detailActivity").visible, 2000)
            compare(stat("activityTotal"), ["2 h 1 min", "Time used"])
            compare(stat("activityLast"), ["Yesterday", "Last used"])
            compare(stat("activitySessions"), ["2", "Times opened"])
        }

        function test_activity_is_in_turkish() {
            seedRuns()
            DeviceSettings.language = "tr"
            start()
            openPage({ id: tc.puzzle })
            tryVerify(() => find("detailActivity").visible, 2000)
            compare(find("activityHeading").text, "Etkinliğiniz")
            compare(stat("activityTotal")[1], "Oynama süresi")
            compare(stat("activitySessions")[1], "Oynama sayısı")
            keyClick(Qt.Key_Down)
            verify(find("detailActivity").activeFocus)
            compare(hintVerbs(), "accept Tümünü gör|back Geri")
        }

        function test_activity_for_a_game_not_installed_only_with_runs() {
            start()
            openPage({ appId: "org.example.Racer" })
            compare(page().installed, false)
            tryCompare(Usage, "ready", true)
            compare(find("detailActivitySection").visible, false, "not installed, no runs")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "")
            seedRuns()
            Usage.mockTouch("p2")
            openPage({ appId: "org.example.Racer" })
            tryVerify(() => find("detailActivitySection").visible, 3000, "not installed, with runs")
            compare(stat("activitySessions")[0], "1")
        }

        function test_activity_is_not_there_for_steam_or_a_guest() {
            Usage.mockSetData("p2", [mk("steam:730", 0, 600), mk("org.example.Puzzle", 0, 600)], today)
            start()
            tc.shell.openPage("appDetail", { id: "steam:730" })
            tryCompare(tc.shell, "currentPage", "appDetail")
            tryVerify(() => find("fact_source") && find("fact_source").activeFocus, 2000)
            compare(find("detailActivitySection").visible, false, "never for a Steam item")
            tc.shell.closePage()
            tryCompare(tc.shell, "currentPage", "")
            Usage.mockSetData("p3", [mk("org.example.Puzzle", 0, 600)], today)
            Profiles.switchTo("p3", "")                  // Sam, the Guest role
            tryCompare(Profiles, "activeProfile", "p3")
            compare(Profiles.active.role, "guest")
            tc.shell.openPage("appDetail", { id: tc.puzzle })
            tryCompare(tc.shell, "currentPage", "appDetail")
            tryVerify(() => find("detailPrimary") && find("detailPrimary").activeFocus, 2000)
            compare(find("detailActivitySection").visible, false, "never for a Guest")
        }

        function test_not_played_is_a_sentence_and_not_a_stop() {
            start()
            openPage({ id: tc.puzzle })
            tryCompare(Usage, "ready", true)
            compare(find("detailActivitySection").visible, true, "installed")
            verify(find("activityMessage").visible)
            compare(find("activityMessage").text, "You have not played this yet. When you do, the time you spend shows up here.")
            verify(!find("detailActivity").visible)
            keyClick(Qt.Key_Down)
            verify(!find("detailActivity").activeFocus, "skipped by Down")
            verify(find("detailPermissions").activeFocus, "went on to This game can")
        }

        function test_loading_before_the_ledger_is_read() {
            Usage.mockRefreshDelayed(1500)
            start()
            openPage({ id: tc.puzzle })
            compare(Usage.ready, false)
            verify(find("activityMessage").visible)
            compare(find("activityMessage").text, "Loading…")
            verify(!find("detailActivity").visible)
            tryCompare(Usage, "ready", true, 5000)
            Usage.mockRefreshDelayed(0)
        }

        function test_accept_opens_the_activity_page_and_back_returns_to_the_block() {
            host.width = 1920
            host.height = 1080
            seedRuns()
            start()
            openPage({ id: tc.puzzle })
            tryVerify(() => find("detailActivity").visible, 2000)
            keyClick(Qt.Key_Down)
            verify(find("detailActivity").activeFocus, "Down from the buttons: the block")
            // the block's bottom edge and ring stay inside the viewport's clip (1080p: the Page frame leaves it ~7 short)
            const block = find("detailActivity")
            const viewport = find("detailViewport")
            tryVerify(() => block.mapToItem(viewport, 0, block.height).y + Theme.focusRingWidth * page().u <= page().viewHeight + 0.5, 2000,
                      "the focused ring's bottom lies inside detailViewport")
            compare(hintVerbs(), "accept See all|back Back")
            keyClick(Qt.Key_Return)
            tryCompare(tc.shell, "currentPage", "activityGame")
            compare(tc.shell.currentParams.appId, "org.example.Puzzle")
            keyClick(Qt.Key_Escape)
            tryCompare(tc.shell, "currentPage", "appDetail")
            tryVerify(() => find("detailActivity").activeFocus, 2000, "Back: the focus is on the block again")
            keyClick(Qt.Key_Down)
            verify(find("detailPermissions").activeFocus, "Down: This game can")
            keyClick(Qt.Key_Up)
            verify(find("detailActivity").activeFocus)
            keyClick(Qt.Key_Up)
            verify(find("detailPrimary").activeFocus)
            tryCompare(page(), "offset", 0, 2000, "back on the buttons the column is at 0")
            host.width = 1280
            host.height = 720
        }

        function settle() { wait(900) }

        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            for (const size of [[1280, 720, "720p"], [1920, 1080, "1080p"]])
            for (const lang of ["en", "tr"]) {
                host.width = size[0]
                host.height = size[1]
                DeviceSettings.language = lang
                Library.resetMockForTests("chess")
                Session.mockReset()
                Store.mockReset()
                start(11)
                tryVerify(() => Store.catalogue.length > 0)
                // not installed
                openPage({ appId: "org.example.Racer" })
                tryCompare(page(), "detailsReady", true)
                settle()
                grabImage(tc.shell).save(shotsDir + "/" + "100-game-page-not-installed-" + lang + "-" + size[2] + ".png")
                keyClick(Qt.Key_Down)
                keyClick(Qt.Key_Down)
                settle()
                grabImage(tc.shell).save(shotsDir + "/" + "101-game-page-information-" + lang + "-" + size[2] + ".png")
                keyClick(Qt.Key_Escape)
                tryCompare(tc.shell, "currentPage", "")
                // installed, with an update
                openPage({ id: "flatpak:org.example.Chess" })
                tryCompare(page(), "detailsReady", true)
                settle()
                grabImage(tc.shell).save(shotsDir + "/" + "102-game-page-update-" + lang + "-" + size[2] + ".png")
                for (let i = 0; i < 20; ++i)
                    keyClick(Qt.Key_Down)
                settle()
                grabImage(tc.shell).save(shotsDir + "/" + "103-game-page-manage-" + lang + "-" + size[2] + ".png")
                keyClick(Qt.Key_Escape)
                tryCompare(tc.shell, "currentPage", "")
                // installed, with runs: Your activity focused (RUY-532)
                seedRuns()
                Usage.mockTouch("p2")
                openPage({ id: tc.puzzle })
                tryVerify(() => find("detailActivity").visible, 3000)
                keyClick(Qt.Key_Down)
                tryVerify(() => find("detailActivity").activeFocus, 2000)
                settle()
                grabImage(tc.shell).save(shotsDir + "/" + "108-game-page-activity-" + lang + "-" + size[2] + ".png")
                keyClick(Qt.Key_Escape)
                tryCompare(tc.shell, "currentPage", "")
                // running
                const instance = launchBare("org.example.Puzzle")
                const app = addWindow({ pid: Session.mockPidOf(instance) })
                tryVerify(() => app.activeFocus, 2000)
                goHome()
                tc.shell.openPage("appDetail", { id: tc.puzzle })
                tryCompare(tc.shell, "currentPage", "appDetail")
                tryVerify(() => page() && page().primaryKind === "resume", 2000)
                settle()
                grabImage(tc.shell).save(shotsDir + "/" + "104-game-page-running-" + lang + "-" + size[2] + ".png")
                tc.shell.closePage()
                // Steam
                tc.shell.openPage("appDetail", { id: "steam:730" })
                tryCompare(tc.shell, "currentPage", "appDetail")
                tryVerify(() => find("fact_source") && find("fact_source").activeFocus, 2000)
                settle()
                grabImage(tc.shell).save(shotsDir + "/" + "105-game-page-steam-" + lang + "-" + size[2] + ".png")
                tc.shell.closePage()
                // an install that failed
                tc.shell.openPage("appDetail", { appId: "org.example.Broken" })
                tryCompare(tc.shell, "currentPage", "appDetail")
                tryVerify(() => find("detailPrimary") && find("detailPrimary").activeFocus, 2000)
                tryVerify(() => page() !== null && page().detailsReady, 3000)
                keyClick(Qt.Key_Return)
                tryVerify(() => find("detailError").visible, 5000)
                settle()
                grabImage(tc.shell).save(shotsDir + "/" + "107-game-page-error-" + lang + "-" + size[2] + ".png")
                tc.shell.closePage()
                // the Store does not answer
                Store.mockServiceLost()
                tryVerify(() => !Store.available)
                tc.shell.openPage("appDetail", { id: tc.puzzle })
                tryCompare(tc.shell, "currentPage", "appDetail")
                tryVerify(() => find("detail_retry") !== null, 2000)
                settle()
                grabImage(tc.shell).save(shotsDir + "/" + "106-game-page-store-down-" + lang + "-" + size[2] + ".png")
                Store.mockServiceRegained()
                tc.shell.destroy()
                wait(100)
            }
            host.width = 1280
            host.height = 720
        }

        // Nobody can read what an app or an update may do (RUY-2315): the line at the buttons and the section.
        function test_zz_screenshots_permissions_unknown() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            for (const lang of ["en", "tr"]) {
                DeviceSettings.language = lang
                for (const [appId, name] of [["org.example.Racer", "install"], ["org.example.Chess", "update"]]) {
                    Library.resetMockForTests("chess")
                    Session.mockReset()
                    Store.mockReset()
                    Store.mockPermissionsCallerAdmin(false)
                    start(11)
                    Store.mockPermissionsReadable(false)
                    openPage({ appId: appId })
                    tryCompare(page(), "detailsReady", true)
                    verify(page().needsAdminPin)
                    settle()
                    const shot = part => shotsDir + "/116-game-page-permissions-unknown-" + name + part + "-" + lang + ".png"
                    grabImage(tc.shell).save(shot(""))
                    for (let i = 0; i < 8 && (name === "update" ? !find("detailPermissions").activeFocus : !find("fact_developer")?.activeFocus); ++i)
                        keyClick(Qt.Key_Down)
                    settle()
                    grabImage(tc.shell).save(shot("-section"))
                    if (name === "install") {
                        page().press("install")
                        tryVerify(() => find("detailPinPad").shown)
                        keyClick(Qt.Key_Escape)
                        tryVerify(() => !find("detailPinPad").shown)
                        Store.install(appId)
                        tryVerify(() => find("detailError").visible, 3000)
                        settle()
                        grabImage(tc.shell).save(shot("-refused"))
                    }
                    tc.shell.destroy()
                    wait(100)
                }
            }
        }

        // A job that waits, on a page opened after it was asked for; and the press that came before the details (RUY-2312).
        function test_zz_screenshots_waiting_and_press_again() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            for (const lang of ["en", "tr"]) {
                DeviceSettings.language = lang
                Store.mockReset()
                start(undefined, true)
                Store.mockPauseJobs(true)
                Store.install("org.example.Platformer")     // runs first
                Store.install("org.example.Racer")
                openPage({ appId: "org.example.Racer" })
                verify(page().working)
                settle()
                grabImage(tc.shell).save(shotsDir + "/118-game-page-waiting-" + lang + ".png")
                keyClick(Qt.Key_Escape)
                tryVerify(() => page() === null, 2000)
                openPage({ appId: "org.example.Stream" })
                tryCompare(page(), "detailsReady", true)
                page().detailsReady = false                 // the mock answers at once
                keyClick(Qt.Key_Return)
                Store.loadApp("org.example.Stream")
                tryVerify(() => find("detailPressAgain").visible, 2000)
                settle()
                grabImage(tc.shell).save(shotsDir + "/119-game-page-press-again-" + lang + ".png")
                Store.mockPauseJobs(false)
                tc.shell.destroy()
                wait(100)
            }
        }

        // The app asks for more than an admin was shown (RUY-2312).
        function test_zz_screenshots_asks_for_more() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            for (const lang of ["en", "tr"]) {
                DeviceSettings.language = lang
                Store.mockReset()
                Store.mockPermissionsCallerAdmin(false)
                start()
                openPage({ appId: "org.example.Stream" })
                Store.install("org.example.Stream", "p1", "1234")   // shown nothing
                tryVerify(() => find("detailError").visible, 5000)
                tryCompare(page(), "detailsReady", true)
                settle()
                grabImage(tc.shell).save(shotsDir + "/117-game-page-asks-for-more-" + lang + ".png")
                tc.shell.destroy()
                wait(100)
            }
        }

        // The Store refused an app and an update for their folders (RUY-2227).
        function test_zz_screenshots_refused() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            for (const lang of ["en", "tr"]) {
                DeviceSettings.language = lang
                for (const [appId, name] of [["org.example.Racer", "install"], ["org.example.Chess", "update"]]) {
                    Library.resetMockForTests("chess")
                    Session.mockReset()
                    Store.mockReset()
                    start(11, true)
                    Store.mockSetRefused(appId)
                    tc.shell.openPage("appDetail", { appId: appId })
                    tryCompare(tc.shell, "currentPage", "appDetail")
                    tryVerify(() => page() !== null && page().detailsReady, 3000)
                    const button = page().primaryKind === name ? "detailPrimary" : "detail_update"
                    tryVerify(() => find(button) !== null, 2000)
                    find(button).forceActiveFocus()
                    keyClick(Qt.Key_Return)
                    tryVerify(() => find("detailError").visible, 5000)
                    settle()
                    grabImage(tc.shell).save(shotsDir + "/" + "115-game-page-refused-" + name + "-" + lang + ".png")
                    tc.shell.destroy()
                    wait(100)
                }
            }
        }

        // A running app with the Store down: the widest button row of the page, Resume, Close app and Try again (RUY-1596).
        function test_zz_screenshots_app_running_store_down() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            for (const size of [[1280, 720, "720p"], [1920, 1080, "1080p"]])
            for (const lang of ["en", "tr"]) {
                host.width = size[0]
                host.height = size[1]
                DeviceSettings.language = lang
                Library.resetMockForTests("unlisted")
                Session.mockReset()
                Store.mockReset()
                start(11)
                const instance = launchBare("org.example.Unlisted")
                const app = addWindow({ pid: Session.mockPidOf(instance) })
                tryVerify(() => app.activeFocus, 2000)
                goHome()
                Store.mockServiceLost()
                tryVerify(() => !Store.available)
                tc.shell.openPage("appDetail", { id: "flatpak:org.example.Unlisted" })
                tryCompare(tc.shell, "currentPage", "appDetail")
                tryVerify(() => page() && page().primaryKind === "resume" && find("detail_retry") !== null, 2000)
                settle()
                grabImage(tc.shell).save(shotsDir + "/" + "114-app-page-running-store-down-" + lang + "-" + size[2] + ".png")
                Store.mockServiceRegained()
                tc.shell.destroy()
                wait(100)
            }
            host.width = 1280
            host.height = 720
        }

        // An installed .play game: Manage with Permissions and Uninstall (RUY-925).
        function test_zz_screenshots_play() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            for (const lang of ["en", "tr"]) {
                DeviceSettings.language = lang
                installedHopper()
                openPage({ id: tc.hopper })
                tryVerify(() => find("detailUninstall").visible, 2000)
                for (let i = 0; i < 20 && !find("detailUninstall").activeFocus; ++i)
                    keyClick(Qt.Key_Down)
                tryVerify(() => find("detailUninstall").activeFocus, 2000)
                settle()
                grabImage(tc.shell).save(shotsDir + "/" + "109-game-page-play-uninstall-" + lang + ".png")
                tc.shell.destroy()
                wait(100)
            }
        }

        // An updated .play game: the Roll back row in Manage, its card and the job in progress (RUY-1246).
        function test_zz_screenshots_play_rollback() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            for (const lang of ["en", "tr"]) {
                DeviceSettings.language = lang
                while (Notifications.model.count > 0)
                    Notifications.dismiss(Notifications.model.get(0).toastId)
                keptHopper(true)
                openPage({ id: tc.hopper })
                tryVerify(() => find("detailRollback").visible, 5000)
                for (let i = 0; i < 20 && !find("detailRollback").activeFocus; ++i)
                    keyClick(Qt.Key_Down)
                tryVerify(() => find("detailRollback").activeFocus, 2000)
                settle()
                grabImage(tc.shell).save(shotsDir + "/" + "110-game-page-play-rollback-" + lang + ".png")
                keyClick(Qt.Key_Return)
                tryVerify(() => find("uninstallCancel").activeFocus, 2000)
                settle()
                grabImage(tc.shell).save(shotsDir + "/" + "111-game-page-play-rollback-card-" + lang + ".png")
                Play.mockPauseAtPercent(40)
                keyClick(Qt.Key_Right)
                keyClick(Qt.Key_Return)
                tryVerify(() => page().job !== null && page().job.percent >= 40, 15000)
                settle()
                grabImage(tc.shell).save(shotsDir + "/" + "112-game-page-play-rollback-progress-" + lang + ".png")
                Play.mockPauseJobs(false)
                tryVerify(() => !page().working, 15000)
                tryVerify(() => toastWith(NamedToasts.rolledBackTo.replace("%1", "1.2.0")) !== undefined, 5000)
                settle()
                grabImage(tc.shell).save(shotsDir + "/" + "113-game-page-play-rollback-done-" + lang + ".png")
                tc.shell.destroy()
                wait(100)
            }
        }
    }
}
