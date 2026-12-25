pragma Singleton
import QtQuick
import RuyaShell

// The words of installing a .play package from a drive (04 §5.4, RUY-98): the sources page, the package page,
// the confirm sheet, the progress line and the result dialog read their sentences here, so a status means the
// same thing wherever it shows. The trust words (badge, signer, permissions) are PlayTrust's.
//
// Every function reads `language`, so a binding that calls one is evaluated again when the UI language changes.
QtObject {
    id: root

    readonly property string language: DeviceSettings.language

    // Whether this profile may see "Install from USB" at all. True today: a Standard profile sees it and an admin's
    // PIN gates the install (05 §18 item 4). Restricted profiles (parental controls, T-211) get false here once
    // that flag exists; the Store's entry, Settings -> Storage and the sources page all read this one property.
    // It is also false while ruya-play is not running (`Play.available`): the list would be empty even with a stick
    // plugged in (RUY-809).
    readonly property bool installFromUsbAllowed: Play.available

    // "Folder" / "ZIP file": what a source is, under its name.
    function kindText(kind) {
        if (language === undefined)
            return ""
        return kind === "zip" ? qsTr("ZIP file") : qsTr("Folder")
    }

    function controllerText(level) {
        if (language === undefined)
            return ""
        return level === "full" ? qsTr("Full controller support")
             : level === "partial" ? qsTr("Partial controller support")
             : qsTr("Needs keyboard and mouse")
    }

    // The age badge's words (the Store page's).
    function ageText(label) {
        if (language === undefined)
            return ""
        return label === "all" ? qsTr("All ages") : !label ? qsTr("Not rated") : qsTr("Ages %1").arg(label)
    }

    // "Version 1.142.0 · 4.7 GB · 1-2 players · Full controller support"
    function metaLine(info, sizeText) {
        if (language === undefined || !info)
            return ""
        return qsTr("Version %1 · %2 · %3 players · %4").arg(info.version ?? "").arg(sizeText)
            .arg(info.players ?? "").arg(controllerText(info.controller))
    }

    // The three things a player is told while a job runs; the fourth phase word covers the last two phases.
    function phaseWords(phase) {
        if (language === undefined)
            return ""
        switch (phase) {
        case "staging": return qsTr("Copying from the USB drive")
        case "verifying": return qsTr("Checking the signature")
        case "vetting-art": return qsTr("Checking the pictures")
        case "removing": return qsTr("Uninstalling")
        }
        return qsTr("Installing")
    }

    // Cancel is offered until the point of no return (from `committing` on the service says "too-late").
    function cancelAllowed(phase) {
        return phase !== "committing" && phase !== "installing"
    }

    function progressLine(phase, percent) {
        if (language === undefined)
            return ""
        return qsTr("%1 · %2 %").arg(phaseWords(phase)).arg(percent)
    }

    // The sentence of a JobFinished status other than ok and cancelled (the result dialog). `toFree` = the bytes
    // the player has to free (disk-full), already formatted. `kind` = the job's kind, "install" when absent: only
    // `app-running` (the service's running-app guard, 05 §7.3, RUY-1265) says something else per kind; an install
    // that meets a running game is an update.
    function jobStatusText(status, toFree, kind) {
        if (language === undefined)
            return ""
        switch (status) {
        case "app-running":
            return kind === "rollback" ? qsTr("Close the game to roll it back.")
                 : kind === "remove" ? qsTr("Close the game to uninstall it.")
                 : qsTr("Close the game to update it.")
        case "invalid-package": return qsTr("This package is damaged or incomplete. Copy it to the USB drive again.")
        case "bad-signature": return qsTr("This package was changed after it was signed. Get a fresh copy from the developer.")
        case "different-developer": return qsTr("This isn't the same developer as the installed game. An admin can forget this game's data and key in Options.")
        case "needs-developer-mode": return qsTr("Unsigned packages need developer mode. An admin can turn it on in Settings.")
        case "revoked": return qsTr("This game was removed for safety and can't be installed.")
        case "unsupported": return qsTr("This game needs a newer RuyaOS. Update the system, then try again.")
        case "disk-full": return qsTr("There isn't enough space. Free %1, then try again.").arg(toFree ?? "")
        case "offline": return qsTr("You need the internet once to install this game. Connect, then try again.")
        }
        return qsTr("The install didn't finish. Try again.")
    }

    // The error toast of a method status other than ok (the call was refused): { title, detail }, the title one
    // sentence with no full stop and the next step in the detail line (04 section 6).
    function methodToast(status) {
        if (language === undefined)
            return { title: "", detail: "" }
        switch (status) {
        case "forbidden": return { title: qsTr("Only an admin can install from USB"), detail: "" }
        case "busy": return { title: qsTr("Another install is running"), detail: qsTr("Try again when it ends.") }
        case "unknown-source": return { title: qsTr("The USB drive was removed"), detail: qsTr("Plug it in, then try again.") }
        case "too-late": return { title: qsTr("It's too late to cancel"), detail: qsTr("The install is finishing.") }
        }
        return { title: qsTr("Something went wrong"), detail: qsTr("Try again.") }
    }

    function showMethodRefused(status) {
        const t = methodToast(status)
        Notifications.show(t.title, "error", "", "", t.detail)
    }

    // Why Install is dimmed on the package page: "" when the package can be installed. It follows the service's
    // verdict (what Install would end with); a package that needs a newer system is "unsupported" too.
    function blockReason(info) {
        if (language === undefined || !info)
            return ""
        const verdict = info.verdict ?? "ok"
        if (verdict === "ok")
            return info.requirement === "unsupported" ? jobStatusText("unsupported") : ""
        if (verdict === "bad-signature")
            return qsTr("It can't be installed. Get a fresh copy from the developer.")
        const first = info.problems && info.problems.length > 0 ? info.problems[0] : null
        // A package without its file table is a whole copy of something unfinished: `ruya-pack build` never ran (RUY-2268).
        if (verdict === "invalid-package" && first && first.code === "package.no_table")
            return qsTr("This package isn't finished. Build it with ruya-pack, or get a finished copy from the developer.")
        // A package refused for a permission above its tier's ceiling is not damaged: the first problem names
        // the permission (`/permissions/<key>`), and the advice is a signed version (05 §8, RUY-884).
        if (verdict === "invalid-package" && first && first.code === "ceiling.refused")
            return qsTr("This game is not signed, so it may not have this permission: %1. Ask the developer for a signed version.")
                .arg(PlayTrust.permissionWords(first.path.substring(first.path.lastIndexOf("/") + 1)))   // an unknown key shows itself
        return jobStatusText(verdict)
    }

    // The toasts of an install that ends while its package page is closed (the page's own result is its toast or dialog).
    function installedToast() {
        return language === undefined ? "" : qsTr("Installed", "Toast: the install finished")
    }

    function notInstalledToast() {
        return language === undefined ? "" : qsTr("Not installed", "Toast: the install failed")
    }

    // An installed game that was revoked after it was installed: Play is replaced by Remove and this line.
    function revokedInstalledLine() {
        return language === undefined ? "" : qsTr("It won't start. You can still remove it.")
    }

    function removeLabel() {
        return language === undefined ? "" : qsTr("Remove")
    }

    // ---- Rolling an updated game back to the build Play1 kept (RUY-1245, RUY-1246) ----

    // The row on the game page: `version` is the kept build's own text (from its play.json), cut so the row survives it; ""
    // when it does not tell the two builds apart.
    function rollbackLabel(version) {
        return language === undefined ? "" : version === "" ? qsTr("Undo the last update")
                                                            : qsTr("Roll back to %1").arg(Notifications.named(version))
    }

    // The line of the rollback's confirm card, for the same `version`.
    function rollbackLine(version) {
        return language === undefined ? ""
             : version === "" ? qsTr("The game goes back to how it was before. Saved games and settings stay on this console.")
             : qsTr("Goes back to version %1. Saved games and settings stay on this console.").arg(Notifications.named(version))
    }

    function notRolledBackToast() {
        return language === undefined ? "" : qsTr("Not rolled back", "Toast: the rollback failed")
    }

    // The sentence of a Rollback that ended or was refused: a method status (forbidden, busy, no-previous, unknown-app)
    // or a JobFinished status (api/dbus/org.ruyaos.Play1.xml). The game itself is as it was after any of them.
    // different-developer, unsupported, revoked and disk-full have their own words here on purpose: jobStatusText's are
    // about a package being installed ("forget this game's data and key", "needs a newer RuyaOS", "can't be installed",
    // "Free %1"), which a rollback to the kept build is not (rollback.key_changed, prefix_epoch/runner_changed, no size known).
    function rollbackStatusText(status) {
        if (language === undefined)
            return ""
        switch (status) {
        case "forbidden": return qsTr("Only an admin can roll a game back.")
        case "busy": return qsTr("Another change to this game is running. Try again when it ends.")
        case "no-previous": return qsTr("There is no earlier version to go back to.")
        case "different-developer": return qsTr("The earlier version is from a different developer, so it can't be restored.")
        case "unsupported": return qsTr("The earlier version can't use this version's saved games, so it wasn't restored.")
        case "revoked": return qsTr("The earlier version was removed for safety and can't be restored.")
        case "disk-full": return qsTr("There isn't enough space. Free some, then try again.")
        // The same words as an install says: the meaning is the same (the guard, developer mode).
        case "app-running":
        case "needs-developer-mode": return jobStatusText(status, "", "rollback")
        }
        return qsTr("The game wasn't rolled back. Try again.")
    }
}
