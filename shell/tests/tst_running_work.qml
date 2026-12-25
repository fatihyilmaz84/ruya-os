import QtQuick
import QtTest
import RuyaShell

// RunningWork (02 §1.4b, 04 §5.14): whether the shell knows what runs, what a Restart, Turn off or Sleep asks about, and
// the sentences. The five services are the mocks.
Item {
    id: host
    width: 320
    height: 240

    // Its target is set where it is used: naming GameData here would make it before initTestCase looks.
    SignalSpy { id: addedSpy; signalName: "addLocationFinished" }

    TestCase {
        id: tc
        name: "RunningWork"
        when: windowShown

        readonly property string racer: "org.example.Racer"
        readonly property string steam: "com.valvesoftware.Steam"

        // The first use of the five singletons in this process: none has an answer in the call that makes it.
        function initTestCase() {
            verify(!Session.known && !Store.known && !Play.known && !GameData.known && !Update.known, "no answer yet")
            verify(!RunningWork.appsKnown && !RunningWork.jobsKnown)
            tryVerify(() => Session.known && Store.known && Play.known && GameData.known && Update.known, 2000, "all answered")
            verify(RunningWork.appsKnown && RunningWork.jobsKnown)
        }
        function init() {
            DeviceSettings.language = "en"
            ImportSession.cancel()
            Session.mockReset()
            Store.mockReset()
            Play.mockReset()
            GameData.mockReset()
            GameData.mockReplyDelay(0)
            GameData.mockFault("")
            Update.mockReset()
            Profiles.resetMockForTests("seeded")
            tryVerify(() => Profiles.profiles.length === 3)
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            Profiles.switchTo("p2", "")
            tryCompare(Profiles, "activeProfile", "p2")
            RunningWork.refresh()
            tryVerify(() => RunningWork.appsKnown && RunningWork.jobsKnown, 2000)
            compare(RunningWork.apps, [])
            compare(RunningWork.jobs, [])
        }
        function cleanup() {
            DeviceSettings.language = "en"
        }

        // ---- known ------------------------------------------------------------------------------------------------

        // Each service: how it is read again, how a read is slow or fails, and how its name goes and comes back.
        function services() {
            return {
                Session: { of: Session, refresh: () => Session.refresh(), late: ms => Session.mockListRunningLate(ms), fail: () => { Session.mockListRunningTimesOut(0); Session.refresh(); Session.mockListRunningTimesOut(-1) } },
                Store: { of: Store, refresh: () => Store.refreshJobs(), late: ms => Store.mockListJobsDelayed(ms), fail: () => Store.mockListJobsFailing() },
                Play: { of: Play, refresh: () => Play.refreshJobs(), late: ms => Play.mockListJobsDelayed(ms), fail: () => Play.mockListJobsFailing() },
                GameData: {
                    of: GameData,
                    refresh: () => GameData.refreshJobs(),
                    late: ms => { GameData.mockReplyDelay(ms); GameData.refreshJobs(); GameData.mockReplyDelay(0) },
                    fail: () => { GameData.mockFault("failed"); GameData.refreshJobs(); GameData.mockFault("") }
                },
                Update: { of: Update, refresh: () => Update.refreshJob(), late: ms => Update.mockRefreshJobDelayed(ms), fail: () => Update.mockRefreshJobFailing() }
            }
        }
        function test_known_data() { return ["Session", "Store", "Play", "GameData", "Update"].map(s => ({ tag: s })) }
        function test_known(data) {
            const s = services()[data.tag]
            const side = data.tag === "Session" ? "appsKnown" : "jobsKnown"
            const isKnown = (yes, why) => {
                compare(s.of.known, yes, why)
                compare(RunningWork[side], yes, side + ": " + why)
            }
            isKnown(true, "answered")

            s.late(300)
            isKnown(false, "a read is open")
            wait(100)
            isKnown(false, "it hangs")
            tryVerify(() => s.of.known, 2000, "the answer comes")
            isKnown(true, "answered late")

            s.late(200)
            s.refresh()
            tryVerify(() => s.of.known, 150, "the newest read counts, not the one before it")
            wait(250)
            isKnown(true, "the older answer changes nothing")

            s.refresh()
            s.late(200)
            wait(50)
            isKnown(false, "an older answer does not count for the newest read")
            tryVerify(() => s.of.known, 2000)

            s.fail()
            isKnown(false, "a read that will fail is open")
            wait(50)
            isKnown(false, "it failed")
            s.refresh()
            tryVerify(() => s.of.known, 2000)

            s.late(100)
            s.of.mockServiceLost()
            isKnown(false, "the service is lost")
            wait(200)
            isKnown(false, "an answer to a question from before the loss does not count")
            s.of.mockServiceRegained()
            isKnown(false, "back, and not answered yet")
            tryVerify(() => s.of.known, 2000, "it answers again")
        }

        // refresh() asks each of the five once.
        function test_refresh_reads_all_five() {
            RunningWork.refresh()
            verify(!Session.known && !Store.known && !Play.known && !GameData.known && !Update.known)
            tryVerify(() => RunningWork.appsKnown && RunningWork.jobsKnown, 2000)
        }

        // Every press of Guide reads the lists: an answer that says nothing new builds nothing again.
        function test_an_answer_without_news_changes_nothing() {
            make("app and import")
            let changes = 0
            const count = () => changes += 1
            Session.runningChanged.connect(count)
            GameData.jobsChanged.connect(count)
            RunningWork.refresh()
            tryVerify(() => RunningWork.appsKnown && RunningWork.jobsKnown, 2000)
            Session.runningChanged.disconnect(count)
            GameData.jobsChanged.disconnect(count)
            compare(changes, 0)
            compare(RunningWork.apps.length + RunningWork.jobs.length, 2)
        }

        // ---- what runs, what it asks, and its words --------------------------------------------------------------

        function open(appId, profile) {
            const before = Session.running.map(r => r.instance)
            Session.launch(appId, profile)
            tryVerify(() => Session.running.some(r => !before.includes(r.instance) && r.state === "running"), 3000, appId + " runs")
            return Session.running.find(r => !before.includes(r.instance)).instance
        }
        function storeJob(appId, state) {
            tryVerify(() => Store.queue.some(j => j.appId === appId && j.state === state), 3000, appId + " " + state)
            return Store.queue.find(j => j.appId === appId)
        }
        function playJob(state) { tryVerify(() => Play.queue.some(j => j.state === state), 3000, "a .play job is " + state) }
        function download() {
            Update.mockPauseDownloadAt(50)
            Update.check()
            tryVerify(() => Update.available !== "", 5000)
            Update.download()
            tryVerify(() => Update.job.state === "running", 2000)
        }
        // Brings the console into the state `what`.
        function make(what) {
            switch (what) {
            case "app": open(racer, "p2"); break
            case "app frozen": {
                const run = open(racer, "p2")
                Session.freeze(run)
                tryVerify(() => Session.running[0].frozen, 2000)
                break
            }
            case "app of another profile":
                open(racer, "p1")
                break
            case "app, nobody signed in":
                open(racer, "p2")
                Profiles.lock()
                tryCompare(Profiles, "activeProfile", "")
                break
            case "two apps, one of another profile":
                open(racer, "p2")
                open("org.example.Puzzle", "p1")
                break
            case "app stopping": {
                Session.mockIgnoreStop(true)
                const run = open(racer, "p2")
                Session.stop(run)
                tryVerify(() => Session.running[0].state === "stopping", 2000)
                break
            }
            case "Steam game": {
                const run = open(steam, "p2")
                verify(Session.mockStartChild(run, "steam:620") !== "")
                tryVerify(() => Session.running.length === 2, 2000, "Steam and its game")
                break
            }
            case "Steam alone":
                Store.mockInstallOutside(steam, "Steam", [])
                Store.refreshInstalled()
                open(steam, "p2")
                tryVerify(() => AppName.of(steam) === "Steam", 2000)
                break
            case "Store install":
                Store.install(racer)
                storeJob(racer, "running")
                Store.mockPauseJobs(true)
                break
            case "Store remove":
                Store.uninstall("org.example.Chess", false)
                storeJob("org.example.Chess", "running")
                Store.mockPauseJobs(true)
                break
            case "Store running and queued":
                Store.install(racer)
                storeJob(racer, "running")
                Store.mockPauseJobs(true)
                Store.install("org.example.Platformer")
                storeJob("org.example.Platformer", "queued")
                break
            case "Store paused":
                Store.install(racer)
                Store.pauseJob(storeJob(racer, "running").id)
                storeJob(racer, "paused")
                break
            case "Play install":
                Play.mockPauseAtPercent(20)
                Play.install(Play.mockPath("starhopper"), true)
                playJob("running")
                break
            case "Play queued":
                Play.mockPauseJobs(true)
                Play.install(Play.mockPath("starhopper"), true)
                playJob("queued")
                break
            case "Play verify":
                Play.mockPauseAtPercent(20)
                Play.verify("play.com.example.pixelforest")
                playJob("running")
                break
            case "import":
            case "import ended":
                GameData.mockHoldJob(true)
                ImportSession.start("vol-usb")
                tryCompare(ImportSession, "state", "ready")
                verify(ImportSession.importNow("p2"))
                tryVerify(() => GameData.jobs.length === 1 && GameData.jobs[0].state === "running", 2000)
                if (what === "import ended") {
                    GameData.mockHoldJob(false)
                    GameData.mockStepJob()
                    tryVerify(() => GameData.jobs[0].state === "finished", 3000)
                }
                break
            case "scan":
                GameData.mockHoldScan(true)
                ImportSession.start("vol-usb")
                tryCompare(ImportSession, "state", "scanning")
                break
            case "update": download(); break
            case "update paused":
                download()
                Update.pauseDownload()
                tryVerify(() => Update.job.state === "paused", 2000)
                break
            case "update staged":
                Update.check()
                tryVerify(() => Update.available !== "", 5000)
                Update.download()
                tryVerify(() => Update.staged !== "", 5000)
                break
            case "update check":
                Update.check()
                tryCompare(Update, "state", "checking")
                break
            case "move":
            case "move ended":
            case "check":
                GameData.mockHoldJob(true)
                Profiles.switchTo("p2", "")
                tryCompare(Profiles, "activeProfile", "p2")
                GameData.mockSetDrives({ "vol-usb": "free" })
                addedSpy.target = GameData
                addedSpy.clear()
                GameData.addLocation("vol-usb")
                tryCompare(addedSpy, "count", 1)
                GameData.move({ system: "psx" }, addedSpy.signalArguments[0][2])
                tryVerify(() => GameData.jobs.length === 1 && GameData.jobs[0].state === "running", 2000)
                if (what === "check") {
                    for (let i = 0; i < 3; ++i)
                        GameData.mockStepJob()
                    GameData.removeLocation(addedSpy.signalArguments[0][2])
                    GameData.addLocation("vol-usb")
                    tryCompare(addedSpy, "count", 2)
                    tryVerify(() => GameData.jobs.length === 2 && GameData.jobs[1].state === "running", 2000)
                }
                if (what === "move ended") {
                    GameData.mockHoldJob(false)
                    GameData.mockStepJob()
                    tryVerify(() => GameData.jobs[0].state === "finished", 3000)
                }
                break
            case "app and import":
                make("app")
                make("import")
                break
            case "import and update":
                make("import")
                make("update")
                break
            case "Session lost": Session.mockServiceLost(); break
            case "Store lost": Store.mockServiceLost(); break
            case "Play lost": Play.mockServiceLost(); break
            case "GameData lost": GameData.mockServiceLost(); break
            case "Update lost": Update.mockServiceLost(); break
            case "all lost":
                for (const s of [Session, Store, Play, GameData, Update])
                    s.mockServiceLost()
                break
            case "app, Session lost":
                make("app")
                Session.mockServiceLost()
                break
            case "app, Store lost":
                make("app")
                Store.mockServiceLost()
                break
            case "import, Store lost":
                make("import")
                Store.mockServiceLost()
                break
            }
        }

        readonly property var open1: ["Turbo Racer is open. Unsaved progress may be lost.", "Turbo Racer açık. Kaydedilmemiş ilerleme kaybolabilir."]
        readonly property var perhaps: ["Something may still be running.", "Hâlâ çalışan bir şey olabilir."]
        readonly property var importEnds: ["An import is running and has to start again.", "Süren içe aktarmanın baştan başlaması gerekecek."]
        readonly property var importWaits: ["An import is running. It waits until the console wakes.", "Bir içe aktarma sürüyor. Konsol uyanana kadar bekler."]
        readonly property var several: ["Several tasks are running and have to start again.", "Süren birkaç işin baştan başlaması gerekecek."]
        readonly property var severalWait: ["Several tasks are running. They wait until the console wakes.", "Birkaç iş sürüyor. Konsol uyanana kadar bekler."]
        readonly property var install: ["An installation is running and has to start again.", "Süren kurulumun baştan başlaması gerekecek."]
        readonly property var installWaits: ["An installation is running. It waits until the console wakes.", "Bir kurulum sürüyor. Konsol uyanana kadar bekler."]
        readonly property var task: ["A task is running and has to start again.", "Süren bir işin baştan başlaması gerekecek."]
        readonly property var taskWaits: ["A task is running. It waits until the console wakes.", "Bir iş sürüyor. Konsol uyanana kadar bekler."]

        // `ends`: the sentences of Restart and Turn off, `sleep`: those of Sleep, each [EN, TR]. None: it does not ask.
        function test_what_asks_data() {
            return [
                { tag: "nothing", ends: [], sleep: [] },
                { tag: "app", ends: [open1], sleep: [] },
                { tag: "app frozen", ends: [open1], sleep: [] },
                { tag: "app of another profile", sleep: [],
                  ends: [["Another profile has an app open. Unsaved progress may be lost.", "Başka bir profilin açık uygulaması var. Kaydedilmemiş ilerleme kaybolabilir."]] },
                { tag: "app, nobody signed in", sleep: [],
                  ends: [["An app is open. Unsaved progress may be lost.", "Açık bir uygulama var. Kaydedilmemiş ilerleme kaybolabilir."]] },
                { tag: "two apps, one of another profile", sleep: [],
                  ends: [["2 apps are open. Unsaved progress may be lost.", "2 uygulama açık. Kaydedilmemiş ilerleme kaybolabilir."]] },
                { tag: "app stopping", ends: [], sleep: [] },
                { tag: "Steam game", sleep: [],
                  ends: [["Portal 2 is open. Unsaved progress may be lost.", "Portal 2 açık. Kaydedilmemiş ilerleme kaybolabilir."]] },
                { tag: "Steam alone", sleep: [],
                  ends: [["Steam is open. Unsaved progress may be lost.", "Steam açık. Kaydedilmemiş ilerleme kaybolabilir."]] },
                { tag: "Store install",
                  ends: [["A download is running and has to start again.", "Süren indirmenin baştan başlaması gerekecek."]],
                  sleep: [["A download is running. It waits until the console wakes.", "Bir indirme sürüyor. Konsol uyanana kadar bekler."]] },
                { tag: "Store remove", ends: [task], sleep: [taskWaits] },
                { tag: "Store running and queued", ends: [several], sleep: [severalWait] },
                { tag: "Store paused", ends: [], sleep: [] },
                { tag: "Play install", ends: [install], sleep: [installWaits] },
                { tag: "Play queued", ends: [install], sleep: [installWaits] },
                { tag: "Play verify", ends: [task], sleep: [taskWaits] },
                { tag: "import", ends: [importEnds], sleep: [importWaits] },
                { tag: "import ended", ends: [], sleep: [] },
                { tag: "move",
                  ends: [["A ROM move is running and has to start again.", "Süren ROM taşıma işleminin baştan başlaması gerekecek."]],
                  sleep: [["A ROM move is running. It waits until the console wakes.", "Bir ROM taşıma işlemi sürüyor. Konsol uyanana kadar bekler."]] },
                { tag: "move ended", ends: [], sleep: [] },
                { tag: "check",
                  ends: [["A ROM check is running and has to start again.", "Süren ROM denetiminin baştan başlaması gerekecek."]],
                  sleep: [["A ROM check is running. It waits until the console wakes.", "Bir ROM denetimi sürüyor. Konsol uyanana kadar bekler."]] },
                { tag: "scan", ends: [], sleep: [] },
                { tag: "update",
                  ends: [["An update is downloading. It goes on later.", "Bir güncelleme indiriliyor. Daha sonra devam eder."]],
                  sleep: [["An update is downloading. It waits until the console wakes.", "Bir güncelleme indiriliyor. Konsol uyanana kadar bekler."]] },
                { tag: "update paused", ends: [], sleep: [] },
                { tag: "update staged", ends: [], sleep: [] },
                { tag: "update check", ends: [], sleep: [] },
                { tag: "app and import", ends: [open1, importEnds], sleep: [importWaits] },
                { tag: "import and update", ends: [several], sleep: [severalWait] },
                { tag: "Session lost", ends: [perhaps], sleep: [] },
                { tag: "Store lost", ends: [perhaps], sleep: [perhaps] },
                { tag: "Play lost", ends: [perhaps], sleep: [perhaps] },
                { tag: "GameData lost", ends: [perhaps], sleep: [perhaps] },
                { tag: "Update lost", ends: [perhaps], sleep: [perhaps] },
                { tag: "all lost", ends: [perhaps], sleep: [perhaps] },
                { tag: "app, Session lost", ends: [open1], sleep: [] },
                { tag: "app, Store lost", ends: [open1, perhaps], sleep: [perhaps] },
                { tag: "import, Store lost", ends: [importEnds], sleep: [importWaits] }
            ]
        }
        function test_what_asks(data) {
            make(data.tag)
            for (const [language, i] of [["en", 0], ["tr", 1]]) {
                DeviceSettings.language = language
                for (const [action, words] of [["restart", data.ends], ["poweroff", data.ends], ["suspend", data.sleep]]) {
                    tryVerify(() => RunningWork.asks(action) === (words.length > 0), 2000, action + " asks: " + RunningWork.asks(action))
                    compare(RunningWork.sentences(action), words.map(w => w[i]), action + ", " + language)
                }
            }
            verify(!RunningWork.asks("switch") && !RunningWork.asks("custom"), "nothing else asks")
        }

        // The words follow what happens while a question is open, and never say "may still be running" only because the list
        // is read again after an app started or exited.
        function test_the_words_do_not_flash() {
            const said = []
            const watch = createTemporaryObject(watchComponent, host, { said: said })
            const run = open(racer, "p2")
            tryCompare(watch, "words", "Turbo Racer is open. Unsaved progress may be lost.")
            Session.stop(run)
            tryVerify(() => Session.running.length === 0 && Session.known, 3000)
            compare(watch.words, "")
            verify(!said.some(w => w.includes("may still")), "said: " + said.join(" | "))

            // A refresh() asks whether the service still answers: then it says so until the answer comes.
            Session.refresh()
            Session.mockListRunningLate(200)
            compare(watch.words, "Something may still be running.")
            tryCompare(watch, "words", "", 2000)
        }
        // The read after an app started or exited: a Restart asks until it is answered.
        function test_catching_up_still_asks() {
            let caughtUp = 0
            const check = () => {
                if (Session.catchingUp) {
                    caughtUp += 1
                    verify(!Session.known && RunningWork.asks("restart"))
                }
            }
            Session.knownChanged.connect(check)
            const run = open(racer, "p2")
            tryVerify(() => Session.known, 2000)
            verify(caughtUp > 0, "after the start")
            caughtUp = 0
            Session.stop(run)
            tryVerify(() => Session.running.length === 0 && Session.known, 3000)
            Session.knownChanged.disconnect(check)
            verify(caughtUp > 0, "after the exit")
            verify(!Session.catchingUp)
        }
        // The service hangs after an app's exit: the read ends with the client's own timeout, and from then on the list is not
        // known, whatever starts or exits next. A Restart asks all the time.
        function test_catching_up_ends_with_the_timeout() {
            const run = open(racer, "p2")
            tryVerify(() => Session.known, 2000)
            Session.mockListRunningTimesOut(400)
            Session.stop(run)
            tryVerify(() => Session.catchingUp, 2000)
            verify(RunningWork.asks("restart"))
            verify(!RunningWork.sentences("restart").includes("Something may still be running."))
            // Another app starts meanwhile: its read does not put the end off.
            Session.mockListRunningTimesOut(10000)
            Session.launch("org.example.Chess", "p2")
            tryVerify(() => !Session.catchingUp, 3000, "the timeout ends it")
            verify(!Session.known && RunningWork.asks("restart"))
            Session.launch("org.example.Puzzle", "p2")
            for (let i = 0; i < 10; ++i) {
                wait(50)
                verify(!Session.known && !Session.catchingUp, "a list that was not known does not catch up")
                verify(RunningWork.asks("restart"))
            }
            Session.mockListRunningTimesOut(-1)
            Session.refresh()
            tryVerify(() => Session.known, 2000)
        }
        // A refresh() asks whether the service still answers, also while the list catches up.
        function test_a_refresh_is_no_catching_up() {
            const run = open(racer, "p2")
            tryVerify(() => Session.known, 2000)
            Session.mockListRunningTimesOut(1000)
            Session.stop(run)
            tryVerify(() => Session.catchingUp, 2000)
            Session.refresh()
            verify(!Session.catchingUp && !Session.known)
        }

        Component {
            id: watchComponent
            QtObject {
                property var said: []
                readonly property string words: RunningWork.sentences("restart").join(" ")
                onWordsChanged: said.push(words)
            }
        }

        // ---- an app that is frozen or stops while the list is read ------------------------------------------------

        // A press of Guide reads the list just as the Hub freezes the game: the answer can be from before the freeze, and come
        // after FrozenChanged or AppStopping. What the signal said is newer (the RUY-1238 race).
        function test_a_read_that_crosses_a_change_data() {
            return [{ tag: "FrozenChanged", state: "running", frozen: true, by: "pause", change: run => Session.freeze(run) },
                    { tag: "FrozenChanged, thawed", first: run => Session.freeze(run), state: "running", frozen: false, by: "", change: run => Session.thaw(run) },
                    { tag: "AppStopping", state: "stopping", frozen: false, by: "", change: run => Session.stop(run) },
                    { tag: "AppStopping of a frozen app", first: run => Session.freeze(run), state: "stopping", frozen: false, by: "", change: run => Session.mockStopAll() }]
        }
        function isNow(run, state, frozen, by) {
            const app = Session.running.find(a => a.instance === run)
            return app.state === state && app.frozen === frozen && app.frozenBy === by
        }
        function test_a_read_that_crosses_a_change(data) {
            Session.mockIgnoreStop(true)
            const other = open("org.example.Puzzle", "p1")
            const run = open(racer, "p2")
            const is = (state, frozen, by) => isNow(run, state, frozen, by)
            if (data.first) {
                data.first(run)
                tryVerify(() => is("running", true, "pause"), 2000)
            }
            const seen = []
            const note = () => seen.push(is(data.state, data.frozen, data.by))
            Session.mockListRunningLate(200)            // as it is now
            data.change(run)
            tryVerify(() => is(data.state, data.frozen, data.by), 150, "the signal is first")
            verify(!Session.known)
            Session.runningChanged.connect(note)
            tryVerify(() => Session.known, 2000, "the older answer comes")
            Session.runningChanged.disconnect(note)
            verify(is(data.state, data.frozen, data.by), "and changes nothing")
            verify(!seen.includes(false), "not for a moment")
            verify(Session.running.some(a => a.instance === other), "the other app is as the answer says")
            Session.refresh()
            tryVerify(() => Session.known, 2000)
            verify(is(data.state, data.frozen, data.by), "as the next answer says too")
        }

        // ---- a job that starts or ends while the table is read ----------------------------------------------------

        function test_a_read_misses_no_job_data() { return [{ tag: "Store" }, { tag: "Play" }] }
        function startInstall(service) {
            if (service === Store)
                Store.install(racer)
            else
                Play.install(Play.mockPath("starhopper"), true)
        }
        // It starts after the table was made: the late answer does not take it away.
        function test_a_read_misses_no_job(data) {
            const of = data.tag === "Store" ? Store : Play
            of.mockPauseJobs(true)
            of.mockListJobsDelayed(150)
            startInstall(of)
            compare(of.queue.length, 1)
            const id = of.queue[0].id
            tryVerify(() => of.known, 2000, "the older table came")
            compare(of.queue.map(j => j.id), [id])
            verify(RunningWork.asks("restart") && RunningWork.asks("suspend"))
            of.mockPauseJobs(false)
            tryVerify(() => of.queue.length === 0, 5000, "it ends as ever")
            verify(!RunningWork.asks("restart"))
        }
        function test_a_read_keeps_no_ended_job_data() { return test_a_read_misses_no_job_data() }
        // Its last record arrives, then a table in which it still runs, then its JobFinished.
        function test_a_read_keeps_no_ended_job(data) {
            const of = data.tag === "Store" ? Store : Play
            const told = []
            const ended = (key, status) => told.push(status + ", " + of.queue.length + " left")
            const read = () => told.push("the table")
            startInstall(of)
            tryVerify(() => of.queue.some(j => j.state === "running"), 2000)
            of.mockListJobsAsAJobEnds()
            of.jobFinished.connect(ended)
            of.knownChanged.connect(read)
            tryVerify(() => of.known, 5000, "the older table came")
            of.jobFinished.disconnect(ended)
            of.knownChanged.disconnect(read)
            compare(told, ["the table", "ok, 0 left"], "one end, told by JobFinished")
            compare(of.queue, [])
            compare(Object.keys(of.jobs), [])
            verify(!RunningWork.asks("restart"))
        }

        // ---- Play.queue ------------------------------------------------------------------------------------------

        // The running job first, then the waiting ones by position; empty when the service goes, its table when it is back.
        function test_play_queue() {
            Play.mockPauseAtPercent(20)
            Play.install(Play.mockPath("starhopper"), true)
            playJob("running")
            Play.verify("play.com.example.pixelforest")
            compare(Play.queue.length, 2)
            compare(Play.queue.map(j => j.kind + " " + j.state + " " + j.position), ["install running 0", "verify queued 1"])
            compare(Play.queue[0].source, "play")
            verify(Play.jobs["play.com.example.pixelforest"] === undefined, "`jobs` has the running one only")
            const shape = Object.keys(Play.queue[0]).sort()
            Store.install(racer)
            compare(Object.keys(storeJob(racer, "running")).sort(), shape, "the Store's shape")

            Play.mockRestartShell()
            compare(Play.queue, [])
            tryVerify(() => Play.queue.length === 2, 2000, "read from the job table")
            Play.mockServiceLost()
            compare(Play.queue, [])
            Play.mockServiceRegained()
            tryVerify(() => Play.known, 2000)
            compare(Play.queue, [], "the jobs ended with the service")
        }
    }
}
