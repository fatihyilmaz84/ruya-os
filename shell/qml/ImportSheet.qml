pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The import sheet (ADR-048 A12.6, A16; 04 §5.6 "The ROM door's shell surfaces", "Import sheet"; RUY-1740): what a
// manager app's `start-import` request opens over that app. RomDoorHost shows it, one request at a time, only while the
// app is in front, as the other cards of the ROM door. The sheet is UI only: the ImportSession singleton holds the scan,
// its result, the chosen groups, their sums, the room the import needs and the free space, and sends Import; the drives are Storage's volumes
// (removable and mounted). The drive is read only after the sheet showed (ADR-020 (6)): more than one drive is the
// choose step, one is scanned at once, none is the "unplugged" message.
//
// Steps (`view`): "choose" (the drives), "scan" (Looking at the drive…), "preview" (a ToggleRow per group, the Not
// imported lines, To copy, the free space, Import / Cancel), and the messages "empty", "duplicates" (everything is
// already in the library), "unreadable" (also a drive that is plugged in and refused), "gone" (the drive was
// unplugged, or none is plugged in) and "failed" (a call failed: busy or anything else). "problems" (RUY-1898) is the one
// view the player opens: the files the import would refuse and why (ImportSession.problems), from "Show problems" in the preview and in the empty and duplicates
// messages; Back returns to the view it came from, on that entry.
//
// The answer (Platform.answerImport) is sent once, when the sheet leaves: Import answered "ok" -> "ok" with the job's
// id and the info toast "Importing from %1"; Back, Cancel or Close -> "cancelled", or, after Import itself was refused,
// what the message says: "busy", "not-found" only when the drive went, else "failed" (Import's own "not-found" is also a
// drive that is still there). The sheet stays on that message until the player closes it. While Import is on its way (`sending`) Back, Cancel, a toggle and Import do nothing. The request closed by the
// service (ManageClosed) or a profile switch: the sheet goes without an answer. Every way out goes through leave(),
// which drops the held scan (ImportSession.cancel()). Guide passes through (the Hub opens, the sheet is held and keeps
// its scan).
//
// Cost of one opening: Storage's volumes are held already; ImportSession.start() is Scan, ListLocations and ScanResult;
// the systems' names one GameData.systemCounts() (once per shell, when it is answered); a toggle calls nothing; Import
// one call. Nothing per group or per file.
//
// The host's side: request, requestId, seq, appId, pending, ready, allowed, appName, shown, present(), modalHints, as
// AccessPicker's.
//
// A request with `local: true` is the shell's own (the game page of a port that needs your copy, RUY-1986: its Import from
// USB): the same sheet, in the page's modal layer, opened by the page with `shown = true` and `present()`. Nobody is
// waiting for an answer: no Platform.answerImport is sent, and `ended(status, job)` says how it ended (the words of the
// answer: "ok" with the job, "cancelled", Import's refusal), so the page closes the sheet and takes its toast from here too.
//
// A local request with `result` (the id of a finished job of GameData.jobs) shows what that job did (RUY-2296, RUY-2331: a move or
// a check of a drive's games, opened by JobResultSheet; an import's is RUY-2058): the "result" view, the header from JobResult and
// the games that were not moved or added, in the Problems view's rows. Its messages are "resultLoading",
// "resultNone", "resultFailed" (Try again) and "resultGone". Nothing is scanned, and Back closes the sheet.
//
// Modal: every key is taken.
FocusScope {
    id: sheet

    property real u: 1
    property bool shown: false
    property string appName: ""

    // A local request is over (leave()): how it ended, for the page that opened it.
    signal ended(string status, string job)

    // ---- the host's side ----
    property var request: ({})
    readonly property string requestId: request.request ?? ""
    readonly property real seq: request.seq ?? 0
    readonly property string appId: request.app ?? ""
    readonly property bool local: request.local === true
    readonly property bool pending: requestId !== ""
    readonly property bool ready: pending                // nothing to read before it shows
    readonly property bool allowed: {
        // mayImport() has no notify signal: the binding reads the active profile and its role itself.
        const seat = Profiles.activeProfile + "/" + (Profiles.active.role ?? "")
        return pending && seat !== "/" && Platform.mayImport(request.profile)
    }

    // ---- the sheet's own state, per opening ----
    property string openFor: ""      // the request the sheet was opened for ("" while none)
    property string step: ""         // "choose", "session" (ImportSession has it), "result" or "none" (no drive at the opening)
    property var drive: ({})         // the volume being read (Storage's record, kept: the messages name it when it left)
    property bool sending: false     // Import is on its way
    property string importStatus: "" // Import's refusal, the word the request is answered with when the sheet closes
    property bool moved: false       // the player moved or toggled in the preview: the focus is theirs
    property int lastRow: 0          // the row Left from the buttons goes back to (-1: the Show problems row)
    property string previewFocus: "" // where the focus was in the preview: "row", "problems", "import" or "cancel"
    property string problemsFrom: "" // the view the problems view was opened from
    property bool problemsBack: false // the focus goes to the Show problems entry once (Back from the problems view)

    // The systems' names (ManageSystems: { id: name }), null until read.
    property var names: null
    property real namesCall: 0

    readonly property var drives: Storage.volumes.filter(v => v.removable === true && v.mounted === true)

    // What a finished job did, when the request is for that.
    readonly property bool forResult: local && (request.result ?? "") !== ""
    readonly property JobResult outcome: JobResult {}

    readonly property string liveView: {
        if (step === "result") {
            switch (outcome.phase) {
            case "ok": return outcome.problems.length > 0 ? "result" : "resultNone"
            case "failed": return "resultFailed"
            case "gone": return "resultGone"
            }
            return "resultLoading"
        }
        if (step === "choose")
            return drives.length > 0 ? "choose" : "gone"
        if (step !== "session")
            return "gone"
        switch (ImportSession.state) {
        case "ready": return "preview"
        case "empty": return "empty"
        case "allDuplicates": return "duplicates"
        case "unreadable": return "unreadable"
        case "gone": return "gone"
        case "failed": return "failed"
        }
        return "scan"
    }
    // What is on screen: the live view while the sheet shows and Import is not on its way (a sheet fading out after its
    // answer keeps its last view).
    property string view: "gone"
    onLiveViewChanged: {
        if (shown && openFor !== "" && !sending && view !== liveView) {
            view = liveView
            placeFocus()
        }
    }
    readonly property bool showsResult: view.startsWith("result")
    readonly property bool listsProblems: view === "problems" || view === "result"
    readonly property bool message: view !== "choose" && view !== "scan" && view !== "preview" && !listsProblems

    // ---- the words ----
    readonly property string driveLabel: (drive.label ?? "") !== "" ? drive.label : qsTr("USB drive")
    readonly property var result: ImportSession.result
    readonly property var groups: ImportSession.systems
    readonly property bool needsShown: groups.some(g => g.system === "")
    readonly property bool needsOn: ImportSession.selected.indexOf("") >= 0
    readonly property int toCopyGames: ImportSession.toCopyGames
    readonly property bool canImport: toCopyGames > 0 && ImportSession.enoughSpace
    // The files the import would refuse: how many (all of them) and the first 16 the service names.
    readonly property int problemCount: result.problems ?? 0
    readonly property var problems: ImportSession.problems
    readonly property int problemsMore: Math.max(0, problemCount - problems.length)
    // The line and the way in to the list: where the scan ended ok (the preview and the two messages that name files).
    readonly property bool problemsOffered: problemCount > 0 && (view === "preview" || view === "empty" || view === "duplicates")

    function systemName(id) {
        if (id === "")
            return qsTr("Needs a system")
        return (names ?? {})[id] ?? id
    }
    // "18 games · 38 MB", "2 games · 1 has several discs · 2.9 GB".
    function groupDetail(group) {
        const parts = [qsTr("%n game(s)", "", group.games ?? 0)]
        if ((group.multi_disc ?? 0) > 0)
            parts.push(qsTr("%n has several discs", "Some of a group's games are sets of several discs", group.multi_disc))
        parts.push(Storage.formatBytes(group.bytes ?? 0))
        return parts.join(" · ")
    }
    // "exFAT · 29.8 GB · 12.4 GB free"
    function driveDetail(v) {
        return [Storage.filesystemName(v.filesystem ?? ""), Storage.formatBytes(v.sizeBytes ?? 0),
                qsTr("%1 free", "A drive's free space").arg(Storage.formatBytes(v.freeBytes ?? 0))].join(" · ")
    }
    function titleText() {
        if (showsResult)
            return outcome.title
        if (step !== "session")
            return qsTr("Import from USB")
        return qsTr("Import from %1").arg(driveLabel)
    }
    // "exFAT · 29.8 GB · 51 files in 6 folders" (what the scan found, once it is read).
    function captionText() {
        if (step === "choose" && drives.length > 0)
            return qsTr("More than one drive is plugged in.")
        if (step !== "session")
            return ""
        const parts = [Storage.filesystemName(drive.filesystem ?? ""), Storage.formatBytes(drive.sizeBytes ?? 0)]
        // An unreadable or failed scan counted nothing: no "0 files in 0 folders".
        if (result.files !== undefined && view !== "unreadable" && view !== "failed")
            parts.push(qsTr("%n file(s) in %1", "Files found on a drive; %1 is how many folders",
                            result.files).arg(qsTr("%n folder(s)", "Where the files were found", result.folders ?? 0)))
        return parts.join(" · ")
    }
    function notGamesText(n) {
        return qsTr("%n file(s) are not games and stay on the drive.", "", n)
    }
    // The Not imported lines: { text, warn }; an incomplete set names its title (the file stem), at most two, then how
    // many more.
    readonly property var skipLines: {
        const lines = []
        const duplicates = result.duplicates ?? 0
        if (duplicates > 0)
            lines.push({ text: qsTr("%n are already in your library and are skipped.", "", duplicates), warn: false })
        const notGames = result.not_games ?? 0
        if (notGames > 0)
            lines.push({ text: notGamesText(notGames), warn: false })
        const incomplete = result.incomplete ?? 0
        const titles = ImportSession.incomplete.map(i => i.title ?? "")
        if (incomplete === 1 && titles.length > 0) {
            lines.push({ text: qsTr("1 set is missing files and is skipped: %1.").arg(titles[0]), warn: true })
        } else if (incomplete > 0) {
            lines.push({ text: qsTr("%n set(s) are missing files and are skipped.", "", incomplete), warn: true })
            for (const t of titles.slice(0, 2))
                lines.push({ text: t, warn: true })
            if (incomplete > 2)
                lines.push({ text: qsTr("and %n more", "", incomplete - 2), warn: true })
        }
        if (problemCount > 0)
            lines.push({ text: problemsLine(problemCount), warn: true })
        return lines
    }
    function problemsLine(n) {
        return qsTr("%n file(s) can't be imported.", "", n)
    }
    // A problem's file: the path on the drive, then the archive member; "" is the drive as a whole.
    function problemName(problem) {
        const file = (problem.file ?? "") === "" ? qsTr("The drive") : problem.file
        return (problem.member ?? "") === "" || (problem.file ?? "") === "" ? file : file + " · " + problem.member
    }
    // The words of a problem, by its reason (never the helper's code, which a Details line shows as it is).
    function reasonText(reason) {
        switch (reason) {
        case "unreadable": return qsTr("This file can't be read.")
        case "damaged": return qsTr("This file is damaged.")
        case "unsupported": return qsTr("This archive is locked or packed in a way the console can't open.")
        case "too-large": return qsTr("This file is too big to import.")
        case "bad-name": return qsTr("This name can't be used. Rename it on a computer.")
        case "not-a-file": return qsTr("This is a link or a special file, not a game file.")
        case "bad-set": return qsTr("This disc list (cue, gdi or m3u) doesn't match the files beside it.")
        case "too-many-files": return qsTr("Too many files or folders here. The rest was not looked at.")
        case "duplicate": return qsTr("This file is on the drive twice.")
        }
        return qsTr("This file can't be imported.")
    }
    // The import does not fit, and the size under "To copy" does not show why: the games in the library already are
    // copied too.
    readonly property bool knownTooBig: !ImportSession.enoughSpace && ImportSession.knownGames > 0
                                        && Storage.formatBytes(ImportSession.neededBytes) !== Storage.formatBytes(ImportSession.toCopyBytes)
    function freeText() {
        const free = Storage.formatBytes(ImportSession.free)
        if (ImportSession.enoughSpace)
            return qsTr("%1 free on this console").arg(free)
        if (knownTooBig)
            return (groups.length > 1
                    ? qsTr("Importing needs %1, but only %2 is free. Games you already have are also copied for a moment, to compare them. Turn a system off, or free some space.")
                    : qsTr("Importing needs %1, but only %2 is free. Games you already have are also copied for a moment, to compare them. Free some space first."))
                    .arg(Storage.formatBytes(ImportSession.neededBytes)).arg(free)
        if (groups.length > 1)
            return qsTr("Only %1 is free on this console. Turn a system off, or free some space.").arg(free)
        return qsTr("Only %1 is free on this console. Free some space first.").arg(free)
    }
    function messageGlyph() {
        switch (view) {
        case "unreadable":
        case "failed":
        case "resultFailed": return "warning"
        case "gone": return "usb"
        }
        return "info"
    }
    function messageText() {
        switch (view) {
        case "empty": return qsTr("No games found on this drive.")
        case "duplicates": return qsTr("Everything on this drive is already in your library.")
        case "unreadable": return qsTr("%1 can't be read.").arg(driveLabel)
        case "gone": return qsTr("The drive was unplugged.")
        case "resultLoading": return qsTr("Loading…")
        case "resultNone": return outcome.complete ? qsTr("There were no problems.") : ""     // the header says what went wrong
        case "resultFailed": return qsTr("The files can't be listed right now.")
        case "resultGone": return qsTr("This result is no longer kept.")
        }
        return ImportSession.reason === "busy" ? qsTr("The game library is busy. Try again in a moment.")
                                               : qsTr("Something went wrong. Try again.")
    }
    function messageCaption() {
        switch (view) {
        case "empty":
        case "duplicates": {
            const notGames = result.not_games ?? 0
            return qsTr("Every folder was searched.") + (notGames > 0 ? " " + notGamesText(notGames) : "")
        }
        case "unreadable": return qsTr("Try plugging it in again, or use another drive.")
        case "gone": return qsTr("Plug it in again to import from it.")
        }
        return ""
    }
    readonly property bool retryShown: view === "unreadable" || (view === "failed" && step === "session") || view === "resultFailed"

    readonly property var modalHints: {
        const cancel = { action: "back", text: qsTr("Cancel") }
        const close = { action: "back", text: qsTr("Close") }
        switch (view) {
        case "choose": return [{ action: "accept", text: qsTr("Select") }, cancel]
        case "scan": return [cancel]
        case "problems": return [{ action: "back", text: qsTr("Back") }]
        case "result":
        case "resultLoading": return [close]
        case "preview":
            if (sending)
                return []                   // Import is on its way: neither A nor B acts
            if (rows.activeFocus)
                return [{ action: "accept", text: qsTr("Toggle") }, cancel]
            if (importButton.activeFocus)
                return [{ action: "accept", text: qsTr("Import") }, cancel]
            return [{ action: "accept", text: qsTr("Select") }, cancel]
        }
        if (retryShown || problemsButton.activeFocus)
            return [{ action: "accept", text: qsTr("Select") }, close]
        return [{ action: "accept", text: qsTr("Close") }, close]
    }

    // ---- opening, choosing, importing, leaving ----
    // The host calls it each time the sheet shows: the first time for a request it opens the sheet for it.
    function present() {
        const fresh = openFor !== requestId
        if (fresh)
            begin()
        // The problems view is kept (the sheet came back from the Hub) while the view it came from still stands.
        if (fresh || view !== "problems" || liveView !== problemsFrom)
            view = liveView
        placeFocus()
    }
    function begin() {
        openFor = requestId
        sending = false
        importStatus = ""
        moved = false
        lastRow = 0
        drive = ({})
        if (forResult) {
            step = "result"
            outcome.open(request.result)
            return
        }
        if (names === null && namesCall === 0)
            namesCall = GameData.systemCounts()
        const list = drives
        if (list.length === 1)
            scan(list[0])
        else
            step = list.length > 1 ? "choose" : "none"
    }
    function scan(v) {
        drive = v
        step = "session"
        moved = false
        lastRow = 0
        ImportSession.start(v.id)
    }
    function retry() {
        Sfx.select()
        importStatus = ""
        if (step === "result") {
            outcome.open(outcome.jobId)
            return
        }
        const v = Storage.volumes.find(x => x.id === drive.id && x.removable === true && x.mounted === true)
        if (v)
            scan(v)
        else
            ImportSession.start(drive.id ?? "")     // gone: the session says so
    }
    function toggle(system) {
        if (sending || view !== "preview")
            return
        moved = true
        ImportSession.toggle(system)
    }
    function importNow() {
        if (sending)
            return
        if (!ImportSession.importNow(Profiles.activeProfile)) {
            Sfx.error()
            return
        }
        Sfx.select()
        sending = true
    }
    function openProblems() {
        if (sending || !problemsOffered)
            return
        Sfx.select()
        problemsFrom = view
        view = "problems"
        placeFocus()
    }
    function closeProblems() {
        problemsBack = true
        view = liveView
        placeFocus()
    }
    // The word a close answers: "cancelled", or after a refused Import what the sheet says of it.
    function closeWord() {
        if (importStatus === "")
            return "cancelled"
        if (view === "gone")
            return "not-found"
        return importStatus === "busy" ? "busy" : "failed"
    }
    function back() {
        if (sending)
            return                          // Import is on its way: its answer decides
        Sfx.back()
        if (view === "problems") {
            closeProblems()
            return
        }
        leave(closeWord(), "")
    }
    // The one way out: answers the request (`status` "" for none: the service ended it) and drops the held scan.
    // Returns whether an answer was sent.
    function leave(status, job) {
        const r = openFor
        openFor = ""                        // first: the view on screen stays as it is while the sheet fades out
        const sent = status !== "" && r !== "" && (local || Platform.answerImport(r, status, job))
        sending = false
        importStatus = ""
        if (!visible)
            drop()
        if (local && r !== "")
            ended(status, job)
        return sent
    }
    // The held scan goes once the sheet is out of sight (the preview stays drawn while it fades out); a sheet opened
    // again meanwhile keeps its new scan.
    function drop() {
        if (openFor !== "")
            return
        const scanned = step === "session"      // a result, or no opening at all, has no scan of its own
        step = ""
        if (scanned)
            ImportSession.cancel()
    }
    onVisibleChanged: if (!visible) drop()
    // The request the sheet was opened for ended without the player (ManageClosed, a profile switch): no answer.
    onRequestIdChanged: if (openFor !== "" && openFor !== requestId) leave("", "")

    Connections {
        target: ImportSession
        // Import's answer (a late one of an Import the sheet left is not its: only while `sending`).
        function onFinished(status, job) {
            if (!sheet.sending)
                return
            sheet.sending = false
            if (status === "ok") {
                const label = sheet.driveLabel
                // The ROM Manager's own request: it is in front, so where to follow the import is no news.
                const where = sheet.local ? qsTr("Follow it in ROM Manager.") : ""
                if (sheet.leave("ok", job))
                    Notifications.showNamed(NamedToasts.importingFrom, label, "info", "", "usb", where, { answersPlayer: true })
                return
            }
            sheet.importStatus = status
            sheet.view = sheet.liveView
            sheet.placeFocus()
        }
        // The starting focus of the preview follows the space until the player moves: the free space can come after
        // the result.
        function onChanged() {
            if (sheet.shown && sheet.view === "preview" && !sheet.moved)
                sheet.placeFocus()
        }
    }
    Connections {
        target: GameData
        function onSystemCountsFinished(call, status, systems) {
            if (call !== sheet.namesCall)
                return
            sheet.namesCall = 0
            if (status !== "ok")
                return                      // the ids stand in; the next opening asks again
            const map = {}
            for (const s of systems)
                map[s.id] = s.name
            sheet.names = map
        }
    }
    // ---- focus ----
    function focusIn(list, index) {
        list.currentIndex = Math.max(0, Math.min(index, list.count - 1))
        list.forceLayout()
        if (list.currentItem)
            list.currentItem.forceActiveFocus()
    }
    function focusRow(index) {
        focusIn(rows, index)
    }
    function placeFocus() {
        const back = problemsBack
        problemsBack = false
        if (!shown)
            return
        switch (view) {
        case "choose": {
            const first = chooseRepeater.itemAt(0)
            if (first)
                first.forceActiveFocus()
            return
        }
        case "scan":
            scanCancel.forceActiveFocus()
            return
        case "problems":
        case "result":
            focusIn(problemList, problemList.currentIndex)
            return
        case "resultLoading":
            sheet.forceActiveFocus()        // nothing to press for the moment it takes
            return
        case "preview":
            if (back && problemsRow.visible) {
                problemsRow.forceActiveFocus()
                return
            }
            if (moved) {
                // Shown again (after the Hub): where the player was.
                if (previewFocus === "row")
                    focusRow(rows.currentIndex)
                else if (previewFocus === "problems" && problemsRow.visible)
                    problemsRow.forceActiveFocus()
                else
                    (previewFocus === "cancel" ? cancelButton : importButton).forceActiveFocus()
                return
            }
            if (ImportSession.enoughSpace)
                importButton.forceActiveFocus()
            else
                focusRow(0)
            return
        }
        if (back && problemsButton.visible)
            problemsButton.forceActiveFocus()
        else
            (retryShown ? retryButton : closeButton).forceActiveFocus()
    }
    function vertical(by) {
        if (view === "choose") {
            for (let i = 0; i < chooseRepeater.count; ++i) {
                const item = chooseRepeater.itemAt(i)
                if (item && item.activeFocus) {
                    const next = chooseRepeater.itemAt(i + by)
                    if (next) {
                        Sfx.navigate()
                        next.forceActiveFocus()
                    }
                    return
                }
            }
            return
        }
        if (listsProblems) {
            const nextProblem = problemList.currentIndex + by
            if (nextProblem >= 0 && nextProblem < problemList.count) {
                Sfx.navigate()
                problemList.currentIndex = nextProblem
            }
            return
        }
        if (view !== "preview")
            return
        if (rows.activeFocus) {
            const next = rows.currentIndex + by
            if (next >= 0 && next < rows.count) {
                Sfx.navigate()
                moved = true
                rows.currentIndex = next
            } else if (by > 0 && problemsRow.visible) {
                Sfx.navigate()
                moved = true
                problemsRow.forceActiveFocus()
            }
        } else if (by < 0 && problemsRow.activeFocus) {
            Sfx.navigate()
            moved = true
            focusRow(rows.currentIndex)
        } else if (by > 0 && importButton.activeFocus) {
            Sfx.navigate()
            moved = true
            cancelButton.forceActiveFocus()
        } else if (by < 0 && cancelButton.activeFocus) {
            Sfx.navigate()
            moved = true
            importButton.forceActiveFocus()
        }
    }
    function across(by) {
        if (view === "preview") {
            if (by > 0 && (rows.activeFocus || problemsRow.activeFocus)) {
                Sfx.navigate()
                moved = true
                lastRow = rows.activeFocus ? rows.currentIndex : -1
                importButton.forceActiveFocus()
            } else if (by < 0 && (importButton.activeFocus || cancelButton.activeFocus)) {
                Sfx.navigate()
                moved = true
                if (lastRow < 0 && problemsRow.visible)
                    problemsRow.forceActiveFocus()
                else
                    focusRow(Math.max(0, lastRow))
            }
        } else if (message) {
            // The message's buttons, left to right.
            const buttons = [retryButton, problemsButton, closeButton].filter(b => b.visible)
            const at = buttons.findIndex(b => b.activeFocus)
            const next = buttons[Math.max(0, Math.min(buttons.length - 1, at + by))]
            if (at >= 0 && next && !next.activeFocus) {
                Sfx.navigate()
                next.forceActiveFocus()
            }
        }
    }

    // ---- geometry (pixels): the sheet 1296 u wide (capped by the screen minus `spaceXl` each side), from the top
    // safe-area edge, as high as its content up to the hint bar's band (54 to 962 at 1080p), as the access picker ----
    readonly property real padding: (forResult && Theme.uiScale >= 2 ? Theme.spaceL : Theme.spaceXl) * u     // a result needs the room (04 §5.18)
    readonly property real sheetWidth: Math.min(1296 * u, width - 2 * Theme.spaceXl * u) // token-ok: the import sheet's width, 04 §5.6
    readonly property real bandTop: Theme.bandTop(height)
    readonly property real bandBottom: Theme.bandBottom(height, u)
    readonly property bool fitAboveHints: true                  // it stands on the band: the shade under the hints ends there (Shell.cardOnBand)
    readonly property real sheetHeight: Math.min(bandBottom - bandTop, content.implicitHeight + 2 * padding)
    readonly property real rowHeight: 96 * u // token-ok: the import sheet's two-line row, 04 §5.6
    readonly property real rightWidth: 384 * u // token-ok: the import sheet's right column, 04 §5.6
    readonly property real peek: 48 * u // token-ok: the next group's peek under the viewport, 04 §5.6
    readonly property real buttonFloor: 300 * u // token-ok: a sheet button's floor, 04 §5.6

    visible: opacity > 0
    opacity: shown ? 1 : 0
    enabled: shown
    Behavior on opacity { NumberAnimation { duration: Theme.pageMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap } }

    Rectangle {
        anchors.fill: parent
        color: Theme.scrim
    }

    GlassSheet {
        id: glass
        objectName: "importSheetPanel"
        anchors.horizontalCenter: parent.horizontalCenter
        y: sheet.bandTop
        width: sheet.sheetWidth
        height: sheet.sheetHeight
        u: sheet.u
        shown: sheet.shown
    }

    Column {
        id: content
        objectName: "importSheetContent"
        x: glass.x + sheet.padding
        y: glass.y + sheet.padding
        width: glass.width - 2 * sheet.padding
        spacing: Theme.spaceL * sheet.u

        // The drive and what the scan found.
        Item {
            id: header
            width: parent.width
            readonly property bool withIcon: !(sheet.showsResult && Theme.uiScale >= 2)     // a result has no room for it there (04 §5.18)
            height: Math.max(withIcon ? Theme.iconL * sheet.u : 0, headerText.implicitHeight)
            Icon {
                objectName: "importSheetIcon"
                visible: header.withIcon
                anchors.verticalCenter: parent.verticalCenter
                u: sheet.u
                size: Theme.iconL
                name: sheet.showsResult ? sheet.outcome.glyph : "usb"
                filled: name === "check_circle"
                color: sheet.showsResult && sheet.outcome.warns ? Theme.warningText : Theme.text
            }
            Column {
                id: headerText
                x: header.withIcon ? (Theme.iconL + Theme.spaceM) * sheet.u : 0
                anchors.verticalCenter: parent.verticalCenter
                width: parent.width - x
                spacing: Theme.spaceXxs * sheet.u
                Text {
                    objectName: "importSheetTitle"
                    width: parent.width
                    elide: Text.ElideRight
                    textFormat: Text.PlainText          // a drive's label
                    text: sheet.titleText()
                    color: Theme.text
                    font.pixelSize: Theme.typeHeadline * sheet.u
                    font.weight: Theme.weightDemiBold
                    Accessible.role: Accessible.StaticText
                    Accessible.name: text
                }
                Text {
                    objectName: "importSheetCaption"
                    visible: text !== ""
                    width: parent.width
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    text: sheet.captionText()
                    color: Theme.text
                    font.pixelSize: Theme.typeCaption * sheet.u
                }
                Repeater {
                    model: sheet.showsResult ? sheet.outcome.lines : []
                    delegate: Text {
                        required property var modelData
                        objectName: "importSheetResultLine"
                        width: headerText.width
                        elide: Text.ElideRight
                        wrapMode: modelData.whole ? Text.Wrap : Text.NoWrap     // why it ended early
                        maximumLineCount: modelData.whole ? 2 : 1
                        textFormat: Text.PlainText      // a drive's label
                        text: modelData.text
                        color: modelData.warn ? Theme.warningText : Theme.text
                        font.pixelSize: Theme.typeCaption * sheet.u
                    }
                }
            }
        }

        // Step 1: more than one drive.
        Column {
            objectName: "importSheetDrives"
            visible: sheet.view === "choose"
            width: parent.width
            spacing: Theme.spaceS * sheet.u
            Repeater {
                id: chooseRepeater
                model: sheet.view === "choose" ? sheet.drives : []
                delegate: SettingRow {
                    required property var modelData
                    required property int index
                    objectName: "importSheetDrive_" + modelData.id
                    kind: "page"
                    width: parent ? parent.width : 0
                    height: sheet.rowHeight
                    u: sheet.u
                    iconName: "usb"
                    label: (modelData.label ?? "") !== "" ? modelData.label : qsTr("USB drive")
                    detail: sheet.driveDetail(modelData)
                    onActivated: {
                        Sfx.select()
                        sheet.scan(modelData)
                    }
                }
            }
        }

        // Step 2: the scan.
        Column {
            objectName: "importSheetScan"
            visible: sheet.view === "scan"
            width: parent.width
            spacing: Theme.spaceL * sheet.u
            Text {
                objectName: "importSheetScanText"
                anchors.horizontalCenter: parent.horizontalCenter
                textFormat: Text.PlainText
                text: qsTr("Looking at the drive…")
                color: Theme.text
                font.pixelSize: Theme.typeBody * sheet.u
            }
            ProgressBar {
                objectName: "importSheetScanBar"
                anchors.horizontalCenter: parent.horizontalCenter
                width: Math.min(parent.width, 640 * sheet.u) // token-ok: the scan's empty bar, 04 §5.6
                u: sheet.u
                value: 0
            }
            Text {
                objectName: "importSheetScanCaption"
                anchors.horizontalCenter: parent.horizontalCenter
                width: Math.min(parent.width, 1000 * sheet.u) // token-ok: a sheet message's text, 04 §5.6
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.Wrap
                textFormat: Text.PlainText
                text: qsTr("Every folder is searched. Nothing on it is run.")
                color: Theme.textDim
                font.pixelSize: Theme.typeCaption * sheet.u
            }
            SecondaryButton {
                id: scanCancel
                objectName: "importSheetScanCancel"
                anchors.horizontalCenter: parent.horizontalCenter
                width: Math.max(sheet.buttonFloor, implicitWidth)
                u: sheet.u
                text: qsTr("Cancel")
                onAccepted: sheet.back()
            }
        }

        // Step 3: the preview, two columns.
        Item {
            id: preview
            objectName: "importSheetPreview"
            visible: sheet.view === "preview"
            width: parent.width
            // GroupLabel leaves `spaceXl` above its text, which the first label does not need here.
            readonly property real topCut: Theme.spaceXl * sheet.u
            height: visible ? Math.max(left.height - topCut, right.height) : 0

            Column {
                id: left
                y: -preview.topCut
                width: parent.width - sheet.rightWidth - Theme.spaceL * sheet.u
                spacing: Theme.spaceS * sheet.u

                GroupLabel {
                    id: foundLabel
                    u: sheet.u
                    text: qsTr("Found on the drive")
                }

                WholeRowsList {
                    id: rows
                    objectName: "importSheetRows"
                    Accessible.role: Accessible.List
                    Accessible.name: qsTr("Found on the drive")
                    width: parent.width
                    rowHeight: sheet.rowHeight
                    peek: sheet.peek
                    shown: sheet.shown
                    // From five groups a viewport of three whole rows and a peek of the next (04 §5.6), fewer when even
                    // that does not fit the sheet.
                    wantedRows: count >= 5 ? 3 : count
                    room: sheet.bandBottom - sheet.bandTop - 2 * sheet.padding - header.height
                          - content.spacing + preview.topCut - foundLabel.height
                          - skipBlock.height - 2 * left.spacing
                          - (problemsRow.visible ? problemsRow.height + left.spacing : 0)
                    spacing: Theme.spaceS * sheet.u
                    model: sheet.groups
                    onActiveFocusChanged: if (activeFocus) sheet.previewFocus = "row"

                    delegate: ToggleRow {
                        id: row
                        required property int index
                        required property var modelData
                        readonly property string system: modelData.system ?? ""
                        objectName: "importSheetRow_" + (system === "" ? "needs" : system)
                        width: rows.width
                        height: sheet.rowHeight
                        u: sheet.u
                        label: sheet.systemName(system)
                        detail: sheet.groupDetail(modelData)
                        checked: ImportSession.selected.indexOf(system) >= 0
                        opacity: index === rows.peekIndex && !activeFocus ? Theme.peekOpacity : 1
                        // The session holds the choice: the switch shows it again after its own flip (a refused toggle
                        // flips back).
                        onToggled: {
                            sheet.toggle(row.system)
                            row.checked = Qt.binding(() => ImportSession.selected.indexOf(row.system) >= 0)
                        }
                    }
                }

                GroupLabel {
                    objectName: "importSheetSkipLabel"
                    visible: sheet.skipLines.length > 0
                    u: sheet.u
                    text: qsTr("Not imported")
                }
                Column {
                    id: skipBlock
                    objectName: "importSheetSkips"
                    visible: sheet.skipLines.length > 0
                    width: parent.width
                    spacing: Theme.spaceXs * sheet.u
                    Repeater {
                        model: sheet.skipLines
                        delegate: Text {
                            required property var modelData
                            objectName: "importSheetSkip"
                            x: Theme.spaceL * sheet.u
                            width: skipBlock.width - 2 * Theme.spaceL * sheet.u
                            wrapMode: Text.Wrap
                            textFormat: Text.PlainText      // a set's title is a file stem from the drive
                            text: modelData.text
                            color: modelData.warn ? Theme.warningText : Theme.textDim
                            font.pixelSize: Theme.typeCaption * sheet.u
                        }
                    }
                }
                // The way in to the files the import would refuse (RUY-1898); one row, never one per file.
                SettingRow {
                    id: problemsRow
                    objectName: "importSheetShowProblems"
                    visible: sheet.problemsOffered
                    kind: "page"
                    width: parent.width
                    u: sheet.u
                    label: qsTr("Show problems")
                    onActiveFocusChanged: if (activeFocus) sheet.previewFocus = "problems"
                    onActivated: sheet.openProblems()
                }
            }

            Column {
                id: right
                x: parent.width - width
                width: sheet.rightWidth
                spacing: Theme.spaceM * sheet.u

                // To copy, the free space, what the import does not do.
                Rectangle {
                    objectName: "importSheetSummary"
                    width: parent.width
                    height: summary.implicitHeight + 2 * Theme.spaceL * sheet.u
                    radius: Theme.radiusL * sheet.u
                    color: Theme.glass
                    GlassLayers {
                        anchors.fill: parent
                        u: sheet.u
                        radius: parent.radius
                        grain: false
                    }
                    Column {
                        id: summary
                        x: Theme.spaceL * sheet.u
                        y: Theme.spaceL * sheet.u
                        width: parent.width - 2 * Theme.spaceL * sheet.u
                        spacing: Theme.spaceS * sheet.u
                        Text {
                            width: parent.width
                            textFormat: Text.PlainText
                            text: qsTr("To copy")
                            color: Theme.text
                            font.pixelSize: Theme.typeCaption * sheet.u
                            font.weight: Theme.weightDemiBold
                        }
                        Text {
                            objectName: "importSheetToCopy"
                            width: parent.width
                            elide: Text.ElideRight
                            textFormat: Text.PlainText
                            text: Storage.formatBytes(ImportSession.toCopyBytes)
                            color: Theme.text
                            font.pixelSize: Theme.typeDisplay * sheet.u
                            font.weight: Theme.weightLight
                        }
                        Text {
                            objectName: "importSheetFree"
                            visible: ImportSession.free >= 0
                            width: parent.width
                            wrapMode: Text.Wrap
                            textFormat: Text.PlainText
                            text: sheet.freeText()
                            color: ImportSession.enoughSpace ? Theme.text : Theme.errorText
                            font.pixelSize: Theme.typeCaption * sheet.u
                        }
                        Text {
                            visible: !sheet.knownTooBig     // that paragraph needs the room, and nothing can be imported then
                            width: parent.width
                            wrapMode: Text.Wrap
                            textFormat: Text.PlainText
                            text: qsTr("The drive is not changed, and nothing on it is run.")
                            color: Theme.textDim
                            font.pixelSize: Theme.typeCaption * sheet.u
                        }
                    }
                }

                PrimaryButton {
                    id: importButton
                    objectName: "importSheetImport"
                    width: parent.width
                    u: sheet.u
                    text: sheet.toCopyGames > 0 ? qsTr("Import %n game(s)", "", sheet.toCopyGames) : qsTr("Import")
                    dimmed: !sheet.canImport || sheet.sending
                    onActiveFocusChanged: if (activeFocus) sheet.previewFocus = "import"
                    onAccepted: sheet.importNow()
                    onBlocked: Sfx.error()
                }
                SecondaryButton {
                    id: cancelButton
                    objectName: "importSheetCancel"
                    width: parent.width
                    u: sheet.u
                    text: qsTr("Cancel")
                    onActiveFocusChanged: if (activeFocus) sheet.previewFocus = "cancel"
                    onAccepted: sheet.back()
                }
                // What happens to the games that need a system (only while that group is on and they fit).
                Text {
                    objectName: "importSheetNeedsNote"
                    visible: sheet.needsShown && sheet.needsOn && ImportSession.enoughSpace
                    width: parent.width
                    leftPadding: Theme.spaceM * sheet.u
                    rightPadding: Theme.spaceM * sheet.u
                    wrapMode: Text.Wrap
                    maximumLineCount: 4
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    text: qsTr("Games that need a system wait in ROM Manager until you pick one.")
                    color: Theme.textDim
                    font.pixelSize: Theme.typeCaption * sheet.u
                }
            }
        }

        // The problems: each file the import would refuse and why (the first 16; "and N more" for the rest), or what a
        // finished job did not add.
        Item {
            id: problemsView
            objectName: "importSheetProblems"
            visible: sheet.listsProblems
            width: parent.width
            // GroupLabel leaves `spaceXl` above its text, which the first label does not need here.
            readonly property real topCut: Theme.spaceXl * sheet.u
            height: visible ? problemsColumn.height - topCut : 0

            Column {
                id: problemsColumn
                y: -problemsView.topCut
                width: parent.width
                spacing: Theme.spaceS * sheet.u

                GroupLabel {
                    id: problemsLabel
                    objectName: "importSheetProblemsLabel"
                    u: sheet.u
                    readonly property string words: sheet.showsResult ? sheet.outcome.listTitle : qsTr("Can't be imported")
                    // Rows that no peek announces: the focused one's place among them does.
                    text: !problemList.scrolls || problemList.peeks ? words
                        : qsTr("%1 · %2 / %3", "A list's title, the focused row's place and the number of rows").arg(words).arg(problemList.currentIndex + 1).arg(problemList.count)
                }
                ProblemList {
                    id: problemList
                    objectName: "importSheetProblemList"
                    prefix: "importSheet"
                    Accessible.name: problemsLabel.words
                    width: parent.width
                    u: sheet.u
                    shown: sheet.shown
                    // As many whole rows and the peek of the next as the sheet has room for.
                    room: sheet.bandBottom - sheet.bandTop - 2 * sheet.padding - header.height
                          - content.spacing + problemsView.topCut - problemsLabel.height
                          - problemsColumn.spacing
                          - (moreLine.visible ? moreLine.height + problemsColumn.spacing : 0)
                    model: sheet.showsResult ? sheet.outcome.problems : sheet.problems
                    wraps: sheet.showsResult
                    nameOf: p => sheet.showsResult ? sheet.outcome.nameOf(p) : sheet.problemName(p)
                    reasonOf: p => sheet.showsResult ? sheet.outcome.reasonOf(p) : sheet.reasonText(p.reason ?? "")
                    detailsOf: p => sheet.showsResult ? sheet.outcome.detailsOf(p) : p.code ?? ""
                }
                Text {
                    id: moreLine
                    objectName: "importSheetProblemsMore"
                    visible: text !== ""
                    x: Theme.spaceL * sheet.u
                    width: parent.width - 2 * Theme.spaceL * sheet.u
                    textFormat: Text.PlainText
                    text: sheet.showsResult ? sheet.outcome.rest : sheet.problemsMore > 0 ? qsTr("and %n more", "", sheet.problemsMore) : ""
                    color: Theme.text
                    font.pixelSize: Theme.typeCaption * sheet.u
                }
            }
        }

        // The messages: no games, all duplicates, unreadable, unplugged, failed.
        Column {
            objectName: "importSheetMessage"
            visible: sheet.message
            width: parent.width
            spacing: Theme.spaceL * sheet.u

            Icon {
                objectName: "importSheetGlyph"
                anchors.horizontalCenter: parent.horizontalCenter
                u: sheet.u
                size: Theme.iconL
                name: sheet.messageGlyph()
                visible: !sheet.showsResult || sheet.view === "resultFailed"     // the header has the result's own
                color: name === "warning" ? Theme.warningText : Theme.text
            }
            Column {
                anchors.horizontalCenter: parent.horizontalCenter
                width: Math.min(parent.width, 1000 * sheet.u) // token-ok: a sheet message's text, 04 §5.6
                spacing: Theme.spaceXs * sheet.u
                Text {
                    objectName: "importSheetMessageText"
                    visible: text !== ""
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.Wrap
                    textFormat: Text.PlainText          // a drive's label
                    text: sheet.messageText()
                    color: Theme.text
                    font.pixelSize: Theme.typeBody * sheet.u
                }
                Text {
                    objectName: "importSheetMessageCaption"
                    visible: text !== ""
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.Wrap
                    textFormat: Text.PlainText
                    text: sheet.messageCaption()
                    color: Theme.textDim
                    font.pixelSize: Theme.typeCaption * sheet.u
                }
                Text {
                    objectName: "importSheetMessageProblems"
                    visible: sheet.problemsOffered
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.Wrap
                    textFormat: Text.PlainText
                    text: sheet.problemsLine(sheet.problemCount)
                    color: Theme.warningText
                    font.pixelSize: Theme.typeCaption * sheet.u
                }
            }
            Row {
                visible: sheet.view !== "resultLoading"
                anchors.horizontalCenter: parent.horizontalCenter
                spacing: Theme.spaceM * sheet.u
                PrimaryButton {
                    id: retryButton
                    objectName: "importSheetTryAgain"
                    visible: sheet.retryShown
                    width: Math.max(sheet.buttonFloor, implicitWidth)
                    u: sheet.u
                    text: qsTr("Try again")
                    onAccepted: sheet.retry()
                }
                SecondaryButton {
                    id: problemsButton
                    objectName: "importSheetShowProblemsButton"
                    visible: sheet.problemsOffered && sheet.message
                    width: Math.max(sheet.buttonFloor, implicitWidth)
                    u: sheet.u
                    text: qsTr("Show problems")
                    onAccepted: sheet.openProblems()
                }
                SecondaryButton {
                    id: closeButton
                    objectName: "importSheetClose"
                    width: Math.max(sheet.buttonFloor, implicitWidth)
                    u: sheet.u
                    text: qsTr("Close")
                    onAccepted: sheet.back()
                }
            }
        }
    }

    // Every key stops here. Back is Cancel or Close, once per press; Up/Down move in a column, Left/Right
    // between the columns (the preview) or a message's buttons.
    Keys.onPressed: event => {
        if (BackKey.isBackOrBackspace(event.key)) {
            ControlState.once(event, sheet.back)
            return
        }
        switch (event.key) {
        case Qt.Key_Down:
            sheet.vertical(1)
            break
        case Qt.Key_Up:
            sheet.vertical(-1)
            break
        case Qt.Key_Left:
            sheet.across(-1)
            break
        case Qt.Key_Right:
            sheet.across(1)
            break
        }
        event.accepted = true
    }
}
