import QtQuick
import QtTest
import RuyaShell

// RUY-1736 (ADR-048 A12.4, 04 §5.6 "The ROM door's shell surfaces"): a manager app's delete request is asked
// with the Manage confirm card over that app, by the Shell's RomDoorHost. The card shows only while the app
// that asked is in front by the instance Session1 named for its window's process, with no Hub, other app or
// modal over it; otherwise the request is held. It never freezes the app; its pads go to "overlay" and the
// hint bar says A Select, B Cancel. The card calls Platform.confirmManage(id) / cancelManage(id) only.
// Mock profiles: p1 Player One (admin, PIN 1234). The stand-in ROM Manager is org.example.Retro ("Retro
// Station"); the mock collection's entries 1 Mock Quest, 2 Mock Racer, 3 Mock Kart 64, 4 Mock Saga (3 discs).
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    // An app window with the pid of its client; it takes every key and counts the presses.
    Component {
        id: appComponent
        Rectangle {
            objectName: "standInApp"
            property string appId: "org.example.Retro"
            property int pid: 0
            property int presses: 0
            color: "steelblue"
            Rectangle { anchors { left: parent.left; right: parent.right; bottom: parent.bottom } height: parent.height / 3; color: "darkgreen" }
            Rectangle { x: parent.width * 0.55; y: parent.height * 0.2; width: parent.width * 0.2; height: width; radius: width / 2; color: "gold" }
            Keys.onPressed: event => { presses += 1; event.accepted = true }
        }
    }

    SignalSpy { id: launchedSpy; target: Session; signalName: "launchFinished" }

    TestCase {
        id: tc
        name: "RomDoor"
        when: windowShown

        readonly property string manager: "org.example.Retro"
        readonly property string e1: "00000000000000000000000000000001"
        readonly property string e2: "00000000000000000000000000000002"
        readonly property string e3: "00000000000000000000000000000003"
        readonly property string e4: "00000000000000000000000000000004"

        property Shell shell: null

        function find(name) { return findChild(tc.shell, name) }
        function door() { return find("romDoor") }
        function card() { return find("manageConfirm") }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.language = "en"
            DeviceSettings.pauseGamesInHub = true
            // The facade's queues before the profiles: a lock closes every open request.
            Platform.mockReset()
            GameData.mockReset()
            Library.resetMockForTests("")
            Session.mockReset()
            launchedSpy.clear()
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }

        function cleanup() {
            DeviceSettings.language = "en"
            Display.setUiScale(100)
            GameData.mockFault("")
            GameData.mockReplyDelay(0)
            host.width = 1280
            host.height = 720
        }

        // The Shell, with Player One (the admin) signed in at Home.
        function start() {
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            Profiles.switchTo("p1", "1234")
            tryCompare(Profiles, "activeProfile", "p1")
            tryVerify(() => find("homePlay").activeFocus, 2000, "Player One starts at Home")
        }

        // Runs `appId` for p1 and puts its window in front; `pid` false gives the window no pid (it only calls
        // itself by the app id). Returns { app, instance }.
        function openApp(appId, pid) {
            const n = launchedSpy.count
            Session.launch(appId, "p1")
            tryCompare(launchedSpy, "count", n + 1)
            const instance = launchedSpy.signalArguments[n][3]
            verify(instance !== "")
            tryVerify(() => Session.running.some(r => r.instance === instance && r.state === "running"))
            const app = createTemporaryObject(appComponent, host,
                                              { appId: appId, pid: pid === false ? 0 : Session.mockPidOf(instance) })
            tc.shell.addApp(app, "p1")
            if (pid !== false)
                tryVerify(() => tc.shell.apps.some(r => r.item === app && r.instance === instance), 2000,
                          "the window takes the instance of its process")
            // The app takes the focus, or a request of its own that waited shows its card over it at once.
            tryVerify(() => app.activeFocus || door().shown, 2000, "the app takes the focus")
            return { app: app, instance: instance }
        }

        function ask(ids) {
            return Platform.mockManageRequest("p1", manager, "delete", { ids: ids })
        }

        // The request is current and its entries are listed: from here the card shows unless it is held.
        function settled(id) {
            tryVerify(() => manageHead().request === id)
            tryVerify(() => GameData.mockPendingReplies() === 0)
            tryVerify(() => card() !== null && card().readyId === id)
        }

        function waitCard() {
            tryVerify(() => door().shown, 2000, "the card shows")
            tryVerify(() => find("manageConfirmCancel").activeFocus, 2000, "Cancel has the focus")
        }

        function answers() { return Platform.mockManageAnswers() }
        // The oldest manager request ({} for none; RUY-1770: the facade lists the requests).
        function manageHead() { return Platform.manageRequests[0] ?? ({}) }
        function noCurrent() { return Object.keys(manageHead()).length === 0 }
        function text(name) { return find(name).text }
        function toastCount() { return Notifications.model.count + Notifications.pending.length }

        function test_one_game_over_the_app() {
            start()
            const run = openApp(manager)
            const id = ask([e1])
            waitCard()
            compare(text("manageConfirmTitle"), "Delete “Mock Quest”?")
            verify(!find("manageConfirmNames").visible, "no names line for one game")
            verify(!find("manageConfirmSets").visible, "no set line for one disc")
            compare(text("manageConfirmLine"), "The files are removed from this console's ROM collection, for every profile. The drive they came from keeps its own copies. This can't be undone.")
            compare(text("manageConfirmAsker"), "Asked by Retro Station.")
            compare(text("manageConfirmCancel"), "Cancel")
            compare(text("manageConfirmDelete"), "Delete")
            compare(find("manageConfirmDelete").kind, "danger")
            compare(find("inputRoute").route, "overlay", "the card holds the app's pads")
            const hints = tc.shell.hintList
            verify(hints.some(h => h.action === "accept" && h.text === "Select"), JSON.stringify(hints))
            verify(hints.some(h => h.action === "back" && h.text === "Cancel"), JSON.stringify(hints))
            verify(!Session.mockCalls().some(c => c.startsWith("freeze")), "the card does not freeze the app")
            verify(Session.running.find(r => r.instance === run.instance).frozen !== true)
            compare(answers().length, 0, "nothing is answered before the player decides")
            compare(manageHead().request, id)
        }

        function test_a_disc_set() {
            start()
            openApp(manager)
            ask([e4])
            waitCard()
            compare(text("manageConfirmTitle"), "Delete “Mock Saga”?")
            verify(find("manageConfirmSets").visible)
            compare(text("manageConfirmSets"), "All 3 discs are deleted.")
            compare(text("manageConfirmDelete"), "Delete")
        }

        function test_three_games() {
            start()
            openApp(manager)
            ask([e1, e2, e3])
            waitCard()
            compare(text("manageConfirmTitle"), "Delete 3 games?")
            verify(find("manageConfirmNames").visible)
            compare(text("manageConfirmNames"), "Mock Quest, Mock Racer, Mock Kart 64", "in the request's order")
            verify(!find("manageConfirmSets").visible, "no sets among them")
            compare(text("manageConfirmDelete"), "Delete 3 games")
        }

        function test_four_games_with_a_set() {
            start()
            openApp(manager)
            ask([e1, e4, e2, e3])
            waitCard()
            compare(text("manageConfirmTitle"), "Delete 4 games?")
            compare(text("manageConfirmNames"), "Mock Quest, Mock Saga, Mock Racer and 1 more")
            compare(text("manageConfirmSets"), "1 of them has several discs. Every disc is deleted.")
            compare(text("manageConfirmDelete"), "Delete 4 games")
        }

        function test_turkish_words_data() {
            return [
                { tag: "one", ids: [e1], title: "“Mock Quest” silinsin mi?", pill: "Sil", sets: "" },
                { tag: "set", ids: [e4], title: "“Mock Saga” silinsin mi?", pill: "Sil", sets: "Tüm 3 disk silinir." },
                { tag: "three", ids: [e1, e2, e3], title: "3 oyun silinsin mi?", pill: "3 oyunu sil", sets: "" },
                { tag: "with a set", ids: [e1, e4], title: "2 oyun silinsin mi?", pill: "2 oyunu sil",
                  sets: "Bunlardan çok diskli: 1. Her disk silinir." }
            ]
        }

        function test_turkish_words(data) {
            DeviceSettings.language = "tr"
            start()
            openApp(manager)
            ask(data.ids)
            waitCard()
            compare(text("manageConfirmTitle"), data.title)
            compare(text("manageConfirmDelete"), data.pill)
            compare(text("manageConfirmCancel"), "İptal")
            compare(text("manageConfirmLine"), "Dosyalar bu konsolun ROM koleksiyonundan, tüm profiller için kaldırılır. Geldikleri sürücü kendi kopyalarını korur. Bu geri alınamaz.")
            compare(text("manageConfirmAsker"), "İsteyen: Retro Station.")
            if (data.sets !== "")
                compare(text("manageConfirmSets"), data.sets)
            else
                verify(!find("manageConfirmSets").visible)
        }

        // Only the name is cut: the question around it stays whole, in both languages. (The mock collection has no
        // long title: the card is handed one, as the host hands it GameData's entries.)
        function test_a_long_name_is_cut_and_the_question_stays_data() {
            return [{ tag: "en", lang: "en", head: "Delete “", tail: "”?" },
                    { tag: "tr", lang: "tr", head: "“", tail: "” silinsin mi?" }]
        }

        function test_a_long_name_is_cut_and_the_question_stays(data) {
            DeviceSettings.language = data.lang
            start()
            openApp(manager)
            ask([e1])
            waitCard()
            const longTitle = "The Legend of the Endless Lantern: Chronicles of the Forgotten Valley and Its Many Seasons"
            card().entries = [{ id: e1, system: "snes", title: longTitle, discs: 1 }]
            const title = find("manageConfirmTitle")
            tryVerify(() => title.text.indexOf("…") > 0, 2000, title.text)
            verify(title.text.startsWith(data.head), title.text)
            verify(title.text.endsWith(data.tail), title.text)
            verify(title.text.length < data.head.length + longTitle.length + data.tail.length)
            compare(title.lineCount, 1, "one line")
            verify(title.implicitWidth <= card().contentWidth + 1, "within the card: " + title.implicitWidth)
        }

        // At 200 % the Turkish card of four games (names, the sets line) is the tallest: it is scaled down into the
        // band above the hint bar (DialogCard.fitAboveHints).
        function test_the_tallest_card_fits_above_the_hint_bar() {
            DeviceSettings.language = "tr"
            start()
            Display.setUiScale(200)
            tryCompare(Theme, "uiScale", 2)
            openApp(manager)
            ask([e1, e4, e2, e3])
            waitCard()
            const c = card()
            const panel = find("manageConfirmPanel")
            verify(panel.scale < 1, "it needs scaling at this size: " + panel.scale)
            const bandTop = tc.shell.height * Theme.safeArea
            const bandBottom = tc.shell.height - tc.shell.height * Theme.safeArea - (Theme.glyphSize + Theme.spaceM) * tc.shell.u
            const top = panel.mapToItem(c, 0, 0).y
            const bottom = panel.mapToItem(c, 0, panel.height).y
            verify(bottom <= bandBottom + 0.5, "the bottom " + bottom + " is above the hint band " + bandBottom)
            verify(top >= bandTop - 0.5, "the top " + top + " is below the safe area " + bandTop)
            verify(bottom <= find("hintBar").y + 0.5, "and above the hint bar itself")
        }

        function test_right_moves_to_delete_and_back_cancels() {
            start()
            const run = openApp(manager)
            const id = ask([e1])
            waitCard()
            keyClick(Qt.Key_Right)
            verify(find("manageConfirmDelete").activeFocus, "Right moves to Delete")
            keyClick(Qt.Key_Left)
            verify(find("manageConfirmCancel").activeFocus, "Left back to Cancel")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !door().shown, 2000, "Back closes the card")
            tryVerify(() => answers().length === 1)
            compare(answers()[0].request, id)
            compare(answers()[0].status, "cancelled")
            compare(GameData.mockCalls().filter(c => c.op === "delete").length, 0, "nothing was deleted")
            tryVerify(() => run.app.activeFocus, 2000, "the focus goes back to the app")
            tryVerify(() => noCurrent())
            compare(find("inputRoute").route === "overlay", false, "the app has its pads again")
            compare(run.app.presses, 0, "the app got none of the card's keys")
        }

        function test_accept_on_delete_deletes_once_and_answers_ok() {
            start()
            const run = openApp(manager)
            const id = ask([e1, e3])
            waitCard()
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryVerify(() => answers().length === 1)
            compare(answers()[0].request, id)
            compare(answers()[0].status, "ok")
            const deletes = GameData.mockCalls().filter(c => c.op === "delete")
            compare(deletes.length, 1, "one delete")
            compare(JSON.stringify(deletes[0].ids), JSON.stringify([e1, e3]))
            tryVerify(() => !door().shown, 2000, "the card closes with the answer")
            tryVerify(() => run.app.activeFocus, 2000, "the focus goes back to the app")
            compare(run.app.presses, 0)
        }

        function test_a_refused_delete_closes_the_card_with_the_same_word_data() {
            return [{ tag: "busy", fault: "busy" }, { tag: "failed", fault: "failed" },
                    { tag: "invalid-argument", fault: "invalid-argument" }]
        }

        // The app is answered with the service's word and words the outcome itself: the shell shows no toast.
        function test_a_refused_delete_closes_the_card_with_the_same_word(data) {
            start()
            const run = openApp(manager)
            ask([e1])
            waitCard()
            const toasts = toastCount()
            GameData.mockFault(data.fault)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryVerify(() => answers().length === 1)
            compare(answers()[0].status, data.fault)
            tryVerify(() => !door().shown, 2000, "the card closes")
            tryVerify(() => run.app.activeFocus, 2000)
            compare(toastCount(), toasts, "no toast from the shell")
        }

        function test_a_closed_request_closes_the_card_quietly() {
            start()
            const run = openApp(manager)
            const id = ask([e1])
            waitCard()
            Platform.mockCloseRequest(id, true, "timeout")
            tryVerify(() => !door().shown, 2000, "ManageClosed closes the card")
            tryVerify(() => run.app.activeFocus, 2000, "the focus goes back to the app")
            compare(answers().length, 0, "no answer")
            compare(GameData.mockCalls().filter(c => c.op === "delete").length, 0)
        }

        // A key held from before the card opened sends only auto-repeats: they do nothing. A held Accept on
        // Delete deletes once.
        function test_held_keys_do_nothing() {
            start()
            openApp(manager)
            ask([e1])
            waitCard()
            const w = tc.shell.Window.window
            for (let i = 0; i < 3; ++i) {
                keySender.press(w, Qt.Key_Escape, true)
                keySender.press(w, Qt.Key_Return, true)
            }
            keySender.release(w, Qt.Key_Escape)
            keySender.release(w, Qt.Key_Return)
            wait(50)
            verify(door().shown, "repeats neither cancel nor confirm")
            compare(answers().length, 0)
            keyClick(Qt.Key_Right)
            keySender.hold(w, Qt.Key_Return, 4)
            tryVerify(() => answers().length === 1)
            compare(answers()[0].status, "ok")
            compare(GameData.mockCalls().filter(c => c.op === "delete").length, 1, "a held Accept deletes once")
        }

        // RUY-1740: the manager door holds two kinds of card. A delete and a start-import from two apps each go to their
        // own card (the delete card never takes a start-import), and each shows over its own app.
        function test_a_delete_and_an_import_get_their_own_cards() {
            start()
            const racer = "org.example.Racer"
            const managerRun = openApp(manager)
            const del = ask([e1])
            waitCard()
            openApp(racer)
            const imp = Platform.mockManageRequest("p1", racer, "start-import", { location: "internal" })
            tryVerify(() => find("importSheet") !== null && door().shown && door().current === find("importSheet"), 2000,
                      "the import sheet shows over its app")
            compare(find("importSheet").requestId, imp)
            compare(card().requestId, del, "the delete card keeps the delete")
            tc.shell.focusApp(managerRun.app)
            waitCard()
            compare(door().current, card())
            compare(find("importSheet").requestId, imp, "the import waits for its app")
            compare(answers().length, 0)
        }

        // Held while the Hub is open: the card shows when the app is in front again.
        function test_held_while_the_hub_is_open() {
            start()
            const run = openApp(manager)
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemPanel").open)
            const id = ask([e1])
            settled(id)
            verify(!door().shown, "no card over the Hub")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("systemPanel").open)
            waitCard()
            compare(manageHead().request, id, "the same request")
            verify(run.app)
        }

        // Guide passes through: the Hub opens, the card is held, and comes back when the Hub closes.
        function test_guide_opens_the_hub_and_the_card_comes_back() {
            start()
            openApp(manager)
            const id = ask([e1])
            waitCard()
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemPanel").open, 2000, "Guide opens the Hub over the card")
            tryVerify(() => !door().shown, 2000, "the card is held")
            tryVerify(() => find("systemActions").activeFocus, 2000, "the Hub has the focus")
            compare(answers().length, 0, "Guide answers nothing")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("systemPanel").open)
            waitCard()
            compare(manageHead().request, id)
            compare(answers().length, 0)
        }

        // RUY-1770: the Hub over the card does not change which request it has (the app in front stays the app in
        // front), so a card held under the Hub reads nothing again, even with an older request of an app behind.
        function test_the_hub_over_a_held_card_reads_nothing_again() {
            start()
            const racer = "org.example.Racer"
            const racerRun = openApp(racer)
            openApp(manager)
            const older = Platform.mockManageRequest("p1", racer, "delete", { ids: [e2] })
            tryVerify(() => manageHead().request === older)
            const id = ask([e1])
            waitCard()
            compare(card().requestId, id, "the front app's request")
            tryVerify(() => GameData.mockPendingReplies() === 0)
            const lists = GameData.mockCalls().filter(c => c.op === "list").length
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemPanel").open, 2000, "Guide opens the Hub over the card")
            tryVerify(() => !door().shown, 2000, "the card is held")
            compare(card().requestId, id, "the card keeps its request under the Hub")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("systemPanel").open)
            waitCard()
            compare(card().requestId, id)
            compare(GameData.mockCalls().filter(c => c.op === "list").length, lists, "nothing read again")
            compare(answers().length, 0)
            verify(racerRun.app)
        }

        // Another app in front (a game): held; the card shows when the manager is in front again.
        function test_held_while_another_app_is_in_front() {
            start()
            const managerRun = openApp(manager)
            const game = openApp("org.example.Racer")
            const id = ask([e1])
            settled(id)
            verify(!door().shown, "no card over another app")
            verify(game.app.activeFocus)
            tc.shell.focusApp(managerRun.app)
            waitCard()
            compare(manageHead().request, id)
        }

        // The manager is behind Home: held.
        function test_held_while_no_app_is_in_front() {
            start()
            const id = ask([e1])
            settled(id)
            verify(!door().shown, "no card at Home")
            verify(find("homePlay").activeFocus)
            openApp(manager)
            waitCard()
        }

        // A window that only calls itself by the manager's app id gets no card, even with the manager running.
        function test_a_window_without_a_named_instance_gets_no_card() {
            start()
            const spoof = openApp(manager, false)
            verify(tc.shell.apps.find(r => r.item === spoof.app).instance === "", "no instance by the pid")
            const id = ask([e1])
            settled(id)
            verify(!door().shown, "the card is not shown over a window Session1 did not name")
            verify(spoof.app.activeFocus)
            compare(find("inputRoute").route === "overlay", false)
        }

        // Nothing shows before GameData has listed the entries (nothing flashes with the generic words).
        function test_no_card_before_the_entries_are_listed() {
            start()
            openApp(manager)
            GameData.mockReplyDelay(200)
            const id = ask([e1])
            tryVerify(() => manageHead().request === id)
            tryVerify(() => GameData.mockCalls().some(c => c.op === "list"))
            compare(GameData.mockPendingReplies(), 1, "the list is on its way")
            verify(!door().shown, "no card yet")
            const lists = GameData.mockCalls().filter(c => c.op === "list")
            compare(lists.length, 1, "one list for the request")
            compare(JSON.stringify(lists[0].filter.ids), JSON.stringify([e1]))
            compare(lists[0].limit, 1)
            waitCard()
            compare(text("manageConfirmTitle"), "Delete “Mock Quest”?")
        }

        function test_a_failed_list_shows_the_generic_words_data() {
            return [{ tag: "one", ids: [e1], title: "Delete this game?", pill: "Delete" },
                    { tag: "several", ids: [e1, e2], title: "Delete 2 games?", pill: "Delete 2 games" }]
        }

        function test_a_failed_list_shows_the_generic_words(data) {
            start()
            openApp(manager)
            GameData.mockFault("failed")
            ask(data.ids)
            waitCard()
            compare(text("manageConfirmTitle"), data.title)
            verify(!find("manageConfirmNames").visible, "no names")
            verify(!find("manageConfirmSets").visible)
            compare(text("manageConfirmLine"), "The files are removed from this console's ROM collection, for every profile. The drive they came from keeps its own copies. This can't be undone.")
            compare(text("manageConfirmDelete"), data.pill)
        }

        // RUY-1907: the ROM Manager's Remove all asks Delete for the files that need a system. The card lists them with the
        // manager's read (ManageList: the plain list holds none of them, A11.6): when every id is one it says "files", not
        // "games", names the first three and the count, and carries the words every delete has.
        function pileIds(n) {
            const ids = []
            for (let i = 0; i < n; ++i)
                ids.push("f" + String(i + 1).padStart(31, "0"))
            return ids
        }

        function test_a_pile_of_files_that_need_a_system_reads_files() {
            start()
            openApp(manager)
            GameData.mockAddNeedsSystem(pileIds(22))
            ask(pileIds(22))
            waitCard()
            compare(text("manageConfirmTitle"), "Delete 22 files?")
            compare(text("manageConfirmNames"), "file-0001.bin, file-0002.bin, file-0003.bin and 19 more", "by their file names")
            verify(find("manageConfirmNames").visible && find("manageConfirmSize").visible)
            compare(text("manageConfirmSize"), Storage.formatBytes(22 * 2048), "all of them together")
            verify(!find("manageConfirmSets").visible)
            compare(text("manageConfirmLine"), "The files are removed from this console's ROM collection, for every profile. The drive they came from keeps its own copies. This can't be undone.")
            compare(text("manageConfirmDelete"), "Delete 22 files")
            verify(find("manageConfirmCancel").activeFocus, "Cancel is the safe answer")
            const lists = GameData.mockCalls().filter(c => c.op === "list")
            compare(lists.length, 2, "one list for the request, one for the copies")
            verify(lists[0].managed, "the manager's list, which holds the files that need a system")
            verify(!lists[1].managed && lists[1].filter.sha1s.length === 22, "the games with the files' primary sha1s")
            verify(!find("manageConfirmStays").visible, "no file is a copy")
        }

        // RUY-2086: every file a copy of a game that stays (the same member sha1s, whatever the files are called): the card
        // says it, as its own finding.
        function test_copies_of_games_say_that_the_games_stay() {
            const [one, two] = pileIds(2)
            start()
            openApp(manager)
            GameData.mockAddCopy(one, e1)
            GameData.mockAddCopy(two, e4)
            ask([one])
            waitCard()
            compare(text("manageConfirmTitle"), "Delete “copy-0001-0.bin”?")
            verify(find("manageConfirmStays").visible)
            compare(text("manageConfirmStays"), "The game in your library stays.")
            keyClick(Qt.Key_Escape)
            tryVerify(() => noCurrent())
            ask([one, two])
            waitCard()
            compare(text("manageConfirmStays"), "The games in your library stay.")
            verify(find("manageConfirmStays").visible)
            DeviceSettings.language = "tr"
            tryCompare(find("manageConfirmStays"), "text", "Kitaplığınızdaki oyunlar kalır.")
        }

        // A copy that is deleted by the same request does not stay, whatever list names it.
        function test_a_copy_that_is_deleted_too_does_not_stay() {
            const [one] = pileIds(1)
            start()
            openApp(manager)
            GameData.mockAddCopy(one, e1)
            ask([one])
            waitCard()
            const file = card().ordered[0]
            verify(card().allStay([{ id: e1, memberSha1s: file.memberSha1s }]))
            verify(!card().allStay([file]), "the file itself is no copy that stays")
        }

        // Nothing is promised when one file has no copy, when a disc is missing from the copy, when the other copy is a file
        // too, when a game goes with it, or when the list of the copies fails.
        function test_nothing_stays_unless_every_file_has_its_copy_data() {
            const [one, two] = pileIds(2)
            return [{ tag: "one of two", copies: [[one, e1]], plain: [two], ids: [one, two] },
                    { tag: "a disc less", copies: [[one, e4, true]], plain: [], ids: [one] },
                    { tag: "the original goes too", copies: [[one, e1]], plain: [], ids: [one, e1] },
                    { tag: "both are files", copies: [[one, e1], [two, e1]], plain: [], ids: [one, two], without: e1 },
                    { tag: "the list fails", copies: [[one, e1]], plain: [], ids: [one], fail: true }]
        }
        function test_nothing_stays_unless_every_file_has_its_copy(data) {
            start()
            openApp(manager)
            data.copies.forEach(c => GameData.mockAddCopy(c[0], c[1], c[2] ?? false))
            GameData.mockAddNeedsSystem(data.plain)
            if (data.without)
                GameData.deleteEntries([data.without])
            if (data.fail)
                GameData.mockReplyDelay(100)
            ask(data.ids)
            if (data.fail) {
                tryVerify(() => GameData.mockCalls().filter(c => c.op === "list").length === 1)
                GameData.mockFault("failed")
            }
            waitCard()
            verify(!find("manageConfirmStays").visible)
            GameData.mockFault("")
        }

        // One file: its name with the extension, cut in the middle when it is long, and its size.
        function test_one_file_is_named_by_its_file_name() {
            start()
            openApp(manager)
            GameData.mockAddNeedsSystem(pileIds(1))
            ask(pileIds(1))
            waitCard()
            compare(text("manageConfirmTitle"), "Delete “file-0001.bin”?")
            verify(!find("manageConfirmNames").visible)
            verify(find("manageConfirmSize").visible)
            compare(text("manageConfirmSize"), Storage.formatBytes(2048))
            compare(text("manageConfirmLine"), "The file is removed from this console's ROM collection, for every profile. The drive it came from keeps its own copy. This can't be undone.")
            DeviceSettings.language = "tr"
            compare(text("manageConfirmLine"), "Dosya bu konsolun ROM koleksiyonundan, tüm profiller için kaldırılır. Geldiği sürücü kendi kopyasını korur. Bu geri alınamaz.")
            DeviceSettings.language = "en"
            const name = "Ironbark Knights - The Long Winter of the Northern Marches Special Edition (Europe) (Rev 2).iso"
            card().entries = [{ id: pileIds(1)[0], system: "", title: "x", fileName: name, size: 5, discs: 1 }]
            verify(/^Delete “Iron.*….*Rev 2\).iso”\?$/.test(text("manageConfirmTitle")), text("manageConfirmTitle"))
        }

        // One game among them: the words stay "games".
        function test_a_mixed_request_still_reads_games() {
            start()
            openApp(manager)
            GameData.mockAddNeedsSystem(pileIds(2))
            ask([e1].concat(pileIds(2)))
            waitCard()
            compare(text("manageConfirmTitle"), "Delete 3 games?")
            verify(!find("manageConfirmSize").visible, "the size is for files only")
            compare(text("manageConfirmDelete"), "Delete 3 games")
        }

        // Ids the list does not hold at all (gone meanwhile) are no files either.
        function test_ids_the_list_does_not_hold_read_games() {
            start()
            openApp(manager)
            ask(pileIds(2))
            waitCard()
            compare(text("manageConfirmTitle"), "Delete 2 games?")
        }

        function test_the_files_card_speaks_turkish() {
            DeviceSettings.language = "tr"
            start()
            openApp(manager)
            GameData.mockAddNeedsSystem(pileIds(22))
            ask(pileIds(22))
            waitCard()
            compare(text("manageConfirmTitle"), "22 dosya silinsin mi?")
            compare(text("manageConfirmDelete"), "22 dosyayı sil")
        }

        // A list answer for a request that is no longer current is dropped.
        function test_a_late_list_of_an_ended_request_is_dropped() {
            start()
            openApp(manager)
            GameData.mockReplyDelay(150)
            const first = ask([e1])
            tryVerify(() => manageHead().request === first)
            Platform.mockCloseRequest(first, true, "timeout")
            tryVerify(() => noCurrent())
            GameData.mockReplyDelay(0)
            const second = ask([e4])
            waitCard()
            compare(text("manageConfirmTitle"), "Delete “Mock Saga”?")
            tryVerify(() => GameData.mockPendingReplies() === 0)
            compare(card().readyId, second)
            compare(text("manageConfirmTitle"), "Delete “Mock Saga”?", "the late list of the ended request changed nothing")
        }

        // ---- screenshots: EN and TR at 720p and 1080p ----
        // One card over the stand-in ROM Manager, ready to be grabbed; `mode` "long" hands the card a long title (the
        // mock collection has none), "generic" makes the list fail.
        function showCard(ids, lang, mode) {
            DeviceSettings.language = lang
            Platform.mockReset()
            GameData.mockReset()
            Session.mockReset()
            launchedSpy.clear()
            if (mode === "generic")
                GameData.mockFault("failed")
            if (mode === "files")
                GameData.mockAddNeedsSystem(ids)
            if (mode === "copies")
                ids.forEach((id, i) => GameData.mockAddCopy(id, [e1, e2, e3][i]))
            start()
            openApp(manager)
            ask(ids)
            waitCard()
            if (mode === "long")
                card().entries = [{ id: e1, system: "snes", title: "The Legend of the Endless Lantern: Chronicles of the Forgotten Valley", discs: 1 }]
            wait(900)
        }

        function test_zz_screenshots_manage_confirm() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const cards = [{ name: "one", ids: [e1], mode: "" }, { name: "set", ids: [e4], mode: "" },
                           { name: "three", ids: [e1, e2, e3], mode: "" }, { name: "long-name", ids: [e1], mode: "long" },
                           { name: "generic", ids: [e1, e2], mode: "generic" },
                           // Remove all of the ROM Manager's Settings (RUY-1907): 22 files that need a system, none listed.
                           { name: "pile", ids: pileIds(22), mode: "files" },
                           { name: "file", ids: pileIds(1), mode: "files" },
                           // Three copies of games the library has (RUY-2086).
                           { name: "copies", ids: pileIds(3), mode: "copies" }]
            for (const v of [[1280, 720], [1920, 1080]]) {
                host.width = v[0]
                host.height = v[1]
                for (const lang of ["en", "tr"]) {
                    for (const c of cards) {
                        showCard(c.ids, lang, c.mode)
                        grabImage(tc.shell).save(shotsDir + "/rom-door-" + c.name + "-" + lang + "-" + host.height + "p.png")
                        GameData.mockFault("")
                        tc.shell.destroy()
                        wait(100)
                    }
                }
            }
        }
    }
}
