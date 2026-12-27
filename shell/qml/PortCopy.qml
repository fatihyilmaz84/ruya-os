pragma Singleton
import QtQuick
import RuyaShell

// A .play port that plays the player's own copy of a game (play.json requires.rom, ADR-039; RUY-1986, 04 §5.10): which of
// the match states the port is in, decided here once for every surface, and why Play cannot start (`playBlockedReason`).
// The card's pill, the card's Accept, Home's hero, the Options menu and the game page (PortCopyState adds what only the
// page knows) all read this one rule, so the Library cannot show "Copy needed" on a card and a Play button on its page.
//
// The data is Library1's (RUY-1985): a port item's `playRomSystem` (present only for a port that requires a ROM) and `playRomMatches` (the ids of the ROM items its
// requires.rom names, in the launcher's pick order; installation ids, as ListItems serves them: an entry the player linked
// into another game is still named by its own id, RUY-137); a match's own installation says whether its drive is there. The
// functions read `Library.items`, so a binding that calls one follows the library (an import brought a match, a drive
// came or went); an item that does not declare requires.rom (every other game, a Library without the keys) is "" and
// is drawn as the ordinary game it is: a failure to read never dims Play (ADR-048 A22).
QtObject {
    readonly property string language: DeviceSettings.language

    // The Library item of `id`, read through `Library.items` (a binding on it follows the library; `Library.item` does not).
    function itemOf(id) {
        return Library.items.find(i => i.id === id) ?? ({})
    }

    // The game that holds the installation `id` (a match or a port as Library1 names it): the item of that id, or the game the
    // installation was linked into (RUY-137); {} when the library does not list it.
    function itemHolding(id) {
        return Library.items.find(i => i.id === id) ?? Library.items.find(i => (i.installations ?? []).some(n => n.id === id)) ?? ({})
    }

    // The installation record `id` (its `available` says whether its files are there), or undefined.
    function installationOf(id) {
        for (const item of Library.items) {
            const found = (item.installations ?? []).find(n => n.id === id)
            if (found)
                return found
        }
        return undefined
    }

    // The library has the copy `id`, and its files are not there now.
    function copyAway(id) {
        const copy = installationOf(id)
        return copy !== undefined && !InstallationText.isHere(copy)
    }

    function isPort(item) {
        return item?.play === true && item.playRomSystem !== undefined     // Library1 serves play_rom_* for requires.rom only
    }

    // "" (not a port that needs a ROM) | "unknown" (no playRomMatches: the library has not read the collection yet, so nothing
    // is said about a copy and Play is as any game's) | "needs" (no match) | "has" (one) | "several" (two or more) | "absent"
    // (every match has files on an absent drive, so Play cannot start).
    function matchState(item) {
        if (!isPort(item))
            return ""
        const matches = item.playRomMatches
        if (matches === undefined)
            return "unknown"
        if (matches.length === 0)
            return "needs"
        if (matches.every(id => copyAway(id)))
            return "absent"
        return matches.length === 1 ? "has" : "several"
    }

    // The ports' states by item id, one pass per change of the library (a grid of 40 cards asks 40 times: a map lookup each).
    readonly property var matchStates: {
        const out = ({})
        for (const item of Library.items) {
            const state = matchState(item)
            if (state !== "")
                out[item.id] = state
        }
        return out
    }

    // The app of `port` is a .play port made for the ROM entry `romId` (Library1 names it among the port's matches), not an
    // emulator that happens to play it.
    function playsRom(port, romId) {
        return (port?.playRomMatches ?? []).includes(romId)
    }

    // The card's pill: no copy yet (Copy needed), or every copy on an absent drive (Unavailable, as a ROM's card).
    function needsCopy(id) {
        return matchStates[id] === "needs"
    }
    function copyAbsent(id) {
        return matchStates[id] === "absent"
    }

    // What the player does about a port whose copies are all on an absent drive: the game page's status line, and the toast
    // wherever its dimmed Play is accepted. `forToast`: the game's name is capped there (04 §6), so what to do is never cut.
    function absentText(item, forToast) {
        if (language === undefined)
            return ""
        const name = forToast ? Notifications.named(item?.playRomName ?? "") : item?.playRomName ?? ""
        // Of copies on several drives the first one that Play would take.
        const drive = (item?.playRomMatches ?? []).map(id => InstallationText.awayDrive(installationOf(id))).find(d => d !== "") ?? ""
        return drive === "" ? qsTr("Connect the drive with your copy of %1.").replace("%1", () => name)
             : TextTemplate.fill(qsTr("Connect %1, the drive with your copy of %2.", "%1 is a drive, %2 a game"), drive, name)
    }
    // Why Play of `item` cannot start now, for a surface that knows only the Library's record: its files, or the copy it
    // plays, are on an absent drive; "" when nothing the Library knows stops it. Home's hero dims Play with it and
    // says it, and so does every Accept on the item (Shell.acceptItem, `forToast`). Which app plays a ROM is PlayWithState's (it asks Library1).
    function playBlockedReason(item, forToast) {
        return matchState(item) === "absent" ? absentText(item, forToast) : InstallationText.romPlayReason(item)
    }

    // Play (or Open) is offered for the item on Home and in its Options menu, and Accept on its card takes it: Session1 can
    // start its app, or it is a ROM (its app is Play with's), and it is not waiting for its copy. A *needs* port opens its
    // page instead (the page's Import is the verb), as a Steam game does (Shell.acceptItem).
    function canPlay(id) {
        return (Library.sessionAppId(id) !== "" || InstallationText.romOf(itemOf(id)) !== "") && !needsCopy(id)
    }
}
