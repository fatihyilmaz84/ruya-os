import QtQuick
import QtTest
import RuyaShell

// The cover on its way from a card to the game page and back (04 §5.16 "Way in", RUY-2155): where it starts and ends, that there
// is always exactly one, and that nothing stays hidden, whatever ends the flight. The tests drive the way themselves
// (`flight`): the clock takes hours, and `phase` is set. Signs in as "Ada" (p2).
Item {
    id: host
    width: 1920
    height: 1080

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    TestCase {
        id: tc
        name: "CoverMove"
        when: windowShown

        property Shell shell: null
        property real usualMotion: 1
        property bool guideIsDown: false

        function find(name) { return findChild(tc.shell, name) }
        function mover() { return find("coverMove") }
        function moving() { return findChild(mover(), "movingCoverArt") }
        function page() { return tc.shell.topPage }
        function header() { return findChild(page(), "detailHeader") }
        function rect(item) { return item.mapToItem(tc.shell, Qt.rect(0, 0, item.width, item.height)) }
        function near(a, b, what) {
            for (const key of ["x", "y", "width", "height"])
                verify(Math.abs(a[key] - b[key]) < 0.6, what + ": " + key + " is " + a[key] + ", not " + b[key])
        }
        function between(a, b, share) {
            const mix = key => a[key] + (b[key] - a[key]) * share
            return { x: mix("x"), y: mix("y"), width: mix("width"), height: mix("height") }
        }

        function initTestCase() { usualMotion = Theme.motionFactor }
        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            Session.mockReset()
            Store.mockReset()
            Usage.mockReset()
        }
        function cleanup() {
            if (guideIsDown)
                keyRelease(Qt.Key_HomePage)
            guideIsDown = false
            IdleClock.reset()
            Theme.motionFactor = tc.usualMotion
            DeviceSettings.reducedMotion = false
            DeviceSettings.theme = "dreamglass"
            DeviceSettings.language = "en"
            DeviceSettings.overscan = 0.05
            Display.setUiScale(0)
            host.width = 1920
            host.height = 1080
        }

        function start(scenario) {
            Library.resetMockForTests(scenario ?? "")
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(shellComponent, host)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            tryVerify(() => find("profileList").activeFocus, 2000)
            Profiles.switchTo("p2", "")
            tryCompare(Profiles, "activeProfile", "p2")
            tryVerify(() => find("homePlay").activeFocus, 2000)
            tryVerify(() => Library.items.length > 0 && Store.available && Store.catalogue.length > 0)
            tryVerify(() => Library.items.some(i => i.source === "steam"))
            mover().flightMs = 10000000
        }
        function settled() {
            tryVerify(() => tc.shell.slots.length === 0 ? find("home").opacity === 1 && find("home").slid === 0 : tc.shell.slots[tc.shell.slots.length - 1].settled, 3000)
        }

        // Puts the focus on a card of `place` and returns that card.
        function cardIn(place) {
            if (place === "home") {
                keyClick(Qt.Key_Down)
                tryVerify(() => find("homeColumn").activeFocus && find("homeColumn").lift === 1, 2000)
                return find("homeColumn").currentCard()
            }
            if (place === "games" || place === "apps") {
                tc.shell.openSection(place)
                const grid = find(place + "Grid")
                tryVerify(() => grid.activeFocus && grid.count > 0, 2000)
                settled()
                return grid.currentItem
            }
            tc.shell.openSection("store")
            tryVerify(() => find("storeCards_featured")?.activeFocus ?? false, 2000)
            settled()
            if (place === "store")
                return find("storeCards_featured").currentItem
            page().beginSearch("e")
            const results = find("storeResults")
            tryVerify(() => results.activeFocus && results.count > 0, 2000)
            return results.currentItem
        }
        // Opens the page of the focused card as the player does: Accept in the Store, else Details in the card's menu.
        function press(place) {
            if (place === "store" || place === "search") {
                keyClick(Qt.Key_Return)
                return
            }
            const menu = find("optionsMenu")
            keyClick(Qt.Key_Menu)
            verify(menu.shown)
            const down = menu.rows.findIndex(r => r.id === "details") - menu.current
            for (let i = 0; i < down; ++i)
                keyClick(Qt.Key_Down)
            compare(menu.rows[menu.current].id, "details")
            keyClick(Qt.Key_Return)
        }
        function flight(phase) {
            mover().clock.stop()
            if (phase === 1)
                mover().reveal = 1          // the clock brings both to their end together
            mover().phase = phase
        }
        // A card that rests in its lift, and its art's place.
        function lifted(card) {
            tryVerify(() => Math.abs(card.scale - Theme.focusScale) < 0.0001, 2000, "the card is up")
            return rect(card.artItem)
        }
        // `id`: that card of the Games grid, not its first one.
        function takeOff(place, id) {
            let card = cardIn(place)
            if (id) {
                find("gamesGrid").currentIndex = find("gamesGrid").ids.indexOf(id)
                card = find("gamesGrid").currentItem
            }
            lifted(card)
            press(place)
            compare(tc.shell.currentPage, "appDetail")
            verify(mover().flying && mover().toPage, "the cover flies")
            return card
        }
        // Accept or Back while the fades and the lift are slow: what they start is still on its way at the next check.
        function slowly(press, factor) {
            Theme.motionFactor = factor ?? 20
            press()
            Theme.motionFactor = tc.usualMotion
        }
        // Back to where the player came from; the page that leaves, still fading out.
        function leave(factor) {
            const gone = page(), slot = tc.shell.slots[tc.shell.slots.length - 1]
            tryVerify(() => slot.opacity > 0, 2000, "a page that never showed is gone at once")
            slowly(() => keyClick(Qt.Key_Escape), factor)
            verify(gone !== page() && tc.shell.closingSlots.some(s => s.page === gone), "the page is leaving")
            return gone
        }
        function land() {
            flight(1)
            tryVerify(() => !mover().flying, tc.decodeMs, "it lands when the page's picture is there")
        }
        readonly property int decodeMs: 20000

        function oneCover(card, what) {
            verify(moving() !== null, what + ": the moving cover")
            verify(!card || !card.artItem.visible, what + ": not on the card")
            verify(!(mover().page?.coverHeader.cover.visible ?? false), what + ": not on the page")      // null: the page has faded out and is gone
        }
        // Nothing flies and nothing is hidden: each cover is drawn where it belongs.
        function nothingHidden(card, what) {
            verify(!mover().flying, what + ": nothing flies")
            tryVerify(() => moving() === null, 2000, what + ": no moving cover")
            if (card)
                verify(!card.away, what + ": the card has its art")
            for (const slot of tc.shell.slots) {
                const page = slot.page
                if (slot.shown)
                    compare(page.opacity, 1, what + ": the page shows")
                if (page.coverHeader)
                    verify(!page.coverHeader.coverAway, what + ": the page has its cover")
            }
        }

        // ---- there and back ----

        function test_there_and_back_data() {
            const rows = []
            for (const place of ["games", "apps", "home", "store", "search"])
                rows.push({ tag: place, place: place })
            rows.push({ tag: "games, 720p", place: "games", h: 720 }, { tag: "games, 125 %", place: "games", ui: 125 })
            return rows
        }
        function test_there_and_back(data) {
            host.width = (data.h ?? 1080) * 16 / 9
            host.height = data.h ?? 1080
            Display.setUiScale(data.ui ?? 100)
            start("covers:" + artFixtures)
            const card = cardIn(data.place), from = lifted(card)
            const asked = findChild(card, "artImage"), below = tc.shell.topPage
            press(data.place)
            verify(mover().flying && mover().toPage)
            oneCover(card, "at the start")
            near(rect(moving()), from, "it starts where the card is")
            // The picture of the card, decoded already.
            compare([moving().picture, moving().icon, moving().appId], [card.picture, card.icon, card.itemId])
            compare(findChild(moving(), "artImage").sourceSize, asked.sourceSize)
            compare(moving().pictureReady, card.artItem.pictureReady)
            compare(page().opacity, 0, "the words come later")
            const cover = header().cover, to = rect(cover)
            verify(to.width > 0 && Math.abs(to.x - tc.shell.marginX) < 0.5, "the page does not slide")
            flight(0.5)
            near(rect(moving()), between(from, to, 0.5), "half way")
            oneCover(card, "half way")
            land()
            nothingHidden(card, "on the page")
            verify(cover.visible)
            near(rect(cover), to, "it ends where the page's cover is")
            tryVerify(() => findChild(page(), "detailPrimary")?.activeFocus ?? false, 2000)

            settled()
            const gone = leave(5)
            compare(tc.shell.topPage, below)
            verify(mover().flying && !mover().toPage, "and back")
            oneCover(card, "at the start of the way back")
            near(rect(moving()), to, "from the page's cover")
            verify(gone.opacity > 0.99, "its words are whole at the start: " + gone.opacity)      // the clock runs, in hours
            lifted(card)
            flight(0.5)
            near(rect(moving()), between(to, rect(card.artItem), 0.5), "half way back")
            near(rect(card.artItem), from, "the card is where it was")
            flight(0)
            nothingHidden(card, "back on the card")
            verify(card.focused, "the focus is on the card")
        }

        // With its own clock: the words come in the second half, and it all ends by itself.
        function test_the_words_come_in_the_second_half() {
            start()
            Theme.motionFactor = 1.0
            mover().flightMs = Theme.glideMs
            const card = takeOff("games")
            let early = true
            while (mover().flying && mover().phase < 0.7) {     // easeGlide: 0.7 of the way in the first quarter of the time
                early = early && page().opacity === 0
                waitForRendering(tc.shell, 100)
            }
            verify(early, "nothing of the page in the first half")
            tryVerify(() => !mover().flying, 3000)
            nothingHidden(card, "landed")
        }

        // ---- turning round ----

        function test_back_turns_round_without_a_jump() {
            start()
            const card = takeOff("games")
            flight(0.4)
            const now = rect(moving())
            keyClick(Qt.Key_Escape)
            compare(tc.shell.currentPage, "games")
            verify(mover().flying && !mover().toPage)
            verify(Math.abs(mover().phase - 0.4) < 0.01, "and no step back: " + mover().phase)
            near(rect(moving()), now, "from where it is")
            oneCover(card, "turned round")
            // And opened again on the way back: a new page, the same cover.
            flight(0.2)
            const again = rect(moving())
            press("games")
            verify(mover().flying && mover().toPage)
            compare(mover().page, page())
            near(rect(moving()), again, "from where it is, again")
            compare(page().opacity, 0)
            land()
            nothingHidden(card, "landed")
        }
        function test_a_turn_before_the_first_frame() {
            start()
            const card = cardIn("games")
            lifted(card)
            tc.shell.openPage("appDetail", { id: card.itemId })     // both in one turn: no frame between them
            verify(mover().flying)
            tc.shell.closePage()
            compare(tc.shell.currentPage, "games")
            nothingHidden(card, "nothing had moved")
            verify(card.focused)
        }
        function test_back_twice() {
            start()
            const card = takeOff("games")
            flight(0.5)
            keyClick(Qt.Key_Escape)
            verify(mover().flying)
            keyClick(Qt.Key_Escape)
            verify(!tc.shell.pageOpen)
            nothingHidden(null, "at Home")
        }
        function test_another_card_on_the_way_back() {
            start()
            const first = takeOff("games")
            land()
            keyClick(Qt.Key_Escape)
            verify(mover().flying)
            keyClick(Qt.Key_Right)
            const second = find("gamesGrid").currentItem
            verify(second !== first)
            press("games")
            verify(mover().flying && mover().toPage)
            compare(mover().card, second)
            verify(!first.away && second.away)
            land()
            nothingHidden(second, "landed")
            verify(!first.away)
        }

        // The first card stands at the screen's edge and is still shrinking from its lift, which reaches past the edge.
        function test_a_quick_back_at_the_screens_edge_data() {
            return [{ tag: "games" }, { tag: "home" }]
        }
        function test_a_quick_back_at_the_screens_edge(data) {
            DeviceSettings.overscan = 0
            start()
            const card = cardIn(data.tag)
            lifted(card)
            slowly(() => press(data.tag))
            flight(0.3)
            verify(rect(card.artItem).x < -1, "the lift reaches past the edge")
            const now = rect(moving()), gone = leave()
            verify(mover().flying && !mover().toPage, "it turns round")
            near(rect(moving()), now, "from where it is")
            flight(0)
            nothingHidden(card, "back on the card")
            compare(gone.opacity, 0)
        }
        // The cover cannot go back: a page it had not reached leaves without its words and its cover; one that stood whole fades.
        function test_a_quick_back_that_cannot_fly_data() {
            return [{ tag: "early", phase: 0.3, shows: 0 }, { tag: "late", phase: 0.8, shows: 0 }, { tag: "waiting for the page's picture", phase: 1, shows: 1 }]
        }
        function test_a_quick_back_that_cannot_fly(data) {
            start("manygames")
            const card = takeOff("games"), grid = find("gamesGrid")
            header().cover.imageStatus = Image.Loading
            header().cover.loading = true
            flight(data.phase)
            verify(mover().flying)
            grid.contentY += grid.cellHeight / 2
            const gone = leave()
            nothingHidden(card, "a fade")
            compare(gone.opacity, data.shows)
        }

        // ---- where there is no card to go to ----

        function test_the_card_has_gone_data() {
            return [{ tag: "removed" }, { tag: "removed on the way back", late: true }]
        }
        function test_the_card_has_gone(data) {
            start()
            const card = takeOff("games"), id = card.itemId
            land()
            if (data.late) {
                keyClick(Qt.Key_Escape)
                verify(mover().flying)
                flight(0.5)
            }
            Library.mockRemoveItem(id)
            tryVerify(() => !Library.items.some(i => i.id === id))
            if (!data.late)
                keyClick(Qt.Key_Escape)
            tryVerify(() => !mover().flying, 2000, "a fade")
            nothingHidden(null, "the grid")
            tryVerify(() => find("gamesGrid").activeFocus && find("gamesGrid").currentItem !== null && find("gamesGrid").currentItem.focused)
        }
        // The list changed under the page: the cover goes to the card's new place.
        function test_the_card_has_moved() {
            start("manygames")
            cardIn("games")
            keyClick(Qt.Key_Right)
            const grid = find("gamesGrid"), card = grid.currentItem
            lifted(card)
            const before = rect(card.artItem), first = grid.ids[0]
            press("games")
            land()
            Library.mockRemoveItem(first)
            tryVerify(() => grid.ids.indexOf(card.itemId) === 0)
            keyClick(Qt.Key_Escape)
            verify(mover().flying)
            compare(mover().card, card)
            flight(0.001)
            const at = rect(moving())
            verify(at.x < before.x - card.width / 2, "to its new place: " + at.x + ", was " + before.x)
            flight(0)
            nothingHidden(card, "landed")
            verify(card.focused)
        }
        // The card is there and has the focus, but its view cuts it.
        function test_a_card_that_is_not_whole_fades() {
            start("manygames")
            const card = takeOff("games"), grid = find("gamesGrid")
            land()
            settled()
            grid.contentY += grid.cellHeight / 2
            keyClick(Qt.Key_Escape)
            compare(tc.shell.currentPage, "games")
            nothingHidden(card, "a fade")
            verify(card.focused)
        }
        function test_a_place_without_a_card_fades_data() {
            return [{ tag: "Home's Details" }, { tag: "a page that no card asked for", other: true }]
        }
        function test_a_place_without_a_card_fades(data) {
            start()
            if (data.other)
                cardIn("games")
            if (data.other)
                tc.shell.openPage("appDetail", { appId: "org.example.Chess" })
            else
                tc.shell.openDetails()
            compare(tc.shell.currentPage, "appDetail")
            nothingHidden(null, "a fade")
            tc.shell.closePage()
            nothingHidden(null, "and back")
        }
        // Scrolled down, the page's cover is not on the screen; "Large" UI has none at all.
        function test_no_cover_on_the_page_fades() {
            start()
            const card = takeOff("games")
            land()
            settled()
            for (let i = 0; i < 4 && page().atRest; ++i)
                keyClick(Qt.Key_Down)
            verify(!page().atRest)
            tryCompare(header().cover, "opacity", 0)
            keyClick(Qt.Key_Escape)
            nothingHidden(card, "back")
            settled()
            Display.setUiScale(200)
            lifted(card)
            press("games")
            verify(!header().coverShown)
            nothingHidden(card, "no cover")
        }
        function test_reduced_motion_cuts() {
            DeviceSettings.reducedMotion = true
            start()
            const card = cardIn("games")
            press("games")
            compare(tc.shell.currentPage, "appDetail")
            nothingHidden(card, "a cut")
            compare(tc.shell.slots[1].settled, true)
            keyClick(Qt.Key_Escape)
            nothingHidden(card, "and back")
        }

        // ---- what ends a flight ----

        function test_an_interruption_ends_it_data() {
            const rows = []
            for (const what of ["play", "hub", "hold", "power card", "who", "saver", "closing", "profile", "language", "theme", "motion", "page", "app"])
                for (const back of [false, true])
                    if (!back || what !== "play")
                        rows.push({ tag: what + (back ? ", on the way back" : ""), what: what, back: back })
            return rows
        }
        function test_an_interruption_ends_it(data) {
            start()
            const card = takeOff("games", "flatpak:org.example.Puzzle")
            let gone = null
            if (data.back) {
                land()
                settled()
                gone = leave()
            }
            flight(0.5)
            verify(mover().flying)
            switch (data.what) {
            case "play":
                verify(findChild(page(), "detailPrimary").activeFocus, "Play has the focus from the start")
                compare(page().primaryKind, "play")
                keyClick(Qt.Key_Return)
                tryVerify(() => tc.shell.launching, 2000, "and plays")
                break
            case "hub": keyClick(Qt.Key_HomePage); keyRelease(Qt.Key_HomePage); break
            case "hold": guideIsDown = true; keyPress(Qt.Key_HomePage); verify(find("guideHold").active); break
            case "power card":
                guideIsDown = true
                keyPress(Qt.Key_HomePage)
                tryVerify(() => find("powerCard").shown, 5000, "the hold opens it")
                keyRelease(Qt.Key_HomePage)
                guideIsDown = false
                break
            case "who": find("whosPlaying").shown = true; break
            case "saver": IdleClock.enter("saver"); verify(IdleClock.covered); break
            case "closing": tc.shell.closeState = { instance: "x", appId: "", title: "", picture: "", pixelArt: false, stuck: false, killing: false, own: false }; break
            case "profile": Profiles.lock(); tryCompare(Profiles, "activeProfile", ""); break
            case "language": DeviceSettings.language = "tr"; break
            case "theme": DeviceSettings.theme = "daylight"; break
            case "motion": DeviceSettings.reducedMotion = true; break
            case "page": tc.shell.openPage("settings", {}); break
            case "app": tc.shell.addApp(createTemporaryObject(appComponent, host), "p2"); break
            }
            tryVerify(() => !mover().flying, 2000, "it ends")
            nothingHidden(data.what === "profile" ? null : card, data.what)
            if (gone && data.what !== "profile")        // a sign-out drops the pages at once
                compare(gone.opacity, 0, "the page that leaves does not show again")
        }
        // Another page opens while the words come in: they stay as they are while the page fades out, and are whole when it is back.
        function test_a_page_covered_on_the_way() {
            start()
            takeOff("games")
            flight(0.7)
            mover().reveal = 0.4
            const covered = page()
            slowly(() => tc.shell.openPage("settings", {}))
            verify(!mover().flying)
            compare(covered.opacity, 0.4)
            tc.shell.closePage()
            compare(tc.shell.topPage, covered)
            compare(covered.opacity, 1)
            verify(!covered.coverHeader.coverAway)
        }
        // The focused card's name, over the hint bar: not over the page that leaves.
        function test_the_name_line_is_back_at_the_landing() {
            start()
            const card = cardIn("games"), name = find("focusedName")
            tryVerify(() => name.visible)
            press("games")
            verify(mover().flying && !name.visible)
            land()
            settled()
            keyClick(Qt.Key_Escape)
            verify(mover().flying && card.focused)
            verify(!name.visible, "not while the cover flies")
            flight(0)
            verify(name.visible)
            compare(name.fullName, card.fullName)
        }
        // A dialog leaves the pages in sight: the cover lands under it, and the dialog keeps the focus.
        function test_a_dialog_does_not_end_it_data() {
            return [{ tag: "way in" }, { tag: "way back", back: true }]
        }
        function test_a_dialog_does_not_end_it(data) {
            start()
            const card = takeOff("games", "flatpak:org.example.Puzzle"), dialog = find("uninstallConfirm")
            if (data.back) {
                land()
                settled()
                keyClick(Qt.Key_Escape)
            }
            flight(0.5)
            dialog.open("org.example.Puzzle", "Block Puzzle")
            verify(dialog.shown && dialog.activeFocus)
            verify(mover().flying)
            if (data.back)
                flight(0)
            else
                land()
            nothingHidden(card, "under the dialog")
            verify(dialog.activeFocus)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !dialog.shown)
            verify(data.back ? card.focused : findChild(page(), "detailPrimary").activeFocus, "the focus is back in its place")
        }
        Component {
            id: appComponent
            Rectangle { width: 100; height: 100; focus: true }
        }

        // The header moves while the cover is on its way: it is met where it is then.
        function test_the_header_moves_meanwhile() {
            start()
            takeOff("games")
            flight(0.5)
            const before = rect(header().cover)
            Display.setUiScale(125)
            tryVerify(() => Math.abs(rect(header().cover).width - before.width) > 1 || Math.abs(rect(header().cover).y - before.y) > 1, 2000, "the header has moved")
            flight(0.999)
            const now = rect(header().cover)
            verify(Math.abs(rect(moving()).width - now.width) < 1 && Math.abs(rect(moving()).y - now.y) < 1, "met there")
            land()
        }
        // The page's own picture is larger than a small card's: the moving cover stays until it is there, and follows the page.
        function test_it_waits_for_the_pages_picture() {
            start("covers:" + artFixtures)
            takeOff("home")
            const cover = header().cover
            cover.imageStatus = Image.Loading
            verify(cover.pending && !cover.ready)
            flight(1)
            verify(mover().flying && mover().held)
            oneCover(null, "waiting")
            page().coverHeader.cover.parent.y -= 40
            near(rect(moving()), rect(cover), "it stays on the page's cover")
            cover.imageStatus = Image.Ready
            verify(!mover().flying)
            verify(cover.visible)
        }
        // "Larger UI" while it moves or waits: the page has no cover any more.
        function test_the_page_loses_its_cover_data() {
            return [{ tag: "on the way", phase: 0.5 }, { tag: "waiting", phase: 1 }]
        }
        function test_the_page_loses_its_cover(data) {
            start()
            const card = takeOff("games"), cover = header().cover
            cover.imageStatus = Image.Loading
            cover.loading = true
            flight(data.phase)
            verify(mover().flying)
            Display.setUiScale(200)
            tryVerify(() => !header().coverShown)
            tryVerify(() => !mover().flying, 2000, "it ends")
            nothingHidden(card, "no cover")
        }
        // A small card grows on its way; its corners do not grow with it.
        function test_the_corners_do_not_grow() {
            start("covers:" + artFixtures)
            const card = takeOff("home"), cover = header().cover
            const drawn = () => moving().radius * rect(moving()).width / moving().width
            verify(cover.width > 1.1 * card.artItem.width, "a small card")
            verify(Math.abs(drawn() - card.artRadius * Theme.focusScale) < 0.2, "the card's at the start: " + drawn())
            let last = drawn()
            for (const phase of [0.25, 0.5, 0.75, 0.999]) {
                flight(phase)
                verify(drawn() < last + 0.2, phase + ": " + drawn() + " after " + last)
                last = drawn()
            }
            verify(Math.abs(last - cover.radius) < 0.2, "the page's at the end: " + last)
        }
        // No new blur while it moves: Home's background is blurred for the page when the page stands.
        function test_no_blur_begins_on_the_way() {
            start()
            const backdrop = find("backdrop")
            takeOff("home")
            verify(!backdrop.blurred)
            tryCompare(tc.shell.slots[0], "settled", true)      // the page stands before the cover does
            tryVerify(() => page().artwork.presence === 1 || !page().artwork.has)
            verify(mover().flying && !backdrop.blurred && page().moving && !findChild(page().ground, "pageArtCopy"))
            land()
            tryVerify(() => backdrop.blurred && !page().moving)
        }

        // Games has its blurred background under the game page too: it stays, all the way there and back.
        function test_the_blur_behind_games_stays_data() {
            return [{ tag: "back" }, { tag: "turned round", turned: true }]
        }
        function test_the_blur_behind_games_stays(data) {
            start()
            cardIn("games")
            const backdrop = find("backdrop"), changes = createTemporaryObject(spyComponent, host, { target: backdrop, signalName: "blurredChanged" })
            verify(backdrop.blurred)
            press("games")
            flight(0.5)
            if (!data.turned) {
                land()
                settled()
            }
            keyClick(Qt.Key_Escape)
            verify(mover().flying && !mover().toPage && backdrop.blurred)
            flight(0)
            settled()
            verify(backdrop.blurred)
            compare(changes.count, 0)
        }
        // The cover brought the game page in once: when a page over it closes, the blur stays too.
        function test_the_blur_stays_when_a_page_over_it_closes() {
            start()
            takeOff("home")
            land()
            settled()
            const backdrop = find("backdrop")
            verify(backdrop.blurred)
            tc.shell.openPage("settings", {})
            settled()
            const changes = createTemporaryObject(spyComponent, host, { target: backdrop, signalName: "blurredChanged" })
            tc.shell.closePage()
            compare(tc.shell.currentPage, "appDetail")
            settled()
            compare(changes.count, 0)
        }
        Component { id: spyComponent; SignalSpy {} }

        // ---- pictures ----

        function test_zz_screenshots_data() {
            const rows = []
            for (const theme of ["dreamglass", "daylight"])
                for (const h of [1080, 720])
                    for (const place of ["games", "home"])
                        rows.push({ tag: place + "-" + theme + "-" + h, place: place, theme: theme, h: h })
            for (const [shape, title] of [["square", "Game Sixteen"], ["wide", "Counter Strike"]])
                rows.push({ tag: "games-" + shape, place: "games", theme: "dreamglass", h: 1080, title: title })
            return rows
        }
        function test_zz_screenshots(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            host.width = data.h * 16 / 9
            host.height = data.h
            DeviceSettings.theme = data.theme
            Theme.motionFactor = 1.0
            start("covers:" + artFixtures)
            mover().flightMs = Theme.glideMs
            let card = cardIn(data.place)
            if (data.title) {
                const grid = find("gamesGrid")
                grid.currentIndex = grid.ids.indexOf(Library.items.find(i => i.title === data.title).id)
                card = grid.currentItem
            }
            lifted(card)
            const shot = name => grabImage(tc.shell).save(shotsDir + "/cover-move-" + data.tag + "-" + name + ".png")
            // The clock runs, as the pages fade with it; `mover().clock.pause()` holds the cover while the picture is taken.
            // The fades go on, so the picture is of the cover's place, not of the exact mix.
            for (const way of ["there", "back"]) {
                if (way === "there") {
                    press(data.place)
                } else {
                    tryVerify(() => page().activeFocus)
                    keyClick(Qt.Key_Escape)
                }
                verify(mover().flying)
                mover().clock.pause()
                shot(way + "-1-start")
                mover().clock.resume()
                tryVerify(() => way === "there" ? mover().phase > 0.4 : mover().phase < 0.6, 3000)
                mover().clock.pause()
                shot(way + "-2-middle")
                mover().clock.resume()
                tryVerify(() => !mover().flying, tc.decodeMs)
                settled()
                shot(way + "-3-end")
            }
        }
    }
}
