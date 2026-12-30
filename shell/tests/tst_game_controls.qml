import QtQuick
import QtTest
import RuyaShell

// GameControls on the level of one game (RUY-2454, 06 §7.1), against the Input mock, without a page: which
// profile an edit changes, what is stored, Applies to, Reset, refusals, and that a change stays with the game
// and the pad it was made for. The pages for all games: tst_controls_in_games.
Item {
    id: host
    width: 640
    height: 360

    SignalSpy { id: effectiveSpy; target: Input; signalName: "effectiveProfileFetched" }
    SignalSpy { id: listedSpy; target: Input; signalName: "profilesListed" }
    SignalSpy { id: assignedSpy; target: Input; signalName: "profileAssigned" }
    SignalSpy { id: savedSpy; target: GameControls; signalName: "saved" }
    SignalSpy { id: askedSpy; target: GameControls; signalName: "replaceAsked" }

    TestCase {
        id: tc
        name: "GameLevelControls"
        when: windowShown

        readonly property string me: "p2"
        readonly property string ds: "bluetooth-054c-0ce6-3f2a9c41d0b7"
        readonly property string xbox: "usb-045e-0b12-8e01c2d4a9f3"
        readonly property string pro: "bluetooth-057e-2009-b7c0e1f2a3d4"
        readonly property string racer: "flatpak:org.example.Racer"
        readonly property string golf: "flatpak:org.example.Golf"
        readonly property string emulator: "org.example.Emulator"
        readonly property string rom: "rom:0123456789abcdef0123456789abcdef"

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            Input.mockFail(false)
            Input.mockResetDevices()
            Input.mockResetProfiles()
            tryVerify(() => Input.devicesState === "ok" && Input.devices.length === 3)
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            GameControls.show("")
            Profiles.switchTo(me)
            tryCompare(Profiles, "activeProfile", me)
            tryVerify(() => GameControls.ready)
            clearToasts()
            Input.mockClearProfileCalls()
            savedSpy.clear()
        }

        function cleanup() {
            Input.mockHoldSaves(false)
            Input.mockHoldGets(false)
            tryVerify(() => !GameControls.busy, 3000)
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
                out.push(Notifications.model.get(i).text + " / " + Notifications.model.get(i).detail)
            return out
        }

        function calls(method) {
            return Input.mockProfileCalls().filter(c => c.method === method).map(c => c.args)
        }
        function saves() {
            return calls("SaveProfile").map(a => JSON.parse(a.json))
        }

        // The page of a pad in a game, ready to edit.
        function enter(pad, item, app) {
            GameControls.show(pad, item, app)
            tryVerify(() => GameControls.ready, 3000, "the page is ready")
        }
        function settled() {
            tryVerify(() => !GameControls.busy, 3000, "every change is saved")
            stored()                                    // the page's own list was asked for before this one
            tryVerify(() => GameControls.ready, 3000)
        }

        // A profile stored and assigned past the page, `match` from its slot.
        function given(item, id, slot, extra) {
            const p = Object.assign({ schema_version: 1, id: id, name: "Given " + id,
                                      scope: item === "" ? { type: "global" } : { type: "game", game_id: item } }, extra)
            const at = slot.indexOf(":")
            if (at > 0)
                p.match = { [slot.slice(0, at)]: slot.slice(at + 1) }
            const before = assignedSpy.count
            Input.saveProfile(me, JSON.stringify(p))
            Input.assignProfile(me, item === "" ? "global" : item, slot, id)
            tryCompare(assignedSpy, "count", before + 1)
            compare(assignedSpy.signalArguments[before][4], "ok", id)
            Input.mockClearProfileCalls()
        }
        function to(source, target) {
            return { from: source, to: { type: "button", code: target } }
        }

        // The stored profiles of an item, as the service lists them.
        function stored(item) {
            const before = listedSpy.count
            Input.listProfiles(me)
            tryVerify(() => listedSpy.count > before)
            return listedSpy.signalArguments[listedSpy.count - 1][2].filter(r => r.scope === "game" && r.scope_id === item)
        }
        // What the service gives a pad in a game.
        function effective(pad, app, item) {
            const before = effectiveSpy.count
            Input.getEffectiveProfile(me, pad, app, item)
            tryVerify(() => effectiveSpy.count > before)
            const a = effectiveSpy.signalArguments[effectiveSpy.count - 1]
            compare(a[4], "ok")
            return { doc: JSON.parse(a[5]), chain: a[6] }
        }
        function target(pad, item, source) {
            const app = item === "" ? "" : item === rom ? emulator : item.slice(8)
            return effective(pad, app, item).doc.mappings.find(m => m.from === source).to.code
        }

        // ---- the profile an edit changes ---------------------------------------------------------------

        function test_the_first_edit_makes_one_for_this_pad_in_this_game() {
            given("", "controls-all", "", { mappings: [to("r1", "north")] })
            enter(ds, racer)
            compare(GameControls.appliesValue, "device:" + ds, "the pad the first edit goes to")
            verify(GameControls.setTarget("l1", "west"))
            settled()
            const p = saves()[0]
            verify(/^game-[0-9a-f]{16}$/.test(p.id), p.id)
            compare(p.scope, { type: "game", game_id: racer })
            compare(p.match, { device: ds })
            compare(p.mappings, [to("l1", "west")], "nothing of what lies below")
            compare(target(ds, racer, "l1"), "west")
            compare(target(ds, racer, "r1"), "north", "all games' still counts")
            compare(target(xbox, racer, "l1"), "l1", "not another pad")
            compare(target(ds, golf, "l1"), "l1", "not another game")
            compare(target(ds, "", "l1"), "l1", "not all games")
        }

        // With a keyboard and only other players' pads: no pad is taken for the player's.
        function test_without_a_pad_the_edit_is_for_all_controllers() {
            enter("", racer)
            compare(GameControls.pad, null)
            compare(GameControls.appliesValue, "all")
            GameControls.setTarget("l1", "west")
            settled()
            verify(saves()[0].match === undefined)
            compare(target(ds, racer, "l1"), "west")
        }

        function test_an_edit_changes_the_profile_that_applies_whatever_its_slot() {
            // All games map L1 to west on the DualSense only; the game has one for all controllers.
            given("", "controls-device-" + ds, "device:" + ds, { mappings: [to("l1", "west")] })
            given(racer, "mine", "", { mappings: [to("l1", "south")] })
            enter(ds, racer)
            compare(GameControls.appliesValue, "all")
            verify(GameControls.setTarget("l1", "north"))
            settled()
            compare(saves().map(p => p.id), ["mine"])
            compare(target(ds, racer, "l1"), "north")
            compare(target(xbox, racer, "l1"), "north", "it reaches every controller")
            // West is what all games use on this pad: nothing of it is stored, so each pad takes its own.
            verify(GameControls.setTarget("l1", "west"))
            settled()
            compare(target(ds, racer, "l1"), "west")
            compare(target(xbox, racer, "l1"), "l1")
            compare(stored(racer), [], "a profile left with nothing goes")
        }

        function test_a_games_values_stay_when_another_is_changed_and_when_the_pad_gets_its_own() {
            enter(ds, racer)
            GameControls.setAppliesTo("all")
            settled()
            GameControls.setTarget("south", "west")
            settled()
            GameControls.setStick("left", "inner_deadzone", 0.2, false)
            settled()
            compare(target(ds, racer, "south"), "west")
            compare(target(xbox, racer, "south"), "west")
            GameControls.setAppliesTo("device:" + ds)
            settled()
            GameControls.setStick("left", "inner_deadzone", 0.1, false)
            settled()
            compare(target(ds, racer, "south"), "west", "its own started as a copy")
            compare(effective(ds, "org.example.Racer", racer).doc.settings.left_stick.inner_deadzone, 0.1)
            compare(effective(xbox, "org.example.Racer", racer).doc.settings.left_stick.inner_deadzone, 0.2, "the wider one stays")
            compare(stored(racer).length, 2)
        }

        // ---- what lies below, and what is stored -------------------------------------------------------

        function test_the_page_shows_what_lies_below() {
            given("", "controls-all", "", { mappings: [to("l1", "west")], inherits: "nintendo",
                                            settings: { left_stick: { inner_deadzone: 0.2 } } })
            enter(ds, racer)
            compare(calls("GetEffectiveProfile"), [{ profile: me, device_id: ds, app_id: "", item: "" }], "all games")
            compare(GameControls.targetOf("l1"), "west")
            compare(GameControls.targetOf("south"), "east", "the layout below")
            compare(GameControls.stick("left").inner_deadzone, 0.2)
            compare(GameControls.layout, "", "no layout of its own")
            compare(GameControls.remapCount, 0)
            verify(!GameControls.stickChanged("left"))
            // The game's layout places the face buttons only.
            GameControls.setLayout("standard")
            settled()
            compare(saves()[0].inherits, "default", "stored by name")
            compare(GameControls.layout, "standard")
            compare(GameControls.targetOf("south"), "south")
            compare(GameControls.targetOf("l1"), "west")
            compare(target(ds, racer, "south"), "south")
            GameControls.setLayout("")
            settled()
            compare(stored(racer), [], "Same as all games takes it out, and nothing else was stored")
            compare(target(ds, racer, "south"), "east")
        }

        function test_a_rom_stands_on_its_emulator() {
            given("flatpak:" + emulator, "emu", "", { mappings: [to("l1", "west")] })
            enter(ds, rom, emulator)
            compare(calls("GetEffectiveProfile"), [{ profile: me, device_id: ds, app_id: emulator, item: "" }])
            compare(GameControls.targetOf("l1"), "west")
            GameControls.setTarget("r1", "north")
            settled()
            compare(target(ds, rom, "l1"), "west")
            compare(target(ds, rom, "r1"), "north")
            compare(target(ds, "flatpak:" + emulator, "r1"), "r1", "the emulator's own stays")
        }

        function test_two_levels_of_dead_zones_leave_room() {
            given("", "controls-all", "", { settings: { left_stick: { outer_deadzone: 0.4 } } })
            given(racer, "mine", "", { settings: { left_stick: { inner_deadzone: 0.6 } } })
            enter(ds, racer)
            fuzzyCompare(GameControls.stick("left").outer_deadzone, 0.39, 1e-9)
            fuzzyCompare(effective(ds, "org.example.Racer", racer).doc.settings.left_stick.outer_deadzone, 0.39, 1e-9)
        }

        function test_a_value_the_player_sets_is_stored_also_when_it_changes_nothing() {
            given("", "controls-all", "", { mappings: [to("l1", "west")], inherits: "nintendo",
                                            settings: { left_stick: { inner_deadzone: 0.2 } } })
            enter(ds, racer)
            verify(GameControls.setTarget("l1", "l1"))
            verify(GameControls.setTarget("south", "south"))
            GameControls.setStick("left", "inner_deadzone", 0.08, false)
            verify(!GameControls.setTarget("r1", "r1"), "what all games use already: nothing to store")
            settled()
            compare(target(ds, racer, "l1"), "l1")
            compare(target(ds, racer, "south"), "south")
            compare(effective(ds, "org.example.Racer", racer).doc.settings.left_stick.inner_deadzone, 0.08)
            compare(GameControls.remapCount, 2, "changed is: stored here")
            verify(GameControls.stickChanged("left"))
            verify(stored(racer)[0].changed)
            const before = saves().length
            verify(!GameControls.setTarget("l1", "l1"), "stored already")
            compare(saves().length, before)
        }

        function test_a_sticks_reset_takes_that_sticks_values_only() {
            enter(ds, racer)
            GameControls.resetStick("left")
            compare(savedSpy.count, 1, "said to be reset")
            compare(savedSpy.signalArguments[0][0], "resetStick:left")
            verify(!GameControls.busy, "and nothing is saved for a game without controls")
            GameControls.setStick("left", "inner_deadzone", 0.2, false)
            GameControls.setStick("right", "inner_deadzone", 0.3, false)
            settled()
            GameControls.resetStick("left")
            settled()
            compare(saves().pop().settings, { right_stick: { inner_deadzone: 0.3 } })
        }

        // ---- Applies to --------------------------------------------------------------------------------

        function test_applies_to_leaves_no_profile_without_a_slot() {
            given(racer, "family", "family:playstation", { mappings: [to("l1", "south")] })
            given(racer, "wide", "", { mappings: [to("l1", "north")] })
            enter(ds, racer)
            compare(GameControls.appliesValue, "family:playstation")
            GameControls.setAppliesTo("device:" + ds)
            settled()
            compare(stored(racer).length, 3, "a copy; the wider ones stay")
            compare(target(ds, racer, "l1"), "south")
            GameControls.setTarget("l1", "west")
            settled()
            GameControls.setAppliesTo("all", true)       // "wide" says something else: asked first on a page
            settled()
            const left = stored(racer)
            compare(left.map(r => r.id), ["wide"], "under the id the slot has; the narrower ones are gone")
            verify(left[0].assigned)
            compare(target(ds, racer, "l1"), "west")
            compare(target(xbox, racer, "l1"), "west")
            compare(GameControls.appliesValue, "all")
            for (const slot of ["device:" + ds, "family:playstation", "all"]) {
                GameControls.setAppliesTo(slot)
                settled()
                compare(GameControls.appliesValue, slot)
                verify(stored(racer).every(r => r.assigned), "each in a slot: " + slot)
            }
        }

        // The slots to empty are not lost when the next change replaces one that still waits.
        function test_an_edit_right_after_applies_to_keeps_the_wider_slot_data() {
            return [{ tag: "a game", item: racer }, { tag: "all games", item: "" }]
        }
        function test_an_edit_right_after_applies_to_keeps_the_wider_slot(row) {
            enter(ds, row.item)
            Input.mockHoldSaves(true)
            GameControls.setTarget("l1", "west")
            tryCompare(GameControls, "phase", "save")
            GameControls.setAppliesTo("all")
            GameControls.setTarget("r1", "north")
            Input.mockHoldSaves(false)
            settled()
            compare(GameControls.appliesValue, "all")
            compare(target(ds, row.item, "r1"), "north")
            compare(target(xbox, row.item, "r1"), "north")
        }

        // The profile goes with the first change, and the second one, which waits, stores it again.
        function test_applies_to_there_and_back_at_once() {
            given(racer, "own", "device:" + ds, { mappings: [to("l1", "west")] })
            enter(ds, racer)
            Input.mockHoldSaves(true)
            GameControls.setAppliesTo("all")
            tryCompare(GameControls, "phase", "save")
            GameControls.setAppliesTo("device:" + ds)
            GameControls.setTarget("r1", "north")
            Input.mockHoldSaves(false)
            settled()
            compare(GameControls.appliesValue, "device:" + ds)
            compare(target(ds, racer, "l1"), "west")
            compare(target(ds, racer, "r1"), "north")
            compare(target(xbox, racer, "l1"), "west", "the wide one stays")
            compare(target(xbox, racer, "r1"), "r1")
            compare(stored(racer).filter(r => r.assigned).length, 2)
            compare(stored(racer).length, 2)
        }

        function test_a_refused_removal_is_tried_with_the_next_edit() {
            given(racer, "own", "device:" + ds, { mappings: [to("l1", "west")] })
            enter(ds, racer)
            Input.mockSetProfileStatusOnce("DeleteProfile", "failed")
            GameControls.setAppliesTo("all")
            settled()
            compare(toastTexts(), [], "the choice counts")
            compare(GameControls.appliesValue, "all")
            compare(target(xbox, racer, "l1"), "west")
            compare(stored(racer).filter(r => !r.assigned).map(r => r.id), ["own"])
            GameControls.setTarget("r1", "north")
            settled()
            compare(stored(racer).length, 1)
            verify(stored(racer)[0].assigned)
        }

        // ---- what an Applies to would lose (RUY-2500) ---------------------------------------------------

        function test_applies_to_asks_before_it_replaces_something_else_data() {
            return [{ tag: "a game", item: racer }, { tag: "all games", item: "" }]
        }
        function test_applies_to_asks_before_it_replaces_something_else(row) {
            const wide = row.item === "" ? "controls-all" : "wide"
            given(row.item, wide, "", { mappings: [to("l1", "south")] })
            given(row.item, "own", "device:" + ds, { mappings: [to("l1", "west")] })
            enter(ds, row.item)
            tryVerify(() => GameControls.appliesValue === "device:" + ds, 2000)
            askedSpy.clear()
            GameControls.setAppliesTo("all")
            tryCompare(askedSpy, "count", 1)
            compare(askedSpy.signalArguments[0][0], "all")
            compare(askedSpy.signalArguments[0][1], [""], "what All controllers holds")
            compare(saves().length, 0, "nothing is changed yet")
            compare(target(xbox, row.item, "l1"), "south")
            GameControls.setAppliesTo("all", true)
            settled()
            compare(target(xbox, row.item, "l1"), "west")
        }

        // Nothing there, or the same as what goes there: no question.
        function test_applies_to_does_not_ask_when_nothing_is_lost_data() {
            return [{ tag: "nothing there", wide: null }, { tag: "the same", wide: { mappings: [to("l1", "west")] } },
                    { tag: "nothing set there", wide: {} }]
        }
        function test_applies_to_does_not_ask_when_nothing_is_lost(row) {
            if (row.wide !== null)
                given(racer, "wide", "", row.wide)
            given(racer, "own", "device:" + ds, { mappings: [to("l1", "west")] })
            enter(ds, racer)
            askedSpy.clear()
            GameControls.setAppliesTo("all")
            tryCompare(GameControls, "appliesValue", "all")
            settled()
            compare(askedSpy.count, 0)
            compare(target(xbox, racer, "l1"), "west")
        }

        // A wider slot empties the pad's narrower ones: a family's controls other pads use are named too.
        function test_applies_to_names_every_slot_that_would_be_lost() {
            given(racer, "wide", "", { mappings: [to("l1", "south")] })
            given(racer, "family", "family:playstation", { mappings: [to("l1", "north")] })
            given(racer, "own", "device:" + ds, { mappings: [to("l1", "west")] })
            enter(ds, racer)
            askedSpy.clear()
            GameControls.setAppliesTo("all")
            tryCompare(askedSpy, "count", 1)
            compare(askedSpy.signalArguments[0][1].slice().sort(), ["", "family:playstation"])
        }

        // ---- a mapping taken out (RUY-2500) ------------------------------------------------------------

        function test_the_last_mapping_taken_out_leaves_nothing_stored() {
            given("", "controls-all", "", { mappings: [to("l1", "west")] })
            enter(ds, racer)
            GameControls.setTarget("l1", "north")
            settled()
            compare(stored(racer).length, 1)
            verify(GameControls.unsetTarget("l1"))
            settled()
            compare(stored(racer), [])
            compare(target(ds, racer, "l1"), "west", "all games' again, and no copy of it")
            compare(GameControls.remapCount, 0)
            verify(!GameControls.changed)
            verify(!GameControls.unsetTarget("l1"), "nothing left to take out")
            // And the next edit starts a new one.
            GameControls.setTarget("r1", "north")
            settled()
            compare(stored(racer).length, 1)
            verify(stored(racer)[0].assigned)
        }

        function test_a_profile_that_keeps_something_or_hides_one_stays() {
            given(racer, "wide", "", { mappings: [to("l1", "south")] })
            given(racer, "own", "device:" + ds, { mappings: [to("l1", "west"), to("r1", "north")] })
            enter(ds, racer)
            verify(GameControls.unsetTarget("l1"))
            settled()
            compare(saves().pop().mappings, [to("r1", "north")])
            verify(GameControls.unsetTarget("r1"))
            settled()
            compare(stored(racer).map(r => r.id).sort(), ["own", "wide"])
            compare(target(ds, racer, "l1"), "l1", "the wider one stays hidden from this pad")
            compare(target(xbox, racer, "l1"), "south")
        }

        // Taken out while the save that stored it is still on its way.
        function test_a_mapping_taken_out_at_once_is_not_stored() {
            enter(ds, racer)
            Input.mockHoldSaves(true)
            GameControls.setTarget("l1", "west")
            tryCompare(GameControls, "phase", "save")
            verify(GameControls.unsetTarget("l1"))
            Input.mockHoldSaves(false)
            settled()
            compare(stored(racer), [])
            compare(toastTexts(), [])
        }

        // The same rule for the layout and for a stick (RUY-2500): no empty profile stays behind.
        function test_no_profile_stays_after_the_last_value_is_taken_out_data() {
            return [{ tag: "a button", put: () => GameControls.setTarget("l1", "west"), take: () => GameControls.unsetTarget("l1") },
                    { tag: "the layout", put: () => GameControls.setLayout("nintendo"), take: () => GameControls.setLayout("") },
                    { tag: "a stick", put: () => GameControls.setStick("left", "inner_deadzone", 0.2, false),
                      take: () => GameControls.resetStick("left") }]
        }
        function test_no_profile_stays_after_the_last_value_is_taken_out(row) {
            enter(ds, racer)
            row.put()
            settled()
            compare(stored(racer).length, 1)
            row.take()
            settled()
            compare(stored(racer), [])
            verify(!GameControls.hasProfile, "Reset has nothing to do")
        }

        // What a slot holds cannot be read: it may differ, so it asks.
        function test_applies_to_asks_when_what_it_replaces_cannot_be_read() {
            given(racer, "wide", "", { mappings: [to("l1", "west")] })
            given(racer, "own", "device:" + ds, { mappings: [to("l1", "west")] })
            enter(ds, racer)
            tryVerify(() => GameControls.appliesValue === "device:" + ds && GameControls.stored !== null, 2000)
            askedSpy.clear()
            Input.mockSetProfileStatusOnce("GetProfile", "failed")
            GameControls.setAppliesTo("all")
            tryCompare(askedSpy, "count", 1)
            compare(askedSpy.signalArguments[0][1], [""])
        }

        // ---- refusals ----------------------------------------------------------------------------------

        function test_a_refused_change_says_what_helps_data() {
            const full = "No room for more controls / Reset the controls of a game you no longer play, then try again."
            return [{ tag: "save full", method: "SaveProfile", status: "full", toast: full },
                    { tag: "assign full", method: "AssignProfile", status: "full", toast: full },
                    { tag: "too large", method: "SaveProfile", status: "too-large",
                      toast: "Could not save the change / These controls have become too big to save." },
                    { tag: "failed", method: "SaveProfile", status: "failed", toast: "Could not save the change / Try again." }]
        }
        function test_a_refused_change_says_what_helps(row) {
            given(racer, "wide", "", { mappings: [to("l1", "south")] })
            enter(ds, racer)
            Input.mockSetProfileStatusOnce(row.method, row.status)
            GameControls.setAppliesTo("device:" + ds)
            settled()
            compare(toastTexts(), [row.toast])
            compare(stored(racer).map(r => r.id), ["wide"], "nothing is left without a slot")
            compare(GameControls.appliesValue, "all", "the page shows what applies")
            GameControls.setTarget("r1", "north")
            settled()
            compare(target(xbox, racer, "l1"), "south")
            compare(target(xbox, racer, "r1"), "north", "and the next edit changes it")
        }

        // The wide profile is saved, the pad's own keeps its slot: an edit made at once may not go to the wide one.
        property bool editOnRefusal: false
        Connections {
            target: GameControls
            enabled: tc.editOnRefusal
            function onFailed() { GameControls.setTarget("r1", "north") }
        }
        function test_after_a_refused_clear_no_edit_reaches_the_other_controllers_data() {
            return [{ tag: "a game", item: racer, wide: "wide" }, { tag: "all games", item: "", wide: "controls-all" }]
        }
        function test_after_a_refused_clear_no_edit_reaches_the_other_controllers(row) {
            given(row.item, row.wide, "", { mappings: [to("l1", "south")] })
            given(row.item, "own", "device:" + ds, { mappings: [to("l1", "west")] })
            enter(ds, row.item)
            tryVerify(() => GameControls.stored?.id === "own", 2000)
            Input.mockSetProfileStatusOnce("AssignProfile", "failed")
            editOnRefusal = true
            GameControls.setAppliesTo("all", true)
            settled()
            editOnRefusal = false
            compare(calls("AssignProfile").length, 1, "only the slot to empty was asked for")
            compare(toastTexts(), ["Could not save the change / Try again."])
            compare(GameControls.appliesValue, "device:" + ds, "its own still applies")
            compare(target(xbox, row.item, "r1"), "r1")
            GameControls.setTarget("r1", "north")
            settled()
            compare(target(ds, row.item, "r1"), "north")
            compare(target(xbox, row.item, "r1"), "r1", "the next edit stays with the pad")
        }

        // The game's own profile is read after the answer about what lies below: it is no word about that.
        function test_a_later_answer_does_not_hide_that_what_lies_below_is_missing() {
            given(racer, "own", "device:" + ds, { mappings: [to("l1", "west")] })
            enter("", golf)
            Input.mockHoldGets(true)
            Input.mockSetProfileStatus("GetEffectiveProfile", "failed")
            GameControls.show(ds, racer)
            tryCompare(GameControls, "loadState", "failed")
            Input.mockHoldGets(false)
            tryVerify(() => GameControls.stored?.id === "own")
            compare(GameControls.loadState, "failed")
            verify(!GameControls.ready)
            Input.mockSetProfileStatus("GetEffectiveProfile", "")
            GameControls.refresh()
            tryVerify(() => GameControls.ready)
            compare(GameControls.loadState, "ok")
        }

        function test_without_what_lies_below_nothing_is_edited() {
            Input.mockSetProfileStatusOnce("GetEffectiveProfile", "failed")
            GameControls.show(ds, racer)
            tryCompare(GameControls, "loadState", "failed")
            verify(!GameControls.setTarget("l1", "west"))
            GameControls.refresh()
            tryVerify(() => GameControls.ready, 3000, "the next list asks again")
            compare(GameControls.loadState, "ok")
        }

        // ---- Reset -------------------------------------------------------------------------------------

        function test_reset_empties_every_slot_of_this_game_only() {
            given(racer, "own", "device:" + ds, { mappings: [to("l1", "west")] })
            given(racer, "family", "family:xbox", { mappings: [to("l1", "west")] })
            given(golf, "golf", "", { mappings: [to("l1", "north")] })
            given("", "controls-all", "", { mappings: [to("l1", "south")] })
            enter(ds, racer)
            GameControls.resetAll()
            settled()
            compare(calls("ForgetItemControls"), [{ profile: me, item: racer }])
            compare(calls("DeleteProfile"), [])
            compare(stored(racer), [])
            compare(target(ds, racer, "l1"), "south")
            compare(target(ds, golf, "l1"), "north")
            compare(GameControls.targetOf("l1"), "south", "the page shows what lies below")
            verify(!GameControls.changed)
        }

        function test_reset_takes_every_pads_waiting_change_and_waits_for_the_save() {
            enter(ds, racer)
            Input.mockHoldSaves(true)
            GameControls.setTarget("l1", "west")
            tryCompare(GameControls, "phase", "save")
            enter(xbox, racer)
            GameControls.setTarget("l1", "north")
            enter(ds, golf)
            GameControls.setTarget("r1", "north")
            enter(ds, racer)
            GameControls.resetAll()
            compare(calls("ForgetItemControls").length, 0, "the save ends first")
            verify(!GameControls.setTarget("r1", "north"), "nothing is edited meanwhile")
            GameControls.show(pro)                      // it runs whatever is shown
            Input.mockHoldSaves(false)
            settled()
            compare(calls("ForgetItemControls").length, 1)
            compare(stored(racer), [])
            compare(stored(golf).length, 1, "another game's change is saved")
            compare(toastTexts(), [])
        }

        function test_a_refused_reset_says_so_and_reads_again() {
            given(racer, "own", "device:" + ds, { mappings: [to("l1", "west")] })
            enter(ds, racer)
            Input.mockSetProfileStatusOnce("ForgetItemControls", "failed")
            GameControls.resetAll()
            settled()
            compare(toastTexts(), ["Could not save the change / Try again."])
            compare(GameControls.targetOf("l1"), "west", "what is still there")
        }

        // ---- the level stays with the change -----------------------------------------------------------

        // Pairing a controller over a game's page always means all games.
        function test_pairing_over_a_games_page_writes_to_all_games() {
            enter(ds, racer)
            verify(!GameControls.setOwnLayout("nintendo"), "not on a game's level")
            Input.mockHoldSaves(true)
            GameControls.setTarget("l1", "west")
            tryCompare(GameControls, "phase", "save")
            enter(pro)
            verify(GameControls.setOwnLayout("nintendo"))
            Input.mockHoldSaves(false)
            settled()
            compare(calls("AssignProfile").map(a => a.scope + " " + a.scope_id),
                    [racer + " device:" + ds, "global device:" + pro])
            compare(stored(racer).length, 1)
            compare(target(pro, "", "south"), "east")
            compare(target(ds, racer, "l1"), "west")
        }

        // The page comes back while its change is on its way: the next one goes on from it.
        function test_a_page_that_comes_back_shows_its_change_on_its_way() {
            enter(ds, racer)
            Input.mockHoldSaves(true)
            GameControls.setTarget("l1", "west")
            tryCompare(GameControls, "phase", "save")
            enter(pro)
            enter(ds, racer)
            compare(GameControls.targetOf("l1"), "west")
            GameControls.setTarget("r1", "north")
            Input.mockHoldSaves(false)
            settled()
            compare(stored(racer).length, 1)
            compare(target(ds, racer, "l1"), "west")
            compare(target(ds, racer, "r1"), "north")
        }

        property var belows: []
        Connections {
            target: GameControls
            function onBelowChanged() {
                if (GameControls.below)
                    tc.belows = tc.belows.concat([GameControls.targetOf("l1")])
            }
        }
        function test_an_answer_for_the_page_before_is_not_taken() {
            given("flatpak:" + emulator, "emu", "", { mappings: [to("l1", "west")] })
            belows = []
            GameControls.show(ds, rom, emulator)
            GameControls.show(ds, racer)
            tryVerify(() => GameControls.ready)
            compare(calls("GetEffectiveProfile").length, 2)
            compare(belows, ["l1"], "only the second game's")
        }

        // ---- the cost ----------------------------------------------------------------------------------

        function test_a_page_asks_once_and_a_save_does_not_ask_again() {
            enter(ds, racer)
            const count = () => ["ListProfiles", "GetProfile", "GetEffectiveProfile"].map(m => calls(m).length)
            compare(count(), [1, 0, 1], "no profile of this game")
            given(racer, "own", "device:" + ds, { mappings: [to("l1", "west")] })
            enter(xbox, golf)
            Input.mockClearProfileCalls()
            enter(ds, racer)
            compare(count(), [1, 1, 1])
            GameControls.setTarget("r1", "north")
            settled()
            compare(calls("GetEffectiveProfile").length, 1)
        }

        function test_a_page_of_values_asks_for_the_list_only() {
            for (let i = 0; i < 40; ++i)
                given("flatpak:org.example.Game" + i, "g" + i, "", { mappings: [to("l1", "west")] })
            enter(ds, "flatpak:org.example.Game1")
            Input.mockClearProfileCalls()
            const before = listedSpy.count
            GameControls.list()
            tryCompare(listedSpy, "count", before + 1)
            compare(Input.mockProfileCalls().map(c => c.method), ["ListProfiles"])
            verify(!GameControls.ready, "nothing is edited from there")
            compare(GameControls.applyingFor({ id: ds, family: "playstation" }, "flatpak:org.example.Game7").id, "g7")
        }
    }
}
