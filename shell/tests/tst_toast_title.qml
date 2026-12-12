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
        // The launch toasts' titles: format, the state word that must survive.
        readonly property var cases: [
            { lang: "en", format: "%1 is busy", state: "is busy" },
            { lang: "en", format: "%1 could not start", state: "could not start" },
            { lang: "en", format: "%1 is already running", state: "is already running" },
            { lang: "en", format: "Could not close %1", state: "Could not close" },
            { lang: "tr", format: "%1 meşgul", state: "meşgul" },
            { lang: "tr", format: "%1 başlatılamadı", state: "başlatılamadı" },
            { lang: "tr", format: "%1 zaten çalışıyor", state: "zaten çalışıyor" }
        ]

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            Notifications.durationMs = 600000
            clearToasts()
        }

        function cleanup() {
            Notifications.appInFront = false
            Notifications.durationMs = Theme.toastMs
            clearToasts()
            layer.u = 1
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

        // The state word is whole and the name is the part with the ellipsis; nothing is cut by the Text itself.
        function test_the_name_gives_way_not_the_state_word() {
            for (const u of [2 / 3, 1]) {
                for (const compact of [false, true]) {
                    for (const c of cases) {
                        for (const name of [name30, wide30]) {
                            const label = c.lang + " " + c.format + " u " + u.toFixed(2) + (compact ? " compact" : "") + " " + name
                            const t = showTitle(c.format, name, compact, u)
                            verify(!t.truncated, label + ": the Text cuts nothing: " + t.text)
                            verify(t.text.indexOf(c.state) >= 0, label + ": the state word survives: " + t.text)
                            verify(t.text.indexOf("…") > 0, label + ": the name is cut inside the title: " + t.text)
                            verify(t.implicitWidth <= t.width + 0.5, label + ": one line within the column: " + t.implicitWidth + " > " + t.width)
                            // The name keeps its start, in front of the cut.
                            verify(t.text.indexOf(name.slice(0, 1)) >= 0, label + ": the name starts the cut: " + t.text)
                            // The centre keeps the whole sentence.
                            const kept = c.format.replace("%1", name)
                            compare(Notifications.model.get(0).text, kept, label + ": the toast item holds the full name")
                        }
                    }
                }
            }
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

        // The title budget of 04 section 5: how many characters of title a 30-character name leaves (the whole
        // title, the name cut), at 720p and 1080p. The numbers are logged; the floors are the spec's: at least 26
        // characters in the 600 u card, 20 in the compact card (measured 27 and 21).
        function test_budget() {
            const lines = []
            for (const u of [2 / 3, 1]) {
                for (const compact of [false, true]) {
                    let least = 1000
                    for (const c of cases) {
                        const t = showTitle(c.format, name30, compact, u)
                        least = Math.min(least, t.text.length)
                        const nameShown = t.text.length - (c.format.length - 2)
                        // The name keeps its start: 10 characters in the 600 u card, 3 in the compact one (the longest
                        // state phrase, "is already running", leaves that: 04 section 5).
                        verify(nameShown >= (compact ? 3 : 10), c.format + ": the name keeps " + nameShown + " characters at u " + u.toFixed(2) + (compact ? " compact" : "") + ": " + t.text)
                    }
                    // An all-wide-letters name is the worst case of the line.
                    const w = showTitle("%1 could not start", wide30, compact, u)
                    lines.push("u " + u.toFixed(2) + (compact ? " compact" : " shell  ") + ": shortest title " + least + " characters; \"could not start\" with 30 W: " + w.text.length + " (" + w.text + ")")
                    verify(least >= (compact ? 20 : 26), "the title keeps at least " + (compact ? 20 : 26) + " characters: " + least)
                }
            }
            console.log("title budget\n" + lines.join("\n"))
        }

        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const shots = [
                { file: "toast-title-busy", format: "%1 is busy", kind: "info", detail: "It is playing another game. Close it first.", lang: "en" },
                { file: "toast-title-could-not-start", format: "%1 could not start", kind: "error", detail: "Try again.", lang: "en" },
                { file: "toast-title-busy-tr", format: "%1 meşgul", kind: "info", detail: "Başka bir oyun oynuyor. Önce onu kapat.", lang: "tr" },
                { file: "toast-title-could-not-start-tr", format: "%1 başlatılamadı", kind: "error", detail: "Tekrar dene.", lang: "tr" }
            ]
            for (const s of shots) {
                for (const compact of [false, true]) {
                    clearToasts()
                    layer.u = 1
                    Notifications.appInFront = compact
                    Notifications.showNamed(s.format, name30, s.kind, "", "", s.detail, { urgency: "critical" })
                    tryCompare(Notifications.model, "count", 1)
                    tryCompare(layer, "compact", compact)
                    wait(Theme.pageMs + 400)
                    waitForRendering(host)
                    grabImage(host).save(shotsDir + "/" + s.file + (compact ? "-over-app" : "") + ".png")
                }
            }
        }
    }
}
