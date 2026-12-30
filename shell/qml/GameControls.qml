pragma Singleton
import QtQuick
import RuyaShell

// Controls in games (RUY-465, 06 §7): the signed-in console profile's global controller profiles as
// the pages edit them, over Input's profile calls (RUY-42), for one pad at a time (RUY-545: `show`).
// The console profile has up to one global profile per slot: all controllers (""), a family
// ("family:<f>") or one pad ("device:<id>"); a pad takes its device's, else its family's, else all
// controllers' (`applyingFor`, the service's rule). A profile inherits `nintendo` for the Nintendo
// layout and `default` otherwise, and holds only what differs: its `match` (the slot), the remapped
// buttons, the stick settings.
//
// An edit changes the pad's own profile: the stored one of its device's slot, of its family's, or
// the one Applies to = All controllers saved (`allId`). When nothing else applies (no profile, a
// built-in, or an all-controllers profile the page did not put there) the first edit makes a copy
// of it for This <pad> (`deviceProfileId`, match.device), so it reaches no other pad. Applies to
// moves the pad's settings to the chosen slot under that slot's id, replacing what the slot held;
// a wider slot also empties the narrower ones of this pad (so the pad takes it).
//
// Every change is shown at once (`doc`) and saved in the background: ValidateProfile, SaveProfile,
// AssignProfile when it is not assigned to its slot yet, then the slots to empty; a slider's change
// waits 300 ms for the next step first (`change(..., true)`). One save runs at a time and the newest
// change of each pad waits behind it, in order. A refused save toasts "Could not save the change" (for another
// pad than the shown one: "... for <pad>") and `doc` goes back to what the service has (`stored`). Reset gives
// the pad the default (`resetAll`).
// Export and import go through Input.exportProfile / importProfile (Devices1.Storage). An import (RUY-595)
// replaces its pad's waiting change (dropped), starts only once a save in flight has ended, and holds that
// pad's new changes in the queue until ImportFinished (an accepted import then drops them, a refused one saves them); other pads' changes are saved meanwhile.
//
// One game's controls (RUY-2454, 06 §7.1): `show(pad, item, app)` puts the pages on the level of a Library
// item ("flatpak:<app id>", "rom:<entry id>"; "" is all games), and every change waiting or on its way keeps the
// item it is for. There:
//  - the profile that applies in this level is the one an edit changes, whatever its slot; none: a new one for
//    This <pad>, empty. Ids mean nothing ("game-" and 16 random hex digits).
//  - `below` is what applies without this level (GetEffectiveProfile of `app`, or of all games), asked once per
//    page; the profile's own values lie on top. A layout or stick value the player sets is always stored, also one
//    equal to it; a button set to what lies below is not (next).
//  - "changed" means stored here. Layout "" is the one below, no `inherits`.
//  - Applies to a wider slot saves under the id that slot has, empties the pad's narrower ones; a profile
//    of this item left in no slot is deleted after each save (`sweepNext`; a refusal is tried again with the next).
//  - Reset is ForgetItemControls: every pad's profiles of this item, after the save on its way.
//  - A button set back to what lies below (`unsetTarget`, or pressing that button) takes its mapping out. So do
//    "Same as ..." for the layout and a stick's reset take out theirs. A profile left with nothing goes, unless it
//    hides a wider one that says something (`changeTakenOut`).
// Applies to asks first (`replaceAsked`) when the slots it replaces or empties hold something else (RUY-2500).
// Also the words the pages share: button names by family (the glyphs: Glyphs.qml), the short pad name.
QtObject {
    id: games

    // The console profile whose controls these are ("" signed out).
    readonly property string owner: Profiles.activeProfile
    // The ids the pages save under, one per slot.
    readonly property string allId: "controls-all"
    function familyProfileId(family) {
        return "controls-family-" + family
    }
    // "controls-device-<the stable id, ':' as '-'>", at most 64 characters (a hash ends a long one).
    function deviceProfileId(device) {
        const s = String(device).toLowerCase().replace(/[^a-z0-9._-]/g, "-")
        const id = "controls-device-" + s
        return id.length <= 64 ? id : "controls-device-" + s.slice(0, 39) + "-" + Qt.md5(String(device)).slice(0, 8)
    }

    // The pad the pages are about: the id `show` was given, else the first connected one; null without one.
    property string padId: ""
    readonly property var pad: padFor(padId, item)
    readonly property string padKey: pad ? pad.id + "/" + pad.family : ""
    // The level: the Library item whose controls these are, "" for all games; and the app that runs it when
    // that is another one (a ROM's emulator, an app id), "" otherwise.
    property string item: ""
    property string app: ""
    // What `stored`, `doc` and `below` belong to.
    readonly property string key: JSON.stringify([padKey, item, app])
    onKeyChanged: {
        if (!moving)
            enter(false)
    }
    property bool moving: false         // `show` sets all three, then enters once
    // Only the list is wanted (`list`): no page shows a pad's profile.
    property bool listOnly: false

    // Another pad or level: its newest change on its way, if any, is what it shows until its profile is here.
    // `listing`: a fresh list follows, so what the last one says is shown and nothing is asked twice.
    function enter(listing) {
        stored = null
        doc = onItsWay()
        below = null
        belowAsked = ""
        belowFailed = false
        loadedKey = null
        summary = null
        if (owner === "" || readState === "loading" || listOnly)
            return
        if (!listing) {
            resolve()
            askBelow()
            return
        }
        summary = applyingFor(pad, item)
        if (item === "" && (summary === null || summary.builtin === true))
            resolve()               // nothing to fetch
    }
    // Whether a waiting change is of the pad and the level shown.
    function isShown(q) {
        return q.padKey === padKey && q.item === item
    }
    function onItsWay() {
        const waiting = queue.find(isShown)
        return waiting ? waiting.doc : inFlight && isShown(inFlight) ? inFlight.doc : null
    }

    // "loading" before the first answer, "ok", or "failed": the profiles, or for a game what lies below it, can't be
    // read. Nothing is edited then; the pages say so (PadControlsPage) and `refresh` asks again for what is missing.
    readonly property string loadState: item !== "" && belowFailed ? "failed" : readState
    property string readState: "loading"        // the same of ListProfiles and GetProfile
    property string listState: "loading"        // the same of ListProfiles alone: for a page that shows `profiles` only
    property bool belowFailed: false            // GetEffectiveProfile's last answer; stays until the next one
    // The `key` whose GetProfile has answered (or needed none), null before any (RUY-714). While it
    // differs from `key` the shown pad's own profile is not known, and `stored` is null only because
    // it is on its way: an edit then would start from an empty document and drop what the profile has.
    property var loadedKey: null
    // The pad a page asked for left (RUY-701): nothing is edited until the page closes, so no change lands
    // on another pad or on controls-all.
    readonly property bool padGone: padId !== "" && pad === null
    readonly property bool ready: loadState === "ok" && loadedKey === key && !padGone
                                  && (item === "" || (below !== null && !forgetting))
    // What the pad has without this level (GetEffectiveProfile's document); null for all games, and until it came.
    property var below: null
    property string belowAsked: ""      // the `key` it was asked for
    // The last ListProfiles answer (Input1's summaries).
    property var profiles: []
    // The summary of what applies to the pad, or null when nothing is assigned that fits it.
    property var summary: null
    // That profile as the service has it (an object), or null (none, or a built-in).
    property var stored: null
    // What the pages show: `stored`, or the newest change while it is on its way.
    property var doc: null

    // The save on its way: "" | "validate" | "save" | "assign" | "clear" | "delete"; for a game also "sweep"
    // (profiles in no slot go), "drop" (a new one whose assignment was refused goes) and "forget" (Reset).
    property string phase: ""
    property var inFlight: null         // { doc, tag, clears, padKey, item }
    // The changes waiting, oldest first: the newest one per pad and item ({ doc, tag, clears, padKey, item }).
    property var queue: []
    property string exportVolume: ""    // an export waits for the save before it
    property bool importing: false
    // A reset asked for while a save is in flight: the padKey it was asked on, run when the save ends.
    property string pendingReset: ""
    // The games whose reset waits for a save in flight: their items. It runs whatever is shown by then.
    property var pendingForgets: []
    readonly property bool forgetting: pendingForgets.includes(item) || (phase === "forget" && inFlight?.item === item)
    // An import that waits for the save in flight: { volumeId, fileName, targetId, targetSlot }, else null.
    property var pendingImport: null
    // The pad whose import is waiting or running (while `importing`): its changes wait in the queue until it ends.
    property string importPad: ""

    readonly property bool busy: phase !== "" || queue.length > 0
    // The pad's "Controls in games" value: the service's word for what applies to it.
    readonly property bool changed: summary !== null && summary.changed === true
    // "standard" | "nintendo"; for a game also "", the layout below.
    readonly property string layout: {
        const named = doc ? (doc.inherits ?? "") : (summary?.layout ?? "")
        return named === "nintendo" ? "nintendo" : item !== "" && named === "" ? "" : "standard"
    }
    // The match of what applies; a game's first edit goes to the pad shown.
    readonly property var appliedMatch: doc ? (doc.match ?? {})
                                        : summary ? { family: summary.match_family, device: summary.match_device }
                                        : item !== "" && pad ? { device: pad.id } : {}
    readonly property string matchFamily: appliedMatch.family ?? ""
    readonly property string matchDevice: appliedMatch.device ?? ""
    // "all" | "family" | "device"
    readonly property string appliesTo: matchDevice !== "" ? "device" : matchFamily !== "" ? "family" : "all"

    // Applies to would lose what `slots` hold; `setAppliesTo(value, true)` does it all the same.
    signal replaceAsked(string value, var slots)
    signal saved(string tag)
    signal failed(string tag)
    signal imported(string fileName)
    signal importRefused(string fileName, string status)

    onOwnerChanged: {
        profiles = []
        summary = null
        stored = null
        doc = null
        queue = []
        inFlight = null
        phase = ""
        pendingImport = null
        pendingReset = ""
        pendingForgets = []
        below = null
        belowAsked = ""
        belowFailed = false
        exportVolume = ""
        replacing = null
        importing = false       // the old owner's ImportFinished is ignored; its hold on the queue ends
        readState = "loading"
        listState = "loading"
        loadedKey = null
        if (owner !== "")
            refresh()
    }

    function refresh() {
        if (owner === "")
            return
        Input.listProfiles(owner)
        askBelow()
    }

    // The pages' entry: their pad (`id`, "" for the first connected one), the level (see `item` and `app`;
    // left out: all games) and a fresh list.
    function show(id, forItem, runBy) {
        const before = key
        const wasList = listOnly
        moving = true
        listOnly = false
        padId = String(id ?? "")
        item = String(forItem ?? "")
        app = String(runBy ?? "")
        moving = false
        if (key !== before || wasList)
            enter(true)
        refresh()
    }

    // A page is uncovered: the editor is one for the shell, and what lay over the page (pairing a controller) may
    // have taken it to another pad or level.
    function showAgain(id, forItem, runBy) {
        if (listOnly || padId !== String(id ?? "") || item !== String(forItem ?? "") || app !== String(runBy ?? ""))
            show(id, forItem, runBy)
    }

    // The entry of a page that shows values only (`profiles`): one ListProfiles, no pad's profile.
    function list() {
        listOnly = true
        enter(true)
        refresh()
    }

    // Asked once per pad and level: no save of this level changes it.
    function askBelow() {
        if (item === "" || listOnly || padGone || belowAsked === key)
            return
        belowAsked = key
        Input.getEffectiveProfile(owner, pad ? pad.id : "", app, "")
    }

    // ---- the slots (06 §7, RUY-545) ---------------------------------------------------------------
    // The slot a match names: "device:<id>", else "family:<f>", else "" (all controllers).
    function slotOf(m) {
        const device = m?.device ?? ""
        const family = m?.family ?? ""
        return device !== "" ? "device:" + device : family !== "" ? "family:" + family : ""
    }
    // Whether a summary is of a profile stored for a level (an item, "" for all games), and in force there: a
    // game's own (its scope is "game") has the same slots as those for all games.
    function isOf(r, level) {
        return level === "" ? r.scope !== "game" : r.scope === "game" && r.scope_id === level
    }
    function inForce(r, level) {
        return r.assigned === true && isOf(r, level)
    }
    // `profiles` as the save on its way leaves it (the next list says the same): the next change, which may
    // start before that list is here, asks it what is assigned and what is in no slot.
    function noteSaved(d, level) {
        const slot = slotOf(d.match)
        const old = profiles.find(r => r.id === d.id)
        const row = Object.assign({ name: d.name, builtin: false, changed: false }, old,
                                  { id: d.id, scope: level === "" ? "global" : "game", scope_id: level, slot: slot,
                                    match_family: d.match?.family ?? "", match_device: d.match?.device ?? "",
                                    assigned: old !== undefined && inForce(old, level) && old.slot === slot })
        profiles = profiles.filter(r => r.id !== d.id).concat([row])
    }
    function noteAssigned(level, slot, profileId) {
        profiles = profiles.map(r => isOf(r, level) && r.slot === slot ? Object.assign({}, r, { assigned: r.id === profileId }) : r)
    }
    function noteDeleted(profileId) {
        profiles = profiles.filter(r => r.id !== profileId)
    }
    function slotRank(slot) {
        return slot.startsWith("device:") ? 2 : slot.startsWith("family:") ? 1 : 0
    }
    // The summary of the profile that applies in a level (an item, "" for all games) to pad `p` ({ id,
    // family }, or null for no pad): its device's slot, else its family's, else all controllers', looking
    // only below `rank` (left out: at every slot); null when none.
    function applyingFor(p, level, rank) {
        const limit = rank === undefined ? 3 : rank
        const fits = s => (s.match_family === "" || (p !== null && s.match_family === p.family))
                          && (s.match_device === "" || (p !== null && s.match_device === p.id))
        const slots = []
        if (p && p.id !== "" && limit > 2)
            slots.push("device:" + p.id)
        if (p && (p.family ?? "") !== "" && limit > 1)
            slots.push("family:" + p.family)
        if (limit > 0)
            slots.push("")
        for (const slot of slots) {
            const s = profiles.find(r => inForce(r, level) && r.slot === slot && fits(r))
            if (s)
                return s
        }
        return null
    }
    // A pad's "Controls in games" value (the controller page, Settings > Controllers).
    function changedFor(p) {
        const s = applyingFor(p ?? null, "")
        return s !== null && s.changed === true
    }

    // ---- one game (06 §7.1) ------------------------------------------------------------------------
    // Whether the game shown has a profile of its own, for whichever controller (Reset has something to do).
    readonly property bool hasProfile: item !== "" && profiles.some(r => isOf(r, item))
    // The controller the player holds: the one that navigates, else the last one used, else (a keyboard) the
    // first one of player 1 or of nobody; null when there is none. Never a guest's or another player's: the
    // signed-in profile's controls for one device do not reach those.
    readonly property var padInHand: {
        const own = ControllerPads.controllers().filter(p => holderOf(p.id) === "" || holderOf(p.id) === owner)
        return own.find(p => p.id === Input.navigator) ?? own.find(p => p.id === Input.activeDevice) ?? own[0] ?? null
    }
    function holderOf(padId) {
        return String(Input.devices.find(d => d.id === padId)?.profile ?? "")
    }
    // Whether a summary of a game's or an app's profile holds a value of `part`: "layout" | "remap" | "left" |
    // "right", "" any.
    function holds(s, part) {
        switch (part) {
        case "layout": return (s?.layout ?? "") !== ""
        case "remap": return (s?.remapped ?? 0) > 0
        case "left": return s?.left_stick_changed === true
        case "right": return s?.right_stick_changed === true
        }
        return s?.changed === true
    }
    // Whether the app that runs the game (an app id, "" for none) has its own for pad `p`.
    function appHolds(p, runBy, part) {
        return runBy !== "" && holds(applyingFor(p, "flatpak:" + runBy), part)
    }
    // What pad `p` has where the game itself says nothing.
    function belowText(p, runBy, runByName, part) {
        return appHolds(p, runBy, part) ? qsTr("Same as %1", "A game's controls: as set for the app that runs it").arg(runByName)
                                        : qsTr("Same as all games")
    }
    // The value of a game's row, for pad `p`.
    function valueText(p, level, runBy, runByName) {
        return holds(applyingFor(p, level), "") ? qsTr("Changed") : belowText(p, runBy, runByName, "")
    }
    // The names, as the Controllers page shows them, of the other connected controllers that changes here don't
    // reach: another profile of the game shown applies to each than to its pad, or none, and one of the two sets
    // something. A guest's counts, by the guest's rule (no profile for one device); the pad of another player with
    // a profile has that player's controls.
    readonly property var otherPads: {
        if (item === "")
            return []
        const own = applyingFor(pad, item)
        return ControllerPads.controllers().filter(p => {
            const holder = holderOf(p.id)
            const guest = Profiles.guests.some(g => g.id === holder)
            if (p.id === pad?.id || (holder !== "" && holder !== owner && !guest))
                return false
            const other = applyingFor({ id: guest ? "" : p.id, family: p.family }, item)
            return own?.id !== other?.id && (holds(own, "") || holds(other, ""))
        }).map(p => p.name)
    }

    // What applies to the pad now; its stored profile is fetched.
    function resolve() {
        const s = applyingFor(pad, item)
        summary = s
        if (s && s.builtin !== true) {
            Input.getProfile(owner, s.id)
            return
        }
        stored = null
        if (phase === "" && queue.length === 0)
            doc = null
        loadedKey = key
        readState = "ok"
    }

    // ---- the inputs ------------------------------------------------------------------------------
    // The remappable inputs, in the list's order (06 §7; paddles when a pad reports them, none yet).
    readonly property var sources: ["south", "east", "west", "north", "l1", "r1", "left_trigger", "right_trigger",
                                    "l3", "r3", "dpad_up", "dpad_down", "dpad_left", "dpad_right", "select", "start"]
    function isAxis(input) {
        return input === "left_trigger" || input === "right_trigger"
    }

    // What an input is before the profile's own mappings: what the layout makes of it (the built-in
    // preset), and for a game what lies below, under the layout the game names (it places the face buttons only).
    function presetTarget(source) {
        if (item !== "" && !layoutPlaces(source))
            return mappedTarget((below?.mappings ?? []).find(m => m.from === source)) || source
        if (layout !== "nintendo")
            return source
        const swap = { south: "east", east: "south", west: "north", north: "west" }
        return swap[source] ?? source
    }
    // Whether the game's own layout says what lies below the source: it places the face buttons.
    function layoutPlaces(source) {
        return item !== "" && layout !== "" && ["south", "east", "west", "north"].includes(source)
    }
    function ownMapping(source) {
        return (doc?.mappings ?? []).find(m => m.from === source) ?? null
    }
    // The input a mapping gives, "none" when it switches its source off, "" when it is none or not applied.
    function mappedTarget(m) {
        if (m && (m.mode === undefined || m.mode === "press") && m.to) {
            if (m.to.type === "none")
                return "none"
            if ((m.to.type === "button" || m.to.type === "axis") && m.to.code)
                return m.to.code
        }
        return ""
    }
    // The input a source now acts as ("none" when it is off).
    function targetOf(source) {
        return mappedTarget(ownMapping(source)) || presetTarget(source)
    }
    // Differs from the layout; for a game: is stored here.
    function isChanged(source) {
        return item !== "" ? ownMapping(source) !== null : targetOf(source) !== presetTarget(source)
    }
    // What games see of the shown pad's face buttons (RUY-500, 06 §7): the pad's buttons ("south" |
    // "east", the position, printed by its family) that reach the virtual pad's south (A) and east (B)
    // after the layout and the profile's remaps, and whether the one that confirms in menus on this pad
    // (its family and Confirm choice) is not the one games see as A. Null when a button of the pair
    // does not reach A or B (remapped away), or without a pad.
    function gamesButtons() {
        if (!pad)
            return null
        let a = ""
        let b = ""
        for (const s of ["south", "east"]) {
            const t = targetOf(s)
            if (t === "south" && a === "")
                a = s
            else if (t === "east" && b === "")
                b = s
        }
        if (a === "" || b === "")
            return null
        const accept = Glyphs.acceptPosition(pad.family, String(Input.confirmButtons[pad.id] ?? "family"))
        return { a: a, b: b, family: pad.family, unlike: accept !== a }
    }
    // What the virtual pad sends for an input of the shown pad (Input1's name), after the layout and the
    // profile's remaps, in Xbox names (what games print): "A", "LB", "Left stick"; "Nothing" when it is
    // remapped away; "" when it never reaches a game (Guide) or is not an input the pad sends.
    function gameInput(input) {
        if (sources.includes(input))
            return buttonName(targetOf(input), "xbox")
        switch (input) {
        case "left_x":
        case "left_y": return qsTr("Left stick")
        case "right_x":
        case "right_y": return qsTr("Right stick")
        }
        return ""
    }
    // The note's sentence: %1 is the pad's button games see as A, %2 as B.
    function gamesNoteText(unlike) {
        return unlike ? qsTr("Games see %1 as A and %2 as B, unlike menus.") : qsTr("Games see %1 as A and %2 as B.")
    }

    readonly property int remapCount: {
        let n = 0
        for (const s of sources) {
            if (isChanged(s))
                ++n
        }
        return n
    }

    // ---- the sticks ------------------------------------------------------------------------------
    readonly property var stickDefaults: ({ inner_deadzone: 0.08, outer_deadzone: 0.02, anti_deadzone: 0,
                                            sensitivity: 1, curve: "linear", invert_x: false, invert_y: false })
    // The settings a stick ("left" | "right") has: the defaults, for a game what lies below, then the profile's
    // own. Dead zones of two levels can fill the whole way: the outer one gives way (06 §7.1).
    function stick(side) {
        const name = side + "_stick"
        const s = Object.assign({}, stickDefaults, below?.settings?.[name] ?? {}, doc?.settings?.[name] ?? {})
        s.outer_deadzone = Math.min(s.outer_deadzone, 0.99 - s.inner_deadzone)
        return s
    }
    function stickChanged(side) {
        if (item !== "")
            return Object.keys(doc?.settings?.[side + "_stick"] ?? {}).length > 0
        const s = stick(side)
        for (const k in stickDefaults) {
            if (typeof s[k] === "number" ? Math.abs(s[k] - stickDefaults[k]) > 1e-9 : s[k] !== stickDefaults[k])
                return true
        }
        return false
    }
    // 06 §7: what the game sees for a stick magnitude r (0..1) with settings s.
    function response(r, s) {
        const x = Math.max(0, Math.min(1, r))
        const span = 1 - s.inner_deadzone - s.outer_deadzone
        const rp = span <= 1e-9 ? (x > s.inner_deadzone ? 1 : 0)
                                : Math.max(0, Math.min(1, (x - s.inner_deadzone) / span))
        if (rp <= 0)
            return 0
        const c = s.curve === "precise" ? rp * rp : s.curve === "aggressive" ? Math.sqrt(rp) : rp
        return Math.max(0, Math.min(1, (s.anti_deadzone + (1 - s.anti_deadzone) * c) * s.sensitivity))
    }

    // ---- changes ---------------------------------------------------------------------------------
    // What applies to the pad as a profile to change: the newest change, else the stored one (also
    // when it arrived while another pad's save was running), else a new one without an id (the
    // layout of an assigned built-in kept).
    function current() {
        const base = doc ?? stored
        if (base)
            return JSON.parse(JSON.stringify(base))
        const d = { schema_version: 1, id: "", name: "Controls in games", scope: scopeOf(item) }
        if (summary && summary.builtin && summary.layout === "nintendo")
            d.inherits = "nintendo"
        return d
    }
    function scopeOf(level) {
        return level === "" ? { type: "global" } : { type: "game", game_id: level }
    }
    function newId() {
        let id = "game-"
        for (let i = 0; i < 16; ++i)
            id += Math.floor(Math.random() * 16).toString(16)
        return id
    }
    // A game's profile to change: the one that applies, whatever its slot, else a new one for This <pad>.
    // For all games, the pad's own profile to change: what applies when it is the pad's own (its device's slot,
    // its family's, `allId`, or anything without a pad), else a copy of it for This <pad>.
    function editable() {
        const d = current()
        if (item !== "") {
            if (d.id === "") {
                d.id = newId()
                if (pad)
                    d.match = { device: pad.id }
            }
            return d
        }
        if (!pad) {
            if (d.id === "")
                d.id = allId
            return d
        }
        if (d.id !== "" && (slotOf(d.match) !== "" || d.id === allId))
            return d
        d.id = deviceProfileId(pad.id)
        d.match = { device: pad.id }
        return d
    }

    // "standard" | "nintendo"; for a game, which stores either, also "": the layout below.
    function setLayout(value) {
        if (!ready || (item !== "" && value === layout))
            return
        const d = editable()
        if (value === "nintendo")
            d.inherits = "nintendo"
        else if (item !== "" && value === "standard")
            d.inherits = "default"
        else
            delete d.inherits
        if (item !== "" && value === "")
            changeTakenOut(d, "layout")
        else
            change(d, "layout", false)
    }

    // The layout in the pad's own device slot only (RUY-503, the pairing step): a profile of
    // all controllers or of a family is copied for this pad and never changed. False without a pad, and
    // on a game's level: pairing is about all games.
    function setOwnLayout(value) {
        if (!pad || !ready || item !== "")
            return false
        const d = current()
        if (!(d.id !== "" && slotOf(d.match) === "device:" + pad.id)) {
            d.id = deviceProfileId(pad.id)
            d.match = { device: pad.id }
        }
        if (value === "nintendo")
            d.inherits = "nintendo"
        else
            delete d.inherits
        change(d, "layout", false)
        return true
    }

    // "all" | "family:<family>" | "device:<stable id>" (Applies to's values).
    readonly property string appliesValue: appliesTo === "device" ? "device:" + matchDevice
                                           : appliesTo === "family" ? "family:" + matchFamily : "all"
    // The pad's settings go to that slot under its id (replacing what it held); a wider slot than
    // now also empties this pad's narrower ones, so the pad takes it. Another pad's own profile is
    // never rewritten. A game's profile goes under the id the slot has, else a new one, so the one it
    // had stays for the other pads (narrower) or is in no slot any more (wider; sweepNext deletes it).
    // Where that loses something a slot holds that differs from what goes there, it asks first
    // (`replaceAsked`) unless `sure`.
    function setAppliesTo(value, sure) {
        const v = String(value)
        replacing = null
        if (v === appliesValue || !ready)
            return
        const d = current()
        const had = d.id
        let slot = ""
        if (v.startsWith("family:") && v.length > 7) {
            d.id = familyProfileId(v.slice(7))
            d.match = { family: v.slice(7) }
            slot = v
        } else if (v.startsWith("device:") && v.length > 7) {
            d.id = deviceProfileId(v.slice(7))
            d.match = { device: v.slice(7) }
            slot = v
        } else {
            d.id = allId
            delete d.match
        }
        if (item !== "")
            d.id = profiles.find(r => inForce(r, item) && r.slot === slot)?.id ?? newId()
        const clears = []
        if (pad) {
            const mine = profiles.filter(r => inForce(r, item)).map(r => r.slot)
            if (doc)
                mine.push(slotOf(doc.match))
            for (const s of ["device:" + pad.id, "family:" + pad.family]) {
                if (s !== "family:" && slotRank(s) > slotRank(slot) && mine.includes(s) && !clears.includes(s))
                    clears.push(s)
            }
        }
        if (!sure) {
            const lost = profiles.filter(r => inForce(r, item) && (r.slot === slot || clears.includes(r.slot))
                                              && r.id !== had && r.changed === true)
            if (lost.length > 0) {
                replacing = { value: v, key: key, content: contentOf(d), waiting: lost.map(r => ({ id: r.id, slot: r.slot })), slots: [] }
                for (const r of lost)
                    Input.getProfile(owner, r.id)
                return
            }
        }
        change(d, "match", false, clears)
    }

    // What an Applies to waits on while the profiles it would replace are read: { value, key, content, waiting, slots }.
    property var replacing: null
    // What a profile says, apart from its id, name and slot.
    function contentOf(p) {
        const named = p.inherits ?? ""
        const mappings = (p.mappings ?? []).slice().sort((a, b) => String(a.from) < String(b.from) ? -1 : 1)
        const sorted = v => v === null || typeof v !== "object" ? v
            : Array.isArray(v) ? v.map(sorted)
            : Object.keys(v).sort().reduce((out, k) => Object.assign(out, { [k]: sorted(v[k]) }), {})
        // For all games no layout and "default" are the same; over a game's lower levels they are not.
        return JSON.stringify(sorted({ inherits: item === "" && named === "default" ? "" : named,
                                       mappings: mappings, settings: p.settings ?? {} }))
    }
    // One of those profiles is here (null: it can't be read, so it counts as different).
    function replacedFetched(profileId, p) {
        const at = replacing.waiting.findIndex(w => w.id === profileId)
        if (at < 0)
            return
        const r = replacing
        const slot = r.waiting[at].slot
        const differs = p === null || contentOf(p) !== r.content
        replacing = Object.assign({}, r, { waiting: r.waiting.filter((w, i) => i !== at),
                                           slots: differs ? r.slots.concat([slot]) : r.slots })
        if (replacing.waiting.length > 0)
            return
        const done = replacing
        replacing = null
        if (done.key !== key)
            return
        if (done.slots.length > 0)
            replaceAsked(done.value, done.slots)
        else
            setAppliesTo(done.value, true)
    }

    // The source now acts as `target`. False (and nothing saved) when it already does: pressing the
    // same button maps it to itself, which is no change. For a game only when this profile says so already:
    // what the pad has from below can be another pad's change. There, what lies below is not stored but taken
    // out (`unsetTarget`).
    function setTarget(source, target) {
        if (item !== "" && target === presetTarget(source))
            return unsetTarget(source)
        if (!ready || (item !== "" ? mappedTarget(ownMapping(source)) : targetOf(source)) === target)
            return false
        const d = editable()
        d.mappings = (d.mappings ?? []).filter(m => m.from !== source)
        if (target !== presetTarget(source))
            d.mappings.push({ from: source, to: { type: isAxis(target) ? "axis" : "button", code: target } })
        if (d.mappings.length === 0)
            delete d.mappings
        change(d, "remap:" + source, false)
        return true
    }

    // Takes a game's own mapping of `source` out: it acts as below again. False when the game stores none. A
    // profile left with nothing goes too, but one that hides a wider one with something in it stays.
    function unsetTarget(source) {
        if (!ready || item === "" || ownMapping(source) === null)
            return false
        const d = editable()
        d.mappings = d.mappings.filter(m => m.from !== source)
        if (d.mappings.length === 0)
            delete d.mappings
        changeTakenOut(d, "remap:" + source)
        return true
    }

    // Saves a game's profile that a value was taken out of. One left with nothing is deleted, but not where it hides
    // a wider one with something in it.
    function changeTakenOut(d, tag) {
        const empty = d.mappings === undefined && d.settings === undefined && d.inherits === undefined
        const wider = empty ? applyingFor(pad, item, slotRank(slotOf(d.match))) : null
        change(d, tag, false, [], empty && !holds(wider, ""))
    }

    function setStick(side, key, value, debounce) {
        if (!ready)
            return
        const d = editable()
        const name = side + "_stick"
        const settings = d.settings ?? {}
        const s = settings[name] ?? {}
        const same = item !== "" ? false : typeof value === "number" ? Math.abs(value - stickDefaults[key]) < 1e-9 : value === stickDefaults[key]
        if (same)
            delete s[key]
        else
            s[key] = value
        if (Object.keys(s).length > 0)
            settings[name] = s
        else
            delete settings[name]
        if (Object.keys(settings).length > 0)
            d.settings = settings
        else
            delete d.settings
        change(d, "stick:" + side + ":" + key, debounce)
    }

    function resetStick(side) {
        if (!ready)
            return
        if (item !== "" && !stickChanged(side)) {
            saved("resetStick:" + side)     // nothing of it is stored here
            return
        }
        const d = editable()
        if (d.settings) {
            delete d.settings[side + "_stick"]
            if (Object.keys(d.settings).length === 0)
                delete d.settings
        }
        if (item !== "")
            changeTakenOut(d, "resetStick:" + side)
        else
            change(d, "resetStick:" + side, false)
    }

    // `clears`: the slots to empty once `d` is saved and assigned (Applies to). `remove`: `d` says nothing any
    // more, so its profile is deleted and not saved.
    function change(d, tag, debounce, clears, remove) {
        doc = d
        // It replaces this pad's waiting change; another pad's waits on (RUY-545 round 2). The slots that one
        // was to empty are still to be emptied, unless this one is as narrow.
        const rank = slotRank(slotOf(d.match))
        const waiting = (queue.find(isShown)?.clears ?? []).filter(s => slotRank(s) > rank && !(clears ?? []).includes(s))
        queue = queue.filter(q => !isShown(q)).concat([{ doc: d, tag: tag, clears: (clears ?? []).concat(waiting),
                                                         padKey: padKey, item: item, remove: remove === true }])
        if (debounce) {
            debounceTimer.restart()
        } else {
            debounceTimer.stop()
            flush()
        }
    }

    property Timer debounceTimer: Timer {
        interval: 300           // a held slider saves once it rests (not a Theme duration)
        onTriggered: games.flush()
    }

    function flush() {
        if (phase !== "" || owner === "")
            return
        // The pad being imported into waits for ImportFinished (RUY-595).
        const at = queue.findIndex(q => !(importing && q.item === "" && q.padKey === importPad))
        if (at < 0)
            return
        inFlight = queue[at]
        queue = queue.filter((q, i) => i !== at)
        if (inFlight.remove) {
            phase = "delete"
            Input.deleteProfile(owner, inFlight.doc.id)
            return
        }
        phase = "validate"
        Input.validateProfile(JSON.stringify(inFlight.doc))
    }

    function done() {
        const tag = inFlight ? inFlight.tag : ""
        phase = ""
        inFlight = null
        saved(tag)
        refresh()
        runPendingForget()
        if (pendingImport !== null) {
            pendingReset = ""       // the import replaces the pad's controls anyway
            startImport()
        } else {
            runPendingReset()
            if (queue.length > 0)
                flush()
            else if (phase === "" && exportVolume !== "")
                startExport()
        }
    }

    // The reset that waited for the save that just ended (resetAll). resetAll works on the pad the page
    // shows, so one asked on another pad (the page moved on meanwhile) is not run on the wrong one: it
    // says so, naming that pad, like a refused save.
    function runPendingReset() {
        const asked = pendingReset
        pendingReset = ""
        if (asked === "")
            return
        if (asked === padKey && item === "")
            resetAll()
        else
            showRefusedToast(asked, "")
    }

    // "Could not save the change", or "Not saved for <pad>" when the pad is not the shown one (RUY-586, RUY-1712);
    // for a full store what helps (`refusedReason`), for a profile that is too big why.
    function showRefusedToast(forPadKey, status) {
        if (status === "full") {
            Notifications.show(qsTr("No room for more controls"), "error", "", "", refusedReason(status))
            return
        }
        const detail = status === "too-large" ? qsTr("These controls have become too big to save.") : NamedToasts.tryAgain
        const id = String(forPadKey).split("/")[0]
        const other = forPadKey !== padKey ? ControllerPads.controllers().find(p => p.id === id) : null
        if (other)
            Notifications.showNamed(NamedToasts.notSavedFor, shortName(other.nameBase, other.nameTail), "error", "", "", detail)
        else
            Notifications.show(qsTr("Could not save the change"), "error", "", "", detail)
    }

    // After the save and the assignment: the next slot to empty, else done.
    function clearNext() {
        const clears = inFlight ? inFlight.clears : []
        if (clears.length === 0) {
            sweepNext([])
            return
        }
        inFlight = Object.assign({}, inFlight, { clears: clears.slice(1) })
        phase = "clear"
        Input.assignProfile(owner, scopeArg(inFlight.item), clears[0], "")
    }
    // AssignProfile's scope for a level.
    function scopeArg(level) {
        return level === "" ? "global" : level
    }

    // A game's profiles in no slot go: 256 fit, and their ids say nothing. All games' keep theirs. A
    // refusal is no failure of the change: the profile is there for the next one's sweep. `tried`: this one's. A
    // waiting change of a profile that goes here stores it again whole.
    function sweepNext(tried) {
        const level = inFlight.item
        const spare = level === "" ? undefined
            : profiles.find(r => isOf(r, level) && r.assigned !== true && !tried.includes(r.id))
        if (!spare) {
            done()
            return
        }
        inFlight = Object.assign({}, inFlight, { tried: tried.concat([spare.id]) })
        phase = "sweep"
        Input.deleteProfile(owner, spare.id)
    }

    function fail(status) {
        const tag = inFlight ? inFlight.tag : ""
        const failedPad = inFlight ? inFlight.padKey : padKey
        const failedItem = inFlight ? inFlight.item : item
        phase = ""
        inFlight = null
        // Only this pad's waiting change goes with the refusal; another pad's or item's is saved next.
        queue = queue.filter(q => q.padKey !== failedPad || q.item !== failedItem)
        if (queue.length === 0)
            debounceTimer.stop()
        if (!queue.some(isShown))
            doc = stored        // every row shows what the service has again
        if (exportVolume !== "") {
            exportVolume = ""
            Notifications.show(qsTr("Could not save to the USB drive"), "error", "", "", qsTr("Try again."))
        } else {
            showRefusedToast(failedPad, status)
        }
        failed(tag)
        refresh()
        runPendingForget()
        if (pendingImport !== null) {
            pendingReset = ""
            startImport()
        } else {
            runPendingReset()
            if (queue.length > 0)
                flush()
        }
    }

    // Everything back to the default for the pad (and the pads of its slot): its own stored
    // profile goes (and its assignment with it) when nothing changed would apply in its place;
    // otherwise its own profile is saved with nothing in it (a copy for This <pad> when what applies
    // is not its own), so no other slot's pads are touched. A game: `forget`.
    function resetAll() {
        if (!ready)
            return
        if (item !== "") {
            forget(item)
            return
        }
        queue = queue.filter(q => q.padKey !== padKey || q.item !== "")
        if (queue.length === 0)
            debounceTimer.stop()
        if (phase !== "") {
            pendingReset = padKey       // runs when the save ends (done or fail)
            return
        }
        const d = editable()
        const own = stored !== null && d.id === stored.id
        const wider = applyingFor(pad, "", slotRank(slotOf(d.match)))
        if (own && !(wider && wider.changed === true)) {
            inFlight = { doc: null, tag: "reset", clears: [], padKey: padKey, item: "" }
            phase = "delete"
            doc = null
            Input.deleteProfile(owner, stored.id)
            return
        }
        if (!own && !changed) {
            doc = null
            saved("reset")
            return
        }
        const empty = { schema_version: 1, id: d.id, name: d.name, scope: { type: "global" } }
        if (d.match)
            empty.match = d.match
        change(empty, "reset", false)
    }

    // Every profile of a game goes, whatever its pad or slot, and every change of it that waits; a save
    // on its way ends first, or it would come back.
    function forget(level) {
        queue = queue.filter(q => q.item !== level)
        if (queue.length === 0)
            debounceTimer.stop()
        if (phase !== "") {
            pendingForgets = pendingForgets.filter(l => l !== level).concat([level])
            return
        }
        inFlight = { doc: null, tag: "reset", clears: [], padKey: padKey, item: level }
        phase = "forget"
        Input.forgetItemControls(owner, level)
    }
    function runPendingForget() {
        if (pendingForgets.length === 0)
            return
        const level = pendingForgets[0]
        pendingForgets = pendingForgets.slice(1)
        forget(level)
    }

    // ---- export and import -----------------------------------------------------------------------
    // The profile goes to the volume as one file; one that is not stored yet is saved first. For all games
    // only: a game's are RUY-688.
    function exportTo(volumeId) {
        if (!ready || item !== "")
            return
        exportVolume = volumeId
        if (!stored && phase === "" && queue.length === 0) {
            change(editable(), "export", false)
            return
        }
        if (phase === "" && queue.length === 0)
            startExport()
    }
    function startExport() {
        const volume = exportVolume
        exportVolume = ""
        Input.exportProfile(owner, stored ? stored.id : editable().id, volume)
    }

    function importFrom(volumeId, fileName) {
        if (importing || !ready || item !== "")
            return
        importing = true
        // Into the slot this page edits (RUY-572): the pad's own profile, else a copy for This <pad>.
        const target = pad ? editable() : { id: allId }
        // The import replaces this pad's waiting change; a save in flight ends first (RUY-595).
        importPad = padKey
        queue = queue.filter(q => q.padKey !== padKey || q.item !== "")
        if (queue.length === 0)
            debounceTimer.stop()
        pendingImport = { volumeId: volumeId, fileName: fileName, targetId: target.id, targetSlot: slotOf(target.match) }
        if (phase === "")
            startImport()
    }
    function startImport() {
        const p = pendingImport
        pendingImport = null
        Input.importProfile(owner, p.volumeId, p.fileName, p.targetId, p.targetSlot)
    }

    // ---- the answers -----------------------------------------------------------------------------
    property Connections replies: Connections {
        target: Input
        function onProfilesListed(profile, status, profiles) {
            if (profile !== games.owner)
                return
            games.listState = status === "ok" ? "ok" : "failed"
            if (status !== "ok") {
                games.readState = "failed"
                return
            }
            games.profiles = profiles
            if (games.listOnly)
                games.readState = "ok"
            else
                games.resolve()
        }
        // What lies below a game: only the answer for the pad and the app shown.
        function onEffectiveProfileFetched(profile, deviceId, appId, item, status, json, chain) {
            if (profile !== games.owner || item !== "" || games.belowAsked !== games.key
                    || appId !== games.app || deviceId !== (games.pad ? games.pad.id : ""))
                return
            try {
                games.below = status === "ok" ? JSON.parse(json) : null
            } catch (e) {
                games.below = null
            }
            games.belowFailed = games.below === null
            if (games.belowFailed)
                games.belowAsked = ""       // `refresh` asks again
        }
        function onProfileFetched(profile, profileId, status, json) {
            if (profile === games.owner && games.replacing !== null) {
                let other = null
                try {
                    other = status === "ok" ? JSON.parse(json) : null
                } catch (e) {
                    other = null
                }
                games.replacedFetched(profileId, other)
            }
            if (profile !== games.owner || !games.summary || profileId !== games.summary.id)
                return
            if (status !== "ok") {
                games.readState = "failed"
                return
            }
            let parsed = null
            try {
                parsed = JSON.parse(json)
            } catch (e) {
                games.readState = "failed"
                return
            }
            games.stored = parsed
            // Shown unless a change of this pad is on its way (`doc` is null after a pad switch,
            // so another pad's save running does not hide this pad's profile).
            if ((games.phase === "" && games.queue.length === 0) || games.doc === null)
                games.doc = parsed
            games.loadedKey = games.key
            games.readState = "ok"
        }
        function onProfileValidated(status, errors) {
            if (games.phase !== "validate")
                return
            if (status !== "ok") {
                games.fail(status)
                return
            }
            games.phase = "save"
            Input.saveProfile(games.owner, JSON.stringify(games.inFlight.doc))
        }
        function onProfileSaved(profile, status, profileId, errors) {
            if (games.phase !== "save" || profile !== games.owner)
                return
            if (status !== "ok") {
                games.fail(status)
                return
            }
            const d = games.inFlight.doc
            const level = games.inFlight.item
            if (games.isShown(games.inFlight))
                games.stored = d
            const slot = games.slotOf(d.match)
            games.noteSaved(d, level)
            if (games.profiles.some(p => p.id === profileId && games.inForce(p, level) && p.slot === slot)) {
                games.clearNext()
                return
            }
            games.phase = "assign"
            Input.assignProfile(games.owner, games.scopeArg(level), slot, profileId)
        }
        function onProfileAssigned(profile, scope, scopeId, profileId, status) {
            if ((games.phase !== "assign" && games.phase !== "clear") || profile !== games.owner)
                return
            if (status === "ok") {
                games.noteAssigned(games.inFlight.item, scopeId, profileId)
                games.clearNext()
                return
            }
            // What was saved does not apply to the pad: nothing is edited until what does is read again.
            if (games.isShown(games.inFlight)) {
                games.stored = null
                games.loadedKey = null
            }
            // A game's new profile that got no slot goes again.
            if (games.phase === "assign" && games.inFlight.item !== "") {
                games.inFlight = Object.assign({}, games.inFlight, { refused: status })
                games.phase = "drop"
                Input.deleteProfile(games.owner, games.inFlight.doc.id)
                return
            }
            games.fail(status)
        }
        function onProfileDeleted(profile, profileId, status) {
            if (!["delete", "sweep", "drop"].includes(games.phase) || profile !== games.owner)
                return
            if (status === "ok" || status === "unknown-profile")
                games.noteDeleted(profileId)
            if (games.phase === "sweep") {
                games.sweepNext(games.inFlight.tried)
                return
            }
            if (games.phase === "drop") {
                games.fail(games.inFlight.refused)
                return
            }
            // A profile that was never stored is gone too.
            if (status !== "ok" && !(games.inFlight.remove && status === "unknown-profile")) {
                games.fail(status)
                return
            }
            games.stored = null
            if (games.isShown(games.inFlight) && !games.queue.some(games.isShown))
                games.doc = null
            games.clearNext()
        }
        function onItemControlsForgotten(profile, item, status) {
            if (games.phase !== "forget" || profile !== games.owner || item !== games.inFlight.item)
                return
            // "failed" can have left a part: the list that follows says what.
            if (games.item === item) {
                games.stored = null
                games.doc = null
                games.summary = null
                if (status !== "ok")
                    games.loadedKey = null
            }
            if (status !== "ok") {
                games.fail(status)
                return
            }
            games.profiles = games.profiles.filter(r => !games.isOf(r, item))
            games.done()
        }
        function onProfilesChanged(profile) {
            if (profile === games.owner && games.phase === "")
                games.refresh()
        }
        function onServiceOwnedChanged() {
            if (Input.serviceOwned)
                games.refresh()
        }
        function onExportFinished(profile, profileId, volumeId, status, fileName) {
            if (profile !== games.owner)
                return
            if (status === "ok")
                Notifications.show(qsTr("Saved to the USB drive"), "success", "", "usb", fileName)
            else
                Notifications.show(qsTr("Could not save to the USB drive"), "error", "", "", qsTr("Try again."))
        }
        function onImportFinished(profile, volumeId, fileName, status, profileId, errors) {
            if (profile !== games.owner)
                return
            // An accepted import replaces the pad's controls: what was edited meanwhile was built on the
            // document from before it and is dropped; after a refusal it is saved as usual.
            if (status === "ok") {
                games.queue = games.queue.filter(q => q.padKey !== games.importPad || q.item !== "")
                if (games.queue.length === 0)
                    games.debounceTimer.stop()
            }
            games.importing = false
            games.flush()
            if (games.phase === "" && games.queue.length === 0 && games.exportVolume !== "")
                games.startExport()     // an export that waited for the import
            if (status === "ok") {
                Notifications.show(qsTr("Controls imported"), "success", "", "", fileName)
                games.refresh()
                games.imported(fileName)
                return
            }
            Notifications.show(status === "full" ? qsTr("No room for more controls") : qsTr("That file can't be used"), "error", "", "",
                               games.refusedReason(status))
            games.importRefused(fileName, status)
        }
    }

    // Why the service refused a file, or what helps against a full store, in words (never a path or a field: those are in the journal).
    function refusedReason(status) {
        switch (status) {
        case "full": return qsTr("Reset the controls of a game you no longer play, then try again.")
        case "too-large": return qsTr("It is too big for a controls file.")
        case "invalid":
        case "not-text":
        case "not-allowed":
        case "unknown-profile": return qsTr("It isn't a RuyaOS controls file.")
        }
        return qsTr("Try again.")
    }

    // ---- words -----------------------------------------------------------------------------------
    // Whose controls the pages show, said while a guest or another player navigates them (RUY-2500): their own
    // pad and controls are not these. "" while player 1 does.
    readonly property string whoseLine: {
        const holder = Input.navigator === "" ? "" : holderOf(Input.navigator)
        return holder === "" || holder === owner ? ""
            : qsTr("These are %1's controls. Yours don't change here.").arg(ControllerPads.playerName(owner))
    }
    // The pad the pages are about: the one asked for (exactly: null once it is gone), "" the first connected
    // one (null without one); on a game's level (`level`) "" is none: the first one can be a guest's.
    function padFor(id, level) {
        const list = ControllerPads.controllers()
        return id === "" ? ((level ?? "") === "" ? list[0] ?? null : null) : list.find(p => p.id === id) ?? null
    }
    // "DualSense 2": the pad's name without " Wireless Controller", the name at most 30 characters with its
    // number (`tail`, " 2" or "") kept whole after it (RUY-743).
    function shortName(name, tail) {
        const t = String(tail ?? "")
        const s = String(name ?? "").replace(/\s+Wireless Controller$/i, "")
        return Notifications.namedWithTail(s !== "" ? s : String(name ?? ""), t, 30)
    }
    // "PlayStation controllers" for Applies to; "" for a pad without a family.
    function familyControllers(family) {
        switch (family) {
        case "playstation": return qsTr("PlayStation controllers")
        case "xbox": return qsTr("Xbox controllers")
        case "nintendo": return qsTr("Nintendo controllers")
        }
        return ""
    }
    // The button's name as the family prints it (face buttons: the glyph table's labels, RUY-41).
    // Its glyph is ButtonGlyph { position: input; family }.
    function buttonName(input, family) {
        const ps = family === "playstation"
        const nin = family === "nintendo"
        switch (input) {
        case "none": return qsTr("Nothing")
        case "south":
        case "east":
        case "west":
        case "north": return Glyphs.labelForPosition(input, family)
        case "l1": return ps ? "L1" : nin ? "L" : "LB"
        case "r1": return ps ? "R1" : nin ? "R" : "RB"
        case "left_trigger": return ps ? "L2" : nin ? "ZL" : "LT"
        case "right_trigger": return ps ? "R2" : nin ? "ZR" : "RT"
        case "l3": return ps ? "L3" : qsTr("Left stick click")
        case "r3": return ps ? "R3" : qsTr("Right stick click")
        case "dpad_up": return qsTr("D-pad up")
        case "dpad_down": return qsTr("D-pad down")
        case "dpad_left": return qsTr("D-pad left")
        case "dpad_right": return qsTr("D-pad right")
        case "select": return ps ? qsTr("Create") : nin ? qsTr("Minus") : qsTr("View")
        case "start": return ps ? qsTr("Options") : nin ? qsTr("Plus") : qsTr("Menu")
        }
        return input
    }
}
