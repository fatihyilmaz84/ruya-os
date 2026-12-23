pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The game page (spec 02 §1.8, 04 §5 "Game page"; part 1: RUY-524): one page per Library or Store item,
// a header that changes with the state, then the sections This app can, Information and Manage (Your
// activity, Screenshots and About join in their own tickets). Opened as
// Shell.openPage("appDetail", { id }) with a Library item id (the Home hero, every Options menu's
// Details) or { appId } with a Flatpak app id (the Store); both show the same item.
Page {
    id: page

    // ---- What the page is about ----
    readonly property string paramAppId: params.appId ?? ""
    // The Library item: by id, or the one that starts the app id's Flatpak. Empty: a Store app that is not installed.
    readonly property var item: {
        const items = Library.items
        if ((params.id ?? "") !== "")
            return items.find(i => i.id === params.id) ?? ({})
        return paramAppId !== "" && items.length > 0 ? Library.itemForApp(paramAppId) : ({})   // any installation (RUY-137)
    }
    readonly property bool hasItem: item.id !== undefined
    readonly property string liveAppId: paramAppId !== "" ? paramAppId : (hasItem ? Library.sessionAppId(item.id) : "")
    // Kept once known: after Uninstall… the Library drops the item, and the page falls back to the Store record (Install).
    property string keptAppId: ""
    onLiveAppIdChanged: if (liveAppId !== "") keptAppId = liveAppId
    readonly property string appId: liveAppId !== "" ? liveAppId : keptAppId
    readonly property var app: appId === "" ? ({}) : (Store.catalogue.find(a => a.id === appId) ?? ({}))
    readonly property bool hasRecord: app.id !== undefined
    readonly property bool isSteam: hasItem && item.source === "steam"
    // A ROM entry of the console's collection (RUY-144): no Store record; Play starts it with the app Play with names
    // (RUY-1702, 02 §1.8): the status line says which, the choose state opens the picker first, and Play is dimmed
    // (Accept says why) while its drive is absent or no app here plays its system.
    readonly property bool isRom: hasItem && InstallationText.romOf(item) !== ""
    // Its Play with answer (Library1 PlayWith and PlayWithCandidates), asked each time the page is shown (open, and
    // back from the game options page, which may have stored a choice): two calls, none for any other item.
    readonly property PlayWithState romPlay: PlayWithState {
        itemId: page.isRom ? InstallationText.romOf(page.item) : ""
        systemName: page.isRom ? (page.item.romSystemName ?? "") : ""
    }
    // Why Play of a ROM cannot start now ("" when it can): the drive first, then no app at all.
    readonly property string romBlockedReason: isRom ? romPlay.blockedReason(item) : ""
    // The header's status line of a ROM: the reason Play is dimmed, else the Play with line ("" for neither).
    readonly property string romStatusLine: romBlockedReason !== "" ? romBlockedReason : romPlay.statusLine
    // A .play port that plays the player's own copy of a game (play.json requires.rom, RUY-1986, 04 §5.10): PortCopyState
    // decides every state of its header and Your copy section ("" for any other item); a ROM entry lists its ports.
    readonly property PortCopyState portCopy: PortCopyState {
        item: page.item
        appId: page.appId
        title: page.title
    }
    readonly property bool isPort: portCopy.copyState !== ""
    // The ports a ROM entry is the copy of: their ids are installation ids (a port linked into another game is named by its
    // own id), so each is the game that holds it, once.
    readonly property var romPorts: {
        const out = []
        for (const id of isRom ? (item.romPorts ?? []) : []) {
            const game = PortCopy.itemHolding(id)
            if (game.id !== undefined && !out.some(p => p.id === game.id))
                out.push(game)
        }
        return out
    }
    // The rows of the two link sections, as keys (a Repeater's model never changes with the library's other news).
    readonly property string copyKeys: portCopy.sectionShown ? portCopy.copies.map(c => c.id).join("|") : ""
    readonly property string portKeys: romPorts.map(p => p.id).join("|")
    // Its installations (RUY-137): the item is a game, its keys are the preferred installation's.
    readonly property var installations: hasItem ? (item.installations ?? []) : []
    readonly property bool isApp: hasItem && item.kind === "app"
    // A .play app is known by its id (Play's one rule), not by the Library item: a page whose item has left stays a .play
    // page. Its art, trust badge, signer and trailer come from the item, each only when the item has the data (none once it is gone).
    readonly property bool isPlay: Play.isPlayApp(appId)
    readonly property bool playItem: hasItem && item.play === true
    readonly property var playArt: playItem && item.art ? item.art : ({})
    readonly property string playTier: playItem ? (item.playTier ?? "") : ""
    // The Inspect-shaped record PlayTrust and SignerSheet read. Library1 has the key id (trust.json's signer_id) but no
    // `keyState`: "Seen before" compares at install time, so the sheet leaves that row out for an installed app.
    readonly property var playInfo: playTier !== "" ? { tier: playTier, signerName: item.playSigner ?? "", signerKeyId: item.playSignerKeyId ?? "", keyState: "" } : null
    readonly property bool trustShown: playInfo !== null
    readonly property var playTrailer: (playArt.trailer ?? "") !== ""
        ? { video: playArt.trailer, poster: playArt.cover || playArt.hero || playArt.card || "", name: title, seconds: 0 } : null
    // An item the Library lists but Session1 cannot start (a Steam game). A ROM has its own dimmed Play instead.
    readonly property bool noLaunch: hasItem && !isRom && Library.sessionAppId(item.id) === ""
    // The job of the service that owns the app (the Store, or Play for a .play app: the Uninstall dialog knows which).
    readonly property var job: appId === "" ? null : (uninstallConfirm?.jobOf(appId) ?? null)
    readonly property bool installed: hasRecord ? (app.installed ?? false) : hasItem
    // A .play app is updated by Play1, never offered the Store's update (the service answers play-managed, RUY-1244).
    readonly property bool hasUpdate: hasRecord && installed && !isPlay && (app.updateAvailable ?? false)
    // False: the app needs a newer API level than this console has (RUY-156). An older service does not say.
    readonly property bool compatible: app.compatible ?? true

    // A Standard profile needs an admin's PIN to install an app with a high-risk permission, and to
    // update one whose update adds a high-risk permission (03 §4.4).
    readonly property var newPermissions: installed && hasUpdate ? (app.newPermissions ?? []) : []
    readonly property bool hasHighRisk: (app.permissions ?? []).some(p => PermissionText.isHighRisk(p))
    readonly property bool addsHighRisk: newPermissions.some(p => PermissionText.isHighRisk(p))
    readonly property bool needsAdminPin: (installed ? addsHighRisk : hasHighRisk) && (Profiles.active.role ?? "") !== "admin"

    // The state of the item's game, from the rows of its Options menu (the Shell knows the sessions):
    // Play when it can start, Resume and Close when it runs, none of them while it closes.
    readonly property var rowIds: hasItem && optionRows ? optionRows("page", item.id).map(r => r.id) : []
    readonly property bool running: rowIds.includes("close")
    readonly property bool canResume: rowIds.includes("resume")
    // (A port that needs your copy has no Play row either, and is not closing: it never ran.)
    readonly property bool closing: hasItem && !noLaunch && !running && !rowIds.includes("play") && portCopy.match !== "needs"

    // The permissions are read from the service when the page opens; Install and Update wait for
    // them, because the PIN gate depends on them.
    property bool detailsReady: false
    property bool detailsFailed: false
    property bool actionPending: false

    property string pinStep: "idle"    // idle | pin | working
    property string adminId: ""
    // A request of this page is unanswered (it may be queued behind another job, with no progress
    // yet), or a job of this app runs: started here, by another page, or found by the Store when
    // the shell started (Store.jobs, T-191).
    property bool requested: false
    readonly property bool working: requested || job !== null
    property string kind: ""       // "install" | "update" | "uninstall" while requested
    property string errorText: ""

    // Which sections are there (the stops depend on these, not on the visibility, which a covered page loses too).
    readonly property bool aboutShown: hasRecord && (app.description ?? "") !== ""
    // Your activity (RUY-532): for a signed-in profile that is not a Guest, on an installed item or one the
    // ledger has runs of; never for a Steam item (the ledger has no per-Steam-game runs). The block is a
    // focus stop only when there is something to open.
    property int ledgerTick: 0
    readonly property var ledger: Usage.game(ledgerTick >= 0 ? activityKey : "")
    readonly property string activityKey: appId !== "" ? appId : (hasItem ? item.id : "")
    Connections {
        target: Usage
        function onDataChanged() { page.ledgerTick++ }
    }
    readonly property bool activityShown: Profiles.activeProfile !== "" && (Profiles.active.role ?? "") !== "guest"
        && !isSteam && !isRom && activityKey !== "" && (installed || (Usage.ready && (ledger.total ?? 0) > 0))
    readonly property bool activityStop: activityShown && Usage.ready && (ledger.total ?? 0) > 0
    onVisibleChanged: Usage.setWatching(page, visible)
    // Screenshots (RUY-533): the record's pictures, or four placeholders while GetApp is pending.
    // An installed .play app has no store record: its pictures are the Library item's paths (Library1 `play_screenshots`).
    readonly property var playShots: playItem ? (item.playScreenshots ?? []).map(p => ({ image: p, thumb: p, caption: "" })) : []
    readonly property var screenshots: playShots.length > 0 ? playShots : (app.screenshots ?? [])
    readonly property bool screenshotsLoading: !detailsReady && !detailsFailed
    readonly property bool screenshotsShown: (hasRecord && !isSteam && (screenshots.length > 0 || screenshotsLoading)) || playShots.length > 0 || playTrailer !== null
    readonly property bool screenshotsStop: screenshotsShown && (screenshots.length > 0 || playTrailer !== null)
    readonly property bool permsSectionShown: hasRecord && !isSteam && !detailsFailed
    readonly property bool permsListed: permsSectionShown && (app.permissions ?? []).length > 0
    readonly property bool manageShown: (uninstallConfirm?.canUninstall(appId) ?? false) && installed && !isSteam && !working
    // What the app may do on this console (RUY-744): every installed Flatpak has it, a .play app too (RUY-854), whether or
    // not the Store lists it (the service lists an app it finds installed; the page does not wait for that).
    readonly property bool permissionsShown: installed && !isSteam && !working && (hasRecord || isPlay)
    readonly property bool uninstallShown: manageShown && !running && !closing && !(uninstallConfirm?.runs(appId) ?? false)
    // The build Play1 keeps for a rollback (RUY-1245, RUY-1246): { version, build, ... } once it said so, else null (none kept,
    // not a .play app, or not answered yet). One read when the page opens or the app changes, one after an install or a
    // rollback ends, so a page costs a read per change, never one per frame or per row.
    property var previous: null
    function askPrevious() {
        if (isPlay && installed && Play.available)
            Play.readPrevious(appId)
        else
            previous = null
    }
    onInstalledChanged: askPrevious()
    Connections {
        target: Play
        function onAvailableChanged() { page.askPrevious() }
        function onPreviousRead(id, record) {
            if (id === page.appId)
                page.previous = record
        }
        function onAnswered(op, id, status) {
            if (op === "previous" && id === page.appId && status !== "ok")
                page.previous = null
        }
        // An install of another build changes which one is kept; a rollback's end is rollbackFinished (below).
        function onJobFinished(key, status, kind) {
            if (kind === "install")
                page.askPrevious()
        }
    }
    // Roll back to it: for a .play app that is installed and not running, as Uninstall (the dialog asks an admin's PIN).
    readonly property bool rollbackShown: uninstallShown && previous !== null

    // The Store does not answer about this item: GetApp failed, the service is away, or the Library lists a Flatpak the Store has no record of.
    // A .play app is never in the Store: its page has nothing to ask it, so it is never "down" (RUY-856).
    readonly property bool storeDown: !isPlay && (detailsFailed || (appId !== "" && !Store.available) || (!hasRecord && hasItem && appId !== ""))

    // A .play app's name is the title of its package (the Store's name for it is the id's last part): AppName's rule.
    // Kept once known: it comes from the Library item, which may leave while the page is open.
    readonly property string playName: isPlay ? AppName.of(appId) : ""
    property string keptPlayName: ""
    onPlayNameChanged: if (playName !== "") keptPlayName = playName
    title: isPlay ? (playName || keptPlayName) : hasRecord ? (app.name ?? "") : hasItem ? (item.title ?? "") : (appId.split(".").pop() ?? "")

    // ---- Header: the buttons by state (keys only: the models never change with a progress tick or the language) ----
    // "" none | install | update | import (a port that needs your copy) | play | resume | close | busy (a Store job) | closing
    readonly property string primaryKind: {
        if (working)
            return "busy"
        // A .play app is installed by Play1 only; one it removed is still in the catalogue (the local remote keeps the
        // commit) and the Store refuses to install it (play-managed, RUY-1244).
        if (!installed)
            return hasRecord && !isPlay ? "install" : ""
        if (isPort && portCopy.match === "needs")
            return portCopy.button     // "import", or "" for a guest (no button)
        if (noLaunch)
            return ""
        if (!hasItem)       // installed, but the Library does not list it (yet): nothing to start, an update is the verb
            return hasUpdate ? "update" : ""
        if (closing)
            return "closing"
        if (running)
            return canResume ? "resume" : "close"
        return "play"           // a ROM's is dimmed while romBlockedReason says why
    }
    // The secondary buttons, "|" separated: options (the gear) | update | close | retry.
    readonly property string secondaryKeys: {
        const keys = []
        // The game's options (RUY-1415, RUY-1684, 04 §5.6): the gear right after Play, for an item whose options page
        // has a row (GameOptions.has: a ROM, two or more installations, a .play game with a runner).
        if (hasItem && GameOptions.has(item))
            keys.push("options")
        if (!working && installed && !closing) {
            if (running && canResume)
                keys.push("close")
            if (primaryKind === "play" && hasUpdate)
                keys.push("update")
        }
        if (!working && storeDown && !noLaunch)
            keys.push("retry")
        return keys.join("|")
    }

    function primaryText() {
        switch (primaryKind) {
        case "install": return qsTr("Install")
        case "update": return qsTr("Update")
        case "import": return qsTr("Import from USB")
        case "play": return isApp ? qsTr("Open", "Button: start an app (a game says Play)") : qsTr("Play")
        case "resume": return qsTr("Resume")
        case "close": return isApp ? qsTr("Close app") : qsTr("Close game")
        case "busy": return phaseText()
        case "closing": return qsTr("Closing…")
        }
        return ""
    }

    // Dimmed (04 Buttons): unavailable now, but it keeps the focus and Accept fires `actionBlocked` (say()).
    function primaryDimmed() {
        switch (primaryKind) {
        case "busy":
        case "closing": return true
        case "install":
        case "update": return !compatible
        case "import": return portCopy.dimmed
        case "play": return romBlockedReason !== "" || (isPort && portCopy.dimmed)
        }
        return false
    }

    // The status line of the sizes before an install: "Download 1.2 GB · 3.4 GB on disk", either half, or "".
    readonly property string downloadLine: {
        const download = (app.downloadSize ?? 0) > 0 ? Storage.formatBytes(app.downloadSize) : ""
        const disk = (app.installedSize ?? 0) > 0 ? Storage.formatBytes(app.installedSize) : ""
        return download !== "" && disk !== "" ? qsTr("Download %1 · %2 on disk").arg(download).arg(disk)
             : download !== "" ? qsTr("Download %1").arg(download)
             : disk !== "" ? qsTr("%1 on disk").arg(disk) : ""
    }

    function secondaryText(key) {
        switch (key) {
        case "options": return qsTr("Game options")
        case "update": return qsTr("Update")
        case "close": return isApp ? qsTr("Close app") : qsTr("Close game")
        case "retry": return qsTr("Try again")
        }
        return ""
    }

    // Accept on a dimmed button (AppDetailHeader's `actionBlocked`, RUY-1581): the one place that says why. A button
    // dimmed for another reason (a game closing, an app that needs a newer RuyaOS) has its reason on the page. A dimmed
    // Play of a ROM goes to the one Play decision (RUY-1416), which says why it cannot start (one place for that toast).
    function say(key) {
        if (key === "busy")
            Notifications.show(describe("busy"), "info")
        else if (key === "import")
            Sfx.error()                 // no drive, or an import is running: the status lines say which
        else if (key === "play" && isPort && portCopy.copyState === "absent")
            Notifications.show(portCopy.statusText, "info")
        else if (key === "play" && romBlockedReason !== "" && hasItem && playGame)
            playGame(item.id, romPlay, openPicker)
    }

    // Accept on a button that is not dimmed (`actionAccepted`).
    function press(key) {
        switch (key) {
        case "install":
        case "update":
            primaryAction()
            break
        case "play":
        case "resume":
            // The Shell's one Play decision (RUY-1416): a ROM with nothing stored (even its only app) opens the picker
            // first and the game starts on the choice; anything else starts. Resume brings the running game back.
            if (hasItem && !noLaunch && !closing && playGame)
                playGame(item.id, key === "play" && isRom ? romPlay : null, openPicker)
            break
        case "close":
            if (hasItem && runOption)
                runOption(item.id, "close")
            break
        case "import":
            openImport()
            break
        case "retry":
            loadDetails()
            break
        case "options":
            if (hasItem)
                openRequested("gameOptions", ({ id: item.id }))
            break
        }
    }

    // ---- Words ----
    function sourceKind(source) {
        return source === "official" ? "success" : source === "developer" ? "warning" : "info"
    }

    function sourceText(source) {
        return source === "official" ? qsTr("Official") : source === "developer" ? qsTr("Developer") : qsTr("Community")
    }

    function controllerText(level) {
        return level === "full" ? qsTr("Full controller support")
             : level === "partial" ? qsTr("Partial controller support")
             : qsTr("Needs a keyboard or mouse")
    }

    function ageText(rating) {
        // No rating in the metadata is not "all ages": the contract sends an empty rating.
        return rating === "all" ? qsTr("All ages") : !rating ? qsTr("Not rated") : qsTr("Ages %1").arg(rating)
    }

    // The words for a Freedesktop category; "" for one we do not show.
    function categoryText(id) {
        switch (id) {
        case "ActionGame": return qsTr("Action")
        case "AdventureGame": return qsTr("Adventure")
        case "ArcadeGame": return qsTr("Arcade")
        case "BoardGame": return qsTr("Board")
        case "CardGame": return qsTr("Card")
        case "LogicGame": return qsTr("Puzzle")
        case "RolePlaying": return qsTr("Role-playing")
        case "Shooter": return qsTr("Shooter")
        case "Simulation": return qsTr("Simulation")
        case "SportsGame": return qsTr("Sports")
        case "StrategyGame": return qsTr("Strategy")
        case "AudioVideo": return qsTr("Audio & video")
        case "Player": return qsTr("Player")
        case "Education": return qsTr("Education")
        case "Network": return qsTr("Internet")
        case "Utility": return qsTr("Utilities")
        }
        return ""
    }

    function dayText(unix) {
        const iso = TimeZone.formatIsoDate(unix * 1000)
        const ago = Usage.daysAgo(iso)
        return ago < 0 || ago > 6 ? Qt.locale(DeviceSettings.language).toString(new Date(iso + "T12:00:00"), "d MMM yyyy")
                                  : DurationText.dayWord(ago, iso)
    }

    function phaseText() {
        if (!page.job)
            return qsTr("Waiting…")
        // Play's job record has no kind: only a rollback this page asked for says so (the page's own `kind`).
        if (page.kind === "rollback")
            return qsTr("Rolling back…")
        switch (page.job.phase) {
        case "download": return qsTr("Downloading…")
        case "install": return qsTr("Installing…")
        case "update": return qsTr("Updating…")
        case "remove": return qsTr("Removing…")
        }
        return qsTr("Working…")
    }

    function describe(status) {
        switch (status) {
        case "network": return qsTr("No network connection. Check it and try again.")
        case "signature": return qsTr("This app could not be verified, so it was not installed.")
        case "missing-runtime": return qsTr("A part this app needs could not be found.")
        case "disk-full": return qsTr("There is not enough space on this device.")
        case "busy": return qsTr("Another change is running. Try again in a moment.")
        case "incompatible": return qsTr("Needs a newer RuyaOS")
        case "play-managed": return qsTr("This game is managed by the Play service, not the Store.")
        // Play refused the removal at its point of no return: the game runs (05 §7.3, RUY-1265).
        case "app-running": return PlayCopy.jobStatusText(status, "", "remove")
        }
        return qsTr("Something went wrong. You can try again.")
    }

    // ---- Information: the facts, in reading order; one with no value is left out ----
    readonly property var facts: {
        const out = []
        const add = (id, label, value) => {
            if (value !== undefined && value !== null && String(value) !== "")
                out.push({ id: id, label: label, value: String(value) })
        }
        if (isSteam) {
            add("source", qsTr("Source"), qsTr("Steam"))
            add("steamId", qsTr("Steam app ID"), item.id.slice(item.id.indexOf(":") + 1))
            add("lastPlayed", qsTr("Last played"), (item.lastPlayed ?? 0) > 0 ? dayText(item.lastPlayed) : "")
            return out
        }
        if (isRom) {    // RUY-144: what the collection knows of the entry; never a path
            add("source", qsTr("Source"), InstallationText.sourceName("rom"))
            add("system", qsTr("System"), item.romSystemName)
            add("region", qsTr("Region"), item.romRegion)
            add("discs", qsTr("Discs"), (item.romDiscs ?? 1) > 1 ? item.romDiscs : "")
            return out
        }
        const bytes = n => (n ?? 0) > 0 ? Storage.formatBytes(n) : ""
        add("developer", qsTr("Developer"), app.developer)
        add("source", qsTr("Source"), hasRecord ? sourceText(app.source ?? "") : isPlay ? "" : qsTr("Flatpak"))
        add("version", qsTr("Version"), installed ? (app.installedVersion || app.version) : app.version)
        add("updated", qsTr("Updated"), (app.releaseDate ?? 0) > 0 ? Qt.locale(DeviceSettings.language).toString(new Date(TimeZone.formatIsoDate(app.releaseDate * 1000) + "T12:00:00"), "d MMM yyyy") : "")
        if (installed) {
            add("size", qsTr("Size on disk"), bytes(app.installedSize))
        } else {
            add("downloadSize", qsTr("Download size"), bytes(app.downloadSize))
            add("installedSize", qsTr("Installed size"), bytes(app.installedSize))
        }
        add("license", qsTr("Licence"), app.license)
        add("categories", qsTr("Categories"), (app.categories ?? []).map(c => categoryText(c)).filter(w => w !== "").slice(0, 3).join(", "))
        add("age", qsTr("Age rating"), hasRecord ? ageText(app.ageRating ?? "") : "")
        add("controller", qsTr("Controller"), hasRecord ? controllerText(app.controller ?? "none") : "")
        add("appId", qsTr("App ID"), appId)
        return out
    }
    readonly property string factKeys: facts.map(f => f.id).join("|")

    // ---- Actions ----
    function start(what) {
        if (page.working)
            return
        page.errorText = ""
        page.kind = what
        page.requested = true
        if (what === "install")
            Store.install(page.appId)
        else if (what === "update")
            Store.update(page.appId)
    }

    function startAdminPin() {
        const admin = Profiles.profiles.find(p => p.role === "admin")
        if (!admin) {
            page.errorText = ProfileStatus.describe("not-allowed", 0, 0)
            return
        }
        page.errorText = ""
        page.pinStep = "pin"
        page.adminId = admin.id
        pad.collect(qsTr("Enter an admin's PIN"), false)
    }

    function loadDetails() {
        page.detailsReady = false
        page.detailsFailed = false
        if (page.appId !== "")
            Store.loadApp(page.appId)
    }

    function primaryAction() {
        if (!page.compatible || page.working || page.pinStep !== "idle")
            return
        if (!page.detailsReady) {
            // Not known yet whether a PIN is needed: do it as soon as the permissions are in.
            page.actionPending = true
            if (page.detailsFailed)
                page.loadDetails()
            return
        }
        if (!page.installed) {
            if (page.needsAdminPin)
                page.startAdminPin()
            else
                page.start("install")
        } else if (page.hasUpdate) {
            if (page.needsAdminPin)
                page.startAdminPin()
            else
                page.start("update")
        }
    }

    // The button was pressed before the details were in. It can open the PIN pad, which takes the focus: so it waits until the
    // page has the focus ("Who's playing?" can be up, RUY-2096).
    function runPending() {
        if (!actionPending || !detailsReady || !activeFocus)
            return
        actionPending = false
        primaryAction()
    }
    onActiveFocusChanged: if (activeFocus) Qt.callLater(runPending)

    // The Uninstall dialog asked the Store or Play (it closed, the focus is back on its row).
    function uninstallStarted() {
        page.errorText = ""
        page.kind = "uninstall"
        page.requested = true
    }

    Component.onCompleted: {
        if (liveAppId !== "")
            keptAppId = liveAppId
        loadDetails()
        askPrevious()
        if (enabled) {              // a page the Shell opens is enabled later (onEnabledChanged asks then)
            romPlay.ask()
            portCopy.refresh()
        }
        Usage.setWatching(page, visible)
        Qt.callLater(ensureFocus)
    }
    onHasUpdateChanged: loadDetails()      // an update just finished: its permissions are the app's now
    onAppIdChanged: {
        previous = null
        loadDetails()
        askPrevious()
    }

    Connections {
        target: Store
        function onAppLoaded(id) {
            if (id !== page.appId)
                return
            page.detailsReady = true
            page.runPending()
        }
        function onAppLoadFailed(id) {
            if (id !== page.appId)
                return
            page.detailsFailed = true
            if (page.actionPending) {
                page.actionPending = false
                page.errorText = page.describe("failed")
            }
        }
    }

    PinPad {
        id: pad
        objectName: "detailPinPad"
        parent: page.overlay
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        u: page.u
        owner: page
        onCollected: pin => {
            if (page.pinStep === "pin") {
                page.pinStep = "working"
                Profiles.verifyAdmin(page.adminId, pin)
            }
        }
        onCancelled: {
            if (page.pinStep === "pin") {
                page.pinStep = "idle"
                page.toContent()
            }
        }
    }

    Connections {
        target: Profiles
        function onVerifyAdminFinished(adminId, status, attemptsLeft, retryAfterSecs) {
            if (page.pinStep !== "working")
                return
            page.pinStep = "idle"
            page.toContent()
            if (status === "ok") {
                page.start(page.installed ? "update" : "install")
            } else {
                Sfx.back()
                page.errorText = ProfileStatus.describe(status, attemptsLeft, retryAfterSecs)
            }
        }
    }

    // A .play app was removed while another page covered this one.
    property bool closeWhenShown: false
    // Shown (the page opens disabled and is enabled when its slot shows it; uncovered again): a ROM's Play with is read
    // again, as the game options page above may have stored a choice (nothing signals one).
    onEnabledChanged: {
        if (enabled) {
            romPlay.ask()
            portCopy.refresh()      // the Privacy page above may have changed a choice
        }
        // Later in this turn, before a frame: closing the page disables its slot, which is only just being enabled
        // (a binding loop on the slot's `enabled`, RUY-2070).
        if (enabled && closeWhenShown)
            Qt.callLater(closeUncovered)
    }
    function closeUncovered() {
        if (!enabled || !closeWhenShown)
            return
        closeWhenShown = false
        backRequested()
    }

    // The Uninstall dialog is the Shell's (the Options menu uses it too, RUY-499; `Page.uninstallConfirm`).
    // It asks for an admin's PIN itself and starts the Store job; this page then follows the job as
    // for an install.
    Connections {
        target: page.uninstallConfirm
        function onStarted(id) {
            if (id === page.appId)
                page.uninstallStarted()
        }
        // The owning service's job on this app ended, or it refused the Remove.
        function onFinished(id, status) {
            if (id !== page.appId)
                return
            page.requested = false
            page.errorText = status === "ok" ? "" : page.describe(status)
            // A removed .play app has no Store record to fall back to: its page is over (the Flatpak page shows Install).
            // Only the page that is on top can go: one covered by another page (Your activity, say) goes the moment it is
            // uncovered, before the player sees it.
            if (status === "ok" && page.kind === "uninstall" && Play.isPlayApp(id)) {
                if (page.enabled)
                    page.backRequested()
                else
                    page.closeWhenShown = true
            }
        }
    }

    // The same dialog asked Play to roll the app back (RUY-1246). The Shell toasts the result; the page follows the
    // job as for an uninstall and reads what is kept again (a refusal may mean it was stale).
    Connections {
        target: page.uninstallConfirm
        function onRollbackStarted(id) {
            if (id !== page.appId)
                return
            page.errorText = ""
            page.kind = "rollback"
            page.requested = true
        }
        function onRollbackFinished(id, status) {
            if (id !== page.appId)
                return
            page.requested = false
            page.kind = ""
            if (status === "ok")
                page.previous = null          // none is kept any more; the read below confirms it
            page.askPrevious()
        }
    }

    // ---- Focus: stops in reading order, rows of one to three; Up/Down between rows, Left/Right in a row ----
    // The rows of focus stops now on the page: the buttons, This app can, the facts two by two, Uninstall.
    function stopRows() {
        const rows = []
        const buttons = header.actionItems()
        if (buttons.length > 0)
            rows.push(buttons)
        if (trustShown && trustRow.opensSheet)
            rows.push([trustRow])
        for (let i = 0; i < copyRepeater.count; ++i)
            rows.push([copyRepeater.itemAt(i)])
        for (let i = 0; i < portsRepeater.count; ++i)
            rows.push([portsRepeater.itemAt(i)])
        if (activityStop)
            rows.push([activitySection.block])
        if (screenshotsStop)
            rows.push([shotsSection.strip])
        if (aboutShown)
            rows.push([about.block])
        if (permsListed)
            rows.push([permsBlock])
        for (let i = 0; i < factRepeater.count; i += 2)
            rows.push([factRepeater.itemAt(i), factRepeater.itemAt(i + 1)].filter(f => f))
        if (permissionsShown)
            rows.push([permissionsRow])
        if (rollbackShown)
            rows.push([rollbackRow])
        if (uninstallShown)
            rows.push([uninstallRow])
        return rows.filter(r => r.length > 0)
    }

    function focusContent() {
        const rows = stopRows()
        if (rows.length > 0)
            rows[0][0].forceActiveFocus()
    }

    // After a stop has gone (a button hid, a fact came): the focus goes to the first stop. `focus`, not
    // forceActiveFocus(): a page covered by another one also hides things when its fade-out ends, and
    // forcing the focus then pulled it out of the page on top (T-356).
    function ensureFocus() {
        const rows = stopRows()
        if (rows.length === 0 || rows.some(r => r.some(s => s.focus)))
            return
        rows[0][0].focus = true
    }

    readonly property string stopKey: primaryKind + "#" + secondaryKeys + "#" + factKeys + "#" + trustShown + "#" + activityStop + "#" + screenshotsStop + "#" + aboutShown + "#" + permsListed + "#" + permissionsShown + "#" + manageShown + "#" + uninstallShown + "#" + rollbackShown + "#" + copyKeys + "#" + portKeys
    onStopKeyChanged: Qt.callLater(ensureFocus)

    function moveFocus(dx, dy) {
        const rows = stopRows()
        let r = -1
        let c = -1
        for (let i = 0; i < rows.length && r < 0; ++i) {
            const at = rows[i].findIndex(s => s.activeFocus)
            if (at >= 0) {
                r = i
                c = at
            }
        }
        if (r < 0)
            return
        let to = null
        if (dy !== 0) {
            const next = r + dy
            // The header's buttons are one block for Up and Down (RUY-1415, 04 §5.6: Down from the gear continues as
            // from Play): it is left as from its first button and entered on it.
            const buttons = header.actionItems()
            const inButtons = row => buttons.length > 0 && row === 0
            const column = inButtons(r) || inButtons(next) ? 0 : c
            if (next >= 0 && next < rows.length)
                to = rows[next][Math.min(column, rows[next].length - 1)]
        } else if (c + dx >= 0 && c + dx < rows[r].length) {
            to = rows[r][c + dx]
        }
        if (!to)
            return
        Sfx.navigate()
        moved = true
        to.forceActiveFocus()
    }

    // ---- Scrolling: the column moves so the focused block's section heading is at the top ----
    property Item scrollTo: header
    property bool onFactStop: false
    // The column follows the focus once the player has moved it: the focus the page starts with (the first fact
    // of a Steam game) leaves the header in view.
    property bool moved: false
    // The Your activity block is on the first screen, but the Page frame can leave its bottom edge and ring past
    // the viewport's clip (RUY-532): while it has the focus the column moves up by the overflow only.
    readonly property real activityOverflow: activitySection.block.activeFocus
        ? Math.max(0, activitySection.y + activitySection.height + (Theme.focusRingOffset + Theme.focusRingWidth) * u - viewHeight) : 0
    readonly property real offset: viewport.offset

    // About with "More" reads the whole text on Accept (the Text sheet); without it the block is only read.
    readonly property bool aboutReadable: aboutShown && about.block.activeFocus && about.cut
    // The header's button that took the focus last; the gear names its verb while it has the focus.
    property Item focusedButton: null
    readonly property bool gearFocused: focusedButton !== null && focusedButton.activeFocus && focusedButton.objectName === "detail_options"
    // The link row that took the focus last (Your copy, Games that use this copy): A opens the other game.
    property Item focusedLink: null
    readonly property bool linkFocused: focusedLink !== null && focusedLink.activeFocus
    hints: gearFocused ? [{ action: "accept", text: qsTr("Game options") }, { action: "back", text: qsTr("Back") }]
         : linkFocused ? [{ action: "accept", text: qsTr("Open") }, { action: "back", text: qsTr("Back") }]
         : activitySection.block.activeFocus ? activitySection.block.hints
         : shotsSection.strip.activeFocus ? shotsSection.hints
         : aboutReadable ? [{ action: "accept", text: qsTr("Read") }, { action: "back", text: qsTr("Back") }]
         : onFactStop ? backOnlyHints : [
        { action: "accept", text: qsTr("Select") },
        { action: "back", text: qsTr("Back") }
    ]

    // The viewport clips the scrolled column and spans the whole screen width: it reaches the safe-area margin
    // past the content's left and right edges, and the column is inset by as much, so the content stays at
    // x 96..1824 while focus rings and grown cards draw freely past it, and a row (Screenshots) can run to the
    // screen's edge (owner, lead-27/28).
    readonly property real sideBleed: marginX
    // Below, the viewport reaches the screen's bottom edge (under the hint bar's band), so scrolled content
    // runs into the Shell's hint shade and fades instead of ending in a hard line (owner, lead-27). The
    // scroll still uses the room above the hints: `viewHeight`.
    readonly property real underHints: marginY + Theme.hintBand(u)
    readonly property real viewHeight: viewport.viewHeight

    component Heading: Text {
        width: viewport.column.width
        textFormat: Text.PlainText
        color: Theme.text
        font.pixelSize: Theme.typeHeadline * page.u
        font.weight: Theme.weightDemiBold
        elide: Text.ElideRight
    }

    GlideColumn {
        id: viewport
        objectName: "detailViewport"
        columnName: "detailColumn"
        u: page.u
        bleedSide: page.sideBleed
        bleedBottom: page.underHints
        scrollTo: page.scrollTo === header ? null : page.scrollTo
        topOffset: page.activityOverflow

        Keys.onPressed: event => {
            const dx = event.key === Qt.Key_Left ? -1 : event.key === Qt.Key_Right ? 1 : 0
            const dy = event.key === Qt.Key_Up ? -1 : event.key === Qt.Key_Down ? 1 : 0
            if (dx === 0 && dy === 0)
                return
            page.moveFocus(dx, dy)
            event.accepted = true
        }

        // ---- Header (badges, line, buttons, status lines, art) ----
        AppDetailHeader {
            id: header
            width: parent.width
            u: page.u

            badges: [
                { name: "detailNeedsCopy", shown: page.portCopy.badgeText !== "", text: page.portCopy.badgeText },
                { name: "detailSource", shown: page.hasRecord || page.isSteam || page.isRom,
                  text: page.hasRecord ? page.sourceText(page.app.source ?? "") : page.isRom ? InstallationText.sourceName("rom") : qsTr("Steam"),
                  kind: page.hasRecord ? page.sourceKind(page.app.source ?? "") : "neutral" },
                { name: "detailUnavailable", shown: (page.isRom && InstallationText.unavailable(page.item)) || page.portCopy.match === "absent",
                  text: qsTr("Unavailable", "A card's state pill: the game's files are not connected") },
                { name: "detailAge", shown: page.hasRecord, text: page.ageText(page.app.ageRating ?? "") },
                { name: "detailRunning", shown: page.running, kind: "success", text: qsTr("Running") },
                { name: "detailUpdateBadge", shown: page.hasUpdate, kind: "info", text: qsTr("Update ready") }
            ]
            // A game installed more than once says which installation Play uses (RUY-137).
            line: [page.hasRecord ? (page.app.developer ?? "") : page.isSteam ? qsTr("Installed through Steam") : InstallationText.romLine(page.item),
                   page.installations.length > 1 ? InstallationText.playUses(page.installations) : ""].filter(t => t !== "").join(" · ")
            lineLabel.objectName: "detailDeveloper"
            summary: page.hasRecord ? (page.app.summary ?? "") : ""
            summaryLabel.objectName: "detailSummary"
            // The buttons by state: the primary one, then the secondary ones (keys only change the buttons).
            actions: {
                const list = []
                if (page.primaryKind !== "")
                    list.push({ key: page.primaryKind, name: "detailPrimary", primary: true, text: page.primaryText(), dimmed: page.primaryDimmed() })
                for (const key of page.secondaryKeys !== "" ? page.secondaryKeys.split("|") : [])
                    list.push({ key: key, name: "detail_" + key, text: page.secondaryText(key), icon: key === "options" ? "settings" : "" })
                return list
            }
            onActionAccepted: key => page.press(key)
            onActionBlocked: key => page.say(key)
            onActionFocused: button => {
                page.focusedButton = button
                page.stopFocused(header, false)
            }

            status: [
                // A ROM: which app Play starts, or what comes first (RUY-1702); while the drive is absent, that
                // reason in place of the Play with line.
                { name: "detailPlayWith", shown: page.isRom && page.romStatusLine !== "", text: page.romStatusLine },
                // A port that needs your copy: what its state means, then one more line (04 §5.10).
                { name: "detailPortCopy", shown: page.isPort && page.portCopy.statusText !== "", text: page.portCopy.statusText },
                { name: "detailPortNote", shown: page.isPort && page.portCopy.noteText !== "", tone: page.portCopy.noteTone,
                  text: page.portCopy.noteText },
                { name: "detailPhase", shown: page.working,
                  text: qsTr("%1 % · It keeps going if you leave this page.").arg(page.job ? page.job.percent : 0) },
                { name: "detailDownload", shown: page.downloadLine !== "" && !page.working && !page.installed, text: page.downloadLine },
                { name: "detailUpdateReady", shown: page.hasUpdate && !page.working,
                  text: (page.app.version ?? "") !== "" ? qsTr("Update ready: version %1").arg(page.app.version) : qsTr("Update ready") },
                // An app that needs a newer RuyaOS cannot be installed; one already installed keeps running.
                { name: "detailCompat", shown: !page.compatible, bold: true,
                  text: page.installed ? qsTr("Needs a newer RuyaOS than this console has. It stays installed.") : qsTr("Needs a newer RuyaOS") },
                { name: "detailUpdateAdds", shown: page.newPermissions.length > 0, tone: page.addsHighRisk ? "warning" : "",
                  text: qsTr("The update adds: %1").arg(page.newPermissions.map(p => PermissionText.words(p)).join(", ")) },
                { name: "detailAdminNote", shown: page.needsAdminPin,
                  text: page.installed ? qsTr("An admin's PIN is needed to update this app.") : qsTr("An admin's PIN is needed to install this app.") },
                { name: "detailStoreDown", shown: page.storeDown && !page.noLaunch, text: qsTr("Store details are unavailable right now.") },
                { name: "detailError", shown: page.errorText.length > 0, tone: "error", text: page.errorText }
            ]

            art {
                objectName: "detailHero"
                appId: page.appId !== "" ? page.appId : (page.item.id ?? "")
                appName: page.title
                picture: page.app.hero || ArtRoles.wide(page.item.art)
            }

            belowLine: Row {
                objectName: "detailControllerLine"
                visible: page.hasRecord
                topPadding: Theme.spaceXs * page.u
                height: 40 * page.u + topPadding
                spacing: Theme.spaceXs * page.u

                Icon {
                    anchors.verticalCenter: parent.verticalCenter
                    u: page.u
                    name: "sports_esports"
                }
                Text {
                    objectName: "detailController"
                    anchors.verticalCenter: parent.verticalCenter
                    text: page.controllerText(page.app.controller ?? "none")
                    color: Theme.text
                    font.pixelSize: Theme.typeCaption * page.u
                }
            }

            // No launch path (a Steam game): a message in place of the buttons.
            Item {
                width: parent.width
                visible: page.noLaunch && page.primaryKind === ""
                height: visible ? Theme.rowHeight * page.u + (Theme.spaceXl - Theme.spaceS) * page.u : 0

                SettingRow {
                    objectName: "detailNoLaunch"
                    y: (Theme.spaceXl - Theme.spaceS) * page.u
                    width: parent.width
                    u: page.u
                    kind: "info"
                    enabled: false
                    label: qsTr("Start this game from Steam for now.")
                }
            }

            // Who signed the package (a .play app), below the buttons as it is in the focus order: Down from Play lands here.
            Item {
                width: parent.width
                visible: page.trustShown
                height: visible ? trustRow.height + Theme.spaceM * page.u : 0

                TrustRow {
                    id: trustRow
                    objectName: "detailTrustRow"
                    y: Theme.spaceM * page.u
                    u: page.u
                    info: page.playInfo
                    onActivated: signerSheet.open(page.playInfo, trustRow)
                    onActiveFocusChanged: if (activeFocus) page.stopFocused(header, false)
                }
            }

            Item {
                width: parent.width
                visible: page.working
                height: visible ? 2 * Theme.spaceS * page.u : 0

                ProgressBar {
                    objectName: "detailProgress"
                    fillName: "detailProgressFill"
                    visible: page.working
                    y: Theme.spaceS * page.u
                    width: parent.width
                    u: page.u
                    trackColor: Theme.blurMax > 0 ? Theme.glass : Theme.glassOpaque
                    value: (page.job ? page.job.percent : 0) / 100
                }
            }
        }

        // ---- Your copy: the ROM entries a port plays (04 §5.10) ----
        Column {
            id: copySection
            objectName: "detailCopySection"
            width: 852 * page.u // token-ok: the link rows' width, 04 §5.10
            visible: page.copyKeys !== ""
            spacing: Theme.spaceS * page.u

            Heading { text: qsTr("Your copy") }

            Repeater {
                id: copyRepeater
                model: page.copyKeys !== "" ? page.copyKeys.split("|") : []

                delegate: GameLinkRow {
                    id: copyRow
                    required property string modelData
                    readonly property var rom: PortCopy.itemOf(modelData)   // the game that holds the copy (copyKeys are item ids)
                    objectName: "copyRow_" + modelData
                    hintKind: "page"
                    width: copySection.width
                    u: page.u
                    itemId: modelData
                    title: rom.title ?? ""
                    line: page.portCopy.copyLine(rom)
                    lineTail: page.portCopy.copySize(rom)
                    picture: ArtRoles.tile(rom.art)
                    unavailable: page.portCopy.copyUnavailable(rom)
                    onActivated: page.openRequested("appDetail", { id: modelData })
                    onActiveFocusChanged: if (activeFocus) {
                        page.focusedLink = copyRow
                        page.stopFocused(copySection, false)
                    }
                }
            }
        }

        // ---- Games that use this copy: the ports a ROM entry is the copy of (04 §5.10) ----
        Column {
            id: portsSection
            objectName: "detailPortsSection"
            width: 852 * page.u // token-ok: the link rows' width, 04 §5.10
            visible: page.portKeys !== ""
            spacing: Theme.spaceS * page.u

            Heading { text: qsTr("Games that use this copy") }

            Repeater {
                id: portsRepeater
                model: page.portKeys !== "" ? page.portKeys.split("|") : []

                delegate: GameLinkRow {
                    id: portRow
                    required property string modelData
                    readonly property var port: PortCopy.itemOf(modelData)
                    objectName: "portRow_" + modelData
                    hintKind: "page"
                    width: portsSection.width
                    u: page.u
                    itemId: modelData
                    title: port.title ?? ""
                    // The developer, when the catalogue knows the app; a package's art is its card, else its tile.
                    line: Store.catalogue.find(a => a.id === Library.sessionAppId(modelData))?.developer ?? ""
                    picture: (port.art?.card ?? "") || ArtRoles.tile(port.art)
                    onActivated: page.openRequested("appDetail", { id: modelData })
                    onActiveFocusChanged: if (activeFocus) {
                        page.focusedLink = portRow
                        page.stopFocused(portsSection, false)
                    }
                }
            }
        }

        // ---- Your activity ----
        GameActivity {
            id: activitySection
            objectName: "detailActivitySection"
            visible: page.activityShown
            u: page.u
            game: page.ledger
            ready: Usage.ready
            isApp: page.isApp
            onOpenRequested: page.openRequested("activityGame", { appId: page.activityKey })
            block.onActiveFocusChanged: if (block.activeFocus) page.stopFocused(header, false)
        }

        // ---- Screenshots ----
        ScreenshotRow {
            id: shotsSection
            objectName: "detailScreenshotsSection"
            visible: page.screenshotsShown
            u: page.u
            shots: page.screenshots
            trailer: page.playTrailer
            loading: page.screenshotsLoading && page.hasRecord
            overlay: page.overlay
            reach: page.sideBleed
            strip.onActiveFocusChanged: if (strip.activeFocus) page.stopFocused(shotsSection, false)
        }

        // ---- About ----
        GameAbout {
            id: about
            objectName: "detailAboutSection"
            u: page.u
            visible: page.aboutShown
            description: page.app.description ?? ""
            notes: page.app.releaseNotes ?? ""
            version: page.app.version ?? ""
            showNotes: page.hasUpdate
            block.onActiveFocusChanged: if (block.activeFocus) page.stopFocused(about, true)
            onReadRequested: page.openTextSheet()
        }

        // ---- This app can ----
        Column {
            id: permsSection
            objectName: "detailPermissionsSection"
            width: parent.width
            spacing: Theme.spaceS * page.u
            // The Store's words; a Steam game and an item with no record have none. Not while GetApp failed.
            visible: page.permsSectionShown

            Heading { text: qsTr("This app can") }

            SettingControl {
                id: permsBlock
                objectName: "detailPermissions"
                visible: page.permsListed
                width: parent.width
                height: permsGrid.height + 2 * Theme.spaceM * page.u
                u: page.u
                label: qsTr("This app can")
                labelVisible: false
                flat: true
                cornerRadius: Theme.radiusL * page.u
                hintKind: "info"
                accessibleValue: (page.app.permissions ?? []).map(p => PermissionText.words(p)).join(", ")
                onActiveFocusChanged: if (activeFocus) page.stopFocused(permsSection, true)

                PermissionList {
                    id: permsGrid
                    x: Theme.spaceL * page.u
                    y: Theme.spaceM * page.u
                    width: permsBlock.width - 2 * Theme.spaceL * page.u
                    u: page.u
                    columns: 2
                    shellWords: false       // the Store's words (PermissionText), not the .play table
                    entries: (page.app.permissions ?? []).map(id => ({
                        key: id, words: PermissionText.words(id),
                        risk: PermissionText.isHighRisk(id) ? "high" : "low" }))
                }
            }

            SettingRow {
                objectName: "detailPermissionsNote"
                visible: !permsBlock.visible
                width: parent.width
                u: page.u
                kind: "info"
                enabled: false
                label: page.detailsReady ? qsTr("No special permissions.") : qsTr("Loading…")
            }
        }

        // ---- Information ----
        Column {
            id: infoSection
            objectName: "detailInformation"
            width: parent.width
            spacing: Theme.spaceS * page.u
            visible: page.facts.length > 0

            Heading { text: qsTr("Information") }

            Grid {
                width: parent.width
                columns: 2
                columnSpacing: Theme.spaceM * page.u

                Repeater {
                    id: factRepeater
                    model: page.factKeys !== "" ? page.factKeys.split("|") : []

                    delegate: SettingRow {
                        id: fact
                        required property string modelData
                        readonly property var shown: page.facts.find(f => f.id === modelData) ?? ({})
                        objectName: "fact_" + modelData
                        width: (infoSection.width - Theme.spaceM * page.u) / 2
                        u: page.u
                        kind: "info"
                        ruleBelow: true
                        label: shown.label ?? ""
                        value: shown.value ?? ""
                        onActiveFocusChanged: if (activeFocus) page.stopFocused(infoSection, true)
                    }
                }
            }

            SettingRow {
                objectName: "detailSteamPlayTime"
                visible: page.isSteam
                width: parent.width
                u: page.u
                kind: "info"
                enabled: false
                label: qsTr("Play time for Steam games is not counted yet.")
            }
        }

        // ---- Manage ----
        Column {
            id: manageSection
            objectName: "detailManage"
            width: parent.width
            spacing: Theme.spaceS * page.u
            // An installed Flatpak with no job on it: the Store's own (Uninstall), a .play app too (Permissions).
            visible: page.permissionsShown || page.manageShown

            Heading { text: qsTr("Manage") }

            // What the app may do on this console (RUY-744): the page Settings -> Privacy opens too.
            SettingRow {
                id: permissionsRow
                objectName: "detailPermissionsRow"
                visible: page.permissionsShown
                width: parent.width
                u: page.u
                kind: "page"
                label: qsTr("Permissions")
                onActivated: page.openRequested("appPermissions", ({ appId: page.appId }))
                onActiveFocusChanged: if (activeFocus) page.stopFocused(manageSection, false)
            }

            // A .play app that was updated keeps its previous build (RUY-1245): one row to go back to it.
            SettingRow {
                id: rollbackRow
                objectName: "detailRollback"
                visible: page.rollbackShown
                width: parent.width
                u: page.u
                kind: "action"
                label: PlayCopy.rollbackLabel(page.previous ? page.previous.version : "")
                onActivated: page.uninstallConfirm?.openRollback(page.appId, page.title, page.previous.version)
                onActiveFocusChanged: if (activeFocus) page.stopFocused(manageSection, false)
            }

            SettingRow {
                id: uninstallRow
                objectName: "detailUninstall"
                visible: page.uninstallShown
                width: parent.width
                u: page.u
                kind: "action"
                label: qsTr("Uninstall…")
                onActivated: page.uninstallConfirm?.open(page.appId, page.title)
                onActiveFocusChanged: if (activeFocus) page.stopFocused(manageSection, false)
            }

            SettingRow {
                objectName: "detailManageNote"
                visible: page.manageShown && !page.uninstallShown
                width: parent.width
                u: page.u
                kind: "info"
                enabled: false
                label: page.isApp ? qsTr("Close the app to uninstall it.") : qsTr("Close the game to uninstall it.")
            }
        }
    }

    SignerSheet {
        id: signerSheet
        objectName: "detailSigner"
        parent: page.overlay
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        u: page.u
    }

    // Import from USB of a port that needs your copy (04 §5.10): the ROM door's import sheet (04 §5.6, RUY-1740), here with a
    // request of its own (`local`: nobody waits for an answer), in the modal layer and built on its first opening. Back or
    // the end of the import closes it and the focus returns to the button that opened it; a running import goes on.
    property Item importReturn: null
    Loader {
        id: importSlot
        parent: page.overlay
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        active: false
        sourceComponent: Component {
            ImportSheet {
                objectName: "detailImportSheet"
                u: page.u
                request: ({ request: "page-import", seq: 1, app: "", profile: Profiles.activeProfile, local: true })
                onEnded: page.closeImport()
            }
        }
    }
    function openImport() {
        importSlot.active = true
        const sheet = importSlot.item as ImportSheet
        if (!sheet)
            return
        importReturn = Window.activeFocusItem
        sheet.shown = true
        sheet.present()
    }
    function closeImport() {
        const sheet = importSlot.item as ImportSheet
        if (sheet)
            sheet.shown = false
        const target = importReturn
        importReturn = null
        if (target && target.visible && target.enabled)
            target.forceActiveFocus()
        else
            focusContent()
    }

    // The Text sheet (04 §5), in the modal layer and built on its first opening.
    Loader {
        id: textSheetSlot
        parent: page.overlay
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        active: false
        sourceComponent: Component {
            TextSheet {
                objectName: "aboutTextSheet"
                u: page.u
                title: page.title
                description: page.app.description ?? ""
                notesTitle: about.notesShown ? about.notesHeading : ""
                notes: about.notesShown ? (page.app.releaseNotes ?? "") : ""
            }
        }
    }
    function openTextSheet() {
        textSheetSlot.active = true
        const sheet = textSheetSlot.item as TextSheet
        sheet?.open()
    }

    // The Play with picker of a ROM (RUY-1702), in the modal layer and built on its first opening (the game options
    // page's pattern): Play in the choose state opens it; a stored choice starts the game, Back starts nothing (the
    // focus is back on Play), its Store row opens the Store's apps that play the system.
    Loader {
        id: pickerSlot
        parent: page.overlay
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        active: false
        sourceComponent: Component {
            PlayWithPicker {
                id: romPicker
                objectName: "detailPlayWithPicker"
                u: page.u
                source: page.romPlay
                gameTitle: page.title
                storeSystem: page.isRom ? (page.item.romSystem ?? "") : ""
                onChosen: {
                    if (page.hasItem && page.playGame)
                        page.playGame(page.item.id, null, null)
                }
                onStoreRequested: page.openRequested("storeSystem", { system: romPicker.storeSystem, systemName: page.romPlay.systemName })
            }
        }
    }
    function openPicker() {
        pickerSlot.active = true
        const picker = pickerSlot.item as PlayWithPicker
        picker?.open()
    }

    // A stop took the focus: scroll to its section, and the hints of its kind.
    function stopFocused(section, fact) {
        if (moved)
            scrollTo = section
        onFactStop = fact
    }
}
