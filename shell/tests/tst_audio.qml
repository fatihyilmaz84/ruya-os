import QtQuick
import QtTest
import RuyaShell
import "SettingsNav.js" as SettingsNav

// Audio: the output policy (hot-plug), Settings -> Audio, the channel volumes and the volume
// keys. Driven with controller/media keys only, against the mock backend. Signs in as "Ada"
// (p2, no PIN). The mock is reset before every test.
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
        name: "Audio"
        when: windowShown

        property Shell shell: null

        function find(name) { return findChild(tc.shell, name) }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            Audio.mockReset()
            tryCompare(Audio, "output", "hdmi-0")
            tryCompare(Audio, "volume", 50)
            tryCompare(Audio, "muted", false)
            tryVerify(() => Audio.channelVolumes.ui === 100)
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            tryVerify(() => find("profileList").activeFocus, 2000, "picker has focus on start")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(Profiles, "activeProfile", "p2")
            tryVerify(() => find("homePlay").activeFocus, 2000, "Play takes focus after sign-in")
            clearToasts()
        }

        function cleanup() {
            DeviceSettings.language = "en"
            Notifications.durationMs = Theme.toastMs
            clearToasts()
        }

        function clearToasts() {
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }

        function toastTexts() {
            const out = []
            for (let i = 0; i < Notifications.model.count; ++i)
                out.push(Notifications.model.get(i).text)
            return out
        }

        function openAudioPane() {
            keyClick(Qt.Key_Up)                          // the section nav
            for (let i = 0; i < 5; ++i)
                keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)                      // Settings
            tryCompare(tc.shell, "currentPage", "settings")
            const list = find("categoryList")
            tryVerify(() => list.activeFocus, 2000, "category list has focus")
            SettingsNav.select(tc, "audio")
            keyClick(Qt.Key_Right)
            tryVerify(() => find("paneAudio").visible)
            tryVerify(() => find("rowOutput").activeFocus, 2000, "the output takes focus")
        }

        function test_initial_state() {
            compare(Audio.sinks.length, 2)
            compare(Audio.sinks[0].id, "hdmi-0")
            compare(Audio.sinks[0].kind, "hdmi")
            verify(Audio.sinks[0].isDefault)
            compare(Audio.sinks[1].id, "analog-0")
            compare(Audio.sinks[1].kind, "analog")
            verify(!Audio.sinks[1].isDefault)
            compare(Audio.channelVolumes.ui, 100)
            compare(Audio.channelVolumes.ambient, 100)
            compare(Audio.channelVolumes.media, 100)
            compare(toastTexts().length, 0, "the initial read is not a change: no toast")
        }

        function test_hotplug_policy() {
            verify(Audio.mockPlug("usb-headset"))
            tryCompare(Audio, "output", "usb-headset")
            compare(Audio.outputName, "USB headset")
            tryVerify(() => tc.toastTexts().includes("Sound moved to USB headset"), 2000, "a toast names the output")
            compare(Audio.sinks.length, 3)

            verify(Audio.mockPlug("bt-headphones"))     // the most recent headset wins
            tryCompare(Audio, "output", "bt-headphones")
            tryVerify(() => tc.toastTexts().includes("Sound moved to BT headphones"))

            Audio.mockUnplug("usb-headset")             // not the default: nothing changes
            tryVerify(() => Audio.sinks.length === 3)
            compare(Audio.output, "bt-headphones")

            Audio.mockUnplug("bt-headphones")           // the default left: back to HDMI
            tryCompare(Audio, "output", "hdmi-0")
            tryVerify(() => tc.toastTexts().includes("Sound moved to TV (HDMI)"))
            compare(Audio.sinks.length, 2)
            verify(!Audio.mockPlug("no-such-device"))
        }

        function test_unplug_returns_to_previous_default() {
            choose("analog-0")
            Audio.mockPlug("usb-headset")
            tryCompare(Audio, "output", "usb-headset")
            Audio.mockUnplug("usb-headset")
            tryCompare(Audio, "output", "analog-0", 2000, "the previous default, not the first output")
        }

        function test_unknown_sink_is_refused() {
            const spy = createTemporaryObject(spyComponent, host, { target: Audio, signalName: "setOutputFinished" })
            Audio.setOutput("nope")
            tryCompare(spy, "count", 1)
            compare(spy.signalArguments[0][1], "unknown-output")
            compare(Audio.output, "hdmi-0")
        }

        // T-322: the outputs of the cards, the player's choice and the test sound, over the same
        // contract the service speaks (ListOutputs, SetOutput, TestOutput).
        function test_outputs_list_choose_and_test() {
            tryVerify(() => Audio.outputs.length === 3)
            compare(Audio.outputs[0].id, "hdmi-0")
            compare(Audio.outputs[0].kind, "hdmi")
            verify(Audio.outputs[0].isDefault)
            verify(Audio.outputs[0].active)
            compare(Audio.outputs[1].kind, "speaker")
            compare(Audio.outputs[2].id, "headphones-0")
            compare(Audio.outputs[2].available, "no")
            verify(!Audio.outputs[2].active)
            verify(Audio.outputs.every(o => !o.isSaved), "nothing chosen yet")

            const choose = createTemporaryObject(spyComponent, host, { target: Audio, signalName: "setOutputFinished" })
            Audio.setOutput("analog-0")
            tryCompare(choose, "count", 1)
            compare(choose.signalArguments[0][1], "ok")
            tryCompare(Audio, "output", "analog-0")
            tryCompare(Audio, "outputPending", true)
            verify(Audio.outputs.every(o => !o.isSaved), "on trial, not chosen")
            Audio.keepOutput()
            tryVerify(() => Audio.outputs.find(o => o.id === "analog-0").isSaved)
            verify(Audio.outputs.find(o => o.id === "analog-0").isDefault)

            // A tone does not move the default or the choice.
            const test = createTemporaryObject(spyComponent, host, { target: Audio, signalName: "testOutputFinished" })
            Audio.testOutput("hdmi-0")
            tryCompare(test, "count", 1)
            compare(test.signalArguments[0][1], "ok")
            compare(Audio.output, "analog-0")
            verify(!Audio.outputs.find(o => o.id === "hdmi-0").isSaved)

            // The empty jack has no sink yet; an unknown id is refused.
            Audio.testOutput("headphones-0")
            tryCompare(test, "count", 2)
            compare(test.signalArguments[1][1], "inactive")
            Audio.setOutput("nope")
            tryCompare(choose, "count", 2)
            compare(choose.signalArguments[1][1], "unknown-output")

            Audio.resetOutputChoice()
            tryVerify(() => Audio.outputs.every(o => !o.isSaved))
        }

        Component { id: spyComponent; SignalSpy {} }

        // The player's choice in one step: the switch, and Keep.
        function choose(id) {
            Audio.setOutput(id)
            tryCompare(Audio, "output", id)
            tryCompare(Audio, "outputPending", true)
            Audio.keepOutput()
            tryCompare(Audio, "outputPending", false)
        }

        function entry(id) { return find("outputPickerEntry_" + id) }
        // Settings > Audio > Output: the list is open and stands on the output in use.
        function openOutputList() {
            openAudioPane()
            keyClick(Qt.Key_Return)
            tryVerify(() => entry(Audio.output)?.activeFocus === true, 2000, "the list stands on the output in use")
        }
        // Down to the speaker, Accept, and the question is up.
        function pickSpeaker() {
            openOutputList()
            keyClick(Qt.Key_Down)
            tryVerify(() => entry("analog-0").activeFocus)
            keyClick(Qt.Key_Return)
            tryCompare(find("outputConfirm"), "shown", true)
        }

        // Only what can be used, the one in use marked; both follow a change while the list is open.
        function test_output_list_marks_the_current_one() {
            openOutputList()
            compare(find("outputPicker").entries.map(e => e.key), ["hdmi-0", "analog-0"], "the empty jack is not offered")
            compare(entry("hdmi-0").value, "Current")
            verify(entry("hdmi-0").current && entry("hdmi-0").kind === "item")
            compare(entry("analog-0").value, "")
            verify(!entry("analog-0").current)
            Audio.mockPlug("usb-headset")
            tryVerify(() => entry("usb-headset")?.current === true, 2000, "a headset comes into the open list")
            verify(!entry("hdmi-0").current)
            tryVerify(() => entry("hdmi-0").activeFocus, 2000, "the place stays")
            Audio.mockUnplug("usb-headset")
            tryVerify(() => entry("usb-headset") === null && entry("hdmi-0").current)
            tryVerify(() => entry("hdmi-0").activeFocus)
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("rowOutput").activeFocus, 2000, "Back closes the list, on its row")
            compare(find("rowOutput").value, "TV (HDMI)")
        }

        function test_an_entry_that_goes_while_the_list_stands_on_it() {
            Audio.mockPlug("usb-headset")
            tryCompare(Audio, "output", "usb-headset")
            openOutputList()
            Audio.mockUnplug("usb-headset")
            tryVerify(() => entry("hdmi-0").activeFocus, 2000, "the list goes to the output in use")
        }

        function test_choosing_an_output_asks_and_keep_makes_it_the_choice() {
            const spy = createTemporaryObject(spyComponent, host, { target: Audio, signalName: "setOutputFinished" })
            pickSpeaker()
            tryCompare(spy, "count", 1)
            compare(spy.signalArguments[0][0], "analog-0")
            compare(spy.signalArguments[0][1], "ok")
            compare(Audio.output, "analog-0", "the sound is there already")
            compare(find("outputConfirmTitle").text, "Do you hear the sound?")
            compare(find("outputConfirmLine").text, "Analog output")
            verify(/goes back to TV \(HDMI\) in 1[45] seconds/.test(find("outputConfirmDetail").text), find("outputConfirmDetail").text)
            verify(find("outputRevert").activeFocus, "a blind Accept goes back")
            verify(!toastTexts().some(t => t.startsWith("Sound moved")), "the question says it, no toast")
            tryCompare(find("outputConfirm"), "acceptReady", true)
            keyClick(Qt.Key_Right)
            verify(find("outputKeep").activeFocus)
            keyClick(Qt.Key_Return)
            tryCompare(find("outputConfirm"), "shown", false)
            tryVerify(() => find("rowOutput").activeFocus, 2000, "back on the row")
            compare(find("rowOutput").value, "Analog output")
            verify(Audio.outputs.find(o => o.id === "analog-0").isSaved)
            compare(toastTexts().length, 0)
        }

        function test_accept_right_after_the_list_answers_nothing() {
            pickSpeaker()
            keyClick(Qt.Key_Return)
            verify(find("outputConfirm").shown && Audio.outputPending, "inside the grace time")
        }

        function pickTv() {
            choose("analog-0")
            openOutputList()
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Return)
            tryCompare(find("outputConfirm"), "shown", true)
            compare(Audio.output, "hdmi-0")
        }

        // Back is no answer: nothing is marked, and the saved output stays saved.
        function test_back_goes_back_without_a_verdict() {
            pickTv()
            keyClick(Qt.Key_Escape)                      // at once, inside the grace time
            tryCompare(find("outputConfirm"), "shown", false)
            tryCompare(Audio, "output", "analog-0")
            tryVerify(() => toastTexts().includes("Sound back on Analog output"))
            verify(Audio.outputs.every(o => !o.noSound))
            verify(Audio.outputs.find(o => o.id === "analog-0").isSaved)
        }

        // The way back is refused: the question says so, stays, and can still be answered.
        function test_the_question_stays_until_the_sound_is_back() {
            pickTv()
            const closed = createTemporaryObject(spyComponent, host, { target: find("outputConfirm"), signalName: "closed" })
            Audio.mockRefuseReturn(true)
            keyClick(Qt.Key_Escape)
            tryCompare(find("outputConfirmDetail"), "text", "The sound could not go back to Analog output yet.")
            wait(100)
            verify(find("outputConfirm").shown && Audio.output === "hdmi-0", "the sound is still there")
            compare(closed.count, 0, "not even for a moment")
            compare(toastTexts().length, 0, "nothing is told that is not so")
            Audio.mockRefuseReturn(false)
            tryCompare(find("outputConfirm"), "shown", false)
            tryCompare(Audio, "output", "analog-0")
            tryVerify(() => toastTexts().includes("Sound back on Analog output"))
        }

        function test_a_refused_way_back_can_still_be_kept() {
            pickTv()
            const detail = find("outputConfirmDetail")
            Audio.mockRefuseReturn(true)
            Audio.mockExpireOutput()
            tryCompare(Audio, "pendingSecondsLeft", 0)
            verify(find("outputConfirm").shown)
            tryCompare(detail, "text", "The sound goes back to Analog output.")
            tryCompare(detail, "text", "The sound could not go back to Analog output yet.", 5000)
            tryCompare(find("outputConfirm"), "acceptReady", true)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(find("outputConfirm"), "shown", false)
            tryVerify(() => Audio.outputs.find(o => o.id === "hdmi-0").isSaved)
            // The next question begins with its own sentence.
            Audio.mockRefuseReturn(false)
            Audio.setOutput("analog-0")
            tryCompare(find("outputConfirm"), "shown", true)
            verify(/^If you do nothing, the sound goes back to TV \(HDMI\)/.test(detail.text), detail.text)
        }

        // Nobody is there to answer: the question is not left over "Who's playing?".
        function test_a_refused_way_back_does_not_stay_over_the_picker() {
            pickTv()
            Audio.mockRefuseReturn(true)
            Profiles.lock()
            tryCompare(find("outputConfirm"), "shown", false)
            tryVerify(() => find("profileList").activeFocus)
            verify(Audio.outputPending)
        }

        function test_a_missed_microphone_shows_with_the_next_report() {
            compare(Audio.inputs.length, 1)
            Audio.mockPlugInputUnseen("usb-mic")
            compare(Audio.inputs.length, 1)
            Audio.setVolume(40)
            tryCompare(Audio.inputs, "length", 2)
        }

        function test_no_sound_marks_an_hdmi_output_and_keep_lifts_it() {
            pickTv()
            compare(find("outputRevert").text, "No sound")
            compare(find("outputKeep").text, "I hear it")
            tryCompare(find("outputConfirm"), "acceptReady", true)
            keyClick(Qt.Key_Return)
            tryCompare(find("outputConfirm"), "shown", false)
            tryCompare(Audio, "output", "analog-0")
            tryVerify(() => toastTexts().includes("Sound back on Analog output"))
            verify(!toastTexts().some(t => t.startsWith("Sound moved")), "said once")
            tryVerify(() => find("rowOutput").activeFocus)
            keyClick(Qt.Key_Return)
            tryVerify(() => entry("hdmi-0")?.value === "No sound heard", 2000, "the list remembers")
            keyClick(Qt.Key_Escape)
            choose("hdmi-0")
            tryVerify(() => Audio.outputs.every(o => !o.noSound), 2000, "kept: it has sound")
        }

        function test_no_answer_goes_back_with_a_toast() {
            pickSpeaker()
            Audio.mockExpireOutput()
            tryCompare(find("outputConfirm"), "shown", false)
            tryCompare(Audio, "output", "hdmi-0")
            tryVerify(() => toastTexts().includes("Sound back on TV (HDMI)"))
            verify(Audio.outputs.every(o => !o.isSaved && !o.noSound), "no answer records nothing")
        }

        function test_a_headset_is_not_asked_about_and_ends_the_question() {
            pickSpeaker()
            Audio.mockPlug("usb-headset")
            tryCompare(find("outputConfirm"), "shown", false)
            tryCompare(Audio, "output", "usb-headset")
            tryVerify(() => toastTexts().includes("Sound moved to USB headset"))
            verify(!Audio.outputPending)
        }

        function test_another_profile_does_not_get_the_question() {
            pickSpeaker()
            Profiles.lock()
            tryCompare(Audio, "output", "hdmi-0", 2000, "the sound goes back")
            tryCompare(find("outputConfirm"), "shown", false)
            tryVerify(() => find("profileList").activeFocus)
            verify(Audio.outputs.every(o => !o.noSound), "nobody said that nothing was heard")
        }

        // A shell that starts again during the question, or a change made with nobody signed in.
        function test_with_nobody_signed_in_a_change_goes_back() {
            Profiles.lock()
            tryVerify(() => find("profileList").activeFocus)
            const back = createTemporaryObject(spyComponent, host, { target: Audio, signalName: "outputWentBack" })
            Audio.setOutput("analog-0")
            tryCompare(back, "count", 1)
            tryCompare(Audio, "outputPending", false)
            tryCompare(Audio, "output", "hdmi-0")
            verify(!find("outputConfirm").shown && find("profileList").activeFocus)
        }

        function test_guide_does_nothing_over_the_question() {
            pickSpeaker()
            keyClick(Qt.Key_HomePage)
            wait(50)
            verify(!find("systemPanel").open && find("outputConfirm").shown)
        }

        // The output in use, picked again, is only remembered.
        function test_the_output_in_use_is_kept_without_a_question() {
            openOutputList()
            keyClick(Qt.Key_Return)
            tryVerify(() => Audio.outputs.find(o => o.id === "hdmi-0").isSaved)
            verify(!Audio.outputPending && !find("outputConfirm").shown)
        }

        function test_a_chosen_output_is_audible() {
            Audio.mockSilenceOutput("analog-0", true, 3)
            Audio.setOutput("analog-0")
            tryCompare(Audio, "output", "analog-0")
            compare(Audio.muted, false)
            compare(Audio.volume, 30)
        }

        // RUY-1626: the shell showed "Speakers" for 12 minutes while the sound went to the TV: a change it was not
        // told of. Any later report puts that right.
        function test_a_missed_change_of_output_shows_with_the_next_report() {
            Audio.mockMoveUnseen("analog-0")
            wait(50)
            compare(Audio.output, "hdmi-0", "set up: the shell does not know")
            Audio.mockSetPlaying(true)
            tryCompare(Audio, "output", "analog-0")
            verify(Audio.sinks.find(k => k.id === "analog-0").isDefault)
        }

        function test_a_failed_list_is_read_again_with_the_next_report() {
            Audio.mockFailLists(1)
            Audio.mockPlug("usb-headset")
            wait(50)
            compare(Audio.output, "hdmi-0", "set up: the read failed")
            Audio.mockSetPlaying(true)
            tryCompare(Audio, "output", "usb-headset")
        }

        function test_opening_the_pane_reads_the_output_again() {
            Audio.mockMoveUnseen("analog-0")
            openAudioPane()
            tryCompare(find("rowOutput"), "value", "Analog output")
        }

        function test_test_sound_row_plays_on_the_output_in_use() {
            openAudioPane()
            const spy = createTemporaryObject(spyComponent, host, { target: Audio, signalName: "testOutputFinished" })
            keyClick(Qt.Key_Down)
            tryVerify(() => find("rowTestSound").activeFocus)
            compare(find("rowTestSound").kind, "action")
            keyClick(Qt.Key_Return)
            tryCompare(spy, "count", 1)
            compare(spy.signalArguments[0][0], "hdmi-0")
            verify(!Audio.outputPending, "a test sound asks nothing")
        }

        function test_an_inactive_but_available_output_can_be_chosen() {
            Audio.mockSetJackPlugged(true)
            const spy = createTemporaryObject(spyComponent, host, { target: Audio, signalName: "setOutputFinished" })
            openOutputList()
            tryVerify(() => entry("headphones-0") !== null, 2000, "a plug is in: offered")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            tryVerify(() => entry("headphones-0").activeFocus)
            keyClick(Qt.Key_Return)
            tryCompare(spy, "count", 1)
            compare(spy.signalArguments[0][0], "headphones-0")
            compare(spy.signalArguments[0][1], "inactive")
            tryVerify(() => tc.toastTexts().includes("Could not switch the audio output"))
            verify(!find("outputConfirm").shown)
        }

        function test_pane_follows_hotplug() {
            openAudioPane()
            compare([find("rowOutput").kind, find("rowOutput").iconName], ["page", "volume_up"])
            Audio.mockPlug("bt-headphones")
            tryCompare(find("rowOutput"), "value", "BT headphones")
            compare(find("rowOutput").iconName, "bluetooth")
            Audio.mockUnplug("bt-headphones")
            tryCompare(find("rowOutput"), "value", "TV (HDMI)")
            verify(find("rowOutput").activeFocus)
        }

        // Muted or at 0, the tray says so on every page for as long as it lasts.
        function test_the_tray_shows_that_nothing_can_be_heard() {
            const glyph = find("traySilent")
            const width = find("statusTray").width
            verify(!glyph.visible)
            Audio.setMuted(true)
            tryVerify(() => glyph.visible)
            compare(glyph.name, "volume_off")
            compare(glyph.Accessible.name, "Muted")
            tryVerify(() => find("statusTray").width > width)
            Audio.setMuted(false)
            tryVerify(() => !glyph.visible)
            Audio.setVolume(0)
            tryVerify(() => glyph.visible)
            compare(glyph.Accessible.name, "The volume is 0")
            openAudioPane()
            verify(glyph.visible, "on a page too")
            Audio.setVolume(5)
            tryVerify(() => !glyph.visible)
        }

        // No sound card, or one that is starting again: no stale name, and no test on nothing.
        function test_no_output_is_said_and_the_list_closes() {
            openAudioPane()
            const row = find("rowOutput")
            verify(row.activeFocus)
            keyClick(Qt.Key_Return)
            tryVerify(() => find("outputPicker")?.shown === true)
            Audio.mockUnplug("hdmi-0")
            Audio.mockUnplug("analog-0")
            tryCompare(row, "value", "No sound output")
            tryVerify(() => !find("outputPicker").shown && row.activeFocus)
            compare([row.kind, row.iconName], ["info", "volume_off"])
            verify(!find("rowTestSound").visible)
            verify(find("traySilent").visible)
            compare(find("traySilent").Accessible.name, "No sound output")
            keyClick(Qt.Key_Return)
            verify(!find("outputPicker").shown, "nothing to open")
        }

        function test_sliders_and_mute_in_pane() {
            openAudioPane()
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)                       // master (after Test sound)
            tryVerify(() => find("rowMaster").activeFocus)
            compare(find("rowMaster").value, 50)
            keyClick(Qt.Key_Right)
            tryCompare(Audio, "volume", 55)
            keyClick(Qt.Key_Left)
            keyClick(Qt.Key_Left)
            tryCompare(Audio, "volume", 45)

            Audio.setVolume(70)                         // from outside (the volume keys): the row follows
            tryCompare(find("rowMaster"), "value", 70)

            keyClick(Qt.Key_Down)                       // UI sounds
            keyClick(Qt.Key_Down)                       // Ambient
            tryVerify(() => find("rowAmbient").activeFocus)
            keyClick(Qt.Key_Left)
            tryVerify(() => Audio.channelVolumes.ambient === 95)
            keyClick(Qt.Key_Down)                       // Ambient sound (T-227, the switch under its slider)
            tryVerify(() => find("rowAmbientSound").activeFocus)
            keyClick(Qt.Key_Down)                       // Media
            tryVerify(() => find("rowMedia").activeFocus)
            keyClick(Qt.Key_Left)
            keyClick(Qt.Key_Left)
            tryVerify(() => Audio.channelVolumes.media === 90)
            compare(Audio.channelVolumes.ui, 100)

            keyClick(Qt.Key_Down)                       // Mute
            tryVerify(() => find("rowMute").activeFocus)
            verify(!find("rowMute").checked)
            keyClick(Qt.Key_Return)
            tryCompare(Audio, "muted", true)
            verify(find("rowMute").checked)
            Audio.toggleMute()                          // the mute key
            tryCompare(find("rowMute"), "checked", false)
            verify(find("rowMute").activeFocus)
        }

        function test_channel_volume_does_not_show_the_volume_osd() {
            const osd = find("volumeOsd")
            Audio.setChannelVolume("media", 30)
            tryVerify(() => Audio.channelVolumes.media === 30)
            wait(100)
            verify(!osd.shown, "a channel is not the master volume")
            Audio.setVolume(60)
            tryCompare(osd, "shown", true)
        }

        function test_ui_channel_drives_sfx() {
            compare(SoundPlayer.gain, 1)
            Audio.setChannelVolume("ui", 40)
            tryCompare(SoundPlayer, "gain", 0.4)
            tryVerify(() => Math.abs(SoundPlayer.navigateEffect.volume - 0.24) < 0.001, 2000, "navigate keeps its 0.6 base")
            compare(SoundPlayer.selectEffect.volume, 0.4)
            compare(SoundPlayer.backEffect.volume, 0.4)
            Audio.setChannelVolume("ui", 0)
            tryCompare(SoundPlayer.selectEffect, "volume", 0)

            // And through the slider in Settings.
            Audio.setChannelVolume("ui", 100)
            tryCompare(SoundPlayer.selectEffect, "volume", 1)
            openAudioPane()
            for (let i = 0; i < 3; ++i)
                keyClick(Qt.Key_Down)
            tryVerify(() => find("rowUiSounds").activeFocus)
            keyClick(Qt.Key_Left)
            keyClick(Qt.Key_Left)
            tryVerify(() => Audio.channelVolumes.ui === 90)
            tryVerify(() => Math.abs(SoundPlayer.selectEffect.volume - 0.9) < 0.001)
        }

        function test_volumes_clamp() {
            Audio.setChannelVolume("ui", 250)
            tryVerify(() => Audio.channelVolumes.ui === 100)
            Audio.setChannelVolume("ui", -5)
            tryVerify(() => Audio.channelVolumes.ui === 0)
            Audio.setChannelVolume("ambient", 101)
            tryVerify(() => Audio.channelVolumes.ambient === 100)
            Audio.setChannelVolume("media", -1)
            tryVerify(() => Audio.channelVolumes.media === 0)
            Audio.setVolume(300)
            tryCompare(Audio, "volume", 100)
            Audio.setVolume(-3)
            tryCompare(Audio, "volume", 0)

            ignoreWarning("ruya-shell: audio: unknown channel 'bogus'")
            Audio.setChannelVolume("bogus", 10)         // ignored, other channels untouched
            wait(50)
            compare(Audio.channelVolumes.bogus, undefined)
            compare(Audio.channelVolumes.ui, 0)
        }

        // Audio.uiSoundGain (RUY-1794): the one gain of the "UI sounds" channel, SoundPlayer's and ui.json's:
        // `ui` / 100 clamped to 0..1, 1 while unset or not a number (the C++ check feeds raw maps in).
        function test_ui_sound_gain_is_clamped() {
            compare(audioUiSoundGainCheck, "")
            Audio.setChannelVolume("ui", 40)
            tryCompare(Audio, "uiSoundGain", 0.4)
            compare(SoundPlayer.gain, 0.4)      // SoundPlayer reads the same property
            Audio.setChannelVolume("ui", 0)
            tryCompare(Audio, "uiSoundGain", 0)
            Audio.setChannelVolume("ui", 100)
            tryCompare(Audio, "uiSoundGain", 1)
        }

        function test_volume_keys_while_muted() {
            const osd = find("volumeOsd")
            keyClick(Qt.Key_VolumeMute)
            tryCompare(Audio, "muted", true)
            tryCompare(osd, "shown", true)

            keyClick(Qt.Key_VolumeDown)                 // stays muted, level untouched
            wait(100)
            compare(Audio.muted, true)
            compare(Audio.volume, 50)
            verify(osd.shown, "the OSD still shows")

            keyClick(Qt.Key_VolumeUp)                   // unmutes and raises
            tryCompare(Audio, "muted", false)
            tryCompare(Audio, "volume", 55)

            keyClick(Qt.Key_VolumeMute)                 // Mute toggles only mute
            tryCompare(Audio, "muted", true)
            compare(Audio.volume, 55)
            keyClick(Qt.Key_VolumeMute)
            tryCompare(Audio, "muted", false)
            compare(Audio.volume, 55)
        }

        function test_osd_shows_a_speaker_icon_and_muted_in_words() {
            const osd = find("volumeOsd")
            const icon = find("volumeIcon")
            const label = find("volumeLabel")
            keyClick(Qt.Key_VolumeUp)
            tryCompare(osd, "shown", true)
            tryVerify(() => osd.visible)
            compare(icon.name, "volume_up")
            verify(icon.implicitWidth > 0)
            verify(!label.visible, "no word beside the icon while sound is on")

            keyClick(Qt.Key_VolumeMute)
            tryCompare(Audio, "muted", true)
            compare(icon.name, "volume_off")
            tryVerify(() => label.visible, 2000, "the word Muted appears beside the icon")
            compare(label.text, "Muted")

            keyClick(Qt.Key_VolumeMute)
            tryCompare(Audio, "muted", false)
            compare(icon.name, "volume_up")
        }

        function test_an_older_reply_arriving_late_is_dropped() {
            // Volume 50 on the TV. Ask again (the replies, a snapshot of that, are held back), then
            // the volume is raised and a headset plugged in: the late replies must not put 50 and
            // the TV back. The state, the sink list, the output list and the input list are four kinds of reply.
            Audio.mockRefreshDelayed(150)
            compare(Audio.mockPendingReplies(), 4)
            Audio.setVolume(70)
            verify(Audio.mockPlug("usb-headset"))
            tryCompare(Audio, "volume", 70)
            tryCompare(Audio, "output", "usb-headset")
            tryVerify(() => Audio.mockPendingReplies() === 0)
            compare(Audio.volume, 70, "the late state was dropped")
            compare(Audio.output, "usb-headset", "the late output list was dropped")
            compare(Audio.sinks.length, 3)
            compare(Audio.outputs.length, 4, "the late output list was dropped too")
        }

        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            Audio.mockPlug("usb-headset")
            tryCompare(Audio, "output", "usb-headset")
            Audio.setChannelVolume("ambient", 60)
            Audio.setChannelVolume("media", 85)
            clearToasts()
            openAudioPane()
            tryCompare(find("volumeOsd"), "shown", false, 5000, "the OSD is not in the shot")
            wait(800)
            grabImage(tc.shell).save(shotsDir + "/22-settings-audio.png")
            keyClick(Qt.Key_Down)                        // Test sound
            tryVerify(() => find("rowTestSound").activeFocus)
            wait(600)
            grabImage(tc.shell).save(shotsDir + "/22-settings-audio-test.png")
        }

        // The list with an output marked, the question and the glyph, in both languages, at 100 and 200 %.
        function test_zz_screenshots_output_list_and_question() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const shell = tc.shell
            openAudioPane()
            Audio.setOutput("analog-0")
            tryCompare(Audio, "outputPending", true)
            Audio.keepOutput()
            tryCompare(Audio, "outputPending", false)
            Audio.setOutput("hdmi-0")
            tryCompare(Audio, "outputPending", true)
            Audio.revertOutput(true)
            tryVerify(() => Audio.outputs.some(o => o.noSound))
            for (const lang of ["en", "tr"]) {
                for (const scale of [100, 200]) {
                    DeviceSettings.language = lang
                    Display.setUiScale(scale)
                    tryCompare(Theme, "uiScale", scale / 100)
                    const tag = lang + "-" + scale
                    clearToasts()
                    Audio.setMuted(true)
                    tryCompare(find("volumeOsd"), "shown", true)
                    tryVerify(() => find("rowOutput").visible)
                    find("rowOutput").forceActiveFocus()
                    tryCompare(find("volumeOsd"), "shown", false, 5000)
                    keyClick(Qt.Key_Return)
                    tryVerify(() => entry("analog-0")?.activeFocus === true)
                    wait(800)
                    grabImage(shell).save(shotsDir + "/audio-output-list-" + tag + ".png")
                    keyClick(Qt.Key_Up)
                    keyClick(Qt.Key_Return)
                    tryCompare(find("outputConfirm"), "shown", true)
                    tryCompare(find("volumeOsd"), "shown", false, 5000)
                    wait(600)
                    grabImage(shell).save(shotsDir + "/audio-output-question-" + tag + ".png")
                    Audio.mockRefuseReturn(true)
                    keyClick(Qt.Key_Escape)
                    tryCompare(find("outputConfirm"), "refused", true)
                    wait(600)
                    grabImage(shell).save(shotsDir + "/audio-output-not-back-" + tag + ".png")
                    Audio.mockRefuseReturn(false)
                    tryCompare(find("outputConfirm"), "shown", false)
                    wait(600)
                    grabImage(shell).save(shotsDir + "/audio-output-back-" + tag + ".png")
                }
            }
            Display.setUiScale(0)
            Audio.setMuted(false)
            Audio.mockUnplug("hdmi-0")
            Audio.mockUnplug("analog-0")
            tryCompare(Audio, "noOutput", true)
            clearToasts()
            tryCompare(find("volumeOsd"), "shown", false, 5000)
            wait(600)
            grabImage(shell).save(shotsDir + "/audio-no-output-tr.png")
        }

        function test_zz_screenshots_tr() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            DeviceSettings.language = "tr"
            openAudioPane()
            keyClick(Qt.Key_Down)
            tryVerify(() => find("rowTestSound").activeFocus)
            tryCompare(find("volumeOsd"), "shown", false, 5000)
            wait(800)
            grabImage(tc.shell).save(shotsDir + "/22-settings-audio-tr.png")
        }
    }
}
