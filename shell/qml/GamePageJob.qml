pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The game page's one job at a time on its app (02 §1.8): Install and Update with the admin's PIN they may need, and the
// Uninstall and Roll back the shared dialog starts. It owns no picture: the page shows `phaseText()`, `about.job.percent` and
// `errorText`.
//
//   primaryAction()   Accept on Install or Update; it waits for the record's details when they are not in yet
Item {
    id: jobs
    visible: false

    required property Page owner
    required property GamePageItem about

    property bool actionPending: false

    property string pinStep: "idle"    // idle | pin | working
    property string adminId: ""
    // A request of this page is unanswered (it may be queued behind another job, with no progress
    // yet), or a job of this app runs: started here, by another page, or found by the Store when
    // the shell started (Store.jobs, T-191).
    property bool requested: false
    readonly property bool working: requested || about.job !== null
    property string kind: ""       // "install" | "update" | "uninstall" | "rollback" while requested
    property string errorText: ""
    // The Store refused this app for good (`refused`): the page does not offer Install again.
    property bool refused: false

    function phaseText() {
        if (!jobs.about.job)
            return qsTr("Waiting…")
        // Play's job record has no kind: only a rollback this page asked for says so (the page's own `kind`).
        if (jobs.kind === "rollback")
            return jobs.about.previous !== null && jobs.about.previousVersion === "" ? qsTr("Undoing the update…") : qsTr("Rolling back…")
        switch (jobs.about.job.phase) {
        case "download": return qsTr("Downloading…")
        case "install": return qsTr("Installing…")
        case "update": return qsTr("Updating…")
        case "remove": return qsTr("Removing…")
        }
        return qsTr("Working…")
    }

    function start(what) {
        if (jobs.working)
            return
        jobs.errorText = ""
        jobs.kind = what
        jobs.requested = true
        if (what === "install")
            Store.install(jobs.about.appId)
        else if (what === "update")
            Store.update(jobs.about.appId)
    }

    function startAdminPin() {
        const admin = Profiles.profiles.find(p => p.role === "admin")
        if (!admin) {
            jobs.errorText = ProfileStatus.describe("not-allowed", 0, 0)
            return
        }
        jobs.errorText = ""
        jobs.pinStep = "pin"
        jobs.adminId = admin.id
        pad.collect(qsTr("Enter an admin's PIN"), false)
    }

    function primaryAction() {
        if (!jobs.about.compatible || jobs.working || jobs.pinStep !== "idle")
            return
        if (!jobs.about.detailsReady) {
            // Not known yet whether a PIN is needed: do it as soon as the permissions are in.
            jobs.actionPending = true
            if (jobs.about.detailsFailed)
                jobs.about.loadDetails()
            return
        }
        if (!jobs.about.installed) {
            if (jobs.about.needsAdminPin)
                jobs.startAdminPin()
            else
                jobs.start("install")
        } else if (jobs.about.hasUpdate) {
            if (jobs.about.needsAdminPin)
                jobs.startAdminPin()
            else
                jobs.start("update")
        }
    }

    // The button was pressed before the details were in. It can open the PIN pad, which takes the focus: so it waits until the
    // page has the focus ("Who's playing?" can be up, RUY-2096).
    function runPending() {
        if (!actionPending || !about.detailsReady || !owner.activeFocus)
            return
        actionPending = false
        primaryAction()
    }

    // The Uninstall dialog asked the Store or Play (it closed, the focus is back on its row).
    function uninstallStarted() {
        jobs.errorText = ""
        jobs.kind = "uninstall"
        jobs.requested = true
    }

    PinPad {
        id: pad
        objectName: "detailPinPad"
        parent: jobs.owner.overlay
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        u: jobs.owner.u
        owner: jobs.owner
        onCollected: pin => {
            if (jobs.pinStep === "pin") {
                jobs.pinStep = "working"
                Profiles.verifyAdmin(jobs.adminId, pin)
            }
        }
        onCancelled: {
            if (jobs.pinStep === "pin") {
                jobs.pinStep = "idle"
                jobs.owner.toContent()
            }
        }
    }

    Connections {
        target: Profiles
        function onVerifyAdminFinished(adminId, status, attemptsLeft, retryAfterSecs) {
            if (jobs.pinStep !== "working")
                return
            jobs.pinStep = "idle"
            jobs.owner.toContent()
            if (status === "ok") {
                jobs.start(jobs.about.installed ? "update" : "install")
            } else {
                Sfx.back()
                jobs.errorText = ProfileStatus.describe(status, attemptsLeft, retryAfterSecs)
            }
        }
    }

    // A .play app was removed while another page covered this one.
    property bool closeWhenShown: false
    function closeUncovered() {
        if (!jobs.owner.enabled || !jobs.closeWhenShown)
            return
        jobs.closeWhenShown = false
        jobs.owner.backRequested()
    }
    Connections {
        target: jobs.owner
        function onEnabledChanged() {
            // Later in this turn, before a frame: closing the page disables its slot, which is only just being enabled
            // (a binding loop on the slot's `enabled`, RUY-2070).
            if (jobs.owner.enabled && jobs.closeWhenShown)
                Qt.callLater(jobs.closeUncovered)
        }
        function onActiveFocusChanged() {
            if (jobs.owner.activeFocus)
                Qt.callLater(jobs.runPending)
        }
    }
    Connections {
        target: jobs.about
        function onDetailsLoaded() { jobs.runPending() }
        function onDetailsRefused() {
            if (jobs.actionPending) {
                jobs.actionPending = false
                jobs.errorText = GamePageText.describe("failed")
            }
        }
    }

    // The Uninstall dialog is the Shell's (the Options menu uses it too, RUY-499; `Page.uninstallConfirm`).
    // It asks for an admin's PIN itself and starts the Store job; this page then follows the job as
    // for an install.
    Connections {
        target: jobs.owner.uninstallConfirm
        function onStarted(id) {
            if (id === jobs.about.appId)
                jobs.uninstallStarted()
        }
        // The owning service's job on this app ended, or it refused the Remove.
        function onFinished(id, status) {
            if (id !== jobs.about.appId)
                return
            jobs.requested = false
            jobs.refused = status === "refused" && !jobs.about.installed
            jobs.errorText = status === "ok" ? "" : GamePageText.describe(status, jobs.about.installed, Store.endReason(id))
            // A removed .play app has no Store record to fall back to: its page is over (the Flatpak page shows Install).
            // Only the page that is on top can go: one covered by another page (Your activity, say) goes the moment it is
            // uncovered, before the player sees it.
            if (status === "ok" && jobs.kind === "uninstall" && Play.isPlayApp(id)) {
                if (jobs.owner.enabled)
                    jobs.owner.backRequested()
                else
                    jobs.closeWhenShown = true
            }
        }
    }

    // The same dialog asked Play to roll the app back (RUY-1246). The Shell toasts the result; the page follows the
    // job as for an uninstall and reads what is kept again (a refusal may mean it was stale).
    Connections {
        target: jobs.owner.uninstallConfirm
        function onRollbackStarted(id) {
            if (id !== jobs.about.appId)
                return
            jobs.errorText = ""
            jobs.kind = "rollback"
            jobs.requested = true
        }
        function onRollbackFinished(id, status) {
            if (id !== jobs.about.appId)
                return
            jobs.requested = false
            jobs.kind = ""
            if (status === "ok")
                jobs.about.previous = null          // none is kept any more; the read below confirms it
            jobs.about.askPrevious()
        }
    }
}
