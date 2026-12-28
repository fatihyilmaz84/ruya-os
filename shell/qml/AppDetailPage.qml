pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The game page (spec 02 §1.8, 04 §5.16): one page per Library or Store item on the whole screen, its artwork behind it: a header
// with the cover that changes with the state, then the blocks. Opened as Shell.openPage("appDetail", { id }) with a Library item id (the Home hero, every Options menu's
// Details) or { appId } with a Flatpak app id (the Store); both show the same item.
//
// The page holds the order of the blocks, the focus and the scrolling. What it is about is GamePageItem, the install, update
// and removal GamePageJob, what the header says GamePageHeader, the sheets it opens GamePageSheets; each block is a file of
// its own.
Page {
    id: page

    title: game.title
    ownScreen: true
    wholeBar: true
    coverHeader: header

    GamePageItem {
        id: game
        params: page.params
        optionRows: page.optionRows
        uninstallConfirm: page.uninstallConfirm
        working: work.working
    }
    GamePageJob {
        id: work
        owner: page
        about: game
    }

    // For the tests.
    readonly property alias item: game.item
    readonly property alias app: game.app
    readonly property alias appId: game.appId
    readonly property alias hasRecord: game.hasRecord
    readonly property alias isPlay: game.isPlay
    readonly property alias needsAdminPin: game.needsAdminPin
    readonly property alias job: game.job
    readonly property alias installed: game.installed
    readonly property alias hasUpdate: game.hasUpdate
    readonly property alias closing: game.closing
    readonly property alias storeDown: game.storeDown
    readonly property alias trustShown: game.trustShown
    readonly property alias playTrailer: game.playTrailer
    readonly property alias screenshots: game.screenshots
    readonly property alias previous: game.previous
    readonly property alias portCopy: game.portCopy
    property alias detailsReady: game.detailsReady
    readonly property alias working: work.working
    readonly property alias actionPending: work.actionPending
    property alias pinStep: work.pinStep
    property alias adminId: work.adminId
    property alias adminTry: work.adminTry
    property alias errorText: work.errorText
    readonly property alias primaryKind: header.primaryKind
    readonly property alias secondaryKeys: header.secondaryKeys

    // Accept on a dimmed button (GameHeader's `actionBlocked`, RUY-1581): the one place that says why. A button
    // dimmed for another reason (a game closing, an app that needs a newer RuyaOS) has its reason on the page, or here where
    // the header had no room for that line (`unseenReason`). A dimmed Play of a ROM goes to the one Play decision (RUY-1416), which says why it cannot start (one place for that toast).
    function say(key) {
        if (key === "busy")
            Notifications.show(header.unseenReason?.text ?? GamePageText.describe("busy"), "info")
        else if (key === "import") {
            Sfx.error()                 // no drive, or an import is running: the status lines say which
            sayUnseenReason()
        } else if (key === "install" || key === "update")
            sayUnseenReason()
        else if (key === "play" && game.isPort && game.portCopy.copyState === "absent")
            Notifications.showNamed(NamedToasts.couldNotStart, game.title, "warning", "", "",
                                    PortCopy.absentText(game.item, true))
        else if (key === "play" && game.romBlockedReason !== "" && game.hasItem && playGame)
            playGame(game.item.id, game.romPlay, sheets.openPicker)
    }

    function sayUnseenReason() {
        if (header.unseenReason)
            Notifications.show(header.unseenReason.text, "info")
    }
    // What answers a press, an error or that it takes another one, is said once when the header has no room for it.
    readonly property string lostAnswer: ["detailError", "detailPressAgain"].includes(header.lostStatus?.name) ? header.lostStatus.text : ""
    onLostAnswerChanged: Qt.callLater(sayLostAnswer)    // the header finds its room over the turn
    function sayLostAnswer() {
        if (lostAnswer !== "")
            Notifications.show(lostAnswer, header.lostStatus.tone === "error" ? "error" : "info")
    }

    // Accept on a button that is not dimmed (`actionAccepted`).
    function press(key) {
        switch (key) {
        case "install":
        case "update":
            work.primaryAction()
            break
        case "play":
        case "resume":
            // The Shell's one Play decision (RUY-1416): a ROM with nothing stored (even its only app) opens the picker
            // first and the game starts on the choice; anything else starts. Resume brings the running game back.
            if (game.hasItem && !game.noLaunch && !game.closing && playGame)
                playGame(game.item.id, key === "play" && game.isRom ? game.romPlay : null, sheets.openPicker)
            break
        case "close":
            if (game.hasItem && runOption)
                runOption(game.item.id, "close")
            break
        case "import":
            sheets.openImport()
            break
        case "retry":
            game.loadDetails()
            break
        case "options":
            if (game.hasItem)
                openRequested("gameOptions", ({ id: game.item.id }))
            break
        }
    }

    Component.onCompleted: {
        if (enabled)                // a page the Shell opens is enabled later (onEnabledChanged asks then)
            game.refresh()
        Usage.setWatching(page, visible)
        Qt.callLater(ensureFocus)
    }
    onVisibleChanged: Usage.setWatching(page, visible)
    // Shown (the page opens disabled and is enabled when its slot shows it; uncovered again): the game options or the Privacy
    // page above may have changed a choice, and nothing signals one.
    onEnabledChanged: if (enabled) game.refresh()

    // ---- Focus: stops in reading order, rows of one to three; Up/Down between rows, Left/Right in a row ----

    // The rows of focus stops now on the page, the header's first.
    function headerRows() {
        return [game.trustShown && header.trustItem.opensSheet ? [header.trustItem] : [], header.actionItems()].filter(r => r.length > 0)
    }
    function blockRows() {
        return [...copySection.stopRows(),
                game.screenshotsStop ? [shotsSection.strip] : [],
                game.aboutShown ? [aboutSection.block] : [],
                game.activityStop ? [activitySection.block] : [],
                game.permsListed ? [permsSection.block] : [],
                ...portsSection.stopRows(), ...infoSection.stopRows(), ...manageSection.stopRows()].filter(r => r.length > 0)
    }

    function stopRows() {
        return headerRows().concat(blockRows())
    }

    // Where the page starts: its first button, else its first stop.
    function firstStop() {
        return header.actionItems()[0] ?? stopRows()[0]?.[0] ?? null
    }

    function focusContent() {
        rest()
        firstStop()?.forceActiveFocus()
    }

    // After a stop has gone (a button hid, a fact came): the focus goes to the first stop. `focus`, not
    // forceActiveFocus(): a page covered by another one also hides things when its fade-out ends, and
    // forcing the focus then pulled it out of the page on top (T-356).
    function ensureFocus() {
        const first = firstStop()
        if (!first || stopRows().some(r => r.some(s => s.focus)))
            return
        rest()
        first.focus = true
    }

    readonly property string stopKey: [header.primaryKind, header.secondaryKeys, infoSection.factKeys, game.trustShown, game.activityStop, game.screenshotsStop,
        game.aboutShown, game.permsListed, game.permissionsShown, game.manageShown, game.uninstallShown, game.rollbackShown, game.copyKeys, game.copyNote !== "", game.portKeys].join("#")
    onStopKeyChanged: Qt.callLater(ensureFocus)

    function moveFocus(dx, dy) {
        const top = headerRows()
        const rows = stopRows()
        const r = rows.findIndex(row => row.some(s => s.activeFocus))
        if (r < 0)
            return
        const c = rows[r].findIndex(s => s.activeFocus)
        let to = null
        if (dx !== 0) {
            to = rows[r][c + dx] ?? null
        } else if (dy > 0 && r >= top.length && atRest) {
            // The page put the focus on this block itself: Down brings the block up, and the focus has it already.
            Sfx.navigate()
            follow = true
            return
        } else if (dy < 0 && r === 0 && !atRest) {
            Sfx.navigate()          // no stop in the header: Up from the first block shows it again
            rest()
            return
        } else if (dy < 0 && r === 0) {
            upFromTop()             // the section nav
            return
        } else {
            // The header's buttons are one block for Up and Down (RUY-1415, 04 §5.6: Down from the gear continues as
            // from Play): it is left as from its first button and entered on it.
            const buttons = header.actionItems()
            const isButtons = row => buttons.length > 0 && row?.[0] === buttons[0]
            const next = rows[r + dy]
            to = next?.[isButtons(rows[r]) || isButtons(next) ? 0 : Math.min(c, next.length - 1)] ?? null
        }
        if (!to)
            return
        Sfx.navigate()
        if (dy !== 0)
            follow = true
        to.forceActiveFocus()
    }

    // ---- Scrolling: a focused block's heading comes up to the resting line, and the artwork behind it goes soft ----

    // The block and the stop that took the focus last; no block: the header.
    property Item block: null
    property Item stop: null
    property bool onFactStop: false
    // The page follows the focus once the player has moved it: a focus it set itself leaves the header in view (a page with no
    // button in its header opens on the first block, 04 §5.16 "No button in the header").
    property bool follow: false
    readonly property bool atRest: !follow || block === null
    // At rest with the focus on a block that is under the hint shade (larger UI, no button in the header): the column is up just
    // so far that the stop can be seen, and never so far that the header's words go under the bar (04 §5.16 "No button in the header").
    readonly property real restRoom: Math.max(0, header.textTop - viewport.safeTop)
    readonly property real restOffset: {
        if (!atRest || block === null || stop === null)
            return 0
        const under = viewport.topOf(stop) + stop.height - viewport.viewHeight
        return under > stop.height / 2 ? Math.min(under + Theme.spaceS * u, restRoom) : 0
    }
    // The stop the page put the focus on itself, and its block (null: the header).
    property Item openBlock: null
    property Item openStop: null
    // Where that is not enough for that stop, the gap over the first block goes from `spaceXxl` to `spaceM`, and stays so while the
    // player walks the page. Worked out with the full gap, whatever it is now: from the header's end and the stop's place in its block.
    readonly property bool gapTight: {
        if (openBlock === null || openStop === null)
            return false
        const inBlock = viewport.topOf(openStop) - openBlock.y
        return header.coverBottom + Theme.spaceXxl * u + inBlock + openStop.height - restRoom - viewport.viewHeight > openStop.height / 2
    }
    readonly property real offset: viewport.offset
    readonly property real viewHeight: viewport.viewHeight

    function rest() {
        follow = false
    }
    // A stop took the focus. `reads`: A does nothing on it.
    function stopFocused(section, item, reads) {
        block = section
        stop = item
        if (!follow) {
            openBlock = section
            openStop = item
        }
        onFactStop = reads
    }

    // About with "More" reads the whole text on Accept (the Text sheet); without it the block is only read.
    readonly property bool aboutReadable: game.aboutShown && aboutSection.block.activeFocus && aboutSection.cut
    // The header's button that took the focus last; the gear names its verb while it has the focus.
    property Item focusedButton: null
    readonly property bool gearFocused: focusedButton !== null && focusedButton.activeFocus && focusedButton.objectName === "detail_options"
    // The link row that took the focus last (Your copy, Games that use this copy): A opens the other game.
    property Item focusedLink: null
    readonly property bool linkFocused: focusedLink !== null && focusedLink.activeFocus
    readonly property var stopHints: gearFocused ? [{ action: "accept", text: qsTr("App options") }, { action: "back", text: qsTr("Back") }]
         : linkFocused ? [{ action: "accept", text: qsTr("Open") }, { action: "back", text: qsTr("Back") }]
         : activitySection.block.activeFocus ? activitySection.block.hints
         : shotsSection.strip.activeFocus ? shotsSection.hints
         : aboutReadable ? [{ action: "accept", text: qsTr("Read") }, { action: "back", text: qsTr("Back") }]
         : onFactStop && stop?.activeFocus ? backOnlyHints : selectHints
    hints: stopHints.concat([{ actions: ["tabPrev", "tabNext"], text: qsTr("Sections") }])

    // The best picture on this machine first, then the Store's where that is better (PageArtwork fades it in when it has come).
    artwork: PageArtwork {
        id: backdrop
        objectName: "detailArtwork"
        parent: page.ground
        anchors.fill: parent
        u: page.u
        // This machine's picture has had its turn: it shows, or it cannot. Set once, as the page is one item's, and only by what
        // loading answers: a change of `picture` itself must not set it, as `from` decides that.
        property bool hereDone: false
        onHasChanged: if (has) hereDone = true
        onFailed: hereDone = true
        readonly property bool hereLoads: game.behindHere.kind === "wide" || game.behindHere.kind === "pixel"
        readonly property var from: hereLoads && !hereDone ? game.behindHere : game.behindBest
        picture: from.kind === "cover" ? "" : from.picture
        pixelArt: from.kind === "pixel"
        cover: game.isApp ? "" : (game.item.art?.cover ?? "")
        textRight: page.marginX + header.textRight
        textTop: header.textTop - page.restOffset
        coverBottom: header.coverBottom - page.restOffset
        blockFocused: !page.atRest
        moving: page.moving
    }

    // The view is the whole screen: rings, grown cards and the row of screenshots draw freely to its sides, and what scrolls runs
    // into the Shell's hint shade.
    GlideColumn {
        id: viewport
        objectName: "detailViewport"
        columnName: "detailColumn"
        u: page.u
        bleedSide: page.marginX
        bleedBottom: page.marginY + Theme.hintBand(page.u)
        shadeBottom: Theme.shadeRise(page.u)     // HintShade starts this far above the content's end
        safeTop: page.topBarFoot
        restAt: safeTop + Theme.spaceM * page.u
        scrollTo: page.atRest ? null : page.block
        topOffset: page.restOffset
        focusStop: page.stop

        Keys.onPressed: event => {
            const dx = event.key === Qt.Key_Left ? -1 : event.key === Qt.Key_Right ? 1 : 0
            const dy = event.key === Qt.Key_Up ? -1 : event.key === Qt.Key_Down ? 1 : 0
            if (dx === 0 && dy === 0)
                return
            page.moveFocus(dx, dy)
            event.accepted = true
        }

        GamePageHeader {
            id: header
            objectName: "detailHeader"
            width: parent.width
            height: implicitHeight - (page.gapTight ? (Theme.spaceXxl - Theme.spaceM) * page.u : 0)
            u: page.u
            topEdge: viewport.safeTop + spareTop
            spareTop: Theme.spaceM * page.u
            shadeTop: viewport.viewHeight
            about: game
            jobs: work
            onActionAccepted: key => page.press(key)
            onActionBlocked: key => page.say(key)
            onActionFocused: button => {
                page.focusedButton = button
                page.stopFocused(null, button, false)
            }
            onSignerRequested: sheets.openSigner(header.trustItem)
            onTrustFocused: page.stopFocused(null, header.trustItem, false)
        }

        // The ROM entries a port plays (04 §5.10).
        GameLinks {
            id: copySection
            objectName: "detailCopySection"
            visible: game.copyKeys !== "" || game.copyNote !== ""
            u: page.u
            heading: qsTr("Your copy")
            keys: game.copyKeys
            note: game.copyNote
            rowPrefix: "copyRow_"
            lineOf: rom => game.portCopy.copyLine(rom)
            tailOf: rom => game.portCopy.copySize(rom)
            pictureOf: rom => ArtRoles.tile(rom.art)
            unavailableOf: rom => game.portCopy.copyUnavailable(rom)
            onOpenRequested: itemId => page.openRequested("appDetail", { id: itemId })
            onRowFocused: row => {
                const read = row === copySection.noteItem
                page.focusedLink = read ? null : row
                page.stopFocused(copySection, row, read)
            }
        }

        // ---- Screenshots ----
        ScreenshotRow {
            id: shotsSection
            objectName: "detailScreenshotsSection"
            visible: game.screenshotsShown
            u: page.u
            shots: game.screenshots
            trailer: game.playTrailer
            loading: game.screenshotsLoading && game.hasRecord
            overlay: page.overlay
            reach: page.marginX
            strip.onActiveFocusChanged: if (strip.activeFocus) page.stopFocused(shotsSection, shotsSection.strip, false)
        }

        // ---- About ----
        GameAbout {
            id: aboutSection
            objectName: "detailAboutSection"
            u: page.u
            visible: game.aboutShown
            description: game.app.description ?? ""
            notes: game.app.releaseNotes ?? ""
            version: game.app.version ?? ""
            showNotes: game.hasUpdate
            block.onActiveFocusChanged: if (block.activeFocus) page.stopFocused(aboutSection, aboutSection.block, true)
            onReadRequested: sheets.openText()
        }

        // ---- Your activity ----
        GameActivity {
            id: activitySection
            objectName: "detailActivitySection"
            visible: game.activityShown
            u: page.u
            game: game.ledger
            ready: Usage.ready
            isApp: game.isApp
            onOpenRequested: page.openRequested("activityGame", { appId: game.activityKey })
            block.onActiveFocusChanged: if (block.activeFocus) page.stopFocused(activitySection, activitySection.block, false)
        }

        GamePermissions {
            id: permsSection
            objectName: "detailPermissionsSection"
            // A Steam game and an item with no record have none. Not while GetApp failed.
            visible: game.permsSectionShown
            u: page.u
            permissions: game.app.permissions ?? []
            adds: game.updateAddsText
            addsHighRisk: game.addsHighRisk
            isApp: game.isApp
            ready: game.detailsReady
            unknown: game.permsUnknown
            block.onActiveFocusChanged: if (block.activeFocus) page.stopFocused(permsSection, permsSection.block, true)
        }

        // The ports a ROM entry is the copy of (04 §5.10).
        GameLinks {
            id: portsSection
            objectName: "detailPortsSection"
            visible: game.portKeys !== ""
            u: page.u
            heading: qsTr("Games that use this copy")
            keys: game.portKeys
            rowPrefix: "portRow_"
            // The developer, when the catalogue knows the app; a package's art is its card, else its tile.
            lineOf: port => Store.catalogue.find(a => a.id === Library.sessionAppId(port.id ?? ""))?.developer ?? ""
            pictureOf: port => (port.art?.card ?? "") || ArtRoles.tile(port.art)
            onOpenRequested: itemId => page.openRequested("appDetail", { id: itemId })
            onRowFocused: row => {
                page.focusedLink = row
                page.stopFocused(portsSection, row, false)
            }
        }

        GameInformation {
            id: infoSection
            objectName: "detailInformation"
            u: page.u
            about: game
            onRowFocused: row => page.stopFocused(infoSection, row, true)
        }

        GameManage {
            id: manageSection
            objectName: "detailManage"
            // An installed Flatpak with no job on it: the Store's own (Uninstall), a .play app too (Permissions).
            visible: game.permissionsShown || game.manageShown
            u: page.u
            about: game
            onPermissionsRequested: page.openRequested("appPermissions", ({ appId: game.appId }))
            onRollbackRequested: page.uninstallConfirm?.openRollback(game.appId, game.title, game.previousVersion)
            onUninstallRequested: page.uninstallConfirm?.open(game.appId, game.title)
            onRowFocused: row => page.stopFocused(manageSection, row, false)
        }
    }

    GamePageSheets {
        id: sheets
        u: page.u
        overlay: page.overlay
        about: game
        text: aboutSection
        onFocusLost: page.focusContent()
        onGameChosen: {
            if (game.hasItem && page.playGame)
                page.playGame(game.item.id, null, null)
        }
        onStoreRequested: (system, systemName) => page.openRequested("storeSystem", { system: system, systemName: systemName })
    }
}
