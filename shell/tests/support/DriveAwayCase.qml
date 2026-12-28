import QtQuick
import QtTest
import RuyaShell

// The TestCase of the tests of a drive with games that goes away and comes back (RUY-2466): tst_drive_away (eject, pull and
// their cards), tst_drive_back, tst_drive_library and tst_drive_page. Its parent is the item the shell is built in.
// Player One (p1) is the admin, Ada (p2) a standard profile, Sam (p3) a guest; the stand-in emulator is org.example.Retro
// ("Retro Station"). On the stick SANDISK: Mock Quest (e1) and Mock Racer (e2); Mock Kart 64 (e3) stays on the console.
TestCase {
    id: tc

    when: windowShown

    readonly property Item host: parent
    property alias launchedSpy: launched
    property alias exitedSpy: exited
    property alias ejectedSpy: ejected

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }
    Component {
        id: appComponent
        Rectangle {
            property string appId: "org.example.Retro"
            property int pid: 0
            property int presses: 0
            color: "steelblue"
            Rectangle { anchors { left: parent.left; right: parent.right; bottom: parent.bottom } height: parent.height / 3; color: "darkgreen" }
            Keys.onPressed: event => { presses += 1; event.accepted = true }
        }
    }

    SignalSpy { id: launched; target: Session; signalName: "launchFinished" }
    SignalSpy { id: exited; target: Session; signalName: "appExited" }
    SignalSpy { id: ejected; target: Storage; signalName: "finished" }

    readonly property string emulator: "org.example.Retro"
    readonly property string e1: "00000000000000000000000000000001"
    readonly property string e2: "00000000000000000000000000000002"
    readonly property string e3: "00000000000000000000000000000003"

    property Shell shell: null
    property var front: null
    property string instance: ""
    property string place: ""
    property int cardsSeen: 0
    property var said: []               // every toast since the drive was plugged in, also those that are gone
    property string keptFor: ""         // the test whose rows go on with this shell
    property bool keeping: false

    function find(name) { return findChild(tc.shell, name) }
    function holder() { return find("driveLeave") }
    function card() { return find("driveLeaveCard") }
    function text(name) { return findChild(card(), name).text }
    function button(name) { return findChild(card(), name) }
    function calls(op) { return GameData.mockCalls().filter(c => c.op === op).length }

    Connections {
        target: Notifications.model
        function onRowsInserted(parent, first, last) {
            for (let i = first; i <= last; ++i) {
                const t = Notifications.model.get(i)
                tc.said = tc.said.concat([t.text + "|" + t.detail])
            }
        }
    }
    Connections {
        target: tc.shell ? tc.find("driveLeave") : null
        function onOpenForChanged() {
            if (tc.holder().openFor !== 0)
                tc.cardsSeen += 1
        }
    }

    // Rows that only look at one state in another language, size or edge share one shell: the first row builds it, and each
    // row ends with keep(<the test>), so the next one finds it with kept(<the test>). A row that fails does not get there:
    // the next one builds its own, and so does every start().
    function kept(test) { return tc.shell !== null && keptFor === test }
    function keep(test) {
        keptFor = test
        keeping = true
    }

    function init() {
        verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
        if (!tc.shell)
            fresh()
    }
    function fresh() {
        DeviceSettings.language = "en"
        Platform.mockReset()
        GameData.mockReset()
        Library.resetMockForTests("")
        Session.mockReset()
        Storage.mockReset()
        tryVerify(() => Storage.volumes.length === 2)
        GameDriveAway.ejects = []
        GameDriveAway.pulls = []
        GameDriveAway.arrivals = []
        Profiles.mockSetRole("p1", "admin")
        Profiles.switchTo("p1", "1234")
        tryCompare(Profiles, "activeProfile", "p1")
        launchedSpy.clear()
        exitedSpy.clear()
        ejectedSpy.clear()
        place = ""
        instance = ""
    }
    function cleanup() {
        GameData.mockFault("")
        GameData.mockReplyDelay(0)
        Storage.mockHoldEject(false)
        Storage.mockHoldPowerOff(false)
        DeviceSettings.language = "en"
        DeviceSettings.overscan = 0.05
        Display.setUiScale(0)
        host.width = 1280
        host.height = 720
        if (!keeping)
            drop()
        keeping = false
        clearToasts()
    }
    function cleanupTestCase() { drop() }
    function drop() {
        if (tc.shell)
            tc.shell.destroy()
        tc.shell = null
        wait(0)
    }
    function clearToasts() {
        while (Notifications.model.count > 0)
            Notifications.dismiss(Notifications.model.get(0).toastId)
        Notifications.pending = []
        said = []
        cardsSeen = 0
    }

    // `who` at Home, SANDISK plugged in with e1 and e2 on it.
    function start(who) {
        if (tc.shell) {                 // kept for another test
            drop()
            fresh()
        }
        Profiles.lock()
        tryCompare(Profiles, "activeProfile", "")
        tc.shell = shellComponent.createObject(host)
        verify(tc.shell)
        tc.shell.forceActiveFocus()
        tryVerify(() => Profiles.profiles.length === 3)
        signIn("p1")
        GameData.mockSetDriveFacts("vol-stick", { name: "SANDISK" })
        GameData.mockSetDrives({ "vol-stick": "free" })
        plugIn()
        tryVerify(() => said.length === 1, 3000, "the toast of the drive")
        GameData.addLocation("vol-stick")
        tryVerify(() => GameDrives.holder("vol-stick") !== "", 3000)
        place = GameDrives.holder("vol-stick")
        GameData.move({ ids: [e1, e2] }, place)
        tryVerify(() => GameData.jobs.length === 1 && GameData.jobs[0].state === "finished", 3000)
        if (who && who !== "p1") {
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            signIn(who)
        }
        tryVerify(() => !GameDrives.reading)
        clearToasts()
    }
    function signIn(who) {
        Profiles.switchTo(who, who === "p1" ? "1234" : "")
        tryCompare(Profiles, "activeProfile", who)
        tryVerify(() => find("homePlay") !== null && find("homePlay").activeFocus, 3000)
    }
    function plugIn() {
        Storage.mockPlugStick()
        tryVerify(() => Storage.volumes.some(v => v.id === "vol-stick"))
        Storage.mockSetLabel("vol-stick", "SANDISK")
        tryVerify(() => Storage.volumes.some(v => v.label === "SANDISK"))
    }
    // As on the console: Devices1 says it first, GameData1 a moment later.
    function pull() {
        Storage.mockUnplug("vol-stick")
        tryVerify(() => !Storage.volumes.some(v => v.id === "vol-stick"))
        GameData.mockSetDrives({})
    }
    // The emulator in front, with the games `ids` open.
    function play(ids) {
        const who = Profiles.activeProfile
        const before = launchedSpy.count
        Session.launch(emulator, who)
        tryCompare(launchedSpy, "count", before + 1)
        instance = launchedSpy.signalArguments[before][3]
        tryVerify(() => Session.running.some(r => r.instance === instance && r.state === "running"))
        front = createTemporaryObject(appComponent, host, { appId: emulator, pid: Session.mockPidOf(instance) })
        tc.shell.addApp(front, who)
        tryVerify(() => front.activeFocus, 2000, "the app takes the focus")
        hold([{ profile: who, app: emulator, instance: instance, ids: ids }])
    }
    // The same game in the app of another profile, which runs on behind the one that is signed in.
    function playElsewhere(ids) {
        const before = launchedSpy.count
        Session.launch("org.example.Other", "p2")
        tryCompare(launchedSpy, "count", before + 1)
        const other = launchedSpy.signalArguments[before][3]
        tryVerify(() => Session.running.some(r => r.instance === other))
        hold([{ profile: "p2", app: "org.example.Other", instance: other, ids: ids }])
        return other
    }
    function hold(held) { Platform.mockSetHeldOpen(held) }
    function toHome() {
        tc.shell.sendAppsHome()
        tc.shell.focusCurrent()
        tryVerify(() => find("homePlay").activeFocus || find("homeColumn").activeFocus, 2000, "Home is in front")
    }

    // `cardUp`: and it takes an answer.
    function cardUp(title) {
        cardShown(title)
        tryVerify(() => card().acceptReady, 2000, "it takes an answer")
    }
    function cardShown(title) {
        tryVerify(() => holder().shown && card() !== null && card().shown, 3000, "the card shows")
        compare(text("gameDriveTitle"), title)
        tryVerify(() => button("gameDriveCancel").activeFocus, 2000, "its safe button has the focus")
    }
    function cardGone() {
        tryVerify(() => !holder().shown && !holder().visible, 3000, "the card is gone")
    }
    function pressGo() {
        keyClick(Qt.Key_Right)
        tryVerify(() => button("gameDriveGo").activeFocus, 1000)
        keyClick(Qt.Key_Return)
    }
    // Everything that was asked for has been answered.
    function quiet() {
        tryVerify(() => GameDriveAway.lookups.length === 0 && !GameDrives.reading && GameData.mockPendingReplies() === 0, 3000)
        wait(50)
    }
    function ejects() { return Storage.mockEjectCalls() }

    // ---- the library's cards, Home and the game's page (RUY-2330) ----
    readonly property string quest: "rom:" + e1
    // The two games of the drive in the library too, and one of the console.
    function shelve() {
        for (const [id, title] of [[e1, "Mock Quest"], [e2, "Mock Racer"], [e3, "Mock Kart 64"]])
            Library.mockAddRom("rom:" + id, title, "vectrex", "")
        place_(true)
    }
    // The library has read the collection again: the games of the drive are there, or not.
    function place_(there) {
        Library.mockSetRomPlace([quest, "rom:" + e2], place, there)
        tryVerify(() => Library.mockPendingReplies() === 0 && Library.item(quest).installations[0].available === there)
    }
    // Home with `id` as the only card: its hero, focused.
    function showOnHome(id) {
        keyClick(Qt.Key_PageUp)
        tryCompare(tc.shell, "currentPage", "")      // Home has no page name
        Library.pinItem(id)
        tryVerify(() => find("homeColumn").select(id), 2000)
        for (const row of find("homeColumn").rows.filter(r => !r.ids.includes(id)))
            Library.setHomeRowHidden(row.id, true)
        tryVerify(() => find("homeColumn").rows[0].ids.includes(id) && find("homeColumn").select(id), 2000)
        find("heroBlock").focusFirst()
    }
    function openGames() {
        keyClick(Qt.Key_PageDown)
        tryCompare(tc.shell, "currentPage", "games")
        tryVerify(() => find("gamesGrid").activeFocus && find("gamesGrid").count > 0, 3000)
        return find("gamesGrid")
    }
    // The Games page with the focus on a game.
    function focusGame(id) {
        const grid = tc.shell.currentPage === "games" ? find("gamesGrid") : openGames()
        const at = grid.ids.indexOf(id)
        for (let i = 0; i < grid.count && grid.currentIndex !== at; ++i)
            keyClick(at - grid.currentIndex >= grid.columns ? Qt.Key_Down : at > grid.currentIndex ? Qt.Key_Right : Qt.Key_Left)
        compare(grid.ids[grid.currentIndex], id)
    }
    function openGame(id) {
        tc.shell.openPage("appDetail", { id: id })
        tryVerify(() => find("detailPrimary") !== null && find("detailPrimary").activeFocus, 3000)
        tryVerify(() => find("detailPrimary").dimmed === (line() === noApp || InstallationText.unavailable(Library.item(id))), 2000)
    }
    readonly property string noApp: "No app on this console plays vectrex games yet."
    function line() { return find("detailPlayWith")?.text ?? "" }
    function gameCard(id) { return find("gameCard_" + (id ?? quest)) }
    // The drive is back for Devices1 and GameData1; the library follows with place_(true).
    function comeBack() {
        GameData.mockSetDrives({ "vol-stick": "free" })
        plugIn()
        tryVerify(() => GameDrives.holder("vol-stick") === place && GameDrives.record(place).present && !GameDrives.reading, 3000)
    }

    // ---- look ----
    readonly property string longTitle: "The Long Winter of the Northern Marches"
    function langsAndScales() {
        const out = []
        for (const lang of ["en", "tr"])
            for (const scale of [100, 150, 200])
                out.push({ tag: lang + " " + scale, lang: lang, scale: scale })
        return out
    }
    readonly property var looks: [["", "en", 100, 1080], ["-tr", "tr", 100, 1080], ["-720", "en", 100, 720], ["-200", "en", 200, 1080], ["-200-tr", "tr", 200, 1080]]
    function look(shot) {
        host.width = shot[3] * 16 / 9
        host.height = shot[3]
        DeviceSettings.language = shot[1]
        Display.setUiScale(shot[2] === 100 ? 0 : shot[2])
        tryCompare(Theme, "uiScale", shot[2] / 100)
    }
}
