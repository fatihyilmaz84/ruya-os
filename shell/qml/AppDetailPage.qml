pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The game page (spec 02 §1.8, 04 §5 "Game page"): one page per Library or Store item, a header that changes with the state,
// then the blocks. Opened as Shell.openPage("appDetail", { id }) with a Library item id (the Home hero, every Options menu's
// Details) or { appId } with a Flatpak app id (the Store); both show the same item.
//
// The page holds the order of the blocks, the focus and the scrolling. What it is about is GamePageItem, the install, update
// and removal GamePageJob, what the header says GamePageHeader, the sheets it opens GamePageSheets; each block is a file of
// its own.
Page {
    id: page

    title: game.title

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
    readonly property alias primaryKind: header.primaryKind
    readonly property alias secondaryKeys: header.secondaryKeys

    // Accept on a dimmed button (AppDetailHeader's `actionBlocked`, RUY-1581): the one place that says why. A button
    // dimmed for another reason (a game closing, an app that needs a newer RuyaOS) has its reason on the page. A dimmed
    // Play of a ROM goes to the one Play decision (RUY-1416), which says why it cannot start (one place for that toast).
    function say(key) {
        if (key === "busy")
            Notifications.show(GamePageText.describe("busy"), "info")
        else if (key === "import")
            Sfx.error()                 // no drive, or an import is running: the status lines say which
        else if (key === "play" && game.isPort && game.portCopy.copyState === "absent")
            Notifications.show(game.portCopy.statusText, "info")
        else if (key === "play" && game.romBlockedReason !== "" && game.hasItem && playGame)
            playGame(game.item.id, game.romPlay, sheets.openPicker)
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
    // The rows of focus stops now on the page: the buttons, This app can, the facts two by two, Uninstall.
    function stopRows() {
        const rows = [header.actionItems()]
        if (game.trustShown && header.trustItem.opensSheet)
            rows.push([header.trustItem])
        rows.push(...copySection.stopRows(), ...portsSection.stopRows())
        if (game.activityStop)
            rows.push([activitySection.block])
        if (game.screenshotsStop)
            rows.push([shotsSection.strip])
        if (game.aboutShown)
            rows.push([aboutSection.block])
        if (game.permsListed)
            rows.push([permsSection.block])
        rows.push(...infoSection.stopRows(), ...manageSection.stopRows())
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

    readonly property string stopKey: [header.primaryKind, header.secondaryKeys, infoSection.factKeys, game.trustShown, game.activityStop, game.screenshotsStop,
        game.aboutShown, game.permsListed, game.permissionsShown, game.manageShown, game.uninstallShown, game.rollbackShown, game.copyKeys, game.portKeys].join("#")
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
    readonly property bool aboutReadable: game.aboutShown && aboutSection.block.activeFocus && aboutSection.cut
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

    // A stop took the focus: scroll to its section, and the hints of its kind.
    function stopFocused(section, fact) {
        if (moved)
            scrollTo = section
        onFactStop = fact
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

        GamePageHeader {
            id: header
            width: parent.width
            u: page.u
            about: game
            jobs: work
            onActionAccepted: key => page.press(key)
            onActionBlocked: key => page.say(key)
            onActionFocused: button => {
                page.focusedButton = button
                page.stopFocused(header, false)
            }
            onSignerRequested: sheets.openSigner(header.trustItem)
            onTrustFocused: page.stopFocused(header, false)
        }

        // The ROM entries a port plays (04 §5.10).
        GameLinks {
            id: copySection
            objectName: "detailCopySection"
            visible: game.copyKeys !== ""
            u: page.u
            heading: qsTr("Your copy")
            keys: game.copyKeys
            rowPrefix: "copyRow_"
            lineOf: rom => game.portCopy.copyLine(rom)
            tailOf: rom => game.portCopy.copySize(rom)
            pictureOf: rom => ArtRoles.tile(rom.art)
            unavailableOf: rom => game.portCopy.copyUnavailable(rom)
            onOpenRequested: itemId => page.openRequested("appDetail", { id: itemId })
            onRowFocused: row => {
                page.focusedLink = row
                page.stopFocused(copySection, false)
            }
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
                page.stopFocused(portsSection, false)
            }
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
            block.onActiveFocusChanged: if (block.activeFocus) page.stopFocused(header, false)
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
            reach: page.sideBleed
            strip.onActiveFocusChanged: if (strip.activeFocus) page.stopFocused(shotsSection, false)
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
            block.onActiveFocusChanged: if (block.activeFocus) page.stopFocused(aboutSection, true)
            onReadRequested: sheets.openText()
        }

        GamePermissions {
            id: permsSection
            objectName: "detailPermissionsSection"
            // A Steam game and an item with no record have none. Not while GetApp failed.
            visible: game.permsSectionShown
            u: page.u
            permissions: game.app.permissions ?? []
            ready: game.detailsReady
            block.onActiveFocusChanged: if (block.activeFocus) page.stopFocused(permsSection, true)
        }

        GameInformation {
            id: infoSection
            objectName: "detailInformation"
            u: page.u
            about: game
            onRowFocused: page.stopFocused(infoSection, true)
        }

        GameManage {
            id: manageSection
            objectName: "detailManage"
            // An installed Flatpak with no job on it: the Store's own (Uninstall), a .play app too (Permissions).
            visible: game.permissionsShown || game.manageShown
            u: page.u
            about: game
            onPermissionsRequested: page.openRequested("appPermissions", ({ appId: game.appId }))
            onRollbackRequested: page.uninstallConfirm?.openRollback(game.appId, game.title, game.previous.version)
            onUninstallRequested: page.uninstallConfirm?.open(game.appId, game.title)
            onRowFocused: page.stopFocused(manageSection, false)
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
