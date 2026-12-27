pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The game page's header (02 §1.8, 04 §5.16): what the kit's GameHeader says for each state of the item: its cover, badges,
// facts line, buttons and status lines. The page acts on the buttons (`actionAccepted`, `actionBlocked`).
//
//   about, jobs       the page's GamePageItem and GamePageJob
//   primaryKind       the first button, by the state; secondaryKeys the others
//   trustItem         the trust row; `signerRequested()` is Accept on it, `trustFocused()` its focus
GameHeader {
    id: header

    required property GamePageItem about
    required property GamePageJob jobs
    readonly property alias trustItem: trustRow

    signal signerRequested()
    signal trustFocused()

    // ---- Header: the buttons by state (keys only: the models never change with a progress tick or the language) ----
    // "" none | install | update | import (a port that needs your copy) | play | resume | close | busy (a Store job) | closing
    readonly property string primaryKind: {
        if (jobs.working)
            return "busy"
        // A .play app is installed by Play1 only; one it removed is still in the catalogue (the local remote keeps the
        // commit) and the Store refuses to install it (play-managed, RUY-1244).
        if (!about.installed)
            return about.hasRecord && !about.isPlay && !jobs.refused ? "install" : ""
        if (about.isPort && about.portCopy.match === "needs")
            return about.portCopy.button     // "import", or "" for a guest (no button)
        if (about.noLaunch)
            return ""
        if (!about.hasItem)       // installed, but the Library does not list it (yet): nothing to start, an update is the verb
            return about.hasUpdate ? "update" : ""
        if (about.closing)
            return "closing"
        if (about.running)
            return about.canResume ? "resume" : "close"
        return "play"           // a ROM's is dimmed while romBlockedReason says why
    }
    // The secondary buttons, "|" separated: options (the gear) | update | close | retry.
    readonly property string secondaryKeys: {
        const keys = []
        // The game's options (RUY-1415, RUY-1684, 04 §5.6): the gear right after Play, for an item whose options page
        // has a row (GameOptions.has: a ROM, two or more installations, a .play game with a runner).
        if (about.hasItem && GameOptions.has(about.item))
            keys.push("options")
        if (!jobs.working && about.installed && !about.closing) {
            if (about.running && about.canResume)
                keys.push("close")
            if (primaryKind === "play" && about.hasUpdate)
                keys.push("update")
        }
        if (!jobs.working && about.storeDown && !about.noLaunch)
            keys.push("retry")
        return keys.join("|")
    }

    function primaryText() {
        switch (primaryKind) {
        case "install": return qsTr("Install")
        case "update": return qsTr("Update")
        case "import": return qsTr("Import from USB")
        case "play": return about.isApp ? qsTr("Open", "Button: start an app (a game says Play)") : qsTr("Play")
        case "resume": return qsTr("Resume")
        case "close": return qsTr("Close app")
        case "busy": return jobs.phaseText()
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
        case "update": return !about.compatible
        case "import": return about.portCopy.dimmed
        case "play": return about.romBlockedReason !== "" || (about.isPort && about.portCopy.dimmed)
        }
        return false
    }

    // The status line of the sizes before an install: "Download 1.2 GB · 3.4 GB on disk", either half, or "".
    readonly property string downloadLine: {
        const download = (about.app.downloadSize ?? 0) > 0 ? Storage.formatBytes(about.app.downloadSize) : ""
        const disk = (about.app.installedSize ?? 0) > 0 ? Storage.formatBytes(about.app.installedSize) : ""
        return download !== "" && disk !== "" ? qsTr("Download %1 · %2 on disk").arg(download).arg(disk)
             : download !== "" ? qsTr("Download %1").arg(download)
             : disk !== "" ? qsTr("%1 on disk").arg(disk) : ""
    }

    function secondaryText(key) {
        switch (key) {
        case "options": return qsTr("App options")
        case "update": return qsTr("Update")
        case "close": return qsTr("Close app")
        case "retry": return qsTr("Try again")
        }
        return ""
    }

    // Nothing here takes the focus: it starts on the first block, which then has to be seen (04 §5.16 "No button in the header").
    readonly property bool noStop: primaryKind === "" && secondaryKeys === "" && !(about.trustShown && trustRow.opensSheet)
    coverLeast: noStop ? 200 : 300 // token-ok: component-local, 04 §5.16 "Cover"
    // Without the cover that block needs more room still: the title on one line and no facts line (Information has the facts).
    leastStep: noStop && !coverShown ? 3 : 0

    itemId: about.hasItem ? about.item.id : about.appId
    title: about.title
    logo: about.playArt.logo ?? ""
    art: about.coverArt
    game: !about.isApp

    // Its files, or the copy it plays, are on a drive that is away: the pill, and the line that says so unless the game runs on.
    readonly property bool filesAway: (about.isRom && InstallationText.unavailable(about.item)) || about.portCopy.match === "absent"
    readonly property AwayFade awayFade: AwayFade {
        text: !header.filesAway || replaced ? "" : header.about.isRom ? header.about.romStatusLine : header.about.portCopy.statusText
        replaced: header.about.running || header.about.closing
    }
    leavingOpacity: awayFade.shown

    // States only (04 §5.16); what a game is and where it comes from is in Information.
    badges: [
        { name: "detailTrustBadge", shown: about.trustShown && trust.kind === "error", kind: "error", text: trust.badge ?? "" },
        { name: "detailNeedsCopy", shown: about.portCopy.badgeText !== "", text: about.portCopy.badgeText },
        { name: "detailUnavailable", shown: filesAway || awayFade.leaving, leaving: awayFade.leaving,
          text: qsTr("Unavailable", "A card's state pill: the game's files are not connected") },
        { name: "detailRunning", shown: about.running, kind: "success", text: qsTr("Running") },
        { name: "detailUpdateBadge", shown: about.hasUpdate, kind: "info", text: qsTr("Update ready") }
    ]
    readonly property var trust: PlayTrust.describe(about.playInfo)

    facts: about.isSteam ? [InstallationText.sourceName("steam"), about.lastPlayedText]
         : about.isRom ? about.lastPlayedText !== "" ? [about.item.romSystemName ?? "", about.lastPlayedText] : [InstallationText.romLine(about.item)]
         : !about.installed ? [about.app.developer ?? "", about.hasRecord ? GamePageText.controllerText(about.app.controller ?? "none") : ""]
         : [about.app.developer ?? "", about.lastPlayedText, about.timePlayedText]
    summary: about.installed ? "" : (about.app.summary ?? "")
    // The buttons by state: the primary one, then the secondary ones (keys only change the buttons).
    actions: {
        const list = []
        if (primaryKind !== "")
            list.push({ key: primaryKind, name: "detailPrimary", primary: true, text: primaryText(), dimmed: primaryDimmed() })
        for (const key of secondaryKeys !== "" ? secondaryKeys.split("|") : [])
            list.push({ key: key, name: "detail_" + key, text: secondaryText(key), icon: key === "options" ? "settings" : "" })
        return list
    }

    // The oldest first: the latest two show, so what stops the player or just happened comes last (04 §5.16 "Status lines").
    // `reason`: the line that says why the first button is dimmed. Its state can outlast that button (a job runs, the game closes),
    // so each one names the button it explains; at most one is true.
    status: [
        // A ROM: which app Play starts, or what comes first (RUY-1702); while the drive is absent, that reason instead.
        // What takes the reason's place comes when that has faded.
        { name: "detailPlayWith", shown: about.isRom && (awayFade.leaving || about.romStatusLine !== ""),
          text: awayFade.leaving ? awayFade.drawn : about.romStatusLine, leaving: awayFade.leaving,
          reason: primaryKind === "play" && about.romBlockedReason !== "" },
        // A port that needs your copy: what its state means, then one more line (04 §5.10).
        { name: "detailPortCopy", shown: about.isPort && (awayFade.leaving || about.portCopy.statusText !== ""),
          text: awayFade.leaving ? awayFade.drawn : about.portCopy.statusText, leaving: awayFade.leaving,
          reason: (primaryKind === "import" && about.portCopy.copyState === "importing") || (primaryKind === "play" && about.portCopy.copyState === "absent") },
        { name: "detailPortNote", shown: about.isPort && about.portCopy.noteText !== "", tone: about.portCopy.noteTone, text: about.portCopy.noteText,
          reason: primaryKind === "import" && about.portCopy.copyState === "nodrive" },
        // A game installed more than once says which installation Play uses (RUY-137).
        { name: "detailInstallations", shown: about.installations.length > 1, text: InstallationText.playUses(about.installations) },
        { name: "detailDownload", shown: downloadLine !== "" && !jobs.working && !about.installed && !jobs.refused, text: downloadLine },
        { name: "detailUpdateReady", shown: about.hasUpdate && !jobs.working,
          text: (about.app.version ?? "") !== "" ? qsTr("Update ready: version %1").arg(about.app.version) : qsTr("Update ready") },
        // Not while the error line says it: the permissions can't be read, so a PIN is needed.
        { name: "detailAdminNote", shown: about.needsAdminPin && !jobs.refused && !(jobs.errorText !== "" && jobs.errorUnread),
          text: about.permsUnknown ? (about.installed ? qsTr("What this update may do can't be read right now, so updating needs an admin's PIN.")
                                                      : qsTr("What this app may do can't be read right now, so installing needs an admin's PIN."))
              : about.installed ? qsTr("An admin's PIN is needed to update this app.") : qsTr("An admin's PIN is needed to install this app.") },
        // After the PIN line, so that it is the one that stays where there is room for one (the PIN pad says itself what it is for).
        { name: "detailUpdateAdds", shown: about.newPermissions.length > 0, tone: about.addsHighRisk ? "warning" : "",
          text: about.updateAddsText },
        // Install or Update was pressed before the page showed what it grants. The PIN line says already what can't be read.
        { name: "detailPressAgain", shown: jobs.pressAgain && about.needsYes && !jobs.working,
          text: (!about.permsUnknown ? qsTr("Check what this app can do, then press %1 again.")
               : about.needsAdminPin ? qsTr("Press %1 again to go on.")
               : qsTr("What this app may do can't be read right now. Press %1 again to go on."))
                .arg(about.installed ? qsTr("Update") : qsTr("Install")) },
        { name: "detailStoreDown", shown: about.storeDown && !about.noLaunch, text: qsTr("Store details are unavailable right now.") },
        // An app that needs a newer RuyaOS cannot be installed; one already installed keeps running.
        { name: "detailCompat", shown: !about.compatible, bold: true, reason: primaryKind === "install" || primaryKind === "update",
          text: about.installed ? qsTr("Needs a newer RuyaOS than this console has. It stays installed.") : qsTr("Needs a newer RuyaOS") },
        // No launch path (a Steam game): what to do, where the buttons would stand.
        { name: "detailNoLaunch", shown: about.noLaunch && primaryKind === "", keep: true, text: qsTr("Start this game from Steam for now.") },
        { name: "detailPhase", shown: jobs.working, reason: primaryKind === "busy",
          text: (about.job?.percent ?? 0) === 0 && about.job?.state !== "running"       // nothing is known yet
              ? qsTr("%1 · It keeps going if you leave this page.", "%1 is the phase, as Waiting…").arg(jobs.phaseText())
              : qsTr("%1 · %2 % · It keeps going if you leave this page.", "%1 is the phase, as Downloading…").arg(jobs.phaseText()).arg(about.job.percent) },
        { name: "detailError", shown: jobs.errorText.length > 0, tone: "error", text: jobs.errorText }
    ]

    // Who signed the package (a .play app), above the buttons until RUY-2156 makes it a fact.
    Item {
        width: trustRow.width
        readonly property bool signerShown: header.about.trustShown && (header.trust.line ?? "") !== ""
        visible: signerShown
        height: signerShown ? trustRow.height + (header.jobs.working ? Theme.spaceS * header.u : 0) : 0

        TrustRow {
            id: trustRow
            objectName: "detailTrustRow"
            u: header.u
            info: header.about.playInfo
            width: Math.min(implicitWidth, header.textWidth)
            onActivated: header.signerRequested()
            onActiveFocusChanged: if (activeFocus) header.trustFocused()
        }
    }

    ProgressBar {
        objectName: "detailProgress"
        fillName: "detailProgressFill"
        visible: header.jobs.working
        width: parent.width
        u: header.u
        trackColor: Theme.blurMax > 0 ? Theme.glass : Theme.glassOpaque
        value: (header.about.job ? header.about.job.percent : 0) / 100
    }
}
