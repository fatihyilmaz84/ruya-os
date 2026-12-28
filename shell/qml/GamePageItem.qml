pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// What the game page is about (02 §1.8): one Library or Store item and everything the page's parts read of it, decided in one
// place. Not visual. `params` is the page's: { id } a Library item id, or { appId } a Flatpak app id.
//
//   item, app         the Library item and the Store record ({} without one); `title`, `appId`
//   installed, running, closing, working ...   its state; `working` (a job runs on it) comes from the page's GamePageJob
//   ...Shown          which blocks the page has (they do not follow the visibility, which a covered page loses too)
//   ...Stop, permsListed   whether a block takes the focus
//   refresh()         reads again what another page may have changed: a ROM's Play with, a port's permissions
//   loadDetails()     asks the Store for the record's details; `detailsLoaded()` or `detailsRefused()` answers
Item {
    id: about
    visible: false

    property var params: ({})
    property var optionRows: null                   // Page.optionRows
    property UninstallConfirm uninstallConfirm: null
    property bool working: false

    signal detailsLoaded()
    signal detailsRefused()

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
        itemId: about.isRom ? InstallationText.romOf(about.item) : ""
        systemName: about.isRom ? (about.item.romSystemName ?? "") : ""
        system: about.isRom ? (about.item.romSystem ?? "") : ""
    }
    // Why Play of a ROM cannot start now ("" when it can): the drive first, then no app at all.
    readonly property string romBlockedReason: isRom ? romPlay.blockedReason(item) : ""
    // The header's status line of a ROM: the reason Play is dimmed, else the Play with line ("" for neither). Not that reason
    // while the game runs on after its drive was pulled: it is being played.
    readonly property string romStatusLine: romBlockedReason !== "" && !running && !closing ? romBlockedReason : romPlay.statusLine
    // A .play port that plays the player's own copy of a game (play.json requires.rom, RUY-1986, 04 §5.10): PortCopyState
    // decides every state of its header and Your copy section ("" for any other item); a ROM entry lists its ports.
    readonly property PortCopyState portCopy: PortCopyState {
        item: about.item
        appId: about.appId
        title: about.title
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
    readonly property bool isApp: hasItem ? item.kind === "app" : hasRecord && !(app.categories ?? []).includes("Game")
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
        ? { video: playArt.trailer, poster: ArtRoles.poster(playArt), name: title, seconds: 0 } : null
    // An item the Library lists but Session1 cannot start (a Steam game). A ROM has its own dimmed Play instead.
    readonly property bool noLaunch: hasItem && !isRom && Library.sessionAppId(item.id) === ""
    // The job, running or queued, of the service that owns the app (the Store, or Play for a .play app: the Uninstall dialog
    // knows which).
    readonly property var job: appId === "" ? null : (uninstallConfirm?.jobOf(appId) ?? null)
    readonly property bool installed: hasRecord ? (app.installed ?? false) : hasItem
    // A .play app is updated by Play1, never offered the Store's update (the service answers play-managed, RUY-1244).
    readonly property bool hasUpdate: hasRecord && installed && !isPlay && (app.updateAvailable ?? false)
    // False: the app needs a newer API level than this console has (RUY-156). An older service does not say.
    readonly property bool compatible: app.compatible ?? true

    // A Standard profile needs an admin's PIN to install an app with a high-risk permission, and to
    // update one whose update adds a high-risk permission; also while nobody can read what it asks for (03 §4.4).
    // The page asks for the PIN by this; whether it is needed the service decides by its own read.
    readonly property bool permsUnknown: detailsReady && hasRecord && !(app.permissionsKnown ?? false)
    readonly property var newPermissions: installed && hasUpdate ? (app.newPermissions ?? []) : []
    // What the page shows of what Install or Update grants: an admin's yes is to these.
    readonly property var asksFor: permsUnknown ? [] : installed ? newPermissions : (app.permissions ?? [])
    readonly property bool addsHighRisk: newPermissions.some(p => PermissionText.isHighRisk(p))
    // Install or Update grants something high-risk, or may: it needs an admin's yes, given after the page showed this.
    readonly property bool needsYes: (!installed || hasUpdate) && (permsUnknown || asksFor.some(p => PermissionText.isHighRisk(p)))
    readonly property bool needsAdminPin: needsYes && (Profiles.active.role ?? "") !== "admin"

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
        function onDataChanged() { about.ledgerTick++ }
    }
    readonly property bool activityShown: Profiles.activeProfile !== "" && (Profiles.active.role ?? "") !== "guest"
        && !isSteam && !isRom && activityKey !== "" && (installed || (Usage.ready && (ledger.total ?? 0) > 0))
    readonly property bool activityStop: activityShown && Usage.ready && (ledger.total ?? 0) > 0
    // For the header's facts line; a guest has none of it (04 §5.16).
    readonly property real lastPlayed: (Profiles.active.role ?? "") === "guest" ? 0
        : isSteam || isRom ? (item.lastPlayed ?? 0) : activityStop ? (ledger.last ?? 0) : 0
    readonly property string lastPlayedText: lastPlayed > 0 ? GamePageText.lastPlayed(lastPlayed, isApp) : ""
    readonly property string timePlayedText: activityStop ? DurationText.plain(ledger.total) : ""
    // Screenshots (RUY-533): the record's pictures, or four placeholders while GetApp is pending.
    // An installed .play app has no store record: its pictures are the Library item's paths (Library1 `play_screenshots`).
    readonly property var playShots: playItem ? (item.playScreenshots ?? []).map(p => ({ image: p, thumb: p, caption: "" })) : []
    readonly property var screenshots: playShots.length > 0 ? playShots : (app.screenshots ?? [])
    readonly property bool screenshotsLoading: !detailsReady && !detailsFailed
    readonly property bool screenshotsShown: (hasRecord && !isSteam && (screenshots.length > 0 || screenshotsLoading)) || playShots.length > 0 || playTrailer !== null
    readonly property bool screenshotsStop: screenshotsShown && (screenshots.length > 0 || playTrailer !== null)
    readonly property bool permsSectionShown: hasRecord && !isSteam && !detailsFailed
    readonly property bool permsListed: permsSectionShown && ((app.permissions ?? []).length > 0 || newPermissions.length > 0)
    readonly property bool manageShown: (uninstallConfirm?.canUninstall(appId) ?? false) && installed && !isSteam && !working
    // What the app may do on this console (RUY-744): every installed Flatpak has it, a .play app too (RUY-854), whether or
    // not the Store lists it (the service lists an app it finds installed; the page does not wait for that).
    readonly property bool permissionsShown: installed && !isSteam && !working && (hasRecord || isPlay)
    readonly property bool uninstallShown: manageShown && !running && !closing && !(uninstallConfirm?.runs(appId) ?? false)
    // The build Play1 keeps for a rollback (RUY-1245, RUY-1246): { version, build, ... } once it said so, else null (none kept,
    // not a .play app, or not answered yet). One read when the page opens or the app changes, one after an install or a
    // rollback ends, so a page costs a read per change, never one per frame or per row.
    property var previous: null
    // The kept build's version for the player; "" when it reads as the installed one's (only the build number orders updates,
    // so two builds may carry the same version), and the words then speak of the last update.
    readonly property string previousVersion: {
        const kept = previous?.version ?? ""
        const now = installations.find(i => i.play === true && i.id.endsWith(":" + appId))?.version ?? ""
        return kept === now ? "" : kept
    }
    function askPrevious() {
        if (isPlay && installed && Play.available)
            Play.readPrevious(appId)
        else
            previous = null
    }
    onInstalledChanged: {
        if (!opened)
            return
        askPrevious()
        // What the version that is gone could do says nothing about the one Install would bring.
        if (!installed && hasRecord)
            loadDetails()
    }
    Connections {
        target: Play
        function onAvailableChanged() { about.askPrevious() }
        function onPreviousRead(id, record) {
            if (id === about.appId)
                about.previous = record
        }
        function onAnswered(op, id, status) {
            if (op === "previous" && id === about.appId && status !== "ok")
                about.previous = null
        }
        // An install of another build changes which one is kept; a rollback's end is rollbackFinished (below).
        function onJobFinished(key, status, kind) {
            if (kind === "install")
                about.askPrevious()
        }
    }
    // Roll back to it: for a .play app that is installed and not running, as Uninstall (the dialog asks an admin's PIN).
    readonly property bool rollbackShown: uninstallShown && previous !== null

    // The Store does not answer about this item: GetApp failed, the service is away, or the Library lists a Flatpak the Store has no record of.
    // A .play app is never in the Store: its page has nothing to ask it, so it is never "down" (RUY-856).
    readonly property bool storeDown: !isPlay && (detailsFailed || (appId !== "" && !Store.available) || (!hasRecord && hasItem && appId !== ""))

    // The pictures (04 §5.16). The cover is the one of the item's card, and the Store's where the item has none; a record without
    // any picture leaves the card's icon. Behind the page stands the best picture this machine has, until the Store's better one has come.
    readonly property var coverArt: {
        const record = ArtRoles.ofRecord(app)
        const bare = !record.tile && !record.hero && !record.icon
        return bare || CoverArt.pictureOf(item.art, !isApp) !== "" ? (item.art ?? {}) : record
    }
    readonly property var behindHere: ArtRoles.behind(item)
    readonly property var behindBest: ArtRoles.behind(hasItem ? item : { kind: isApp ? "app" : "game" },
                                                      { hero: app.hero, screenshot: app.screenshots?.[0]?.image })

    // A .play app's name is the title of its package (the Store's name for it is the id's last part): AppName's rule.
    // Kept once known: it comes from the Library item, which may leave while the page is open.
    readonly property string playName: isPlay ? AppName.of(appId) : ""
    property string keptPlayName: ""
    onPlayNameChanged: if (playName !== "") keptPlayName = playName
    readonly property string title: isPlay ? (playName || keptPlayName) : hasRecord ? AppName.better(appId, app.name ?? "", item.title ?? "")
                                             : hasItem ? (item.title ?? "") : AppName.lastPart(appId)

    // The words for what an update adds, shown in the header and, where they are never dropped, in This game can.
    readonly property string updateAddsText: newPermissions.length === 0 ? ""
        : qsTr("The update adds: %1").arg(newPermissions.map(p => PermissionText.words(p)).join(", "))
    // Your copy of a port that has none yet: what it needs, as the header may have no room for that (04 §5.16 "Room").
    readonly property string copyNote: portCopy.match === "needs" ? portCopy.needsText : ""

    // The first questions are asked once, when the page is made: the app's id, too, is set by then.
    property bool opened: false
    function ask() {
        loadDetails()
        askPrevious()
    }

    function loadDetails() {
        detailsReady = false
        detailsFailed = false
        if (appId !== "")
            Store.loadApp(appId)
    }
    function refresh() {
        romPlay.ask()
        portCopy.refresh()
    }

    Component.onCompleted: {
        if (liveAppId !== "")
            keptAppId = liveAppId
        opened = true
        ask()
    }
    onHasUpdateChanged: if (opened && (app.installed ?? false)) loadDetails()      // an update just finished: its permissions are the app's now
    onAppIdChanged: {
        previous = null
        if (opened)
            ask()
    }

    Connections {
        target: Store
        function onAppLoaded(id) {
            if (id !== about.appId)
                return
            about.detailsReady = true
            about.detailsFailed = false
            about.detailsLoaded()
        }
        // What the page asked for may read otherwise now (permissions a source could not give, an app the catalogue
        // did not have): asked again. The answer it has stands meanwhile, so nothing on the page moves.
        function onCatalogueReread() {
            if (about.appId !== "")
                Store.loadApp(about.appId)
        }
        function onAppLoadFailed(id) {
            if (id !== about.appId)
                return
            about.detailsFailed = true
            about.detailsRefused()
        }
    }
}
