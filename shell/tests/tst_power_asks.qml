pragma ComponentBehavior: Bound
import QtQuick
import QtTest
import RuyaShell

// Sleep, Restart and Turn off ask only when something would be lost (02 §1.4b, RUY-2118): the gate `PowerConfirm.request` from
// the power card, the Hub and the Power page. What counts and every sentence: tst_running_work.
Item {
    id: host
    width: 1280
    height: 720

    Component { id: shellComponent; Shell { anchors.fill: parent; version: "test"; focus: true } }
    Component {
        id: watchComponent
        QtObject {
            required property var of
            property var said: []
            readonly property string words: of.text
            onWordsChanged: said.push(words)
        }
    }

    TestCase {
        id: tc
        name: "PowerAsks"
        when: windowShown

        property Shell shell: null

        readonly property string racer: "org.example.Racer"
        readonly property string appOpen: "Turbo Racer is open. Unsaved progress may be lost."
        readonly property string otherOpen: "Another profile has an app open. Unsaved progress may be lost."
        readonly property string loads: "A download is running and has to start again."
        readonly property string loadsAsleep: "A download is running. It waits until the console wakes."
        readonly property string perhaps: "Something may still be running."

        function find(name) { return findChild(tc.shell, name) }
        function card() { return find("powerCard") }
        function hub() { return find("systemPanel") }
        function questionOf(surface) { return find(surface === "page" ? "powerConfirmDialog" : "overlayPowerConfirm") }
        function wordsOf(question) { return findChild(question, "powerConfirmDetail").text }
        function onCancel(question) { return findChild(question, "powerCancel").activeFocus }
        function known() { return RunningWork.appsKnown && RunningWork.jobsKnown }
        function focusItem() { return tc.shell.Window.activeFocusItem }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.language = "en"
            Library.resetMockForTests("")
            Session.mockReset()
            Store.mockReset()
            Play.mockReset()
            GameData.mockReset()
            GameData.mockFault("")
            Update.mockReset()
            Power.mockReset()
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            tryVerify(() => find("profileList").activeFocus, 2000, "the picker has the focus")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)                     // Ada has no PIN
            tryCompare(Profiles, "activeProfile", "p2")
            tryVerify(() => find("homePlay").activeFocus, 2000, "Play takes the focus")
            RunningWork.refresh()                       // the last test's services may have been silent
            tryVerify(() => Library.available && Power.canSuspend && known(), 2000)
        }
        function cleanup() {
            keyRelease(Qt.Key_HomePage)
            host.width = 1280
            host.height = 720
            DeviceSettings.language = "en"
            DeviceSettings.theme = "dreamglass"
            Session.mockReset()
            Store.mockReset()
            GameData.mockFault("")
            Power.mockReset()
        }

        // ---- the three surfaces ----------------------------------------------------------------------------------

        function openSurface(surface) {
            if (surface === "card") {
                keyPress(Qt.Key_HomePage)
                tryVerify(() => card().activeFocus, 3000, "the card")
                keyRelease(Qt.Key_HomePage)
            } else if (surface === "hub") {
                keyClick(Qt.Key_HomePage)
                tryVerify(() => hub().open && find("systemActions").activeFocus, 2000, "the Hub")
            } else {
                tc.shell.openPage("power")
                tryVerify(() => find("powerSuspend") !== null && find("powerSuspend").activeFocus, 2000, "the Power page")
            }
        }
        function rowReady(surface, action) {
            if (surface === "card")
                return card().currentId === action
            if (surface === "hub")
                return hub().currentKey === action
            return find({ suspend: "powerSuspend", restart: "powerRestart", poweroff: "powerOff" }[action]).activeFocus
        }
        // The focus goes to the row of `action`, wherever the surface has it now; opens the surface when it is not there.
        function goTo(surface, action) {
            const there = surface === "card" ? card().shown : surface === "hub" ? hub().open : tc.shell.currentPage === "power"
            if (!there)
                openSurface(surface)
            if (surface === "hub" && !hub().powerMode) {
                for (let i = 0; i < 30 && hub().currentKey !== "panel:power"; ++i)
                    keyClick(hub().currentRow === "panels" ? Qt.Key_Right : Qt.Key_Down)
                keyClick(Qt.Key_Return)
                tryVerify(() => hub().powerMode, 2000)
            }
            for (let i = 0; i < 4; ++i)
                keyClick(Qt.Key_Up)
            for (let i = 0; i < 4 && !rowReady(surface, action); ++i)
                keyClick(Qt.Key_Down)
            verify(rowReady(surface, action), surface + ": on " + action)
        }
        function press(surface, action) {
            goTo(surface, action)
            tryVerify(() => hangs || known(), 2000)
            keyClick(Qt.Key_Return)
        }
        property bool hangs: false

        // ---- what runs -------------------------------------------------------------------------------------------

        function runs(appId, profile) {
            Session.launch(appId, profile)
            tryVerify(() => Session.running.some(r => r.appId === appId && r.state === "running") && Session.known, 3000, appId + " runs")
            return Session.running.find(r => r.appId === appId).instance
        }
        function downloads() {
            Store.install("org.example.Platformer")
            tryVerify(() => Store.queue.some(j => j.state === "running"), 3000, "a download runs")
            Store.mockPauseJobs(true)
        }
        function make(what) {
            hangs = what === "no answer"
            if (what === "an app" || what === "an app and a download")
                runs(racer, "p2")
            if (what === "another profile's app, frozen") {
                runs(racer, "p1")
                Session.mockSleep()
                Session.mockWake()
                tryVerify(() => Session.running[0].frozen === true, 2000)
            }
            if (what === "a download" || what === "an app and a download")
                downloads()
            if (what === "a paused download") {
                downloads()
                Store.mockPauseJobs(false)
                Store.pauseJob(Store.queue[0].id)
                tryVerify(() => Store.queue.length === 1 && Store.queue[0].state === "paused", 3000)
            }
            if (what === "no answer") {                 // neither the apps nor the jobs are known
                GameData.mockFault("failed")
                Session.mockListRunningTimesOut(20000)
                RunningWork.refresh()
                tryVerify(() => Store.known && !RunningWork.jobsKnown && !RunningWork.appsKnown, 2000)
            }
        }

        // ---- when it asks ----------------------------------------------------------------------------------------

        function test_it_asks_only_when_something_would_be_lost_data() {
            const rows = []
            for (const surface of ["card", "hub", "page"]) {
                for (const [what, ends, sleep] of [
                        ["nothing", "", ""],
                        ["an app", appOpen, ""],
                        ["another profile's app, frozen", otherOpen, ""],
                        ["a download", loads, loadsAsleep],
                        ["an app and a download", appOpen + "\n" + loads, loadsAsleep],
                        ["a paused download", "", ""],
                        ["no answer", perhaps, perhaps]])
                    rows.push({ tag: surface + ": " + what, surface: surface, what: what, ends: ends, sleep: sleep })
            }
            return rows
        }
        function test_it_asks_only_when_something_would_be_lost(data) {
            make(data.what)
            const asks = questionOf("card")
            let calls = 0
            for (const action of ["suspend", "restart", "poweroff"]) {
                const words = action === "suspend" ? data.sleep : data.ends
                press(data.surface, action)
                const question = questionOf(data.surface)
                if (words === "") {
                    calls += 1
                    tryCompare(Power, "actionCount", calls, 2000, action + " acts at once")
                    compare(Power.lastAction, action)
                    verify(!question.shown && !asks.shown, action + " does not ask")
                    tryVerify(() => !Power.busy)
                } else {
                    tryVerify(() => question.shown && onCancel(question), 2000, action + " asks, on Cancel")
                    compare(question.action, action)
                    compare(wordsOf(question), words, action)
                    keyClick(Qt.Key_Escape)
                    tryVerify(() => !question.shown, 2000)
                    tryVerify(() => rowReady(data.surface, action), 2000, "back on its row")
                }
                wait(20)
                compare(Power.actionCount, calls, action + ": one call at most")
            }
            // What follows a choice that did not ask is what follows a confirmed one.
            if (data.what === "nothing") {
                tryVerify(() => !card().shown && !hub().open, 2000)
                tryVerify(() => data.surface === "page" ? find("powerOff").activeFocus : find("homePlay").activeFocus, 2000, "not " + focusItem())
            }
        }

        // "Restart now" of an update that is ready asks whatever runs (02 §1.6), and then says it.
        function test_restart_now_always_asks_data() { return [{ tag: "nothing", words: "" }, { tag: "an app", words: appOpen }] }
        function test_restart_now_always_asks(data) {
            make(data.tag)
            tc.shell.runNotificationAction({ id: 1, source: "updates" }, "restart")
            const question = questionOf("card")
            tryVerify(() => question.shown && onCancel(question), 2000)
            compare(wordsOf(question), data.words)
            tryCompare(question, "opacity", 1)
            compare(findChild(question, "powerConfirmDetail").visible, data.words !== "", "no empty line")
            compare(Power.actionCount, 0)
        }

        // ---- one call --------------------------------------------------------------------------------------------

        // A second press comes while logind takes the console down: it refuses that one, and the shell would say "Could not restart".
        function test_one_call_data() {
            const rows = []
            for (const surface of ["card", "hub", "page"])
                for (const action of ["suspend", "restart", "poweroff"])
                    for (const how of ["a double press", "held", "confirmed twice"])
                        rows.push({ tag: surface + ", " + action + ", " + how, surface: surface, action: action, how: how })
            return rows
        }
        function test_one_call(data) {
            Power.mockGoesDown(true)
            if (data.how === "confirmed twice")
                make("an app and a download")
            goTo(data.surface, data.action)
            tryVerify(() => known(), 2000)
            if (data.how === "held") {
                keySender.hold(host.Window.window, Qt.Key_Return, 5)
            } else {
                keyClick(Qt.Key_Return)
                if (data.how === "confirmed twice") {
                    tryVerify(() => onCancel(questionOf(data.surface)), 2000)
                    keyClick(Qt.Key_Right)
                    keyClick(Qt.Key_Return)
                }
                keyClick(Qt.Key_Return)
            }
            wait(100)
            compare(Power.actionCount, 1)
            compare(Power.lastAction, data.action)
        }
        // The console woke, or logind gave the restart up: the next press counts.
        function test_after_the_wake_it_acts_again() {
            Power.mockGoesDown(true)
            press("page", "suspend")
            tryVerify(() => Power.actionCount === 1 && Power.busy)
            wait(50)
            verify(Power.busy, "logind has answered and still prepares")
            keyClick(Qt.Key_Return)
            compare(Power.actionCount, 1)
            Power.mockGoesDown(false)
            verify(!Power.busy)
            keyClick(Qt.Key_Return)
            tryCompare(Power, "actionCount", 2)
        }

        // ---- the question is open --------------------------------------------------------------------------------

        function test_the_text_follows_what_runs_data() { return [{ tag: "card" }, { tag: "hub" }, { tag: "page" }] }
        function test_the_text_follows_what_runs(data) {
            downloads()
            press(data.tag, "restart")
            const question = questionOf(data.tag)
            const stands = words => {
                tryVerify(() => wordsOf(question) === words, 5000, "not " + wordsOf(question))
                verify(question.shown && onCancel(question), "the focus stays on Cancel")
                compare(findChild(question, "powerConfirmTitle").text, "Restart now?")
                compare(Power.actionCount, 0, "nothing acts by itself")
            }
            stands(loads)
            const run = runs(racer, "p2")
            stands(appOpen + "\n" + loads)
            Store.mockPauseJobs(false)                  // the download ends
            stands(appOpen)
            Session.stop(run)
            stands("")
            wait(100)
            stands("")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(Power, "actionCount", 1)
            verify(!question.shown, "and Confirm does not ask again")
        }

        // The answer that was missing when the row was pressed.
        function test_a_late_answer_data() {
            return [{ tag: "apps", late: () => Session.mockListRunningLate(500) },
                    { tag: "jobs", late: () => Store.mockListJobsDelayed(500) }]
        }
        function test_a_late_answer(data) {
            openSurface("card")
            tryVerify(() => known(), 2000)
            data.late()
            hangs = true
            press("card", "restart")
            const question = questionOf("card")
            tryVerify(() => question.shown && onCancel(question), 2000, "it asks")
            compare(wordsOf(question), perhaps)
            tryVerify(() => known(), 2000, "the answer")
            compare(wordsOf(question), "", "nothing runs")
            wait(100)
            verify(question.shown && onCancel(question), "it still asks, on Cancel")
            compare(Power.actionCount, 0)
        }

        // A service that hangs keeps its name: only a read finds out, so each surface reads when it opens.
        function test_every_surface_asks_the_services_data() { return [{ tag: "card" }, { tag: "hub" }, { tag: "page" }] }
        function test_every_surface_asks_the_services(data) {
            verify(known())
            Session.mockListRunningTimesOut(20000)
            if (data.tag === "hub")
                hub().open = true                       // not by Guide, whose press reads (the card's row)
            else
                openSurface(data.tag)
            verify(!RunningWork.appsKnown, "it was asked")
            tryVerify(() => RunningWork.jobsKnown, 2000, "the others have answered")
            hangs = true
            press(data.tag, "restart")
            tryVerify(() => questionOf(data.tag).shown, 2000)
            compare(wordsOf(questionOf(data.tag)), perhaps)
        }

        // A press of Guide does not make an open question say that it does not know; a hold asks again for the card it opens.
        function test_guide_over_the_question_does_not_change_its_words() {
            make("an app")
            press("card", "restart")
            const question = questionOf("card")
            tryVerify(() => onCancel(question), 2000)
            const watch = createTemporaryObject(watchComponent, host, { of: findChild(question, "powerConfirmDetail") })
            watch.said = []
            keyClick(Qt.Key_HomePage)
            wait(50)
            verify(question.shown && onCancel(question), "a tap does nothing here")
            Session.mockListRunningTimesOut(20000)
            openSurface("card")
            verify(!question.shown)
            verify(!RunningWork.appsKnown, "the hold asked")
            wait(Theme.pageMs + 100)
            compare(watch.said, [], "nor while it fades")
        }

        function test_a_profile_switch_takes_the_question_away_data() { return [{ tag: "card" }, { tag: "hub" }, { tag: "page" }] }
        function test_a_profile_switch_takes_the_question_away(data) {
            make("an app and a download")
            press(data.tag, "poweroff")
            tryVerify(() => questionOf(data.tag).shown, 2000)
            Profiles.lock()
            tryVerify(() => find("profileList").activeFocus, 2000, "the picker, not " + focusItem())
            verify(!questionOf("card").shown)
            verify(tc.shell.currentPage !== "power")
            keyClick(Qt.Key_Down)
            wait(50)
            compare(Power.actionCount, 0)
        }

        // Over a PIN pad that is half typed: the choice is the card's, and the next digit goes on where the pad was.
        function test_over_a_half_typed_pin_data() { return [{ tag: "it acts", asks: false }, { tag: "it asks", asks: true }] }
        function test_over_a_half_typed_pin(data) {
            if (data.asks)
                make("a download")
            Profiles.lock()
            tryVerify(() => find("profileList").activeFocus, 2000)
            const pad = find("pinPad")
            pad.open(Profiles.profiles.find(p => p.hasPin))
            tryVerify(() => pad.shown && pad.activeFocus, 2000)
            keyClick(Qt.Key_1)
            keyClick(Qt.Key_2)
            press("card", "suspend")
            if (data.asks) {
                tryVerify(() => onCancel(questionOf("card")), 2000)
                keyClick(Qt.Key_3)
                keyClick(Qt.Key_Return)                 // Cancel
                tryVerify(() => card().activeFocus, 2000)
                keyClick(Qt.Key_Escape)
            }
            tryVerify(() => !card().shown && pad.activeFocus, 2000, "back in the pad, not " + focusItem())
            compare(pad.entered, "12")
            keyClick(Qt.Key_4)
            compare(pad.entered, "124", "the next digit lands on it")
            compare(Power.actionCount, data.asks ? 0 : 1)
        }

        // The centre's "Restart now?" goes with the sign-out, and the picker has the keys.
        function test_the_centres_question_at_a_sign_out() {
            tc.shell.runNotificationAction({ id: 1, source: "updates" }, "restart")
            tryVerify(() => onCancel(questionOf("card")), 2000)
            Profiles.lock()
            tryVerify(() => !questionOf("card").shown && find("profileList").activeFocus, 2000, "not " + focusItem())
            const at = find("profileList").currentIndex
            keyClick(Qt.Key_Right)
            compare(find("profileList").currentIndex, at + 1, "a key reaches the picker")
            compare(Power.actionCount, 0)
        }

        // ---- the sentences on the card ---------------------------------------------------------------------------

        readonly property string longName: "The Extraordinarily Long Adventures of Captain Wolfeschlegelsteinhausen and the Unpronounceable Archipelago"
        function longNamed() {
            Store.mockInstallOutside("org.example.Long", longName, [])
            Store.refreshInstalled()
            tryVerify(() => AppName.of("org.example.Long") === longName, 2000)
            runs("org.example.Long", "p2")
        }
        function test_the_words_fit_data() {
            const rows = []
            for (const lang of ["en", "tr"])
                for (const h of [1080, 720])
                    rows.push({ tag: lang + " " + h, lang: lang, h: h })
            return rows
        }
        function test_the_words_fit(data) {
            host.width = data.h * 16 / 9
            host.height = data.h
            DeviceSettings.language = data.lang
            longNamed()
            downloads()
            press("card", "poweroff")
            const question = questionOf("card")
            tryVerify(() => onCancel(question), 2000)
            tryCompare(question, "opacity", 1)
            const panel = findChild(question, "powerConfirmPanel")
            const words = findChild(question, "powerConfirmDetail")
            const title = findChild(question, "powerConfirmTitle")
            const button = findChild(question, "powerCancel")
            verify(words.text.includes("The Extraordinarily Long Adve…"), "the name is cut, the sentence is whole: " + words.text)
            verify(words.lineCount >= 2, "a line for the app, a line for the job")
            const at = item => item.mapToItem(panel, 0, 0)
            verify(!words.truncated)
            verify(at(words).x >= 0 && at(words).x + words.width <= panel.width, "inside the card's sides")
            verify(at(words).y >= at(title).y + title.height && at(words).y + words.height <= at(button).y, "between the title and the buttons")
            verify(panel.mapToItem(host, 0, 0).y >= 0 && panel.mapToItem(host, 0, panel.height).y <= host.height, "on the screen")
        }

        function test_zz_screenshots_data() {
            const rows = []
            const add = (scene, theme, lang, h) => rows.push({ tag: scene + "-" + theme + "-" + lang + "-" + h, scene: scene, theme: theme, lang: lang, h: h })
            for (const scene of ["app", "app-job", "no-answer"])
                for (const lang of ["en", "tr"])
                    for (const h of [1080, 720])
                        add(scene, "dreamglass", lang, h)
            for (const lang of ["en", "tr"]) {
                add("sleep-job", "dreamglass", lang, 1080)
                add("long-name", "dreamglass", lang, 720)
            }
            add("app-job", "daylight", "en", 1080)
            return rows
        }
        function test_zz_screenshots(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            host.width = data.h * 16 / 9
            host.height = data.h
            DeviceSettings.theme = data.theme
            DeviceSettings.language = data.lang
            if (data.scene === "long-name") {
                longNamed()
                downloads()
            } else {
                make({ "app": "an app", "app-job": "an app and a download", "no-answer": "no answer", "sleep-job": "a download" }[data.scene])
            }
            wait(1000)
            press("card", data.scene === "sleep-job" ? "suspend" : "poweroff")
            tryVerify(() => onCancel(questionOf("card")), 2000)
            tryCompare(questionOf("card"), "opacity", 1, 5000)
            wait(500)
            grabImage(tc.shell).save(shotsDir + "/power-asks-" + data.tag + ".png")
        }
    }
}
