import QtQuick
import QtTest
import RuyaShell

// RUY-1104: the Platform facade (org.ruyaos.Platform1.Manage) against the mock backend: the
// capabilities and their defaults, the permissions a profile set, setting one, a reply that arrives
// after a newer one, and the one rule of who may change whose permissions (mayChange, lead-45).
// RUY-1154 (ADR-048 A3): the families with their default and admin-only flag (a(ssb)), three
// states (allowed, denied, cleared back to unset), and roms.manage for admins only.
// Mock profiles: p1 Player One (admin, PIN 1234), p2 Ada (standard), p3 Sam (guest role).
Item {
    id: host
    width: 320
    height: 240

    SignalSpy { id: setSpy; target: Platform; signalName: "setPermissionFinished" }
    SignalSpy { id: clearSpy; target: Platform; signalName: "clearPermissionFinished" }
    SignalSpy { id: capsSpy; target: Platform; signalName: "capabilitiesChanged" }
    SignalSpy { id: listSpy; target: Platform; signalName: "permissionsChanged" }
    SignalSpy { id: failSpy; target: Platform; signalName: "permissionsFailed" }

    TestCase {
        id: tc
        name: "Platform"
        when: windowShown

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            Profiles.resetMockForTests("seeded")
            tryVerify(() => Profiles.profiles.length === 3)
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            Platform.mockReset()
            setSpy.clear()
            clearSpy.clear()
            capsSpy.clear()
            failSpy.clear()
            listSpy.clear()
        }

        function signIn(id, pin) {
            Profiles.switchTo(id, pin)
            tryCompare(Profiles, "activeProfile", id)
        }

        // The arguments of the spy's first emission, one by one (QtTest's compare of two arrays
        // does not look inside).
        function compareArgs(spy, expected) {
            compare(spy.signalArguments[0].length, expected.length)
            for (let i = 0; i < expected.length; ++i)
                compare(spy.signalArguments[0][i], expected[i])
        }

        // Asks for a profile's list and waits for the reply (the singleton keeps the last list
        // of an earlier test, so the profile alone would not tell).
        function load(profileId) {
            const before = listSpy.count
            Platform.refreshPermissions(profileId)
            tryVerify(() => listSpy.count === before + 1)
            compare(Platform.permissionsProfile, profileId)
        }

        // The families as the service lists them; the singleton keeps the last list, so the
        // reply is waited for by its signal.
        function loadCapabilities() {
            const before = capsSpy.count
            Platform.refreshCapabilities()
            tryVerify(() => capsSpy.count === before + 1)
        }

        // A change of `key` of `profileId` for the app, and the status the reply carries.
        function setStatus(profileId, key) {
            const before = setSpy.count
            Platform.setPermission(profileId, "org.example.Emu", key, true)
            tryCompare(setSpy, "count", before + 1)
            return setSpy.signalArguments[before][3]
        }

        // The keys of services/ruya-platform/src/capabilities.rs tests (`every_family_has_valid_keys`
        // and `malformed_keys_are_no_capability`): the mock takes exactly these and refuses exactly
        // these. Keep the two lists the same as the service's.
        readonly property string sha1: "0123456789abcdef0123456789abcdef01234567"
        readonly property var validKeys: [
            "lifecycle", "rom." + sha1, "roms.snes", "roms.ps_2", "roms.allx", "roms.all",
            "roms.manage", "roms." + "x".repeat(32)
        ]
        readonly property var malformedKeys: [
            "", "rom." + sha1.slice(0, 39), "rom." + sha1 + "0", "rom." + sha1.toUpperCase(),
            "rom." + sha1.slice(0, 39) + "g", "rom.", "roms.", "roms.ALL", "roms.Snes", "roms.ps-2",
            "roms." + "x".repeat(33), "bios.psx", "Lifecycle", "lifecycle ", "captures", "roms",
            "rom", "roms.all.x"
        ]

        function test_the_mock_takes_exactly_the_services_keys() {
            signIn("p1", "1234")
            loadCapabilities()
            for (const key of validKeys)
                compare(setStatus("p2", key), "ok", "valid: " + key)
            for (const key of malformedKeys)
                compare(setStatus("p2", key), "invalid-argument", "malformed: " + key)
            load("p2")
            compare(Platform.permissions.length, validKeys.length, "only the valid keys were stored")
        }

        // Fails closed (RUY-1299): without the families the admin-only flags are unknown.
        function test_mayChange_is_false_until_the_families_are_listed() {
            signIn("p1", "1234")
            compare(Platform.capabilities.length, 0)
            verify(!Platform.mayChange("p1"), "an admin, nothing listed")
            verify(!Platform.mayChange("p2", "roms.manage"))
            Platform.setPermission("p2", "org.example.Racer", "lifecycle", false)
            tryCompare(setSpy, "count", 1)
            compareArgs(setSpy, ["p2", "org.example.Racer", "lifecycle", "not-allowed"])
            Platform.clearPermission("p2", "org.example.Racer", "lifecycle")
            tryCompare(clearSpy, "count", 1)
            compare(clearSpy.signalArguments[0][3], "not-allowed")
            loadCapabilities()
            verify(Platform.mayChange("p1"), "listed")
            verify(Platform.mayChange("p2", "roms.manage"))
            compare(setStatus("p2", "lifecycle"), "ok")
        }

        function test_capabilities_list_every_family_with_its_default() {
            compare(Platform.capabilities.length, 0)
            loadCapabilities()
            const want = [["lifecycle", "allow", false], ["rom.<sha1>", "ask", false],
                          ["roms.<system>", "ask", false], ["roms.all", "ask", false],
                          ["roms.manage", "allow", true], ["saves.manage", "allow", false]]
            compare(Platform.capabilities.length, want.length)
            for (let i = 0; i < want.length; ++i) {
                compare(Platform.capabilities[i].key, want[i][0])
                compare(Platform.capabilities[i].defaultState, want[i][1])
                compare(Platform.capabilities[i].adminOnly, want[i][2])
            }
        }

        // Allowed and denied are listed; a cleared key is unset again and is not.
        function test_a_choice_is_allowed_denied_or_cleared() {
            signIn("p2", "")
            loadCapabilities()
            const rom = "rom.0123456789abcdef0123456789abcdef01234567"
            Platform.setPermission("p2", "org.example.Emu", rom, true)
            Platform.setPermission("p2", "org.example.Emu", "roms.snes", false)
            tryCompare(setSpy, "count", 2)
            compare(setSpy.signalArguments[0][3], "ok")
            compare(setSpy.signalArguments[1][3], "ok")
            load("p2")
            compare(Platform.permissions.length, 2)
            compare(Platform.permissions[0].capability, rom)
            compare(Platform.permissions[0].allowed, true)
            compare(Platform.permissions[1].capability, "roms.snes")
            compare(Platform.permissions[1].allowed, false, "denied is a choice, not unset")
            Platform.clearPermission("p2", "org.example.Emu", "roms.snes")
            tryCompare(clearSpy, "count", 1)
            compareArgs(clearSpy, ["p2", "org.example.Emu", "roms.snes", "ok"])
            load("p2")
            compare(Platform.permissions.length, 1, "cleared: unset again")
            compare(Platform.permissions[0].capability, rom)
            Platform.clearPermission("p2", "org.example.Emu", "nonsense")
            tryCompare(clearSpy, "count", 2)
            compare(clearSpy.signalArguments[1][3], "invalid-argument")
        }

        function test_clear_permission_follows_mayChange() {
            signIn("p1", "1234")
            loadCapabilities()
            Platform.setPermission("p2", "org.example.Racer", "lifecycle", false)
            tryCompare(setSpy, "count", 1)
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            signIn("p3", "")
            Platform.clearPermission("p2", "org.example.Racer", "lifecycle")
            tryCompare(clearSpy, "count", 1)
            compareArgs(clearSpy, ["p2", "org.example.Racer", "lifecycle", "not-allowed"])
            load("p2")
            compare(Platform.permissions.length, 1, "the refused clear changed nothing")
        }

        function test_mayChange_roms_manage_is_for_admins_only() {
            loadCapabilities()
            signIn("p2", "")
            verify(!Platform.mayChange("p2", "roms.manage"), "a standard profile")
            verify(Platform.mayChange("p2", "roms.all"), "other keys are unchanged")
            verify(Platform.mayChange("p2", "lifecycle"))
            verify(Platform.mayChange("p2"))
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            signIn("p3", "")
            verify(!Platform.mayChange("p3", "roms.manage"), "a guest-role profile")
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            signIn("p1", "1234")
            verify(Platform.mayChange("p1", "roms.manage"), "an admin")
            verify(Platform.mayChange("p2", "roms.manage"), "an admin, for another profile")
            Profiles.createGuest()
            tryVerify(() => Profiles.guests.length === 1)
            verify(!Platform.mayChange(Profiles.guests[0].id, "roms.manage"), "a temporary guest")
            verify(!Platform.mayChange(Profiles.guests[0].id, "roms.all"))
        }

        function test_set_roms_manage_follows_mayChange() {
            loadCapabilities()
            signIn("p2", "")
            Platform.setPermission("p2", "org.ruyaos.RomManager", "roms.manage", true)
            tryCompare(setSpy, "count", 1)
            compareArgs(setSpy, ["p2", "org.ruyaos.RomManager", "roms.manage", "not-allowed"])
            Platform.clearPermission("p2", "org.ruyaos.RomManager", "roms.manage")
            tryCompare(clearSpy, "count", 1)
            compare(clearSpy.signalArguments[0][3], "not-allowed")
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            signIn("p1", "1234")
            Platform.setPermission("p2", "org.ruyaos.RomManager", "roms.manage", true)
            tryCompare(setSpy, "count", 2)
            compare(setSpy.signalArguments[1][3], "ok")
        }

        // The list held back (a snapshot with the choice) lands after a clear and a newer list:
        // it must not bring the cleared choice back.
        function test_a_late_list_does_not_bring_a_cleared_choice_back() {
            signIn("p2", "")
            loadCapabilities()
            Platform.setPermission("p2", "org.example.Emu", "roms.all", true)
            tryCompare(setSpy, "count", 1)
            Platform.mockRefreshDelayed(300, "p2")
            Platform.clearPermission("p2", "org.example.Emu", "roms.all")
            tryCompare(clearSpy, "count", 1)
            load("p2")
            compare(Platform.permissions.length, 0)
            tryVerify(() => Platform.mockPendingReplies() === 0)
            wait(0)
            compare(listSpy.count, 1, "the late reply was dropped")
            compare(Platform.permissions.length, 0)
        }

        function test_a_set_permission_is_listed() {
            signIn("p2", "")
            loadCapabilities()
            load("p2")
            compare(Platform.permissions.length, 0, "nothing set: the defaults")
            Platform.setPermission("p2", "org.example.Racer", "lifecycle", false)
            tryCompare(setSpy, "count", 1)
            compareArgs(setSpy, ["p2", "org.example.Racer", "lifecycle", "ok"])
            load("p2")
            compare(Platform.permissions.length, 1)
            compare(Platform.permissions[0].appId, "org.example.Racer")
            compare(Platform.permissions[0].capability, "lifecycle")
            compare(Platform.permissions[0].allowed, false)
            Platform.setPermission("p2", "org.example.Racer", "lifecycle", true)
            tryCompare(setSpy, "count", 2)
            load("p2")
            compare(Platform.permissions.length, 1)
            compare(Platform.permissions[0].allowed, true)
        }

        function test_a_bad_request_is_refused_by_the_backend() {
            signIn("p2", "")
            loadCapabilities()
            Platform.setPermission("p2", "org.example.Racer", "nonsense", true)
            tryCompare(setSpy, "count", 1)
            compare(setSpy.signalArguments[0][3], "invalid-argument")
            Platform.refreshPermissions("")
            tryCompare(failSpy, "count", 1)
            compareArgs(failSpy, ["", "invalid-argument"])
        }

        // The reply to the first list (held back, a snapshot of p2) arrives after the list of p1:
        // it must not put p2's choices back.
        function test_a_late_permission_list_is_dropped() {
            signIn("p1", "1234")
            loadCapabilities()
            Platform.setPermission("p2", "org.example.Racer", "lifecycle", false)
            tryCompare(setSpy, "count", 1)
            Platform.mockRefreshDelayed(300, "p2")
            compare(Platform.mockPendingReplies(), 1)
            load("p1")
            compare(Platform.permissions.length, 0)
            tryVerify(() => Platform.mockPendingReplies() === 0)
            wait(0)
            compare(listSpy.count, 1, "the late reply of p2 was dropped")
            compare(Platform.permissionsProfile, "p1")
            compare(Platform.permissions.length, 0)
        }

        function test_mayChange_a_profile_changes_its_own() {
            signIn("p2", "")
            loadCapabilities()
            verify(Platform.mayChange("p2"))
            verify(!Platform.mayChange("p1"), "a standard profile never changes another's")
            verify(!Platform.mayChange("p3"))
            verify(!Platform.mayChange(""))
        }

        function test_mayChange_an_admin_changes_any() {
            signIn("p1", "1234")
            loadCapabilities()
            verify(Platform.mayChange("p1"))
            verify(Platform.mayChange("p2"))
            verify(Platform.mayChange("p3"))
        }

        function test_mayChange_nobody_changes_a_temporary_guests() {
            signIn("p1", "1234")
            loadCapabilities()
            Profiles.createGuest()
            tryVerify(() => Profiles.guests.length === 1)
            const guest = Profiles.guests[0].id
            verify(!Platform.mayChange(guest), "a guest has the defaults only")
            verify(Platform.mayChange("p2"))
        }

        function test_mayChange_a_guest_changes_nothing() {
            signIn("p3", "")
            verify(!Platform.mayChange("p3"))
            verify(!Platform.mayChange("p1"))
            verify(!Platform.mayChange("p2"))
        }

        function test_mayChange_nobody_signed_in_changes_nothing() {
            verify(!Platform.mayChange("p1"))
        }

        // RUY-1741: the mock keeps the store's caps (services/ruya-platform/src/store.rs: 256 `rom.<sha1>` keys, 512 keys
        // of an app per profile): a new key beyond them is refused, a key already set may change, another app counts
        // for nothing.
        function romKey(i) { return "rom." + Number(i + 1).toString(16).padStart(40, "0") }
        function setMany(profileId, appId, keys) {
            const before = setSpy.count
            for (const key of keys)
                Platform.setPermission(profileId, appId, key, true)
            tryCompare(setSpy, "count", before + keys.length, 20000)
            for (let i = before; i < before + keys.length; ++i)
                compare(setSpy.signalArguments[i][3], "ok", "stored " + setSpy.signalArguments[i][2])
        }
        function statusOf(appId, key, allowed) {
            const before = setSpy.count
            Platform.setPermission("p1", appId, key, allowed)
            tryCompare(setSpy, "count", before + 1)
            return setSpy.signalArguments[before][3]
        }

        function test_the_mock_keeps_the_stores_caps() {
            signIn("p1", "1234")
            loadCapabilities()
            const roms = []
            for (let i = 0; i < 256; ++i)
                roms.push(romKey(i))
            setMany("p1", "org.example.Emu", roms)
            compare(statusOf("org.example.Emu", romKey(256), true), "limit-reached", "the 257th rom key")
            compare(statusOf("org.example.Emu", romKey(0), false), "ok", "a key that is set may change")
            compare(statusOf("org.example.Other", romKey(256), true), "ok", "another app has its own count")
            compare(statusOf("org.example.Emu", "roms.snes", true), "ok", "the other families count apart")
            Platform.clearPermission("p1", "org.example.Emu", romKey(1))
            tryCompare(clearSpy, "count", 1)
            compare(statusOf("org.example.Emu", romKey(256), true), "ok", "room again after a clear")
            load("p1")
            compare(Platform.permissions.filter(p => p.appId === "org.example.Emu" && p.capability === romKey(256)).length, 1)
            // 512 keys in all: 256 rom keys, roms.snes, 254 more systems and roms.all; the 513th is refused whatever its family.
            const systems = []
            for (let i = 0; i < 254; ++i)
                systems.push("roms.s" + i)
            setMany("p1", "org.example.Emu", systems)
            compare(statusOf("org.example.Emu", "roms.all", true), "ok", "the 512th key")
            compare(statusOf("org.example.Emu", "lifecycle", true), "limit-reached", "the 513th key")
            compare(statusOf("org.example.Emu", "roms.snes", false), "ok", "a key that is set may change")
        }

        function test_the_mock_can_answer_every_change_with_one_word() {
            signIn("p1", "1234")
            loadCapabilities()
            Platform.mockPermissionFault("failed")
            compare(statusOf("org.example.Emu", "roms.snes", true), "failed")
            Platform.clearPermission("p1", "org.example.Emu", "roms.snes")
            tryCompare(clearSpy, "count", 1)
            compare(clearSpy.signalArguments[0][3], "failed")
            load("p1")
            compare(Platform.permissions.length, 0, "a refused change stored nothing")
            Platform.mockPermissionFault("")
            compare(statusOf("org.example.Emu", "roms.snes", true), "ok")
            load("p1")
            compare(Platform.permissions.length, 1)
        }

        function test_set_permission_follows_mayChange() {
            signIn("p3", "")
            loadCapabilities()
            Platform.setPermission("p2", "org.example.Racer", "lifecycle", false)
            tryCompare(setSpy, "count", 1)
            compareArgs(setSpy, ["p2", "org.example.Racer", "lifecycle", "not-allowed"])
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            signIn("p1", "1234")
            load("p2")
            compare(Platform.permissions.length, 0, "the refused set changed nothing")
        }
    }
}
