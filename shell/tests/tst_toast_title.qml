import QtQuick
import QtTest
import RuyaShell

// RUY-1704: a toast about a named thing keeps its state word. The title is one line; the name inside it
// (`Notifications.showNamed`, the `subject` of the toast) is cut at its end to what the line has left, so
// "<name> is busy" never loses "is busy" to the ellipsis, in English and Turkish, over the shell (600 u
// card) and over an app (compact, 480 u), at 720p and 1080p. The numbers in 04 section 5 (Toast, title
// budget) are the ones this test measures (`budget` logs them).
Item {
    id: host
    width: 1920
    height: 1080

    Rectangle {
        anchors.fill: parent
        color: Theme.background
    }

    // The same layer the Shell has, one per size under test (u = height / 1080).
    ToastLayer {
        id: layer
        objectName: "toastLayer"
        anchors.fill: parent
        u: 1
        marginX: 40
        marginY: 40
    }

    TestCase {
        id: tc
        name: "ToastTitle"
        when: windowShown

        // 30 characters, the cap of `Notifications.named`, in wide and narrow letters.
        readonly property string name30: "Mehmet Ali Yilmaz-Kucukoglu Do"
        readonly property string wide30: "WWWWWWWWWWWWWWWWWWWWWWWWWWWWWW"
        // The titles are the shipped ones (`NamedToasts`, the formats every call site passes to `showNamed`), in
        // the language under test.
        function titles() { return NamedToasts.all }

        // The Turkish catalogue is loaded when the first title reads as Turkish.
        function useLanguage(lang) {
            DeviceSettings.language = lang
            tryCompare(NamedToasts, "busy", lang === "tr" ? "%1 meşgul" : "%1 is busy", 2000)
        }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            Notifications.durationMs = 600000
            clearToasts()
        }

        function cleanup() {
            DeviceSettings.language = "en"
            Notifications.front = ""
            Notifications.durationMs = Theme.toastMs
            clearToasts()
            layer.u = 1
            layer.marginY = 40
            Display.setUiScale(0)
        }

        function clearToasts() {
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }

        function titleOf() {
            const list = findChild(layer, "toastList")
            // The delegate of the toast in the model: a toast that was just removed is still fading out.
            tryVerify(() => list.itemAtIndex(0) !== null && list.itemAtIndex(0).toastId === Notifications.model.get(0).toastId,
                      2000, "a toast is on screen")
            const t = findChild(list.itemAtIndex(0), "toastText")
            verify(t, "the toast has its title")
            return t
        }

        // Shows one toast about `name` and returns its title Text, waiting until its card is laid out.
        function showTitle(format, name, compact, u) {
            clearToasts()
            layer.u = u
            Notifications.front = compact ? "app" : ""
            // Critical: it shows over an app too, which is the compact card.
            Notifications.showNamed(format, name, "error", "", "", "", { urgency: "critical" })
            tryCompare(Notifications.model, "count", 1)
            tryCompare(layer, "compact", compact)
            const t = titleOf()
            tryVerify(() => t.width > 0 && Math.abs(t.width - (compact ? 360 : 464) * u) < 1, 2000,
                      "the title column is " + (compact ? 360 : 464) + " u wide: " + t.width)
            return t
        }

        function test_title_column_widths() {
            // The card is 600 u (480 u compact); the title column is what is left of the padding and the badge.
            const t = showTitle("%1 is busy", "Ada", false, 1)
            compare(t.width, 600 - (24 + 64 + 24) - 24)
            const c = showTitle("%1 is busy", "Ada", true, 1)
            compare(c.width, 480 - (24 + 48 + 24) - 24)
        }

        // The characters a format puts around its name, the one space that joins the name to the rest not counted:
        // "%1 could not start" and "Could not close %1" are 15; a name in the middle has a space on both sides, so
        // "Profile %1 deleted" is 16.
        function wordsAround(format) {
            const at = format.indexOf("%1")
            const before = format.slice(0, at)
            const after = format.slice(at + 2)
            return before.length + after.length - (before === "" || after === "" ? 1 : 0)
        }

        // The titles are one short sentence with no full stop (04 section 6): a next step is the detail line. The
        // words around the name are at most 15 characters, in English and Turkish (04 section 5, the title budget).
        function test_titles_are_one_short_sentence() {
            for (const lang of ["en", "tr"]) {
                useLanguage(lang)
                for (const format of titles()) {
                    verify(format.indexOf("%1") >= 0, lang + ": the title names a thing: " + format)
                    verify(format.indexOf(".") < 0, lang + ": no full stop in a title: " + format)
                    verify(wordsAround(format) <= 15, lang + ": the words around the name stay within 15 characters: " + format)
                }
            }
        }

        // Every shipped title with a 30-character name, in both languages, at both sizes, in both cards. The card
        // keeps the words around the name whole and cuts the end of the name, which keeps at least 8 characters in
        // the card (5 of 30 capital Ws) and 4 in the compact card. Where the compact card cannot give even 4 (the words around the name
        // fill the column), the title is whole and the Text cuts its own end: the name is never an empty string or a
        // bare ellipsis.
        function test_every_title_keeps_its_name_and_its_words() {
            let fellBack = 0
            const least = {}
            for (const lang of ["en", "tr"]) {
                useLanguage(lang)
                for (const u of [2 / 3, 1]) {
                    for (const compact of [false, true]) {
                        for (const format of titles()) {
                            for (const name of [name30, wide30]) {
                                const label = lang + " " + format + " u " + u.toFixed(2) + (compact ? " compact " : " ") + name
                                const t = showTitle(format, name, compact, u)
                                const at = format.indexOf("%1")
                                const before = format.slice(0, at)
                                const after = format.slice(at + 2)
                                verify(t.implicitWidth <= t.width + 0.5 || t.truncated, label + ": one line within the column: " + t.text)
                                verify(t.text.indexOf(before) === 0, label + ": the words before the name are whole: " + t.text)
                                // The centre keeps the whole sentence.
                                compare(Notifications.model.get(0).text, format.replace("%1", name), label + ": the item holds the full name")
                                const whole = t.text.endsWith(after) && !t.truncated
                                const visible = t.text.slice(before.length, t.text.length - after.length).replace("…", "")
                                if (name === name30 && u === 1)
                                    console.log("NAMEKEPT " + lang + " " + (compact ? "compact" : "card") + " " + format + ": " + (whole ? visible.length : "fallback"))
                                if (whole) {
                                    // The state word is whole; the name is cut at its end, at least minName characters of it.
                                    const key = (compact ? "compact " : "card ") + (name === wide30 ? "W" : "mixed")
                                    least[key] = Math.min(least[key] ?? 1000, visible.length)
                                    verify(visible.length >= 4, label + ": the name keeps " + visible.length + " characters: " + t.text)
                                    verify(visible === name.slice(0, visible.length), label + ": the name is cut at its end: " + t.text)
                                    verify(!/\s…/.test(t.text), label + ": no space before the ellipsis: " + t.text)
                                } else {
                                    // Only the compact card or 30 capital Ws may fall back (the words around the name are at most 15
                                    // characters, so the card keeps the name otherwise); the title is then the whole sentence, cut at its end.
                                    verify(compact || name === wide30, label + ": the card does not fall back: " + t.text)
                                    verify(t.truncated, label + ": the fallback is the Text's own cut: " + t.text)
                                    verify(t.text.replace("…", "").length > before.length + 3, label + ": the name is not an ellipsis: " + t.text)
                                    ++fellBack
                                }
                            }
                        }
                    }
                }
            }
            console.log("least visible name " + JSON.stringify(least))
            console.log("titles that fall back in the compact card (of " + titles().length * 8 + " compact cases): " + fellBack)
        }

        // The game a busy app plays is named in the detail line: its name gives way there too, never the next step.
        function test_the_name_in_a_detail_gives_way_to_the_next_step() {
            for (const lang of ["en", "tr"]) {
                useLanguage(lang)
                for (const u of [2 / 3, 1]) {
                    for (const name of ["Ada", name30]) {
                        clearToasts()
                        layer.u = u
                        Notifications.showNamed(NamedToasts.busy, "Mednafen", "info", "", "", NamedToasts.closeGameFirst.arg(name), { detailSubject: name })
                        titleOf()
                        const d = findChild(findChild(layer, "toastList").itemAtIndex(0), "toastDetail")
                        const after = NamedToasts.closeGameFirst.split("%1")[1]
                        tryVerify(() => d.width > 0 && d.text.endsWith(after) && !d.truncated, 2000, lang + ": " + d.text)
                        const kept = d.text.slice(NamedToasts.closeGameFirst.indexOf("%1"), d.text.length - after.length).replace("…", "")
                        verify(name.startsWith(kept) && kept.length >= Math.min(name.length, 4), lang + ": the name keeps its start: " + d.text)
                        compare(Notifications.model.get(0).detail, NamedToasts.closeGameFirst.arg(name), "the item holds the full name")
                    }
                }
            }
        }

        // The low-battery toast says the percent in its detail line, with the sign where each language writes it.
        function test_battery_detail_has_the_percent_sign_of_the_language() {
            for (const want of [["en", "12% left"], ["tr", "%12 kaldı"]]) {
                useLanguage(want[0])
                clearToasts()
                Bluetooth.batteryLow("AA:FF:FF:FF:FF:FF", "Stranger", 12, "other", "")
                tryCompare(Notifications.model, "count", 1)
                compare(Notifications.model.get(0).detail, want[1], want[0])
            }
        }

        function cardAt(i) { return findChild(layer, "toastList").itemAtIndex(i) }

        // RUY-2074: the next step of an error is never cut. Every reason a `.play` game could not start is shown
        // whole in the card, in both languages and at both sizes, and the card grows by the lines it adds.
        function test_every_launch_reason_is_shown_whole() {
            let wrapped = 0
            for (const lang of ["en", "tr"]) {
                useLanguage(lang)
                for (const u of [2 / 3, 1]) {
                    for (const code of Object.keys(NamedToasts.launchFailedDetails)) {
                        clearToasts()
                        layer.u = u
                        const words = NamedToasts.launchFailedDetail(code)
                        Notifications.showNamed(NamedToasts.couldNotStart, name30, "error", "", "", words)
                        titleOf()
                        const d = findChild(cardAt(0), "toastDetail")
                        const label = lang + " u " + u.toFixed(2) + " " + code + ": " + d.text
                        tryVerify(() => d.width > 0 && d.text === words && !d.truncated, 2000, label)
                        verify(d.lineCount <= 3, label)
                        const line = d.contentHeight / d.lineCount
                        tryVerify(() => Math.abs(cardAt(0).height - (112 * u + (d.lineCount - 1) * line)) < 1, 2000,
                                  label + ": the card is " + cardAt(0).height + " for " + d.lineCount + " lines")
                        if (d.lineCount > 1)
                            ++wrapped
                    }
                }
            }
            verify(wrapped > 0, "some reason needs a second line, or this test measures nothing")
        }

        // Only an error or a warning wraps, and not a detail with a name in it (the name gives way instead).
        function test_other_details_stay_one_line() {
            const tooLong = "Words that go on and on, far past the one line that the card has room for, and on again after that too."
            for (const [kind, subject, lines] of [["error", "", 3], ["warning", "", 3], ["info", "", 1], ["success", "", 1],
                                                  ["error", "Ada", 1]]) {
                clearToasts()
                Notifications.show("A title", kind, "", "", subject + tooLong + tooLong + tooLong, { detailSubject: subject })
                titleOf()
                const d = findChild(cardAt(0), "toastDetail")
                tryVerify(() => d.width > 0 && d.truncated, 2000, kind)
                compare(d.lineCount, lines, kind + " " + subject)
            }
        }

        // A card with a wrapped detail stays twice the toast time. The lower bounds are the times themselves (a
        // coarse timer may fire a little early).
        function test_a_wrapped_detail_stays_twice_as_long() {
            Notifications.durationMs = 2000
            const slow = NamedToasts.launchFailedDetail("launch.rom_unavailable") + " " + NamedToasts.tryAgain
            const since = Date.now()
            Notifications.show("Wrapped", "error", "", "", slow)
            Notifications.show("One line", "error", "", "", NamedToasts.tryAgain)
            tryCompare(Notifications.model, "count", 2)
            tryVerify(() => cardAt(0) && findChild(cardAt(0), "toastDetail").lineCount > 1, 1000)
            tryCompare(Notifications.model, "count", 1, 4000)
            verify(Date.now() - since >= 1800, "the one-line card stays the toast time: " + (Date.now() - since))
            compare(Notifications.model.get(0).text, "Wrapped", "the one-line card left first")
            tryCompare(Notifications.model, "count", 0, 4000)
            verify(Date.now() - since >= 3600, "the wrapped card stays twice that: " + (Date.now() - since))
        }

        // At UI size 200 % the cards are twice as tall: two show, the third waits in the overflow chip.
        function test_two_cards_at_ui_size_200() {
            const before = Display.uiScalePercent
            Display.setUiScale(200)
            tryCompare(Theme, "uiScale", 2)
            compare(Notifications.maxVisible, 2)
            for (const title of ["First", "Second", "Third"])
                Notifications.show(title, "error", "", "", NamedToasts.tryAgain)
            compare(Notifications.model.count, 2)
            compare(Notifications.pendingCount, 1)
            Display.setUiScale(before)
            tryCompare(Theme, "uiScale", 1)
            compare(Notifications.maxVisible, 3)
        }

        readonly property string wrapping: NamedToasts.launchFailedDetail("launch.rom_unavailable") + " " + NamedToasts.tryAgain

        // A card's time is decided when it arrives: going over an app or back neither restarts nor shortens it.
        function test_a_cards_time_survives_a_change_of_form_data() {
            return [{ tag: "to the compact card", compact: false, after: 4800, within: 2100 },
                    { tag: "to the full card", compact: true, after: 3600, within: 3600 }]
        }
        function test_a_cards_time_survives_a_change_of_form(data) {
            Notifications.durationMs = 3000
            Notifications.front = data.compact ? "app" : ""
            const since = Date.now()
            Notifications.show("Wrapped", "error", "", "", wrapping, { urgency: "critical" })
            tryCompare(Notifications.model, "count", 1)
            tryVerify(() => cardAt(0) !== null && cardAt(0).started)
            const started = Date.now()
            const card = cardAt(0)
            compare(card.lifeMs, 6000, "twice the time, whichever form it arrives in")
            tryVerify(() => Date.now() - started >= data.after, 8000)
            Notifications.front = !data.compact ? "app" : ""
            tryCompare(layer, "compact", !data.compact)
            compare(cardAt(0), card, "the same card")
            compare(card.lifeMs, 6000)
            compare(Notifications.model.count, 1, "the change does not dismiss it")
            tryCompare(Notifications.model, "count", 0, data.within, "the card leaves at its first time")
            verify(Date.now() - since >= 5400, "and not before it: " + (Date.now() - since))
        }

        function test_runs_of_white_space_are_one_space() {
            const raw = "Bad\n\n Turbo\u2028Racer\u2029crashed\u0085\t\u0007now\r\n"
            const clean = "Bad Turbo Racer crashed now"
            NotificationCentre.profile = "p1"      // an app's item arrives for the signed-in profile
            Notifications.show(raw, "error", "", "", raw)
            NotificationCentre.mockAppNotify({ appId: "org.example.Game", title: raw, body: raw, kind: "error" })
            tryCompare(Notifications.model, "count", 2)
            for (const i of [0, 1]) {
                compare(Notifications.model.get(i).text, clean, "title " + i)
                compare(Notifications.model.get(i).detail, clean, "detail " + i)
            }
            clearToasts()
            Notifications.showNamed(NamedToasts.busy, "Ada\n\nLovelace", "error", "", "", "")
            tryCompare(Notifications.model, "count", 1)
            compare(Notifications.model.get(0).subject, "Ada Lovelace")
            compare(Notifications.model.get(0).text, NamedToasts.busy.arg("Ada Lovelace"))
            NotificationCentre.profile = ""
        }

        // Three lines and an action footer: no more cards than fit above the bottom margin, with the chip under them.
        function test_tall_cards_stay_above_the_bottom_margin_data() {
            return [{ tag: "100 %", scale: 100 }, { tag: "150 %", scale: 150 }, { tag: "200 %", scale: 200 }]
        }
        function showTall(count) {
            const three = wrapping + " " + wrapping
            for (let i = 0; i < count; ++i)
                Notifications.show("Toast " + i, "error", "", "", three,
                                   { actions: [{ id: "settings:storage", label: "Open Settings" }] })
        }
        function test_tall_cards_stay_above_the_bottom_margin(data) {
            Display.setUiScale(data.scale)
            tryCompare(Theme, "uiScale", data.scale / 100)
            layer.u = data.scale / 100
            showTall(5)
            const list = findChild(layer, "toastList"), chip = findChild(layer, "toastOverflow")
            const limit = layer.height - layer.marginY
            const bottomOf = item => item.mapToItem(layer, 0, item.height).y
            tryVerify(() => cardAt(0) !== null && cardAt(0).started)
            tryVerify(() => layer.visibleCount >= 1 && layer.waitingCount === Notifications.model.count - layer.visibleCount)
            let shown = 0
            for (let i = 0; i < Notifications.model.count; ++i) {
                const card = cardAt(i)
                compare(findChild(card, "toastDetail").lineCount, 3)
                compare(card.visible, i < layer.visibleCount, "card " + i)
                compare(card.started, card.visible, "a waiting card's time has not started: " + i)
                if (!card.visible)
                    continue
                ++shown
                tryVerify(() => bottomOf(card) <= limit + 0.5, 2000, "card " + i + " ends at " + bottomOf(card))
            }
            verify(chip.visible)
            tryVerify(() => bottomOf(chip) <= limit + 0.5, 2000, "the chip ends at " + bottomOf(chip))
            compare(findChild(layer, "toastOverflowText").text,
                    qsTr("%n more in Notifications", "", 5 - shown).replace("%n", 5 - shown))
            if (shown < Notifications.maxVisible)
                verify(bottomOf(cardAt(shown - 1)) + list.spacing + cardAt(shown).height + list.spacing + chip.height > limit,
                       "the next card did not fit")
        }

        // Room for two cards but not for the chip under them: with a third waiting, the second waits too.
        function test_the_chip_takes_its_room_data() {
            return [{ tag: "two toasts, no chip", count: 2, shown: 2 }, { tag: "a third waits", count: 3, shown: 1 }]
        }
        function test_the_chip_takes_its_room(data) {
            showTall(2)
            tryVerify(() => layer.visibleCount === 2)
            const list = findChild(layer, "toastList")
            const two = cardAt(0).height + list.spacing + cardAt(1).height
            // The list starts `list.y - marginY` under the top margin; end the room 10 under the second card.
            layer.marginY = (layer.height - (list.y - layer.marginY) - two - 10) / 2
            clearToasts()
            showTall(data.count)
            tryVerify(() => cardAt(0) !== null && cardAt(0).started)
            tryCompare(layer, "visibleCount", data.shown)
            compare(layer.waitingCount, data.count - data.shown)
        }

        // The restart notice must never be hidden: when not everything fits it goes first, also over a full list, in the
        // full and the compact card. When everything fits it takes its turn.
        function test_the_restart_notice_is_never_hidden_data() {
            // Every size and form over a full list, the notice at once, while the errors still come in, and after.
            const rows = []
            for (const scale of [100, 150, 200])
                for (const compact of [false, true])
                    for (const gap of [0, 80, 1000])
                        rows.push({ tag: scale + " %, " + (compact ? "over an app" : "full") + ", after " + gap + " ms",
                                    scale: scale, errors: scale === 200 ? 2 : 3, compact: compact, gap: gap })
            return rows.concat([{ tag: "everything fits", scale: 100, errors: 1, compact: false, first: false },
                    { tag: "no room under a tall card", scale: 200, errors: 1, compact: false, first: true },
                    { tag: "both slots taken", scale: 200, errors: 2, compact: false, first: true },
                    { tag: "over an app, both slots taken", scale: 200, errors: 2, compact: true, first: true }])
        }
        function test_the_restart_notice_is_never_hidden(data) {
            Display.setUiScale(data.scale)
            tryCompare(Theme, "uiScale", data.scale / 100)
            layer.u = data.scale / 100
            layer.marginY = 108
            Notifications.front = data.compact ? "app" : ""
            const three = wrapping + " " + wrapping
            for (let i = 0; i < data.errors; ++i)
                Notifications.show("Toast " + i, "error", "", "", three,
                                   { urgency: "critical", actions: [{ id: "settings:storage", label: "Open Settings" }] })
            if (data.gap !== 0)
                tryVerify(() => cardAt(0) !== null && cardAt(0).started)
            if (data.gap > 0)
                wait(data.gap)          // the case itself: how far the errors have come in when the notice arrives
            Notifications.showSticky("update-restart", "Restarting in 2 minutes", "warning", "", "To finish the update",
                                     "Press any button to wait", "accept", { urgency: "critical" })
            const list = findChild(layer, "toastList")
            const card = title => [0, 1, 2].map(i => cardAt(i))
                                           .find(c => !!c && findChild(c, "toastText").text === title)
            const whole = c => c.visible && c.mapToItem(layer, 0, 0).y >= list.y - 0.5
                               && c.mapToItem(layer, 0, c.height).y <= layer.height - layer.marginY + 0.5
            tryVerify(() => !!card("Restarting in 2 minutes") && whole(card("Restarting in 2 minutes")), 2000,
                      "the notice is whole on the screen")
            if (data.first !== undefined)
                compare(Notifications.model.get(0).sticky, data.first, "the order")
            for (let i = 0; i < Notifications.model.count; ++i) {
                tryVerify(() => !!cardAt(i) && (!cardAt(i).visible || (cardAt(i).opacity === 1 && cardAt(i).x === 0)), 2000,
                          "card " + i + " is drawn: opacity " + cardAt(i)?.opacity + ", x " + cardAt(i)?.x)
            }
            Notifications.remove("update-restart")
            tryVerify(() => !!card("Toast 0") && whole(card("Toast 0")), 2000, "the error is back")
        }

        // A waiting card's time starts when it is shown.
        function test_a_waiting_card_takes_its_whole_time() {
            Display.setUiScale(200)
            tryCompare(Theme, "uiScale", 2)
            layer.u = 2
            Notifications.durationMs = 1500
            showTall(2)
            tryCompare(layer, "waitingCount", 1)
            tryCompare(Notifications.model, "count", 1, 6000)
            const since = Date.now()                    // the first has left: the second is shown from now
            compare(Notifications.model.get(0).text, "Toast 1")
            // Not the card that is leaving: the list may still hold it for a moment.
            tryVerify(() => cardAt(0) !== null && findChild(cardAt(0), "toastText").text === "Toast 1" && cardAt(0).started)
            compare(cardAt(0).lifeMs, 3000)
            tryCompare(Notifications.model, "count", 0, 6000)
            verify(Date.now() - since >= 2400, "its time began when it was shown: " + (Date.now() - since))
        }

        // A short name is untouched, and a toast with no subject is cut at its end as before.
        function test_short_names_and_plain_titles_are_untouched() {
            const t = showTitle("%1 is busy", "Ada", false, 1)
            compare(t.text, "Ada is busy")
            clearToasts()
            Notifications.show("A plain title that is far too long for one line of the card, so it is cut at its end", "info")
            tryCompare(Notifications.model, "count", 1)
            const p = titleOf()
            tryVerify(() => p.truncated, 2000, "a title with no subject is elided at the end: " + p.text)
        }

        // A name's own ellipses are its own: only the one that cuts a name joins the words' (RUY-2228).
        function test_a_names_own_ellipses_stay() {
            compare(showTitle("Closing %1…", "Wait…… What", false, 1).text, "Closing Wait…… What…")
            compare(showTitle("Closing %1…", "Wait…", false, 1).text, "Closing Wait……")
            const cut = showTitle("Closing %1…", wide30, false, 1).text
            verify(/^Closing W+…$/.test(cut), cut)
        }

        // The title budget of 04 section 5: how many characters of title a 30-character name leaves, at 720p and
        // 1080p (the numbers are logged; the floors are the spec's).
        function test_budget() {
            const lines = []
            for (const lang of ["en", "tr"]) {
                useLanguage(lang)
                for (const u of [2 / 3, 1]) {
                    for (const compact of [false, true]) {
                        let least = 1000
                        let shortest = ""
                        for (const format of titles()) {
                            const t = showTitle(format, name30, compact, u)
                            if (t.text.length < least) {
                                least = t.text.length
                                shortest = t.text
                            }
                        }
                        lines.push(lang + " u " + u.toFixed(2) + (compact ? " compact" : " card   ") + ": shortest title " + least + " characters: " + shortest)
                        // The column holds 26 to 27 characters of ordinary text in the card and 19 to 21 in the compact card (wide
                        // letters, as in "Sound theme: Mehme…", hold 19; 04 section 5).
                        verify(least >= (compact ? 19 : 26), "the title keeps at least " + (compact ? 19 : 26) + " characters: " + least + " " + shortest)
                    }
                }
            }
            console.log("title budget\n" + lines.join("\n"))
        }

        // The launch, close and uninstall toasts with a 30-character name, in the card and over an app (no detail
        // there), English and Turkish: the shipped titles and next steps.
        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            for (const lang of ["en", "tr"]) {
                useLanguage(lang)
                const shots = [
                    { file: "busy", format: NamedToasts.busy, kind: "info", detail: NamedToasts.closeGameFirst.arg(name30), detailSubject: name30 },
                    { file: "already-open", format: NamedToasts.alreadyOpen, kind: "info", detail: NamedToasts.closeFirst },
                    { file: "could-not-start", format: NamedToasts.couldNotStart, kind: "error", detail: NamedToasts.tryAgain },
                    { file: "did-not-close", format: NamedToasts.didNotClose, kind: "warning", detail: NamedToasts.restartIfRunning },
                    { file: "not-removed", format: NamedToasts.notRemoved, kind: "error", detail: NamedToasts.tryAgain },
                    { file: "crashed", format: NamedToasts.crashed, kind: "error", detail: NamedToasts.tryAgain },
                    { file: "could-not-stop", format: NamedToasts.couldNotStop, kind: "error", detail: "" },
                    { file: "not-ready", format: NamedToasts.notReady, kind: "info", detail: "" },
                    { file: "battery-low", format: NamedToasts.batteryLow, kind: "warning", detail: lang === "tr" ? "%12 kaldı" : "12% left" },
                    { file: "not-saved-for", format: NamedToasts.notSavedFor, kind: "error", detail: NamedToasts.tryAgain }
                ]
                // The long details of the other error and warning toasts wrap too (RUY-2074), at 100 and 200 %.
                const wrapping = [
                    { file: "not-installed", title: PlayCopy.notInstalledToast(), kind: "error", detail: PlayCopy.jobStatusText("different-developer") },
                    { file: "this-time-only", title: qsTranslate("RomDoorHost", "Saved for this time only"), kind: "warning",
                      detail: qsTranslate("RomDoorHost", "%1 can't keep more choices. Remove one in Settings, Privacy.").arg(name30) }
                ]
                Notifications.front = ""
                for (const s of wrapping) {
                    for (const scale of [100, 200]) {
                        clearToasts()
                        Display.setUiScale(scale)
                        layer.u = scale / 100
                        Notifications.show(s.title, s.kind, "", "", s.detail)
                        tryCompare(Notifications.model, "count", 1)
                        tryCompare(layer, "compact", false)
                        wait(Theme.pageMs + 400)
                        waitForRendering(host)
                        grabImage(host).save(shotsDir + "/toast-wrap-" + s.file + "-" + scale + (lang === "tr" ? "-tr" : "") + ".png")
                    }
                }
                // Tall cards with action footers: what fits above the margin, the rest in the chip (RUY-2074).
                for (const scale of [150, 200]) {
                    clearToasts()
                    Display.setUiScale(scale)
                    tryCompare(Theme, "uiScale", scale / 100)
                    layer.u = scale / 100
                    showTall(4)
                    tryVerify(() => cardAt(0) !== null && cardAt(0).started)
                    wait(Theme.pageMs + 400)
                    waitForRendering(host)
                    grabImage(host).save(shotsDir + "/toast-tall-" + scale + (lang === "tr" ? "-tr" : "") + ".png")
                }
                clearToasts()
                Display.setUiScale(0)
                for (const s of shots) {
                    for (const compact of [false, true]) {
                        clearToasts()
                        layer.u = 1
                        Notifications.front = compact ? "app" : ""
                        Notifications.showNamed(s.format, name30, s.kind, "", "", s.detail, { urgency: "critical", detailSubject: s.detailSubject ?? "" })
                        tryCompare(Notifications.model, "count", 1)
                        tryCompare(layer, "compact", compact)
                        wait(Theme.pageMs + 400)
                        waitForRendering(host)
                        grabImage(host).save(shotsDir + "/toast-title-" + s.file + (lang === "tr" ? "-tr" : "") + (compact ? "-over-app" : "") + ".png")
                    }
                }
            }
        }
    }
}
