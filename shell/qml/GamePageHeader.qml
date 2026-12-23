pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The game page's header (02 §1.8): what the shared header says for each state of the item: its badges, its buttons and its
// status lines. The page acts on them (`actionAccepted`, `actionBlocked`).
//
//   about, jobs       the page's GamePageItem and GamePageJob
//   primaryKind       the first button, by the state; secondaryKeys the others
//   trustItem         the trust row; `signerRequested()` is Accept on it, `trustFocused()` its focus
AppDetailHeader {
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
            return about.hasRecord && !about.isPlay ? "install" : ""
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
        case "close": return about.isApp ? qsTr("Close app") : qsTr("Close game")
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
        case "options": return qsTr("Game options")
        case "update": return qsTr("Update")
        case "close": return about.isApp ? qsTr("Close app") : qsTr("Close game")
        case "retry": return qsTr("Try again")
        }
        return ""
    }

    badges: [
        { name: "detailNeedsCopy", shown: about.portCopy.badgeText !== "", text: about.portCopy.badgeText },
        { name: "detailSource", shown: about.hasRecord || about.isSteam || about.isRom,
          text: about.hasRecord ? GamePageText.sourceText(about.app.source ?? "") : about.isRom ? InstallationText.sourceName("rom") : qsTr("Steam"),
          kind: about.hasRecord ? GamePageText.sourceKind(about.app.source ?? "") : "neutral" },
        { name: "detailUnavailable", shown: (about.isRom && InstallationText.unavailable(about.item)) || about.portCopy.match === "absent",
          text: qsTr("Unavailable", "A card's state pill: the game's files are not connected") },
        { name: "detailAge", shown: about.hasRecord, text: GamePageText.ageText(about.app.ageRating ?? "") },
        { name: "detailRunning", shown: about.running, kind: "success", text: qsTr("Running") },
        { name: "detailUpdateBadge", shown: about.hasUpdate, kind: "info", text: qsTr("Update ready") }
    ]
    // A game installed more than once says which installation Play uses (RUY-137).
    line: [about.hasRecord ? (about.app.developer ?? "") : about.isSteam ? qsTr("Installed through Steam") : InstallationText.romLine(about.item),
           about.installations.length > 1 ? InstallationText.playUses(about.installations) : ""].filter(t => t !== "").join(" · ")
    lineLabel.objectName: "detailDeveloper"
    summary: about.hasRecord ? (about.app.summary ?? "") : ""
    summaryLabel.objectName: "detailSummary"
    // The buttons by state: the primary one, then the secondary ones (keys only change the buttons).
    actions: {
        const list = []
        if (primaryKind !== "")
            list.push({ key: primaryKind, name: "detailPrimary", primary: true, text: primaryText(), dimmed: primaryDimmed() })
        for (const key of secondaryKeys !== "" ? secondaryKeys.split("|") : [])
            list.push({ key: key, name: "detail_" + key, text: secondaryText(key), icon: key === "options" ? "settings" : "" })
        return list
    }

    status: [
        // A ROM: which app Play starts, or what comes first (RUY-1702); while the drive is absent, that
        // reason in place of the Play with line.
        { name: "detailPlayWith", shown: about.isRom && about.romStatusLine !== "", text: about.romStatusLine },
        // A port that needs your copy: what its state means, then one more line (04 §5.10).
        { name: "detailPortCopy", shown: about.isPort && about.portCopy.statusText !== "", text: about.portCopy.statusText },
        { name: "detailPortNote", shown: about.isPort && about.portCopy.noteText !== "", tone: about.portCopy.noteTone,
          text: about.portCopy.noteText },
        { name: "detailPhase", shown: jobs.working,
          text: qsTr("%1 % · It keeps going if you leave this page.").arg(about.job ? about.job.percent : 0) },
        { name: "detailDownload", shown: downloadLine !== "" && !jobs.working && !about.installed, text: downloadLine },
        { name: "detailUpdateReady", shown: about.hasUpdate && !jobs.working,
          text: (about.app.version ?? "") !== "" ? qsTr("Update ready: version %1").arg(about.app.version) : qsTr("Update ready") },
        // An app that needs a newer RuyaOS cannot be installed; one already installed keeps running.
        { name: "detailCompat", shown: !about.compatible, bold: true,
          text: about.installed ? qsTr("Needs a newer RuyaOS than this console has. It stays installed.") : qsTr("Needs a newer RuyaOS") },
        { name: "detailUpdateAdds", shown: about.newPermissions.length > 0, tone: about.addsHighRisk ? "warning" : "",
          text: qsTr("The update adds: %1").arg(about.newPermissions.map(p => PermissionText.words(p)).join(", ")) },
        { name: "detailAdminNote", shown: about.needsAdminPin,
          text: about.installed ? qsTr("An admin's PIN is needed to update this app.") : qsTr("An admin's PIN is needed to install this app.") },
        { name: "detailStoreDown", shown: about.storeDown && !about.noLaunch, text: qsTr("Store details are unavailable right now.") },
        { name: "detailError", shown: jobs.errorText.length > 0, tone: "error", text: jobs.errorText }
    ]

    art {
        objectName: "detailHero"
        appId: header.about.appId !== "" ? header.about.appId : (header.about.item.id ?? "")
        appName: header.about.title
        picture: header.about.app.hero || ArtRoles.wide(header.about.item.art)
    }

    belowLine: Row {
        objectName: "detailControllerLine"
        visible: header.about.hasRecord
        topPadding: Theme.spaceXs * header.u
        height: 40 * header.u + topPadding
        spacing: Theme.spaceXs * header.u

        Icon {
            anchors.verticalCenter: parent.verticalCenter
            u: header.u
            name: "sports_esports"
        }
        Text {
            objectName: "detailController"
            anchors.verticalCenter: parent.verticalCenter
            text: GamePageText.controllerText(header.about.app.controller ?? "none")
            color: Theme.text
            font.pixelSize: Theme.typeCaption * header.u
        }
    }

    // No launch path (a Steam game): a message in place of the buttons.
    Item {
        width: parent.width
        visible: header.about.noLaunch && header.primaryKind === ""
        height: visible ? Theme.rowHeight * header.u + (Theme.spaceXl - Theme.spaceS) * header.u : 0

        SettingRow {
            objectName: "detailNoLaunch"
            y: (Theme.spaceXl - Theme.spaceS) * header.u
            width: parent.width
            u: header.u
            kind: "info"
            enabled: false
            label: qsTr("Start this game from Steam for now.")
        }
    }

    // Who signed the package (a .play app), below the buttons as it is in the focus order: Down from Play lands here.
    Item {
        width: parent.width
        visible: header.about.trustShown
        height: visible ? trustRow.height + Theme.spaceM * header.u : 0

        TrustRow {
            id: trustRow
            objectName: "detailTrustRow"
            y: Theme.spaceM * header.u
            u: header.u
            info: header.about.playInfo
            onActivated: header.signerRequested()
            onActiveFocusChanged: if (activeFocus) header.trustFocused()
        }
    }

    Item {
        width: parent.width
        visible: header.jobs.working
        height: visible ? 2 * Theme.spaceS * header.u : 0

        ProgressBar {
            objectName: "detailProgress"
            fillName: "detailProgressFill"
            visible: header.jobs.working
            y: Theme.spaceS * header.u
            width: parent.width
            u: header.u
            trackColor: Theme.blurMax > 0 ? Theme.glass : Theme.glassOpaque
            value: (header.about.job ? header.about.job.percent : 0) / 100
        }
    }
}
