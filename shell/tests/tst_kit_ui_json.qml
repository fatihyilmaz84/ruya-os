import QtQuick
import QtTest
import RuyaShell

// RUY-1782 (Kit-3a, ADR-015 A2.3): the shell writes <directory>/ruya-<id>/ui.json (ui-v1) for every profile
// user, from the values of its own kit adapters, rewritten on a change through a dot-named temp file and a
// rename; one folder per user (0750, access and default ACL user:<user>:r-x); a folder of a user no longer
// listed is shut and removed. The writer runs on `kitUiFs` (tst_main.cpp, TestKitUiFs): real files in a
// temporary folder and a log of every step, since the host has no profile users and no ACLs.
Item {
    id: host
    width: 400
    height: 300

    Component {
        id: writerComponent
        KitUiWriter { }
    }

    TestCase {
        id: tc
        name: "KitUiJson"
        when: windowShown

        readonly property string folderAcl: "u::rwx,u:61001:r-x,g::---,m::r-x,o::---"
        readonly property string ds: "bluetooth-054c-0ce6-3f2a9c41d0b7"

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            kitUiFs.reset()
            // The values a test changes, back to the defaults (one engine for the whole file).
            DeviceSettings.language = "en"
            DeviceSettings.reducedMotion = false
            DeviceSettings.effectsQuality = "high"
            DeviceSettings.thermalLimited = false
            DeviceSettings.soundTheme = "dreamglass"
            Display.setUiScale(0)
            Audio.setChannelVolume("ui", 100)
            Input.mockResetDevices()
            Input.mockResetProfiles()
            Input.mockActiveInput("", "")
            tryVerify(() => Audio.channelVolumes.ui === 100 && Input.activeFamily === "")
        }

        function cleanup() {
            kitUiFs.reset()
        }

        function makeWriter(users) {
            const w = createTemporaryObject(writerComponent, host, { directory: kitUiFs.root, users: users, fs: kitUiFs })
            verify(w)
            return w
        }
        // The parsed ui.json of a user, or null.
        function ui(user) {
            const text = kitUiFs.read(user + "/ui.json")
            return text === "" ? null : JSON.parse(text)
        }
        // The logged steps on a user's folder or its files.
        function callsOf(user) {
            return kitUiFs.calls().filter(c => c.split(" ").slice(1).some(t => t.split("/")[0] === user))
        }

        // The C++ check behind it: the ACL bytes and names and the plain-name rule.
        function test_acl_bytes_and_plain_names() {
            compare(userAclCheck, "")
        }

        function loadSchema() {
            const xhr = new XMLHttpRequest()
            xhr.open("GET", Qt.resolvedUrl("../../docs/specs/schemas/ui-v1.json"), false)
            xhr.send()
            return JSON.parse(xhr.responseText)
        }
        // Whether `value` satisfies the schema keywords ui-v1 uses for a property: type, minimum, maximum,
        // exclusiveMinimum, minLength, maxLength, pattern and enum (not a general validator).
        function conforms(prop, value) {
            if (prop.enum !== undefined)
                return prop.enum.includes(value)
            if (prop.const !== undefined)
                return value === prop.const
            if (prop.type === "number") {
                return typeof value === "number" && isFinite(value)
                    && (prop.minimum === undefined || value >= prop.minimum)
                    && (prop.exclusiveMinimum === undefined || value > prop.exclusiveMinimum)
                    && (prop.maximum === undefined || value <= prop.maximum)
            }
            if (prop.type === "string") {
                return typeof value === "string"
                    && (prop.minLength === undefined || value.length >= prop.minLength)
                    && (prop.maxLength === undefined || value.length <= prop.maxLength)
                    && (prop.pattern === undefined || new RegExp(prop.pattern).test(value))
            }
            return prop.type === "boolean" ? typeof value === "boolean" : true
        }

        // ui-v1's bounds (RUY-1803) are one rule: the schema states the numbers of UiJson.h (`uiJsonBounds`,
        // tst_main.cpp), which ThemeSource's setters apply on both sides.
        function test_the_schema_states_the_bounds_of_the_one_rule() {
            const p = loadSchema().properties
            compare(p.uiScale.maximum, uiJsonBounds.maxUiScale)
            compare(p.theme.maxLength, uiJsonBounds.maxThemeLength)
            compare(p.language.maxLength, uiJsonBounds.maxLanguageLength)
            compare(p.language.pattern, uiJsonBounds.languagePattern)
        }
        // A value outside the bounds is refused by the schema, one inside at their edge is accepted.
        function test_the_schema_refuses_values_outside_the_bounds() {
            const p = loadSchema().properties
            verify(conforms(p.uiScale, 4) && conforms(p.uiScale, 0.5))
            verify(!conforms(p.uiScale, 4.5) && !conforms(p.uiScale, 0) && !conforms(p.uiScale, -1) && !conforms(p.uiScale, "2"))
            verify(conforms(p.language, "en") && conforms(p.language, "zh-Hant-TW") && conforms(p.language, "a".repeat(35)))
            for (const bad of ["", "en us", "tr_TR", "../tr", "tr.UTF-8", "türk", "a".repeat(36)])
                verify(!conforms(p.language, bad), "language " + JSON.stringify(bad))
            verify(conforms(p.theme, "dreamglass") && conforms(p.theme, "t".repeat(64)))
            verify(!conforms(p.theme, "") && !conforms(p.theme, "t".repeat(65)))
        }
        // The shell's writer never writes outside them: every value of its document conforms to its property,
        // at the largest UI size the shell offers and in another language.
        function test_the_writer_stays_inside_the_bounds() {
            Display.setUiScale(200)
            DeviceSettings.language = "tr"
            makeWriter(["ruya-a"])
            tryVerify(() => ui("ruya-a") !== null && ui("ruya-a").uiScale === 2 && ui("ruya-a").language === "tr")
            const p = loadSchema().properties
            const doc = ui("ruya-a")
            for (const key of Object.keys(p))
                verify(conforms(p[key], doc[key]), key + " = " + JSON.stringify(doc[key]))
        }

        // The writer's fields are the schema's, all required, nothing else.
        function test_the_document_is_the_schema() {
            makeWriter(["ruya-a"])
            tryVerify(() => ui("ruya-a") !== null)
            const schema = loadSchema()
            const keys = Object.keys(ui("ruya-a")).sort()
            compare(keys, Object.keys(schema.properties).sort())
            compare(schema.required.slice().sort(), keys)
            // A field added within version 1 is optional and readers ignore unknown ones (the schema's rule).
            compare(schema.additionalProperties, true)
            compare(ui("ruya-a").version, 1)
        }

        // Each value as the shell's adapters hold it, and its rewrite when it changes.
        function test_each_value_and_its_rewrite() {
            makeWriter(["ruya-a"])
            tryVerify(() => ui("ruya-a") !== null)
            const first = ui("ruya-a")
            compare(first.theme, ThemeSource.theme)
            compare(first.tier, "high")
            compare(first.uiScale, ThemeSource.uiScale)
            compare(first.reducedMotion, false)
            compare(first.safeArea, ThemeSource.safeArea)
            compare(first.language, "en")
            compare(first.confirmButton, "family")
            compare(first.padFamily, "")
            compare(first.soundTheme, "dreamglass")
            compare(first.uiSoundGain, 1)

            const other = DeviceSettings.availableThemes.find(t => t !== DeviceSettings.theme)
            DeviceSettings.theme = other
            tryVerify(() => ui("ruya-a").theme === other)
            DeviceSettings.effectsQuality = "balanced"
            tryVerify(() => ui("ruya-a").tier === "balanced")
            DeviceSettings.thermalLimited = true      // the thermal limit is part of the tier
            tryVerify(() => ui("ruya-a").tier === "performance")
            DeviceSettings.thermalLimited = false
            tryVerify(() => ui("ruya-a").tier === "balanced")
            Display.setUiScale(125)
            tryVerify(() => ui("ruya-a").uiScale === 1.25)
            DeviceSettings.reducedMotion = true
            tryVerify(() => ui("ruya-a").reducedMotion === true)
            DeviceSettings.overscan = 0.03
            tryVerify(() => ui("ruya-a").safeArea === 0.03)
            DeviceSettings.language = "tr"
            tryVerify(() => ui("ruya-a").language === "tr")
            Input.setRoute("shell", "", "", "", "p2", "")
            Input.setConfirmButton(ds, "east")
            tryVerify(() => Input.mockConfirmButton("p2", ds) === "east", 2000)
            Input.mockActiveInput(ds, "playstation")
            tryVerify(() => ui("ruya-a").padFamily === "playstation")
            tryVerify(() => ui("ruya-a").confirmButton === "east")
            DeviceSettings.soundTheme = "user:Plain"
            tryVerify(() => ui("ruya-a").soundTheme === "user:Plain")
            Audio.setChannelVolume("ui", 40)
            tryVerify(() => ui("ruya-a").uiSoundGain === 0.4)
        }

        // pad1Confirm (RUY-1788): the button that confirms on seat 1's pad, the one an app reads as
        // ruya-input/pad1: by its family and its Confirm mode (InputSource.acceptPosition, ruya-inputd's table),
        // "" while seat 1 has no pad. It follows the seat moving, the pad's mode and the profile's pads.
        function test_pad1_confirm_is_seat_ones_resolved_button() {
            const dualSense = ds   // playstation
            const pro = "bluetooth-057e-2009-b7c0e1f2a3d4"   // nintendo
            Input.setRoute("locked", "", "", "", "", "")
            tryVerify(() => Input.status === "ok" && Input.players.length === 0, 2000, "no seats while locked")
            makeWriter(["ruya-a"])
            tryVerify(() => ui("ruya-a") !== null)
            compare(ui("ruya-a").pad1Confirm, "")

            Input.setRoute("shell", "", "", "", "p1", "")
            tryVerify(() => Input.status === "ok" && Input.mockServiceProfile() === "p1", 2000)
            Input.setConfirmButton(dualSense, "family")
            Input.setConfirmButton(pro, "family")
            Input.joinPlayer(dualSense, "p1")
            tryVerify(() => Input.players.some(p => p.slot === 1 && p.device_id === dualSense), 2000, "seat 1 on the DualSense")
            tryVerify(() => ui("ruya-a").pad1Confirm === "south", 2000, "a PlayStation pad confirms with Cross")
            Input.setConfirmButton(dualSense, "east")
            tryVerify(() => ui("ruya-a").pad1Confirm === "east", 2000, "Confirm in menus: Right")

            Input.joinPlayer(pro, "p1")   // player 1's own profile moves seat 1 to that pad
            tryVerify(() => Input.players.some(p => p.slot === 1 && p.device_id === pro), 2000, "seat 1 on the Pro Controller")
            compare(Input.devices.find(d => d.id === pro).family, "nintendo")
            tryVerify(() => ui("ruya-a").pad1Confirm === "east", 2000, "a Nintendo pad confirms with A, on the right")
            Input.setConfirmButton(pro, "south")
            tryVerify(() => ui("ruya-a").pad1Confirm === "south", 2000, "Confirm in menus: Bottom")

            Input.setConfirmButton(dualSense, "family")
            Input.setConfirmButton(pro, "family")
            Input.setRoute("locked", "", "", "", "", "")
            tryVerify(() => ui("ruya-a").pad1Confirm === "", 2000, "nobody signed in: no seat-1 pad")
        }

        // Every write goes to the dot-named temp file and is renamed over ui.json: a reader never sees a
        // partial file, and the kit's directory watch skips the temp name.
        function test_written_through_a_temp_file_then_renamed() {
            makeWriter(["ruya-a"])
            tryVerify(() => ui("ruya-a") !== null)
            DeviceSettings.reducedMotion = true
            tryVerify(() => kitUiFs.calls().filter(c => c.startsWith("rename")).length === 2)
            const calls = kitUiFs.calls()
            verify(!calls.some(c => c.startsWith("write ruya-a/ui.json")), calls)
            for (let i = 0; i < calls.length; ++i) {
                if (calls[i].startsWith("write")) {
                    compare(calls[i], "write ruya-a/.ui.json.tmp")
                    compare(calls[i + 1], "rename ruya-a/.ui.json.tmp ruya-a/ui.json")
                }
            }
            verify(!kitUiFs.exists("ruya-a/.ui.json.tmp"))
            compare(ui("ruya-a").reducedMotion, true)
        }

        // One folder per profile user, made in this order: mkdir, 0750, the access ACL, the default ACL;
        // a name that is not plain, root and an unknown user get nothing.
        function test_one_folder_per_user_with_its_acl() {
            makeWriter(["ruya-a", "ruya-b", "", "../ruya-a", ".ruya-a", "ruya-a/x", "ruya-root", "ruya-nobody"])
            tryVerify(() => ui("ruya-a") !== null && ui("ruya-b") !== null)
            compare(callsOf("ruya-a"), ["mkdir ruya-a", "mode ruya-a 750", "acl access ruya-a " + folderAcl,
                                        "acl default ruya-a " + folderAcl, "write ruya-a/.ui.json.tmp",
                                        "rename ruya-a/.ui.json.tmp ruya-a/ui.json"])
            verify(callsOf("ruya-b").includes("acl default ruya-b u::rwx,u:61002:r-x,g::---,m::r-x,o::---"))
            const others = kitUiFs.calls().filter(c => !/ ruya-[ab](\/| |$)/.test(c))
            compare(others, [], "nothing for the other names")
            verify(!kitUiFs.exists("ruya-root") && !kitUiFs.exists("ruya-nobody") && !kitUiFs.exists("ruya-a/x"))
        }

        // The writer's own plain-name guard (RUY-1794): a name that is not plain stops there even when it has a
        // uid (the fake gives "ruya-a/x" and ".ruya-a" one), so no folder step reaches anything but ruya-a.
        function test_a_name_that_is_not_plain_stops_at_the_guard_even_with_a_uid() {
            makeWriter(["ruya-a/x", ".ruya-a", "ruya-a"])
            tryVerify(() => ui("ruya-a") !== null)
            compare(kitUiFs.calls(), ["mkdir ruya-a", "mode ruya-a 750", "acl access ruya-a " + folderAcl,
                                      "acl default ruya-a " + folderAcl, "write ruya-a/.ui.json.tmp",
                                      "rename ruya-a/.ui.json.tmp ruya-a/ui.json"])
            verify(!kitUiFs.exists("ruya-a/x") && !kitUiFs.exists(".ruya-a"))
        }

        // A write that fails is tried again by the next write, which any later change starts (RUY-1794): the
        // last good ui.json stays meanwhile.
        function test_a_failed_write_is_retried_at_the_next_change() {
            const w = makeWriter(["ruya-a"])
            tryVerify(() => ui("ruya-a") !== null && !w.pending)
            kitUiFs.failStep("write ruya-a")
            DeviceSettings.reducedMotion = true
            tryVerify(() => kitUiFs.calls().filter(c => c.startsWith("write")).length === 2 && !w.pending)
            compare(ui("ruya-a").reducedMotion, false, "the last good file stays")
            verify(!kitUiFs.exists("ruya-a/.ui.json.tmp"))
            kitUiFs.failStep("")
            w.users = ["ruya-a", "ruya-b"]        // a change that leaves the document as it is: the next write
            tryVerify(() => ui("ruya-b") !== null && ui("ruya-a").reducedMotion === true)
        }

        // A burst of changes is one write per user; a value set to what it already is writes nothing.
        function test_one_write_per_change_burst() {
            const w = makeWriter(["ruya-a", "ruya-b"])
            tryVerify(() => ui("ruya-a") !== null && ui("ruya-b") !== null && !w.pending)
            kitUiFs.clearCalls()
            DeviceSettings.language = "tr"
            DeviceSettings.reducedMotion = true
            DeviceSettings.language = "en"
            verify(w.pending, "a change waits for the debounce")
            tryVerify(() => !w.pending)
            compare(kitUiFs.calls().filter(c => c.startsWith("write")), ["write ruya-a/.ui.json.tmp",
                                                                         "write ruya-b/.ui.json.tmp"])
            compare(ui("ruya-a").reducedMotion, true)
            kitUiFs.clearCalls()
            DeviceSettings.language = "tr"
            DeviceSettings.language = "en"      // back where it was: the same document
            verify(w.pending)
            tryVerify(() => !w.pending)
            compare(kitUiFs.calls(), [])
        }

        // A user no longer listed: its folder is shut (0700, so the ACL mask gives its entry nothing) before
        // its files go, then removed. The others stay.
        function test_a_removed_user_loses_its_folder() {
            const w = makeWriter(["ruya-a", "ruya-b"])
            tryVerify(() => ui("ruya-a") !== null && ui("ruya-b") !== null)
            kitUiFs.clearCalls()
            w.users = ["ruya-a"]
            tryVerify(() => !kitUiFs.exists("ruya-b"))
            compare(callsOf("ruya-b"), ["mode ruya-b 700", "remove ruya-b/ui.json", "remove ruya-b/.ui.json.tmp",
                                        "rmdir ruya-b"])
            verify(ui("ruya-a") !== null)
            compare(callsOf("ruya-a"), [], "the kept user's file is not rewritten")
            w.users = ["ruya-a", "ruya-b"]      // back: a new folder with its ACL
            tryVerify(() => ui("ruya-b") !== null)
            verify(callsOf("ruya-b").includes("mkdir ruya-b"))
        }

        // A folder left from an earlier run of a user not listed now is removed at the first write.
        function test_a_folder_left_from_before_is_removed() {
            kitUiFs.leaveFolder("ruya-gone")
            verify(kitUiFs.exists("ruya-gone/ui.json"))
            makeWriter(["ruya-a"])
            tryVerify(() => !kitUiFs.exists("ruya-gone"))
            verify(kitUiFs.calls().includes("mode ruya-gone 700"))
        }

        // A step that fails leaves no half-made folder (and so no ui.json without its ACL).
        function test_a_failed_acl_leaves_no_folder() {
            kitUiFs.failStep("acl default ruya-a")
            makeWriter(["ruya-a", "ruya-b"])
            tryVerify(() => ui("ruya-b") !== null)
            tryVerify(() => !kitUiFs.exists("ruya-a"))
            const calls = callsOf("ruya-a")
            verify(!calls.some(c => c.startsWith("write")), calls)
            compare(calls[calls.length - 1], "rmdir ruya-a")
        }
    }
}
