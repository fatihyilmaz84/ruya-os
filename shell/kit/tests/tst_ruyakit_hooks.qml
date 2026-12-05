import QtQuick
import QtTest
import RuyaKit

// RuyaKit's host hooks (ADR-015 A2.3, RUY-1469): tst_ruyakit_hooks.cpp registers a test provider for
// ThemeSource, Sfx and InputSource, as a host does, and hands this file `hooks` to drive them. The
// adapters are read-only for QML; the tokens, the cues and the glyphs follow the providers. RUY-1480: the
// art fetchers by scheme (ADR-015 A3.4), through a test fetcher for `ruyatest`; no http fetcher here.
Item {
    id: root
    width: 640
    height: 360

    PrimaryButton {
        id: playButton
        text: "Play"
    }
    // Follows InputSource: neither family nor confirmMode is set.
    ButtonGlyph {
        id: glyph
        action: "accept"
    }

    SignalSpy {
        id: sampledSpy
        target: ArtPalette
        signalName: "sampled"
    }

    TestCase {
        name: "RuyaKitHooks"
        when: windowShown

        function cleanup() {
            hooks.useArtFetcher("")
            hooks.drainWorkers()   // a fetcher's answer still in flight lands now, not in the next test
            hooks.setTheme(Themes.defaultKey)
            hooks.setTier("high")
            hooks.setUiScale(1)
            hooks.setSafeArea(0.05)
            hooks.setLanguage("en")
            hooks.setReducedMotion(false)
            hooks.setActiveFamily("")
            hooks.setConfirmButton("family")
            hooks.clearCues()
        }

        function test_the_host_providers_run() {
            verify(hooks.providersRan(), "ThemeSource, Sfx and InputSource are the test providers' instances")
        }

        // Moved from tst_ruyakit (RUY-1469): ThemeSource is read-only for QML now, so the test provider
        // sets what the test wrote there before; the assertions are the same.
        function test_theme_source_drives_the_tokens() {
            hooks.setReducedMotion(true)   // the switch is then immediate (tintMs 0)
            compare(Theme.themeKey, Themes.defaultKey)
            const before = Theme.background
            const target = Themes.byKey("ember")
            verify(!Qt.colorEqual(before, target.background), "the two themes differ")
            hooks.setTheme("ember")
            tryCompare(Theme, "themeKey", "ember")
            verify(Qt.colorEqual(Theme.background, target.background), "Theme.background follows ThemeSource.theme: " + Theme.background)
            compare(Theme.reducedMotion, true)

            hooks.setTier("performance")
            compare(Theme.blurMax, 0)
            hooks.setTier("high")
            compare(Theme.blurMax, 64)
            hooks.setUiScale(1.5)
            compare(Theme.uiScale, 1.5)
            hooks.setUiScale(1)
            hooks.setSafeArea(0.08)
            compare(Theme.safeArea, 0.08)
            hooks.setSafeArea(0.05)
            hooks.setLanguage("tr")
            compare(CapsText.upper("risk"), "RİSK")
            hooks.setLanguage("en")
        }

        // App code cannot change what the host decides: a write from QML throws and the provider's
        // value stays.
        function test_the_adapters_are_read_only_for_qml() {
            hooks.setTheme("ember")
            hooks.setActiveFamily("playstation")
            // [object, property, a value to try, the provider's value]; written by name, as app code
            // could, since qmllint already refuses a literal write.
            const writes = [
                [ThemeSource, "theme", "dreamglass", "ember"],
                [ThemeSource, "reducedMotion", true, false],
                [ThemeSource, "language", "tr", "en"],
                [InputSource, "activeFamily", "xbox", "playstation"],
                [InputSource, "confirmButton", "east", "family"]
            ]
            for (const w of writes) {
                let threw = false
                try {
                    w[0][w[1]] = w[2]
                } catch (e) {
                    threw = true
                }
                verify(threw, w[1] + " cannot be written from QML")
                compare(w[0][w[1]], w[3], w[1] + " keeps the provider's value")
            }
        }

        // AC4 (RUY-1469): with the host's sink registered, a kit button's press reaches it as the cue.
        // The no-sink half is tst_ruyakit's (no provider registered there at all).
        function test_a_kit_button_press_reaches_the_sink() {
            playButton.forceActiveFocus()
            verify(playButton.activeFocus, "the button has the focus")
            compare(hooks.cues(), [])
            keyClick(Qt.Key_Return)
            compare(hooks.cues(), ["Select"], "Accept plays select")

            Sfx.toggled(true)
            Sfx.toggled(false)
            Sfx.navigate()
            compare(hooks.cues(), ["Select", "ToggleOn", "ToggleOff", "Navigate"], "each verb is its cue")
        }

        // The glyphs follow the host's input: ButtonGlyph takes the family and the Confirm button from
        // InputSource unless its caller sets them.
        function test_glyphs_follow_the_input_source() {
            compare(glyph.family, "")
            compare(glyph.confirmMode, "family")
            hooks.setActiveFamily("playstation")
            compare(glyph.family, "playstation")
            const cross = glyph.entry.name
            hooks.setConfirmButton("east")
            compare(glyph.confirmMode, "east")
            verify(glyph.entry.name !== cross, "Confirm on the right button changes the accept glyph: " + cross + " / " + glyph.entry.name)
        }

        // --- The art fetchers (RUY-1480, ADR-015 A3.4). Each test asks for sources of its own: ArtPalette
        // remembers every answer for the engine's life.

        function isEmpty(map) {
            return Object.keys(map).length === 0
        }

        // A clearly red (or blue) colour from colorsOf.
        function isRed(c) {
            return c !== undefined && c.r > c.g + 0.2 && c.r > c.b + 0.2
        }
        function isBlue(c) {
            return c !== undefined && c.b > c.r + 0.2 && c.b > c.g + 0.2
        }

        // (a, b) Nothing registered for http in this host, nor for ruyatest yet: such a picture is empty for
        // good at once, with no warning, no signal and no fetch.
        function test_art_of_a_scheme_without_a_fetcher_stays_empty() {
            failOnWarning(/.*/)
            sampledSpy.clear()
            const fetches = hooks.fetches()
            const sources = ["http://art.invalid/hero.png", "https://art.invalid/hero.png", "ruyatest:/nofetcher.png"]
            for (const s of sources)
                verify(isEmpty(ArtPalette.colorsOf(s)), s + " is not known at first")
            compare(ArtPalette.pending, 0, "no fetcher: nothing is left loading")
            for (const s of sources) {
                verify(isEmpty(ArtPalette.colorsOf(s)), s + " stays empty")
                verify(isEmpty(ArtPalette.bandOf(s, 16 / 9)), s + " has no band either")
            }
            compare(sampledSpy.count, 0, "nothing was sampled")
            compare(hooks.fetches(), fetches, "no fetcher ran")
        }

        // (c) A fetcher answering from a worker thread: the kit takes the bytes to the GUI thread, decodes
        // and analyses them; `sampled` fires once and a second ask comes from the cache.
        function test_a_fetcher_answering_from_a_worker_gives_the_palette() {
            hooks.useArtFetcher("red")
            sampledSpy.clear()
            const fetches = hooks.fetches()
            const source = "ruyatest://art/red.png"
            verify(isEmpty(ArtPalette.colorsOf(source)), "not known at first")
            compare(hooks.fetches(), fetches + 1, "the fetcher was asked")
            compare(hooks.lastFetch(), source, "for the source's URL")
            verify(hooks.fetchContractKept(), "on the GUI thread, with this engine and a context")
            tryCompare(sampledSpy, "count", 1)
            compare(sampledSpy.signalArguments[0][0], source)
            verify(isRed(ArtPalette.colorsOf(source).color), "the fetched picture's colour: " + ArtPalette.colorsOf(source).color)
            verify(ArtPalette.bandOf(source, 16 / 9).ok, "and its band")
            compare(ArtPalette.pending, 0)
            ArtPalette.colorsOf(source)
            compare(hooks.fetches(), fetches + 1, "a second ask is the cache's")
            compare(sampledSpy.count, 1, "sampled fired once")
        }

        // (d) An empty answer (a failed fetch) and one over ArtPalette.MaxArtBytes give empty art, silently.
        function test_an_empty_or_oversize_answer_gives_empty_art() {
            failOnWarning(/.*/)
            sampledSpy.clear()
            for (const answer of ["empty", "oversize"]) {
                hooks.useArtFetcher(answer)
                const delivered = hooks.answersDelivered()
                const source = "ruyatest:/" + answer + ".png"
                verify(isEmpty(ArtPalette.colorsOf(source)), answer + ": not known at first")
                tryVerify(() => hooks.answersDelivered() === delivered + 1, 5000, answer + ": the answer reached the kit")
                hooks.drainWorkers()
                compare(ArtPalette.pending, 0, answer + ": settled")
                verify(isEmpty(ArtPalette.colorsOf(source)), answer + ": empty art")
            }
            compare(sampledSpy.count, 0, "nothing was sampled")
        }

        // (e) A fetcher that calls `done` twice: the first answer counts, the second is ignored. A second
        // registration for the same scheme replaces the first, with a warning, and the newer one answers.
        function test_a_second_answer_is_ignored_and_the_newer_fetcher_wins() {
            hooks.useArtFetcher("twice")
            sampledSpy.clear()
            const delivered = hooks.answersDelivered()
            const twice = "ruyatest:/twice.png"
            ArtPalette.colorsOf(twice)
            tryVerify(() => hooks.answersDelivered() === delivered + 1, 5000, "both answers reached the GUI thread")
            hooks.drainWorkers()   // an analysis the second answer had started would have landed now
            compare(ArtPalette.pending, 0)
            compare(sampledSpy.count, 1, "one answer was taken")
            verify(isRed(ArtPalette.colorsOf(twice).color), "the first one (red): " + ArtPalette.colorsOf(twice).color)

            ignoreWarning(/the art fetcher for "ruyatest" replaces an earlier one/)
            hooks.replaceArtFetcher("blue")
            const after = "ruyatest:/after.png"
            ArtPalette.colorsOf(after)
            tryCompare(sampledSpy, "count", 2)
            verify(isBlue(ArtPalette.colorsOf(after).color), "the newer fetcher answered (blue): " + ArtPalette.colorsOf(after).color)
        }

        // A scheme the kit reads itself cannot get a fetcher: file, qrc and a drive letter are refused.
        function test_local_schemes_take_no_fetcher() {
            for (const scheme of ["file", "QRC", "c"]) {
                ignoreWarning(new RegExp("no art fetcher can be set for the scheme \"" + scheme + "\""))
                hooks.setArtFetcherFor(scheme)
            }
        }

        // (f) Local pictures are read by the kit, with a fetcher registered that must not be asked: a path
        // (a drive path "C:/..." on Windows, which QUrl would take for the scheme "c"), file: and qrc:,
        // the resource path ":/...".
        function test_local_pictures_decode_without_a_fetcher() {
            hooks.useArtFetcher("blue")
            sampledSpy.clear()
            const fetches = hooks.fetches()
            const path = hooks.localPicture("local")
            const other = hooks.localPicture("local-url")
            const fileUrl = other.startsWith("/") ? "file://" + other : "file:///" + other
            const sources = [path, fileUrl, "qrc:/qt/qml/RuyaKit/assets/glass-grain.png", ":/qt/qml/RuyaKit/assets/glass-grain.png"]
            for (const s of sources)
                ArtPalette.colorsOf(s)
            tryCompare(sampledSpy, "count", sources.length)
            for (const s of sources)
                verify(ArtPalette.colorsOf(s).color !== undefined, s + " was read")
            verify(isRed(ArtPalette.colorsOf(path).color), "the picture's own colour, not the fetcher's blue")
            verify(isRed(ArtPalette.colorsOf(fileUrl).color), "the file URL's too")
            compare(hooks.fetches(), fetches, "no fetcher ran for a local picture")
        }
    }
}
