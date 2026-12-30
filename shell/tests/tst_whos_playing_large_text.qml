import QtQuick
import QtTest
import RuyaShell
import "Discs.js" as Discs

// "Who's playing?" at large text (RUY-2506, 04 §5.21): everything is on screen, or reached by moving, at every UI
// size, 720p and 1080p, both screen edges, English and Turkish. Its own file: it changes the UI size and the edge.
Item {
    id: host
    width: 1920
    height: 1080

    readonly property string dualSense: "bluetooth-054c-0ce6-3f2a9c41d0b7"
    readonly property string xbox: "usb-045e-0b12-8e01c2d4a9f3"
    readonly property string longName: "Büyükanne Hatice"
    readonly property string extra: "usb-2dc8-3106-0a1b2c3d4e5f"

    Component {
        id: shellComponent
        // No anchors: each case gives the size (a 720p Shell is 1280 x 720).
        Shell { version: "test"; focus: true }
    }

    Component {
        id: appComponent
        Item {
            property string appId: "org.example.Racer"
            Keys.onPressed: event => { event.accepted = true }
            Keys.onReleased: event => { event.accepted = true }
        }
    }

    SignalSpy { id: launchedSpy; target: Session; signalName: "launchFinished" }
    // A name in words, as a toast or a title has it.
    Component {
        id: namedComponent
        NamedText {
            property int size: 20
            property int wrap: Text.NoWrap
            property int lines: 1
            subject: "Wwwwwwwwww Wwwwwwwwww Wwwwwwwwww"
            words: subject + " could not join"
            font.pixelSize: size
            wrapMode: wrap
            maximumLineCount: lines
        }
    }

    SignalSpy { id: createdSpy; target: Profiles; signalName: "createFinished" }

    TestCase {
        id: tc
        name: "WhosPlayingLargeText"
        when: windowShown

        property Shell shell: null

        function find(name) { return findChild(tc.shell, name) }
        function prompt() { return find("whosPlaying") }

        function init() {
            failOnWarning(/Binding loop/)
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.language = "en"
            DeviceSettings.overscan = 0.05
            Display.mockReset()
            Session.mockReset()
            Profiles.resetMockForTests("seeded")
            Profiles.mockSetAvailable(true)
            Input.mockFail(false)
            Input.mockFailJoin("")
            Input.mockSeatHoldMs(60000)
            Input.mockResetDevices()
            launchedSpy.clear()
        }

        function cleanup() {
            DeviceSettings.language = "en"
            DeviceSettings.overscan = 0.05
            Display.mockReset()
            tryCompare(Theme, "uiScale", 1)
            Input.mockResetDevices()
        }

        // The Xbox pad signs Player One (p1, PIN 1234) in at `data` (w, h, text, edge, lang); Ada (p2) has a long name.
        // `data.more`: that many more profiles.
        function start(data) {
            DeviceSettings.language = data.lang
            DeviceSettings.overscan = data.edge
            Display.setUiScale(data.text)
            tryCompare(Theme, "uiScale", data.text / 100)
            Profiles.mockSetName("p2", host.longName)
            for (let i = 0; i < (data.more ?? 0); ++i) {
                createdSpy.clear()
                Profiles.createProfile("p1", "1234", { name: "New " + i, role: "standard", avatar: "" }, "")
                tryCompare(createdSpy, "count", 1)
            }
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(shellComponent, host, { width: data.w, height: data.h })
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3 + (data.more ?? 0))
            tryVerify(() => find("profileList").activeFocus, 2000, "the picker has the focus")
            tryVerify(() => Input.devices.length === 3, 2000)
            Input.mockPadButton(host.xbox, "dpad_left")
            Profiles.switchTo("p1", "1234")
            tryCompare(Profiles, "activeProfile", "p1")
            tryVerify(() => Input.players.length === 1 && Input.players[0].device_id === host.xbox, 2000)
            tryVerify(() => find("homePlay").activeFocus, 2000)
        }

        function ask() {
            Input.mockPadButton(host.dualSense, "south")
            tryVerify(() => prompt().shown && prompt().pad === host.dualSense, 2000)
            tryVerify(() => Input.mockNavigator() === host.dualSense, 2000)
            tryCompare(prompt(), "opacity", 1)
        }

        // Left or Right to the card `index` (bounded: a press that does not move fails the assert).
        function goTo(index) {
            const list = find("whosPlayingCards")
            for (let i = 0; i < list.count && list.currentIndex !== index; ++i)
                keyClick(list.currentIndex > index ? Qt.Key_Left : Qt.Key_Right)
            compare(list.currentIndex, index)
        }

        // Where `item` is drawn, scales included, in the Shell.
        function rectOf(item) {
            const a = item.mapToItem(tc.shell, 0, 0)
            const b = item.mapToItem(tc.shell, item.width, item.height)
            return { x: a.x, y: a.y, right: b.x, bottom: b.y }
        }
        // "" when `item` lies inside the safe area and above the hint band, else what is wrong.
        function outside(item) {
            const r = rectOf(item)
            const left = tc.shell.marginX - 0.5
            const top = tc.shell.marginY - 0.5
            const right = tc.shell.width - tc.shell.marginX + 0.5
            const bottom = Theme.bandBottom(tc.shell.height, tc.shell.u) + 0.5
            if (r.x >= left && r.y >= top && r.right <= right && r.bottom <= bottom)
                return ""
            return item.objectName + " " + JSON.stringify(r) + " not in " + JSON.stringify({ x: left, y: top, right: right, bottom: bottom })
        }
        function shown(item) { compare(outside(item), "", "on screen") }
        function whole(name) {
            const item = find(name)
            verify(item.visible && item.opacity === 1, name + " is drawn")
            shown(item)
            if (item.truncated !== undefined)
                verify(!item.truncated, name + " is cut: " + item.text)
        }

        // The focused card's disc, name and badge, after the row has scrolled to it.
        function cardShown(index) {
            const list = find("whosPlayingCards")
            tryCompare(list, "currentIndex", index)
            const card = () => list.currentItem
            const disc = () => findChild(card(), "profileCardDisc")
            const name = () => findChild(card(), "profileCardName")
            // The row scrolls with the highlight, which takes its time over several cards.
            tryVerify(() => outside(disc()) === "" && outside(name()) === "", 5000, outside(disc()) + outside(name()))
            const badge = findChild(card(), "profileCardPlayer")
            if (badge.visible)
                shown(badge)
            tryVerify(() => card().opacity === 1, 5000, "the focused card is not dimmed")
        }

        function test_everything_is_on_screen_data() {
            const rows = []
            for (const size of [[1920, 1080, "1080"], [1280, 720, "720"]]) {
                for (const text of [100, 125, 150, 200]) {
                    for (const edge of [0.05, 0.1]) {
                        for (const lang of ["en", "tr"])
                            rows.push({ tag: size[2] + "-" + text + "-edge" + Math.round(edge * 100) + "-" + lang,
                                        w: size[0], h: size[1], text: text, edge: edge, lang: lang })
                    }
                }
            }
            return rows
        }

        function test_everything_is_on_screen(data) {
            start(data)
            ask()
            const list = find("whosPlayingCards")
            tryVerify(() => list.activeFocus, 2000)
            whole("whosPlayingPadLine")
            whole("whosPlayingTitle")
            goTo(0)
            for (let i = 0; i < list.count; ++i) {
                cardShown(i)
                const detail = find("whosPlayingDetail")
                shown(detail)
                verify(!detail.truncated, "the detail line is cut: " + detail.text)
                keyClick(Qt.Key_Down)
                const notNow = find("whosPlayingNotNow")
                verify(notNow.activeFocus, "Down from card " + i)
                whole("whosPlayingNotNow")
                keyClick(Qt.Key_Up)
                verify(list.activeFocus && list.currentIndex === i, "Up to the same card")
                if (i < list.count - 1)
                    keyClick(Qt.Key_Right)
            }

            // Join or Switch, on the long name (p2, the second card).
            goTo(1)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("whosPlayingJoin").activeFocus, 2000)
            compare(prompt().step, "confirm")
            confirmShown()
            whole("whosPlayingJoin")
            whole("whosPlayingSwitch")
            keyClick(Qt.Key_Escape)
            tryVerify(() => list.activeFocus && list.currentIndex === 1, 2000)

            // Move (p1 plays on the Xbox pad), then its PIN.
            keyClick(Qt.Key_Left)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("whosPlayingMoveCancel").activeFocus, 2000)
            compare(prompt().step, "move")
            confirmShown()
            whole("whosPlayingMoveCancel")
            whole("whosPlayingMove")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            const pinPad = find("whosPlayingPin")
            tryVerify(() => pinPad.shown && findChild(pinPad, "pinKeys").activeFocus, 2000)
            compare(prompt().step, "pin")
            for (const name of ["pinPadLine", "pinTitle", "pinDots", "pinKeys"]) {
                const item = findChild(pinPad, name)
                tryVerify(() => item.visible, 2000, name)          // the pad fades in
                tryVerify(() => outside(item) === "", 2000, outside(item))
            }
            verify(!findChild(pinPad, "pinTitle").truncated, findChild(pinPad, "pinTitle").text)
        }

        // The card (scaled where it must be), its disc, title and detail: all inside, nothing cut.
        function confirmShown() {
            const panel = find("whosPlayingConfirmPanel")
            waitForRendering(tc.shell)                  // the card's column lays its parts out, then it is scaled
            tryVerify(() => outside(panel) === "", 2000, outside(panel))
            shown(find("whosPlayingConfirmAvatar"))
            for (const name of ["whosPlayingConfirmTitle", "whosPlayingConfirmDetail"]) {
                const text = find(name)
                verify(!text.truncated, name + " is cut: " + text.text)
                const r = rectOf(text)
                // A title's box is its room, wider than its words: its words are what is drawn.
                const scale = (r.right - r.x) / text.width
                const left = r.x + (text.horizontalAlignment === Text.AlignHCenter ? (text.width - text.contentWidth) / 2 : 0) * scale
                const right = left + text.contentWidth * scale
                verify(left >= tc.shell.marginX - 0.5 && right <= tc.shell.width - tc.shell.marginX + 0.5,
                       name + " leaves the safe area: " + left + " " + right)
                verify(r.y >= tc.shell.marginY - 0.5 && r.bottom <= Theme.bandBottom(tc.shell.height, tc.shell.u) + 0.5,
                       name + " " + JSON.stringify(r))
            }
        }

        // A long controller name gives way in the pad line; the words around it stay whole, inside the safe area.
        function test_a_long_controller_name_gives_way_data() {
            return [{ tag: "720", w: 1280, h: 720 }, { tag: "1080", w: 1920, h: 1080 }]
        }

        function test_a_long_controller_name_gives_way(data) {
            start({ lang: "tr", w: data.w, h: data.h, text: 200, edge: 0.1 })
            const name = "WWWWWWWWW WWWWWWWWWW WWWWWWWWW"
            compare(name.length, 30)
            Input.mockAddDevice({ id: host.extra, name: name, family: "generic" })
            tryVerify(() => prompt().shown && prompt().pad === host.extra, 2000)
            tryCompare(prompt(), "opacity", 1)
            const line = find("whosPlayingPadLine")
            const text = findChild(line, "whosPlayingPadText")
            tryVerify(() => text.text.indexOf("…") > 0, 2000, "the name is cut: " + text.text)
            verify(text.text.startsWith("WWW"), text.text)
            verify(text.text.endsWith("… oynamak istiyor"), "the sentence is whole: " + text.text)
            verify(!text.truncated, text.text)
            shown(line)
        }

        // With more cards than fit, the list is a whole number of cards and the card beyond either end shows at least
        // half its disc inside the safe area, wherever the focus is.
        function test_more_cards_are_seen_to_be_there_data() {
            const rows = []
            for (const [more, edge, lit] of [[0, 0.05, 4], [0, 0.1, 2], [1, 0.05, 3], [2, 0.05, 3], [1, 0.1, 2], [2, 0.1, 2]])
                rows.push({ tag: (4 + more) + "-entries-edge" + Math.round(edge * 100), more: more, edge: edge, lit: lit,
                            lang: "en", w: 1280, h: 720, text: 200 })
            return rows
        }

        // How much of `card`'s disc is drawn inside the safe area, in parts of the disc. A ListView draws nothing of a
        // card beyond its box and its display margins.
        function discSeen(card) {
            const list = find("whosPlayingCards")
            const box = rectOf(list)
            const r = rectOf(findChild(card, "profileCardDisc"))
            const from = Math.max(tc.shell.marginX, box.x - list.displayMarginBeginning)
            const to = Math.min(tc.shell.width - tc.shell.marginX, box.right + list.displayMarginEnd)
            return (Math.min(r.right, to) - Math.max(r.x, from)) / (r.right - r.x)
        }

        // `lit` whole cards, and at least half a disc drawn of the card beyond each end that has one. The focused card
        // is scaled: its neighbours' places are not moved by that.
        function rowShows(list, lit) {
            if (list.moving)
                return false
            const whole = []
            for (let j = 0; j < list.count; ++j) {
                const card = list.itemAtIndex(j)
                if (card !== null && card.opacity === 1)
                    whole.push(j)
            }
            if (whole.length !== lit)
                return false
            const before = whole[0] - 1
            const after = whole[whole.length - 1] + 1
            return (before < 0 || (list.itemAtIndex(before) !== null && discSeen(list.itemAtIndex(before)) >= 0.49))
                && (after >= list.count || (list.itemAtIndex(after) !== null && discSeen(list.itemAtIndex(after)) >= 0.49))
        }

        function rowRight(list, lit) {
            tryVerify(() => rowShows(list, lit), 5000,
                      "focus " + list.currentIndex + ": " + lit + " whole cards and half a disc beyond each end")
        }

        function test_more_cards_are_seen_to_be_there(data) {
            start(data)
            ask()
            const list = find("whosPlayingCards")
            tryVerify(() => list.activeFocus, 2000)
            compare(list.count, 4 + data.more)
            const order = []
            for (let i = 0; i < list.count; ++i)
                order.push(i)
            for (let i = list.count - 2; i >= 0; --i)
                order.push(i)
            for (const i of order) {
                goTo(i)
                cardShown(i)
                rowRight(list, data.lit)
            }
            verify(Math.abs(2 * list.x + list.width - list.parent.width) < 1, "the list is centred")
        }

        // NamedText after a change of one of its own layout properties is what a new one with those is.
        function test_a_named_text_fits_again_data() {
            return [{ tag: "font", was: { size: 20 }, is: { size: 44 } },
                    { tag: "wrap", was: { wrap: Text.Wrap, lines: 2, size: 44 }, is: { wrap: Text.NoWrap, lines: 2, size: 44 } },
                    { tag: "lines", was: { wrap: Text.Wrap, lines: 2, size: 44 }, is: { wrap: Text.Wrap, lines: 1, size: 44 } },
                    { tag: "width", was: { size: 44, width: 800 }, is: { size: 44, width: 500 } }]
        }

        function test_a_named_text_fits_again(data) {
            const made = props => createTemporaryObject(namedComponent, host, Object.assign({ width: 600 }, props))
            const live = made(data.was)
            const before = live.text
            for (const key in data.is)
                live[key] = data.is[key]
            const fresh = made(data.is)
            compare(live.text, fresh.text, "was " + before)
            verify(live.text !== before, "the change changes what fits: " + live.text)
            verify(!live.truncated && live.text.endsWith("could not join"), live.text)
        }

        // The UI size changes with the confirm step, or a toast with a name, on screen.
        function test_the_ui_size_changes_with_a_title_up() {
            const name = "Wwwwwwwwww Wwwwwwwwww Wwwwwwwwww"
            Profiles.mockSetName("p1", name)
            start({ lang: "tr", w: 1280, h: 720, text: 100, edge: 0.05 })
            Profiles.mockSetName("p2", name)
            ask()
            tryVerify(() => find("whosPlayingCards").activeFocus, 2000)
            goTo(1)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("whosPlayingJoin").activeFocus, 2000)
            for (const size of [125, 150, 200, 100]) {
                Display.setUiScale(size)
                tryCompare(Theme, "uiScale", size / 100)
                questionWhole(find("whosPlayingConfirmTitle").maximumLineCount === 2)
            }
        }

        function test_the_ui_size_changes_with_a_toast_up() {
            start({ lang: "en", w: 1280, h: 720, text: 100, edge: 0.05 })
            Notifications.showNamed(NamedToasts.couldNotJoin, "Wwwwwwwwww Wwwwwwwwww Wwwwwwwwww", "error")
            tryVerify(() => find("toastText") !== null, 2000)
            const toast = find("toastText")
            for (const size of [150, 200, 100]) {
                Display.setUiScale(size)
                tryCompare(Theme, "uiScale", size / 100)
                tryVerify(() => !toast.truncated && toast.text.endsWith("could not join"), 2000, size + ": " + toast.text)
            }
        }

        // Keys pressed faster than the row scrolls: the card with the focus ends up whole.
        function test_fast_left_and_right() {
            start({ lang: "en", w: 1280, h: 720, text: 200, edge: 0.05, more: 2 })
            ask()
            const list = find("whosPlayingCards")
            tryVerify(() => list.activeFocus, 2000)
            for (let i = 0; i < 9; ++i)
                keyClick(Qt.Key_Right)
            compare(list.currentIndex, list.count - 1)
            cardShown(list.count - 1)
            for (let i = 0; i < 9; ++i)
                keyClick(Qt.Key_Left)
            compare(list.currentIndex, 0)
            for (let i = 0; i < 3; ++i)
                keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Left)
            cardShown(2)
        }

        // A person removed while the row is scrolled: the focus stays on its card, whole and on screen, and a row that
        // fits now is centred.
        function test_a_person_removed_while_the_row_is_scrolled_data() {
            return [{ tag: "6-to-5", more: 2 }, { tag: "5-to-4", more: 1 }]
        }

        function test_a_person_removed_while_the_row_is_scrolled(data) {
            start({ lang: "en", w: 1280, h: 720, text: 200, edge: 0.05, more: data.more })
            ask()
            const list = find("whosPlayingCards")
            tryVerify(() => list.activeFocus, 2000)
            goTo(list.count - 1)
            cardShown(list.count - 1)
            const gone = Profiles.profiles.find(p => p.name === "New 0").id
            Profiles.deleteProfile("p1", "1234", gone)
            tryCompare(list, "count", 3 + data.more)
            verify(list.activeFocus)
            compare(list.currentItem.person.kind, "guest")
            cardShown(list.count - 1)
            tryVerify(() => Math.abs(2 * list.x + list.width - list.parent.width) < 1, 2000, "centred")
            if (data.more === 1) {
                tryVerify(() => Math.abs(list.width - list.contentWidth) < 1, 2000, list.width + " " + list.contentWidth)
                for (let j = 0; j < list.count; ++j)
                    shown(list.itemAtIndex(j))
            }
        }

        // Two pads of one long name: the second keeps its number when the name gives way.
        function test_a_long_controller_name_keeps_its_number() {
            start({ lang: "tr", w: 1280, h: 720, text: 200, edge: 0.1 })
            const name = "WWWWWWWWW WWWWWWWWWW WWWWWWWWW"
            const second = "usb-2dc8-3106-99887766aabb"
            Input.mockAddDevice({ id: host.extra, name: name, family: "generic" })
            tryVerify(() => prompt().shown && prompt().pad === host.extra, 2000)
            tryCompare(prompt(), "opacity", 1)
            tryVerify(() => Input.mockNavigator() === host.extra, 2000)
            Input.mockAddDevice({ id: second, name: name, family: "generic" })
            tryVerify(() => Input.devices.length === 5, 2000)
            keyClick(Qt.Key_Escape)
            tryVerify(() => prompt().shown && prompt().pad === second, 2000, "the second pad asks next")
            const text = findChild(find("whosPlayingPadLine"), "whosPlayingPadText")
            tryVerify(() => text.text.endsWith("… 2 oynamak istiyor"), 2000, text.text)
            verify(!text.truncated, text.text)
            shown(find("whosPlayingPadLine"))
        }

        // The confirm step's title with a name at the limit: the name gives way, never the question.
        function test_the_confirm_titles_name_gives_way_data() {
            const rows = []
            for (const text of [100, 200]) {
                for (const edge of [0.05, 0.1]) {
                    for (const lang of ["en", "tr"])
                        rows.push({ tag: text + "-edge" + Math.round(edge * 100) + "-" + lang,
                                    w: 1280, h: 720, text: text, edge: edge, lang: lang })
                }
            }
            return rows
        }

        function questionWhole(compact) {
            const title = find("whosPlayingConfirmTitle")
            const after = title.words.slice(title.words.indexOf(title.subject) + title.subject.length)
            verify(after.length > 0 && after.endsWith("?"), title.words)
            tryVerify(() => !title.truncated && title.text.endsWith(after), 2000, "the question is whole: " + title.text)
            verify(title.text.indexOf("Wwww") >= 0 && title.text.indexOf("…") >= 0, "the name gave way: " + title.text)
            verify(title.lineCount <= (compact ? 2 : 1), title.lineCount)
            confirmShown()
        }

        function test_the_confirm_titles_name_gives_way(data) {
            const name = "Wwwwwwwwww Wwwwwwwwww Wwwwwwwwww"
            compare(name.length, 32)
            Profiles.mockSetName("p1", name)
            start(data)
            Profiles.mockSetName("p2", name)
            ask()
            const list = find("whosPlayingCards")
            tryVerify(() => list.activeFocus, 2000)
            goTo(1)                                     // free: Join or Switch
            keyClick(Qt.Key_Return)
            tryVerify(() => find("whosPlayingJoin").activeFocus, 2000)
            questionWhole(data.text === 200)
            keyClick(Qt.Key_Escape)
            tryVerify(() => list.activeFocus, 2000)
            goTo(0)                                     // plays on the Xbox pad: Move
            keyClick(Qt.Key_Return)
            tryVerify(() => find("whosPlayingMoveCancel").activeFocus, 2000)
            questionWhole(data.text === 200)
        }

        // The numbers of 04 §5.21: what gives way, and when.
        function test_what_gives_way_data() {
            return [{ tag: "100", text: 100, edge: 0.05, tight: false, shared: false, disc: 200, compact: false },
                    { tag: "100-edge10", text: 100, edge: 0.1, tight: false, shared: false, disc: 200, compact: false },
                    { tag: "125", text: 125, edge: 0.05, tight: true, shared: false, disc: 200, compact: false },
                    { tag: "150", text: 150, edge: 0.05, tight: true, shared: false, disc: 200, compact: true },
                    { tag: "150-edge10", text: 150, edge: 0.1, tight: true, shared: false, disc: 148, compact: true },
                    { tag: "200", text: 200, edge: 0.05, tight: true, shared: true, disc: 148, compact: true },
                    { tag: "200-edge10", text: 200, edge: 0.1, tight: true, shared: true, disc: 94, compact: true }]
        }

        function test_what_gives_way(data) {
            start({ lang: "en", w: 1280, h: 720, text: data.text, edge: data.edge })
            ask()
            const list = find("whosPlayingCards")
            tryVerify(() => list.activeFocus, 2000)
            compare(prompt().tight, data.tight)
            compare(prompt().sharedLine, data.shared)
            compare(prompt().disc, data.disc)
            tryVerify(() => Math.abs(findChild(list.currentItem, "profileCardDisc").width - data.disc * tc.shell.u) < 0.5)
            fuzzyCompare(find("whosPlayingTitle").font.pixelSize, (data.tight ? Theme.typeTitle : Theme.typeDisplay) * tc.shell.u, 1)
            const notNow = find("whosPlayingNotNow")
            const detail = find("whosPlayingDetail")
            compare(notNow.opacity, data.shared ? 0 : 1, "Not now while a card has the focus")
            keyClick(Qt.Key_Down)
            verify(notNow.activeFocus)
            compare(notNow.opacity, 1)
            if (data.shared) {
                const n = rectOf(notNow)
                const d = rectOf(detail)
                fuzzyCompare((n.y + n.bottom) / 2, (d.y + d.bottom) / 2, 1.5 * tc.shell.u, "in the detail line's place")
                compare(detail.text, "")
            }
            keyClick(Qt.Key_Up)
            goTo(1)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("whosPlayingJoin").activeFocus, 2000)
            compare(find("whosPlayingConfirmAvatar").width,
                    (data.compact ? Theme.statusAvatarSize : 120) * tc.shell.u)
            compare(find("whosPlayingConfirmTitle").maximumLineCount, data.compact ? 2 : 1)
        }

        // A card that is not whole in the row is dimmed (the scroll cue), and whole again once reached.
        function test_a_card_that_is_cut_is_dimmed() {
            start({ lang: "en", w: 1280, h: 720, text: 200, edge: 0.1 })
            ask()
            const list = find("whosPlayingCards")
            tryVerify(() => list.activeFocus, 2000)
            goTo(0)
            const last = list.count - 1
            tryVerify(() => list.itemAtIndex(last) !== null && list.itemAtIndex(last).opacity === Theme.peekOpacity, 2000,
                      "the Guest card is cut")
            compare(list.itemAtIndex(0).opacity, 1)
            for (let i = 0; i < last; ++i)
                keyClick(Qt.Key_Right)
            // The row follows the focus at once (at 400 px/s these three cards took over two seconds).
            tryVerify(() => list.itemAtIndex(last).opacity === 1, 1000, "the focused card is whole")
            tryVerify(() => list.itemAtIndex(0) !== null && list.itemAtIndex(0).opacity === Theme.peekOpacity, 5000,
                      "and the first is cut now")
        }

        // Over a game the Paused pill is not drawn beside a tight column.
        function test_the_paused_pill_beside_a_tight_column_data() {
            return [{ tag: "100", text: 100, pill: true }, { tag: "200", text: 200, pill: false }]
        }

        function test_the_paused_pill_beside_a_tight_column(data) {
            start({ lang: "en", w: 1920, h: 1080, text: data.text, edge: 0.05 })
            Input.mockPadButton(host.xbox, "south")
            tryCompare(launchedSpy, "count", 1, 3000)
            const app = createTemporaryObject(appComponent, host)
            tc.shell.addApp(app, "p1")
            tryVerify(() => app.activeFocus, 2000)
            ask()
            compare(find("whosPlayingPausedPill").visible, data.pill)
        }

        // After a sleep (no Not now): the column ends at the detail line, and it is on screen.
        function test_after_a_sleep_data() {
            return [{ tag: "200", text: 200, edge: 0.05, disc: 150 }, { tag: "200-edge10", text: 200, edge: 0.1, disc: 96 }]
        }

        function test_after_a_sleep(data) {
            start({ lang: "tr", w: 1280, h: 720, text: data.text, edge: data.edge })
            Input.mockRemoveDevice(host.xbox)
            tryVerify(() => Input.players.length === 1 && Input.players[0].held === true, 2000, "seat 1 is held")
            prompt().wake()
            tryVerify(() => prompt().shown && prompt().wakeMode, 2000)
            tryCompare(prompt(), "opacity", 1)
            compare(prompt().sharedLine, false)
            compare(prompt().disc, data.disc)
            const list = find("whosPlayingCards")
            tryVerify(() => list.activeFocus, 2000)
            whole("whosPlayingPadLine")
            whole("whosPlayingTitle")
            cardShown(0)
            shown(find("whosPlayingDetail"))
            verify(!find("whosPlayingDetail").truncated)
            keyClick(Qt.Key_Right)
            cardShown(1)
            shown(find("whosPlayingDetail"))
            verify(!find("whosPlayingDetail").truncated)
        }

        // ---- screenshots --------------------------------------------------------------------------------------

        function shoot(name) {
            wait(600)
            Discs.settle(tc, tc.shell, name)
            grabImage(tc.shell).save(shotsDir + "/" + name + ".png")
        }

        function test_zz_screenshots_data() {
            const rows = []
            for (const lang of ["en", "tr"]) {
                rows.push({ tag: lang + "-1080-200", lang: lang, w: 1920, h: 1080, text: 200, edge: 0.05 })
                rows.push({ tag: lang + "-720-200", lang: lang, w: 1280, h: 720, text: 200, edge: 0.05 })
                rows.push({ tag: lang + "-720-200-edge10", lang: lang, w: 1280, h: 720, text: 200, edge: 0.1 })
                rows.push({ tag: lang + "-1080-150", lang: lang, w: 1920, h: 1080, text: 150, edge: 0.05 })
                rows.push({ tag: lang + "-1080-125", lang: lang, w: 1920, h: 1080, text: 125, edge: 0.05 })
            }
            return rows
        }

        // Five and six entries at 200 % on 720p, and the confirm title with a name at the limit.
        function test_zz_screenshots_more_data() {
            return [{ tag: "5-entries", more: 1, lang: "en", edge: 0.05 }, { tag: "6-entries", more: 2, lang: "en", edge: 0.05 },
                    { tag: "6-entries-edge10", more: 2, lang: "tr", edge: 0.1 }]
        }

        function test_zz_screenshots_more(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start({ lang: data.lang, w: 1280, h: 720, text: 200, edge: data.edge, more: data.more })
            ask()
            const list = find("whosPlayingCards")
            tryVerify(() => list.activeFocus, 2000)
            goTo(1)
            shoot("whos-large-" + data.tag + "-start")
            goTo(list.count - 2)
            shoot("whos-large-" + data.tag + "-middle")
            goTo(list.count - 1)
            shoot("whos-large-" + data.tag + "-end")
        }

        function test_zz_screenshots_long_title_data() {
            return [{ tag: "tr-200-edge10", lang: "tr", text: 200, edge: 0.1 }, { tag: "en-100", lang: "en", text: 100, edge: 0.05 }]
        }

        function test_zz_screenshots_long_title(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const name = "Wwwwwwwwww Wwwwwwwwww Wwwwwwwwww"
            Profiles.mockSetName("p1", name)
            start({ lang: data.lang, w: 1280, h: 720, text: data.text, edge: data.edge })
            Profiles.mockSetName("p2", "Büyükanne Hatice Yılmazoğlu Kaya")
            ask()
            goTo(1)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("whosPlayingJoin").activeFocus, 2000)
            shoot("whos-large-title-" + data.tag + "-join")
            keyClick(Qt.Key_Escape)
            goTo(0)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("whosPlayingMoveCancel").activeFocus, 2000)
            shoot("whos-large-title-" + data.tag + "-move")
        }

        function test_zz_screenshots(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start(data)
            ask()
            const list = find("whosPlayingCards")
            tryVerify(() => list.activeFocus, 2000)
            const tag = "whos-large-" + data.tag
            shoot(tag + "-pick")
            keyClick(Qt.Key_Down)
            shoot(tag + "-notnow")
            keyClick(Qt.Key_Up)
            goTo(list.count - 1)
            shoot(tag + "-guest")
            goTo(1)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("whosPlayingJoin").activeFocus, 2000)
            shoot(tag + "-join")
            keyClick(Qt.Key_Escape)
            tryVerify(() => list.activeFocus, 2000)
            keyClick(Qt.Key_Left)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("whosPlayingMoveCancel").activeFocus, 2000)
            shoot(tag + "-move")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            const pinPad = find("whosPlayingPin")
            tryVerify(() => pinPad.shown && findChild(pinPad, "pinKeys").activeFocus, 2000)
            shoot(tag + "-pin")
        }
    }
}
