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
            Notifications.appInFront = false
            Notifications.durationMs = Theme.toastMs
            clearToasts()
            layer.u = 1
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
            Notifications.appInFront = compact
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

        // A card with a wrapped detail stays twice the toast time, and its line drains over the same time.
        function test_a_wrapped_detail_stays_twice_as_long() {
            Notifications.durationMs = 2000
            const slow = NamedToasts.launchFailedDetail("launch.rom_unavailable") + " " + NamedToasts.tryAgain
            Notifications.show("Wrapped", "error", "", "", slow)
            Notifications.show("One line", "error", "", "", NamedToasts.tryAgain)
            tryCompare(Notifications.model, "count", 2)
            tryVerify(() => cardAt(0) && findChild(cardAt(0), "toastDetail").lineCount > 1, 1000)
            tryCompare(Notifications.model, "count", 1, 4000)
            compare(Notifications.model.get(0).text, "Wrapped", "the one-line card left first")
            verify(findChild(cardAt(0), "toastTimer").width > 0.2 * cardAt(0).width, "about half of its time is left")
            tryCompare(Notifications.model, "count", 0, 4000)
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
                Notifications.appInFront = false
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
                Display.setUiScale(0)
                for (const s of shots) {
                    for (const compact of [false, true]) {
                        clearToasts()
                        layer.u = 1
                        Notifications.appInFront = compact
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
