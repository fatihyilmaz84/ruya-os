pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit
import RuyaPlatform

// One game, pushed over a system (04 §5.6 "Game page", §5.16, RUY-1410, RUY-2152): the shell's game page for a ROM, on the
// whole screen (`ownScreen`): its cover, softened, behind it (PageArtwork), the kit's GameHeader, and a column of blocks
// `spaceXxl` apart that scrolls to put a focused block's heading 64 u under the safe area's top (GlideColumn).
// The frame creates it with `entryId` and `title`; the record is RomEntry's (one ListEntries call, none per member).
//
//   header      the cover (the entry's box art, RomsManage.artUrl; else the tint of the entry's id and the title's first
//               letter), the title, the facts line ("PlayStation · 2 discs · 1.3 GB"), the buttons Play, Fix match…, Delete…
//               and the status lines over them; badges only for a state: Unavailable (an incomplete set), Not identified
//   Play        asks the shell to start the game (RomsManage.play, RUY-1416: no card; the shell starts it with its Play with
//               app, or opens its picker first when none is chosen). The outcome is ManageResponse for that request only
//               (RomRequest): "ok" says nothing (the shell has taken over), a refusal is a caption over the buttons; a second
//               Accept while the request is open does nothing. Dimmed (focusable) until the game is read, for a set with a
//               member missing, which says which as a warning ("Can't play: <name> is missing.", the name capped at 30), and
//               when no installed app plays this game (HasApp "ok" false, ADR-048 A31: a port of this one game counts;
//               "No app on this console plays %1 games yet."). HasApp is read when the page is shown (RomAnswer) and after a
//               Play answered "no-app"; while it loads, or for any other status, Play stays alive and the shell decides
//   Fix match…  opens the Fix match sheet (RomFixSheet, RUY-1614: candidates, the title entry, the system picker; one FixMatch
//               key per choice; the page reads the game again when EntriesChanged names it). Dimmed with Delete… for a profile
//               that is no admin (`settings.notAdmin`: the door serves no role, the app learns it from a refusal: SetSetting's,
//               FixMatch's or Delete's), with the line "Only an admin can fix a match or delete a game."; Accept on a dimmed
//               button plays the error cue and calls nothing
//   Delete…     asks the shell to confirm (RomsManage.deleteEntries: the shell draws the card, not this page). The outcome is
//               ManageResponse for that request only (RomRequest): "ok" takes the page away (the grid lands on the neighbour),
//               "cancelled" is no error and says nothing, a refusal is a caption over the buttons. A second Accept while the
//               request is open does nothing. Dimmed too while the game's drive is not connected (the place's `present`,
//               RomSettings.away; §5.18), with one line for Play, Stored on and Delete: "Connect SANDISK to play, move or delete this game."
//   Stored on   the first row of Details, 1200 u: where the game is. With another place to move it to, and when it can leave this one,
//               A opens Choose where for this game (RomMoveSheet, 04 §5.18); else it is a fact. What Move came to, or that the
//               game is being moved, is a line under the row, where the focus is, and not in the header
//   Details     flat fact rows, two columns: File (a set: Discs and Files), Matched as ("No match"), Size, Region, Fingerprint
//               (the primary member's SHA-1, grouped by four), Added. The rows are focus stops, as the shell's game page has them
//               (A does nothing on a fact): the page is taller than the screen, and a row the focus cannot reach is a row the
//               player cannot see
//   Files       a set's member files (never a path), two columns, at most 6 and "And n more"; with more than 6 the block is one
//               focus stop and Accept opens the Text sheet with every name, one per line, Back closes it back to the stop
//
// A refused call (Play, Delete: busy, not-allowed, not-found, failed, unavailable, rate-limited) is a caption over the buttons (the
// sheet's own refused calls are a caption in the sheet, the same words),
// never a toast; it clears with the next try and when EntriesChanged comes. A read refused after the game was shown (its
// first answer) keeps the record and is a caption too ("This page may be out of date"), and the game is read again by
// itself (RomEntry `stale`: once after a short wait, and when the page is shown again); only a first answer that is refused is the failed state, and Try again
// reads the game again. A refusal of "not-found", and the record going
// (EntriesChanged names the id as removed), take the page away: `popRequested()`.
//
// Focus: opens on Play; Left and Right move along a row of stops (the three buttons, the facts two by two), Down and Up
// between rows (the Files block last, when it is a stop; Up to the buttons returns to the one the focus left); Up from the
// buttons is the frame's (the tab pill). The column scrolls to put the heading of the section with the focus at the top. The
// tab bar gives way (`barShown`) while the page needs its place: it is scrolled, or its cover or text stands that high.
// A held A on a button acts once.
RomPage {
    id: page

    required property RomSettings settings

    property string entryId
    // The record's reader, the Delete and the Play requests (the page's tests read them).
    readonly property RomEntry entry: reader
    readonly property RomRequest deleting: removal
    readonly property RomRequest playing: starting
    // The status word of a refused Delete, "": the caption over the buttons.
    readonly property string refusal: removal.problem

    // An Accept was turned down (the error cue played).
    signal refused()

    // The record's own, with the defaults of a record not read yet.
    readonly property var record: reader.record ?? ({})
    readonly property var members: record.members ?? []
    readonly property var missing: record.missing ?? []
    readonly property bool isSet: members.length > 1
    readonly property bool unavailable: reader.loaded && record.available === false
    // The game's drive is not connected: only then the door refuses to delete it (a folder that is gone from a drive that is there
    // can go from the library).
    readonly property bool away: reader.loaded && settings.away(record.location ?? "")
    readonly property string driveName: settings.placeName(record.location ?? "")
    // Only an "ok" says no app plays this game (ADR-048 A31); the reader is the page's tests' too.
    readonly property RomAnswer playable: hasApp
    readonly property bool noApp: hasApp.answer.status === "ok" && !hasApp.answer.hasApp
    // The HasApp read on its way is the one a "no-app" asked for.
    property bool checkingNoApp: false
    readonly property bool identified: record.identified === true
    // The Files block takes the focus when it holds more than it shows, and when its rows do not fit under the last fact (a
    // large UI size): the column stops where the focus is, and they would never be seen to their end.
    readonly property int shownMembers: 6
    readonly property bool filesCut: members.length > shownMembers
    readonly property bool filesStop: isSet && (filesCut || !filesFit)
    // The last fact's row, the gap and the Files section, in the room between the resting line and the hint shade.
    readonly property bool filesFit: (Theme.rowHeight + Theme.spaceXxl) * u + filesSection.height <= viewport.viewHeight - viewport.restAt
    readonly property real totalBytes: members.reduce((sum, m) => sum + m.size, 0)
    readonly property bool notAdmin: settings.notAdmin

    // The failed state is the first answer's: a game read once keeps its record when a later read is refused (the caption).
    condition: library.problem !== "" ? library.problem : (!reader.loaded && reader.problem !== "" ? reader.problem : "ready")
    stateTexts: ({
        failed: {
            sentence: qsTr("ROM Manager can't load this game."),
            detail: qsTr("Details: %1").arg(reader.problem !== "" ? reader.status : library.status)
        }
    })
    readonly property TextSheet filesSheet: sheetSlot.item as TextSheet
    readonly property RomFixSheet fixSheet: fixSlot.item as RomFixSheet
    readonly property RomMoveSheet moveSheet: moveSlot.item as RomMoveSheet
    modal: (filesSheet !== null && filesSheet.shown) || (fixSheet !== null && fixSheet.shown) || (moveSheet !== null && moveSheet.shown)
    // Try again stays busy until the game's own answer is in too (RUY-1645), as the system page's does for its games.
    reading: reader.call !== 0
    onRetried: reader.reload()
    readyHints: fixSheet?.shown ? fixSheet.modalHints
        : moveSheet?.shown ? moveSheet.modalHints
        : modal ? filesSheet.modalHints
        : filesBlock.activeFocus ? [{ action: "accept", text: qsTr("Read") }]
        : factFocus >= 0 ? (movable && factModel[factFocus] === "stored" ? [{ action: "accept", text: qsTr("Move") }] : [])
        : [{ action: "accept", text: qsTr("Select") }]

    // ---- the words ----

    // Why Play does not start the game: its drive is away, the drive is there without the game's folder, or the first member that
    // is missing, the others counted.
    function missingLine() {
        if (away)
            return qsTr("Connect %1 to play, move or delete this game.").arg(cappedName(driveName))
        if (record.location !== "internal" && members.length > 0 && missing.length === members.length)
            return qsTr("This game is no longer on %1.").arg(cappedName(driveName))
        const first = missing.length > 0 ? cappedName(baseName(missing[0])) : ""
        if (first === "")
            return qsTr("Can't play: some of its files are missing.")
        if (missing.length === 1)
            return qsTr("Can't play: %1 is missing.").arg(first)
        return qsTr("Can't play: %1 is missing and %n more.", "The first missing file, then how many others are missing", missing.length - 1).arg(first)
    }

    // The facts under the title: the system, what the game takes on disk, and before that how many discs a set has.
    function headerFacts() {
        if (!reader.loaded)
            return []
        const size = facts.find(f => f.key === "size")?.value ?? ""     // the row's own words: they follow the language
        const discs = record.discs ?? 1
        return [library.systemName(record.system ?? ""),
                discs > 1 ? qsTr("%n disc(s) · %1", "A game's line under its badges: how many discs, then what they take on disk", discs).arg(size) : size]
    }

    // "SHA-1 4F1A 09C2 … C2E9": the primary member's hash in groups of four, the middle left out.
    function fingerprint() {
        const sha = (record.hashes ?? {}).sha1 ?? ""
        if (sha.length < 12)
            return "—"
        const up = sha.toUpperCase()     // token-ok: a hex digest (digits and a to f), not a word: no locale rule applies
        return qsTr("SHA-1 %1 %2 … %3", "A fingerprint: the first two groups of four hex digits and the last one").arg(up.slice(0, 4)).arg(up.slice(4, 8)).arg(up.slice(-4))
    }

    // When it was imported, in the UI language ("5 Dec 2026", "5 Ara 2026"); the day is the UTC one, whatever the zone.
    function addedText() {
        if (record.added === undefined)
            return "—"
        const date = new Date(record.added * 1000)
        return qsTr("%1 %2 %3", "A date: the day, the month's short name, the year").arg(date.getUTCDate())
            .arg(Qt.locale().monthName(date.getUTCMonth(), Locale.ShortFormat)).arg(date.getUTCFullYear())
    }

    // The game can be moved: there is another place, and it can leave this one.
    readonly property bool movable: reader.loaded && settings.locations.length > 1 && !notAdmin && record.available !== false
                                    && !settings.stuck(record.location ?? "")
    // The fact rows in order, `value` the words, `warn` the value in `warningText` and `opens` a row that A does something on.
    readonly property var facts: {
        const rows = [{ key: "stored", label: qsTr("Stored on"), value: driveName, opens: movable }]
        if (isSet) {
            rows.push({ key: "discs", label: qsTr("Discs"), value: String(record.discs ?? 1) })
            rows.push({ key: "files", label: qsTr("Files"), value: String(members.length) })
        } else {
            rows.push({ key: "file", label: qsTr("File"), value: members.length > 0 ? baseName(members[0].name) : "—" })
        }
        rows.push({ key: "match", label: qsTr("Matched as"), value: identified ? (record.title ?? "") : qsTr("No match"), warn: !identified })
        rows.push({ key: "size", label: qsTr("Size"), value: Format.bytes(totalBytes) })
        rows.push({ key: "region", label: qsTr("Region"), value: record.region ?? "—" })
        rows.push({ key: "added", label: qsTr("Added"), value: addedText() })
        rows.push({ key: "fingerprint", label: qsTr("Fingerprint"), value: fingerprint() })     // last: it may take a whole row
        return rows
    }
    readonly property string factKeys: reader.loaded ? facts.map(f => f.key).join("|") : ""

    // The caption over the buttons for a refused Delete: the page's own words for what it knows, else the frame's.
    // A refused read of a game already shown has one sentence of its own (`refusalText`; the record stays).
    readonly property var refusalWords: ({
        "not-found": qsTr("This game is gone from the library."),
        "not-allowed": qsTr("Only an admin can fix a match or delete a game."),
        "unavailable": connectDrive
    })
    readonly property string connectDrive: qsTr("Connect this game's drive.")
    // A refused Play has its own words: its "not-found" is the console's Games not holding the game (yet), its
    // "not-allowed" a profile that may not play from here; "no-app" no installed app plays this game, neither one of its
    // system nor a port made for it (ADR-048 A31), and "unavailable" a member's drive is absent (the shell answers both and
    // shows nothing itself); "failed" is the shell not starting a game now. A "no-app" the page's own status line already
    // says is no caption too.
    readonly property var playWords: ({
        "not-found": qsTr("Games doesn't list this game yet. Try again in a moment."),
        "not-allowed": qsTr("This profile can't start games from here."),
        "no-app": qsTr("No app on this console plays %1 games yet.").arg(page.library.systemName(page.record.system ?? "")),
        "unavailable": connectDrive,
        "failed": qsTr("The console can't start this game now. Try again.")
    })
    readonly property string refusalText: starting.problem !== "" ? (starting.problem === "no-app" && noApp ? "" : refusalCaption(starting.problem, playWords))
        : refusal !== "" ? requestCaption(removal, refusalWords)
        : !reader.stale ? ""
        : reader.status === "not-allowed" ? refusalCaption(reader.status, {})
        : qsTr("This page may be out of date. Open the game again to update it.")

    // The whole screen is the page's. The bar is in the way of a scrolled column, and of a cover or a line that starts at its
    // height (from 125 %).
    ownScreen: ready
    barShown: viewport.offset === 0 && Math.min(header.textTop, header.coverTop) >= barRect.y + barRect.height

    // The system the record said last: a match fixed to another system changes which apps play the game.
    property string readSystem: ""

    onVisibleChanged: settings?.follow(page, visible)       // the app's object may be gone first when the whole app is torn down
    onOnScreenChanged: {
        if (onScreen && reader.stale && reader.call === 0)
            reader.reload()
    }

    // ---- the actions ----

    // A caption is of the last try: a new one clears what the others came to.
    function forgetTries() {
        removal.problem = ""
        starting.problem = ""
        moveSheet?.forget()
    }

    function askDelete() {
        if (removal.open) {
            refuse()
            return
        }
        forgetTries()
        removal.begin(RomsManage.deleteEntries([entryId]))
    }

    function askPlay() {
        if (starting.open) {
            refuse()
            return
        }
        forgetTries()
        starting.begin(RomsManage.play(entryId))
    }

    // A button that is not dimmed was accepted.
    function act(key) {
        if (key === "play")
            askPlay()
        else if (key === "fix")
            openFix()
        else if (key === "delete")
            askDelete()
    }

    // An Accept that does nothing (a dimmed button, a second Delete while its request is open): the cue; the reason is a
    // status line on the page.
    function refuse() {
        Sfx.error()
        refused()
    }

    // The Fix match sheet. A non-admin's button is dimmed and an unread game's too: the header never accepts it, so only a button
    // that is alive gets here.
    function openFix() {
        fixSlot.active = true
        fixSheet?.open()
    }

    // Choose where, for this game.
    function openMove(row) {
        forgetTries()
        moveSlot.active = true
        moveSheet?.open(row)
    }

    // The files of the set, one name per line, in the Text sheet.
    function openFiles() {
        sheetSlot.active = true
        filesSheet?.open()
    }

    // A fact: half the page's width, or all of it when its value needs that (the fingerprint; the other values may be names of any
    // length, which are elided). Stored on has a row of its own, 1200 u.
    component FactRow: SettingRow {
        required property string modelData
        required property int index
        property real area: 0        // the page's width
        readonly property real half: (area - Theme.spaceM * u) / 2
        readonly property bool stored: modelData === "stored"
        readonly property bool wide: stored || (modelData === "fingerprint" && !holdsValue(half))
        width: stored ? Math.min(1200 * u, area) : wide ? area : half        // token-ok: component-local, 04 §5.18 "A game"
    }

    // ---- focus: a row of the three buttons, the facts two by two under them, the Files block last when it is a stop ----

    // The button the focus left for a row below, where Up returns.
    property int lastButton: 0
    // The index of the fact that has the focus, -1 when none (A does nothing there; the column scrolls to Details).
    property int factFocus: -1
    // Where the column scrolls to is the last stop that took the focus, "buttons", "fact" or "files", and stays so while the
    // focus is away for a while: the Text sheet takes it from the Files block and gives it back, and the column must not
    // glide to the top and back behind it (04 "Text sheet").
    property string scrollStop: "buttons"
    property int lastFact: 0
    // Where each fact stands: two in a row, but one whose value is only whole in a full-width row has a row of its own.
    readonly property var factPlaces: {
        const places = []
        let row = 0, column = 0
        for (let i = 0; i < factRepeater.count; ++i) {
            const wide = (factRepeater.itemAt(i) as FactRow)?.wide ?? false
            if (column === 2 || (wide && column > 0)) {
                ++row
                column = 0
            }
            places.push({ row: row, column: column })
            column += wide ? 2 : 1
        }
        return places
    }
    readonly property int factRows: factPlaces.length > 0 ? factPlaces[factPlaces.length - 1].row + 1 : 0
    readonly property bool factInLastRow: factPlaces[lastFact]?.row === factRows - 1
    // What the column puts at the top of the view for the focus: the Files block's heading while it is one, the Details
    // heading for a fact, and for the last row of facts the Files heading when the block is only listed (its rows lie below
    // the facts and would never be seen: the column then stops at its end); the buttons: the top. The stop itself always stays
    // in view (GlideColumn.focusStop).
    readonly property Item scrollTarget: scrollStop === "files" ? filesSection
        : scrollStop === "buttons" ? null
        : factInLastRow && filesSection.visible && !filesStop ? filesSection : details

    // The keys the Repeater builds a fact row for; replaced only when the keys change (a set that drops to one file has other
    // rows), and then the focus a fact had goes to the row that stands in its place, never to nothing.
    property var factModel: []
    function syncFacts() {
        const had = factFocus >= 0
        const index = factFocus
        const key = had ? factModel[index] : ""
        factModel = factKeys !== "" ? factKeys.split("|") : []
        if (!had)
            return
        const same = factModel.indexOf(key)
        factRepeater.itemAt(same >= 0 ? same : Math.min(index, factModel.length - 1))?.forceActiveFocus()
    }
    onFactKeysChanged: syncFacts()

    // The rows of focus stops now on the page.
    function stopRows() {
        const rows = []
        const buttons = header.actionItems()
        if (buttons.length > 0)
            rows.push(buttons)
        for (let row = 0; row < factRows; ++row)
            rows.push(factPlaces.map((p, i) => p.row === row ? factRepeater.itemAt(i) : null).filter(f => f))
        if (filesStop)
            rows.push([filesBlock])
        return rows.filter(r => r.length > 0)
    }

    // Left and Right along a row, Up and Down between rows (the column of the stop is kept as far as the row goes; Up to the
    // buttons returns to the one the focus left). False: not the page's (no stop has the focus, or Up from the buttons, which
    // is the frame's: the tab pill).
    function moveFocus(dx, dy) {
        const rows = stopRows()
        const r = rows.findIndex(row => row.some(stop => stop.activeFocus))
        if (r < 0)
            return false
        const c = rows[r].findIndex(stop => stop.activeFocus)
        let to = null
        if (dy !== 0) {
            const next = r + dy
            if (next < 0)
                return false
            if (next < rows.length)
                to = next === 0 ? (rows[0][lastButton] ?? rows[0][0]) : rows[next][Math.min(c, rows[next].length - 1)]
        } else {
            to = rows[r][c + dx] ?? null
        }
        if (to) {
            Sfx.navigate()
            to.forceActiveFocus()
        }
        return true
    }

    // Where the page puts the focus first: Play.
    function updateFirstStop() {
        firstStop = header.actionItems()[0] ?? null
    }

    // The Files block is no stop any more (a member went, or a smaller UI size) while the focus was on it: the focus goes back to its button.
    onFilesStopChanged: {
        if (!filesStop && filesBlock.activeFocus)
            (factRepeater.itemAt(factRepeater.count - 1) ?? header.actionItems()[lastButton])?.forceActiveFocus()
        focusStopChanged()
    }

    Connections {
        target: RomsManage

        // The collection changed: a refusal on screen was of the state before. That nothing had to be moved stays: the change
        // is what made it so.
        function onEntriesChanged() {
            removal.problem = ""
            starting.problem = ""
            if (page.moveSheet !== null && !page.moveSheet.shown)
                page.moveSheet.forgetRefusal()
        }

        function onDeleteEntriesFinished(call, status, request) {
            removal.answer(call, status, request)
        }

        function onPlayFinished(call, status, request) {
            starting.answer(call, status, request)
        }
    }

    RomEntry {
        id: reader
        entryId: page.entryId
        onRecordChanged: {
            if (!record)
                return
            page.title = record.title
            if (page.readSystem !== "" && record.system !== page.readSystem)
                hasApp.reload()
            page.readSystem = record.system
        }
        onGoneChanged: {
            if (gone)
                page.popRequested()
        }
    }

    // Whether an installed app plays the game: one call when the page is shown, not one per card (ADR-048 A31).
    RomAnswer {
        id: hasApp
        ask: () => RomsManage.hasApp(page.entryId)
        shown: page.onScreen
        // An app plays the game: the refusal that said there was none is stale. Only an "ok" says so, and not the read that
        // the refusal itself asked for: the two then disagree, and the player still has to see why Play started nothing.
        onAnswerChanged: {
            const own = page.checkingNoApp
            page.checkingNoApp = false
            if (!own && answer.status === "ok" && answer.hasApp && starting.problem === "no-app")
                starting.problem = ""
        }
    }

    // Play: the shell starts the game (or opens its picker); "ok" leaves the page as it is.
    RomRequest {
        id: starting
        onProblemChanged: {
            if (problem === "no-app") {
                page.checkingNoApp = true
                hasApp.reload()
            }
        }
    }

    RomRequest {
        id: removal
        onOutcome: status => {
            if (status === "ok")
                page.popRequested()
        }
        onProblemChanged: {
            if (problem === "not-allowed")
                page.settings.notAdmin = true       // the door's only way to say the profile is no admin
            else if (problem === "not-found")
                page.popRequested()
        }
    }

    Component.onCompleted: {
        updateFirstStop()
        syncFacts()
    }

    // The game's cover behind the whole screen, softened; more so while a block under the header has the focus.
    PageArtwork {
        id: artwork
        objectName: "gameArtwork"
        parent: page.ground ?? page
        anchors.fill: parent
        visible: page.visible && page.ready
        u: page.u
        cover: header.coverPicture
        textRight: page.bleedSide + header.textRight
        textTop: header.textTop
        coverBottom: header.coverBottom
        blockFocused: page.scrollStop !== "buttons"
    }

    GlideColumn {
        id: viewport
        objectName: "gameViewport"
        columnName: "gameColumn"
        u: page.u
        bleedSide: page.bleedSide
        bleedTop: page.bleedTop
        bleedBottom: page.bleedBottom
        shadeBottom: Theme.spaceXxl * page.u     // HintShade starts this far above the content's end
        safeTop: page.safeTop
        scrollTo: page.scrollTarget
        focusStop: page.scrollStop === "files" ? filesBlock : page.scrollStop === "fact" ? factRepeater.itemAt(page.lastFact) : null

        Keys.onPressed: event => {
            const dx = event.key === Qt.Key_Left ? -1 : event.key === Qt.Key_Right ? 1 : 0
            const dy = event.key === Qt.Key_Up ? -1 : event.key === Qt.Key_Down ? 1 : 0
            if (dx !== 0 || dy !== 0)
                event.accepted = page.moveFocus(dx, dy)
        }

        GameHeader {
            id: header
            objectName: "gameHeader"
            width: parent.width
            u: page.u
            topEdge: page.safeTop + Theme.spaceM * page.u
            shadeTop: viewport.viewHeight
            overlay: page.barFocused ? Qt.rect(page.barRect.x - page.bleedSide, page.barRect.y + viewport.offset, page.barRect.width, page.barRect.height)
                                     : Qt.rect(0, 0, 0, 0)

            itemId: page.entryId
            title: page.title
            game: true
            art: ({ cover: RomsManage.artUrl(page.entryId, page.record.art ?? "") })
            badges: [
                { name: "gameUnavailable", shown: page.unavailable, text: qsTr("Unavailable", "A game's badge: some of its files are not connected") },
                { name: "gameUnidentified", shown: reader.loaded && !page.identified, kind: "warning", text: qsTr("Not identified") }
            ]
            facts: page.headerFacts()
            actions: [
                { key: "play", name: "gamePlay", text: qsTr("Play"), primary: true, dimmed: !reader.loaded || page.unavailable || page.noApp },
                { key: "fix", name: "gameFix", text: qsTr("Fix match…"), dimmed: !reader.loaded || page.notAdmin },
                { key: "delete", name: "gameDelete", text: qsTr("Delete…"), dimmed: !reader.loaded || page.notAdmin || page.away }
            ]
            // The latest two show: why Play is dimmed and what was refused last come after what is always so.
            status: [
                { name: "gameAdminOnly", shown: page.notAdmin && page.refusal !== "not-allowed", text: qsTr("Only an admin can fix a match or delete a game.") },
                { name: "gameNoApp", shown: reader.loaded && page.noApp, text: page.playWords["no-app"] },
                { name: "gameMissing", shown: page.unavailable, tone: "warning", text: page.missingLine() },
                { name: "gameRefusal", shown: page.refusalText !== "", tone: "error", text: page.refusalText }
            ]

            onActionAccepted: key => page.act(key)
            onActionBlocked: page.refuse()
            onActionFocused: item => {
                const at = header.actionItems().indexOf(item)
                if (at >= 0) {
                    page.lastButton = at
                    page.scrollStop = "buttons"
                }
            }
        }

        GlideBlock {
            id: details
            objectName: "gameDetails"
            u: page.u
            heading: qsTr("Details")
            rows: page.factModel.map((key, i) => factRepeater.count > i ? factRepeater.itemAt(i) : null).concat([moveLine])
            visible: reader.loaded

            Item {
                id: factArea
                width: parent.width
                // Stored on stands clear of the facts while it is a pill, and so does its line.
                readonly property real storedGap: page.movable || moveLine.visible ? Theme.spaceM * page.u : 0
                // What stands between Stored on and the facts under it.
                readonly property real underStored: (moveLine.visible ? moveLine.height : 0) + storedGap
                height: page.factRows * Theme.rowHeight * page.u + underStored

                Text {
                    id: moveLine
                    objectName: "gameMoveLine"
                    readonly property var news: page.moveSheet?.news ?? null
                    y: Theme.rowHeight * page.u
                    width: Math.min(1200 * page.u, parent.width)       // token-ok: as wide as Stored on, 04 §5.18 "A game"
                    visible: news !== null
                    topPadding: Theme.spaceXs * page.u
                    leftPadding: Theme.spaceL * page.u
                    rightPadding: Theme.spaceL * page.u
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    text: news?.text ?? ""
                    color: news?.color ?? Theme.text
                    font.pixelSize: Theme.typeCaption * page.u
                }

                Repeater {
                    id: factRepeater
                    model: page.factModel

                    delegate: FactRow {
                        id: fact
                        area: details.width
                        readonly property var place: page.factPlaces[index] ?? ({ row: 0, column: 0 })
                        readonly property var shown: page.facts.find(f => f.key === modelData) ?? ({})
                        objectName: "gameFact_" + modelData
                        x: place.column * (half + Theme.spaceM * page.u)
                        y: place.row * height + (place.row > 0 ? factArea.underStored : 0)
                        u: page.u
                        kind: shown.opens === true ? "page" : "info"
                        ruleBelow: true
                        label: shown.label ?? ""
                        value: shown.value ?? ""
                        valueColor: shown.warn === true ? Theme.warningText : Theme.text
                        onActivated: page.openMove(fact)
                        onActiveFocusChanged: {
                            if (activeFocus) {
                                page.factFocus = fact.index
                                page.lastFact = fact.index
                                page.scrollStop = "fact"
                            } else if (page.factFocus === fact.index) {
                                page.factFocus = -1
                            }
                        }
                    }
                }
            }
        }

        GlideBlock {
            id: filesSection
            objectName: "gameFiles"
            u: page.u
            heading: qsTr("Files in this set")
            visible: reader.loaded && page.isSet

            SettingControl {
                id: filesBlock
                objectName: "gameFilesBlock"
                width: parent.width
                height: filesContent.height + 2 * Theme.spaceL * page.u
                u: page.u
                label: qsTr("Files in this set")
                labelVisible: false
                flat: true
                cornerRadius: Theme.radiusM * page.u
                hintKind: "info"
                enabled: page.filesStop
                accessibleValue: page.members.map(m => page.baseName(m.name)).join(", ")
                onActiveFocusChanged: {
                    if (activeFocus)
                        page.scrollStop = "files"
                }

                Keys.onReturnPressed: event => ControlState.once(event, page.openFiles)
                Keys.onEnterPressed: event => ControlState.once(event, page.openFiles)

                Column {
                    id: filesContent
                    x: Theme.spaceL * page.u
                    y: Theme.spaceL * page.u
                    width: filesBlock.width - 2 * Theme.spaceL * page.u
                    spacing: Theme.spaceS * page.u

                    Grid {
                        width: parent.width
                        columns: 2
                        columnSpacing: Theme.spaceM * page.u
                        rowSpacing: Theme.spaceS * page.u

                        Repeater {
                            model: page.members.slice(0, page.shownMembers)

                            delegate: Item {
                                id: memberRow
                                required property var modelData
                                required property int index
                                readonly property bool isMissing: page.missing.includes(modelData.name)
                                objectName: "gameMember_" + index
                                width: (parent.width - Theme.spaceM * page.u) / 2
                                height: 40 * page.u         // token-ok: component-local, 04 §5.6 "Game page" (a line of typeBody)

                                Text {
                                    objectName: "gameMemberName_" + memberRow.index
                                    width: Math.min(520 * page.u, parent.width - memberSize.width - Theme.spaceM * page.u)     // token-ok: component-local, 04 §5.6 "Game page"
                                    height: parent.height
                                    verticalAlignment: Text.AlignVCenter
                                    textFormat: Text.PlainText
                                    elide: Text.ElideMiddle
                                    color: Theme.text
                                    font.pixelSize: Theme.typeBody * page.u
                                    text: page.baseName(memberRow.modelData.name)
                                }
                                Text {
                                    id: memberSize
                                    objectName: "gameMemberSize_" + memberRow.index
                                    anchors.right: parent.right
                                    height: parent.height
                                    verticalAlignment: Text.AlignVCenter
                                    textFormat: Text.PlainText
                                    color: memberRow.isMissing ? Theme.warningText : Theme.text
                                    font.pixelSize: Theme.typeBody * page.u
                                    text: memberRow.isMissing ? qsTr("Missing") : Format.bytes(memberRow.modelData.size)
                                }
                            }
                        }
                    }

                    Text {
                        objectName: "gameFilesMore"
                        visible: page.filesCut
                        height: visible ? 40 * page.u : 0       // token-ok: component-local, 04 §5.6 "Game page" (a line of typeBody)
                        verticalAlignment: Text.AlignVCenter
                        textFormat: Text.PlainText
                        color: Theme.text
                        font.pixelSize: Theme.typeBody * page.u
                        font.weight: Theme.weightDemiBold
                        text: qsTr("And %n more: A shows all", "A set's files: how many are not listed, and what Accept does on the block", Math.max(0, page.members.length - page.shownMembers))
                    }
                }
            }
        }
    }

    // The Fix match sheet (RomFixSheet), in the same layer, built on its first opening.
    Loader {
        id: fixSlot
        parent: page.overlay ?? page
        anchors.fill: parent
        active: false
        sourceComponent: Component {
            RomFixSheet {
                objectName: "gameFixSheet"
                u: page.u
                entryId: page.entryId
                record: page.record
                library: page.library
                systemName: id => page.library.systemName(id)
                fileName: page.members.length > 0 ? page.baseName(page.members[0].name) : ""
                refusal: problem === "duplicate" ? page.twinSentence(twinTitle) : page.refusalCaption(problem, page.refusalWords)
                onProblemChanged: {
                    if (problem === "not-allowed")
                        page.settings.notAdmin = true      // the door's only way to say the profile is no admin
                    else if (problem === "not-found")
                        page.popRequested()
                }
            }
        }
    }

    // Choose where (RomMoveSheet), in the same layer, built on its first opening.
    Loader {
        id: moveSlot
        parent: page.overlay ?? page
        anchors.fill: parent
        active: false
        sourceComponent: Component {
            RomMoveSheet {
                objectName: "moveSheet"
                u: page.u
                host: page
                settings: page.settings
                what: ({ filter: { ids: [page.entryId] }, count: 1, name: page.title, system: "", bytes: page.totalBytes, from: page.record.location ?? "" })
                needFor: () => page.totalBytes
            }
        }
    }

    // The Text sheet with every file name (04 §5), in the frame's layer over everything, built on its first opening.
    Loader {
        id: sheetSlot
        parent: page.overlay ?? page
        anchors.fill: parent
        active: false
        sourceComponent: Component {
            TextSheet {
                objectName: "gameFilesSheet"
                u: page.u
                title: page.title
                description: page.members.map(m => page.baseName(m.name)).join("\n")
            }
        }
    }
}
