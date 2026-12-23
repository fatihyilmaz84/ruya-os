import QtQuick
import QtTest
import RuyaShell

// Sound themes, the cue set and the ambient bed (T-227, 02 §5). The checker is tested on the fixture
// folders SoundThemes writes (the same ones scripts/lint-sound-themes.ps1 runs); SoundPlayer is tested through its
// properties and counters: there is nothing to listen to offscreen. The ambient bed and the Settings rows
// are in tst_sound_ui.qml.
Item {
    id: host
    width: 1280
    height: 720

    // ---------------------------------------------------------------- the checker
    TestCase {
        id: checker
        name: "SoundChecker"
        when: windowShown

        property string root: ""

        function initTestCase() {
            root = SoundThemes.fixturesDir()
            verify(root.length > 0, "fixtures written")
        }

        function problemsOf(theme) {
            const r = SoundThemes.check(checker.root + "/" + theme)
            return r.problems.join("\n")
        }

        // One rejected theme: it fails, and for the reason the fixture was made for.
        function rejected(theme, text) {
            const r = SoundThemes.check(checker.root + "/" + theme)
            verify(!r.ok, theme + " must be rejected")
            verify(r.problems.join("\n").includes(text), theme + ": " + r.problems.join("; ") + " (wanted: " + text + ")")
        }

        function test_a_valid_theme_passes() {
            const r = SoundThemes.check(checker.root + "/ok-full")
            verify(r.ok, r.problems.join("; "))
            compare(r.cues, 13)
            verify(r.hasAmbient)
            compare(r.loopStart, 0)
            compare(r.loopEnd, 10000)
            compare(r.name, "Fixture")
            const ogg = SoundThemes.check(checker.root + "/ok-ogg")
            verify(ogg.ok, ogg.problems.join("; "))
            compare(ogg.loopStart, 1000, "an Ogg ambient file is read for its length")
        }

        function test_every_fixture_ends_as_expected() {
            const cases = SoundThemes.fixtureCases()
            verify(cases.length >= 20)
            let passes = 0
            let refusals = 0
            for (const c of cases) {
                const r = SoundThemes.check(checker.root + "/" + c.name)
                compare(r.ok, c.shouldPass, c.name + ": " + r.problems.join("; "))
                if (c.shouldPass) {
                    passes++
                } else {
                    refusals++
                    verify(r.problems.join("\n").includes(c.expect), c.name + ": " + r.problems.join("; "))
                }
            }
            verify(passes >= 4)
            verify(refusals >= 16)
        }

        function test_oversize_cue() { rejected("bad-oversize-cue", "larger than 200 KB") }
        function test_cue_too_long() { rejected("bad-long-cue", "longer than 1.5 s") }
        function test_cue_too_loud() { rejected("bad-loud-cue", "peak above -3 dBFS") }
        function test_cue_sample_rate() { rejected("bad-cue-rate", "sample rate 44100") }
        function test_loop_outside_the_file() { rejected("bad-loop-outside", "not inside the file") }
        function test_loop_too_short() { rejected("bad-loop-short", "shorter than 5 s") }
        function test_unknown_extension() {
            rejected("bad-cue-extension", "unknown extension")
            rejected("bad-ambient-extension", "unknown extension")
        }
        function test_missing_manifest() { rejected("bad-no-manifest", "theme.json is missing") }
        function test_manifest_is_not_json() { rejected("bad-json", "not a JSON object") }
        function test_oversize_ambient() { rejected("bad-ambient-oversize", "larger than 3 MB") }
        function test_not_audio() {
            rejected("bad-cue-not-wav", "not a WAV file")
            rejected("bad-ambient-not-audio", "not a FLAC file")
        }
        function test_flac_frames_must_name_their_sample_rate() {
            // T-321: frames with rate code 0 ("as in STREAMINFO", valid FLAC) play at 0 Hz under Qt 6.11's
            // FFmpeg player: no sound, and "QAudioSink::start: QAudioFormat not valid" several times a second.
            rejected("bad-flac-frame-rate", "do not name their sample rate")
            rejected("bad-flac-no-frames", "has no audio frames")
            const r = SoundThemes.check(checker.root + "/ok-flac-padding")
            verify(r.ok, "a PADDING block before the first frame (past the 4 KB head) is walked: " + r.problems.join("; "))
        }
        function test_path_escaping_the_folder() {
            rejected("bad-escape", "leaves the theme folder")
            rejected("bad-absolute", "not a plain relative path")
        }
        function test_schema_errors() {
            rejected("bad-no-name", "'name'")
            rejected("bad-licence", "SPDX")
            rejected("bad-ambient-gain", "'gain'")
            rejected("bad-cue-missing", "is missing")
        }

        function test_an_unknown_cue_is_a_warning_not_an_error() {
            const r = SoundThemes.check(checker.root + "/ok-unknown-cue")
            verify(r.ok, r.problems.join("; "))
            compare(r.cues, 1, "only the known cue is kept")
            verify(r.warnings.join("\n").includes("fanfare"))
        }

        function test_hostile_wav_chunk_sizes() {
            // A chunk size of 0xFFFFFFF8 once looped forever and 0x80000000 once read out of range.
            rejected("bad-wav-chunk-loop", "a chunk is cut short")
            rejected("bad-wav-chunk-negative", "a chunk is cut short")
            const r = SoundThemes.check(checker.root + "/ok-wav-extra-chunk")
            verify(r.ok, "an honest extra chunk is skipped: " + r.problems.join("; "))
        }

        function test_a_hostile_file_always_gets_a_verdict() {
            // WAV, Ogg and FLAC with every length field of the first 128 bytes set to 0, 1, 0x7fffffff,
            // 0x80000000 and 0xfffffff8, cut and corrupted at every offset: each must come back. The whole set always runs;
            // the only clock is the 60 s hang guard (a case takes a few ms), so a loaded machine cannot fail it.
            const r = SoundThemes.fuzz()
            verify(r.ok, r.problem)
            verify(r.cases > 1500, "cases tried: " + r.cases)
        }

        function test_a_checker_that_does_not_return_fails_at_the_hang_guard() {
            // The first case blocks for good: the run ends at the (short, injected) guard, names the case and
            // stops there instead of waiting for the whole set.
            const r = SoundThemes.fuzz(300, 20000, true)
            verify(!r.ok, "a hung case must fail the run")
            verify(r.problem.includes("wav file, case 0 took more than 300 ms: the checker does not return"), r.problem)
            compare(r.cases, 0, "the run stopped at the hung case")
        }

        function test_granule_and_loop_numbers_that_do_not_fit() {
            // An Ogg granule position of 2^63 - 1, and a loop end of 1e300 ms (clamped before it becomes a
            // 64-bit number: the message shows the clamped value, not whatever the cast happened to give).
            rejected("bad-granule-overflow", "no usable length")
            rejected("bad-loop-overflow", "the loop (0 to 1000000000000000 ms) is not inside the file")
        }

        function test_refusal_message_names_the_problem() {
            // Three refusals, said in plain words (no file name, no path), in English and in Turkish.
            const wanted = {
                "bad-loud-cue": ["A cue is louder than allowed", "Bir arayüz sesi izin verilenden daha yüksek"],
                "bad-long-cue": ["A cue is longer than allowed", "Bir arayüz sesi izin verilenden daha uzun"],
                "bad-loop-short": ["The ambient loop does not fit the file", "Ortam sesi döngüsü dosyaya uymuyor"],
                "bad-ambient-sub-bass": ["The ambient sound is too deep for TV speakers", "Ortam sesi TV hoparlörleri için fazla pes"],
                "bad-ambient-silent": ["The ambient sound is almost silent", "Ortam sesi neredeyse sessiz"],
                "bad-flac-cut-short": ["A sound file is not in a format that can be played", "Bir ses dosyası çalınabilecek biçimde değil"],
            }
            for (const language of ["en", "tr"]) {
                DeviceSettings.language = language
                for (const theme in wanted) {
                    const r = SoundThemes.check(checker.root + "/" + theme)
                    verify(!r.ok, theme)
                    const text = SoundThemeText.describe(r.problems)
                    compare(text, wanted[theme][language === "en" ? 0 : 1], theme + " in " + language)
                    verify(!text.includes("/") && !text.includes(".wav") && !text.includes(".flac"), "no file name: " + text)
                }
            }
            DeviceSettings.language = "en"
            compare(SoundThemeText.describe([]), "", "nothing wrong, nothing said")
        }

        function test_every_refused_fixture_gets_a_specific_message() {
            const fallback = "Something in the theme is not right"
            for (const c of SoundThemes.fixtureCases()) {
                if (c.shouldPass)
                    continue
                const r = SoundThemes.check(checker.root + "/" + c.name)
                const text = SoundThemeText.describe(r.problems)
                verify(text.length > 0 && text !== fallback, c.name + ": " + r.problems[0] + " -> " + text)
            }
        }

        function test_a_folder_that_does_not_exist() {
            verify(!SoundThemes.check(checker.root + "/no-such-theme").ok)
        }

        function test_the_bundled_theme_passes() {
            const r = SoundThemes.check(":/qt/qml/RuyaShell/sounds/dreamglass")
            verify(r.ok, r.problems.join("; "))
            compare(r.cues, 13, "every cue of the contract has a file")
            verify(r.hasAmbient)
            verify(r.loopEnd - r.loopStart >= 60000, "a loop of about a minute or more")
            compare(r.warnings.length, 0)
        }

        function test_the_example_theme_passes() {
            const url = Qt.resolvedUrl("../../samples/sound-theme-example").toString()
            const path = url.replace(/^file:\/\/\/([A-Za-z]:)/, "$1").replace(/^file:\/\//, "")
            const r = SoundThemes.check(path)
            verify(r.ok, path + ": " + r.problems.join("; "))
            compare(r.cues, 13)
            verify(r.hasAmbient)
        }

        // ---- T-330: the bed must be heard on a TV and a 5 cm speaker
        function examplePath() {
            const url = Qt.resolvedUrl("../../samples/sound-theme-example").toString()
            return url.replace(/^file:\/\/\/([A-Za-z]:)/, "$1").replace(/^file:\/\//, "")
        }

        function test_the_shipped_beds_play_on_a_small_speaker() {
            // The T-321 Dreamglass bed had 78 % of its energy below 150 Hz and was silent on the OptiPlex 7080's
            // speaker at a normal volume. The beds now have it between 200 Hz and 4 kHz, at about -22 dBFS.
            for (const p of [":/qt/qml/RuyaShell/sounds/dreamglass", examplePath()]) {
                const r = SoundThemes.check(p)
                verify(r.ok, p + ": " + r.problems.join("; "))
                verify(r.ambientMeasured, p + ": the FLAC bed is decoded and measured")
                // The checker's 4th-order low-pass lets a little of a 220 Hz tone through: the example (A3 at
                // 220 Hz) reads 2.4 %, Dreamglass 0.5 %; the T-321 bed read 69 %.
                verify(r.ambientLowShare < 0.05, p + ": share below 150 Hz " + r.ambientLowShare)
                verify(r.ambientLevel > -26 && r.ambientLevel < -18, p + ": level " + r.ambientLevel + " dBFS")
            }
        }

        function test_a_bed_a_small_speaker_cannot_play_is_refused() {
            rejected("bad-ambient-sub-bass", "100 % of its energy is below 150 Hz (at most 50 %)")
            rejected("bad-ambient-silent", "nearly silent: the loop's median 1 s level is -51 dBFS (at least -40 dBFS)")
            const r = SoundThemes.check(checker.root + "/ok-ambient-some-bass")
            verify(r.ok, "38 % below 150 Hz is still played: " + r.problems.join("; "))
            verify(r.ambientMeasured)
            fuzzyCompare(r.ambientLowShare, 0.384, 0.02)
        }

        function test_damaged_flac_audio_is_refused() {
            rejected("bad-flac-damaged", "the FLAC audio is damaged")
            rejected("bad-flac-cut-short", "ends before the loop does")
        }

        function test_every_stereo_layout_decodes_to_the_same_audio() {
            // Left 440 Hz at 0.3, right 100 Hz at 0.1: a median level of -16.0 dBFS and 9.6 % below 150 Hz, in
            // each channel layout a FLAC encoder may choose (ffmpeg and flac use mid/side for most stereo).
            for (const layout of ["left-right", "left-side", "side-right", "mid-side"]) {
                const r = SoundThemes.check(checker.root + "/ok-flac-" + layout)
                verify(r.ok, layout + ": " + r.problems.join("; "))
                verify(r.ambientMeasured, layout)
                fuzzyCompare(r.ambientLevel, -16.0, 0.2)
                fuzzyCompare(r.ambientLowShare, 0.096, 0.01)
            }
        }

        function test_an_ogg_bed_is_not_measured_and_the_checker_says_so() {
            const r = SoundThemes.check(checker.root + "/ok-ogg")
            verify(r.ok, r.problems.join("; "))
            verify(!r.ambientMeasured)
            verify(r.warnings.join("\n").includes("an Ogg ambient is not decoded"), r.warnings.join("; "))
        }
    }

    // ---------------------------------------------------------------- the cues
    TestCase {
        id: cues
        name: "SoundCues"
        when: windowShown

        SignalSpy { id: importSpy; target: SoundThemes; signalName: "importFinished" }

        readonly property var names: [
            ["navigate", "navigate", "navigateCount", "navigateEffect"],
            ["select", "select", "selectCount", "selectEffect"],
            ["back", "back", "backCount", "backEffect"],
            ["error", "error", "errorCount", "errorEffect"],
            ["notification", "notification", "notificationCount", "notificationEffect"],
            ["warning", "warning", "warningCount", "warningEffect"],
            ["open", "open", "openCount", "openEffect"],
            ["close", "close", "closeCount", "closeEffect"],
            ["page", "page", "pageCount", "pageEffect"],
            ["volume", "volume", "volumeCount", "volumeEffect"],
            ["startup", "startup", "startupCount", "startupEffect"],
            ["toggle-on", "toggleOn", "toggleOnCount", "toggleOnEffect"],
            ["toggle-off", "toggleOff", "toggleOffCount", "toggleOffEffect"],
        ]

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            Audio.mockReset()
            SoundThemes.mockReset()
            DeviceSettings.soundTheme = "dreamglass"
            IdleClock.reset()
            tryVerify(() => Audio.channelVolumes.ui === 100)
            tryCompare(SoundPlayer, "ducking", false, 3000)
        }

        function cleanup() {
            IdleClock.reset()
            DeviceSettings.soundTheme = "dreamglass"
        }

        function test_every_cue_plays_through_the_theme() {
            tryCompare(SoundThemes, "activeId", "dreamglass")
            for (const n of cues.names) {
                const url = SoundPlayer.themeCues[n[0]]
                verify(url !== undefined && url.endsWith("/dreamglass/" + n[0] + ".wav"), n[0] + " comes from the theme: " + url)
                const effect = SoundPlayer[n[3]]
                tryVerify(() => effect.source.toString() === url, 2000, n[0] + " effect follows the theme")
                const count = SoundPlayer[n[2]]
                const played = SoundPlayer.playedCount
                SoundPlayer[n[1]]()
                compare(SoundPlayer[n[2]], count + 1, n[0] + " counter")
                compare(SoundPlayer.playedCount, played + 1, n[0] + " sounded")
            }
        }

        // The stream behind the cues (CueMixer, CueOutput; tst_main.cpp).
        function test_the_cue_stream() {
            compare(cueMixerCheck, "")
        }

        function test_the_cue_stream_lives_and_dies_on_its_thread() {
            compare(cueOutputCheck.run(), "")
        }

        function test_a_stalled_output_plays_late_and_never_old() {
            compare(cueOutputCheck.stall(), "")
        }

        function test_a_changed_output_leaves_nothing_behind() {
            compare(cueOutputCheck.outputChange(), "")
        }

        function test_a_sound_cue_is_heard() {
            compare(cueOutputCheck.soundCue(), "")
        }

        function test_the_toggle_cue_follows_the_direction() {
            const on = SoundPlayer.toggleOnCount
            const off = SoundPlayer.toggleOffCount
            Sfx.toggled(true)
            Sfx.toggled(false)
            Sfx.toggled(false)
            compare(SoundPlayer.toggleOnCount, on + 1)
            compare(SoundPlayer.toggleOffCount, off + 2)
        }

        function test_the_ui_channel_scales_every_cue() {
            Audio.setChannelVolume("ui", 50)
            tryCompare(SoundPlayer, "gain", 0.5)
            for (const n of cues.names) {
                const base = n[0] === "navigate" ? 0.6 : (n[0] === "volume" ? 0.8 : 1)
                const effect = SoundPlayer[n[3]]
                tryVerify(() => Math.abs(effect.volume - base * 0.5) < 0.001, 2000, n[0] + " volume")
            }
        }

        function test_the_duck_is_held_for_the_length_of_the_cue() {
            verify(SoundThemes.cueMs.startup > 1000, "the checker measured the start-up cue: " + SoundThemes.cueMs.startup)
            verify(SoundThemes.cueMs.navigate < SoundThemes.duckMs)
            SoundPlayer.startup()
            compare(SoundPlayer.duckTimer.interval, SoundThemes.cueMs.startup, "held as long as the cue")
            Sfx.navigate()
            compare(SoundPlayer.duckTimer.interval, SoundThemes.duckMs, "a short cue holds for the minimum")
            tryCompare(SoundPlayer, "ducking", false, 4000)
        }

        function test_gain_zero_is_silent() {
            Audio.setChannelVolume("ui", 0)
            tryCompare(SoundPlayer, "gain", 0)
            tryCompare(SoundPlayer.selectEffect, "volume", 0)
            const played = SoundPlayer.playedCount
            const ducks = SoundPlayer.duckCount
            const selects = SoundPlayer.selectCount
            Sfx.select()
            compare(SoundPlayer.selectCount, selects + 1, "the request is counted")
            compare(SoundPlayer.playedCount, played, "but nothing sounds")
            compare(SoundPlayer.duckCount, ducks, "and the ambient bed is not lowered for a cue nobody hears")
        }

        function test_reduced_motion_does_not_silence_sound() {
            DeviceSettings.reducedMotion = true
            tryCompare(Theme, "reducedMotion", true)
            const played = SoundPlayer.playedCount
            Sfx.select()
            compare(SoundPlayer.playedCount, played + 1)
            DeviceSettings.reducedMotion = false
        }

        function test_silent_while_the_screen_is_covered() {
            for (const stage of ["saver", "off", "sleep"]) {
                IdleClock.stage = stage
                verify(SoundPlayer.quiet, stage)
                const played = SoundPlayer.playedCount
                const selects = SoundPlayer.selectCount
                Sfx.select()
                compare(SoundPlayer.selectCount, selects + 1)
                compare(SoundPlayer.playedCount, played, "no cue under the " + stage + " stage")
            }
            IdleClock.stage = "active"
            const played = SoundPlayer.playedCount
            Sfx.select()
            compare(SoundPlayer.playedCount, played + 1)
        }

        function test_a_cue_asks_the_bed_to_duck() {
            const ducks = SoundPlayer.duckCount
            Sfx.back()
            compare(SoundPlayer.duckCount, ducks + 1)
            verify(SoundPlayer.ducking)
            tryCompare(SoundPlayer, "ducking", false, 3000)
        }

        function test_a_missing_cue_falls_back_to_the_bundled_theme() {
            importSpy.clear()
            SoundThemes.mockPrepareDrive()
            SoundThemes.refresh(["/run/media/mock/Ruya Stick"])
            tryVerify(() => SoundThemes.themes.filter(t => t.kind === "drive").length === 2, 5000)
            const plain = SoundThemes.themes.find(t => t.kind === "drive" && t.name === "Plain" && t.id.endsWith("/Plain"))
            verify(plain, "the partial theme is listed")
            SoundThemes.importTheme(plain.path)
            tryCompare(importSpy, "count", 1, 5000)
            compare(importSpy.signalArguments[0][0], "ok")
            compare(importSpy.signalArguments[0][1], "user:Plain")
            DeviceSettings.soundTheme = "user:Plain"
            tryCompare(SoundThemes, "activeId", "user:Plain")
            verify(!SoundThemes.selectedBroken)
            verify(SoundThemes.cues.select.includes("/Plain/select.wav"), "the theme's own cue plays")
            verify(SoundThemes.cues.back.includes("/Plain/sub/back.wav"), "also from a sub-folder")
            verify(SoundThemes.cues.navigate.includes("/dreamglass/navigate.wav"), "a cue the theme lacks comes from the bundled one")
            compare(SoundThemes.ambientUrl, "", "a theme without ambient has none")
            const url = SoundThemes.cues.select
            tryVerify(() => SoundPlayer.selectEffect.source.toString() === url, 2000, "SoundPlayer follows")
        }

        function test_a_broken_theme_leaves_the_bundled_one_active() {
            DeviceSettings.soundTheme = "user:Nothing"
            tryCompare(SoundThemes, "selectedBroken", true)
            compare(SoundThemes.activeId, "dreamglass")
            verify(SoundThemes.cues.select.includes("/dreamglass/select.wav"))
            verify(SoundThemes.ambientUrl.includes("/dreamglass/ambient.flac"))
            DeviceSettings.soundTheme = "dreamglass"
            tryCompare(SoundThemes, "selectedBroken", false)
        }

        function test_a_drive_theme_that_fails_the_checker_is_listed_nowhere() {
            SoundThemes.mockPrepareDrive()
            SoundThemes.refresh(["/run/media/mock/Ruya Stick"])
            tryVerify(() => SoundThemes.driveProblems.length === 1, 5000)
            compare(SoundThemes.driveProblems[0].folder, "Broken")
            verify(SoundThemes.driveProblems[0].problem.includes("not a JSON object"))
            compare(SoundThemes.driveProblems[0].problems.length, 1)
            compare(SoundThemes.driveProblems[0].id, "drive:Ruya Stick/Broken")
            verify(!SoundThemes.themes.some(t => t.id.endsWith("/Broken")))
        }

        // A drive theme with this many files and bytes in all (the mock stick), listed and tried; the answer of
        // importTheme. A copy is made of at most 100 files and 12 MB: exactly that much is fine, one more is not.
        function importWith(folder, files, bytes) {
            importSpy.clear()
            SoundThemes.mockPrepareDrive()
            verify(SoundThemes.mockAddDriveTheme(folder, files, bytes), "the test theme is written")
            SoundThemes.refresh(["/run/media/mock/Ruya Stick"])
            tryVerify(() => SoundThemes.themes.some(t => t.kind === "drive" && t.id.endsWith("/" + folder)), 5000, folder + " is listed")
            SoundThemes.importTheme(SoundThemes.themes.find(t => t.kind === "drive" && t.id.endsWith("/" + folder)).path)
            tryCompare(importSpy, "count", 1, 20000)
            return importSpy.signalArguments[0]
        }

        function test_import_at_the_limits() {
            const answer = importWith("AtLimits", SoundThemes.maxCopyFiles, SoundThemes.maxCopyMb * 1024 * 1024)
            compare(answer[0], "ok", "exactly 100 files and exactly 12 MB are accepted")
            compare(answer[1], "user:AtLimits")
            verify(SoundThemes.themes.some(t => t.id === "user:AtLimits"))
        }

        function test_import_over_the_limits() {
            compare(SoundThemes.maxCopyFiles, 100)
            compare(SoundThemes.maxCopyMb, 12)
            let answer = importWith("TooManyFiles", SoundThemes.maxCopyFiles + 1, 100000)
            compare(answer[0], "too-many-files", "101 files")
            verify(!SoundThemes.themes.some(t => t.id === "user:TooManyFiles"), "nothing is left behind")
            answer = importWith("TooLarge", 6, SoundThemes.maxCopyMb * 1024 * 1024 + 1)
            compare(answer[0], "too-large", "12 MB and one byte")
            verify(!SoundThemes.themes.some(t => t.id === "user:TooLarge"))
        }

        function test_only_a_copy_can_be_removed() {
            importSpy.clear()
            SoundThemes.mockPrepareDrive()
            SoundThemes.refresh(["/run/media/mock/Ruya Stick"])
            tryVerify(() => SoundThemes.themes.filter(t => t.kind === "drive").length === 2, 5000)
            const plain = SoundThemes.themes.find(t => t.kind === "drive" && t.id.endsWith("/Plain"))
            SoundThemes.importTheme(plain.path)
            tryCompare(importSpy, "count", 1, 5000)
            // (the path as a string now: an entry found in the list reads from the list, which changes)
            const copyPath = SoundThemes.themes.find(t => t.id === "user:Plain").path
            verify(SoundThemes.check(copyPath).ok)
            verify(!SoundThemes.removeTheme("dreamglass"), "the bundled theme stays")
            verify(!SoundThemes.removeTheme(plain.id), "a theme on a drive is not ours to delete")
            verify(!SoundThemes.removeTheme("user:../x"), "an id with a path")
            verify(!SoundThemes.removeTheme("user:Nothing"), "a copy that does not exist")
            verify(SoundThemes.check(copyPath).ok, "still there")
            DeviceSettings.soundTheme = "user:Plain"
            tryCompare(SoundThemes, "activeId", "user:Plain")
            verify(SoundThemes.removeTheme("user:Plain"))
            compare(SoundThemes.selectedId, "dreamglass", "the chosen copy is gone: the bundled theme is chosen")
            compare(SoundThemes.activeId, "dreamglass")
            verify(!SoundThemes.themes.some(t => t.id === "user:Plain"))
            verify(!SoundThemes.check(copyPath).ok, "the folder is gone")
            DeviceSettings.soundTheme = "dreamglass"
        }

        function test_only_a_listed_drive_theme_is_copied() {
            importSpy.clear()
            SoundThemes.importTheme("C:/Windows")
            tryCompare(importSpy, "count", 1)
            compare(importSpy.signalArguments[0][0], "unknown")
        }

        function test_the_settings_are_validated() {
            DeviceSettings.soundTheme = "../evil"
            compare(DeviceSettings.soundTheme, "dreamglass", "an id with a path is refused")
            DeviceSettings.soundTheme = "user:ok-1"
            compare(DeviceSettings.soundTheme, "user:ok-1")
            DeviceSettings.soundTheme = "dreamglass"
        }
    }
}
