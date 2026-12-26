pragma Singleton
import QtQuick
import RuyaShell

// The words about games on a drive (04 §5.18, `docs/design/rom-drives/README.md` "Copy"): one sentence for every code of
// GameData1's LocationDrives, AddLocation, RemoveLocation and JobProblems (of a check) and for how a check ended. The one
// mapping: the Storage pane, GameDriveCard, an app's drive list, the toasts and the result sheet read it, and never show a code
// themselves.
QtObject {
    // A drive's name in a sentence of its own: plain text from outside, capped; a drive without a label has a stand-in.
    function driveName(label) {
        return (label ?? "") === "" ? qsTr("USB drive") : Notifications.named(label)
    }

    // The room of a drive that is plugged in.
    function room(free, size) {
        return qsTr("%1 free of %2").arg(Storage.formatBytes(free)).arg(Storage.formatBytes(size))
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

    // Why a drive of an app's drive list can't be chosen: as cannotUse, and "added" for one that holds games.
    function cannotChoose(state) {
        switch (state) {
        case "added": return qsTr("Already used for games")
        case "read-only": return qsTr("Read-only. Turn off its lock switch, then plug it in again.")
        case "twin": return qsTr("A copy of a drive you already use. Unplug one of the two.")
        case "unsupported": return addRefusal(state).text
        }
        return cannotUse(state)
    }

    // The question to move games, and why they can't be moved now (GameDriveCard "move"): { title, facts, body, left, go }, `go`
    // "" when there is nothing to answer but Cancel. `m` is what the service counted:
    //   state     "ask", "room" (they don't fit) or "open" (one of them is open)
    //   count, bytes, need   of the games that would go (CountMove)
    //   to, toName, free     where: "internal" or a location's id, its label, its free bytes
    //   from, fromName       "internal", a location's id, or "" for several places
    //   title, discs         of the game, when it is one and its record was read
    //   away, readonly       how many games stay because of their drive
    //   open      { count, title, app, elsewhere }: the open games, the title of the first, the app that has them ("" for more
    //             than one app, or when it is not known), whether another profile's app has one
    function moveWords(m) {
        const here = m.to === "internal"
        const drive = driveName(m.toName)
        // A drive without a label is "the drive"; a long name is in the title once, and the sentences say "the drive".
        const label = m.toName ?? ""
        const named = label !== "" && label.length <= 30
        const free = Storage.formatBytes(m.free)
        const room = here ? qsTr("This console has %1 free.").arg(free) : named ? TextTemplate.fill(qsTr("%1 has %2 free."), drive, free)
                                                                                : qsTr("The drive has %1 free.").arg(free)
        if (m.state === "open")
            return openWords(m)
        if (m.state === "room") {
            const one = m.count === 1
            return {
                title: here ? qsTr("Not enough room on this console") : label === "" ? qsTr("Not enough room on the drive") : qsTr("Not enough room on %1").arg(drive),
                facts: [qsTr("These %n game(s) need %1.", "", m.count).arg(Storage.formatBytes(m.need)), room].join(" "),
                body: one ? (here ? qsTr("Free up space on this console.") : qsTr("Free up space on the drive."))
                          : here ? qsTr("Choose fewer games, or free up space on this console.") : qsTr("Choose fewer games, or free up space on the drive."),
                left: "", go: ""
            }
        }
        const keep = qsTr("This can take a while. Keep the drive connected.")
        const title = m.count === 1 ? Notifications.named(m.title ?? "") : ""
        const size = Storage.formatBytes(m.bytes)
        const what = title !== "" && m.discs > 1 ? qsTr("%n disc(s), %1", "The discs of a game and their size", m.discs).arg(size) : size
        const from = m.from === "" ? qsTr("%1 from several places.", "A size, and where it comes from").arg(what)
            : m.from === "internal" ? qsTr("%1 from this console.", "A size, and where it comes from").arg(what)
            : (m.fromName ?? "") === "" ? qsTr("%1 from the drive.", "A size, and where it comes from").arg(what)
            : qsTr("%1 from %2.", "A size, and the drive it comes from").arg(what).arg(driveName(m.fromName))
        const one = here ? qsTr("Move “%1” to this console?") : label === "" ? qsTr("Move “%1” to the drive?") : qsTr("Move “%1” to %2?")
        const many = here ? qsTr("Move %n game(s) to this console?", "", m.count)
            : label === "" ? qsTr("Move %n game(s) to the drive?", "", m.count) : qsTr("Move %n game(s) to %1?", "", m.count).arg(drive)
        return {
            title: title !== "" ? TextTemplate.fill(one, title, drive) : many,
            facts: [from, room].join(" "),
            body: [m.count === 1 ? qsTr("The game is copied and checked before its old copy goes. You can keep playing.")
                                 : qsTr("Each game is copied and checked before its old copy goes. You can keep playing."), keep].join(" "),
            brief: keep,
            left: [m.away > 0 ? qsTr("%n more are not on a connected drive. They stay where they are.", "", m.away) : "",
                   m.readonly > 0 ? qsTr("%n more are on a drive that is read-only. They stay there.", "", m.readonly) : ""].filter(t => t !== "").join("\n"),
            go: qsTr("Move", "Move games to another place")
        }
    }
    function openWords(m) {
        const o = m.open
        if (o.app !== "") {
            const title = Notifications.named(o.title)
            return {
                title: qsTr("Close %1 first").arg(o.app),
                facts: o.count > 1 ? qsTr("It has %n of these games open.", "", o.count)
                    : m.count === 1 ? qsTr("It has “%1” open.").arg(title)
                    : qsTr("It has “%1” open, one of the %n game(s) to move.", "", m.count).arg(title),
                body: m.count === 1 ? qsTr("Press Guide to go to it, then move the game again.") : qsTr("Press Guide to go to it, then move the games again."),
                left: "", go: ""
            }
        }
        return {
            title: o.count > 0 ? qsTr("%n game(s) are open", "", o.count) : qsTr("A game is open"),
            facts: !o.elsewhere ? qsTr("A game can't be moved while an app has it open.")
                : m.count === 1 ? qsTr("Another profile's app has this game open.") : qsTr("Another profile's app has some of these games open."),
            body: o.elsewhere ? (m.count === 1 ? qsTr("Close it in that profile, then move the game again.") : qsTr("Close it in that profile, then move the games again."))
                : m.count === 1 ? qsTr("Close it, then move the game again.") : qsTr("Close what is open, then move the games again."),
            left: "", go: ""
        }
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
            return { text: qsTr("It is being searched for games. Wait until that is done, or stop it."), retry: true }
        return { text: qsTr("This could not be saved. Try again."), retry: true }
    }

    // Why a move did not start, for the player whose card is gone by the time it is known.
    function moveRefusal(status) {
        switch (status) {
        case "in-use": return qsTr("A game can't be moved while an app has it open.")
        case "no-space": return qsTr("There is no room for all of them.")
        case "busy": return qsTr("The game library is busy. Try again in a moment.")
        case "read-only":
        case "unavailable": return qsTr("These games can't be moved now. Check that their drive is connected and not locked.")
        }
        return qsTr("The move could not start. Try again.")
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
