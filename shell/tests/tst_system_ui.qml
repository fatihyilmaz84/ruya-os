import QtQuick
import QtTest
import RuyaShell

// System UI: toasts and the volume OSD. Neither may ever take focus; the volume keys work
// in every state. Driven with controller/media keys only. Signs in as "Ada" (p2, no PIN),
// except where a test needs the PIN pad (Player One, PIN 1234).
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    TestCase {
        id: tc
        name: "SystemUi"
        when: windowShown

        property Shell shell: null

        function find(name) { return findChild(tc.shell, name) }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            Audio.setVolume(50)
            if (Audio.muted)
                Audio.toggleMute()
            tryCompare(Audio, "volume", 50)
            tryCompare(Audio, "muted", false)
            tc.shell = createTemporaryObject(shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            tryVerify(() => find("profileList").activeFocus, 2000, "picker has focus on start")
        }

        function cleanup() {
            host.width = 1280
            host.height = 720
            Display.setUiScale(0)
            DeviceSettings.theme = "dreamglass"
            Notifications.durationMs = Theme.toastMs
            Notifications.front = ""
            DeviceSettings.reducedMotion = false
            DeviceSettings.language = "en"
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
            NotificationCentre.mockReset()
            Profiles.resetMockForTests("seeded")
            tryCompare(NotificationCentre, "dontInterruptGames", true)
        }

        // activeFocus is false everywhere when the OS deactivates the test window (another
        // window grabbing focus during a long test). The item's own `focus` flag still shows
        // that the shell kept focus where it belongs, so fall back to it only in that case.
        function hasFocus(item) {
            return item.activeFocus || (!host.Window.window.active && item.focus)
        }

        function signInAsAda() {
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(Profiles, "activeProfile", "p2")
            tryVerify(() => find("homePlay").activeFocus, 2000, "Play takes focus after sign-in")
        }

        function test_toast_never_steals_focus() {
            keyClick(Qt.Key_Return)                    // Player One has a PIN: the pad opens
            tryVerify(() => find("pinPad").shown)
            tryVerify(() => find("pinKeys").activeFocus)
            const before = host.Window.activeFocusItem
            verify(before)

            Notifications.show("Controller connected", "info")
            tryCompare(Notifications.model, "count", 1)
            tryVerify(() => find("toastList").count === 1)
            compare(host.Window.activeFocusItem, before)

            Notifications.show("Update ready", "success", "!")
            Notifications.show("Low battery", "warning")
            Notifications.show("Disk error", "error")
            compare(host.Window.activeFocusItem, before)
            verify(find("pinKeys").activeFocus)
            keyClick(Qt.Key_Right)                     // the pad still gets the keys
            compare(find("pinKeys").currentIndex, 1)
        }

        function test_toast_queue() {
            signInAsAda()
            Notifications.durationMs = 400
            const base = Notifications.shownCount      // cumulative across tests
            for (let i = 1; i <= 5; ++i)
                Notifications.show("Toast " + i, "info")
            compare(Notifications.model.count, 3, "at most 3 visible")
            compare(Notifications.pendingCount, 2)
            verify(find("toastList").count <= 3)

            tryCompare(Notifications, "shownCount", base + 5, 5000, "all five are shown eventually")
            verify(Notifications.model.count <= 3)
            tryCompare(Notifications.model, "count", 0, 5000, "and each goes away by itself")
            compare(Notifications.pendingCount, 0)
            verify(tc.hasFocus(find("homePlay")))
        }

        function test_toast_kind_falls_back_to_info() {
            Notifications.show("Hello", "bogus")
            compare(Notifications.model.get(0).kind, "info")
        }

        // The card of the toast at `index` in the list.
        function toastItem(index) {
            const list = find("toastList")
            tryVerify(() => list.itemAtIndex(index) !== null)
            return list.itemAtIndex(index)
        }
        function child(item, name) { return findChild(item, name) }

        function test_toast_title_detail_plain_text() {
            const lng = "Wireless Controller of the Very Long Name Number 12345 <b>x</b>"
            compare(lng.length >= 60, true)
            Notifications.show(lng, "info", "", "", lng)
            const long3 = lng + " " + lng + " " + lng
            Notifications.showSticky("k", lng, "warning", "", long3, lng, "A")
            tryCompare(Notifications.model, "count", 2)
            for (const i of [0, 1]) {
                const t = toastItem(i)
                for (const n of ["toastText", "toastDetail"]) {
                    const label = child(t, n)
                    compare(label.textFormat, Text.PlainText)
                    // A warning's detail wraps to three lines before it is cut (04 section 5); everything else is one line.
                    const wraps = i === 1 && n === "toastDetail"
                    compare(label.maximumLineCount, wraps ? 3 : 1)
                    compare(label.elide, Text.ElideRight)
                    verify(label.truncated, n + " is cut")
                    compare(label.lineCount, wraps ? 3 : 1)
                    compare(label.text, wraps ? long3 : lng)
                }
            }
            const sticky = toastItem(1)
            verify(child(sticky, "toastFooter").visible)
            const footer = child(sticky, "toastFooterText")
            compare(footer.textFormat, Text.PlainText)
            compare(footer.maximumLineCount, 1)
            compare(footer.elide, Text.ElideRight)
            verify(!child(toastItem(0), "toastFooter").visible)
            const layer = find("toastLayer")
            compare(toastItem(0).height, 112 * layer.u)
            compare(toastItem(0).width, 600 * layer.u)
            Notifications.show("No detail", "info")
            Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.dismiss(Notifications.model.get(0).toastId)
            tryCompare(Notifications.model, "count", 1)
            // The card left in the model is the new one: its delegate, not one that is still leaving.
            tryVerify(() => find("toastList").count === 1 && toastItem(0).toastId === Notifications.model.get(0).toastId)
            compare(Notifications.model.get(0).text, "No detail")
            compare(toastItem(0).height, 112 * layer.u)
            verify(!child(toastItem(0), "toastDetail").visible)
        }

        function test_toast_default_glyph_per_kind() {
            const want = { info: "info", success: "check_circle", warning: "warning", error: "error" }
            for (const kind of Object.keys(want))
                Notifications.show(kind, kind)
            Notifications.durationMs = 60000
            tryCompare(Notifications.model, "count", 3)
            compare(child(toastItem(0), "toastIcon").name, "info")
            compare(child(toastItem(1), "toastIcon").name, "check_circle")
            compare(child(toastItem(2), "toastIcon").name, "warning")
            Notifications.dismiss(Notifications.model.get(0).toastId)
            tryCompare(Notifications.model, "count", 3)
            tryVerify(() => child(toastItem(2), "toastIcon").name === "error")
            Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.show("pad", "success", "", "pad_xbox_series")
            tryVerify(() => Notifications.model.count === 3)
            tryVerify(() => child(toastItem(2), "toastIcon").name === "pad_xbox_series", 2000, "a device icon wins")
            verify(child(toastItem(2), "toastBadge").width > 0)
        }

        // A toast about a person (04 §5.19, RUY-2368): their disc is the badge, the status a small glyph over its edge.
        // `person` is what Notifications.show takes; p2 is Ada (red), who has no picture until a row gives her one.
        function test_toast_person_data() {
            const fox = ProfileLooks.avatar("fox").picture
            const teal = ProfileLooks.color("teal").value
            const red = ProfileLooks.color("red").value
            const rows = [
                { tag: "a person in the list", person: () => Profiles.profiles[1], avatar: "fox", fill: red, picture: fox },
                { tag: "a person with their letter", person: () => Profiles.profiles[1], fill: red, letter: "A" },
                { tag: "an avatar nobody knows", person: () => Profiles.profiles[1], avatar: "unicorn", fill: red, letter: "A" },
                { tag: "a person who is not in the list any more", person: () => ({ id: "p9", tint: teal, picture: fox }),
                  fill: teal, letter: "A" },
                { tag: "a look without an id", person: () => ({ tint: teal, picture: fox }), fill: teal, picture: fox },
                { tag: "a guest", person: () => ({ guest: true }), fill: Theme.guestGrey, guest: true }
            ]
            const compact = rows.map(r => Object.assign({}, r, { tag: r.tag + ", compact", compact: true }))
            return rows.concat(compact)
        }
        function test_toast_person(data) {
            signInAsAda()
            Notifications.durationMs = 60000
            Profiles.mockSetAvatar("p2", data.avatar ?? "")
            tryVerify(() => Profiles.profiles[1].avatar === (data.avatar ?? ""))
            if (data.compact) {
                NotificationCentre.setDontInterruptGames(false)
                tryCompare(NotificationCentre, "dontInterruptGames", false)
                Notifications.front = "app"
            }
            Notifications.show("Ada could not join", "error", "", "", "", { subject: "Ada", person: data.person() })
            tryCompare(Notifications.model, "count", 1)
            const u = find("toastLayer").u
            const t = toastItem(0)
            tryVerify(() => t.started && t.opacity === 1 && t.x === 0)
            const badge = child(t, "toastBadge")
            const person = child(t, "toastPerson")
            const mark = child(t, "toastMark")
            const icon = child(t, "toastIcon")
            const size = (data.compact ? 48 : 64) * u

            compare(badge.width, size)
            compare(badge.color.a, 0, "no status fill under the disc")
            verify(person.visible)
            compare(person.width, size)
            compare(person.guest, data.guest === true)
            fuzzyCompare(person.color, Qt.color(data.fill), 0)
            compare(person.picture.toString(), data.picture ?? "")
            const picture = findChild(person, "personPicture")
            const letter = findChild(person, "personInitial")
            const glyph = findChild(person, "personGlyph")
            compare(letter.visible, data.letter !== undefined)
            compare(glyph.visible, data.guest === true)
            if (data.letter !== undefined)
                compare(letter.text, data.letter)
            if (data.picture !== undefined)
                tryCompare(picture, "status", Image.Ready)

            // The status: a dot of the card's colour, 8 u out over the disc's bottom right edge.
            compare(mark.width, (data.compact ? 24 : 32) * u)
            fuzzyCompare(mark.color, Theme.toastBackground, 0)
            compare(mark.x + mark.width, size + 8 * u)
            compare(mark.y + mark.height, size + 8 * u)
            compare(icon.size, data.compact ? 24 : 32)
            compare(icon.name, "error")
            fuzzyCompare(icon.color, Theme.toastError, 0)
            compare(badge.Accessible.name, "Error")
        }

        // Every other toast has its badge as before: the kind's fill under a glyph in the middle, no disc, and its
        // status spoken.
        function test_toast_of_nobody_keeps_its_badge_data() {
            return [{ tag: "info", said: "Information" }, { tag: "success", said: "Success" },
                    { tag: "warning", said: "Warning" }, { tag: "error", said: "Error" }]
        }
        function test_toast_of_nobody_keeps_its_badge(data) {
            Notifications.durationMs = 60000
            Notifications.show("Title", data.tag)
            tryCompare(Notifications.model, "count", 1)
            const u = find("toastLayer").u
            const t = toastItem(0)
            const badge = child(t, "toastBadge")
            const mark = child(t, "toastMark")
            verify(!child(t, "toastPerson").visible)
            fuzzyCompare(badge.color, Theme.toastBadgeFill(data.tag), 0)
            compare(mark.width, badge.width)
            compare(mark.x, 0)
            compare(mark.y, 0)
            compare(mark.color.a, 0)
            compare(child(t, "toastIcon").size, Theme.iconM)
            compare(badge.Accessible.name, data.said)
        }

        // The person stays with their toast when it goes back to wait and shows again, and the card follows the record:
        // a new avatar at once, the letter once they are deleted.
        function test_toast_person_follows_the_record() {
            signInAsAda()
            Notifications.durationMs = 60000
            NotificationCentre.setDontInterruptGames(true)
            Notifications.show("Sam could not join", "error", "", "", "", { subject: "Sam", person: Profiles.profiles[2] })
            tryCompare(Notifications.model, "count", 1)
            Notifications.front = "app"                      // not for a game in front: it waits
            tryCompare(Notifications.model, "count", 0)
            Notifications.front = ""
            tryCompare(Notifications.model, "count", 1)
            tryVerify(() => find("toastList").count === 1)
            const person = () => child(toastItem(0), "toastPerson")
            tryVerify(() => person() !== null && person().visible, 2000, "still about Sam")
            compare(person().picture.toString(), "")
            Profiles.mockSetAvatar("p3", "fox")
            tryVerify(() => person().picture.toString() === ProfileLooks.avatar("fox").picture, 2000)
            Profiles.deleteProfile("p1", "1234", "p3")
            tryVerify(() => Profiles.profiles.length === 2)
            compare(person().picture.toString(), "")
            verify(findChild(person(), "personInitial").visible)
        }

        // The visible items under `item` that lie as a thin band along the bottom edge of `card`: a timer line,
        // whatever it is called.
        function bottomBands(card, item) {
            let found = []
            for (const c of item.children) {
                if (!c.visible)
                    continue
                if (c.width > 0 && c.height > 0 && c.height <= card.height / 10
                        && c.mapToItem(card, 0, c.height).y >= card.height - 1)
                    found.push(c)
                found = found.concat(bottomBands(card, c))
            }
            return found
        }

        // Every full card is the flat one of 04 section 5 (RUY-2370): 112 u with or without a detail, the text
        // centred; a wrapped detail and a footer add to it. No sheen, no timer line, and the times are as before.
        function test_toast_card_data() {
            const long3 = "The drive that holds this game was taken out while it was starting, so put it back in and wait "
                          + "until it is listed again before you press Play once more."
            const rows = []
            for (const kind of ["info", "success", "warning", "error"]) {
                rows.push({ tag: kind + ", title only", kind: kind, detail: "" })
                rows.push({ tag: kind + ", with a detail", kind: kind, detail: "Try again." })
            }
            return rows.concat([
                { tag: "warning, wrapped detail", kind: "warning", detail: long3, wraps: true },
                { tag: "error, wrapped detail", kind: "error", detail: long3, wraps: true },
                { tag: "sticky, title only", kind: "info", detail: "", sticky: true },
                { tag: "sticky, with a detail", kind: "info", detail: "Try again.", sticky: true },
                { tag: "sticky, with a footer", kind: "warning", detail: "", sticky: true, footer: "Press any button to wait" }
            ])
        }
        function test_toast_card(data) {
            Notifications.durationMs = 60000
            if (data.sticky)
                Notifications.showSticky("s", "Title", data.kind, "", data.detail, data.footer ?? "",
                                         data.footer ? "accept" : "")
            else
                Notifications.show("Title", data.kind, "", "", data.detail)
            tryCompare(Notifications.model, "count", 1)
            const u = find("toastLayer").u
            const t = toastItem(0)
            tryVerify(() => t.started && t.opacity === 1 && t.x === 0)
            const title = child(t, "toastTitle")
            const detail = child(t, "toastDetail")
            const footer = child(t, "toastFooter")

            compare(detail.visible, data.detail !== "")
            if (data.wraps) {
                verify(detail.lineCount > 1, "the detail wraps: " + detail.lineCount)
                fuzzyCompare(t.height, 112 * u + detail.contentHeight * (detail.lineCount - 1) / detail.lineCount, 0.01)
            } else if (data.footer) {
                verify(footer.visible)
                fuzzyCompare(t.height, footer.y + footer.height + Theme.spaceS * u, 0.01)
                verify(t.height > 112 * u, "the footer adds its line")
            } else {
                compare(t.height, 112 * u)
            }
            // The text and the badge stand in the middle of the card (of its 112 u, above a footer).
            const middle = data.footer ? 56 * u : t.height / 2
            const top = title.mapToItem(t, 0, 0).y
            const bottom = detail.visible ? detail.mapToItem(t, 0, detail.height).y
                                          : title.mapToItem(t, 0, title.height).y
            fuzzyCompare((top + bottom) / 2, middle, 1)
            const badge = child(t, "toastBadge")
            fuzzyCompare(badge.y + badge.height / 2, middle, 1)

            const surface = child(t, "toastCard"), rim = child(t, "toastRim")
            verify(Qt.colorEqual(surface.color, Theme.toastBackground), "a flat fill")
            compare(child(t, "glassSheen"), null, "no sheen")
            verify(rim.visible, "the lit rim")
            compare([rim.width, rim.height, rim.radius], [t.width, t.height, surface.radius])
            compare(child(t, "toastTimer"), null, "no timer line")
            compare(bottomBands(t, t).length, 0, "nothing runs along the bottom edge")

            compare(t.lifeMs, (data.wraps ? 2 : 1) * Notifications.durationMs, "the time it stays is as before")
        }

        // A card that is not sticky leaves after the toast time, a sticky one stays.
        function test_only_a_sticky_toast_stays() {
            Notifications.durationMs = 500
            const since = Date.now()
            Notifications.show("Timed", "info")
            Notifications.showSticky("s", "Sticky", "info")
            tryCompare(Notifications.model, "count", 2)
            tryCompare(Notifications.model, "count", 1, 5000)
            verify(Date.now() - since >= 450, "not before its time: " + (Date.now() - since))
            compare(Notifications.model.get(0).text, "Sticky")
            wait(2 * Notifications.durationMs)          // it would have gone twice over
            compare(Notifications.model.count, 1)
            Notifications.remove("s")
        }

        // The compact look, with "Don't interrupt games" off: then warnings and errors show over an app
        // (with it on, the default, only critical items do: tst_notifications, RUY-413).
        function test_toast_compact_when_app_in_front() {
            const layer = find("toastLayer")
            const list = find("toastList")
            NotificationCentre.setDontInterruptGames(false)
            tryCompare(NotificationCentre, "dontInterruptGames", false)
            Notifications.show("Info toast", "info")
            Notifications.show("Warn toast", "warning", "", "", "with a detail")
            compare(list.width, 600 * layer.u)
            Notifications.front = "app"
            tryCompare(Notifications.model, "count", 1, 2000, "only the warning stays")
            compare(Notifications.pendingCount, 1)
            compare(list.width, 480 * layer.u)
            const t = toastItem(0)
            compare(t.height, 80 * layer.u)
            compare(child(t, "toastBadge").width, 48 * layer.u)
            verify(!child(t, "toastDetail").visible, "title only")
            compare(find("toastOverflow").visible, false, "no chip over an app")
            Notifications.front = ""
            compare(list.width, 600 * layer.u)
            tryCompare(Notifications.model, "count", 2)
            tc.cleanup()
            NotificationCentre.setDontInterruptGames(false)
            tryCompare(NotificationCentre, "dontInterruptGames", false)
            Notifications.showSticky("s", "Sticky", "warning", "", "detail", "Press any button to wait", "A")
            Notifications.front = "app"
            tryCompare(Notifications.model, "count", 1)
            tryVerify(() => child(toastItem(0), "toastFooter").visible, 2000, "a sticky toast keeps its footer over an app")
            compare(child(toastItem(0), "toastDetail").visible, false)
            Notifications.front = ""
        }

        function test_toast_turkish_restart_notice_is_whole_over_an_app() {
            DeviceSettings.language = "tr"
            Update.mockAnnounceRestart(Math.floor(Date.now() / 1000) + 120)
            Notifications.front = "app"
            tryCompare(Notifications.model, "count", 1)
            const t = toastItem(0)
            tryVerify(() => child(t, "toastFooter").visible)
            compare(child(t, "toastText").text, "2 dakikada yeniden başlıyor")
            verify(!child(t, "toastText").truncated, "the title is not cut")
            verify(!child(t, "toastFooterText").truncated, "the footer is not cut")
            compare(child(t, "toastFooter").x, t.pad, "the footer spans the card")
            Update.mockAnnounceRestart(0)
            Notifications.front = ""
        }

        function test_toast_overflow_chip() {
            const chip = find("toastOverflow")
            verify(!chip.visible)
            for (let i = 1; i <= 5; ++i)
                Notifications.show("Toast " + i, "info")
            compare(Notifications.pendingCount, 2)
            verify(chip.visible)
            compare(find("toastOverflowText").text, "2 more in Notifications")
            Notifications.dismiss(Notifications.model.get(0).toastId)
            compare(find("toastOverflowText").text, "1 more in Notifications")
            Notifications.dismiss(Notifications.model.get(0).toastId)
            verify(!chip.visible, "hidden at 0")
        }

        function test_volume_keys() {
            signInAsAda()
            const osd = find("volumeOsd")
            verify(!osd.shown)

            keyClick(Qt.Key_VolumeUp)
            tryCompare(Audio, "volume", 55)
            tryCompare(osd, "shown", true)
            verify(find("homePlay").activeFocus, "focus does not move")

            keyClick(Qt.Key_VolumeDown)
            tryCompare(Audio, "volume", 50)

            keyClick(Qt.Key_VolumeMute)
            tryCompare(Audio, "muted", true)
            keyClick(Qt.Key_VolumeMute)
            tryCompare(Audio, "muted", false)

            tryCompare(osd, "shown", false, 4000, "the OSD hides by itself")
            verify(tc.hasFocus(find("homePlay")))
        }

        function test_volume_keys_in_modal() {
            keyClick(Qt.Key_Return)                    // PIN pad
            tryVerify(() => find("pinPad").shown)
            tryVerify(() => find("pinKeys").activeFocus)
            keyClick(Qt.Key_VolumeDown)
            tryCompare(Audio, "volume", 45)
            verify(find("pinKeys").activeFocus, "the PIN pad keeps focus")

            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !find("pinPad").shown)
            tryVerify(() => find("profileList").activeFocus)
            signInAsAda()

            keyClick(Qt.Key_HomePage)                  // the Guide overlay is modal too
            tryVerify(() => find("systemActions").activeFocus)
            keyClick(Qt.Key_VolumeUp)
            tryCompare(Audio, "volume", 50)
            verify(find("systemActions").activeFocus, "the overlay keeps focus")
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("homePlay").activeFocus)
        }

        function test_volume_clamps() {
            signInAsAda()
            Audio.setVolume(98)
            tryCompare(Audio, "volume", 98)
            keyClick(Qt.Key_VolumeUp)
            keyClick(Qt.Key_VolumeUp)
            tryCompare(Audio, "volume", 100)
            tryCompare(find("volumeOsd"), "shown", true)

            Audio.setVolume(3)
            tryCompare(Audio, "volume", 3)
            keyClick(Qt.Key_VolumeDown)
            keyClick(Qt.Key_VolumeDown)
            tryCompare(Audio, "volume", 0)
            Audio.setVolume(250)
            tryCompare(Audio, "volume", 100)
            Audio.setVolume(-5)
            tryCompare(Audio, "volume", 0)
        }

        // One set of toast shots: the stack with the chip, a compact error over an app, and the sticky
        // restart notice (its footer and A glyph) in front and over an app.
        // True when the list shows exactly `titles`, in order: every delegate at rest (opacity 1, x 0, y in
        // its place), none of a removed toast left behind, and the title text on screen.
        function listSettled(titles) {
            const list = find("toastList")
            const delegates = list.contentItem.children.filter(c => c.toastId !== undefined)
            if (list.count !== titles.length || delegates.length !== titles.length)
                return false
            let y = 0
            for (let i = 0; i < titles.length; ++i) {
                const t = list.itemAtIndex(i)
                if (!t || t.opacity !== 1 || t.x !== 0 || Math.abs(t.y - y) > 1)
                    return false
                if (findChild(t, "toastText").text !== titles[i])
                    return false
                y += t.height + list.spacing
            }
            return true
        }

        function toastStack(texts) {
            Notifications.durationMs = 60000
            Notifications.show(texts[0], "success", "", "pad_dualsense", texts[1])
            Notifications.show(texts[2], "info", "", "", texts[3])
            Notifications.show(texts[4], "warning", "", "pad_xbox_series", texts[5])
            Notifications.show(texts[6], "info")
            keyClick(Qt.Key_VolumeUp)
            tryCompare(Audio, "volume", 55)
            tryVerify(() => listSettled([texts[0], texts[2], texts[4]]), 5000, "the three toasts are at rest")
            tryVerify(() => find("toastOverflow").visible && find("volumeOsd").shown, 5000, "the chip and the OSD are up")
        }

        function toastRest(suffix, texts) {
            tc.clearToasts()
            tryVerify(() => listSettled([]), 5000, "the stack is gone")
            NotificationCentre.setDontInterruptGames(false)       // the compact error: the rule with it off
            tryCompare(NotificationCentre, "dontInterruptGames", false)
            Notifications.show(texts[7], "error", "", "", texts[8])
            Notifications.front = "app"
            tryVerify(() => listSettled([texts[7]]) && find("toastList").width === 480 * find("toastLayer").u, 5000, "the compact error is at rest")
            grabImage(tc.shell).save(shotsDir + "/14b-toast-over-app" + suffix + ".png")
            tc.clearToasts()
            Notifications.front = ""
            NotificationCentre.setDontInterruptGames(true)
            tryCompare(NotificationCentre, "dontInterruptGames", true)
            tryVerify(() => listSettled([]), 5000, "the error is gone")
            Update.mockAnnounceRestart(Math.floor(Date.now() / 1000) + 120)
            tryVerify(() => Notifications.model.count === 1 && Notifications.model.get(0).key === "update-restart")
            const restart = Notifications.model.get(0).text
            tryVerify(() => listSettled([restart]) && find("toastList").width === 600 * find("toastLayer").u, 5000, "the restart notice is at rest")
            grabImage(tc.shell).save(shotsDir + "/14c-toast-restart-notice" + suffix + ".png")
            Notifications.front = "app"
            tryVerify(() => listSettled([restart]) && find("toastList").width === 480 * find("toastLayer").u, 5000, "the compact restart notice is at rest")
            grabImage(tc.shell).save(shotsDir + "/14d-toast-restart-notice-over-app" + suffix + ".png")
            Notifications.front = ""
            Update.mockAnnounceRestart(0)
            tc.clearToasts()
        }

        function clearToasts() {
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }

        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            signInAsAda()
            const texts = ["DualSense connected", "Battery 62% · Bluetooth", "Update ready", "Restart to finish",
                           "Controller battery low", "Xbox controller · 12%", "Fourth toast", "Crashy could not start", "Try again."]
            toastStack(texts)
            grabImage(tc.shell).save(shotsDir + "/14-toast-and-osd.png")
            toastRest("", texts)
        }

        function test_zz_screenshots_performance() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            signInAsAda()
            const quality = DeviceSettings.effectsQuality
            DeviceSettings.effectsQuality = "performance"
            const texts = ["DualSense connected", "Battery 62% · Bluetooth", "Update ready", "Restart to finish",
                           "Controller battery low", "Xbox controller · 12%", "Fourth toast", "Crashy could not start", "Try again."]
            toastStack(texts)
            grabImage(tc.shell).save(shotsDir + "/14-toast-and-osd-performance.png")
            toastRest("-performance", texts)
            DeviceSettings.effectsQuality = quality
        }

        // RUY-2370, against the boards `Toasts` and `Home` (docs/design/profile-look): a card with no detail, one
        // with a line of detail and one whose detail wraps (not at 200 %, where two cards and no chip fit).
        function test_zz_screenshots_cards_data() {
            const rows = []
            for (const lang of ["en", "tr"]) {
                rows.push({ tag: lang + "-720", lang: lang, height: 720, size: 0, theme: "dreamglass" })
                rows.push({ tag: lang + "-1080", lang: lang, height: 1080, size: 0, theme: "dreamglass" })
                rows.push({ tag: lang + "-1080-200", lang: lang, height: 1080, size: 200, theme: "dreamglass" })
            }
            rows.push({ tag: "daylight-en-1080", lang: "en", height: 1080, size: 0, theme: "daylight" })
            return rows
        }
        function test_zz_screenshots_cards(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            host.width = data.height * 16 / 9
            host.height = data.height
            DeviceSettings.theme = data.theme
            DeviceSettings.language = data.lang
            Display.setUiScale(data.size)
            signInAsAda()
            const en = data.lang === "en"
            Notifications.durationMs = 60000
            Notifications.show(en ? "Display settings reset" : "Ekran ayarları sıfırlandı", "success")
            Notifications.show(en ? "Could not close Crashy" : "Crashy kapatılamadı", "error", "", "",
                               en ? "Try again." : "Yeniden deneyin.")
            if (data.size !== 200)
                Notifications.show(en ? "Crashy could not start" : "Crashy başlatılamadı", "error", "", "",
                                   NamedToasts.launchFailedDetail("launch.rom_unavailable") + " " + NamedToasts.tryAgain)
            tryVerify(() => find("toastLayer").visibleCount === Notifications.model.count
                            && toastItem(1).opacity === 1 && toastItem(1).x === 0, 5000, "every card is shown")
            wait(600)                                   // the cards' entrance and Home's fades
            grabImage(tc.shell).save(shotsDir + "/14e-toast-cards-" + data.tag + ".png")
        }

        // Every card of the model is shown, at rest, with its person's picture (if it has one) decoded.
        function cardsAtRest() {
            for (let i = 0; i < Notifications.model.count; ++i) {
                const card = toastItem(i)
                const picture = findChild(card, "personPicture")
                if (!card.started || card.opacity !== 1 || card.x !== 0
                        || (picture.source.toString() !== "" && picture.status !== Image.Ready))
                    return false
            }
            return find("toastLayer").visibleCount === Notifications.model.count
        }

        // RUY-2368, against the board `Toasts`: a person with an avatar, one with the letter and a guest; then the
        // compact card over a game (not at 200 %, where two full cards fit).
        function test_zz_screenshots_people_data() { return test_zz_screenshots_cards_data() }
        function test_zz_screenshots_people(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            host.width = data.height * 16 / 9
            host.height = data.height
            DeviceSettings.theme = data.theme
            DeviceSettings.language = data.lang
            Display.setUiScale(data.size)
            signInAsAda()
            Notifications.durationMs = 60000
            const mira = { tint: ProfileLooks.color("teal").value, picture: ProfileLooks.avatar("rabbit").picture }
            const ada = Profiles.profiles[1]
            const detail = NamedToasts.tryAgain
            const guest = data.lang === "en" ? "Guest" : "Misafir"     // WhosPlaying's words
            Notifications.showNamed(NamedToasts.profileCreated, "Mira", "success", "", "", "", { person: mira })
            Notifications.showNamed(NamedToasts.couldNotJoin, guest, "error", "", "", detail,
                                    { person: { guest: true } })
            if (data.size !== 200)
                Notifications.showNamed(NamedToasts.couldNotJoin, ada.name, "error", "", "", detail, { person: ada })
            tryVerify(tc.cardsAtRest, 5000, "every card is shown")
            wait(600)                                   // the cards' entrance and Home's fades
            grabImage(tc.shell).save(shotsDir + "/14f-toast-people-" + data.tag + ".png")
            if (data.size === 200)
                return
            clearToasts()
            tryVerify(() => find("toastList").count === 0, 5000, "the full cards are gone")
            Profiles.mockSetAvatar("p2", "fox")
            tryVerify(() => Profiles.profiles[1].avatar === "fox")
            NotificationCentre.setDontInterruptGames(false)
            tryCompare(NotificationCentre, "dontInterruptGames", false)
            Notifications.front = "app"
            Notifications.showNamed(NamedToasts.couldNotJoin, ada.name, "error", "", "", detail, { person: Profiles.profiles[1] })
            Notifications.showNamed(NamedToasts.couldNotJoin, guest, "error", "", "", detail,
                                    { person: { guest: true } })
            tryVerify(tc.cardsAtRest, 5000, "the compact cards are shown")
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/14g-toast-people-over-app-" + data.tag + ".png")
        }

        function test_zz_screenshots_tr() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            signInAsAda()
            DeviceSettings.language = "tr"
            const texts = ["DualSense bağlandı", "Pil 62% · Bluetooth", "Güncelleme hazır", "Bitirmek için yeniden başlat",
                           "Kontrolcü pili zayıf", "Xbox kontrolcüsü · 12%", "Dördüncü bildirim", "Crashy başlatılamadı", "Tekrar dene."]
            toastStack(texts)
            grabImage(tc.shell).save(shotsDir + "/14-toast-and-osd-tr.png")
            toastRest("-tr", texts)
            DeviceSettings.language = "en"
        }
    }
}
