import QtQuick
import QtTest
import RuyaShell

// RUY-1738 (ADR-048 A11.3, 04 §5.6 "The ROM door's shell surfaces"): an app's ROM request of scope `hash`,
// `system` or `all` is asked with the access card over that app, by the Shell's RomDoorHost (the second card beside
// RUY-1736's manage card). It shows only while the app that asked is in front, for the active profile only (guests and
// non-admins too), one card at a time with the manage card, oldest first. It never freezes the app; its pads go to
// "overlay" and the hint bar says A Select, B Cancel. Answers go to Platform.answerAccess() only.
// Mock profiles: p1 Player One (admin, PIN 1234), p2 Ada (standard, no PIN), p3 Sam (guest role). The stand-in app
// is org.example.Retro ("Retro Station"). The mock collection: 42 entries of five systems (PlayStation 10, Super
// Nintendo 9, Game Boy Advance 8, Nintendo 64 8, Mega Drive 7; Dreamcast none); entry 1 is Mock Quest (Super
// Nintendo, USA, 4 MiB), entry 0x1000 Mock Game 01 (Super Nintendo).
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
        name: "RomAccess"
        when: windowShown

        readonly property string retro: "org.example.Retro"
        readonly property string e1: "00000000000000000000000000000001"
        readonly property string e4: "00000000000000000000000000000004"
        // The primary sha1s of Mock Quest (entry 1) and Mock Game 01 (entry 0x1000), both Super Nintendo.
        readonly property string questSha1: "0000000000000000000000000000000100000000"
        readonly property string game01Sha1: "0000000000000000000000000000100000000000"
        readonly property string unknownSha1: "fedcba9876543210fedcba9876543210fedcba98"

        property Shell shell: null
        property string profile: "p1"

        function find(name) { return findChild(tc.shell, name) }
        function door() { return find("romDoor") }
        function card() { return find("accessCard") }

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
            Platform.mockAccessFault("")
            host.width = 1280
            host.height = 720
        }

        // The Shell, with `who` signed in at Home (p1 Player One by default).
        function start(who) {
            tc.profile = who ?? "p1"
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            Profiles.switchTo(tc.profile, tc.profile === "p1" ? "1234" : "")
            tryCompare(Profiles, "activeProfile", tc.profile)
            tryVerify(() => find("homePlay").activeFocus, 2000, "the profile starts at Home")
        }

        // Runs `appId` for the signed-in profile and puts its window in front. Returns { app, instance }.
        function openApp(appId) {
            const n = launchedSpy.count
            Session.launch(appId, tc.profile)
            tryCompare(launchedSpy, "count", n + 1)
            const instance = launchedSpy.signalArguments[n][3]
            verify(instance !== "")
            tryVerify(() => Session.running.some(r => r.instance === instance && r.state === "running"))
            const app = createTemporaryObject(appComponent, host, { appId: appId, pid: Session.mockPidOf(instance) })
            tc.shell.addApp(app, tc.profile)
            tryVerify(() => tc.shell.apps.some(r => r.item === app && r.instance === instance), 2000,
                      "the window takes the instance of its process")
            tryVerify(() => app.activeFocus || door().shown, 2000, "the app takes the focus")
            return { app: app, instance: instance }
        }

        function ask(scope, args, who) {
            return Platform.mockAccessRequest(who ?? tc.profile, retro, scope, args)
        }
        function askHash(sha1s) { return ask("hash", { system: "snes", sha1s: sha1s }) }

        // The request is current and the card's reads are in: from here it shows unless it is held.
        function settled(id) {
            tryVerify(() => accessHead().request === id)
            tryVerify(() => GameData.mockPendingReplies() === 0)
            tryVerify(() => card() !== null && card().readyId === id)
        }

        function waitCard(first) {
            tryVerify(() => door().shown && door().current === card(), 2000, "the access card shows")
            const name = "accessCard_" + (first ?? "once")
            tryVerify(() => find(name) !== null && find(name).activeFocus, 2000, name + " has the focus")
        }

        function answers() { return Platform.mockAccessAnswers() }
        // The oldest request of each door ({} for none) and how many ROM requests wait behind it (RUY-1770).
        function accessHead() { return Platform.accessRequests[0] ?? ({}) }
        function manageHead() { return Platform.manageRequests[0] ?? ({}) }
        function accessWaiting() { return Math.max(0, Platform.accessRequests.length - 1) }
        function noCurrent() { return Object.keys(accessHead()).length === 0 }
        function text(name) { return find(name).text }
        function shownButtons() {
            return ["deny", "once", "always", "cancel"].filter(k => find("accessCard_" + k) !== null)
        }
        function toastTexts() {
            const out = []
            for (let i = 0; i < Notifications.model.count; ++i)
                out.push(Notifications.model.get(i).text)
            for (const t of Notifications.pending)
                out.push(t.text)
            return out
        }

        // ---- the words ----

        function test_a_hash_match_shows_that_game_only() {
            start()
            const run = openApp(retro)
            const id = askHash([questSha1, unknownSha1])
            waitCard()
            compare(text("accessCardTitle"), "Allow Retro Station to use your copy of Mock Quest?")
            verify(find("accessCardMatch").visible, "the match line")
            compare(text("accessCardMatchTitle"), "Mock Quest")
            compare(text("accessCardMatchLine"), "USA · Super Nintendo · " + Storage.formatBytes(4 * 1024 * 1024))
            verify(!find("accessCardSize").visible, "no count for a hash")
            verify(!find("accessCardSystems").visible)
            compare(text("accessCardDetail"),
                    "Retro Station gets a read-only copy of that one game. It never sees your other games or where they are kept.")
            compare(JSON.stringify(shownButtons()), JSON.stringify(["deny", "once", "always"]))
            compare(text("accessCard_deny"), "Don't allow")
            compare(text("accessCard_once"), "Only this time")
            compare(text("accessCard_always"), "Always allow")
            for (const k of ["deny", "once", "always"])
                compare(find("accessCard_" + k).kind, "neutral", "nothing is destroyed: " + k)
            compare(text("accessCardNote"),
                    "“Only this time” lasts until Retro Station closes. You can change this in Settings, Privacy, Retro Station.")
            verify(!find("accessCardRetry").visible)
            compare(find("inputRoute").route, "overlay", "the card holds the app's pads")
            const hints = tc.shell.hintList
            verify(hints.some(h => h.action === "accept" && h.text === "Select"), JSON.stringify(hints))
            verify(hints.some(h => h.action === "back" && h.text === "Cancel"), JSON.stringify(hints))
            verify(!Session.mockCalls().some(c => c.startsWith("freeze")), "the card does not freeze the app")
            verify(Session.running.find(r => r.instance === run.instance).frozen !== true)
            compare(answers().length, 0, "nothing is answered before the player decides")
            compare(accessHead().request, id)
            // One list of the request's hashes (every match: at most one per sha1, and 16 sha1s at most; several go to
            // the picker with this read) and one read of the systems.
            const lists = GameData.mockCalls().filter(c => c.op === "list")
            compare(lists.length, 1)
            compare(lists[0].filter.system, "snes")
            compare(JSON.stringify(lists[0].filter.sha1s), JSON.stringify([questSha1, unknownSha1]))
            compare(lists[0].limit, 16)
            compare(GameData.mockCalls().filter(c => c.op === "systems").length, 1)
            compare(GameData.mockCalls().length, 2, "nothing else is read")
        }

        function test_turkish_words_data() {
            return [
                { tag: "hash", scope: "hash", args: { system: "snes", sha1s: [questSha1] },
                  title: "Retro Station, Mock Quest kopyanızı kullanabilsin mi?", size: "",
                  detail: "Retro Station yalnızca o oyunun salt okunur bir kopyasını alır. Diğer oyunlarınızı ya da nerede saklandıklarını hiç görmez." },
                { tag: "none", scope: "hash", args: { system: "snes", sha1s: [unknownSha1] },
                  title: "Bu oyun sizde yok", size: "",
                  detail: "Retro Station için bu Super Nintendo oyununun kendi kopyanız gerekir. Bir USB sürücüden içe aktarın." },
                { tag: "system", scope: "system", args: { system: "psx" },
                  title: "Retro Station PlayStation oyunlarınızı görüp açabilsin mi?", size: "10 oyun · PlayStation",
                  detail: "Retro Station, PlayStation oyunlarınızı bilgileriyle listeleyebilir ve başlattığınızda birini açabilir; sonradan eklediklerinizi de. Nerede saklandıklarını hiç görmez." },
                { tag: "empty system", scope: "system", args: { system: "dreamcast" },
                  title: "Retro Station Dreamcast oyunlarınızı görüp açabilsin mi?", size: "Henüz oyun yok", detail: "" },
                { tag: "all", scope: "all", args: {},
                  title: "Retro Station tüm oyunlarınızı görüp açabilsin mi?", size: "42 oyun · 5 sistem",
                  detail: "Retro Station, tüm oyunlarınızı bilgileriyle listeleyebilir ve başlattığınızda birini açabilir; sonradan eklediklerinizi de. Nerede saklandıklarını hiç görmez." }
            ]
        }

        function test_turkish_words(data) {
            DeviceSettings.language = "tr"
            start()
            openApp(retro)
            ask(data.scope, data.args)
            const none = data.tag === "none"
            waitCard(none ? "cancel" : "once")
            compare(text("accessCardTitle"), data.title)
            if (data.size !== "")
                compare(text("accessCardSize"), data.size)
            else
                verify(!find("accessCardSize").visible)
            if (data.detail !== "")
                compare(text("accessCardDetail"), data.detail)
            if (none) {
                compare(text("accessCard_cancel"), "İptal")
                verify(!find("accessCardNote").visible)
            } else {
                compare(text("accessCard_deny"), "İzin verme")
                compare(text("accessCard_once"), "Yalnızca bu sefer")
                compare(text("accessCard_always"), "Her zaman izin ver")
                compare(text("accessCardNote"), "“Yalnızca bu sefer”, Retro Station kapanana kadar geçerlidir. Bunu Ayarlar, Gizlilik, Retro Station bölümünden değiştirebilirsiniz.")
            }
        }

        // Nothing matches: "You don't have this game" with Cancel only, no near match, and Cancel is a `cancel`.
        function test_a_hash_with_no_match_has_cancel_only() {
            start()
            const run = openApp(retro)
            const id = askHash([unknownSha1])
            waitCard("cancel")
            compare(text("accessCardTitle"), "You don't have this game")
            compare(text("accessCardDetail"),
                    "Retro Station needs your own copy of this Super Nintendo game. Import it from a USB drive.")
            compare(JSON.stringify(shownButtons()), JSON.stringify(["cancel"]), "no Import yet, no allow")
            compare(text("accessCard_cancel"), "Cancel")
            verify(!find("accessCardMatch").visible, "no near match")
            verify(!find("accessCardSize").visible)
            verify(!find("accessCardNote").visible)
            keyClick(Qt.Key_Return)
            tryVerify(() => answers().length === 1)
            compare(answers()[0].request, id)
            compare(answers()[0].choice, "cancel")
            compare(answers()[0].ids.length, 0)
            tryVerify(() => !door().shown)
            tryVerify(() => run.app.activeFocus, 2000, "the focus goes back to the app")
        }

        // Several entries match: not this card's but the picker's (RUY-1766, tst_rom_picker), which gets what the card
        // read.
        function test_a_hash_with_several_matches_goes_to_the_picker() {
            start()
            openApp(retro)
            const id = askHash([questSha1, game01Sha1])
            settled(id)
            verify(card().several, "the card's read found several")
            verify(!card().pending, "the card leaves it")
            tryVerify(() => door().shown && door().current === find("accessPicker"), 2000, "the picker shows it")
            verify(!card().shown, "no card for several matches")
            compare(answers().length, 0, "nothing answered")
            compare(accessHead().request, id)
        }

        function test_a_system_with_games() {
            start()
            openApp(retro)
            ask("system", { system: "psx" })
            waitCard()
            compare(text("accessCardTitle"), "Allow Retro Station to see and open your PlayStation games?")
            compare(text("accessCardSize"), "10 games · PlayStation")
            compare(find("accessCardSize").color, Theme.text)
            verify(!find("accessCardSystems").visible, "no systems line for one system")
            verify(!find("accessCardMatch").visible)
            compare(text("accessCardDetail"),
                    "Retro Station can list your PlayStation games with their details and open one when you start it, also the ones you add later. It never sees where they are kept.")
            compare(JSON.stringify(shownButtons()), JSON.stringify(["deny", "once", "always"]))
            compare(GameData.mockCalls().length, 1, "one read: the systems with their counts")
            compare(GameData.mockCalls()[0].op, "systems")
        }

        // A system with no games is still asked (`system` answers ok even with none).
        function test_a_system_with_no_games() {
            start()
            openApp(retro)
            ask("system", { system: "dreamcast" })
            waitCard()
            compare(text("accessCardTitle"), "Allow Retro Station to see and open your Dreamcast games?")
            compare(text("accessCardSize"), "No games yet")
            compare(find("accessCardSize").color, Theme.textDim)
            compare(JSON.stringify(shownButtons()), JSON.stringify(["deny", "once", "always"]))
        }

        function test_all_games_with_the_systems_line() {
            start()
            openApp(retro)
            ask("all", {})
            waitCard()
            compare(text("accessCardTitle"), "Allow Retro Station to see and open all your games?")
            compare(text("accessCardSize"), "42 games · 5 systems")
            verify(find("accessCardSystems").visible)
            compare(text("accessCardSystems"), "PlayStation · Super Nintendo · Game Boy Advance · Nintendo 64 · Mega Drive",
                    "largest first, the empty system left out")
            compare(text("accessCardDetail"),
                    "Retro Station can list all your games with their details and open one when you start it, also the ones you add later. It never sees where they are kept.")
        }

        // More systems than two lines hold: as many as fit, then "and %n more". (The mock has six systems: the card is
        // handed thirty, as its read would hand them.)
        function test_all_games_cuts_the_systems_line_with_and_more() {
            start()
            openApp(retro)
            ask("all", {})
            waitCard()
            const many = []
            for (let i = 0; i < 30; ++i)
                many.push({ id: "sys" + i, name: "Console System Number " + (i + 1), entries: 100 - i, bytes: 0 })
            card().systems = many
            const line = find("accessCardSystems")
            tryVerify(() => line.text.indexOf("and ") > 0, 2000, line.text)
            verify(line.text.startsWith("Console System Number 1 · Console System Number 2"), "largest first: " + line.text)
            const m = /and (\d+) more$/.exec(line.text)
            verify(m !== null, line.text)
            const shownCount = line.text.split(" · ").length - 1
            compare(shownCount + Number(m[1]), 30, "every system is named or counted: " + line.text)
            verify(line.lineCount <= 2, "two lines at most: " + line.lineCount)
            verify(!line.truncated, "the line is not cut: the count says the rest")
            compare(text("accessCardSize"), "2565 games · 30 systems")
        }

        // ---- who sees it ----

        // A guest's own request is shown (access needs only the active profile, not an admin); a guest can't keep the
        // choice: no Always allow and the guest note.
        function test_a_guest_gets_the_card_without_always() {
            start("p3")
            openApp(retro)
            ask("system", { system: "psx" })
            waitCard()
            compare(JSON.stringify(shownButtons()), JSON.stringify(["deny", "once"]))
            compare(text("accessCardNote"), "Guests can't keep this choice: it lasts until Retro Station closes.")
            keyClick(Qt.Key_Right)
            verify(find("accessCard_once").activeFocus, "Right at the last button stays")
        }

        // A standard (non-admin) profile's request is shown with every button (the manage card's admin rule does not
        // apply here).
        function test_a_non_admin_gets_the_card() {
            start("p2")
            openApp(retro)
            ask("all", {})
            waitCard()
            compare(JSON.stringify(shownButtons()), JSON.stringify(["deny", "once", "always"]))
            verify(!Platform.mayManage("p2"), "Ada is no admin")
        }

        // Another profile's request is never shown (the facade's filter, RUY-1370).
        function test_another_profiles_request_is_not_shown() {
            start()
            const run = openApp(retro)
            ask("system", { system: "psx" }, "p2")
            const mine = ask("all", {})
            tryVerify(() => accessHead().request === mine, 2000, "the active profile's request is current")
            waitCard()
            compare(text("accessCardTitle"), "Allow Retro Station to see and open all your games?")
            compare(accessWaiting(), 0, "the other profile's request is not queued")
            verify(run.app)
        }

        // ---- answers ----

        function test_each_answer_is_sent_once_data() {
            return [
                { tag: "Don't allow", keys: [Qt.Key_Left, Qt.Key_Return], choice: "deny", ids: [] },
                { tag: "Only this time", keys: [Qt.Key_Return], choice: "once", ids: [e1] },
                { tag: "Always allow", keys: [Qt.Key_Right, Qt.Key_Return], choice: "always", ids: [e1] },
                { tag: "Back", keys: [Qt.Key_Right, Qt.Key_Escape], choice: "cancel", ids: [] }
            ]
        }

        function test_each_answer_is_sent_once(data) {
            start()
            const run = openApp(retro)
            const id = askHash([questSha1])
            waitCard()
            for (const k of data.keys)
                keyClick(k)
            tryVerify(() => answers().length === 1)
            compare(answers()[0].request, id)
            compare(answers()[0].choice, data.choice)
            compare(JSON.stringify(answers()[0].ids), JSON.stringify(data.ids))
            tryVerify(() => !door().shown, 2000, "the card closes")
            tryVerify(() => run.app.activeFocus, 2000, "the focus goes back to the app")
            tryVerify(() => noCurrent())
            keyClick(Qt.Key_Return)
            wait(50)
            compare(answers().length, 1, "once")
            compare(find("inputRoute").route === "overlay", false, "the app has its pads again")
            compare(run.app.presses, 1, "the app got only the key after the card")
        }

        // Left/Right move between the pills; stacked (200 %, Turkish) Up/Down do.
        function test_pills_move_left_and_right() {
            start()
            openApp(retro)
            ask("all", {})
            waitCard()
            verify(!card().stacked)
            keyClick(Qt.Key_Left)
            verify(find("accessCard_deny").activeFocus)
            keyClick(Qt.Key_Left)
            verify(find("accessCard_deny").activeFocus, "Left at the first stays")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Right)
            verify(find("accessCard_always").activeFocus)
            keyClick(Qt.Key_Down)
            verify(find("accessCard_always").activeFocus, "Down does nothing in a row")
        }

        function test_stacked_pills_move_up_and_down() {
            DeviceSettings.language = "tr"
            start()
            Display.setUiScale(200)
            tryCompare(Theme, "uiScale", 2)
            openApp(retro)
            ask("all", {})
            waitCard()
            tryVerify(() => card().stacked, 2000, "the three pills do not fit in a row at 200 %")
            keyClick(Qt.Key_Up)
            verify(find("accessCard_deny").activeFocus)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            verify(find("accessCard_always").activeFocus)
            keyClick(Qt.Key_Left)
            verify(find("accessCard_always").activeFocus, "Left does nothing when stacked")
            const panel = find("accessCardPanel")
            const bandBottom = tc.shell.height - tc.shell.height * Theme.safeArea - (Theme.glyphSize + Theme.spaceM) * tc.shell.u
            verify(panel.mapToItem(card(), 0, panel.height).y <= bandBottom + 0.5, "the card fits above the hint bar")
        }

        // An Always that the store could keep only this time: the warning toast. A once that the service answers
        // "limit-reached" (the instance's cap of ROMs: the app hears failed) shows nothing.
        function test_limit_reached_toast_only_for_always_data() {
            return [{ tag: "always", keys: [Qt.Key_Right, Qt.Key_Return], toast: true },
                    { tag: "once", keys: [Qt.Key_Return], toast: false }]
        }

        function test_limit_reached_toast_only_for_always(data) {
            start()
            openApp(retro)
            askHash([questSha1])
            waitCard()
            Platform.mockAccessFault("limit-reached")
            for (const k of data.keys)
                keyClick(k)
            tryVerify(() => answers().length === 1)
            compare(answers()[0].result, "limit-reached")
            tryVerify(() => !door().shown)
            tryVerify(() => noCurrent())
            wait(50)
            const toasts = toastTexts()
            if (data.toast) {
                tryVerify(() => toastTexts().indexOf("Saved for this time only") >= 0, 2000, JSON.stringify(toastTexts()))
                const all = []
                for (let i = 0; i < Notifications.model.count; ++i)
                    all.push(Notifications.model.get(i))
                const toast = all.find(t => t.text === "Saved for this time only")
                    ?? Notifications.pending.find(t => t.text === "Saved for this time only")
                compare(toast.kind, "warning")
                compare(toast.detail, "Retro Station can't keep more choices. Remove one in Settings, Privacy.")
                // "Don't interrupt games" is on (the default), yet this answer to the player's own choice shows at
                // once over the app (RUY-1772).
                verify(NotificationCentre.dontInterruptGames)
                verify(Notifications.appInFront, "the app is in front")
                verify(!Notifications.pending.some(t => t.text === "Saved for this time only"), "not held")
                verify(all.some(t => t.text === "Saved for this time only"), "on screen over the app")
            } else {
                compare(toasts.indexOf("Saved for this time only"), -1, "no toast for a once: " + JSON.stringify(toasts))
            }
        }

        // An answer the service could not take (failed: the request stays open) brings the card back with the retry
        // line; a second answer goes out and closes it.
        function test_a_failed_answer_shows_the_card_again() {
            start()
            const run = openApp(retro)
            const id = askHash([questSha1])
            waitCard()
            Platform.mockAccessFault("failed")
            keyClick(Qt.Key_Return)
            tryVerify(() => answers().length === 1)
            compare(answers()[0].result, "failed")
            waitCard()
            verify(find("accessCardRetry").visible, "the retry line")
            compare(text("accessCardRetry"), "Couldn't send your answer. Try again.")
            compare(accessHead().request, id, "the same request")
            Platform.mockAccessFault("")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryVerify(() => answers().length === 2)
            compare(answers()[1].request, id)
            compare(answers()[1].choice, "always")
            compare(answers()[1].result, "ok")
            tryVerify(() => !door().shown)
            tryVerify(() => run.app.activeFocus, 2000)
        }

        function test_turkish_retry_line() {
            DeviceSettings.language = "tr"
            start()
            openApp(retro)
            ask("all", {})
            waitCard()
            Platform.mockAccessFault("failed")
            keyClick(Qt.Key_Return)
            tryVerify(() => answers().length === 1)
            waitCard()
            compare(text("accessCardRetry"), "Yanıtınız gönderilemedi. Yeniden deneyin.")
        }

        function test_a_closed_request_closes_the_card_quietly() {
            start()
            const run = openApp(retro)
            const id = ask("all", {})
            waitCard()
            Platform.mockCloseRequest(id, true, "timeout")
            tryVerify(() => !door().shown, 2000, "AccessClosed closes the card")
            tryVerify(() => run.app.activeFocus, 2000, "the focus goes back to the app")
            compare(answers().length, 0, "no answer")
            compare(toastTexts().length, 0, "no toast")
        }

        // A key held from before the card opened sends only auto-repeats: they do nothing. A held Accept answers once.
        function test_held_keys_do_nothing() {
            start()
            openApp(retro)
            ask("all", {})
            waitCard()
            const w = tc.shell.Window.window
            for (let i = 0; i < 3; ++i) {
                keySender.press(w, Qt.Key_Escape, true)
                keySender.press(w, Qt.Key_Return, true)
            }
            keySender.release(w, Qt.Key_Escape)
            keySender.release(w, Qt.Key_Return)
            wait(50)
            verify(door().shown, "repeats neither cancel nor answer")
            compare(answers().length, 0)
            keySender.hold(w, Qt.Key_Return, 4)
            tryVerify(() => answers().length === 1)
            wait(50)
            compare(answers().length, 1, "a held Accept answers once")
            compare(answers()[0].choice, "once")
        }

        // ---- held ----

        function test_held_while_no_app_is_in_front() {
            start()
            const id = ask("all", {})
            settled(id)
            verify(!door().shown, "no card at Home")
            verify(find("homePlay").activeFocus)
            openApp(retro)
            waitCard()
            compare(accessHead().request, id)
        }

        function test_held_while_another_app_is_in_front() {
            start()
            const retroRun = openApp(retro)
            const game = openApp("org.example.Racer")
            const id = ask("all", {})
            settled(id)
            verify(!door().shown, "no card over another app")
            verify(game.app.activeFocus)
            tc.shell.focusApp(retroRun.app)
            waitCard()
            compare(accessHead().request, id)
        }

        // Guide passes through: the Hub opens, the card is held and comes back with Only this time focused.
        function test_guide_opens_the_hub_and_the_card_comes_back() {
            start()
            openApp(retro)
            const id = ask("all", {})
            waitCard()
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemPanel").open, 2000, "Guide opens the Hub over the card")
            tryVerify(() => !door().shown, 2000, "the card is held")
            tryVerify(() => find("systemActions").activeFocus, 2000, "the Hub has the focus")
            compare(answers().length, 0, "Guide answers nothing")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("systemPanel").open)
            waitCard("once")
            compare(accessHead().request, id)
            compare(answers().length, 0)
        }

        // Nothing shows before the card's reads are in (nothing flashes).
        function test_no_card_before_the_reads_are_in() {
            start()
            openApp(retro)
            GameData.mockReplyDelay(200)
            const id = askHash([questSha1])
            tryVerify(() => accessHead().request === id)
            tryVerify(() => GameData.mockCalls().some(c => c.op === "list"))
            verify(GameData.mockPendingReplies() > 0, "the reads are on their way")
            verify(!door().shown, "no card yet")
            waitCard()
            compare(text("accessCardTitle"), "Allow Retro Station to use your copy of Mock Quest?")
        }

        // A failed hash list: the library can't be read, Cancel only.
        function test_a_failed_hash_list_says_so() {
            start()
            openApp(retro)
            GameData.mockFault("failed")
            askHash([questSha1])
            waitCard("cancel")
            compare(text("accessCardTitle"), "Your game library can't be read.")
            compare(text("accessCardDetail"), "Details: failed")
            compare(JSON.stringify(shownButtons()), JSON.stringify(["cancel"]))
        }

        // ---- one card at a time with the manage card, oldest first across both doors ----

        function test_oldest_first_across_both_doors_data() {
            return [{ tag: "manage first", manageFirst: true }, { tag: "access first", manageFirst: false }]
        }

        function test_oldest_first_across_both_doors(data) {
            start()
            const run = openApp(retro)
            let manage = ""
            let access = ""
            if (data.manageFirst) {
                manage = Platform.mockManageRequest("p1", retro, "delete", { ids: [e4] })
                tryVerify(() => manageHead().request === manage)
                access = ask("all", {})
            } else {
                access = ask("all", {})
                tryVerify(() => accessHead().request === access)
                manage = Platform.mockManageRequest("p1", retro, "delete", { ids: [e4] })
            }
            tryVerify(() => manageHead().request === manage && accessHead().request === access)
            tryVerify(() => GameData.mockPendingReplies() === 0)
            const first = data.manageFirst ? find("manageConfirm") : card()
            const second = data.manageFirst ? card() : find("manageConfirm")
            tryVerify(() => door().shown && door().current === first, 2000, "the older request's card")
            verify(!second || !second.shown, "one card at a time")
            keyClick(Qt.Key_Escape)
            tryVerify(() => door().shown && door().current === (data.manageFirst ? card() : find("manageConfirm")),
                      2000, "then the other")
            if (data.manageFirst)
                tryVerify(() => find("accessCard_once").activeFocus, 2000)
            else
                tryVerify(() => find("manageConfirmCancel").activeFocus, 2000)
            verify(!(data.manageFirst ? find("manageConfirm") : card()).shown, "still one at a time")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !door().shown)
            tryVerify(() => run.app.activeFocus, 2000)
            compare(Platform.mockManageAnswers().length, 1)
            compare(answers().length, 1)
        }

        // ---- the app in front first (RUY-1770) ----

        // An older request of an app behind does not hold the request of the app in front: the front app's card shows,
        // the older one stays listed, unanswered, and its card shows when its app comes to the front. Each answer goes
        // to the request its card showed.
        function test_an_older_request_of_an_app_behind_does_not_hold_the_front_apps() {
            start()
            const racer = "org.example.Racer"
            const racerRun = openApp(racer)
            const retroRun = openApp(retro)
            const older = Platform.mockAccessRequest("p1", racer, "all", {})
            settled(older)
            verify(!door().shown, "the Racer is behind: held")
            const newer = ask("system", { system: "psx" })
            tryVerify(() => Platform.accessRequests.length === 2)
            waitCard()
            compare(card().requestId, newer, "the front app's request")
            compare(text("accessCardTitle"), "Allow Retro Station to see and open your PlayStation games?")
            compare(accessHead().request, older, "the older request keeps its place")
            compare(answers().length, 0, "and is not answered")
            tc.shell.focusApp(racerRun.app)
            tryVerify(() => door().shown && card().requestId === older, 2000, "the Racer's card once it is in front")
            waitCard()
            keyClick(Qt.Key_Escape)
            tryVerify(() => answers().length === 1)
            compare(answers()[0].request, older)
            compare(answers()[0].choice, "cancel")
            tryVerify(() => !door().shown)
            tryVerify(() => racerRun.app.activeFocus, 2000)
            tc.shell.focusApp(retroRun.app)
            tryVerify(() => door().shown && card().requestId === newer, 2000, "the Retro Station card is back")
            waitCard()
            keyClick(Qt.Key_Return)
            tryVerify(() => answers().length === 2)
            compare(answers()[1].request, newer)
            compare(answers()[1].choice, "once")
        }

        // Across the doors: an older delete request of an app behind does not hide the front app's access card.
        function test_an_older_manage_request_of_an_app_behind_does_not_hold_the_front_apps_access() {
            start()
            const racer = "org.example.Racer"
            const racerRun = openApp(racer)
            openApp(retro)
            const manage = Platform.mockManageRequest("p1", racer, "delete", { ids: [e4] })
            tryVerify(() => manageHead().request === manage)
            const access = ask("all", {})
            settled(access)
            waitCard()
            compare(door().current, card(), "the front app's access card")
            verify(!find("manageConfirm").shown, "the delete card is held")
            compare(Platform.mockManageAnswers().length, 0, "the delete request is not answered")
            tc.shell.focusApp(racerRun.app)
            tryVerify(() => door().shown && door().current === find("manageConfirm"), 2000, "the Racer's delete card")
            tryVerify(() => find("manageConfirmCancel").activeFocus, 2000)
            verify(!card().shown)
            compare(answers().length, 0, "the access request is still open")
            compare(Platform.mockManageAnswers().length, 0)
        }

        // ---- screenshots: EN and TR at 720p and 1080p (the canvas boards a-hash, a-hash-none, a-sys, a-all,
        // a-all-guest, a-limit) ----
        function showCard(board, lang) {
            DeviceSettings.language = lang
            Platform.mockReset()
            GameData.mockReset()
            Session.mockReset()
            launchedSpy.clear()
            start(board.who)
            openApp(retro)
            ask(board.scope, board.args)
            waitCard(board.first)
            if (board.limit) {
                // The toast over the app with "Don't interrupt games" on (the default): it shows at once (RUY-1772).
                Platform.mockAccessFault("limit-reached")
                keyClick(card().stacked ? Qt.Key_Down : Qt.Key_Right)   // to Always allow (stacked in Turkish at 720p)
                tryVerify(() => find("accessCard_always").activeFocus)
                keyClick(Qt.Key_Return)
                tryVerify(() => toastTexts().length > 0)
            }
            wait(900)
        }

        function test_zz_screenshots_access_card() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const boards = [
                { name: "a-hash", scope: "hash", args: { system: "snes", sha1s: [questSha1] }, who: "p1", first: "once" },
                { name: "a-hash-none", scope: "hash", args: { system: "snes", sha1s: [unknownSha1] }, who: "p1", first: "cancel" },
                { name: "a-sys", scope: "system", args: { system: "psx" }, who: "p1", first: "once" },
                { name: "a-all", scope: "all", args: {}, who: "p1", first: "once" },
                { name: "a-all-guest", scope: "all", args: {}, who: "p3", first: "once" },
                { name: "a-limit", scope: "all", args: {}, who: "p1", first: "once", limit: true }
            ]
            for (const v of [[1280, 720], [1920, 1080]]) {
                host.width = v[0]
                host.height = v[1]
                for (const lang of ["en", "tr"]) {
                    for (const b of boards) {
                        showCard(b, lang)
                        grabImage(tc.shell).save(shotsDir + "/rom-access-" + b.name + "-" + lang + "-" + host.height + "p.png")
                        Platform.mockAccessFault("")
                        NotificationCentre.setDontInterruptGames(true)
                        while (Notifications.model.count > 0)
                            Notifications.dismiss(Notifications.model.get(0).toastId)
                        Notifications.pending = []
                        tc.shell.destroy()
                        wait(100)
                    }
                }
            }
        }
    }
}
