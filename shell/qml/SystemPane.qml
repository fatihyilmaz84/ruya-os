pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// Settings -> System. The language row writes straight to DeviceSettings, which installs the
// translator and retranslates the UI at once. Language names are shown in their own language.
//
// The Updates group (org.ruyaos.Update1) is one row that follows the update state: check,
// download (with progress), "Restart to finish". A rollback to the previous image, the
// channel and "Restart automatically for updates" are for admins; the rollback asks for the admin's PIN (Profiles.verifyAdmin), then
// a confirmation, then calls Update.rollback().
//
// The Time zone row (T-213) is for admins: Accept opens ZonePicker (region, then city), which asks
// Devices1.Time to set the zone. The clock and the update restart window follow at once.
//
// The Device health section (T-200, Thermal, org.ruyaos.Devices1.Thermal) comes last: one read-only
// row per sensor ("Processor 33 °C", "Fan 1820 rpm", "Drive 41 °C") with a mark when its level is
// not normal. Rows follow Thermal.sensors by id and are updated in place, so focus stays on a row
// while the values change.
SettingsPane {
    id: pane

    // Full-screen layer for the PIN pad and the confirmations (the Settings page's modal layer).
    property Item overlay

    readonly property bool isAdmin: (Profiles.active.role ?? "") === "admin"
    readonly property string updateState: Update.state

    property string message: ""
    property bool messageIsError: false
    property bool zoneAsked: false         // a zone chosen in this pane's picker is on its way
    property string rollbackStep: "idle"     // idle | pin | working | ask (the PIN is right) | confirm
    property int rollbackTry: 0              // working: the id of the PIN's try (Profiles.verifyAdmin)
    property Item returnTo: null

    // A sensor row: label, a mark and its word when the level is not normal, and the value. A drive's
    // row (RUY-737) names its own word and colour in `markText` and `markColor` (its `value` is then
    // empty, the word is not said twice) and has the model as its second line (`detail`).
    component HealthRow: SettingControl {
        id: health
        property string value
        property string level: "normal"
        property string markText: ThermalText.levelText(level)
        property color markColor: ThermalText.levelColor(level)
        readonly property bool marked: markText !== ""
        accessibleValue: marked ? (value !== "" ? value + ", " + markText : markText) : value
        trailingWidth: healthValue.implicitWidth + Theme.spaceL * u
                       + (marked ? healthLevel.implicitWidth + Theme.spaceM * u * 2 : 0)

        Text {
            id: healthValue
            objectName: "value"
            anchors { right: parent.right; rightMargin: Theme.spaceL * health.u; verticalCenter: parent.verticalCenter }
            text: health.value
            color: Theme.text
            font.pixelSize: Theme.typeBody * health.u
        }

        Text {
            id: healthLevel
            objectName: "levelText"
            visible: health.marked
            anchors { right: healthValue.left; rightMargin: Theme.spaceM * health.u; verticalCenter: parent.verticalCenter }
            text: health.markText
            color: health.markColor
            font.pixelSize: Theme.typeBody * health.u
        }

        Rectangle {
            objectName: "levelMark"
            visible: health.marked
            anchors { right: healthLevel.left; rightMargin: Theme.spaceS * health.u; verticalCenter: parent.verticalCenter }
            width: Theme.spaceM * health.u
            height: width
            radius: width / 2
            color: health.markColor
        }
    }

    // Rows follow Thermal.sensors by id (updated in place), so focus stays on a row while the
    // numbers change.
    ListModel { id: sensorModel }

    function syncSensors() {
        const before = pane.focusedRowIndex()
        const list = Thermal.sensors
        for (let i = sensorModel.count - 1; i >= 0; --i) {
            const id = sensorModel.get(i).sensorId
            if (!list.some(s => s.id === id))
                sensorModel.remove(i)
        }
        for (let i = 0; i < list.length; ++i) {
            const s = list[i]
            const entry = { sensorId: s.id, sensorClass: s.cls, reading: s.value, sensorLevel: s.level }
            let at = -1
            for (let j = 0; j < sensorModel.count; ++j) {
                if (sensorModel.get(j).sensorId === s.id) {
                    at = j
                    break
                }
            }
            if (at < 0) {
                sensorModel.insert(i, entry)
            } else {
                sensorModel.set(at, entry)
                if (at !== i)
                    sensorModel.move(at, i, 1)
            }
        }
        Qt.callLater(pane.refocusNear, before)
    }

    // The drives' rows (RUY-737) follow DriveHealth.drives by key, in place, like the sensors.
    ListModel { id: driveModel }

    function syncDrives() {
        const before = pane.focusedRowIndex()
        const list = DriveHealth.drives
        for (let i = driveModel.count - 1; i >= 0; --i) {
            const key = driveModel.get(i).driveKey
            if (!list.some(d => d.key === key))
                driveModel.remove(i)
        }
        for (let i = 0; i < list.length; ++i) {
            const d = list[i]
            const entry = { driveKey: d.key, driveState: d.state }
            let at = -1
            for (let j = 0; j < driveModel.count; ++j) {
                if (driveModel.get(j).driveKey === d.key) {
                    at = j
                    break
                }
            }
            if (at < 0) {
                driveModel.insert(i, entry)
            } else {
                driveModel.set(at, entry)
                if (at !== i)
                    driveModel.move(at, i, 1)
            }
        }
        Qt.callLater(pane.refocusNear, before)
    }

    // One line for the worst level, so a warm console is told as such (no toast, nothing changes).
    function healthLine() {
        switch (Thermal.level) {
        case "warm": return qsTr("The console is warm. Nothing needs to be done.")
        case "hot": return qsTr("The console is running hot. Visual effects are reduced until it cools down.")
        case "critical": return qsTr("The console is too hot. Apps are closed and it turns off if it does not cool down.")
        }
        return ""
    }

    Connections {
        target: Thermal
        function onSensorsChanged() { pane.syncSensors() }
    }
    Connections {
        target: DriveHealth
        function onDrivesChanged() { pane.syncDrives() }
    }
    Component.onCompleted: {
        syncSensors()
        syncDrives()
    }

    function channelLabel(channel) {
        return channel === "beta" ? qsTr("Beta") : qsTr("Stable")
    }

    function lastCheckText() {
        return Update.lastCheck > 0
            ? qsTr("Last checked %1").arg(Qt.formatDateTime(new Date(Update.lastCheck * 1000), "d MMM, hh:mm"))
            : qsTr("Never checked")
    }

    function updateLabel() {
        switch (updateState) {
        case "checking": return qsTr("Checking for updates…")
        case "downloading": return qsTr("Downloading version %1").arg(Update.available || Update.staged)
        case "staged": return qsTr("Restart to finish")
        default:
            return Update.available.length > 0 ? qsTr("Download version %1").arg(Update.available)
                                               : qsTr("Check for updates")
        }
    }

    function updateValue() {
        switch (updateState) {
        case "checking": return ""
        case "downloading": return qsTr("%1 %").arg(Update.progress)
        case "staged": return qsTr("Version %1 is ready").arg(Update.staged)
        case "up-to-date": return qsTr("Up to date")
        case "failed": return qsTr("Failed")
        default: return Update.available.length > 0 ? qsTr("Update found") : pane.lastCheckText()
        }
    }

    function activateUpdate() {
        message = ""
        if (updateState === "staged") {
            beginModal()
            restartSlot.active = true
            restartConfirm.open("restart")
        } else if (updateState === "idle" && Update.available.length > 0) {
            Update.download()
        } else if (updateState === "idle" || updateState === "up-to-date" || updateState === "failed") {
            Update.check()
        }
    }

    function report(text, isError) {
        message = text
        messageIsError = isError
    }

    function beginModal() {
        returnTo = Window.activeFocusItem
    }
    function restoreFocus() {
        const target = returnTo
        if (target && target.visible && target.enabled)
            takeFocus(target)
        Qt.callLater(keepFocus)
    }
    // The rollback row disappears once the rollback is done: move to the update row.
    function keepFocus() {
        if (!activeFocus)
            return
        if (!focusableRows().some(r => r.activeFocus))
            updateRow.forceActiveFocus()
        ensureFocusedVisible()
    }

    function startRollback() {
        report("", false)
        beginModal()
        rollbackStep = "pin"
        padSlot.active = true
        pad.collect(qsTr("Enter your PIN"), false)
    }

    // The question takes the focus, so it waits until the pane has it ("Who's playing?" can be up, RUY-2096).
    function askRollback() {
        if (rollbackStep !== "ask" || !activeFocus)
            return
        rollbackStep = "confirm"
        rollbackSlot.active = true
        rollbackConfirm.customTitle = qsTr("Roll back to the previous version?")
        rollbackConfirm.detail = qsTr("The console starts the previous version the next time it restarts.")
        rollbackConfirm.customConfirmName = qsTr("Roll back now")
        rollbackConfirm.open("custom")
    }

    onActiveFocusChanged: if (activeFocus) Qt.callLater(askRollback)

    function abortRollback() {
        rollbackStep = "idle"
        restoreFocus()
    }

    // The admin whose PIN was right is the one who is asked and rolls back, nobody after them.
    Connections {
        target: Profiles
        function onPersonChanged() {
            if (pane.rollbackStep === "idle")
                return
            pane.rollbackStep = "idle"
            pane.rollbackTry = 0
            if (pane.rollbackConfirm?.shown)
                pane.rollbackConfirm.close()
        }
    }

    // The PIN pad, the confirmations and the time zone picker are built when each first opens (T-349).
    Loader {
        id: padSlot
        parent: pane.overlay
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        active: false
        sourceComponent: Component {
            PinPad {
                objectName: "updatePinPad"
                u: pane.u
                owner: pane
                onCollected: pin => {
                    if (pane.rollbackStep === "pin") {
                        pane.rollbackStep = "working"
                        pane.rollbackTry = Profiles.verifyAdmin(Profiles.activeProfile, pin)
                    }
                }
                onCancelled: if (pane.rollbackStep === "pin") pane.abortRollback()
                onClosed: if (pane.rollbackStep === "idle") pane.restoreFocus()
            }
        }
    }
    readonly property PinPad pad: padSlot.item as PinPad

    Loader {
        id: restartSlot
        parent: pane.overlay
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        active: false
        sourceComponent: Component {
            PowerConfirm {
                objectName: "updateRestartConfirm"
                u: pane.u
                onClosed: pane.restoreFocus()
            }
        }
    }
    readonly property PowerConfirm restartConfirm: restartSlot.item as PowerConfirm

    Loader {
        id: rollbackSlot
        parent: pane.overlay
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        active: false
        sourceComponent: Component {
            PowerConfirm {
                objectName: "updateRollbackConfirm"
                u: pane.u
                onConfirmed: {
                    if (pane.rollbackStep === "confirm") {
                        pane.rollbackStep = "working"
                        Update.rollback()
                    }
                }
                onClosed: {
                    // Cancel and Back close without confirmed(); Confirm emits it after closed().
                    Qt.callLater(() => {
                        if (pane.rollbackStep === "confirm")
                            pane.abortRollback()
                        else
                            pane.restoreFocus()
                    })
                }
            }
        }
    }
    readonly property PowerConfirm rollbackConfirm: rollbackSlot.item as PowerConfirm

    Connections {
        target: Profiles

        function onVerifyAdminFinished(adminId, status, attemptsLeft, retryAfterSecs, tryId) {
            if (pane.rollbackStep !== "working" || tryId !== pane.rollbackTry)
                return
            if (status === "ok") {
                pane.rollbackStep = "ask"
                pane.askRollback()
            } else {
                Sfx.error()
                pane.rollbackStep = "idle"
                pane.report(ProfileStatus.describe(status, attemptsLeft, retryAfterSecs), true)
                pane.restoreFocus()
            }
        }
    }

    Connections {
        target: Update

        function onRequestFinished(method, status) {
            if (method === "setAutoRestart" && status !== "ok")
                autoRestartRow.checked = Update.autoRestart
            if (method === "rollback" && pane.rollbackStep === "working") {
                pane.rollbackStep = "idle"
                if (status === "ok") {
                    pane.report(qsTr("The previous version starts after the next restart."), false)
                } else {
                    Sfx.error()
                    pane.report(status === "forbidden" ? qsTr("Only an admin can do this.")
                                                       : qsTr("Could not roll back."), true)
                }
                pane.restoreFocus()
            } else if (status !== "ok" && (method === "check" || method === "download" || method === "setChannel"
                                            || method === "setAutoRestart")) {
                Sfx.error()
                pane.report(status === "busy" ? qsTr("An update is already in progress.")
                            : status === "forbidden" ? qsTr("Only an admin can do this.")
                                                     : qsTr("The update could not be started."), true)
            }
        }
        function onStatusChanged() {
            if (Update.state === "failed" && Update.error.length > 0)
                pane.report(Update.error, true)
        }
    }

    ChoiceRow {
        id: language
        objectName: "rowLanguage"
        u: pane.u
        label: qsTr("Language")
        options: [
            { value: "en", label: "English" },
            { value: "tr", label: "Türkçe" },
        ]
        onEdited: v => {
            DeviceSettings.language = v
            language.value = DeviceSettings.language
        }
    }
    Binding { target: language; property: "value"; value: DeviceSettings.language }

    // Time zone (T-213): admins only. The service checks the caller again (an admin profile).
    SettingRow {
        id: zoneRow
        objectName: "rowTimezone"
        kind: "page"
        u: pane.u
        visible: pane.isAdmin
        label: qsTr("Time zone")
        value: TimeZone.timezone.replace(/_/g, " ")
        onActivated: {
            zoneSlot.active = true
            pane.zonePicker.open()
        }
    }

    SettingNote {
        objectName: "timeNtpNote"
        u: pane.u
        visible: !TimeZone.ntpSynchronised
        text: qsTr("The clock has not been set from the internet yet, so the time may be wrong.")
    }

    Loader {
        id: zoneSlot
        parent: pane.overlay
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        active: false
        sourceComponent: Component {
            ZonePicker {
                objectName: "zonePicker"
                u: pane.u
                onRequested: zone => {
                    pane.zoneAsked = true
                    TimeZone.setTimezone(zone)
                }
            }
        }
    }
    readonly property ZonePicker zonePicker: zoneSlot.item as ZonePicker

    Connections {
        target: TimeZone
        function onSetTimezoneFinished(name, status) {
            if (!pane.zoneAsked)
                return
            pane.zoneAsked = false
            if (status === "ok") {
                Notifications.show(qsTr("Time zone set to %1").arg(name.replace(/_/g, " ")), "success")   // toast-ok: a place of the fixed time zone list, not a name of the player's
            } else {
                Notifications.show(status === "forbidden" ? qsTr("Only an admin can do this")
                                                          : qsTr("Could not change the time zone"), "error")
            }
        }
    }

    // The Ruya Hub pauses the game (T-457, 02 §1.6). For every profile: a device setting.
    ToggleRow {
        id: pauseRow
        objectName: "rowPauseGames"
        u: pane.u
        label: qsTr("Pause games when Ruya Hub opens")
        onToggled: checked => DeviceSettings.pauseGamesInHub = checked
    }
    Binding { target: pauseRow; property: "checked"; value: DeviceSettings.pauseGamesInHub }

    SettingNote {
        objectName: "pauseGamesNote"
        u: pane.u
        text: qsTr("Online games can lose their connection while paused.")
    }

    // Developer mode (RUY-98, 05 §7.2): admins only, off by default. It lets unsigned .play packages install;
    // the service checks the caller again (`admin_approved`, only an admin's pane sends it).
    ToggleRow {
        id: developerModeRow
        objectName: "rowDeveloperMode"
        u: pane.u
        visible: pane.isAdmin
        label: qsTr("Developer mode")
        onToggled: checked => Play.setDeveloperMode(checked, pane.isAdmin)
    }
    Binding { target: developerModeRow; property: "checked"; value: Play.developerMode }

    SettingNote {
        objectName: "developerModeNote"
        u: pane.u
        visible: pane.isAdmin
        text: qsTr("Allows unsigned packages. Only turn it on for games you trust.")
    }

    Connections {
        target: Play
        function onAnswered(op, key, status) {
            if (op !== "developer-mode" || status === "ok")
                return
            developerModeRow.checked = Play.developerMode      // the change was refused: the switch shows the truth
            Sfx.error()
            if (status === "forbidden")
                Notifications.show(qsTr("Only an admin can do this"), "error")
            else
                PlayCopy.showMethodRefused(status)
        }
    }

    GroupLabel {
        objectName: "updatesHeading"
        u: pane.u
        text: qsTr("Updates")
    }

    SettingRow {
        objectName: "rowVersion"
        kind: "info"
        u: pane.u
        label: qsTr("Version")
        value: Update.current + " · " + pane.channelLabel(Update.channel)
    }

    ChoiceRow {
        id: channelRow
        objectName: "rowChannel"
        u: pane.u
        visible: pane.isAdmin
        label: qsTr("Update channel")
        options: [
            { value: "stable", label: qsTr("Stable") },
            { value: "beta", label: qsTr("Beta") },
        ]
        onEdited: v => {
            pane.report("", false)
            Update.setChannel(v)
        }
    }
    Binding { target: channelRow; property: "value"; value: Update.channel }

    ToggleRow {
        id: autoRestartRow
        objectName: "rowAutoRestart"
        u: pane.u
        visible: pane.isAdmin
        label: qsTr("Restart automatically for updates")
        onToggled: checked => {
            pane.report("", false)
            Update.setAutoRestart(checked)
        }
    }
    Binding { target: autoRestartRow; property: "checked"; value: Update.autoRestart }

    SettingRow {
        id: updateRow
        objectName: "rowUpdate"
        kind: "action"
        u: pane.u
        label: pane.updateLabel()
        value: pane.updateValue()
        onActivated: pane.activateUpdate()
    }

    SettingRow {
        id: rollbackRow
        objectName: "rowRollback"
        kind: "action"
        u: pane.u
        visible: pane.isAdmin && Update.rollbackAvailable
        label: qsTr("Roll back to the previous version")
        onActivated: pane.startRollback()
    }

    Text {
        objectName: "updateMessage"
        width: parent ? parent.width : 0
        visible: pane.message.length > 0
        textFormat: Text.PlainText
        text: pane.message
        color: pane.messageIsError ? Theme.errorText : Theme.toastSuccess
        font.pixelSize: Theme.typeBody * pane.u
        wrapMode: Text.Wrap
    }

    GroupLabel {
        objectName: "healthHeading"
        text: qsTr("Device health")
        u: pane.u
    }

    Text {
        objectName: "healthLine"
        width: parent ? parent.width : 0
        visible: Thermal.level !== "normal"
        textFormat: Text.PlainText
        text: pane.healthLine()
        color: ThermalText.levelColor(Thermal.level)
        font.pixelSize: Theme.typeBody * pane.u
        wrapMode: Text.Wrap
    }

    Text {
        objectName: "healthNone"
        width: parent ? parent.width : 0
        visible: sensorModel.count === 0
        text: qsTr("No temperature sensors were found on this device.")
        color: Theme.text
        font.pixelSize: Theme.typeBody * pane.u
        wrapMode: Text.Wrap
    }

    Repeater {
        model: sensorModel
        HealthRow {
            required property string sensorId
            required property string sensorClass
            required property real reading
            required property string sensorLevel
            objectName: "health_" + sensorId
            u: pane.u
            // Bindings, not model data: the words follow the UI language live.
            label: ThermalText.nameOf(sensorId)
            value: ThermalText.valueText({ cls: sensorClass, value: reading })
            level: sensorLevel
        }
    }

    // One row per internal drive that reports SMART, after the temperatures (RUY-737): "Good", or
    // "Check soon" / "Failing" with a mark and the word (colour is never alone); the model is the second
    // line. A drive without SMART (the VM's virtio disk) has no row.
    Repeater {
        model: driveModel
        HealthRow {
            id: driveRow
            required property int index
            required property string driveKey
            required property string driveState
            readonly property var drive: DriveHealth.drives.find(d => d.key === driveKey) ?? ({ model: "" })
            objectName: "healthDrive_" + index
            u: pane.u
            label: DriveHealth.nameOf(index)
            // "Good" is the value; "Check soon" and "Failing" are the mark's word, not said twice.
            value: driveState === "ok" ? DriveHealth.stateText(driveState) : ""
            detail: DriveHealth.detailOf(drive)
            markText: driveState === "ok" ? "" : DriveHealth.stateText(driveState)
            markColor: DriveHealth.markColor(driveState)
        }
    }
}
