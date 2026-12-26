pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// Settings -> Storage. First "This console" (T-196): how full the console's own storage is (the
// free space with a usage bar, then what the apps and games take and the rest ("Other"; with the
// profile data known, "Profile data" and "System");
// Storage.internal, from Devices1.Storage.GetSystemUsage). Then one row per volume (USB drives,
// and an internal disk mounted outside the system paths) with its filesystem and "x GB free of y GB".
// A mounted removable drive has several actions and none main (RUY-1178, 02 section 1.7), so Accept on its
// row opens its Options menu (`Page.surfaceOptions` is `surfaceOptions` below; Start does too):
// "Packages on this drive" (RUY-98: the list of .play packages on that drive, `packagesRequested`,
// Install from USB; only while ruya-play is there, RUY-809), "Rescan" and, after a divider, "Eject".
// The menu closes when the drive is ejected or unplugged. The console's own disk is a fact row (kind "info",
// no hint for A, RUY-1233); on a drive whose filesystem is not supported it says why it can't be used (hint "A Why", RUY-1225).
//
// Under each mounted removable volume (T-331) come the rows of what RuyaOS finds on it, in the
// style of "This console": "Scanning…" while the service walks the drive, then one row per
// category (Games, Backups, ...) with its size, "Other" for the rest, or the one line "Nothing
// from RuyaOS on this drive"; a partial result reads "at least". The scan (Storage.scan) starts
// when the pane is shown, one drive at a time (the focused drive first), and is cancelled when the
// pane hides or the drive is ejected. "Rescan" in the drive's menu walks the drive again (what
// was written since changed no property the service watches); it does nothing while that drive
// scans, and the menu says so. A scan refused as busy (another client scans) is asked again after
// 1.5, 3, 6, then every 10 s. Rows are updated in place, so focus stays on its row.
//
// Games on a drive (RUY-2296, 02 section 1.12, 04 section 5.18): a drive can hold games, and GameDrives knows which do. Such a
// drive stands first, with what the library has on it in place of the scan's number, its running check ("Looking for games",
// a bar) and, when that did not add something, a row that opens the result. One that is not connected keeps its row, after
// the connected ones: its one action, "Stop using…", is A. The drive's menu has "Use for games…", or "Look for new games" /
// "Stop looking" and "Stop using for games…", and its note says why a drive can't be used. A guest sees none of it.
// GameDriveCard asks (an admin's PIN too), GameDrives calls.
//
// The service only reads names and sizes: nothing on a volume is opened or run from here.
// Everything goes through the Storage singleton (org.ruyaos.Devices1.Storage); sizes come from
// Storage.formatBytes. The "safe to remove" and "drive inserted" toasts are in ToastLayer.
SettingsPane {
    id: pane

    // Install from USB, for the drive (RUY-98): the page of the .play packages on that drive.
    signal packagesRequested(string drive)

    grouped: true              // "Drives" stands close over a drive at a big UI size, which keeps that out of the hint shade

    property Item overlay      // where the card, its PIN pad and the result sheet are parented

    readonly property var internal: Storage.internal

    // Less than this much free and the usage bar turns to the warning colour.
    readonly property real lowFreeFraction: 0.10

    // The profile data is unknown today (the profile homes are 0700 users' directories the service
    // cannot read): the rest is then shown as one row, "Other".
    function dataKnown() {
        return internal.dataBytes >= 0
    }

    function internalKnown() {
        return internal.valid && internal.totalBytes > 0 && internal.freeBytes >= 0
    }

    // The part of the disk that is used, 0..1; 0 while it is not known.
    function usedFraction() {
        return internalKnown() ? Math.min(1, Math.max(0, 1 - internal.freeBytes / internal.totalBytes)) : 0
    }

    function isLow() {
        return internalKnown() && internal.freeBytes / internal.totalBytes < lowFreeFraction
    }

    function freeText() {
        return internalKnown()
            ? GameDriveText.room(internal.freeBytes, internal.totalBytes)
            : "—"
    }

    // A size that may not be known (-1): a dash until it is.
    function sizeText(bytes) {
        return bytes >= 0 ? Storage.formatBytes(bytes) : "—"
    }

    // A setting row with a bar before its value while `fraction` is 0 or more.
    component UsageRow: SettingRow {
        id: usage
        property real fraction: -1      // used or done part, 0..1; -1: no bar
        property bool barShown: fraction >= 0
        property bool low               // turns the bar to the warning colour
        property real barWidth: 260
        readonly property color fillColor: low ? Theme.warningText : Theme.text
        innerRoom: barShown ? barWidth + Theme.spaceM : 0

        Loader {
            active: usage.barShown
            anchors {
                right: parent.right
                // `trailingWidth` counts the bar, and the value with the `spaceS` a label keeps to it.
                rightMargin: usage.trailingWidth + (Theme.spaceL - usage.innerRoom + (usage.value === "" ? 0 : Theme.spaceM - Theme.spaceS)) * usage.u
                verticalCenter: parent.verticalCenter
            }
            sourceComponent: ProgressBar {
                objectName: "usageTrack"
                fillName: "usageFill"
                width: usage.barWidth * usage.u
                u: usage.u
                value: usage.fraction
                fillColor: usage.fillColor
            }
        }
    }

    // One flat list of the rows under "Drives", in display order: per volume its row and the rows of
    // its scan. Rows are matched by `rowKey` and updated in place, so focus
    // stays on a row when the list is re-published (free space changed) or a scan reports.
    ListModel { id: rowModel }

    // The name of a category of the service (Devices1.Storage.GetVolumeScan); "" for a key this
    // shell does not know, which then counts as "Other".
    function categoryName(key) {
        switch (key) {
        case "games": return qsTr("Games")
        case "backups": return qsTr("Backups")
        case "captures": return qsTr("Captures")
        case "packages": return qsTr("Packages")
        case "pictures": return qsTr("Pictures")
        case "reports": return qsTr("System reports")
        }
        return ""
    }

    // A size from a scan: "at least" when the walk could not see everything.
    function scanSize(bytes, partial) {
        const text = Storage.formatBytes(bytes)
        return partial ? qsTr("at least %1").arg(text) : text
    }

    // A row under a drive's own; `more` sets what is another for this one.
    function subRow(drive, sub, name, value, more) {
        return Object.assign({ rowKey: "scan:" + drive.key + ":" + sub, entryKind: "scan", sub: sub, volId: drive.id, locId: drive.location,
                               name: name, valueText: value, briefName: "", briefDetail: "", fraction: -1, removable: true, mounted: true }, more ?? {})
    }

    // The rows of the games on a drive: what is on its way, what the library has there, what was not added.
    function gameRows(drive) {
        const rows = []
        const asking = GameDrives.asking(drive.id)
        const check = GameDrives.check(drive.location)
        const running = check !== null && check.state === "running"
        if (running)
            rows.push(subRow(drive, "check", qsTr("Looking for games"), qsTr("%1 %").arg(check.percent), { fraction: check.percent / 100 }))
        else if (asking?.how === "look")
            rows.push(subRow(drive, "check", qsTr("Looking for games"), "", { fraction: 0 }))
        else if (asking && !asking.held)    // a card that waits for it says so itself
            rows.push(subRow(drive, "check", qsTr("Setting up…"), ""))
        const record = GameDrives.record(drive.location)
        const count = GameDriveText.gamesOn(record)
        if (record)
            rows.push(subRow(drive, "cat:games", qsTr("Games"), GameDriveText.holds(record),
                             count > 0 ? { briefName: qsTr("%n game(s)", "", count), briefDetail: Storage.formatBytes(record.bytes ?? 0) } : {}))
        const result = running || !drive.connected ? null : GameDrives.result(drive.location)
        if (result && result.status === "failed")
            rows.push(subRow(drive, "result", qsTr("The search did not finish"), "", { briefName: qsTr("Search", "Noun: the search for games on a drive"), briefDetail: qsTr("Not finished") }))
        else if (result)
            rows.push(subRow(drive, "result", qsTr("%n game(s) were not added", "", result.problems), "",
                             { briefName: qsTr("%n game(s)", "", result.problems), briefDetail: qsTr("Not added") }))
        return rows
    }

    // The rows of one volume's scan. Of a drive with games the library's number stands above them (`counted`).
    function scanRows(drive, counted) {
        const e = Storage.scans[drive.id]
        const row = (sub, name, value) => subRow(drive, sub, name, value)
        // A refusal other than "busy" (another scan runs; asked again soon) is final for now.
        const refused = e && e.status !== "" && e.status !== "busy"
        if (!e || (e.state !== "done" && e.state !== "failed" && !refused))
            return [row("wait", qsTr("Scanning…"), "")]
        if (e.state === "failed" || refused)
            return [row("failed", qsTr("Could not read this drive"), qsTr("Plug it in again"))]
        const rows = []
        let other = e.otherBytes
        for (const c of e.categories) {
            const name = categoryName(c.key)
            if (name === "")
                other += c.bytes             // a category this shell does not know
            else if (!counted || c.key !== "games")
                rows.push(row("cat:" + c.key, name, scanSize(c.bytes, e.partial)))
        }
        if (other > 0 && (rows.length > 0 || counted))
            rows.push(row("other", qsTr("Other"), scanSize(other, e.partial)))
        // A partial walk may simply not have got to it yet.
        if (rows.length === 0 && !counted)
            rows.push(row("none", e.partial ? qsTr("Nothing found so far") : qsTr("Nothing found here"), ""))
        return rows
    }

    // The key a drive's rows have, by its volume's id and by its location's: the same drive keeps its rows when it starts to
    // hold games, goes away and comes back, though it has only one of the two then. Made again with every list of rows. A key
    // is never made of an id: the next drive can have the volume id of one that is away and keeps its row.
    property var driveKeys: ({})
    property int keysMade: 0
    function newKey() {
        keysMade += 1
        return String(keysMade)
    }

    // The drives in the order they are shown: with games and connected, with games and away, the others.
    function shownDrives() {
        const drive = (id, location, volume) => ({ key: driveKeys[location] ?? driveKeys[id] ?? newKey(),
                                                   id: id, location: location, volume: volume, connected: volume?.mounted ?? false })
        const all = Storage.volumes.map(v => drive(v.id, GameDrives.locationOn(v.id), v))
        const away = GameDrives.away().map(l => drive("", l.id, null))
        const list = all.filter(d => d.location !== "").concat(away, all.filter(d => d.location === ""))
        const keys = {}
        const used = new Set()
        for (const d of list) {
            if (used.has(d.key))            // the key of a drive that is another one now
                d.key = newKey()
            used.add(d.key)
            if (d.id !== "")
                keys[d.id] = d.key
            if (d.location !== "")
                keys[d.location] = d.key
        }
        driveKeys = keys
        return list
    }

    function desiredRows() {
        const out = []
        for (const d of shownDrives()) {
            const v = d.volume
            const row = { rowKey: "drive:" + d.key, sub: "", volId: d.id, locId: d.location, briefName: "", briefDetail: "", fraction: -1 }
            // Under a drive with games that can't be played now: away, or ejected and still listed.
            const plugIn = GameDriveText.gamesOn(GameDrives.record(d.location)) > 0 ? qsTr("Plug it in to play them", "Under a drive with games that is not connected") : ""
            if (v)
                out.push(Object.assign(row, { entryKind: "volume", name: v.label, removable: v.removable, mounted: v.mounted,
                                              briefDetail: d.location !== "" && !v.mounted ? plugIn : volumeBrief(v.filesystem, v.mounted, v.readOnly, v.freeBytes),
                                              valueText: volumeValue(v.filesystem, v.mounted, v.readOnly, v.freeBytes, v.sizeBytes) }))
            else
                out.push(Object.assign(row, { entryKind: "away", name: driveLabel(d.location), removable: true, mounted: false,
                                              briefDetail: plugIn, valueText: qsTr("Not connected") }))
            const games = gameRows(d)
            out.push(...games)
            if (v && v.removable && v.mounted)
                out.push(...scanRows(d, games.some(r => r.sub === "cat:games")))
        }
        return out
    }

    // The name of a drive with games: its label now, or the one it had when it was added.
    function driveLabel(location) {
        return GameDriveText.driveName(GameDrives.record(location)?.name)
    }

    function syncRows() {
        // Where focus is now, to put it on a neighbour if its row goes away (Eject, or a drive that is unplugged
        // while its menu is open: SettingsPane.focusedRowIndex follows the row then).
        const before = pane.focusedRowIndex()
        const list = desiredRows()
        for (let i = rowModel.count - 1; i >= 0; --i) {
            const key = rowModel.get(i).rowKey
            if (!list.some(r => r.rowKey === key))
                rowModel.remove(i)
        }
        for (let i = 0; i < list.length; ++i) {
            let at = -1
            for (let j = 0; j < rowModel.count; ++j) {
                if (rowModel.get(j).rowKey === list[i].rowKey) {
                    at = j
                    break
                }
            }
            if (at < 0) {
                rowModel.insert(i, list[i])
            } else {
                rowModel.set(at, list[i])
                if (at !== i)
                    rowModel.move(at, i, 1)
            }
        }
        // (Qt.callLater keeps only the newest arguments of a pending call: a second sync after the
        // focused row went must not cancel the refocus the first one asked for.)
        if (before >= 0)
            Qt.callLater(pane.refocusNear, before)
        // Rows created or removed: lay them out now, so the view follows the focused row (SettingsPane.reflow).
        reflow()
    }

    // The scan: one drive at a time, the one with the focus first, then the others. A drive is asked
    // for when it has no result yet (or was cancelled); `scanPending` is the one asked for whose first
    // reply has not come, so no second is asked meanwhile.
    property string scanPending

    function scanRunning() {
        return scanPending !== "" || Object.values(Storage.scans).some(e => e.state === "running")
    }

    function needsScan(id, retryBusy) {
        const e = Storage.scans[id]
        if (!e)
            return true
        if (e.status === "busy")
            return retryBusy
        return e.status === "" && (e.state === "cancelled" || e.state === "idle")
    }

    function focusedVolume() {
        const row = focusableRows().find(r => r.activeFocus)
        return row && row.volId ? row.volId : ""
    }

    function pumpScan(retryBusy) {
        if (!visible || scanRunning())
            return
        const first = focusedVolume()
        const wanted = Storage.volumes.filter(v => v.removable && v.mounted && v.id !== ejectingId && needsScan(v.id, retryBusy))
        wanted.sort((a, b) => (b.id === first) - (a.id === first))
        if (wanted.length > 0) {
            scanPending = wanted[0].id
            Storage.scan(wanted[0].id)
        }
    }

    // The pane left the screen: stop walking the drives.
    function stopScans() {
        for (const id of Object.keys(Storage.scans)) {
            if (Storage.scans[id].state === "running")
                Storage.cancelScan(id)
        }
        if (scanPending !== "") {
            Storage.cancelScan(scanPending)
            scanPending = ""
        }
    }

    // Rescan (in the drive's menu): writes that change no property of the volume leave a finished result looking
    // fresh to the service, so one call (ScanVolume with force) drops it and walks again. Nothing
    // while that drive is being scanned already (the menu's note says so).
    function rescanBlocked(id) {
        const e = Storage.scans[id]
        return id === ejectingId || scanPending === id || (e !== undefined && e.state === "running")
    }

    function rescan(id) {
        if (rescanBlocked(id))
            return
        if (scanPending === "")         // another drive's first reply is still awaited: leave it
            scanPending = id
        Storage.rescan(id)
    }

    // A refused scan ("busy": another client scans) is asked again after a growing wait, so the
    // service is not asked every 1.5 s for as long as the other scan lasts (1.5, 3, 6, then 10 s).
    property var busyDelays: [1500, 3000, 6000, 10000]
    property int busyStep: 0
    readonly property int busyRetryInterval: busyRetry.interval
    Timer {
        id: busyRetry
        interval: pane.busyDelays[0]
        onTriggered: {
            pane.busyStep++
            pane.pumpScan(true)
        }
    }

    // Free space changes without a signal: read the numbers whenever this pane is shown (each time
    // its category is selected, T-349), not once when the pane is built.
    onVisibleChanged: {
        followDrives()
        if (visible) {
            Storage.refreshInternal()
            pumpScan(false)
        } else {
            busyRetry.stop()
            busyStep = 0
            stopScans()
        }
    }

    // Which drives hold games is read while the pane shows (GameDrives).
    property bool following: false
    function followDrives() {
        if (following === visible)
            return
        following = visible
        if (following) {
            GameDrives.follow()
            syncRows()                      // what is known already
        } else {
            GameDrives.unfollow()
        }
    }
    Component.onDestruction: if (following) GameDrives.unfollow()

    Component.onCompleted: {
        followDrives()
        syncRows()
        if (visible) {
            Storage.refreshInternal()
            pumpScan(false)
        }
    }

    function labelOf(id) {
        const v = Storage.volumes.find(x => x.id === id)
        return v ? v.label : ""
    }

    // The single mapping from a service status to text.
    function statusText(status, label) {
        switch (status) {
        case "busy": return qsTr("%1 is still in use. Close what uses it and try again.").arg(label)
        case "unknown-volume": return qsTr("That drive is no longer connected.")
        case "unsupported": return unsupportedText()
        }
        return qsTr("Could not eject %1.").arg(label)
    }

    function unsupportedText() {
        return qsTr("This drive's format is not supported. Format it as exFAT on a computer to use it here.")
    }

    // What a volume that is listed but not mounted is, and what helps: its format is none of ours, or it was ejected and is
    // still there (a card in its reader).
    function notMounted(fs) {
        return fs === "unknown" ? qsTr("Not supported") : qsTr("Ejected", "The state of a drive that is still in its reader")
    }
    function notMountedText(id) {
        return volumeById(id)?.filesystem === "unknown" ? unsupportedText() : qsTr("Plug it in again to use it.", "A drive that was ejected")
    }

    function volumeValue(fs, mounted, readOnly, free, size) {
        if (!mounted)
            return notMounted(fs)
        const parts = [Storage.filesystemName(fs), GameDriveText.room(free, size)]
        if (readOnly)
            parts.push(qsTr("Read-only"))
        return parts.join(" · ")
    }

    // The same on a line of its own at a big UI size, which is short: what matters most.
    function volumeBrief(fs, mounted, readOnly, free) {
        return !mounted ? notMounted(fs) : readOnly ? qsTr("Read-only")
                        : qsTr("%1 free", "The free space of a drive, a size").arg(Storage.formatBytes(free))
    }

    property string ejectingId         // the volume being ejected, "" if none

    function ejectVolume(id) {
        if (id === ejectingId)
            return                     // already ejecting: a second Accept or a key repeat does nothing
        ejectingId = id
        Storage.cancelScan(id)         // a walk of the drive must not keep it busy
        if (scanPending === id)
            scanPending = ""
        Storage.eject(id)
    }

    // ---- A mounted removable drive's Options menu (RUY-1178): Page.surfaceOptions ----
    function volumeById(id) {
        return Storage.volumes.find(v => v.id === id)
    }

    function volumeOptionRows(id) {
        const v = volumeById(id)
        if (!v || !v.removable || !v.mounted)
            return []
        const rows = []
        const games = GameDrives.locationOn(id)
        const check = GameDrives.check(games)
        const idle = GameDrives.asking(id) === undefined && !GameDrives.removing(games)
        if (check !== null && check.state === "running") {
            if (GameDrives.mayStop(check))
                rows.push({ id: "stopLooking", label: qsTr("Stop looking"), icon: "" })
        } else if (idle && games !== "") {
            rows.push({ id: "look", label: qsTr("Look for new games"), icon: "" })
        } else if (idle && GameDrives.allowed && GameDrives.stateOf(id) === "free") {
            rows.push({ id: "use", label: qsTr("Use for games…"), icon: "" })
        }
        if (PlayCopy.installFromUsbAllowed)     // comes and goes with ruya-play (RUY-809)
            rows.push({ id: "packages", label: qsTr("Packages on this drive"), icon: "" })
        rows.push({ id: "rescan", label: qsTr("Rescan"), icon: "" })
        const stops = idle && games !== ""
        if (stops)
            rows.push({ id: "stopUsing", label: qsTr("Stop using for games…"), icon: "", divider: true })
        rows.push({ id: "eject", label: qsTr("Eject"), icon: "", divider: !stops })
        return rows
    }

    // Under the menu's rows: why the drive can't be used for games, and why Rescan does nothing now.
    function volumeNote(id) {
        const notes = []
        if (GameDrives.allowed && GameDrives.locationOn(id) === "")
            notes.push(GameDriveText.cannotUse(GameDrives.stateOf(id)))
        if (rescanBlocked(id))
            notes.push(qsTr("Rescan is not available while this drive is being read."))
        return notes.filter(n => n !== "").join(" ")
    }

    function runVolumeOption(id, action) {
        if (!volumeById(id))
            return
        const games = GameDrives.locationOn(id)
        switch (action) {
        case "use":
            card().openAdd(id, labelOf(id))
            break
        case "look":
            card().lookFor(id, labelOf(id))
            break
        case "stopLooking":
            GameDrives.stop(GameDrives.check(games))
            break
        case "stopUsing":
            stopUsing(games, labelOf(id))
            break
        case "packages":
            packagesRequested(id)
            break
        case "rescan":
            rescan(id)
            break
        case "eject":
            ejectVolume(id)
            break
        }
    }

    // ---- The modals, each built on its first opening ----
    function card() {
        cardSlot.active = true
        return cardSlot.item as GameDriveCard
    }
    // -1 when the last read failed: the card then says no number, and one the player confirmed before is asked about again.
    function gamesToRemove(location) {
        return GameDrives.locationsFailed ? -1 : GameDriveText.gamesOn(GameDrives.record(location))
    }
    function stopUsing(location, name) {
        card().openRemove(location, name, gamesToRemove(location))
    }

    // What the check of a drive did not add: the import sheet's result view.
    property var shownResult: ({ job: null, drive: "" })
    property Item resultReturn: null
    function showResult(location) {
        const job = GameDrives.result(location)
        if (!job)
            return
        shownResult = { job: job, drive: driveLabel(location) }
        resultReturn = Window.activeFocusItem
        resultSlot.active = true
        const sheet = resultSlot.item as ImportSheet
        sheet.shown = true
        sheet.present()
    }
    function closeResult() {
        (resultSlot.item as ImportSheet).shown = false
        const back = resultReturn
        resultReturn = null
        if (back && back.visible && back.enabled)
            back.forceActiveFocus()
        else
            pane.forceActiveFocus()
    }

    component Slot: Loader {
        parent: pane.overlay
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        active: false
    }
    Slot {
        id: cardSlot
        sourceComponent: Component {
            GameDriveCard {
                id: driveCard
                objectName: "storageGameDriveCard"
                u: pane.u
                counting: action === "remove" && GameDrives.locationsCall !== 0
                // The row it was opened from may be gone (a drive that is away and not used any more).
                onClosed: if (pane.visible && !pane.activeFocus) pane.forceActiveFocus()
                Connections {
                    target: GameDrives
                    enabled: driveCard.opened && driveCard.action === "remove"
                    function onChanged() { driveCard.recount(pane.gamesToRemove(driveCard.target)) }
                }
            }
        }
    }
    Slot {
        id: resultSlot
        sourceComponent: Component {
            ImportSheet {
                objectName: "storageResultSheet"
                u: pane.u
                request: ({ request: "check-result", seq: 1, app: "", profile: Profiles.activeProfile, local: true,
                            result: pane.shownResult.job, drive: pane.shownResult.drive })
                onEnded: pane.closeResult()
            }
        }
    }

    // The volume whose menu was opened last, "" once that drive went: the next one can have its id (Storage.volumeGone).
    property string menuVolume
    property bool menuDriveGone: false
    surfaceOptions: ({
        rows: id => pane.volumeOptionRows(id),
        title: id => pane.labelOf(id),
        note: id => pane.volumeNote(id),
        run: (id, action) => pane.runVolumeOption(id, action),
        // Gone (unplugged) or no longer a mounted removable drive: the menu closes, the focus settles by `refocusNear`.
        // (Eject runs after the menu has closed, and a drive being ejected has no menu: `hasOptions`.)
        exists: id => { const v = pane.volumeById(id); return pane.menuVolume === id && v !== undefined && v.removable && v.mounted }
    })

    // The rows' texts are made by `desiredRows()` into `rowModel`, not in bindings (the model holds the text, matched
    // by `rowKey` and set in place, so focus stays): when the language changes they are made again, here only
    // (`retranslate()` has run by then, `DeviceSettings.setLanguage`).
    Connections {
        target: DeviceSettings
        function onLanguageChanged() { pane.syncRows() }
    }
    Connections {
        target: GameDrives
        function onChanged() { pane.syncRows() }
        function onSettledChanged() { pane.syncRows() }
    }
    Connections {
        target: GameData
        enabled: pane.visible       // a check's progress, twice a second
        function onJobsChanged() { pane.syncRows() }
    }

    Connections {
        target: Storage
        function onVolumeGone(id) {
            if (id === pane.menuVolume)
                pane.menuDriveGone = true
        }
        function onFinished(op, id, status) {
            if (op === "eject" && id === pane.ejectingId) {
                pane.ejectingId = ""
                pane.pumpScan(false)   // it stayed (busy): its numbers are wanted again
            }
            if (status === "ok")
                return
            Notifications.show(pane.statusText(status, pane.labelOf(id)), "warning")
        }
        function onVolumesChanged() {
            pane.syncRows()
            if (pane.menuDriveGone) {       // after the rows: the menu gives the focus back to one that stays
                pane.menuDriveGone = false
                pane.menuVolume = ""
            }
            pane.pumpScan(false)
        }
        function onScansChanged() {
            // The first reply of the drive that was asked for has come.
            if (pane.scanPending !== "" && Storage.scans[pane.scanPending] !== undefined)
                pane.scanPending = ""
            pane.syncRows()
            if (Object.values(Storage.scans).some(e => e.status === "busy")) {
                if (!busyRetry.running) {
                    busyRetry.interval = pane.busyDelays[Math.min(pane.busyStep, pane.busyDelays.length - 1)]
                    busyRetry.start()
                }
            } else {
                pane.busyStep = 0
            }
            pane.pumpScan(false)
        }
    }

    Text {
        objectName: "storageHeadingInternal"
        width: parent ? parent.width : 0
        text: qsTr("This console")
        color: Theme.text
        font.pixelSize: Theme.typeBody * pane.u
    }

    UsageRow {
        objectName: "storageInternal"
        u: pane.u
        label: qsTr("Free space")
        kind: "info"
        value: pane.freeText()
        fraction: pane.usedFraction()
        low: pane.isLow()
    }

    SettingRow {
        objectName: "storageApps"
        kind: "info"
        u: pane.u
        label: qsTr("Apps and games")
        value: pane.sizeText(pane.internal.appsBytes)
    }

    SettingRow {
        objectName: "storageData"
        kind: "info"
        visible: pane.dataKnown()
        u: pane.u
        label: qsTr("Profile data")
        value: pane.sizeText(pane.internal.dataBytes)
    }

    SettingRow {
        objectName: "storageSystem"
        kind: "info"
        u: pane.u
        label: pane.dataKnown() ? qsTr("System") : qsTr("Other")
        value: pane.sizeText(pane.internal.systemBytes)
    }

    GroupLabel {
        objectName: "storageHeadingDrives"
        visible: rowModel.count > 0
        text: qsTr("Drives")
        u: pane.u
    }

    Repeater {
        model: rowModel
        UsageRow {
            id: driveRow
            required property string rowKey
            required property string entryKind     // "volume" | "away" (a drive with games that is not connected) | "scan"
            required property string sub           // a scan row: "wait", "cat:games", "other", "check", "result", ...
            required property string volId         // "" for a drive that is away
            required property string locId         // the location on the drive, "" for none
            required property string name
            required property string valueText
            required property bool removable
            required property bool mounted
            required property string briefName     // the label and the second line of a row on two lines, where they differ
            required property string briefDetail
            required fraction
            objectName: entryKind === "volume" ? "storageVol_" + volId : entryKind === "away" ? "storageAway_" + locId
                                               : "storageScan_" + (volId !== "" ? volId : locId) + "_" + sub
            // What A does on this row, decided here once (RUY-1240; kind, hint, menu and Accept all read it):
            //  "scan"        what was found on a drive: a fact.
            //  "fixed"       the console's own disk (mounted, not removable): a fact, nothing to do on it (RUY-1233).
            //  "ejecting"    a drive that is being ejected: a fact until it leaves, it has no menu and A does nothing.
            //  "unmounted"   a drive whose filesystem is not supported, or that was ejected and is still listed: A says why
            //                it can't be used (a toast, RUY-1225).
            //  "away"        a drive with games that is not connected, or is unmounted: A asks to stop using it, its one action.
            //  "result"      games a check did not add: A opens the result.
            //  "menu"        a mounted removable drive: several actions and none main, A opens its menu.
            readonly property string rowMode: {
                if (entryKind === "scan")
                    return sub === "result" ? "result" : "scan"
                if (!mounted)
                    return locId !== "" ? "away" : "unmounted"
                if (!removable)
                    return "fixed"
                return pane.ejectingId === volId ? "ejecting" : "menu"
            }
            // A fact has no hint for A; every other mode is a row A acts on.
            kind: rowMode === "result" ? "page" : rowMode === "unmounted" || rowMode === "menu" || rowMode === "away" ? "item" : "info"
            hasOptions: rowMode === "menu"
            acceptOpensOptions: hasOptions
            // The hint names what A does, not "Select".
            acceptVerb: rowMode === "unmounted" ? qsTr("Why") : rowMode === "away" ? qsTr("Stop using…") : ""
            barWidth: Theme.uiScale >= 1.5 ? 120 : 260      // the label needs the room
            // At a big UI size a drive and the rows about games say their value on a second line: cut short beside the label,
            // "Bağlı değil" (not connected) would read "Bağlı" (connected), and a size would lose its unit.
            readonly property bool twoLines: rowMode === "away" || locId !== "" && sub === "cat:games" ? Theme.uiScale >= 1.5
                : Theme.uiScale >= 2 && (entryKind === "volume" || locId !== "" && (sub === "check" || sub === "result"))
            barShown: fraction >= 0 && !twoLines
            anchored: entryKind === "volume" && pane.optionsOpenFor === volId
            u: pane.u
            // What was found on a drive sits a step in from the drive's own row.
            x: entryKind === "scan" ? Theme.spaceL * pane.u : 0
            width: parent ? parent.width - x : 0
            label: twoLines && briefName !== "" ? briefName : name
            value: twoLines ? "" : valueText
            // One that is away says what to do about it where the state is beside its name.
            detail: rowMode === "away" ? (twoLines ? valueText : briefDetail) : !twoLines ? "" : briefDetail !== "" ? briefDetail : valueText
            onActivated: {
                if (rowMode === "unmounted")
                    Notifications.show(pane.notMountedText(volId), "warning")
                else if (rowMode === "away")
                    pane.stopUsing(locId, GameDrives.record(locId)?.name ?? "")
                else if (rowMode === "result")
                    pane.showResult(locId)
            }
            onOptionsRequested: {
                pane.menuVolume = volId
                pane.optionsRequested("storage", volId, driveRow)
            }
        }
    }
}
