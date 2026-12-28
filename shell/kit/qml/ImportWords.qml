pragma Singleton
import QtQuick

// The words of a job of the ROM collection (GameData1's and Platform1's job record, ADR-048 A41), the same wherever one
// is shown: the ROM Manager's job row, the shell's page of a port that waits for an import and the shell's result of a check (04 §5.6 "Import",
// §5.18).
//
//   line(phase, done, total, rate, eta, kind)  an import's: "Copying · 1.2 GB of 7.8 GB · 24 MB/s · 5 min left", "Looking at the drive…"
//                                            (phase "scan") or "Adding to your library…" (phase "add"); a phase not
//                                            known here is "Working…"
//                                            `kind` "rom-move": "Moving games · 3.6 GB of 9.6 GB · 5 min left", and
//                                            "rom-check": "Looking for games · …", whatever the phase
//   figures(done, total, rate, eta)          the part after "Copying": the sizes, the rate and the time left, each only
//                                            when the service knows it (0: not known)
//   ended(kind, status, reason, count)       why a move ("rom-move") or a check ("rom-check") ended before it was done, and
//                                            how many games it did by then (`count`: moved or added; none is said for 0 but
//                                            of a stop or a pull): "Stopped. 3 games were added."; "" for one that ended "ok". A reason not known
//                                            here is "... stopped unexpectedly"
//   goesTo(location, name)                   where a move's games go: "To SANDISK"; `location` as in the job, `name` the drive's, ""
//                                            for one without a label: "To the USB drive"; "internal" is "To this console"
QtObject {
    function line(phase, done, total, rate, eta, kind) {
        if (kind === "rom-move")
            return [qsTr("Moving games")].concat(figures(done, total, rate, eta)).join(" · ")
        if (kind === "rom-check")
            return [qsTr("Looking for games")].concat(figures(done, total, rate, eta)).join(" · ")
        if (phase === "scan")
            return qsTr("Looking at the drive…")
        if (phase === "add")
            return qsTr("Adding to your library…", "An import's last step: the copied games are put into the player's library")
        if (phase !== "copy")
            return qsTr("Working…", "An import is at a step this version has no words for")
        return [qsTr("Copying")].concat(figures(done, total, rate, eta)).join(" · ")
    }

    function figures(done, total, rate, eta) {
        const parts = []
        if (total > 0)
            parts.push(qsTr("%1 of %2", "Copy progress: the size copied, then the size of everything").arg(Format.bytes(done)).arg(Format.bytes(total)))
        else if (done > 0)
            parts.push(Format.bytes(done))
        if (rate > 0)
            parts.push(qsTr("%1/s", "A copy rate: a size per second").arg(Format.bytes(rate)))
        if (eta > 0)
            parts.push(leftText(eta))
        return parts
    }

    function ended(kind, status, reason, count) {
        const move = kind === "rom-move"
        if (status === "ok")
            return ""
        if (status === "cancelled")
            return move ? qsTr("Stopped. %Ln game(s) were moved.", "", count) : qsTr("Stopped. %Ln game(s) were added.", "", count)
        if (reason === "drive-gone")
            return move ? qsTr("The drive was unplugged. %Ln game(s) were moved.", "", count)
                        : qsTr("The drive was unplugged. %Ln game(s) were added.", "", count)
        const why = whyEnded(move, reason)
        if (count === 0)
            return why
        return why + " " + (move ? qsTr("%Ln game(s) were moved.", "", count) : qsTr("%Ln game(s) were added.", "", count))
    }
    // The reasons whose sentence has no number.
    function whyEnded(move, reason) {
        switch (reason) {
        case "interrupted": return qsTr("The console was turned off before it was done.")
        case "drive-read-only": return qsTr("The drive can't be written to any more.")
        case "collection-failed": return qsTr("The game library couldn't be saved. Restart the console, then try again.")
        }
        return move ? qsTr("The move stopped unexpectedly. Try again.") : qsTr("The search stopped unexpectedly. Try again.")
    }

    function goesTo(location, name) {
        return location === "internal" ? qsTr("To this console", "Where games are moved to")
            : name === "" ? qsTr("To the USB drive", "Where games are moved to")
            : qsTr("To %1", "The drive games are moved to").arg(name)
    }

    // How long a job has left, in the largest unit that keeps it a small number.
    function leftText(seconds) {
        if (seconds < 60)
            return qsTr("%n s left", "Time left of a job, seconds", seconds)
        if (seconds < 3600)
            return qsTr("%n min left", "Time left of a job, minutes", Math.ceil(seconds / 60))
        return qsTr("%n h left", "Time left of a job, hours", Math.ceil(seconds / 3600))
    }
}
