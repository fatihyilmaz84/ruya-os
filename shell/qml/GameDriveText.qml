pragma Singleton
import QtQuick
import RuyaShell

// The words about games on a drive (04 §5.18, `docs/design/rom-drives/README.md` "Copy"): one sentence for every code of
// GameData1's LocationDrives, AddLocation, RemoveLocation and JobProblems and for how a move or a check ended. The one
// mapping: the Storage pane, GameDriveCard, an app's drive list, the toasts, the notifications and the result sheet read it, and
// never show a code themselves.
QtObject {
    // A drive's name in a sentence of its own: plain text from outside, capped; a drive without a label has a stand-in.
    function driveName(label) {
        return (label ?? "") === "" ? qsTr("USB drive") : Notifications.named(label)
    }

    // The same with the drive's size when another one of `drives` has its name: "SANDISK (64 GB)". `drive` and `drives` are
    // { id, name, size } (ListLocations' records are such); a size of 0 is not known and not said.
    function nameAmong(drive, drives) {
        return Notifications.namedWithTail(driveName(drive.name), sizeTail(drive, drives), 30)
    }
    // That size as the name ends in it, " (64 GB)", else "": where there is less room the name is cut and never this.
    function sizeTail(drive, drives) {
        const twin = (drive.size ?? 0) > 0 && drives.some(d => d.id !== drive.id && (d.name ?? "") === (drive.name ?? ""))
        return twin ? " (" + Storage.formatBytes(drive.size) + ")" : ""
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
    //   to, toName, free     where: "internal" or a location's id, its name (nameAmong; "" without a label), its free bytes
    //   toLong               the name was cut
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
        const named = label !== "" && label.length <= 30 && !m.toLong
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

    // The cards about a drive that leaves (GameDriveCard "leave"): { title, facts, body, go, kind, safe, back }, `go` "" where
    // there is nothing to do but wait; `safe` is the first button and `back` the hint of B. `a` says:
    //   state     before an eject: "game" (this profile has a game of the drive open), "elsewhere" (another one has) or "job" (a
    //             move or a check uses it); "pulled": the drive went while this profile's game runs
    //   drive     its name (nameAmong)
    //   count, titles    the open games
    //   app       the name of the app that has them, "" for more than one
    //   check     the job is a check, else a move
    //   way       of a move: "to" or "from" the drive, "" when it takes games from several places
    //   mayStop   the job may be stopped by this profile
    function leaveWords(a) {
        const one = a.count === 1
        if (a.state === "job")
            return jobWords(a)
        if (a.state === "pulled")
            return {
                title: qsTr("%1 was unplugged").arg(a.drive),
                facts: one ? qsTr("“%1” plays from this drive and may stop working. Save now if you can.").arg(Notifications.named(a.titles[0]))
                           : qsTr("%n game(s) play from this drive and may stop working. Save now if you can.", "", a.count),
                body: one ? qsTr("To go on, connect the drive and start the game again.") : qsTr("To go on, connect the drive and start the games again."),
                safe: qsTr("Keep playing"), back: qsTr("Keep playing"), go: one ? qsTr("Close game") : qsTr("Close games"), kind: "danger"
            }
        const title = one ? qsTr("“%1” is open").arg(Notifications.named(a.titles[0])) : qsTr("%n game(s) are open", "", a.count)
        if (a.state === "elsewhere")
            return {
                title: title,
                facts: one ? qsTr("Another profile has a game from %1 open.").arg(a.drive) : qsTr("Another profile has games from %1 open.").arg(a.drive),
                body: one ? qsTr("Close it in that profile, then eject the drive again.") : qsTr("Close them in that profile, then eject the drive again."),
                safe: qsTr("Cancel"), back: qsTr("Cancel"), go: "", kind: "danger"
            }
        return {
            title: title,
            facts: !one ? TextTemplate.names(a.titles.map(t => Notifications.named(t)), a.count)
                : a.app !== "" ? TextTemplate.fill(qsTr("%1 is playing it from %2.", "An app, and the drive the game is on"), a.app, a.drive)
                : qsTr("It is played from %1.").arg(a.drive),
            body: one ? qsTr("Close the game before you take the drive. Unsaved progress may be lost.")
                      : qsTr("Close the games before you take the drive. Unsaved progress may be lost."),
            safe: qsTr("Cancel"), back: qsTr("Cancel"), go: one ? qsTr("Close game and eject") : qsTr("Close games and eject"), kind: "danger"
        }
    }
    function jobWords(a) {
        const title = a.check ? qsTr("%1 is being searched for games").arg(a.drive)
            : a.way === "to" ? qsTr("Games are being moved to %1").arg(a.drive)
            : a.way === "from" ? qsTr("Games are being moved from %1").arg(a.drive) : qsTr("Games are being moved")
        const some = !a.check && a.way === "" ? qsTr("Some of them may come from %1.").arg(a.drive) : ""
        if (!a.mayStop)
            return {
                title: title,
                facts: [a.check ? qsTr("Another profile has a search on it running.") : qsTr("Another profile has this move running."), some].filter(t => t !== "").join(" "),
                body: qsTr("Wait until it is done, or stop it in that profile. Then eject the drive again."),
                safe: qsTr("Cancel"), back: qsTr("Cancel"), go: "", kind: "neutral"
            }
        return {
            title: title,
            facts: some,
            body: a.check ? qsTr("If you eject it now, the search stops. Games it has found stay in your library.")
                : a.way === "to" ? qsTr("If you eject it now, the move stops. Games that have arrived stay on the drive; the others stay where they are.")
                : qsTr("If you eject the drive now, the move stops. Games that have arrived stay there; the others stay where they are."),
            safe: a.check ? qsTr("Keep looking") : qsTr("Keep moving"), back: qsTr("Back"), go: qsTr("Stop and eject"), kind: "neutral"
        }
    }

    // Why a drive was not ejected, by Devices1's status.
    function ejectRefusal(status, name) {
        switch (status) {
        case "busy": return qsTr("%1 is still in use. Close what uses it and try again.").arg(name)
        case "unknown-volume": return qsTr("That drive is no longer connected.")
        case "unsupported": return unsupported()
        }
        return qsTr("Could not eject %1.").arg(name)
    }
    function unsupported() {
        return qsTr("This drive's format is not supported. Format it as exFAT on a computer to use it here.")
    }

    // Under "Drive inserted": the drive of games that were away is back.
    function areBack(drive, count) {
        return [drive, qsTr("%n game(s) are back", "", count)].join(" · ")
    }
    // Under "SANDISK was unplugged"; "" for a drive without games.
    function goneWith(count) {
        return count > 0 ? qsTr("%n game(s) can't be played now", "", count) : ""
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

    // Why a move left a game where it was, as problem(). `drive` is where it goes (GameDrives.driveOf).
    function notMoved(code, job, drive) {
        switch (code) {
        case "no-space": return job.location === "internal" ? qsTr("There was no room left on this console.")
            : drive.label === "" ? qsTr("There was no room left on the drive.") : qsTr("There was no room left on %1.").arg(drive.name)
        case "too-big": return qsTr("This drive can't hold files over 4 GB.")
        case "name-not-allowed": return qsTr("A file name can't be used on a drive.")
        case "source-changed": return qsTr("Its files changed since it was added. Delete it, then import it again.")
        case "changed": return qsTr("This game was changed meanwhile. Try again.")
        case "in-use": return qsTr("It was open, so it stayed where it is.")
        case "copy-failed": return qsTr("It could not be copied. Try again.")
        case "drive-gone": return qsTr("The drive was unplugged.")
        case "drive-read-only": return qsTr("The drive can't be written to.")
        }
        return ""
    }

    // ---- how a move or a check ended: a finished Job record of GameData.jobs ----
    function isMove(job) {
        return job.kind === "rom-move"
    }
    // The games it moved or added; after a stop or a failure at least so many.
    function doneBy(job) {
        return isMove(job) ? job.moved : job.added
    }
    // Why it ended before it was done, and how many games it moved or added by then; "" for one that ended "ok". The reasons are
    // the ROM Manager's too; a stop and a pull have the number in their sentence.
    function ended(job) {
        const why = job.state === "finished" ? ImportWords.ended(job.kind, job.status, job.reason, doneBy(job)) : ""
        if (why === "" || doneBy(job) === 0 || job.status === "cancelled" || job.reason === "drive-gone")
            return why
        return why + " " + (isMove(job) ? qsTr("%n game(s) were moved.", "", job.moved) : qsTr("%n game(s) were added.", "", job.added))
    }
    // The title of its result and of its notification, and their kind ("success", "info" or "warning"): a warning when a game was
    // left behind, too. A stop was the player's own.
    function resultTitle(job) {
        if (job.status !== "ok")
            return isMove(job) ? qsTr("The move did not finish") : qsTr("The search did not finish")
        if (isMove(job))
            return job.moved > 0 ? qsTr("%n game(s) moved", "", job.moved) : qsTr("No games moved")
        return job.added > 0 ? qsTr("%n game(s) added", "", job.added) : qsTr("No games added")
    }
    function resultKind(job) {
        if (job.status === "cancelled")
            return "info"
        return job.status !== "ok" || job.problems > 0 ? "warning" : doneBy(job) > 0 ? "success" : "info"
    }
    // "To SANDISK", of a check "SANDISK".
    function resultPlace(job, drive) {
        return isMove(job) ? ImportWords.goesTo(job.location, drive.label === "" ? "" : drive.name) : drive.name
    }
    // Under the title of its notification: "To SANDISK · 4 not moved", or why it ended early.
    function resultNote(job, drive) {
        if (job.status !== "ok")
            return ended(job)
        const left = job.problems === 0 ? "" : isMove(job) ? qsTr("%n not moved", "Games that a move left where they were", job.problems)
                                                           : qsTr("%n not added", "Games that a search found and could not add", job.problems)
        return [resultPlace(job, drive), left].filter(t => t !== "").join(" · ")
    }
}
