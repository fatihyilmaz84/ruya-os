import QtQuick
import QtTest
import RuyaKit

// RuyaKit's host hooks (ADR-015 A2.3, RUY-1469): tst_ruyakit_hooks.cpp registers a test provider for
// ThemeSource, Sfx and InputSource, as a host does, and hands this file `hooks` to drive them. The
// adapters are read-only for QML; the tokens, the cues and the glyphs follow the providers. RUY-1480: the
// art fetchers by scheme (ADR-015 A3.4), through a test fetcher for `ruyatest`; no http fetcher here.
// RUY-1568: the app-host helpers: LanguageLoader following ThemeSource.language (the host's and the kit's
// catalogues), Format.bytes in the UI language, and HintShade under a HintBar at 720p and 1080p.
Item {
    id: root
    width: 640
    height: 360

    // The owner of the controls below: every Accept key a control does not take reaches it. A control that acts on a
    // press takes the press and its auto-repeats (ControlState.once), so a held key leaks nothing (RUY-1595).
    property int leaked: 0
    Keys.onPressed: event => {
        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter)
            ++root.leaked
    }

    PrimaryButton {
        id: playButton
        text: "Play"
    }
    // Follows InputSource: neither family nor confirmMode is set.
    ButtonGlyph {
        id: glyph
        action: "accept"
    }

    // A string of the host's own catalogue (tests/i18n/kittest_<lang>.ts) and one of the kit's (a theme name).
    Text {
        id: hostString
        text: qsTr("Library")
    }
    Text {
        id: kitString
        text: Themes.byKey("midnight").label
    }

    // A host's screen bottom as the shell lays it out: the hint bar in the safe area, the shade beside it.
    Item {
        id: screen
        readonly property real u: height / 1080
        readonly property real marginY: height * Theme.safeArea
        width: 1920
        height: 1080

        HintShade {
            id: shade
            z: 1
            u: screen.u
            marginY: screen.marginY
            hintBar: bar
        }
        HintBar {
            id: bar
            z: 2
            x: screen.width * Theme.safeArea
            y: screen.height - screen.marginY - height
            u: screen.u
            hints: [{ action: "accept", text: "Select" }, { action: "back", text: "Back" }]
        }
    }

    // RUY-1592: the controls a held Accept must act on once (keySender sends the auto-repeats).
    DialogButton {
        id: dialogButton
        text: "Delete"
    }
    SettingRow {
        id: plainRow
        label: "Plain"
        kind: "item"
    }
    SettingRow {
        id: holdRow         // holds Accept: a tap on release
        label: "Holds"
        kind: "item"
        hasOptions: true
    }
    SettingRow {
        id: optionsRow      // A opens the menu
        label: "Options"
        kind: "item"
        hasOptions: true
        acceptOpensOptions: true
    }
    ChoiceRow {
        id: choiceRow
        label: "Choice"
        options: [{ value: "a", label: "A" }, { value: "b", label: "B" }, { value: "c", label: "C" }]
        value: "a"
    }
    ChoiceRow {
        id: dimmedChoice
        label: "Dimmed"
        dimmed: true
        options: [{ value: "a", label: "A" }, { value: "b", label: "B" }]
        value: "a"
    }
    ToggleRow {
        id: toggleRow
        label: "Toggle"
    }
    SignalSpy { id: toggleSpy; target: toggleRow; signalName: "toggled" }
    SignalSpy { id: dialogSpy; target: dialogButton; signalName: "activated" }
    SignalSpy { id: plainSpy; target: plainRow; signalName: "activated" }
    SignalSpy { id: holdSpy; target: holdRow; signalName: "activated" }
    SignalSpy { id: holdOptionsSpy; target: holdRow; signalName: "optionsRequested" }
    SignalSpy { id: optionsSpy; target: optionsRow; signalName: "optionsRequested" }
    SignalSpy { id: optionsActivatedSpy; target: optionsRow; signalName: "activated" }
    SignalSpy { id: choiceSpy; target: choiceRow; signalName: "edited" }
    SignalSpy { id: blockedSpy; target: dimmedChoice; signalName: "blocked" }

    SignalSpy {
        id: sampledSpy
        target: ArtPalette
        signalName: "sampled"
    }

    TestCase {
        name: "RuyaKitHooks"
        when: windowShown

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
        }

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
            bar.hints = [{ action: "accept", text: "Select" }, { action: "back", text: "Back" }]
            screen.height = 1080
            screen.width = 1920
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

        // --- A held Accept acts once per press (RUY-1592, ControlState.once). keySender sends what a held key
        // sends: a press, auto-repeat presses, a release (QtTest's keyClick cannot set isAutoRepeat).

        // A control that has the focus, with its spy cleared; `keyWindow()` is the window the key goes to.
        function keyWindow() {
            return root.Window.window
        }
        function focused(item, ...spies) {
            item.forceActiveFocus()
            verify(item.activeFocus, "the control has the focus")
            root.leaked = 0
            for (const spy of spies)
                spy.clear()
        }

        function test_a_held_accept_activates_a_dialog_button_once() {
            for (const key of [Qt.Key_Return, Qt.Key_Enter]) {
                focused(dialogButton, dialogSpy)
                hooks.clearCues()
                keySender.hold(keyWindow(), key, 5)
                compare(dialogSpy.count, 1, "five repeats of a held key add nothing")
                compare(root.leaked, 0, "no press or repeat reaches the owner")
                compare(hooks.cues(), ["Select"], "one select cue")
                keySender.hold(keyWindow(), key, 3)
                compare(dialogSpy.count, 2, "a second, distinct press activates again")
            }
        }

        // The repeats alone (a held A that opened the dialog: the press went to the page before) do nothing.
        function test_auto_repeats_alone_do_not_activate_a_dialog_button() {
            focused(dialogButton, dialogSpy)
            keySender.press(keyWindow(), Qt.Key_Return, true)
            keySender.press(keyWindow(), Qt.Key_Return, true)
            keySender.release(keyWindow(), Qt.Key_Return)
            compare(dialogSpy.count, 0)
            compare(root.leaked, 0, "the repeats are taken, not passed on")
            keySender.press(keyWindow(), Qt.Key_Return)
            keySender.release(keyWindow(), Qt.Key_Return)
            compare(dialogSpy.count, 1, "the real press does")
        }

        function test_a_held_accept_activates_a_plain_row_once() {
            focused(plainRow, plainSpy)
            keySender.hold(keyWindow(), Qt.Key_Return, 5)
            compare(plainSpy.count, 1)
            compare(root.leaked, 0)
            keySender.hold(keyWindow(), Qt.Key_Enter, 2)
            compare(plainSpy.count, 2, "a second, distinct press activates again")
        }

        // A row that holds Accept acts on release: a tap once (the repeats are the hold's), never the options.
        function test_a_row_that_holds_accept_is_unchanged() {
            focused(holdRow, holdSpy, holdOptionsSpy)
            keySender.press(keyWindow(), Qt.Key_Return)
            compare(holdSpy.count, 0, "nothing on the press")
            keySender.press(keyWindow(), Qt.Key_Return, true)
            keySender.press(keyWindow(), Qt.Key_Return, true)
            compare(holdSpy.count, 0, "nothing on the repeats")
            keySender.release(keyWindow(), Qt.Key_Return)
            compare(holdSpy.count, 1, "the tap on release")
            compare(holdOptionsSpy.count, 0)
        }

        // A row whose A opens the menu: once on the press, none of the repeats.
        function test_a_held_accept_opens_the_options_once() {
            focused(optionsRow, optionsSpy, optionsActivatedSpy)
            keySender.hold(keyWindow(), Qt.Key_Return, 5)
            compare(optionsSpy.count, 1)
            compare(optionsActivatedSpy.count, 0)
            compare(root.leaked, 0)
            keySender.hold(keyWindow(), Qt.Key_Return, 1)
            compare(optionsSpy.count, 2, "a second, distinct press opens it again")
        }

        // ChoiceRow shares the rule (RUY-1584 asks for the same function): one step per press, one blocked() per
        // press on a dimmed row.
        function test_a_held_accept_steps_a_choice_row_once() {
            focused(choiceRow, choiceSpy)
            keySender.hold(keyWindow(), Qt.Key_Return, 5)
            compare(choiceSpy.count, 1)
            compare(choiceRow.value, "b")
            compare(root.leaked, 0)
            keySender.hold(keyWindow(), Qt.Key_Return, 1)
            compare(choiceRow.value, "c", "a second, distinct press steps again")
            choiceRow.value = "a"
        }

        // A held Return flips a switch once (it used to flip it back and forth for as long as it was held).
        function test_a_held_accept_flips_a_toggle_row_once() {
            focused(toggleRow, toggleSpy)
            keySender.hold(keyWindow(), Qt.Key_Return, 5)
            compare(toggleSpy.count, 1)
            compare(toggleRow.checked, true)
            compare(root.leaked, 0)
            keySender.hold(keyWindow(), Qt.Key_Return, 4)
            compare(toggleSpy.count, 2, "a second, distinct press flips it again")
            compare(toggleRow.checked, false)
        }

        function test_a_held_accept_blocks_a_dimmed_choice_row_once() {
            focused(dimmedChoice, blockedSpy)
            keySender.hold(keyWindow(), Qt.Key_Return, 5)
            compare(blockedSpy.count, 1)
            compare(dimmedChoice.value, "a")
            compare(root.leaked, 0)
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

        // The one table of the button that confirms (06 §11.2; RUY-1788): every row is ruya-inputd's
        // (mapping.rs, Confirm::accept_button), and Glyphs asks it rather than keeping its own.
        function test_the_confirm_table_is_ruya_inputds() {
            const rows = [
                ["xbox", "family", "south"], ["playstation", "family", "south"], ["nintendo", "family", "east"],
                ["generic", "family", "south"], ["8bitdo", "family", "south"], ["", "family", "south"],
                ["xbox", "south", "south"], ["nintendo", "south", "south"],
                ["xbox", "east", "east"], ["playstation", "east", "east"], ["nintendo", "east", "east"],
                ["nintendo", "", "east"], ["xbox", "sideways", "south"]
            ]
            for (const [family, mode, button] of rows) {
                compare(InputSource.acceptPosition(family, mode), button, family + " under " + mode)
                compare(Glyphs.acceptPosition(family, mode), button, "Glyphs: " + family + " under " + mode)
            }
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

        // --- The app-host helpers (RUY-1568).

        // LanguageLoader follows the engine's ThemeSource (tst_ruyakit_hooks.cpp calls follow()): EN to TR
        // installs the host's catalogue and the kit's and retranslates the engine; the default locale is the UI
        // language's. Back to EN restores both.
        function test_the_language_follows_theme_source_and_retranslates() {
            compare(hostString.text, "Library")
            compare(kitString.text, "Midnight")
            compare(Qt.locale().name, "en_US")
            hooks.setLanguage("tr")
            compare(hostString.text, "Kitaplık", "the host's catalogue, retranslated live")
            compare(kitString.text, "Gece yarısı", "the kit's catalogue")
            compare(Qt.locale().name, "tr_TR", "the default locale follows the UI language")
            hooks.setLanguage("en")
            compare(hostString.text, "Library")
            compare(kitString.text, "Midnight")
            compare(Qt.locale().name, "en_US")
        }

        // Format.bytes: SI units, one decimal, a trailing zero decimal dropped, in the UI language.
        function test_format_bytes_in_english_and_turkish() {
            compare(Format.bytes(1500000000), "1.5 GB")
            compare(Format.bytes(32000000000), "32 GB", "a trailing .0 is dropped")
            compare(Format.bytes(18400000000), "18.4 GB")
            compare(Format.bytes(0), "0 bytes")
            compare(Format.bytes(-5), "0 bytes", "a negative size is shown as 0")
            compare(Format.bytes(1023), "1 kB", "1023 B is 1.0 kB (SI)")
            hooks.setLanguage("tr")
            compare(Format.bytes(1500000000), "1,5 GB", "the UI language, not the system's")
            compare(Format.bytes(18400000000), "18,4 GB")
            compare(Format.bytes(32000000000), "32 GB", "a trailing ,0 is dropped")
        }

        // Why a move or a check ended early, the one table the shell and the ROM Manager read (RUY-2298).
        function test_a_job_that_ended_early_says_why() {
            compare(ImportWords.ended("rom-move", "ok", "", 4), "")
            compare(ImportWords.ended("rom-move", "cancelled", "", 1), "Stopped. 1 game was moved.")
            compare(ImportWords.ended("rom-check", "cancelled", "", 3), "Stopped. 3 games were added.")
            compare(ImportWords.ended("rom-move", "failed", "drive-gone", 40), "The drive was unplugged. 40 games were moved.")
            compare(ImportWords.ended("rom-check", "failed", "drive-gone", 0), "The drive was unplugged. 0 games were added.")
            // Every other reason says how many games came across by then, and nothing for none.
            for (const kind of ["rom-move", "rom-check"]) {
                const done = kind === "rom-move" ? " 2 games were moved." : " 2 games were added."
                compare(ImportWords.ended(kind, "failed", "interrupted", 2), "The console was turned off before it was done." + done)
                compare(ImportWords.ended(kind, "failed", "drive-read-only", 2), "The drive can't be written to any more." + done)
                compare(ImportWords.ended(kind, "failed", "collection-failed", 0), "The game library couldn't be saved. Restart the console, then try again.")
            }
            compare(ImportWords.ended("rom-move", "failed", "a-word-of-tomorrow", 2), "The move stopped unexpectedly. Try again. 2 games were moved.")
            compare(ImportWords.ended("rom-check", "failed", "", 0), "The search stopped unexpectedly. Try again.")
            hooks.setLanguage("tr")
            compare(ImportWords.ended("rom-move", "failed", "drive-gone", 1200), "Sürücünün bağlantısı kesildi. 1.200 oyun taşındı.")
            hooks.setLanguage("en")
        }

        // The order of the UI language: ç is a letter of its own in Turkish, after c.
        function test_collator_in_english_and_turkish() {
            const names = ["Dama", "Çay", "cep", "Cep"]
            compare(Collator.ranks(names).join(), "2,0,1,1", "upper and lower case have one place")
            verify(Collator.compare("Çay", "Cep") < 0)
            hooks.setLanguage("tr")
            compare(Collator.ranks(names).join(), "2,1,0,0")
            verify(Collator.compare("Çay", "Cep") > 0)
            compare(Collator.compare("cep", "Cep"), 0)
        }

        function test_numbers_in_names_count_as_numbers_data() {
            return [{ tag: "en" }, { tag: "tr" }]
        }
        function test_numbers_in_names_count_as_numbers(data) {
            hooks.setLanguage(data.tag)
            compare(Collator.ranks(["Mario 10", "Mario 2", "32X", "4X"]).join(), "3,2,1,0")
            verify(Collator.compare("Mario 2", "Mario 10") < 0)
        }

        // Many of one name: every one has the same place, on every run.
        function test_equal_names_have_one_place() {
            const names = Array.from({ length: 200 }, (_, i) => i % 2 ? "Super Mario 64" : "super mario 64")
            compare(Collator.ranks(names), names.map(() => 0))
        }

        // HintShade at 720p and 1080p: full width along the bottom, from spaceXxl above the content's bottom
        // edge (safe area + glyphSize + spaceM), clear through hintShadeMid to the opaque background at the hint
        // bar's top, opaque below; it shows while the bar has hints.
        function test_the_hint_shade_from_the_tokens_at_720p_and_1080p() {
            for (const h of [720, 1080]) {
                screen.height = h
                screen.width = h * 16 / 9
                const u = h / 1080
                const tag = h + "p: "
                verify(shade.visible, tag + "shown with the hints")
                compare(shade.width, screen.width, tag + "full width")
                fuzzyCompare(shade.y + shade.height, screen.height, 0.5, tag + "down to the bottom edge")
                const contentBottom = screen.height - screen.marginY - (Theme.glyphSize + Theme.spaceM) * u
                fuzzyCompare(shade.y, contentBottom - Theme.spaceXxl * u, 0.5, tag + "starts spaceXxl above the content's bottom edge")
                fuzzyCompare(shade.y + shade.solidAt * shade.height, bar.y, 0.5, tag + "solid from the hint bar's top")
                verify(shade.solidAt > 0.2 && shade.solidAt < 1, tag + "with a fade above it: " + shade.solidAt)
                const stops = shade.gradient.stops
                compare(stops.length, 4)
                compare(stops[0].position, 0)
                verify(Qt.colorEqual(stops[0].color, Theme.heroScrimClear), tag + "clear at the top")
                fuzzyCompare(stops[1].position, shade.solidAt * 0.5, 0.0001)
                verify(Qt.colorEqual(stops[1].color, Theme.hintShadeMid), tag + "hintShadeMid halfway")
                compare(stops[2].position, shade.solidAt)
                verify(Qt.colorEqual(stops[2].color, Theme.background), tag + "the background at the bar's top")
                compare(stops[3].position, 1)
                verify(Qt.colorEqual(stops[3].color, Theme.background), tag + "and opaque below")
                compare(Theme.background.a, 1, "the background token is opaque")
                verify(shade.z < bar.z, tag + "under the hint bar")
            }
            bar.hints = []
            verify(!shade.visible, "no hints, no shade")
        }
    }
}
