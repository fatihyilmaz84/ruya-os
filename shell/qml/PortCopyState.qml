pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The game page's state of a port that needs your copy (play.json requires.rom; RUY-1986, 04 §5.10): which header it
// draws, what its button is and says, its status lines, and the ROM entries of its Your copy section. Not visual. The
// match states (needs, has, several, absent) are PortCopy's, the one rule the cards read too; this adds what only the
// page knows. It is one place for the decision, never inline in the page.
//
//   copyState "" (not a port that needs a ROM: the page is the ordinary one) | "needs" | "nodrive" | "guest" |
//             "importing" | "nomatch" (the five states of a port with no copy) | "has" | "several" | "absent" | "denied" |
//             "unknown" (the library cannot tell yet: the line says what it plays, and Play is as any game's)
//   button    "import" (Import from USB: needs, nodrive, importing, nomatch) | "play" | "" (guest: no button)
//   dimmed    nodrive and importing (Import), absent (Play): the button keeps its focus, Accept says why
//
// How each is decided: the counts (PortCopy.matchState: 0, 1, 2 or more entries; absent when every match is on an absent
// drive); *denied* is has or several plus a stored Not allowed on any of the port's `rom.<sha1>` keys for the signed-in
// profile (the door answers a hash request "deny" for exactly that, services/ruya-platform roms.rs `probe`; a `roms.<system>`
// or `roms.all` denial does not deny a hash request, so none of them counts); the import states are GameData's: Import
// available (a drive), the signed-in profile's running rom-import job, and whether the profile may import at all
// (Platform.mayImport, the sheet's own rule). A failed read of the permissions is "not denied": a failure never dims Play.
//
// Reads, none per card and none per row: Platform.refreshPermissions(profile) once when the page opens, when it is
// shown again (the Privacy page above may have changed a choice) and when the port gains a match (an import); nothing
// else asks. An answer for another profile never counts (Platform keeps one list, for the last profile asked), as in
// RomKeyChoices, whose choices these are (`PermissionText.isRomEntryKey` is their one key rule).
//
// The package page before an install (InstallPackagePage, RUY-2009) uses it too, with `beforeInstall`: `item` is then made of
// Inspect's playRom* and Library.matchRom's answer. That page has no Import and the app no permission yet, so its copyState is
// the match state alone and nothing is read.
Item {
    id: s
    visible: false

    property bool beforeInstall: false

    // The port's Library item, its .play app id (the permissions are the app's) and its name (the denied line names it).
    property var item: ({})
    property string appId: ""
    property string title: ""

    readonly property string language: DeviceSettings.language

    readonly property bool port: PortCopy.isPort(item)
    readonly property string match: PortCopy.matchState(item)
    // The matches' installation ids, in Library1's order (the launcher's pick order), and the games that hold them (an entry
    // linked into another game is named by its own id; two matches of one game are one row).
    readonly property var matchIds: port ? (item.playRomMatches ?? []) : []
    readonly property var copies: {
        const out = []
        for (const id of matchIds) {
            const game = PortCopy.itemHolding(id)
            if (game.id !== undefined && !out.some(c => c.id === game.id))
                out.push(game)
        }
        return out
    }
    readonly property string romName: item?.playRomName ?? ""

    // ---- denied ----
    readonly property string profile: Profiles.activeProfile
    readonly property bool denied: !beforeInstall && (match === "has" || match === "several") && profile !== "" && appId !== ""
        && Platform.permissionsProfile === profile
        && Platform.permissions.some(p => p.appId === appId && PermissionText.isRomEntryKey(p.capability) && p.allowed === false)
    function refresh() {
        if (!beforeInstall && (match === "has" || match === "several") && profile !== "")
            Platform.refreshPermissions(profile)
    }
    onMatchChanged: refresh()

    // ---- importing ----
    // A guest never imports (Platform.mayImport is the rule; its role test only gives the binding its dependency).
    readonly property bool mayImport: Profiles.activeProfile !== "" && (Profiles.active.role ?? "") !== ""
        && Platform.mayImport(Profiles.activeProfile)
    readonly property bool drive: GameData.importAvailable
    // The signed-in profile's import that runs now (any started from here or from the ROM Manager).
    readonly property var running: GameData.jobs.find(j => j.mine === true && j.kind === "rom-import" && j.state === "running") ?? null
    // The import this page saw end "ok" while the port still needs a copy: told until the page is left. The library may
    // answer a moment after the job ends, so it counts only while `match` is still "needs".
    property string watched: ""
    property bool endedWithoutMatch: false
    readonly property bool noMatchShown: endedWithoutMatch && match === "needs"
    onRunningChanged: {
        if (running && running.id !== watched) {    // a new job (the list gives a new record at every step)
            watched = running.id
            endedWithoutMatch = false
        }
    }
    Connections {
        target: GameData
        function onJobsChanged() {
            if (s.watched === "")
                return
            const job = GameData.jobs.find(j => j.id === s.watched)
            if (job && job.state === "finished") {
                s.watched = ""
                s.endedWithoutMatch = job.status === "ok"
            }
        }
    }

    readonly property string copyState: {
        if (!port)
            return ""
        if (match === "needs" && !beforeInstall) {
            if (!mayImport)
                return "guest"
            if (running !== null)
                return "importing"
            if (!drive)
                return "nodrive"
            return noMatchShown ? "nomatch" : "needs"
        }
        return denied ? "denied" : match
    }
    readonly property string button: copyState === "" ? ""
        : copyState === "guest" ? ""
        : match === "needs" ? "import" : "play"
    readonly property bool dimmed: copyState === "nodrive" || copyState === "importing" || copyState === "absent"
    // The Your copy section lists the entries; a port with no copy has no section.
    readonly property bool sectionShown: port && match !== "needs" && match !== "unknown"

    // ---- the words (bindings: they follow the language) ----
    function sizeText(bytes) {
        return (bytes ?? 0) > 0 ? Storage.formatBytes(bytes) : ""
    }
    // The matches the game `game` (a row of Your copy) holds, in the pick order.
    function matchesOf(game) {
        return matchIds.filter(id => PortCopy.itemHolding(id).id === game.id)
    }
    // "Europe, Rev 1 · Sega Mega Drive / Genesis" and "1.0 MB": a copy's row line (which dump it is, its system) and its
    // tail (size), which the row never cuts. The dump is named by the label the package gives the row's first match in the
    // pick order (package text: the row draws it as plain text), else by the entry's region. A copy linked into another
    // game that Play prefers has none of the ROM's own keys: the port's (its requires.rom's) system stands in, and the row
    // has no size (the port's is its preferred dump's, which this copy need not be).
    function copyLine(rom) {
        const label = item?.playRomMatchLabels?.[matchesOf(rom)[0]] ?? ""
        const system = (rom.romSystemName ?? "") !== "" ? rom.romSystemName : (item?.playRomSystemName ?? "")
        return [label !== "" ? label : (rom.romRegion ?? ""), system].filter(t => t !== "").join(" · ")
    }
    function copySize(rom) {
        return sizeText(rom.romSize)
    }
    // Every match held by `game` has its files on an absent drive.
    function copyUnavailable(game) {
        const ids = matchesOf(game)
        return ids.length > 0 && ids.every(id => PortCopy.installationOf(id)?.available === false)
    }
    readonly property string romDetail: [item?.playRomSystemName ?? "", sizeText(item?.playRomSize)].filter(t => t !== "").join(" · ")
    readonly property string needsText: language === undefined ? ""
        : TextTemplate.fill(qsTr("It plays your own copy of %1 (%2). Import it from a USB drive."), romName, romDetail)
    readonly property string unknownText: language === undefined ? ""
        : TextTemplate.fill(qsTr("It plays your own copy of %1 (%2)."), romName, romDetail)
    // `name`: the game's, cut for a toast.
    function absentText(name) {
        return language === undefined ? "" : qsTr("Connect the drive with your copy of %1.").arg(name)
    }
    // The badge of a port with no copy ("" in every other state).
    readonly property string badgeText: language === undefined || match !== "needs" ? ""
        : qsTr("Needs your copy", "A game's state badge: a port that plays the player's own copy of a game, which the player has not added yet")
    readonly property string importingText: {
        if (language === undefined)
            return ""
        const label = (running?.title ?? "") !== "" ? running.title : qsTr("USB drive")
        // The service reports 0 while it does not know (GameData1.xml `percent`): only a real number is shown.
        return (running?.percent ?? 0) > 0 ? TextTemplate.fill(qsTr("Importing from %1 · %2"), label, qsTr("%1 %").arg(running.percent))
                                          : qsTr("Importing from %1").arg(label)
    }
    // The line under the badges' row: what the page's state means.
    readonly property string statusText: {
        if (language === undefined)
            return ""
        switch (copyState) {
        case "needs":
        case "nodrive":
        case "guest":
        case "nomatch": return needsText
        case "importing": return importingText
        case "unknown": return unknownText
        case "has": return qsTr("Uses your copy of %1.").arg(romName)
        case "several": return qsTr("You have %n versions it accepts. It asks which one the first time it starts.", "", matchIds.length)
        case "absent": return absentText(romName)
        case "denied": return qsTr("You didn't allow it to use your copy. Change this in Settings, Privacy, %1.").arg(title)
        }
        return ""
    }
    // A second line: why Import is not there or not lit, or that the last import brought nothing.
    readonly property string noteText: {
        if (language === undefined)
            return ""
        if (copyState === "guest")
            return qsTr("Guests can't import games. Switch to your profile to add some.")
        if (copyState === "nodrive")
            return qsTr("Plug in a USB drive first.")
        if (copyState === "nomatch")
            return qsTr("That import had no version this game accepts.")
        return ""
    }
    readonly property string noteTone: copyState === "nomatch" ? "warning" : ""
}
