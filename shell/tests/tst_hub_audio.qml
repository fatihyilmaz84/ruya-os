import QtQuick
import QtTest
import RuyaShell
import "HubKeys.js" as HubKeys

// The Audio panel and the microphone tile of Ruya Hub (T-450, 02 §1.6): from the Quick Hub's Audio entry
// the player mutes, picks the output and the microphone and mutes it, without leaving
// the game. Each control changes the mock's state and shows the answer; without a microphone there is no
// microphone row and no tile; Back returns to the entry. Signs in as "Ada" (p2), controller keys only.
Item {
    id: host
    width: 1280
    height: 720

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    // A window of an app that takes every key, like a game.
    Component {
        id: appComponent
        Item {
            objectName: "standInApp"
            property string appId: "org.example.Racer"
            Keys.onPressed: event => event.accepted = true
        }
    }

    // A "game" with something to look at behind the Hub (screenshots).
    Component {
        id: pictureAppComponent
        Rectangle {
            objectName: "standInApp"
            property string appId: "org.example.Racer"
            color: "steelblue"
            Rectangle { anchors { left: parent.left; right: parent.right; bottom: parent.bottom } height: parent.height / 3; color: "darkgreen" }
            Rectangle { x: parent.width * 0.55; y: parent.height * 0.2; width: parent.width * 0.2; height: width; radius: width / 2; color: "gold" }
        }
    }

    SignalSpy { id: launchedSpy; target: Session; signalName: "launchFinished" }

    TestCase {
        id: tc
        name: "HubAudio"
        when: windowShown

        property Shell shell: null

        function find(name) { return findChild(tc.shell, name) }

        function start() {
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
            tryVerify(() => Library.available)
            tryVerify(() => Library.items.length === 10)
            tryVerify(() => find("homePlay").activeFocus, 2000, "Play takes focus after sign-in")
        }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.reducedMotion = false
            Library.resetMockForTests("")
            Session.mockReset()
            Audio.mockReset()
            tryCompare(Audio, "output", "hdmi-0")
            tryCompare(Audio, "defaultInput", "mic-0")
            launchedSpy.clear()
            while (Notifications.model.count > 0)
                Notifications.dismiss(Notifications.model.get(0).toastId)
            Notifications.pending = []
        }

        function cleanup() {
            DeviceSettings.reducedMotion = false
        }

        function playRacer() {
            keyClick(Qt.Key_Return)
            tryCompare(launchedSpy, "count", 1)
            tryVerify(() => Session.running.length === 1)
            const app = createTemporaryObject(appComponent, host)
            verify(app)
            tc.shell.addApp(app, "p2")
            tryVerify(() => app.activeFocus, 2000, "the app takes the focus")
            return app
        }

        function openHub() {
            keyClick(Qt.Key_HomePage)
            tryVerify(() => find("systemActions").activeFocus, 2000, "the Hub opens")
        }

        function focusedKey() {
            return find("systemPanel").currentKey
        }

        // The Hub, then the Audio panel; the focus is on its first row.
        function openAudio() {
            openHub()
            HubKeys.goTo(tc, "audio:output")
            compare(find("systemPanel").itemKeys[0], "audio:output", "the first row")
            verify(find("systemActions").activeFocus)
        }

        function hintVerbs() {
            const bar = find("hintBar")
            const parts = []
            for (const b of ["accept", "left_right", "back"]) {
                const h = findChild(bar, "hint_" + b)
                if (h)
                    parts.push(b + " " + h.verb)
            }
            return parts.join("|")
        }

        function entry(id) { return find("hubOutputPickerEntry_" + id) }
        // Accept on the Output row: the list opens over the Hub, on the output in use.
        function openOutputList() {
            HubKeys.goTo(tc, "audio:output")
            keyClick(Qt.Key_Return)
            tryVerify(() => entry(Audio.output)?.activeFocus === true, 2000, "the list stands on the output in use")
        }

        function rowValue(key) { return find("quickMenuItem_" + key).Accessible.name }

        // ---- the entry and Back -----------------------------------------------------------------------

        function test_the_audio_tab_and_back_closes_the_hub_from_it() {
            start()
            const app = playRacer()
            openHub()
            HubKeys.openTab(tc, "audio")
            const title = find("hubPanelTitle")
            verify(title.visible)
            compare(title.text, "Audio")
            verify(!HubKeys.frontRow(tc), "the tab replaces the app's row")
            compare(find("systemPanel").itemKeys, ["audio:output", "audio:mute", "audio:test", "audio:mic", "audio:micmute"])
            compare(focusedKey(), "audio:output", "the focus lands on the first row")
            tryVerify(() => find("quickMenuItem_audio:output")?.focused === true)
            verify(find("systemActions").activeFocus)
            keyClick(Qt.Key_Escape)
            tryVerify(() => app.activeFocus && !find("systemPanel").open, 2000, "Back closes the Hub: there is no level to go back to")
            tryCompare(find("systemPanel"), "visible", false)
            verify(HubKeys.frontRow(tc) !== null, "the first tab is there again before the next open")
        }

        function test_guide_closes_the_hub_from_a_tab_and_the_next_open_starts_at_the_top() {
            start()
            const app = playRacer()
            openAudio()
            keyClick(Qt.Key_HomePage)
            tryVerify(() => app.activeFocus && !find("systemPanel").open, 2000, "Guide closes the Hub and resumes")
            openHub()
            compare(find("systemPanel").currentTab, "apps", "the last tab is not remembered")
            compare(focusedKey(), "app:org.example.Racer")
            keyClick(Qt.Key_Escape)
            tryVerify(() => app.activeFocus, 2000)
        }

        // ---- the controls ---------------------------------------------------------------------------

        // The Hub sets no volume (owner, 2026-12-21, RUY-2032): no Volume row, no slider, and Left/Right on the first row
        // change nothing: the sound moves only from the list (RUY-1626).
        function test_the_panel_has_no_volume_row_and_no_slider() {
            start()
            openAudio()
            const menu = find("systemPanel")
            const list = find("hubRows")
            tryCompare(Audio, "volume", 50)
            compare(find("quickMenuItem_volume"), null)
            for (let i = 0; i < list.count; ++i) {
                const row = list.itemAtIndex(i)
                verify(row, "row " + i + " is built")
                verify(!row.isSlider && !findChild(row, "quickMenuSliderTrack").visible, menu.itemKeys[i] + " is no slider")
            }
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Left)
            wait(50)
            compare(Audio.output, "hdmi-0")
            compare(Audio.volume, 50, "the volume is untouched")
            compare(Audio.muted, false)
        }

        function test_no_row_says_adjust() {
            start()
            openAudio()
            const menu = find("systemPanel")
            compare(hintVerbs(), "accept Change|back Close", "the first row is the output")
            for (const key of menu.itemKeys) {
                HubKeys.goTo(tc, key)
                verify(hintVerbs().indexOf("Adjust") < 0, key + ": " + hintVerbs())
            }
            keyClick(Qt.Key_Escape)
        }

        function test_the_mute_row_toggles_the_master_mute_and_shows_the_answer() {
            start()
            openAudio()
            keyClick(Qt.Key_Down)
            compare(focusedKey(), "audio:mute")
            compare(hintVerbs(), "accept Toggle|back Close")
            compare(rowValue("audio:mute"), "Mute, Off")
            keyClick(Qt.Key_Return)
            tryCompare(Audio, "muted", true)
            tryVerify(() => rowValue("audio:mute") === "Mute, On", 2000, "the row shows the answer")
            keyClick(Qt.Key_Return)
            tryCompare(Audio, "muted", false)
            tryVerify(() => rowValue("audio:mute") === "Mute, Off")
        }

        // Over the paused game: the list, the question, Keep, and back on the row.
        function test_the_output_row_opens_the_list_and_keep_makes_it_the_choice() {
            start()
            playRacer()
            openAudio()
            compare(rowValue("audio:output"), "Output, TV (HDMI)")
            const row = find("quickMenuItem_audio:output")
            verify(!findChild(row, "hubArrowLeft").visible && !findChild(row, "hubArrowRight").visible, "nothing to step through")
            openOutputList()
            compare(hintVerbs(), "accept Select|back Cancel")
            compare(find("hubOutputPicker").entries.map(e => e.key), ["hdmi-0", "analog-0"], "the empty jack is not offered")
            compare(Audio.output, "hdmi-0", "opening the list moves nothing")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            const ask = find("outputConfirm")
            tryCompare(ask, "shown", true)
            compare(hintVerbs(), "accept No sound|back Go back")
            verify(find("systemPanel").open, "over the Hub: the game stays paused")
            tryCompare(ask, "acceptReady", true)
            keyClick(Qt.Key_Right)
            compare(hintVerbs(), "accept I hear it|back Go back")
            keyClick(Qt.Key_Return)
            tryCompare(ask, "shown", false)
            tryVerify(() => find("systemActions").activeFocus && focusedKey() === "audio:output", 2000, "back on the row")
            tryVerify(() => rowValue("audio:output") === "Output, Analog output")
            verify(Audio.outputs.find(o => o.id === "analog-0").isSaved)
        }

        function test_going_back_returns_to_the_row_and_marks_the_output() {
            start()
            playRacer()
            Audio.setOutput("analog-0")
            tryCompare(Audio, "outputPending", true)
            Audio.keepOutput()
            tryCompare(find("outputConfirm"), "shown", false)
            openAudio()
            openOutputList()
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Return)
            tryCompare(find("outputConfirm"), "shown", true)
            tryCompare(find("outputConfirm"), "acceptReady", true)
            keyClick(Qt.Key_Return)                          // "No sound"
            tryCompare(find("outputConfirm"), "shown", false)
            tryVerify(() => find("systemActions").activeFocus && focusedKey() === "audio:output")
            tryVerify(() => rowValue("audio:output") === "Output, Analog output")
            openOutputList()
            compare(entry("hdmi-0").value, "No sound heard")
        }

        // The question comes from the list alone; when nobody answers it the player is where he was.
        function test_no_answer_over_a_game_without_the_hub_gives_the_game_its_keys_back() {
            start()
            const app = playRacer()
            Audio.setOutput("analog-0")
            tryCompare(find("outputConfirm"), "shown", true)
            tryVerify(() => find("outputRevert").activeFocus, 2000, "the question has the keys, not the game")
            verify(find("inputRoute").overlay, "the game's pads are held")
            Audio.mockExpireOutput()
            tryCompare(find("outputConfirm"), "shown", false)
            tryVerify(() => app.activeFocus)
        }

        function test_back_and_guide_leave_the_list() {
            start()
            const app = playRacer()
            openAudio()
            openOutputList()
            keyClick(Qt.Key_PageDown)
            compare(find("systemPanel").currentTab, "audio", "the tabs stand still under the list")
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("systemActions").activeFocus && focusedKey() === "audio:output")
            verify(find("systemPanel").open, "Back closes the list alone")
            openOutputList()
            keyClick(Qt.Key_HomePage)
            tryVerify(() => app.activeFocus && !find("systemPanel").open, 2000, "Guide closes the Hub with its list")
            verify(!find("hubOutputPicker").shown)
        }

        // RUY-693: a long name elides, not the label.
        function test_a_long_name_elides_the_value() {
            start()
            openAudio()
            const row = find("quickMenuItem_audio:output")
            verify(Audio.mockPlug("long-device"))
            tryCompare(Audio, "output", "long-device")
            const value = findChild(row, "hubValueText")
            tryVerify(() => value.text === Audio.outputName && value.truncated)
            const label = findLabel(row)
            verify(!label.truncated, "the label does not elide")
            compare(label.width, label.implicitWidth)
            verify(label.mapToItem(row, label.width, 0).x + Theme.spaceM * find("systemPanel").u <= value.mapToItem(row, 0, 0).x,
                   "the value stays clear of the label")
        }

        // RUY-693: a choice row with a neighbour draws Settings' round arrow circles, not text.
        function test_a_choice_row_draws_round_arrows() {
            start()
            Audio.mockPlugInput("usb-mic")
            tryVerify(() => Audio.inputs.length === 2)
            openAudio()
            HubKeys.goTo(tc, "audio:mic")
            const row = find("quickMenuItem_audio:mic")
            const left = findChild(row, "hubArrowLeft")
            const right = findChild(row, "hubArrowRight")
            verify(left && right && left.visible && right.visible, "two microphones: both arrows")
            compare(left.width, 48 * find("systemPanel").u)
            compare(right.width, left.width)
            compare(left.color, Theme.selectedFill)
            compare(right.color, Theme.selectedFill)
            verify(!findText(row, "‹") && !findText(row, "›"), "no text arrows")
        }

        function test_test_sound_plays_on_the_output_in_use() {
            start()
            openAudio()
            const spy = createTemporaryObject(spyComponent, host, { target: Audio, signalName: "testOutputFinished" })
            HubKeys.goTo(tc, "audio:test")
            compare(hintVerbs(), "accept Play|back Close")
            keyClick(Qt.Key_Return)
            tryCompare(spy, "count", 1)
            compare(spy.signalArguments[0][0], "hdmi-0")
            compare(spy.signalArguments[0][1], "ok")
            verify(!Audio.outputPending)
        }
        Component { id: spyComponent; SignalSpy {} }

        function test_no_output_is_one_line_and_the_focus_stays_in_the_tab() {
            start()
            openAudio()
            Audio.mockUnplug("hdmi-0")
            Audio.mockUnplug("analog-0")
            tryVerify(() => find("quickMenuItem_audio:none") !== null)
            compare(find("systemPanel").itemKeys, ["audio:none", "audio:mic", "audio:micmute"])
            compare(rowValue("audio:none"), "No sound output")
            verify(find("systemActions").activeFocus)
        }

        function test_a_volume_of_zero_has_a_row() {
            start()
            openAudio()
            compare(find("quickMenuItem_audio:silent"), null)
            Audio.setVolume(0)
            tryVerify(() => find("quickMenuItem_audio:silent") !== null)
            compare(rowValue("audio:silent"), "The volume is 0")
            Audio.setVolume(20)
            tryVerify(() => find("quickMenuItem_audio:silent") === null)
        }

        // RUY-1626: what the tab shows is asked for when it opens.
        function test_the_tab_reads_the_output_when_it_opens() {
            start()
            Audio.mockMoveUnseen("analog-0")
            openAudio()
            tryVerify(() => rowValue("audio:output") === "Output, Analog output")
        }

        function findText(item, ch) {
            for (const c of item.children) {
                if (c.visible && typeof c.text === "string" && c.text === ch)
                    return c
                const d = findText(c, ch)
                if (d)
                    return d
            }
            return null
        }

        function findLabel(item) {
            for (const c of item.children) {
                if (c.text === "Output" && typeof c.truncated === "boolean")
                    return c
                const d = findLabel(c)
                if (d)
                    return d
            }
            return null
        }

        function test_one_microphone_has_no_arrows() {
            start()
            openAudio()
            HubKeys.goTo(tc, "audio:mic")
            const row = find("quickMenuItem_audio:mic")
            verify(!findChild(row, "hubArrowLeft").visible && !findChild(row, "hubArrowRight").visible)
        }

        function test_a_plugged_headset_shows_on_the_row_and_in_the_list() {
            start()
            openAudio()
            verify(Audio.mockPlug("usb-headset"))
            tryCompare(Audio, "output", "usb-headset")      // the policy makes a new headset the default
            tryVerify(() => rowValue("audio:output") === "Output, USB headset")
            verify(!find("outputConfirm").shown, "an automatic change is not asked about")
            openOutputList()
            compare(entry("usb-headset").value, "Current")
        }

        // Presses that come before the service has answered step on from the last target, not from the
        // old default (T-450 review, T-452).
        function test_presses_before_the_answer_step_from_the_pending_target() {
            start()
            Audio.mockPlugInput("usb-mic")
            Audio.mockPlugInput("bt-mic")
            tryVerify(() => Audio.inputs.length === 3)
            openAudio()
            HubKeys.goTo(tc, "audio:mic")
            const list = find("hubListBox")
            const ids = Audio.inputs.map(i => i.id)
            // Two steps in one go (no turn of the event loop between them).
            list.stepChoice("audio:mic", 1)
            list.stepChoice("audio:mic", 1)
            tryCompare(Audio, "defaultInput", ids[2], 2000, "the second press went on from the first target")
            // The answers have landed: the next press steps from what the row shows.
            tryVerify(() => Object.keys(list.pendingChoice).length === 0, 2000, "nothing is pending any more")
            list.stepChoice("audio:mic", -1)
            tryCompare(Audio, "defaultInput", ids[1])
        }

        function test_a_refused_output_change_toasts_and_keeps_the_row() {
            start()
            openAudio()
            HubKeys.goTo(tc, "audio:output")
            const before = Audio.output
            Audio.setOutput("no-such-output")          // the service refuses it
            tryVerify(() => toastTexts().indexOf("Could not switch the audio output") >= 0, 2000)
            compare(Audio.output, before)
            verify(find("systemActions").activeFocus && focusedKey() === "audio:output")
        }

        function toastTexts() {
            const out = []
            for (let i = 0; i < Notifications.model.count; ++i)
                out.push(Notifications.model.get(i).text)
            return out
        }

        function test_the_microphone_row_chooses_among_the_microphones() {
            start()
            Audio.mockPlugInput("usb-mic")
            tryVerify(() => Audio.inputs.length === 2)
            openAudio()
            HubKeys.goTo(tc, "audio:mic")
            compare(hintVerbs(), "accept Next|left_right Change|back Close")
            compare(rowValue("audio:mic"), "Microphone, Built-in microphone")
            keyClick(Qt.Key_Right)
            tryCompare(Audio, "defaultInput", "usb-mic")
            tryVerify(() => rowValue("audio:mic") === "Microphone, USB headset microphone", 2000, "the row shows the answer")
            keyClick(Qt.Key_Left)
            tryCompare(Audio, "defaultInput", "mic-0")
            verify(find("systemActions").activeFocus && focusedKey() === "audio:mic")
        }

        function test_one_microphone_has_nothing_to_step_through() {
            start()
            openAudio()
            HubKeys.goTo(tc, "audio:mic")
            compare(hintVerbs(), "back Close", "no Left/Right or A hint where nothing can change")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            wait(50)
            compare(Audio.defaultInput, "mic-0")
        }

        function test_the_microphone_mute_row_toggles_and_shows_the_answer() {
            start()
            openAudio()
            HubKeys.goTo(tc, "audio:micmute")
            compare(rowValue("audio:micmute"), "Mute microphone, Off")
            keyClick(Qt.Key_Return)
            tryCompare(Audio, "inputMuted", true)
            tryVerify(() => rowValue("audio:micmute") === "Mute microphone, On", 2000, "the row shows the answer")
            compare(Audio.muted, false, "the output is not muted")
            keyClick(Qt.Key_Return)
            tryCompare(Audio, "inputMuted", false)
            tryVerify(() => rowValue("audio:micmute") === "Mute microphone, Off")
        }

        // The status tray shows the muted microphone over the Hub while it is muted (T-471: the Mute mic tile went into this panel).
        function test_the_tray_shows_the_muted_microphone_over_the_hub() {
            start()
            const app = playRacer()
            openHub()
            const glyph = find("hubTrayMicMuted")
            verify(!glyph.visible, "not muted: no glyph")
            HubKeys.goTo(tc, "audio:output")
            HubKeys.goTo(tc, "audio:micmute")
            keyClick(Qt.Key_Return)
            tryCompare(Audio, "inputMuted", true)
            tryVerify(() => glyph.visible, 2000, "the tray shows the muted microphone")
            compare(glyph.name, "mic_off")
            compare(glyph.Accessible.name, "Microphone muted", "and says so")
            keyClick(Qt.Key_Return)
            tryCompare(Audio, "inputMuted", false)
            tryVerify(() => !glyph.visible, 2000, "and no longer when it is not")
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Escape)
            tryVerify(() => app.activeFocus, 2000)
        }

        // ---- without a microphone -----------------------------------------------------------------------

        function test_without_a_microphone_there_is_no_row_and_no_tile() {
            start()
            Audio.mockUnplugInput("mic-0")
            tryVerify(() => Audio.inputs.length === 0)
            openHub()
            verify(!find("hubTrayMicMuted").visible, "no microphone: no muted glyph in the tray")
            HubKeys.goTo(tc, "audio:output")
            compare(find("systemPanel").itemKeys, ["audio:output", "audio:mute", "audio:test"])
            compare(find("quickMenuItem_audio:mic"), null)
            compare(find("quickMenuItem_audio:micmute"), null)
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Escape)
        }

        function test_a_microphone_that_comes_and_goes_changes_the_open_hub() {
            start()
            Audio.mockUnplugInput("mic-0")
            tryVerify(() => Audio.inputs.length === 0)
            openAudio()
            Audio.mockPlugInput("usb-mic")
            tryVerify(() => find("quickMenuItem_audio:mic") !== null, 2000, "the rows appear")
            HubKeys.goTo(tc, "audio:micmute")
            Audio.mockUnplugInput("usb-mic")
            tryVerify(() => find("quickMenuItem_audio:micmute") === null, 2000, "and go")
            verify(find("systemActions").activeFocus, "the list keeps the focus")
            verify(find("quickMenuItem_" + focusedKey()).focused, "on a row that exists")
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Escape)
        }

        // ---- the list's edge fade ------------------------------------------------------------------------

        // The focused row is never under the fade at the edge that hides rows (T-448 review).
        // The focused row is whole and clear of the fades that show; `saw` keeps which of them were met.
        function checkClear(way, saw) {
            const menu = find("systemPanel")
            const box = find("hubRows")          // what clips the rows: it goes on under the box at the large sizes
            const fade = Theme.spaceL * tc.shell.u
            tryVerify(() => find("quickMenuItem_" + menu.currentRow)?.focused === true)
            const row = find("quickMenuItem_" + menu.currentRow)
            const top = row.mapToItem(box, 0, 0).y
            const bottom = top + row.height
            verify(top >= -0.5 && bottom <= box.height + 0.5, menu.currentRow + " is whole")
            if (find("hubMoreBelow").needed) {
                saw.below = true
                verify(bottom <= box.height - fade + 1, menu.currentRow + " " + way + " ends above the lower fade: " + bottom + " of " + box.height)
            }
            if (find("hubMoreAbove").needed) {
                saw.above = true
                verify(top >= fade - 1, menu.currentRow + " " + way + " starts below the upper fade: " + top)
            }
        }
        function test_the_focused_row_stays_clear_of_the_fade() {
            start()
            playRacer()
            // The Audio tab fits (RUY-2033): a tall reserve makes its region scroll, as a tab with many pads does.
            const menu = find("systemPanel")
            menu.bottomReserve = 356
            openHub()
            HubKeys.openTab(tc, "audio")
            verify(find("hubMoreBelow").height > 0)
            tryVerify(() => find("hubMoreBelow").needed, 2000, "the rows are longer than the region")
            const saw = { below: false, above: false }
            checkClear("first", saw)
            for (let i = 1; i < menu.itemKeys.length; ++i) {
                keyClick(Qt.Key_Down)
                checkClear("down", saw)
            }
            compare(menu.currentRow, "audio:micmute")
            verify(saw.below && saw.above, "both fades were checked")
            for (let i = 1; i < menu.itemKeys.length; ++i) {
                keyClick(Qt.Key_Up)
                checkClear("up", saw)
            }
            compare(menu.currentRow, "audio:output")
            verify(!find("hubMoreAbove").needed, "back at the first row nothing is hidden above it")
            keyClick(Qt.Key_Escape)
        }

        // The list's height changes after the row was placed (the app header grows when "Paused" arrives, the
        // hint bar changes): the row is moved clear of the fade again.
        function test_the_row_is_moved_clear_of_the_fade_when_the_list_gets_shorter() {
            start()
            playRacer()
            openHub()
            HubKeys.goTo(tc, "audio:mute")                               // rows above and below it
            const panel = find("systemPanel")
            const list = find("hubRows")
            const box = list.parent
            const fade = Theme.spaceL * tc.shell.u
            const row = find("quickMenuItem_audio:mute")
            const bottomOf = () => row.mapToItem(box, 0, 0).y + row.height
            verify(!find("hubMoreBelow").needed && bottomOf() <= box.height - fade + 1, "set up: the rows fit, the row is clear")
            panel.bottomReserve += box.height - list.contentHeight + 6 * fade
            tryVerify(() => find("hubMoreBelow").needed && bottomOf() <= box.height - fade + 1, 2000, "the row is clear of the lower fade: " + bottomOf() + " of " + box.height)
            verify(find("systemActions").activeFocus)
            keyClick(Qt.Key_Escape)
        }

        // ---- Screenshots (dev.ps1 shots) ------------------------------------------------------------------

        function test_zz_screenshots_hub_audio_panel() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start()
            keyClick(Qt.Key_Return)
            tryCompare(launchedSpy, "count", 1)
            tryVerify(() => Session.running.length === 1)
            const app = createTemporaryObject(pictureAppComponent, host)
            tc.shell.addApp(app, "p2")
            tryVerify(() => app.activeFocus, 2000)
            Audio.mockPlugInput("usb-mic")
            tryVerify(() => Audio.inputs.length === 2)
            keyClick(Qt.Key_HomePage)
            tryVerify(() => HubKeys.onFront(tc), 2000)
            Audio.toggleInputMute()
            tryCompare(Audio, "inputMuted", true)
            wait(500)
            grabImage(tc.shell).save(shotsDir + "/hub-audio-1-status-mic-muted.png")
            Audio.toggleInputMute()                          // unmuted again: the panel's row mutes it below
            tryCompare(Audio, "inputMuted", false)
            HubKeys.goTo(tc, "audio:output")
            wait(500)
            grabImage(tc.shell).save(shotsDir + "/hub-audio-2-panel.png")
            openOutputList()
            wait(500)
            grabImage(tc.shell).save(shotsDir + "/hub-audio-3-output-list.png")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            tryCompare(find("outputConfirm"), "shown", true)
            wait(500)
            grabImage(tc.shell).save(shotsDir + "/hub-audio-3-question.png")
            keyClick(Qt.Key_Escape)
            tryCompare(find("outputConfirm"), "shown", false)
            Audio.setVolume(0)
            tryVerify(() => find("quickMenuItem_audio:silent") !== null)
            tryCompare(find("volumeOsd"), "shown", false, 5000)
            wait(500)
            grabImage(tc.shell).save(shotsDir + "/hub-audio-3-volume-0.png")
            Audio.setVolume(50)
            HubKeys.goTo(tc, "audio:micmute")
            keyClick(Qt.Key_Return)
            tryCompare(Audio, "inputMuted", true)
            wait(500)
            grabImage(tc.shell).save(shotsDir + "/hub-audio-4-mic-muted.png")
        }

        // RUY-693: a choice row with Settings' round arrows, focused and not, over a game.
        function test_zz_screenshots_hub_arrows() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const variants = [["dreamglass", 1280, 720, "720p"], ["daylight", 1280, 720, "daylight-720p"],
                              ["dreamglass", 1920, 1080, "1080p"], ["daylight", 1920, 1080, "daylight-1080p"]]
            for (const v of variants) {
                DeviceSettings.theme = v[0]
                host.width = v[1]
                host.height = v[2]
                for (const lang of ["en", "tr"]) {
                    DeviceSettings.language = lang
                    const tag = v[3] + "-" + lang
                    Session.mockReset()
                    launchedSpy.clear()
                    start()
                    playRacer()
                    Audio.mockPlugInput("usb-mic")
                    tryVerify(() => Audio.inputs.length === 2)
                    openHub()
                    HubKeys.goTo(tc, "audio:mic")
                    wait(500)
                    grabImage(tc.shell).save(shotsDir + "/hub-arrows-focused-" + tag + ".png")
                    HubKeys.goTo(tc, "audio:mute")
                    wait(300)
                    grabImage(tc.shell).save(shotsDir + "/hub-arrows-unfocused-" + tag + ".png")
                    tc.shell.destroy()
                    wait(100)
                }
            }
            DeviceSettings.theme = "dreamglass"
            DeviceSettings.language = "en"
            host.width = 1280
            host.height = 720
        }
    }
}
