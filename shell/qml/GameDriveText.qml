pragma Singleton
import QtQuick
import RuyaShell

// The words about games on a drive (04 §5.18, `docs/design/rom-drives/README.md` "Copy"): one sentence for every code of
// GameData1's LocationDrives, AddLocation, RemoveLocation and JobProblems (of a check) and for how a check ended. The one
// mapping: the Storage pane, GameDriveCard, the toasts and the result sheet read it, and never show a code themselves.
QtObject {
    // A drive's name in a sentence of its own: plain text from outside, capped; a drive without a label has a stand-in.
    function driveName(label) {
        return (label ?? "") === "" ? qsTr("USB drive") : Notifications.named(label)
    }

    // "214 games · 18.4 GB", of a ListLocations record.
    function holds(location) {
        const n = gamesOn(location)
        return n === 0 ? qsTr("None yet", "No games are on this drive yet") : [qsTr("%n game(s)", "", n), Storage.formatBytes(location.bytes ?? 0)].join(" · ")
    }
    // The games of a location, those that still need a system too (`bytes` holds both); -1 for no record.
    function gamesOn(location) {
        return location ? (location.entries ?? 0) + (location.needs_system ?? 0) : -1
    }

    // Why a drive can't be used, the note of its menu: a LocationDrives `state`, or "failed" for a call that failed.
    function cannotUse(state) {
        switch (state) {
        case "unsupported": return qsTr("Can't be used for games: its format is not supported. Formatting it as exFAT on a computer erases it.")
        case "read-only": return qsTr("Can't be used for games: it is read-only. Turn off its lock switch, then plug it in again.")
        case "twin": return qsTr("This is a copy of a drive you already use for games. Unplug one of the two.")
        case "failed": return qsTr("Games can't be set up on drives right now.")
        }
        return ""
    }

    // AddLocation's refusal: { text, retry } (`retry`: asking again can help).
    function addRefusal(status) {
        const say = (text, retry) => ({ text: text, retry: retry })
        switch (status) {
        case "unsupported": return say(qsTr("Its format is not supported. Formatting it as exFAT on a computer erases it."), false)
        case "read-only": return say(qsTr("It is read-only. Turn off its lock switch, then plug it in again."), false)
        case "twin": return say(cannotUse("twin"), false)
        case "not-found": return say(qsTr("The drive is no longer connected."), false)
        case "no-space": return say(qsTr("There is no room left on the drive. Delete something on it first."), true)
        case "limit-reached": return say(qsTr("16 drives are in use for games. Stop using one of them first."), false)
        case "busy": return say(qsTr("The game library is busy. Try again in a moment."), true)
        case "not-allowed": return say(qsTr("This profile can't change drives for games."), false)
        }
        return say(qsTr("The drive could not be prepared. Try again. If that does not help, check it on a computer."), true)
    }

    // RemoveLocation's refusal, as addRefusal.
    function removeRefusal(status) {
        if (status === "busy")
            return { text: qsTr("Games on it are being moved or searched for. Wait until that is done, or stop it."), retry: true }
        return { text: qsTr("This could not be saved. Try again."), retry: true }
    }

    // Why a check did not add something, by JobProblems' `code`; "" for a code without a sentence of its own.
    function problem(code) {
        switch (code) {
        case "not-one-game": return qsTr("This folder does not hold exactly one game.")
        case "member-missing": return qsTr("Part of this disc game is missing or doesn't match.")
        case "link-or-device": return qsTr("This is not a game file.")
        case "unreadable": return qsTr("This file could not be read.")
        case "index-full": return qsTr("The library is full. Delete games you don't need, then look again.")
        case "duplicate": return qsTr("This game is already in the library.")
        case "unfinished-change": return qsTr("A change to this game was cut short. Copy it to another folder on a computer, then import it.")
        case "bad-folder":
        case "id-taken": return qsTr("This is not a game RuyaOS put here. To add it, copy it to another folder and import it.")
        case "unknown-system": return qsTr("This console doesn't know this system.")
        case "too-many-files": return qsTr("This game has too many files.")
        case "took-too-long": return qsTr("The drive was too slow to read this game.")
        }
        return ""
    }

    // Why a check ended before it was done, of a Job record; "" for one that ended "ok".
    function ended(job) {
        if (job.status === "ok" || job.state !== "finished")
            return ""
        if (job.status === "cancelled")
            return qsTr("Stopped. %n game(s) were added.", "", job.added)
        switch (job.reason) {
        case "interrupted": return qsTr("The console was turned off before it was done.")
        case "drive-gone": return qsTr("The drive was unplugged. %n game(s) were added.", "", job.added)
        case "drive-read-only": return qsTr("The drive can't be written to any more.")
        case "collection-failed": return qsTr("The game library couldn't be saved. Restart the console, then try again.")
        }
        return qsTr("The search stopped unexpectedly. Try again.")
    }
}
