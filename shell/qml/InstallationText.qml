pragma Singleton
import QtQuick
import RuyaShell

// The words of a game's installations (RUY-137, Library1 "Installation record"): which source installed it,
// its row in the Options menu's installation list, and the game page's line when a game has several. The
// Shell's game rows, the Home hero's meta line (playName) and the game page read them here.
//
// Every function reads `language`, so a binding that calls one is evaluated again when the UI language changes.
QtObject {
    readonly property string language: DeviceSettings.language

    // A source's name: a product name, the same in every language; the ROM collection is named after the app
    // that manages it (RUY-144), and that name is translated.
    function sourceName(source) {
        if (language === undefined)
            return ""
        switch (source) {
        case "steam": return "Steam"
        case "flatpak": return "Flatpak"
        case "rom": return qsTr("ROM Manager", "A game's source: the console's ROM collection")
        }
        return source ?? ""
    }

    // A ROM game's line (RUY-144, 04 §5.6): its system and, for a set, its disc count ("PlayStation · 2 discs").
    // "" for any other item.
    function romLine(item) {
        if (language === undefined || item?.source !== "rom")
            return ""
        const system = item.romSystemName ?? ""
        const discs = item.romDiscs ?? 1
        if (discs < 2)
            return system
        return qsTr("%1 · %n discs", "A ROM game: its system, then how many discs the set is", discs).arg(system)
    }

    // Why a ROM game cannot start now (RUY-144): its drive is absent, else Play is the ROM Manager's until Play with
    // exists (RUY-453, RUY-838). "" for any other item.
    function romPlayReason(item) {
        if (language === undefined || item?.source !== "rom")
            return ""
        // One toast line: short enough for its width in Turkish too (04 §6).
        return unavailable(item) ? qsTr("Connect this game's drive.") : qsTr("Open ROM Manager to play.")
    }

    // The installation Play uses has its files missing (a ROM set with a member on an absent drive).
    function unavailable(item) {
        const preferred = preferredOf(item?.installations)
        return preferred !== undefined && preferred.available === false
    }

    // An installation's name: a .play app says .play (it is a Flatpak underneath).
    function name(installation) {
        if (!installation)
            return ""
        return installation.play === true ? ".play" : sourceName(installation.source)
    }

    // What a game's meta line calls it (the Home hero): the installation Play uses when it has several, the
    // game page's word; else its source's name.
    function playName(game) {
        const list = game?.installations ?? []
        return list.length > 1 ? name(preferredOf(list)) : sourceName(game?.source ?? "")
    }

    // Its row: the name and, when known, the version (else the runner a .play app would start with).
    function label(installation) {
        const detail = (installation.version ?? "") !== "" ? installation.version : (installation.runner ?? "")
        return detail !== "" ? qsTr("%1 · %2", "An installation: its source, then its version or runner").arg(name(installation)).arg(detail)
                             : name(installation)
    }

    // The installation Play uses (the preferred one), or undefined.
    function preferredOf(installations) {
        return (installations ?? []).find(i => i.preferred === true)
    }

    // The game page's line for a game with two or more installations.
    function playUses(installations) {
        if (language === undefined)
            return ""
        const list = installations ?? []
        return qsTr("%n installations, Play uses %1", "The game page: a game installed more than once", list.length).arg(name(preferredOf(list)))
    }
}
