pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell
import "controls"

// "Uninstall <app>?" (04 §5 Dialog card and Dialog buttons, 02 §1.7, RUY-499): the one dialog of the
// Options menu's Uninstall… row and of the app page's Uninstall button. A scrim and a `panel` card with
// the question, one line about the saved data (the warning while "Also delete saved data" is on), the
// toggle, and Cancel (where the focus starts) next to the danger pill, or above it when the two do not
// fit one row (Turkish at a big UI size). A profile that is not an admin then enters an admin's PIN (the
// PIN pad's own admin mode: the attempts message, the lockout and its countdown), and the dialog asks
// the service that owns the app to uninstall it: the Store (`Store.uninstall(appId, deleteData)`), or Play for
// a .play app (`Play.remove(appId)`, RUY-816: the service that built the app removes it and records the
// removal; it keeps the saved data, so there is no toggle for it). This is the one place that decides which.
// The owner follows the job.
//
// The same card, PIN step and job tracking also serve "Roll back <app>?" (RUY-1246): the app page's Roll back to
// <version> row for a .play app that keeps its previous build (`Play.rollback`, same admin rule). One way to ask an
// admin and follow a Play job, so the card has a `mode` and the rest is shared.
//
//   open(appId, name, context)   opens it; the focus returns to the item that had it when it closes;
//                        `context` is the caller's own note, handed back by started()
//   openRollback(appId, name, version)   opens it for a rollback to `version`; rollbackStarted() and rollbackFinished()
//                        follow it (the Shell's uninstall bookkeeping never sees it)
//   started(appId, deleteData, context)   the removal was asked (the dialog has closed)
//   rollbackStarted(appId, name, version) the rollback was asked (the dialog has closed)
//   closed()             it closed, for any reason
//   canUninstall(appId)  true when the service that owns the app can remove it now: Play for a .play app, else the
//                        Store (it must know the app); both must answer, and neither has a job on the app
//   runs(appId)          true while an instance of the app exists, for any profile (a closing one too): no removal then
//   jobOf(appId)         the running job of that service on the app ({ percent, phase }), else null
//   finished(appId, status)   the owning service's job on the app ended (Store: a job of any kind; Play: a removal), or a
//                        Remove it refused (it never became a job, and ends like a failed one)
//   rollbackFinished(appId, status)   the same for a Rollback: its job ended, or Play refused it
//
// Modal: it accepts every key. Back is Cancel, on the PIN pad too (which cancels everything).
FocusScope {
    id: dialog

    property real u: 1
    property string appId: ""
    property string appName: ""
    property var context: null
    property bool shown: false
    property Item returnTo: null
    // "confirm" | "pin": the PIN pad is up (the card is hidden behind its own scrim).
    property string step: "confirm"
    property bool pendingWipe: false
    // "uninstall" | "rollback": what the card asks (set by open() and openRollback()).
    property string mode: "uninstall"
    readonly property bool rollingBack: mode === "rollback"
    // The kept build's version text, for a rollback.
    property string version: ""
    // A .play app: Play removes it and keeps its saved data, so the dialog offers no toggle.
    readonly property bool keepsData: Play.isPlayApp(appId)

    // What the hint bar says while this is open (Shell.modalHintsOf).
    readonly property var modalHints: [{ action: "accept", text: qsTr("Select") }, { action: "back", text: qsTr("Cancel") }]

    signal started(string appId, bool deleteData, var context)
    signal rollbackStarted(string appId, string name, string version)
    signal closed()
    signal finished(string appId, string status)
    signal rollbackFinished(string appId, string status)

    // The one rule of which service owns an app (see above); the card row and the app page both ask it.
    function canUninstall(id) {
        if (Play.isPlayApp(id))
            return Play.available && Play.jobs[id] === undefined
        return Store.available && Store.catalogue.some(a => a.id === id) && Store.jobs[id] === undefined
    }

    // An instance of the app exists for any profile, closing ones too: Play (`app-running`) refuses a removal then, so
    // neither the card's menu nor the app page offers it (the admin would be asked for a PIN first, then refused).
    function runs(id) {
        return Session.running.some(r => r.appId === id)
    }

    function jobOf(id) {
        return (Play.isPlayApp(id) ? Play.jobs : Store.jobs)[id] ?? null
    }

    Connections {
        target: Store
        function onJobFinished(id, status) { dialog.finished(id, status) }
    }

    Connections {
        target: Play
        function onAnswered(op, id, status) {
            if (op === "remove" && status !== "ok")
                dialog.finished(id, status)
            else if (op === "rollback" && status !== "ok")
                dialog.rollbackFinished(id, status)
        }
        function onJobFinished(id, status, kind) {
            if (kind === "remove")
                dialog.finished(id, status)
            else if (kind === "rollback")
                dialog.rollbackFinished(id, status)
        }
    }

    // ---- geometry (pixels). The card is the widest child (the 900 u toggle row) plus 120 u, and
    // never wider than the screen minus `spaceXl` each side, so at a big UI size the texts wrap. ----
    readonly property real contentWidth: Math.max(240 * u, Math.min(900 * u, width - (120 + 2 * Theme.spaceXl) * u))
    readonly property real cancelWidth: 300 * u
    readonly property real buttonPad: Theme.spaceL * u
    readonly property string goLabel: rollingBack ? qsTr("Roll back") : deleteData.checked ? qsTr("Uninstall and delete data") : qsTr("Uninstall")
    // The danger pill grows with its label (never narrower than Cancel, as in PowerConfirm); Cancel, `spaceM`
    // and the pill on one row, else stacked.
    readonly property real goWidth: Math.max(cancelWidth, goMetrics.advanceWidth + 2 * buttonPad)
    readonly property bool stacked: cancelWidth + Theme.spaceM * u + goWidth > contentWidth

    // The band the card lives in: from the top safe-area edge down to the hint bar's band (the same bound the
    // Options menu clamps to: screen height - safe area - glyphSize - spaceM). The card is centred in it, and at a
    // big UI size, where stacked buttons and the warning make it taller, scaled down about its centre until it
    // fits (1 whenever it already does), so it never overlaps the hint bar.
    readonly property real bandTop: height * Theme.safeArea
    readonly property real bandBottom: height - height * Theme.safeArea - (Theme.glyphSize + Theme.spaceM) * u
    readonly property real fit: Math.min(1, (bandBottom - bandTop) / (card.height + 96 * u))
    readonly property real bandShift: (bandTop + bandBottom) / 2 - height / 2

    // The question the card asks, with the app's (cut) name in it.
    function titleText(name) {
        return rollingBack ? qsTr("Roll back %1?").arg(name) : qsTr("Uninstall %1?").arg(name)
    }

    function present(id, name, note, what, build) {
        returnTo = Window.activeFocusItem
        mode = what
        version = build
        appId = id
        appName = name
        context = note
        deleteData.checked = false         // off on every opening
        step = "confirm"
        shown = true
        cancelButton.forceActiveFocus()
    }

    function open(id, name, note) {
        present(id, name, note ?? null, "uninstall", "")
    }

    function openRollback(id, name, build) {
        present(id, name, null, "rollback", build)
    }

    function close() {
        shown = false
        step = "confirm"
        const target = returnTo
        returnTo = null
        if (target && target.visible && target.enabled)
            target.forceActiveFocus()
        closed()
    }

    function cancel() {
        Sfx.back()
        close()
    }

    // Closes it for good, whatever step it is on (nobody is signed in any more): no sound, nothing asked.
    function dismiss() {
        if (pad.shown)
            pad.close()
        if (shown)
            close()
    }

    // The danger pill: an admin goes straight on, anyone else enters an admin's PIN first.
    function confirm() {
        const wipe = deleteData.checked
        if ((Profiles.active.role ?? "") === "admin") {
            start(wipe)
            return
        }
        const admin = Profiles.profiles.find(p => p.role === "admin")
        if (!admin) {
            Sfx.error()
            close()
            Notifications.show(ProfileStatus.describe("not-allowed", 0, 0), "error")
            return
        }
        pendingWipe = wipe
        step = "pin"
        pad.verifyAdmin(qsTr("Enter an admin's PIN"), admin.id)
    }

    function start(wipe) {
        const id = appId
        const play = keepsData
        if (rollingBack) {
            const build = version
            const title = appName
            close()
            Play.rollback(id, true)             // the dialog has made sure an admin asked
            rollbackStarted(id, title, build)
            return
        }
        close()
        if (play)
            Play.remove(id, true)               // the dialog has made sure an admin asked
        else
            Store.uninstall(id, wipe)
        started(id, play ? false : wipe, context)
    }

    visible: opacity > 0
    opacity: shown ? 1 : 0
    enabled: shown
    Behavior on opacity { NumberAnimation { duration: Theme.pageMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap } }

    Rectangle {
        anchors.fill: parent
        visible: dialog.step === "confirm"
        color: Theme.scrim
    }

    Rectangle {
        objectName: "uninstallPanel"
        anchors { horizontalCenter: parent.horizontalCenter; verticalCenter: parent.verticalCenter; verticalCenterOffset: dialog.bandShift }
        scale: dialog.fit
        visible: dialog.step === "confirm"
        width: dialog.contentWidth + 120 * dialog.u
        height: card.height + 96 * dialog.u
        radius: Theme.radiusL * dialog.u
        color: Theme.panel
        border.color: Theme.glassBorder
    }

    // The label of the danger pill, measured: the pill grows with it.
    TextMetrics {
        id: goMetrics
        font.pixelSize: Theme.typeHeadline * dialog.u
        font.weight: Theme.weightDemiBold
        text: dialog.goLabel
    }
    // Only the app's name is cut, so the question always survives ("%1 kaldırılsın mı?").
    TextMetrics {
        id: frameMetrics
        font: title.font
        text: dialog.titleText("")
    }
    TextMetrics {
        id: nameMetrics
        font: title.font
        elide: Text.ElideRight
        elideWidth: Math.max(0, dialog.contentWidth - frameMetrics.advanceWidth)
        text: dialog.appName
    }

    Column {
        id: card
        objectName: "uninstallCard"
        anchors { horizontalCenter: parent.horizontalCenter; verticalCenter: parent.verticalCenter; verticalCenterOffset: dialog.bandShift }
        scale: dialog.fit
        visible: dialog.step === "confirm"
        width: dialog.contentWidth
        spacing: Theme.spaceL * dialog.u

        Text {
            id: title
            objectName: "uninstallTitle"
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            textFormat: Text.PlainText
            text: dialog.titleText(nameMetrics.elidedText)
            color: Theme.text
            font.pixelSize: Theme.typeTitle * dialog.u
            font.weight: Theme.weightDemiBold
            Accessible.role: Accessible.StaticText
            Accessible.name: dialog.titleText(dialog.appName)
        }

        // The data line; with the toggle on, the warning takes its place.
        Item {
            width: parent.width
            height: deleteData.checked ? warning.height : dataLine.height

            Text {
                id: dataLine
                objectName: "uninstallLine"
                visible: !deleteData.checked
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.Wrap
                textFormat: Text.PlainText
                text: dialog.rollingBack ? qsTr("Goes back to version %1. Saved games and settings stay on this console.").arg(Notifications.named(dialog.version))
                                         : qsTr("Saved data stays on this console.")
                color: Theme.textDim
                font.pixelSize: Theme.typeBody * dialog.u
            }

            Row {
                id: warning
                objectName: "uninstallWarning"
                visible: deleteData.checked
                anchors.horizontalCenter: parent.horizontalCenter
                spacing: Theme.spaceS * dialog.u

                Icon {
                    id: warningIcon
                    anchors.verticalCenter: parent.verticalCenter
                    u: dialog.u
                    name: "warning"
                    color: Theme.warningText
                }
                Text {
                    objectName: "uninstallWarningText"
                    anchors.verticalCenter: parent.verticalCenter
                    width: Math.min(implicitWidth, dialog.contentWidth - warningIcon.width - Theme.spaceS * dialog.u)
                    wrapMode: Text.Wrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    text: qsTr("Saved data of every profile is deleted too. This can't be undone.")
                    color: Theme.warningText
                    font.pixelSize: Theme.typeBody * dialog.u
                }
            }
        }

        ToggleRow {
            id: deleteData
            objectName: "uninstallDeleteData"
            visible: !dialog.keepsData
            width: parent.width
            u: dialog.u
            label: qsTr("Also delete saved data")
            Keys.onDownPressed: { Sfx.navigate(); cancelButton.forceActiveFocus() }
        }

        Grid {
            id: buttons
            objectName: "uninstallButtons"
            anchors.horizontalCenter: parent.horizontalCenter
            columns: dialog.stacked ? 1 : 2
            columnSpacing: Theme.spaceM * dialog.u
            rowSpacing: Theme.spaceS * dialog.u

            DialogButton {
                id: cancelButton
                objectName: "uninstallCancel"
                width: dialog.stacked ? dialog.contentWidth : dialog.cancelWidth
                text: qsTr("Cancel")
                onActivated: dialog.cancel()
                Keys.onUpPressed: if (!dialog.keepsData) { Sfx.navigate(); deleteData.forceActiveFocus() }
                Keys.onRightPressed: if (!dialog.stacked) { Sfx.navigate(); goButton.forceActiveFocus() }
                Keys.onDownPressed: if (dialog.stacked) { Sfx.navigate(); goButton.forceActiveFocus() }
            }

            DialogButton {
                id: goButton
                objectName: "uninstallGo"
                width: dialog.stacked ? dialog.contentWidth : Math.min(dialog.goWidth, dialog.contentWidth - dialog.cancelWidth - Theme.spaceM * dialog.u)
                // dangerFill only for a confirm that destroys data (04 §5 Dialog buttons): a rollback keeps it.
                danger: !dialog.rollingBack
                text: dialog.goLabel
                onActivated: dialog.confirm()
                Keys.onUpPressed: if (dialog.stacked || !dialog.keepsData) { Sfx.navigate(); (dialog.stacked ? cancelButton : deleteData).forceActiveFocus() }
                Keys.onLeftPressed: if (!dialog.stacked) { Sfx.navigate(); cancelButton.forceActiveFocus() }
            }
        }
    }

    PinPad {
        id: pad
        objectName: "uninstallPinPad"
        anchors.fill: parent
        u: dialog.u
        onVerified: dialog.start(dialog.pendingWipe)
        onCancelled: dialog.close()        // Back on the PIN pad cancels everything
    }

    component DialogButton: Rectangle {
        id: button

        property string text
        property bool danger: false
        signal activated()

        height: Theme.buttonHeight * dialog.u
        radius: height / 2
        color: danger ? Theme.dangerFill : (activeFocus ? Theme.focusFill : Theme.glass)
        border.width: activeFocus ? Theme.focusRingWidth * dialog.u : Theme.hairlineAt(dialog.u)
        border.color: activeFocus ? Theme.focusRing : Theme.glassBorder
        Accessible.role: Accessible.Button
        Accessible.name: text
        Accessible.focusable: true

        Text {
            anchors.centerIn: parent
            width: Math.min(implicitWidth, parent.width - 2 * dialog.buttonPad)
            horizontalAlignment: Text.AlignHCenter
            elide: Text.ElideRight
            textFormat: Text.PlainText
            text: button.text
            color: Theme.text
            font.pixelSize: Theme.typeHeadline * dialog.u
            font.weight: Theme.weightDemiBold
        }

        function accept() {
            Sfx.select()
            activated()
        }
        Keys.onReturnPressed: accept()
        Keys.onEnterPressed: accept()
    }

    Keys.onPressed: event => {
        if (BackKey.isBackOrBackspace(event.key))
            dialog.cancel()
        event.accepted = true      // modal: nothing leaks to the page or the overlay underneath
    }
}
