import QtQuick
import QtTest
import RuyaKit

// RuyaKit's host hooks (ADR-015 A2.3, RUY-1469): tst_ruyakit_hooks.cpp registers a test provider for
// ThemeSource, Sfx and InputSource, as a host does, and hands this file `hooks` to drive them. The
// adapters are read-only for QML; the tokens, the cues and the glyphs follow the providers.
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

    TestCase {
        name: "RuyaKitHooks"
        when: windowShown

        function cleanup() {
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
    }
}
