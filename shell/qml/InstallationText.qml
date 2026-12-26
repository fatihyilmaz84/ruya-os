pragma Singleton
import QtQuick
import RuyaShell

// The words of a game's installations (RUY-137, Library1 "Installation record"): which source installed it,
// its row in the Options menu's installation list, and the game page's line when a game has several. The
// Shell's game rows and the game page read them here.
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

    // Why a ROM game's files cannot start now (RUY-144): its drive is absent, or no longer has them (RUY-2330). "" when they
    // can, and for any other item. (Which app plays it is Play with's: PlayWithState.statusLine, RUY-1702.)
    function romPlayReason(item) {
        if (language === undefined || item?.source !== "rom" || !unavailable(item))
            return ""
        const drive = driveOf(item)
        return drive === "" ? qsTr("Connect this game's drive.")
             : goneFrom(item) ? qsTr("This game is no longer on %1.", "%1 is a drive that is connected").arg(drive)
             : qsTr("Connect %1 to play this game.", "%1 is a drive").arg(drive)
    }

    // The installation Play uses has its files missing (its drive is absent).
    function unavailable(item) {
        const preferred = preferredOf(item?.installations)
        return preferred !== undefined && !isHere(preferred)
    }

    // Whether an installation's files are there: Library1's word, and before that comes the pull of its drive.
    function isHere(installation) {
        return installation.available !== false && !((installation.location ?? "") !== "" && GameDrives.left(installation.location))
    }

    // ---- the drive a ROM game is on (04 §5.18) ----
    // The location of the installation Play uses when that is on a drive, else undefined; connected or not.
    function driveRecord(item) {
        return recordOf(preferredOf(item?.installations))
    }
    function recordOf(installation) {
        const location = installation?.location ?? ""
        return location === "" || location === "internal" ? undefined : GameDrives.record(location)
    }
    // Its name in a sentence; "" for a game on the console, and while the drive is not known.
    function driveOf(item) {
        const drive = driveRecord(item)
        return language === undefined || drive === undefined ? "" : GameDrives.nameOf(drive.id)
    }
    // The drive is connected and the game's folder is gone from it. Not said of a drive that has just come back.
    function goneFrom(item) {
        return isGone(preferredOf(item?.installations))
    }
    function isGone(installation) {
        const drive = recordOf(installation)
        return drive !== undefined && drive.present && !GameDrives.locationsFailed && !GameDrives.left(drive.id)
               && !GameDrives.settling(drive.id) && !isHere(installation)
    }
    // The name of the drive to connect for an installation, "" when that is not what it misses or the drive is not known.
    function awayDrive(installation) {
        const drive = recordOf(installation)
        return language === undefined || drive === undefined || isHere(installation) || isGone(installation) ? "" : GameDrives.nameOf(drive.id)
    }
    // A card's second line while the game's drive is away: "On SANDISK".
    function awayLine(item) {
        const drive = awayDrive(preferredOf(item?.installations))
        return drive === "" ? "" : qsTr("On %1", "A card's second line: the drive the game is on, which is not connected").arg(drive)
    }
    // The end of that line which must not be cut: the size of one of two drives of one name.
    function awayTail(item) {
        const drive = driveRecord(item)
        return drive === undefined ? "" : GameDrives.sizeTailOf(drive.id)
    }

    // The ROM entry Play of `item` starts ("rom:<entry-id>": its preferred installation), "" for any other game: the one
    // rule for "Play goes through Play with" (RUY-1703). `romId`: an item or installation id that is one, else "".
    function romOf(item) {
        return romId(preferredOf(item?.installations)?.id ?? item?.id ?? "")
    }
    function romId(id) {
        return id.startsWith("rom:") ? id : ""
    }

    // An installation's name: a .play app says .play (it is a Flatpak underneath).
    function name(installation) {
        if (!installation)
            return ""
        return installation.play === true ? ".play" : sourceName(installation.source)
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
