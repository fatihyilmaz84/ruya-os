pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The game page's one job at a time on its app (02 §1.8): Install and Update with the admin's PIN they may need, and the
// Uninstall and Roll back the shared dialog starts. It owns no picture: the page shows `phaseText()`, `about.job.percent` and
// `errorText`.
//
//   primaryAction()   Accept on Install or Update; it waits for the record's details when they are not in yet, and then
//                     goes on by itself only when they need nobody's yes (`pressAgain`)
Item {
    id: jobs
    visible: false

    required property Page owner
    required property GamePageItem about

    property bool actionPending: false
    // Install or Update was pressed before the page showed what it grants, and that needs a yes: it takes a second press.
    property bool pressAgain: false

    property string pinStep: "idle"    // idle | pin | working
    property string adminId: ""
    property int adminTry: 0           // working: the id of the PIN's try (Profiles.verifyAdmin)
    property string adminPin: ""       // only from the pad until the service has it
    property var seen: []              // what the page showed of what the app asks for, when the button was pressed
    // A request of this page is unanswered (it may be queued behind another job, with no progress
    // yet), or a job of this app runs: started here, by another page, or found by the Store when
    // the shell started (Store.jobs, T-191).
    property bool requested: false
    readonly property bool working: requested || about.job !== null
    property string kind: ""       // "install" | "update" | "uninstall" | "rollback" while requested
    property string errorText: ""
    property bool errorUnread: false   // `errorText` says that the permissions can't be read, so an admin's PIN is needed
    // The Store refused this app for good (`refused`): the page does not offer Install again.
    property bool refused: false

    function fail(text, unread) {
        jobs.errorUnread = unread ?? false
        jobs.errorText = text
    }

    // What the job is doing. A queued job's record names the phase it will start in: it waits.
    function phaseText() {
        const job = jobs.about.job
        if (!job || job.state === "queued")
            return GamePageText.jobPhase("")
        // Play's job record has no kind: only a rollback this page asked for says so (the page's own `kind`).
        if (jobs.kind === "rollback")
            return jobs.about.previous !== null && jobs.about.previousVersion === "" ? qsTr("Undoing the update…") : qsTr("Rolling back…")
        return GamePageText.jobPhase(job.phase)
    }

    function start(what) {
        if (jobs.working)
            return
        jobs.errorText = ""
        jobs.kind = what
        jobs.requested = true
        // The service checks the PIN itself; without one it refuses what needs it. An approval is for what was seen.
        const by = jobs.adminPin !== "" ? jobs.adminId : ""
        if (what === "install")
            Store.install(jobs.about.appId, by, jobs.adminPin, jobs.seen)
        else if (what === "update")
            Store.update(jobs.about.appId, by, jobs.adminPin, jobs.seen)
    }

    function startAdminPin() {
        jobs.errorText = ""
        if (pad.collectAdmin(jobs.adminId))     // on the admin whose PIN was wrong
            jobs.pinStep = "pin"
        else
            jobs.fail(ProfileStatus.describe("not-allowed", 0, 0))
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
        jobs.pressAgain = false
        jobs.seen = jobs.about.asksFor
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

    // The button was pressed before the details were in. What they say needs a yes: that is only given to what the page shows,
    // by the next press. Else it goes on, once the page has the focus ("Who's playing?" can be up, RUY-2096).
    function runPending() {
        if (!actionPending || !about.detailsReady || !owner.activeFocus)
            return
        actionPending = false
        if (about.needsYes)
            pressAgain = true
        else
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
        onCollected: (pin, admin) => {
            if (jobs.pinStep === "pin") {
                jobs.pinStep = "working"
                jobs.adminId = admin
                jobs.adminPin = pin
                jobs.adminTry = Profiles.verifyAdmin(jobs.adminId, pin)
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
        function onVerifyAdminFinished(id, status, attemptsLeft, retryAfterSecs, tryId) {
            if (jobs.pinStep !== "working" || tryId !== jobs.adminTry)
                return
            jobs.pinStep = "idle"
            jobs.owner.toContent()
            if (status === "ok") {
                jobs.start(jobs.about.installed ? "update" : "install")
                jobs.adminId = ""
            } else {
                Sfx.back()
                const why = ProfileStatus.describe(status, attemptsLeft, retryAfterSecs)
                // With several admins it says whose tries or wait these are.
                const theirs = pad.listed && (status === "wrong-pin" || status === "locked-out")
                jobs.fail(theirs ? Profiles.nameOf(id) + ": " + why : why)
            }
            jobs.adminPin = ""
        }
    }

    // An admin's PIN counts for the person who asked for it, nobody after them.
    Connections {
        target: Profiles
        function onPersonChanged() {
            jobs.actionPending = false
            jobs.pinStep = "idle"
            jobs.adminTry = 0
            jobs.adminPin = ""
            jobs.adminId = ""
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
        function onDetailsLoaded() {
            if (jobs.errorUnread && !jobs.about.permsUnknown)
                jobs.fail("")
            jobs.runPending()
        }
        function onDetailsRefused() {
            if (jobs.actionPending) {
                jobs.actionPending = false
                jobs.fail(GamePageText.describe("failed"))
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
            jobs.fail(status === "ok" ? "" : GamePageText.describe(status, jobs.about.installed, Store.endReason(id)),
                      status === "permissions-unknown")
            // The app asks for more than the page was told: read again, so that the next press is about what it asks now.
            if (status === "forbidden" || status === "permissions-unknown")
                Store.loadApp(id)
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
